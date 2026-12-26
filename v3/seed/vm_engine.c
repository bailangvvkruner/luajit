/*
** LuaJIT v3 selfhost seed M0b -- generic guest IR/bytecode VM engine.
**
** This file is compiled once and shared by all generated guest programs.
** The guest program arrives as immutable VmProgram data (generated_guest.c);
** this engine interprets it with generic opcode dispatch, explicit guest
** call frames, per-frame kernel root frames, PHI parallel copies, multi-value
** calls/returns and closures/cells.  It contains no guest-specific labels,
** code snippets or host LuaJIT runtime references.
**
** GC/root model:
**   - The program constant pool (strings/numbers/bools) is rooted in one
**     KFrame for the duration of a run.
**   - Every active guest call frame owns a rooted slot array (slot 0 is the
**     current closure; slots 1..nvalues are all SSA values/parameters).
**   - The engine scratch buffer used for PHI copies/closure upvalues/return
**     tuples is never live across a GC safepoint: its values are still rooted
**     in the source frame/constant pool during the single allocation that may
**     follow.  Kernel operations root operands across allocation themselves.
**   - No GC happens between a kernel table store and the store completing, so
**     stop-the-world mark-sweep needs no incremental write barrier.
*/
#include "vm_engine.h"

#include <stdlib.h>
#include <string.h>

#define VM_RET_DISCARD 0u
#define VM_RET_FIRST 1u
#define VM_RET_TUPLE 2u

typedef struct GuestFrame {
  const VmProto *proto;
  uint32_t proto_id;
  KVal *slots;          /* nvalues + 1 entries; slot 0 = current closure */
  KFrame root;
  uint32_t block;
  uint32_t instr;
  uint32_t ret_dst;     /* caller SSA destination id for CALL1/CALLM */
  int32_t caller;       /* caller frame index, or -1 for the entry frame */
  uint8_t ret_mode;     /* VM_RET_* */
} GuestFrame;

typedef struct Vm {
  KState *ks;
  const VmProgram *prog;
  KFrame const_frame;
  KVal *const_vals;
  int const_frame_active;
  GuestFrame *frames;
  uint32_t max_frames;
  uint32_t depth;
  KVal *buf;
  uint32_t buf_cap;
  KVal *out;
  uint32_t out_cap;
  uint32_t *out_count;
  VmError *err;
  VmStats st;
} Vm;

static int vm_error(Vm *vm, const char *msg)
{
  if (vm->err != NULL && vm->err->msg[0] == '\0') {
    if (msg == NULL) msg = "unknown VM error";
    snprintf(vm->err->msg, sizeof(vm->err->msg), "%s", msg);
  }
  return -1;
}

static int vm_error_u(Vm *vm, const char *prefix, uint32_t value,
                      const char *suffix)
{
  if (vm->err != NULL && vm->err->msg[0] == '\0') {
    snprintf(vm->err->msg, sizeof(vm->err->msg), "%s%u%s",
             prefix != NULL ? prefix : "",
             (unsigned)value,
             suffix != NULL ? suffix : "");
  }
  return -1;
}

static int vm_reserve_buf(Vm *vm, uint32_t need)
{
  uint32_t newcap;
  KVal *nb;
  if (need <= vm->buf_cap) return 0;
  newcap = vm->buf_cap ? vm->buf_cap : 8u;
  while (newcap < need) {
    if (newcap > 0x7fffffffu) {
      newcap = need;
      break;
    }
    newcap *= 2u;
  }
  if (vm->buf_cap == 0u) newcap = need > 8u ? need : 8u;
#if SIZE_MAX <= 0xffffffffu
  if ((uint64_t)newcap > (uint64_t)SIZE_MAX / (uint64_t)sizeof(KVal))
    return vm_error(vm, "scratch buffer too large");
#endif
  nb = (KVal *)realloc(vm->buf, (size_t)newcap * sizeof(KVal));
  if (nb == NULL)
    return vm_error(vm, "out of memory allocating VM scratch buffer");
  vm->buf = nb;
  vm->buf_cap = newcap;
  return 0;
}

static int read_val(Vm *vm, GuestFrame *f, uint32_t id, KVal *out)
{
  const VmProto *p = f->proto;
  if (id == 0u || id > p->nvalues)
    return vm_error_u(vm, "bad SSA value id ", id, "");
  if (id <= p->nconst) {
    uint64_t ci = (uint64_t)p->const_off + (uint64_t)(id - 1u);
    if (ci >= (uint64_t)vm->prog->nconsts)
      return vm_error_u(vm, "constant id out of range ", id, "");
    *out = vm->const_vals[(size_t)ci];
    return 0;
  }
  *out = f->slots[id];
  return 0;
}

static int write_val(Vm *vm, GuestFrame *f, uint32_t id, KVal value)
{
  const VmProto *p = f->proto;
  if (id == 0u || id > p->nvalues || id <= p->nconst)
    return vm_error_u(vm, "bad SSA destination id ", id, "");
  f->slots[id] = value;
  return 0;
}

static int vm_param_id(Vm *vm, const VmProto *p, uint32_t index,
                       uint32_t *out_id)
{
  if (index >= p->nparams) return vm_error(vm, "parameter index out of range");
  if ((uint64_t)p->params_off + (uint64_t)index >= (uint64_t)vm->prog->nparams)
    return vm_error(vm, "parameter slice out of range");
  *out_id = vm->prog->params[(size_t)p->params_off + (size_t)index];
  if (*out_id == 0u || *out_id > p->nvalues)
    return vm_error(vm, "bad parameter SSA id");
  return 0;
}

static void vm_pop_frame(Vm *vm)
{
  GuestFrame *f;
  if (vm->depth == 0u) return;
  f = &vm->frames[vm->depth - 1u];
  if (f->slots != NULL) {
    k_frame_leave(vm->ks, &f->root);
    free(f->slots);
  }
  memset(f, 0, sizeof(*f));
  vm->depth--;
}

static int vm_push_frame(Vm *vm, KVal funcv, uint32_t proto_id,
                         int32_t caller, uint8_t ret_mode, uint32_t ret_dst,
                         GuestFrame **out_frame)
{
  const VmProto *p;
  size_t nslots;
  KVal *slots;
  GuestFrame *f;

  if (proto_id >= vm->prog->nprotos)
    return vm_error_u(vm, "bad callee proto id ", proto_id, "");
  if (vm->depth >= vm->max_frames)
    return vm_error_u(vm, "guest call depth exceeded (limit ",
                      vm->max_frames, ")");
  p = &vm->prog->protos[proto_id];
  if (p->nvalues > 0x7fffffffu)
    return vm_error(vm, "prototype has too many SSA values");
  nslots = (size_t)p->nvalues + 1u;
  slots = (KVal *)malloc(nslots * sizeof(KVal));
  if (slots == NULL)
    return vm_error(vm, "out of memory allocating guest frame slots");

  f = &vm->frames[vm->depth];
  k_frame_enter(vm->ks, &f->root, slots, nslots);
  f->proto = p;
  f->proto_id = proto_id;
  f->slots = slots;
  f->block = 0u;
  f->instr = 0u;
  f->ret_dst = ret_dst;
  f->caller = caller;
  f->ret_mode = ret_mode;
  slots[0] = funcv;
  vm->depth++;
  vm->st.frames_pushed++;
  if ((uint64_t)vm->depth > vm->st.max_depth)
    vm->st.max_depth = (uint64_t)vm->depth;
  *out_frame = f;
  return 0;
}

static int vm_enter_block(Vm *vm, GuestFrame *f, uint32_t target,
                          uint32_t pred)
{
  const VmProgram *prog = vm->prog;
  const VmProto *p = f->proto;
  const VmBlock *blk;
  const VmPhi *phis;
  uint32_t i;

  if (target >= p->nblocks)
    return vm_error_u(vm, "bad block target ", target, "");
  if ((uint64_t)p->blocks_off + (uint64_t)target >= (uint64_t)prog->nblocks)
    return vm_error(vm, "block slice out of range");
  blk = &prog->blocks[(size_t)p->blocks_off + (size_t)target];
  if (blk->nphis > 0u) {
    if ((uint64_t)blk->phis_off + (uint64_t)blk->nphis >
        (uint64_t)prog->nphis)
      return vm_error(vm, "PHI slice out of range");
    if (vm_reserve_buf(vm, blk->nphis) != 0) return -1;
    phis = &prog->phis[(size_t)blk->phis_off];
    for (i = 0; i < blk->nphis; i++) {
      const VmPhi *phi = &phis[i];
      uint32_t j;
      int found = 0;
      if ((uint64_t)phi->args_off + (uint64_t)phi->nargs >
          (uint64_t)prog->nphiargs)
        return vm_error(vm, "PHI argument slice out of range");
      for (j = 0; j < phi->nargs; j++) {
        const VmPhiArg *arg = &prog->phiargs[(size_t)phi->args_off + j];
        if (arg->pred == pred) {
          if (read_val(vm, f, arg->val, &vm->buf[i]) != 0) return -1;
          found = 1;
          break;
        }
      }
      if (!found)
        return vm_error(vm, "PHI has no argument for predecessor");
    }
    /* Parallel copy: all sources were read into buf before any dst write. */
    for (i = 0; i < blk->nphis; i++) {
      const VmPhi *phi = &phis[i];
      if (write_val(vm, f, phi->dst, vm->buf[i]) != 0) return -1;
      vm->st.phi_exec++;
    }
  }
  f->block = target;
  f->instr = 0u;
  vm->st.blocks++;
  return 0;
}

static int vm_get_return_value(Vm *vm, GuestFrame *f, const VmTerm *term,
                               int have_multi, KVal multi, uint32_t nfixed,
                               uint32_t index, KVal *out)
{
  if (index < nfixed) {
    uint64_t vi = (uint64_t)term->vals_off + (uint64_t)index;
    if (vi >= (uint64_t)vm->prog->nretvals)
      return vm_error(vm, "RETURN value slice out of range");
    return read_val(vm, f, vm->prog->retvals[(size_t)vi], out);
  }
  if (!have_multi)
    return vm_error(vm, "RETURN value index out of range");
  *out = k_tuple_get(vm->ks, multi, index - nfixed);
  return 0;
}

static int vm_handle_return(Vm *vm, GuestFrame *f, const VmTerm *term)
{
  const VmProgram *prog = vm->prog;
  KVal multi = k_nil();
  KVal first = k_nil();
  int have_multi = 0;
  uint32_t nmulti = 0;
  uint32_t nfixed = term->nvals;
  uint32_t total;
  uint64_t total64;
  uint32_t i;

  if (term->multi != VM_NO_INDEX) {
    if (read_val(vm, f, term->multi, &multi) != 0) return -1;
    if (!k_is_tuple(multi))
      return vm_error(vm, "RETURN multi operand is not a tuple");
    have_multi = 1;
    nmulti = k_tuple_count(vm->ks, multi);
  }
  total64 = (uint64_t)nfixed + (uint64_t)nmulti;
  if (total64 > 0xffffffffu)
    return vm_error(vm, "too many return values");
  total = (uint32_t)total64;
  if (nfixed > 0u && (uint64_t)term->vals_off + (uint64_t)nfixed >
                     (uint64_t)prog->nretvals)
    return vm_error(vm, "RETURN value slice out of range");

  vm->st.returns++;
  vm->st.return_values += (uint64_t)total;
  if (total == 0u) vm->st.zero_returns++;
  if (total >= 2u) vm->st.multi_returns++;
  if ((uint64_t)total > vm->st.max_return_values)
    vm->st.max_return_values = (uint64_t)total;

  if (f->caller < 0) {
    if (total > vm->out_cap)
      return vm_error_u(vm, "return count ", total,
                        " exceeds CLI output capacity");
    for (i = 0; i < total; i++) {
      if (vm_get_return_value(vm, f, term, have_multi, multi, nfixed, i,
                              &vm->out[i]) != 0)
        return -1;
    }
    *vm->out_count = total;
    vm_pop_frame(vm);
    return 0;
  }

  {
    int32_t ci = f->caller;
    GuestFrame *cf;
    if (ci < 0 || (uint32_t)ci >= vm->depth || (uint32_t)ci != vm->depth - 2u)
      return vm_error(vm, "corrupt caller frame index");
    cf = &vm->frames[(uint32_t)ci];
    if (f->ret_mode == VM_RET_DISCARD) {
      vm_pop_frame(vm);
      return 0;
    }
    if (f->ret_mode == VM_RET_FIRST) {
      if (total > 0u) {
        if (vm_get_return_value(vm, f, term, have_multi, multi, nfixed, 0u,
                                &first) != 0)
          return -1;
      }
      if (write_val(vm, cf, f->ret_dst, first) != 0) return -1;
      vm_pop_frame(vm);
      return 0;
    }
    if (f->ret_mode == VM_RET_TUPLE) {
      KVal tup;
      if (f->ret_dst == 0u || f->ret_dst > cf->proto->nvalues ||
          f->ret_dst <= cf->proto->nconst)
        return vm_error(vm, "bad CALLM destination");
      if (total > 0u) {
        if (vm_reserve_buf(vm, total) != 0) return -1;
        for (i = 0; i < total; i++) {
          if (vm_get_return_value(vm, f, term, have_multi, multi, nfixed, i,
                                  &vm->buf[i]) != 0)
            return -1;
        }
      }
      /* Sources stay rooted in the callee/constant frames across allocation. */
      tup = k_tuple_new(vm->ks, total, total > 0u ? vm->buf : NULL);
      if (write_val(vm, cf, f->ret_dst, tup) != 0) return -1;
      vm_pop_frame(vm);
      return 0;
    }
    return vm_error(vm, "bad return mode");
  }
}

static int vm_step_instr(Vm *vm, GuestFrame *f, const VmInstr *ins)
{
  KState *ks = vm->ks;
  const VmProgram *prog = vm->prog;
  const VmProto *p = f->proto;
  KVal x = k_nil();
  KVal y = k_nil();
  KVal z = k_nil();
  KVal r = k_nil();
  uint32_t op = ins->op;

  vm->st.instrs++;
  switch (op) {
  case VM_OP_ADD:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_add(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_SUB:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_sub(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_MUL:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_mul(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_DIV:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_div(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_MOD:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_mod(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_CONCAT:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_concat(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_EQ:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_eq(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_NE:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_ne(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_LT:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_lt(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_LE:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_le(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_GT:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_gt(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_GE:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_ge(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_UNM:
    if (read_val(vm, f, ins->a, &x)) return -1;
    r = k_unm(ks, x);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_NOT:
    if (read_val(vm, f, ins->a, &x)) return -1;
    r = k_not(ks, x);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_LEN:
    if (read_val(vm, f, ins->a, &x)) return -1;
    r = k_len(ks, x);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_NEWTABLE:
    r = k_table_new(ks);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_GETTABLE:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    r = k_table_get(ks, x, y);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_SETTABLE:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y) ||
        read_val(vm, f, ins->c, &z))
      return -1;
    k_table_set(ks, x, y, z);
    return 0;
  case VM_OP_CELLNEW:
    if (read_val(vm, f, ins->a, &x)) return -1;
    r = k_cell_new(ks, x);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_CELLGET:
    if (read_val(vm, f, ins->a, &x)) return -1;
    if (!k_is_cell(x))
      return vm_error(vm, "CELLGET operand is not a cell");
    r = k_cell_get(ks, x);
    return write_val(vm, f, ins->dst, r);
  case VM_OP_CELLSET:
    if (read_val(vm, f, ins->a, &x) || read_val(vm, f, ins->b, &y)) return -1;
    if (!k_is_cell(x))
      return vm_error(vm, "CELLSET operand is not a cell");
    k_cell_set(ks, x, y);
    return 0;
  case VM_OP_GETUPVAL: {
    uint32_t idx = ins->a;
    if (idx == 0u || idx > p->nupvals)
      return vm_error(vm, "GETUPVAL index out of range");
    if (!k_is_func(f->slots[0]))
      return vm_error(vm, "current frame closure missing");
    if (k_func_proto(ks, f->slots[0]) != f->proto_id ||
        k_func_nupvals(ks, f->slots[0]) != p->nupvals)
      return vm_error(vm, "current frame closure does not match prototype");
    r = k_func_upval_cell(ks, f->slots[0], idx - 1u);
    if (!k_is_cell(r))
      return vm_error(vm, "closure upvalue is not a cell");
    r = k_cell_get(ks, r);
    return write_val(vm, f, ins->dst, r);
  }
  case VM_OP_SETUPVAL: {
    uint32_t idx = ins->a;
    if (idx == 0u || idx > p->nupvals)
      return vm_error(vm, "SETUPVAL index out of range");
    if (read_val(vm, f, ins->b, &x)) return -1;
    if (!k_is_func(f->slots[0]))
      return vm_error(vm, "current frame closure missing");
    if (k_func_proto(ks, f->slots[0]) != f->proto_id ||
        k_func_nupvals(ks, f->slots[0]) != p->nupvals)
      return vm_error(vm, "current frame closure does not match prototype");
    r = k_func_upval_cell(ks, f->slots[0], idx - 1u);
    if (!k_is_cell(r))
      return vm_error(vm, "closure upvalue is not a cell");
    k_cell_set(ks, r, x);
    return 0;
  }
  case VM_OP_CLOSURE: {
    uint32_t child_id = ins->a;
    uint32_t nsrcs = ins->nsrcs;
    uint32_t j;
    const VmProto *child;
    if (child_id >= prog->nprotos)
      return vm_error_u(vm, "CLOSURE child proto id out of range ", child_id,
                        "");
    child = &prog->protos[child_id];
    if (child->nupvals != nsrcs)
      return vm_error(vm, "CLOSURE source count does not match child upvals");
    if (nsrcs > 0u &&
        (uint64_t)ins->srcs_off + (uint64_t)nsrcs > (uint64_t)prog->nsrcs)
      return vm_error(vm, "CLOSURE source slice out of range");
    if (vm_reserve_buf(vm, nsrcs) != 0) return -1;
    for (j = 0; j < nsrcs; j++) {
      const VmClosureSrc *src = &prog->closuresrcs[(size_t)ins->srcs_off + j];
      if (src->kind == 0u) {
        if (read_val(vm, f, src->val, &vm->buf[j]) != 0) return -1;
        if (!k_is_cell(vm->buf[j]))
          return vm_error(vm, "CLOSURE local source is not a cell");
      } else if (src->kind == 1u) {
        uint32_t upidx = src->val;
        if (upidx == 0u || upidx > p->nupvals)
          return vm_error(vm, "CLOSURE upvalue index out of range");
        if (!k_is_func(f->slots[0]))
          return vm_error(vm, "current frame closure missing");
        if (k_func_proto(ks, f->slots[0]) != f->proto_id ||
            k_func_nupvals(ks, f->slots[0]) != p->nupvals)
          return vm_error(vm, "current frame closure does not match prototype");
        r = k_func_upval_cell(ks, f->slots[0], upidx - 1u);
        if (!k_is_cell(r))
          return vm_error(vm, "closure upvalue is not a cell");
        vm->buf[j] = r;
      } else {
        return vm_error(vm, "bad CLOSURE source kind");
      }
    }
    r = k_func_new(ks, child_id, nsrcs,
                   nsrcs > 0u ? vm->buf : NULL);
    return write_val(vm, f, ins->dst, r);
  }
  case VM_OP_CALL0:
  case VM_OP_CALL1:
  case VM_OP_CALLM: {
    uint32_t caller_index = vm->depth - 1u;
    GuestFrame *caller = &vm->frames[caller_index];
    GuestFrame *nf = NULL;
    uint32_t pid;
    const VmProto *cp;
    uint8_t mode = VM_RET_DISCARD;
    uint32_t dst = VM_NO_INDEX;
    uint32_t j;
    uint32_t pidx = 0u;
    KVal callee = k_nil();
    if (read_val(vm, f, ins->a, &callee) != 0) return -1;
    if (!k_is_func(callee))
      return vm_error(vm, "attempt to call a non-function value");
    pid = k_func_proto(ks, callee);
    if (pid >= prog->nprotos)
      return vm_error_u(vm, "callee proto id out of range ", pid, "");
    cp = &prog->protos[pid];
    if (k_func_nupvals(ks, callee) != cp->nupvals)
      return vm_error(vm, "callee closure upvals do not match prototype");
    if (op == VM_OP_CALL1) {
      mode = VM_RET_FIRST;
      dst = ins->dst;
    } else if (op == VM_OP_CALLM) {
      mode = VM_RET_TUPLE;
      dst = ins->dst;
    }
    if (op != VM_OP_CALL0) {
      if (dst == 0u || dst > p->nvalues || dst <= p->nconst)
        return vm_error(vm, "bad CALL destination");
    }
    if (ins->nargs > 0u &&
        (uint64_t)ins->args_off + (uint64_t)ins->nargs >
            (uint64_t)prog->ncallargs)
      return vm_error(vm, "CALL argument slice out of range");
    if (vm_push_frame(vm, callee, pid, (int32_t)caller_index, mode, dst,
                      &nf) != 0)
      return -1;
    for (j = 0; j < ins->nargs && pidx < cp->nparams; j++) {
      KVal arg = k_nil();
      uint32_t pid_dst = 0u;
      if (read_val(vm, caller, prog->callargs[(size_t)ins->args_off + j],
                   &arg) != 0)
        return -1;
      if (vm_param_id(vm, cp, pidx, &pid_dst) != 0) return -1;
      if (write_val(vm, nf, pid_dst, arg) != 0) return -1;
      pidx++;
    }
    if (ins->multi != VM_NO_INDEX && pidx < cp->nparams) {
      KVal tup = k_nil();
      uint32_t cnt;
      if (read_val(vm, caller, ins->multi, &tup) != 0) return -1;
      if (!k_is_tuple(tup))
        return vm_error(vm, "CALL multi argument is not a tuple");
      cnt = k_tuple_count(ks, tup);
      for (j = 0; j < cnt && pidx < cp->nparams; j++) {
        uint32_t pid_dst = 0u;
        if (vm_param_id(vm, cp, pidx, &pid_dst) != 0) return -1;
        if (write_val(vm, nf, pid_dst, k_tuple_get(ks, tup, j)) != 0)
          return -1;
        pidx++;
      }
    }
    if (vm_enter_block(vm, nf, 0u, VM_NO_INDEX) != 0) return -1;
    vm->st.calls++;
    return 0;
  }
  case VM_OP_TUPLEGET:
    if (read_val(vm, f, ins->a, &x)) return -1;
    if (!k_is_tuple(x))
      return vm_error(vm, "TUPLEGET operand is not a tuple");
    r = k_tuple_get(ks, x, ins->b);
    return write_val(vm, f, ins->dst, r);
  default:
    return vm_error_u(vm, "unsupported instruction opcode ", op, "");
  }
}

static int vm_step_term(Vm *vm, GuestFrame *f, const VmTerm *term)
{
  uint32_t op = term->op;
  switch (op) {
  case VM_OP_JMP: {
    uint32_t pred = f->block;
    return vm_enter_block(vm, f, term->a, pred);
  }
  case VM_OP_BR: {
    KVal cond = k_nil();
    uint32_t pred = f->block;
    uint32_t target;
    if (read_val(vm, f, term->a, &cond) != 0) return -1;
    target = k_truthy(cond) ? term->b : term->c;
    return vm_enter_block(vm, f, target, pred);
  }
  case VM_OP_RETURN:
    return vm_handle_return(vm, f, term);
  default:
    return vm_error_u(vm, "unsupported terminator opcode ", op, "");
  }
}

static int vm_execute(Vm *vm)
{
  const VmProgram *prog = vm->prog;
  while (vm->depth > 0u) {
    GuestFrame *f = &vm->frames[vm->depth - 1u];
    const VmProto *p = f->proto;
    const VmBlock *blk;
    if (f->block >= p->nblocks)
      return vm_error_u(vm, "bad current block ", f->block, "");
    if ((uint64_t)p->blocks_off + (uint64_t)f->block >=
        (uint64_t)prog->nblocks)
      return vm_error(vm, "current block slice out of range");
    blk = &prog->blocks[(size_t)p->blocks_off + (size_t)f->block];
    if (f->instr < blk->ninstrs) {
      const VmInstr *ins;
      if ((uint64_t)blk->instrs_off + (uint64_t)f->instr >=
          (uint64_t)prog->ninstrs)
        return vm_error(vm, "instruction slice out of range");
      ins = &prog->instrs[(size_t)blk->instrs_off + (size_t)f->instr];
      f->instr++;
      if (vm_step_instr(vm, f, ins) != 0) return -1;
    } else {
      const VmTerm *term;
      if (blk->term >= prog->nterms)
        return vm_error(vm, "terminator index out of range");
      term = &prog->terms[blk->term];
      if (vm_step_term(vm, f, term) != 0) return -1;
    }
  }
  return 0;
}

int lj3_seed_vm_run(KState *ks, const VmProgram *prog,
                    const KVal *args, uint32_t nargs,
                    KVal *out, uint32_t out_cap, uint32_t *out_count,
                    VmStats *stats, VmError *err)
{
  Vm vm;
  int rc = -1;
  uint32_t i;
  uint32_t entry_id;
  const VmProto *entry_proto;
  KVal entry_func;
  GuestFrame *entry_frame = NULL;

  memset(&vm, 0, sizeof(vm));
  if (err != NULL) err->msg[0] = '\0';
  if (out_count != NULL) *out_count = 0u;
  if (stats != NULL) memset(stats, 0, sizeof(*stats));

  if (ks == NULL || prog == NULL || out_count == NULL)
    return -1;
  if (nargs > 0u && args == NULL)
    return -1;
  if (out_cap > 0u && out == NULL)
    return -1;
  vm.ks = ks;
  vm.prog = prog;
  vm.out = out;
  vm.out_cap = out_cap;
  vm.out_count = out_count;
  vm.err = err;
  vm.max_frames = LJ3_VM_MAX_FRAMES;
  if (prog->version != VM_PROGRAM_VERSION) {
    vm_error_u(&vm, "unsupported guest program version ", prog->version, "");
    return -1;
  }
  if (prog->entry_proto >= prog->nprotos || prog->protos == NULL) {
    vm_error(&vm, "guest entry proto out of range");
    return -1;
  }
  entry_id = prog->entry_proto;
  entry_proto = &prog->protos[entry_id];
  if (entry_proto->nupvals != 0u) {
    vm_error(&vm, "entry prototype must have no upvalues");
    goto cleanup;
  }
  if (prog->nconsts > 0u && prog->consts == NULL) {
    vm_error(&vm, "constant table missing");
    goto cleanup;
  }
  if (prog->max_phis > 0u && prog->max_phis > 0x3fffffffu) {
    vm_error(&vm, "program PHI metadata out of range");
    goto cleanup;
  }

  vm.frames = (GuestFrame *)calloc(vm.max_frames, sizeof(GuestFrame));
  if (vm.frames == NULL) {
    vm_error(&vm, "out of memory allocating guest frame stack");
    goto cleanup;
  }
  if (vm_reserve_buf(&vm, prog->max_phis > 0u ? prog->max_phis : 1u) != 0)
    goto cleanup;

  if (prog->nconsts > 0u) {
    vm.const_vals = (KVal *)malloc((size_t)prog->nconsts * sizeof(KVal));
    if (vm.const_vals == NULL) {
      vm_error(&vm, "out of memory allocating constant pool");
      goto cleanup;
    }
    k_frame_enter(ks, &vm.const_frame, vm.const_vals, prog->nconsts);
    vm.const_frame_active = 1;
    for (i = 0; i < prog->nconsts; i++) {
      const VmConst *c = &prog->consts[i];
      KVal v = k_nil();
      if (c->kind == VM_CONST_NIL) {
        v = k_nil();
      } else if (c->kind == VM_CONST_FALSE) {
        v = k_bool(0);
      } else if (c->kind == VM_CONST_TRUE) {
        v = k_bool(1);
      } else if (c->kind == VM_CONST_NUM) {
        v = k_num_bits(c->num_bits);
      } else if (c->kind == VM_CONST_STR) {
        if ((uint64_t)c->str_off + (uint64_t)c->str_len >
                (uint64_t)prog->nstrdata ||
            prog->strdata == NULL) {
          vm_error(&vm, "string constant slice out of range");
          goto cleanup;
        }
        v = k_str_new(ks, (const char *)(prog->strdata + c->str_off),
                      (size_t)c->str_len);
      } else {
        vm_error_u(&vm, "bad constant kind ", c->kind, "");
        goto cleanup;
      }
      vm.const_vals[i] = v;
    }
  }

  entry_func = k_func_new(ks, entry_id, 0u, NULL);
  if (vm_push_frame(&vm, entry_func, entry_id, -1, VM_RET_DISCARD,
                    VM_NO_INDEX, &entry_frame) != 0)
    goto cleanup;
  for (i = 0; i < nargs && i < entry_proto->nparams; i++) {
    uint32_t pid = 0u;
    if (vm_param_id(&vm, entry_proto, i, &pid) != 0) goto cleanup;
    if (write_val(&vm, entry_frame, pid, args[i]) != 0) goto cleanup;
  }
  if (vm_enter_block(&vm, entry_frame, 0u, VM_NO_INDEX) != 0) goto cleanup;

  rc = vm_execute(&vm);

cleanup:
  while (vm.depth > 0u)
    vm_pop_frame(&vm);
  if (vm.const_frame_active) {
    k_frame_leave(ks, &vm.const_frame);
    vm.const_frame_active = 0;
  }
  if (stats != NULL) *stats = vm.st;
  free(vm.const_vals);
  free(vm.buf);
  free(vm.frames);
  return rc;
}

const char *lj3_seed_vm_op_name(uint32_t op)
{
  switch (op) {
  case VM_OP_ADD: return "ADD";
  case VM_OP_SUB: return "SUB";
  case VM_OP_MUL: return "MUL";
  case VM_OP_DIV: return "DIV";
  case VM_OP_MOD: return "MOD";
  case VM_OP_POW: return "POW";
  case VM_OP_CONCAT: return "CONCAT";
  case VM_OP_EQ: return "EQ";
  case VM_OP_NE: return "NE";
  case VM_OP_LT: return "LT";
  case VM_OP_LE: return "LE";
  case VM_OP_GT: return "GT";
  case VM_OP_GE: return "GE";
  case VM_OP_UNM: return "UNM";
  case VM_OP_NOT: return "NOT";
  case VM_OP_LEN: return "LEN";
  case VM_OP_TONUM: return "TONUM";
  case VM_OP_FORCMP: return "FORCMP";
  case VM_OP_TUPLEGET: return "TUPLEGET";
  case VM_OP_VARARG1: return "VARARG1";
  case VM_OP_VARARGM: return "VARARGM";
  case VM_OP_CELLNEW: return "CELLNEW";
  case VM_OP_CELLGET: return "CELLGET";
  case VM_OP_CELLSET: return "CELLSET";
  case VM_OP_GETGLOBAL: return "GETGLOBAL";
  case VM_OP_SETGLOBAL: return "SETGLOBAL";
  case VM_OP_GETUPVAL: return "GETUPVAL";
  case VM_OP_SETUPVAL: return "SETUPVAL";
  case VM_OP_GETTABLE: return "GETTABLE";
  case VM_OP_SETTABLE: return "SETTABLE";
  case VM_OP_NEWTABLE: return "NEWTABLE";
  case VM_OP_SETLISTM: return "SETLISTM";
  case VM_OP_CALL0: return "CALL0";
  case VM_OP_CALL1: return "CALL1";
  case VM_OP_CALLM: return "CALLM";
  case VM_OP_CLOSURE: return "CLOSURE";
  case VM_OP_JMP: return "JMP";
  case VM_OP_BR: return "BR";
  case VM_OP_RETURN: return "RETURN";
  case VM_OP_IDIV: return "IDIV";
  case VM_OP_BAND: return "BAND";
  case VM_OP_BOR: return "BOR";
  case VM_OP_BXOR: return "BXOR";
  case VM_OP_SHL: return "SHL";
  case VM_OP_SHR: return "SHR";
  case VM_OP_SAR: return "SAR";
  case VM_OP_BNOT: return "BNOT";
  case VM_OP_VARGT: return "VARGT";
  case VM_OP_TAILCALL: return "TAILCALL";
  default: return "?";
  }
}

static void dump_u32_opt(FILE *out, const char *name, uint32_t v)
{
  if (v == VM_NO_INDEX) return;
  fprintf(out, " %s=v%u", name, (unsigned)v);
}

void lj3_seed_vm_dump(FILE *out, const VmProgram *prog)
{
  uint32_t pi;
  if (out == NULL || prog == NULL) return;
  fprintf(out,
          "program version=%u entry=%u protos=%u consts=%u blocks=%u "
          "instrs=%u phis=%u phiargs=%u terms=%u nparams=%u callargs=%u "
          "retvals=%u srcs=%u strdata=%u childids=%u max_phis=%u\n",
          (unsigned)prog->version, (unsigned)prog->entry_proto,
          (unsigned)prog->nprotos, (unsigned)prog->nconsts,
          (unsigned)prog->nblocks, (unsigned)prog->ninstrs,
          (unsigned)prog->nphis, (unsigned)prog->nphiargs,
          (unsigned)prog->nterms, (unsigned)prog->nparams,
          (unsigned)prog->ncallargs, (unsigned)prog->nretvals,
          (unsigned)prog->nsrcs, (unsigned)prog->nstrdata,
          (unsigned)prog->nchildids, (unsigned)prog->max_phis);
  for (pi = 0; pi < prog->nprotos; pi++) {
    const VmProto *p = &prog->protos[pi];
    uint32_t bi;
    uint32_t ci;
    fprintf(out,
            "proto %u nparams=%u nconst=%u nvalues=%u nblocks=%u "
            "nupvals=%u nchildren=%u\n",
            (unsigned)pi, (unsigned)p->nparams, (unsigned)p->nconst,
            (unsigned)p->nvalues, (unsigned)p->nblocks,
            (unsigned)p->nupvals, (unsigned)p->nchildren);
    if (p->nconst > 0u) {
      fprintf(out, "  consts:");
      for (ci = 0; ci < p->nconst; ci++) {
        const VmConst *c = &prog->consts[(size_t)p->const_off + ci];
        fprintf(out, " k%u=", (unsigned)(ci + 1u));
        if (c->kind == VM_CONST_NIL) fprintf(out, "nil");
        else if (c->kind == VM_CONST_FALSE) fprintf(out, "false");
        else if (c->kind == VM_CONST_TRUE) fprintf(out, "true");
        else if (c->kind == VM_CONST_NUM)
          fprintf(out, "num[0x%016llx]",
                  (unsigned long long)c->num_bits);
        else if (c->kind == VM_CONST_STR) {
          uint32_t k;
          fprintf(out, "str[%u]=\"", (unsigned)c->str_len);
          for (k = 0; k < c->str_len; k++) {
            unsigned ch = prog->strdata[(size_t)c->str_off + k];
            if (ch >= 32u && ch <= 126u && ch != 34u && ch != 92u)
              fputc((int)ch, out);
            else
              fprintf(out, "\\x%02x", ch);
          }
          fputc('"', out);
        } else fprintf(out, "kind%u", (unsigned)c->kind);
      }
      fputc('\n', out);
    }
    if (p->nparams > 0u) {
      fprintf(out, "  params:");
      for (ci = 0; ci < p->nparams; ci++)
        fprintf(out, " v%u", (unsigned)prog->params[(size_t)p->params_off + ci]);
      fputc('\n', out);
    }
    for (bi = 0; bi < p->nblocks; bi++) {
      const VmBlock *blk =
          &prog->blocks[(size_t)p->blocks_off + (size_t)bi];
      uint32_t ii;
      uint32_t ti;
      fprintf(out, "  block %u phis=%u instrs=%u term=%u\n",
              (unsigned)bi, (unsigned)blk->nphis, (unsigned)blk->ninstrs,
              (unsigned)blk->term);
      for (ti = 0; ti < blk->nphis; ti++) {
        const VmPhi *phi = &prog->phis[(size_t)blk->phis_off + ti];
        uint32_t ai;
        fprintf(out, "    v%u = phi [", (unsigned)phi->dst);
        for (ai = 0; ai < phi->nargs; ai++) {
          const VmPhiArg *arg =
              &prog->phiargs[(size_t)phi->args_off + ai];
          fprintf(out, "%sb%u:v%u", ai ? ", " : "",
                  (unsigned)arg->pred, (unsigned)arg->val);
        }
        fprintf(out, "]\n");
      }
      for (ii = 0; ii < blk->ninstrs; ii++) {
        const VmInstr *ins =
            &prog->instrs[(size_t)blk->instrs_off + ii];
        fprintf(out, "    @%u ", (unsigned)ins->line);
        if (ins->dst != VM_NO_INDEX)
          fprintf(out, "v%u = ", (unsigned)ins->dst);
        fprintf(out, "%s", lj3_seed_vm_op_name(ins->op));
        dump_u32_opt(out, "a", ins->a);
        dump_u32_opt(out, "b", ins->b);
        dump_u32_opt(out, "c", ins->c);
        if (ins->nargs > 0u) {
          uint32_t ai;
          fprintf(out, " args[");
          for (ai = 0; ai < ins->nargs; ai++)
            fprintf(out, "%sv%u", ai ? "," : "",
                    (unsigned)prog->callargs[
                        (size_t)ins->args_off + ai]);
          fprintf(out, "]");
        }
        if (ins->multi != VM_NO_INDEX)
          fprintf(out, " multi=v%u", (unsigned)ins->multi);
        if (ins->nsrcs > 0u) {
          uint32_t si;
          fprintf(out, " srcs[");
          for (si = 0; si < ins->nsrcs; si++) {
            const VmClosureSrc *cs =
                &prog->closuresrcs[(size_t)ins->srcs_off + si];
            fprintf(out, "%sk%u:v%u", si ? "," : "",
                    (unsigned)cs->kind, (unsigned)cs->val);
          }
          fprintf(out, "]");
        }
        fputc('\n', out);
      }
      {
        const VmTerm *term = &prog->terms[blk->term];
        fprintf(out, "    @%u %s", (unsigned)term->line,
                lj3_seed_vm_op_name(term->op));
        if (term->op == VM_OP_JMP) {
          fprintf(out, " b%u", (unsigned)term->a);
        } else if (term->op == VM_OP_BR) {
          fprintf(out, " v%u ? b%u : b%u", (unsigned)term->a,
                  (unsigned)term->b, (unsigned)term->c);
        } else if (term->op == VM_OP_RETURN) {
          uint32_t vi;
          fprintf(out, " vals[");
          for (vi = 0; vi < term->nvals; vi++)
            fprintf(out, "%sv%u", vi ? "," : "",
                    (unsigned)prog->retvals[
                        (size_t)term->vals_off + vi]);
          fprintf(out, "]");
          if (term->multi != VM_NO_INDEX)
            fprintf(out, " multi=v%u", (unsigned)term->multi);
        } else {
          fprintf(out, " a=%u b=%u c=%u", (unsigned)term->a,
                  (unsigned)term->b, (unsigned)term->c);
        }
        fputc('\n', out);
      }
    }
  }
}
