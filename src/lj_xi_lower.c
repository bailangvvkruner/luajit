/*
** XI-SSA lowering and verification (M0 subset).
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Lowers official GCproto bytecode into a per-function CFG-SSA IR with
** predecessor-indexed PHIs, dominance/use checks, source map and strict
** whitelist validation. No GC pointers are stored in the IR.
*/

#define lj_xi_lower_c
#define LUA_CORE

#include <stdio.h>
#include <string.h>

#include "lj_obj.h"
#include "lj_gc.h"
#include "lj_err.h"
#include "lj_bc.h"
#include "lj_debug.h"
#include "lj_state.h"
#include "lj_jit.h"
#include "lj_dispatch.h"
#include "lj_xi.h"

/* -- Small helpers ------------------------------------------------------- */

static void xierr(char *err, size_t errsz, const char *msg)
{
  if (err && errsz) {
    size_t n = strlen(msg);
    if (n >= errsz) n = errsz-1;
    memcpy(err, msg, n);
    err[n] = '\0';
  }
}

/* Return the canonical pre-JIT bytecode instruction for verification and
** lowering. LuaJIT patches root trace entry/loop opcodes in place; the
** original instruction is recoverable from the owning trace's startins.
** Unresolved raw patches are returned unchanged so callers fail closed.
*/
BCIns lj_xi_norm_bc(lua_State *L, GCproto *pt, BCPos i)
{
  BCIns ins = proto_bc(pt)[i];
  BCOp op = bc_op(ins);
  switch (op) {
  case BC_IFUNCF:
    return (BCIns)((ins & ~(BCIns)0xffu) | (BCIns)BC_FUNCF);
  case BC_IFUNCV:
    return (BCIns)((ins & ~(BCIns)0xffu) | (BCIns)BC_FUNCV);
  case BC_IFORL:
    return (BCIns)((ins & ~(BCIns)0xffu) | (BCIns)BC_FORL);
  case BC_IITERL:
    return (BCIns)((ins & ~(BCIns)0xffu) | (BCIns)BC_ITERL);
  case BC_ILOOP:
    return (BCIns)((ins & ~(BCIns)0xffu) | (BCIns)BC_LOOP);
  case BC_JFORI:
    return (BCIns)((ins & ~(BCIns)0xffu) | (BCIns)BC_FORI);
  case BC_JFUNCF: case BC_JFUNCV: case BC_JFORL: case BC_JITERL:
  case BC_JLOOP: {
#if LJ_HASJIT
    uint32_t tn = bc_d(ins);
    jit_State *J = G2J(G(L));
    if (tn > 0 && (MSize)tn < J->sizetrace && gcref(J->trace[tn]) != NULL) {
      GCtrace *T = traceref(J, tn);
      if (mref(T->startpc, const BCIns) == &proto_bc(pt)[i])
	return T->startins;
    }
#endif
    if (op == BC_JFUNCF)
      return (BCIns)((ins & ~(BCIns)0xffu) | (BCIns)BC_FUNCF);
    if (op == BC_JFUNCV)
      return (BCIns)((ins & ~(BCIns)0xffu) | (BCIns)BC_FUNCV);
    return ins;  /* unresolved patch: retain raw opcode */
  }
  default:
    return ins;
  }
}


static size_t xi_align_pos(size_t pos)
{
  return (pos + 7u) & ~(size_t)7u;
}

/* -- Temporary vectors (Lua allocator accounted) ------------------------- */

typedef struct XIVec {
  void *p;
  uint32_t n;
  uint32_t cap;
  size_t esz;
} XIVec;

static void xivec_init(XIVec *v, size_t esz)
{
  v->p = NULL; v->n = 0; v->cap = 0; v->esz = esz;
}

static void xivec_free(lua_State *L, XIVec *v)
{
  if (v->p) {
    lj_mem_free(G(L), v->p, (size_t)v->cap * v->esz);
    v->p = NULL; v->n = v->cap = 0;
  }
}

static int xivec_reserve(lua_State *L, XIVec *v, uint32_t need,
			 uint32_t max, char *err, size_t errsz)
{
  if (need <= v->cap) return 1;
  if (need > max) {
    xierr(err, errsz, "XI IR limit exceeded");
    return 0;
  }
  {
    uint32_t ncap = v->cap ? v->cap : 8;
    while (ncap < need) {
      if (ncap > max/2) { ncap = max; break; }
      ncap *= 2;
    }
    if (ncap < need) ncap = need;
    v->p = lj_mem_realloc(L, v->p,
			  (GCSize)v->cap * v->esz,
			  (GCSize)ncap * v->esz);
    v->cap = ncap;
  }
  return 1;
}

static void *xivec_push(lua_State *L, XIVec *v, uint32_t max,
			char *err, size_t errsz)
{
  void *p;
  if (!xivec_reserve(L, v, v->n+1, max, err, errsz)) return NULL;
  p = (char *)v->p + (size_t)v->n * v->esz;
  v->n++;
  memset(p, 0, v->esz);
  return p;
}

/* -- Intermediate CFG representation ------------------------------------- */

typedef enum {
  BK_PRE = 0,
  BK_BC,
  BK_COPY
} BKKind;

typedef enum {
  BT_BR = 0,
  BT_COMPARE,
  BT_TEST,
  BT_RET0,
  BT_RET1,
  BT_RETN,
  BT_BOUNDARY
} BTerm;

typedef struct FBlock {
  uint32_t start_pc;
  uint32_t end_pc;
  uint8_t kind;
  uint8_t term;
  uint8_t term_op;
  uint8_t pad;
  uint32_t copy_dst;
  uint32_t copy_src;
  uint32_t copy_pc;
  uint32_t nsucc;
  uint32_t target_pc[2];
  int32_t direct[2];
  uint32_t succ[2];
  uint32_t succ_pred[2];
  uint32_t first_pred;
  uint32_t npreds;
  uint32_t first_phi;
  uint32_t nphis;
} FBlock;

typedef struct TPhi {
  uint32_t def;
  uint32_t arg_first;
  uint32_t nargs;
  uint32_t slot;
} TPhi;

typedef struct TUndo {
  uint32_t slot;
  uint32_t old;
} TUndo;

typedef struct TBlockOut {
  XIVec ins;
} TBlockOut;

typedef struct LowerCtx {
  lua_State *L;
  GCproto *pt;
  const BCIns *bc;
  uint32_t nbc;
  uint32_t nslots;
  uint32_t nparams;
  char *err;
  size_t errsz;

  FBlock *blocks;
  uint32_t nblocks;
  XIVec phis;		/* TPhi */
  XIVec phiargs;	/* uint32_t */
  uint32_t *preds;
  uint32_t npreds;
  XIVec consts;		/* XIConst */
  XIVec opargs;		/* uint32_t CALL/RETN operand defs */
  XIVec defslots;	/* XIDefSlot, one per SSA def */
  XIVec undo;		/* TUndo */
  TBlockOut *out;

  uint32_t *idom;
  uint32_t *current_def;
  uint32_t ndefs;
  uint32_t nphis;
  uint32_t total_insns;
  int failed;
  int m11;
  int v6;
  int v7;
  const XICallFrameReq *cfreq;
} LowerCtx;

static void lower_seterr(LowerCtx *c, const char *msg)
{
  if (!c->failed) {
    c->failed = 1;
    xierr(c->err, c->errsz, msg);
  }
}

static int32_t xi_debug_line(GCproto *pt, uint32_t pc)
{
  BCLine l;
  if (pc > pt->sizebc) return 0;
  l = lj_debug_line(pt, (BCPos)pc);
  return (int32_t)l;
}

static uint32_t xi_new_def(LowerCtx *c)
{
  XIDefSlot *ds;
  if (c->ndefs >= LXIR_MAX_DEFS) {
    lower_seterr(c, "XI def limit exceeded");
    return XI_NODEF;
  }
  ds = (XIDefSlot *)xivec_push(c->L, &c->defslots, LXIR_MAX_DEFS,
			       c->err, c->errsz);
  if (!ds) { c->failed = 1; return XI_NODEF; }
  ds->slot = XI_NOSLOT;
  ds->nslots = 0;
  return c->ndefs++;
}

static void xi_set_defslot(LowerCtx *c, uint32_t def, uint32_t slot,
			   uint32_t nslots)
{
  if (def >= c->defslots.n) {
    lower_seterr(c, "internal defslot index error");
    return;
  }
  ((XIDefSlot *)c->defslots.p)[def].slot = slot;
  ((XIDefSlot *)c->defslots.p)[def].nslots = nslots;
}

static int xi_emit(LowerCtx *c, uint32_t b, uint32_t op, uint32_t def,
		   uint32_t a, uint32_t bb, uint32_t imm, uint32_t srcpc)
{
  XIInsn *in;
  TBlockOut *o;
  if (c->failed) return 0;
  if (b >= c->nblocks) {
    lower_seterr(c, "invalid XI block");
    return 0;
  }
  if (c->total_insns >= LXIR_MAX_INSNS) {
    lower_seterr(c, "XI instruction limit exceeded");
    return 0;
  }
  o = &c->out[b];
  in = (XIInsn *)xivec_push(c->L, &o->ins, LXIR_MAX_INSNS,
			    c->err, c->errsz);
  if (!in) { c->failed = 1; return 0; }
  in->op = op;
  in->def = def;
  in->a = a;
  in->b = bb;
  in->imm = imm;
  in->srcpc = srcpc;
  in->line = xi_debug_line(c->pt, srcpc);
  c->total_insns++;
  return 1;
}

static int xi_set_slot(LowerCtx *c, uint32_t slot, uint32_t def)
{
  TUndo *u;
  if (c->failed) return 0;
  if (slot >= c->nslots) {
    lower_seterr(c, "XI slot out of range");
    return 0;
  }
  u = (TUndo *)xivec_push(c->L, &c->undo, LXIR_MAX_DEFS,
			  c->err, c->errsz);
  if (!u) { c->failed = 1; return 0; }
  u->slot = slot;
  u->old = c->current_def[slot];
  c->current_def[slot] = def;
  return 1;
}

static uint32_t xi_emit_const(LowerCtx *c, uint32_t b, uint8_t tag,
			      lua_Number num, uint32_t srcpc)
{
  XIConst *k;
  uint32_t idx, def;
  if (c->failed) return XI_NODEF;
  k = (XIConst *)xivec_push(c->L, &c->consts, LXIR_MAX_CONSTS,
			    c->err, c->errsz);
  if (!k) { c->failed = 1; return XI_NODEF; }
  idx = c->consts.n - 1;
  k->tag = tag;
  k->pad[0] = k->pad[1] = k->pad[2] = 0;
  k->idx = 0;
  k->num = num;
  def = xi_new_def(c);
  if (def == XI_NODEF) return XI_NODEF;
  if (!xi_emit(c, b, XI_OP_CONST, def, XI_NODEF, XI_NODEF, idx, srcpc))
    return XI_NODEF;
  return def;
}

static uint32_t xi_emit_const_str(LowerCtx *c, uint32_t b, uint32_t kgc,
				  uint32_t srcpc)
{
  XIConst *k;
  uint32_t idx, def;
  if (c->failed) return XI_NODEF;
  k = (XIConst *)xivec_push(c->L, &c->consts, LXIR_MAX_CONSTS,
			    c->err, c->errsz);
  if (!k) { c->failed = 1; return XI_NODEF; }
  idx = c->consts.n - 1;
  k->tag = XI_C_STR;
  k->pad[0] = k->pad[1] = k->pad[2] = 0;
  k->idx = kgc;
  k->num = (lua_Number)0;
  def = xi_new_def(c);
  if (def == XI_NODEF) return XI_NODEF;
  if (!xi_emit(c, b, XI_OP_CONST, def, XI_NODEF, XI_NODEF, idx, srcpc))
    return XI_NODEF;
  return def;
}

static int xi_knum(GCproto *pt, uint32_t idx, lua_Number *out,
		   char *err, size_t errsz)
{
  cTValue *tv;
  if (idx >= pt->sizekn) {
    xierr(err, errsz, "constant index out of range");
    return 0;
  }
  tv = proto_knumtv(pt, idx);
  if (tvisint(tv)) {
    *out = (lua_Number)intV(tv);
    return 1;
  }
  if (tvisnum(tv)) {
    *out = numV(tv);
    return 1;
  }
  xierr(err, errsz, "unsupported non-number constant");
  return 0;
}

static int xi_kstr(GCproto *pt, uint32_t idx, char *err, size_t errsz)
{
  GCobj *o;
  if (idx >= pt->sizekgc) {
    xierr(err, errsz, "string constant index out of range");
    return 0;
  }
  o = xi_kgc(pt, idx);
  if (o->gch.gct != ~LJ_TSTR) {
    xierr(err, errsz, "constant is not a string");
    return 0;
  }
  return 1;
}

static int xi_ktab(GCproto *pt, uint32_t idx, char *err, size_t errsz)
{
  GCobj *o;
  if (idx >= pt->sizekgc) {
    xierr(err, errsz, "table constant index out of range");
    return 0;
  }
  o = xi_kgc(pt, idx);
  if (o->gch.gct != ~LJ_TTAB) {
    xierr(err, errsz, "constant is not a table template");
    return 0;
  }
  return 1;
}

static int xi_check_tnew(uint32_t d, char *err, size_t errsz)
{
  uint32_t asize = XI_TNEW_ASIZE(d);
  uint32_t hbits = XI_TNEW_HBITS(d);
  if (asize > LJ_MAX_ASIZE || hbits > LJ_MAX_HBITS) {
    xierr(err, errsz, "bad TNEW size encoding");
    return 0;
  }
  return 1;
}

static int xi_is_compare(BCOp op)
{
  switch (op) {
  case BC_ISLT: case BC_ISGE: case BC_ISLE: case BC_ISGT:
  case BC_ISEQV: case BC_ISNEV: case BC_ISEQS: case BC_ISNES:
  case BC_ISEQN: case BC_ISNEN:
  case BC_ISEQP: case BC_ISNEP:
    return 1;
  default:
    return 0;
  }
}

static int xi_is_test(BCOp op)
{
  return op == BC_IST || op == BC_ISF || op == BC_ISTC || op == BC_ISFC;
}

static int xi_op_supported(BCOp op)
{
  switch (op) {
  case BC_MOV: case BC_NOT: case BC_UNM:
  case BC_KSHORT: case BC_KNUM: case BC_KPRI: case BC_KNIL:
  case BC_KSTR:
  case BC_UGET:
  case BC_CALL:
  case BC_TNEW: case BC_TDUP:
  case BC_TGETV: case BC_TGETS: case BC_TGETB:
  case BC_TSETV: case BC_TSETS: case BC_TSETB:
  case BC_ADDVN: case BC_SUBVN: case BC_MULVN: case BC_DIVVN:
  case BC_MODVN:
  case BC_ADDNV: case BC_SUBNV: case BC_MULNV: case BC_DIVNV:
  case BC_MODNV:
  case BC_ADDVV: case BC_SUBVV: case BC_MULVV: case BC_DIVVV:
  case BC_MODVV:
  case BC_LOOP: case BC_JMP:
  case BC_RET: case BC_RET0: case BC_RET1:
  case BC_ISLT: case BC_ISGE: case BC_ISLE: case BC_ISGT:
  case BC_ISEQV: case BC_ISNEV: case BC_ISEQS: case BC_ISNES:
  case BC_ISEQN: case BC_ISNEN:
  case BC_ISEQP: case BC_ISNEP:
  case BC_IST: case BC_ISF: case BC_ISTC: case BC_ISFC:
    return 1;
  default:
    return 0;
  }
}

/* V6 M12-S2 accepts only the existing non-allocating pure subset plus the
** guarded LEN/CAT fast paths. Allocation, table stores, calls, upvalue stores
** and other effect paths are rejected fail-closed before any effect.
*/
static int xi_op_supported_v6(BCOp op)
{
  switch (op) {
  case BC_MOV: case BC_NOT: case BC_UNM:
  case BC_KSHORT: case BC_KNUM: case BC_KPRI: case BC_KNIL:
  case BC_KSTR:
  case BC_UGET:
  case BC_TGETV: case BC_TGETS: case BC_TGETB:
  case BC_ADDVN: case BC_SUBVN: case BC_MULVN: case BC_DIVVN:
  case BC_MODVN:
  case BC_ADDNV: case BC_SUBNV: case BC_MULNV: case BC_DIVNV:
  case BC_MODNV:
  case BC_ADDVV: case BC_SUBVV: case BC_MULVV: case BC_DIVVV:
  case BC_MODVV:
  case BC_LOOP: case BC_JMP:
  case BC_RET: case BC_RET0: case BC_RET1:
  case BC_ISLT: case BC_ISGE: case BC_ISLE: case BC_ISGT:
  case BC_ISEQV: case BC_ISNEV: case BC_ISEQS: case BC_ISNES:
  case BC_ISEQN: case BC_ISNEN:
  case BC_ISEQP: case BC_ISNEP:
  case BC_IST: case BC_ISF: case BC_ISTC: case BC_ISFC:
  case BC_LEN: case BC_CAT:
    return 1;
  default:
    return 0;
  }
}

/* M13-S1 v7 boundary bytecodes: every effect/call/return/vararg/upvalue
** write and every non-modeled control/effect operation is an exact-PC
** block-exit handoff to the official VM. LXIR never executes these
** operations or synthesizes their result ranges.
*/
static int xi_is_v7_boundary_op(BCOp op)
{
  switch (op) {
  case BC_CALL: case BC_CALLM: case BC_CALLT: case BC_CALLMT:
  case BC_VARG:
  case BC_USETV: case BC_USETS: case BC_USETN: case BC_USETP:
  case BC_TNEW: case BC_TDUP:
  case BC_GGET: case BC_GSET:
  case BC_TGETR: case BC_TSETV: case BC_TSETS: case BC_TSETB:
  case BC_TSETM: case BC_TSETR:
  case BC_CAT:
  case BC_FNEW: case BC_UCLO:
  case BC_ITERC: case BC_ITERN: case BC_ISNEXT:
  case BC_FORI: case BC_FORL: case BC_ITERL:
  case BC_RETM: case BC_RET: case BC_RET0: case BC_RET1:
  case BC_POW: case BC_IDIV: case BC_COMPOUND:
  case BC_BNOT: case BC_BAND: case BC_BOR: case BC_BXOR:
  case BC_BSHL: case BC_BSHR: case BC_BSAR:
  case BC_ISTYPE: case BC_ISNUM:
    return 1;
  default:
    return 0;
  }
}

/* Control-transfer boundaries have no single linear continuation PC in the
** current frame. Their continuation metadata is the explicit opaque sentinel.
*/
static int xi_is_v7_nonlinear_boundary(BCOp op)
{
  switch (op) {
  case BC_CALLT: case BC_CALLMT:
  case BC_RETM: case BC_RET: case BC_RET0: case BC_RET1:
  case BC_UCLO: case BC_FORI: case BC_FORL:
  case BC_ITERL: case BC_ISNEXT: case BC_ITERN:
    return 1;
  default:
    return 0;
  }
}

static uint32_t xi_m13s1_bc_cont(BCOp op, uint32_t pc, uint32_t nbc)
{
  if (op == BC_CALLT || op == BC_CALLMT || bc_isret(op))
    return 0u;
  if (xi_is_v7_nonlinear_boundary(op))
    return XI_NO_EFFECT_PC;
  return pc + 1u < nbc ? pc + 1u : 0u;
}

static int xi_op_supported_v7(BCOp op)
{
  switch (op) {
  case BC_MOV: case BC_NOT: case BC_UNM:
  case BC_KSHORT: case BC_KNUM: case BC_KPRI: case BC_KNIL:
  case BC_KSTR:
  case BC_UGET:
  case BC_TGETV: case BC_TGETS: case BC_TGETB:
  case BC_ADDVN: case BC_SUBVN: case BC_MULVN: case BC_DIVVN:
  case BC_MODVN:
  case BC_ADDNV: case BC_SUBNV: case BC_MULNV: case BC_DIVNV:
  case BC_MODNV:
  case BC_ADDVV: case BC_SUBVV: case BC_MULVV: case BC_DIVVV:
  case BC_MODVV:
  case BC_LOOP: case BC_JMP:
  case BC_ISLT: case BC_ISGE: case BC_ISLE: case BC_ISGT:
  case BC_ISEQV: case BC_ISNEV: case BC_ISEQS: case BC_ISNES:
  case BC_ISEQN: case BC_ISNEN:
  case BC_ISEQP: case BC_ISNEP:
  case BC_IST: case BC_ISF: case BC_ISTC: case BC_ISFC:
  case BC_LEN:
    return 1;
  default:
    return xi_is_v7_boundary_op(op);
  }
}

static int xi_op_allowed(LowerCtx *c, BCOp op)
{
  if (c->v7) return xi_op_supported_v7(op);
  return c->v6 ? xi_op_supported_v6(op) : xi_op_supported(op);
}

static int xi_jmp_target(LowerCtx *c, uint32_t pc, uint32_t *out)
{
  int64_t t = (int64_t)pc + 1 + (int64_t)bc_j(c->bc[pc]);
  if (t < 1 || t >= (int64_t)c->nbc) {
    xierr(c->err, c->errsz, "jump target out of range");
    return 0;
  }
  *out = (uint32_t)t;
  return 1;
}

static int xi_check_slot(LowerCtx *c, uint32_t slot)
{
  if (slot >= c->nslots) {
    xierr(c->err, c->errsz, "register operand out of range");
    return 0;
  }
  return 1;
}

static int xi_validate_data(LowerCtx *c, uint32_t pc, BCIns ins)
{
  BCOp op = bc_op(ins);
  uint32_t a = bc_a(ins), b = bc_b(ins), cc = bc_c(ins), d = bc_d(ins);
  lua_Number num;
  if (op >= BC_ADDVN && op <= BC_MODVN) {
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_knum(c->pt, cc, &num, c->err, c->errsz);
  }
  if (op >= BC_ADDNV && op <= BC_MODNV) {
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_knum(c->pt, cc, &num, c->err, c->errsz);
  }
  if (op >= BC_ADDVV && op <= BC_MODVV) {
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_check_slot(c, cc);
  }
  switch (op) {
  case BC_MOV: case BC_NOT: case BC_UNM:
    return xi_check_slot(c, a) && xi_check_slot(c, d);
  case BC_KSHORT:
    return xi_check_slot(c, a);
  case BC_KNUM:
    return xi_check_slot(c, a) &&
	   xi_knum(c->pt, d, &num, c->err, c->errsz);
  case BC_KSTR:
    return xi_check_slot(c, a) &&
	   xi_kstr(c->pt, d, c->err, c->errsz);
  case BC_KPRI:
    if (d > 2) { xierr(c->err, c->errsz, "bad KPRI constant"); return 0; }
    return xi_check_slot(c, a);
  case BC_TNEW:
    return xi_check_slot(c, a) &&
	   xi_check_tnew(d, c->err, c->errsz);
  case BC_TDUP:
    return xi_check_slot(c, a) &&
	   xi_ktab(c->pt, d, c->err, c->errsz);
  case BC_UGET:
    if (d >= c->pt->sizeuv) {
      xierr(c->err, c->errsz, "upvalue index out of range");
      return 0;
    }
    return xi_check_slot(c, a);
  case BC_LEN:
    return xi_check_slot(c, a) && xi_check_slot(c, d);
  case BC_CAT:
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_check_slot(c, cc) && b < cc;
  case BC_USETV:
    if (a >= c->pt->sizeuv) {
      xierr(c->err, c->errsz, "upvalue index out of range");
      return 0;
    }
    return xi_check_slot(c, d);
  case BC_USETS:
    if (a >= c->pt->sizeuv) {
      xierr(c->err, c->errsz, "upvalue index out of range");
      return 0;
    }
    return xi_kstr(c->pt, d, c->err, c->errsz);
  case BC_USETN:
    if (a >= c->pt->sizeuv) {
      xierr(c->err, c->errsz, "upvalue index out of range");
      return 0;
    }
    return xi_knum(c->pt, d, &num, c->err, c->errsz);
  case BC_USETP:
    if (a >= c->pt->sizeuv) {
      xierr(c->err, c->errsz, "upvalue index out of range");
      return 0;
    }
    if (d > 2) {
      xierr(c->err, c->errsz, "bad USETP constant");
      return 0;
    }
    return 1;
  case BC_CALL: {
    uint32_t nb = bc_b(ins), nc = bc_c(ins);
    uint32_t nargs, argbase;
    if (nb != 1 && nb != 2) {
      xierr(c->err, c->errsz, "unsupported CALL result count");
      return 0;
    }
    if (nc < 1) {
      xierr(c->err, c->errsz, "unsupported CALL argument count");
      return 0;
    }
    nargs = nc - 1;
    if (!xi_check_slot(c, a)) return 0;
    argbase = a + 1 + LJ_FR2;
    if (argbase > c->nslots ||
	(nargs > 0 &&
	 (nargs > c->nslots || argbase >= c->nslots ||
	  nargs > c->nslots - argbase))) {
      xierr(c->err, c->errsz, "CALL argument slots out of range");
      return 0;
    }
    return 1;
  }
  case BC_TGETV:
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_check_slot(c, cc);
  case BC_TGETS:
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_kstr(c->pt, cc, c->err, c->errsz);
  case BC_TGETB:
    return xi_check_slot(c, a) && xi_check_slot(c, b);
  case BC_TSETV:
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_check_slot(c, cc);
  case BC_TSETS:
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_kstr(c->pt, cc, c->err, c->errsz);
  case BC_TSETB:
    return xi_check_slot(c, a) && xi_check_slot(c, b);
  case BC_KNIL:
    if (a > d || d >= c->nslots) {
      xierr(c->err, c->errsz, "bad KNIL range");
      return 0;
    }
    return 1;
  case BC_LOOP:
    return 1;
  default:
    xierr(c->err, c->errsz, "bad data opcode");
    return 0;
  }
}

static int xi_validate_term(LowerCtx *c, uint32_t pc, BCIns ins,
			    uint32_t *taken_pc, uint32_t *fall_pc)
{
  BCOp op = bc_op(ins);
  lua_Number num;
  if (xi_is_compare(op)) {
    uint32_t a = bc_a(ins), d = bc_d(ins);
    if (pc+1 >= c->nbc || bc_op(c->bc[pc+1]) != BC_JMP) {
      xierr(c->err, c->errsz, "comparison without paired JMP");
      return 0;
    }
    if (!xi_jmp_target(c, pc+1, taken_pc)) return 0;
    if (pc+2 >= c->nbc) {
      xierr(c->err, c->errsz, "comparison fallthrough out of range");
      return 0;
    }
    *fall_pc = pc+2;
    if (!xi_check_slot(c, a)) return 0;
    switch (op) {
    case BC_ISLT: case BC_ISGE: case BC_ISLE: case BC_ISGT:
    case BC_ISEQV: case BC_ISNEV:
      return xi_check_slot(c, d);
    case BC_ISEQS: case BC_ISNES:
      return xi_kstr(c->pt, d, c->err, c->errsz);
    case BC_ISEQN: case BC_ISNEN:
      return xi_knum(c->pt, d, &num, c->err, c->errsz);
    case BC_ISEQP: case BC_ISNEP:
      if (d > 2) { xierr(c->err, c->errsz, "bad priority constant"); return 0; }
      return 1;
    default:
      break;
    }
    return 0;
  }
  if (xi_is_test(op)) {
    uint32_t a = bc_a(ins), d = bc_d(ins);
    if (pc+1 >= c->nbc || bc_op(c->bc[pc+1]) != BC_JMP) {
      xierr(c->err, c->errsz, "test without paired JMP");
      return 0;
    }
    if (!xi_jmp_target(c, pc+1, taken_pc)) return 0;
    if (pc+2 >= c->nbc) {
      xierr(c->err, c->errsz, "test fallthrough out of range");
      return 0;
    }
    *fall_pc = pc+2;
    if (!xi_check_slot(c, d)) return 0;
    if ((op == BC_ISTC || op == BC_ISFC) && a != NO_REG) {
      if (!xi_check_slot(c, a)) return 0;
    }
    return 1;
  }
  if (op == BC_JMP) {
    if (!xi_jmp_target(c, pc, taken_pc)) return 0;
    *fall_pc = 0;  /* no fallthrough */
    return 1;
  }
  if (op == BC_RET0) {
    *taken_pc = *fall_pc = 0;
    return 1;
  }
  if (op == BC_RET1) {
    if (!xi_check_slot(c, bc_a(ins))) return 0;
    *taken_pc = *fall_pc = 0;
    return 1;
  }
  if (op == BC_RET) {
    uint32_t a = bc_a(ins), d = bc_d(ins);
    if (d < 1) {
      xierr(c->err, c->errsz, "bad RET result count");
      return 0;
    }
    {
      uint32_t n = d - 1;
      if (n > c->nslots ||
	  (n > 0 && (a >= c->nslots || n > c->nslots - a))) {
	xierr(c->err, c->errsz, "RET result slots out of range");
	return 0;
      }
    }
    *taken_pc = *fall_pc = 0;
    return 1;
  }
  xierr(c->err, c->errsz, "bad terminator opcode");
  return 0;
}

static int xi_validate_boundary_v7(LowerCtx *c, uint32_t pc, BCIns ins)
{
  BCOp op = bc_op(ins);
  uint32_t a = bc_a(ins), b = bc_b(ins), cc = bc_c(ins), d = bc_d(ins);
  uint32_t nargs, argbase, nres;
  switch (op) {
  case BC_CALL: case BC_CALLM:
    if (!xi_check_slot(c, a)) return 0;
    /* B = nresults+1: 0=dynamic multret, 1=zero, 2=one, >2=fixed multi. */
    if (b >= 2) {
      nres = b - 1;
      if (nres > c->nslots - a) {
	xierr(c->err, c->errsz, "CALL result slots out of range");
	return 0;
      }
    }
    if (op == BC_CALLM) return 1;  /* Dynamic argument top: opaque. */
    if (cc == 0) return 1;  /* Dynamic multi-argument span: opaque. */
    nargs = cc - 1; argbase = a + 1 + LJ_FR2;
    if (argbase > c->nslots ||
	(nargs > 0 && (argbase >= c->nslots ||
		      nargs > c->nslots - argbase))) {
      xierr(c->err, c->errsz, "CALL argument slots out of range");
      return 0;
    }
    return 1;
  case BC_CALLT:
    if (d < 1) { xierr(c->err, c->errsz, "bad CALLT argument count"); return 0; }
    if (!xi_check_slot(c, a)) return 0;
    nargs = d - 1; argbase = a + 1 + LJ_FR2;
    if (nargs > 0 && (argbase >= c->nslots ||
		      nargs > c->nslots - argbase)) {
      xierr(c->err, c->errsz, "CALLT argument slots out of range");
      return 0;
    }
    return 1;
  case BC_CALLMT:
    return xi_check_slot(c, a);
  case BC_VARG:
    if (!xi_check_slot(c, a)) return 0;
    if (cc > c->pt->numparams) {
      xierr(c->err, c->errsz, "VARG parameter count mismatch");
      return 0;
    }
    if (b >= 2) {
      nres = b - 1;
      if (nres > c->nslots - a) {
	xierr(c->err, c->errsz, "VARG result slots out of range");
	return 0;
      }
    }
    return 1;
  case BC_USETV: case BC_USETN: case BC_USETP:
    return xi_validate_data(c, pc, ins);
  case BC_USETS:
    if (a >= c->pt->sizeuv) {
      xierr(c->err, c->errsz, "upvalue index out of range");
      return 0;
    }
    return xi_kstr(c->pt, d, c->err, c->errsz);
  case BC_TNEW: case BC_TDUP:
  case BC_TSETV: case BC_TSETS: case BC_TSETB:
  case BC_CAT:
    return xi_validate_data(c, pc, ins);
  case BC_TSETM: {
    lua_Number num;
    if (a < 1 || a > c->nslots ||
	!xi_knum(c->pt, d, &num, c->err, c->errsz)) {
      xierr(c->err, c->errsz, "bad TSETM operand");
      return 0;
    }
    return 1;
  }
  case BC_GGET:
    return xi_check_slot(c, a) &&
	   xi_kstr(c->pt, d, c->err, c->errsz);
  case BC_GSET:
    return xi_check_slot(c, a) &&
	   xi_kstr(c->pt, d, c->err, c->errsz);
  case BC_TGETR: case BC_TSETR:
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_check_slot(c, cc);
  case BC_FNEW: {
    GCobj *o;
    if (!xi_check_slot(c, a) || d >= c->pt->sizekgc) {
      xierr(c->err, c->errsz, "bad FNEW operand");
      return 0;
    }
    o = xi_kgc(c->pt, d);
    if (o->gch.gct != ~LJ_TPROTO) {
      xierr(c->err, c->errsz, "FNEW constant is not a prototype");
      return 0;
    }
    return 1;
  }
  case BC_UCLO:
    if (a > c->nslots) {
      xierr(c->err, c->errsz, "UCLO level out of range");
      return 0;
    }
    return 1;
  case BC_ITERC: case BC_ITERN: case BC_ISNEXT:
  case BC_FORI: case BC_FORL: case BC_ITERL:
    if (a > c->nslots) {
      xierr(c->err, c->errsz, "loop/iterator base out of range");
      return 0;
    }
    if (op == BC_ITERC && b >= 2) {
      nres = b - 1;
      if (nres > c->nslots - a) {
	xierr(c->err, c->errsz, "ITERC result slots out of range");
	return 0;
      }
    }
    return 1;
  case BC_POW: case BC_IDIV:
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_check_slot(c, cc);
  case BC_COMPOUND:
    if (!xi_check_slot(c, a) || !xi_check_slot(c, b) || cc >= BC__MAX) {
      xierr(c->err, c->errsz, "bad COMPOUND operand");
      return 0;
    }
    return 1;
  case BC_BNOT:
    return xi_check_slot(c, a) && xi_check_slot(c, d);
  case BC_BAND: case BC_BOR: case BC_BXOR:
  case BC_BSHL: case BC_BSHR: case BC_BSAR:
    return xi_check_slot(c, a) && xi_check_slot(c, b) &&
	   xi_check_slot(c, cc);
  case BC_ISTYPE: case BC_ISNUM:
    return xi_check_slot(c, a);
  case BC_RETM:
    return xi_check_slot(c, a);
  case BC_RET: {
    uint32_t n;
    if (d < 1) { xierr(c->err, c->errsz, "bad RET result count"); return 0; }
    n = d - 1;
    if (n > 0 && (a >= c->nslots || n > c->nslots - a)) {
      xierr(c->err, c->errsz, "RET result slots out of range");
      return 0;
    }
    return 1;
  }
  case BC_RET1:
    return xi_check_slot(c, a);
  case BC_RET0:
    return 1;
  default:
    xierr(c->err, c->errsz, "bad v7 boundary opcode");
    return 0;
  }
}

/* -- SSA lowering -------------------------------------------------------- */

static void xi_emit_const_insn(LowerCtx *c, uint32_t pc, uint32_t b,
			       uint32_t *cond_out)
{
  BCIns ins = c->bc[pc];
  BCOp op = bc_op(ins);
  uint32_t a = bc_a(ins), d = bc_d(ins);
  uint32_t def = XI_NODEF;
  if (op == BC_KSHORT) {
    int32_t v = (int32_t)(int16_t)d;
    def = xi_emit_const(c, b, XI_C_NUM, (lua_Number)v, pc);
  } else if (op == BC_KPRI) {
    def = xi_emit_const(c, b, (uint8_t)d, (lua_Number)0, pc);
  } else {  /* BC_KNUM */
    lua_Number num = 0;
    if (xi_knum(c->pt, d, &num, c->err, c->errsz)) {
      def = xi_emit_const(c, b, XI_C_NUM, num, pc);
    } else {
      c->failed = 1;
    }
  }
  if (!c->failed) xi_set_defslot(c, def, a, 1);
  if (!c->failed && !xi_set_slot(c, a, def)) return;
  if (cond_out) *cond_out = def;
}

static int xi_lower_data(LowerCtx *c, uint32_t b, uint32_t pc)
{
  BCIns ins = c->bc[pc];
  BCOp op = bc_op(ins);
  uint32_t a = bc_a(ins), bf = bc_b(ins), cf = bc_c(ins), df = bc_d(ins);
  uint32_t def = XI_NODEF, left = XI_NODEF, right = XI_NODEF;
  XIOp xop;
  lua_Number num;
  if (op == BC_LOOP) return 1;
  switch (op) {
  case BC_MOV:
    def = xi_new_def(c);
    if (!xi_emit(c, b, XI_OP_MOV, def, c->current_def[df], XI_NODEF,
		 0, pc)) return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_NOT:
    def = xi_new_def(c);
    if (!xi_emit(c, b, XI_OP_NOT, def, c->current_def[df], XI_NODEF,
		 0, pc)) return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_UNM:
    def = xi_new_def(c);
    if (!xi_emit(c, b, XI_OP_UNM, def, c->current_def[df], XI_NODEF,
		 0, pc)) return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_KSHORT: case BC_KPRI: case BC_KNUM:
    xi_emit_const_insn(c, pc, b, NULL);
    return !c->failed;
  case BC_KSTR:
    def = xi_emit_const_str(c, b, df, pc);
    if (def == XI_NODEF) return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_UGET:
    def = xi_new_def(c);
    if (def == XI_NODEF) return 0;
    if (!xi_emit(c, b, XI_OP_GETUPVAL, def, XI_NODEF, XI_NODEF,
		 df, pc)) return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_LEN:
    def = xi_new_def(c);
    if (def == XI_NODEF) return 0;
    if (!xi_emit(c, b, XI_OP_LEN, def, c->current_def[df], df, 0, pc))
      return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_CAT: {
    uint32_t n = cf - bf + 1u, k, first = c->opargs.n;
    for (k = 0; k < n; k++) {
      uint32_t *p = (uint32_t *)xivec_push(c->L, &c->opargs,
					   LXIR_MAX_OPARGS, c->err, c->errsz);
      if (!p) { c->failed = 1; return 0; }
      *p = c->current_def[bf + k];
    }
    def = xi_new_def(c);
    if (def == XI_NODEF) return 0;
    if (!xi_emit(c, b, XI_OP_CAT, def, first, bf, n, pc))
      return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
    }
  case BC_USETV: case BC_USETN: case BC_USETP: {
    uint32_t val;
    if (op == BC_USETV) {
      val = c->current_def[df];
    } else if (op == BC_USETN) {
      if (!xi_knum(c->pt, df, &num, c->err, c->errsz)) {
	c->failed = 1; return 0;
      }
      val = xi_emit_const(c, b, XI_C_NUM, num, pc);
      if (val == XI_NODEF) return 0;
    } else {
      if (df > 2) { xierr(c->err, c->errsz, "bad USETP constant"); return 0; }
      val = xi_emit_const(c, b, (uint8_t)df, (lua_Number)0, pc);
      if (val == XI_NODEF) return 0;
    }
    return xi_emit(c, b, XI_OP_SETUPVAL, XI_NODEF, val, XI_NODEF,
		   a, pc);
  }
  case BC_CALL: {
    uint32_t nb = bc_b(ins), nc = bc_c(ins);
    uint32_t nargs = nc - 1, k, first = c->opargs.n;
    uint32_t callee = c->current_def[a];
    for (k = 0; k < nargs; k++) {
      uint32_t *p = (uint32_t *)xivec_push(c->L, &c->opargs,
					   LXIR_MAX_OPARGS, c->err, c->errsz);
      if (!p) { c->failed = 1; return 0; }
      *p = c->current_def[a + 1 + LJ_FR2 + k];
    }
    if (nb == 2) {
      def = xi_new_def(c);
      if (def == XI_NODEF) return 0;
      if (!xi_emit(c, b, XI_OP_CALL, def, callee, first, nargs, pc))
	return 0;
      xi_set_defslot(c, def, a, 1);
      return xi_set_slot(c, a, def);
    }
    return xi_emit(c, b, XI_OP_CALL, XI_NODEF, callee, first, nargs, pc);
  }
  case BC_TNEW:
    def = xi_new_def(c);
    if (!xi_emit(c, b, XI_OP_TNEW, def, XI_NODEF, XI_NODEF, df, pc))
      return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_TDUP:
    def = xi_new_def(c);
    if (!xi_emit(c, b, XI_OP_TDUP, def, XI_NODEF, XI_NODEF, df, pc))
      return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_TGETV:
    def = xi_new_def(c);
    if (!xi_emit(c, b, XI_OP_TGETV, def, c->current_def[bf],
		 c->current_def[cf], 0, pc)) return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_TGETS:
    def = xi_new_def(c);
    if (!xi_emit(c, b, XI_OP_TGETS, def, c->current_def[bf],
		 XI_NODEF, cf, pc)) return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_TGETB:
    def = xi_new_def(c);
    if (!xi_emit(c, b, XI_OP_TGETB, def, c->current_def[bf],
		 XI_NODEF, cf, pc)) return 0;
    xi_set_defslot(c, def, a, 1);
    return xi_set_slot(c, a, def);
  case BC_TSETV:
    return xi_emit(c, b, XI_OP_TSETV, XI_NODEF,
		   c->current_def[bf], c->current_def[cf],
		   c->current_def[a], pc);
  case BC_TSETS:
    return xi_emit(c, b, XI_OP_TSETS, XI_NODEF,
		   c->current_def[bf], c->current_def[a], cf, pc);
  case BC_TSETB:
    return xi_emit(c, b, XI_OP_TSETB, XI_NODEF,
		   c->current_def[bf], c->current_def[a], cf, pc);
  case BC_KNIL: {
    uint32_t s;
    def = xi_emit_const(c, b, XI_C_NIL, (lua_Number)0, pc);
    if (def == XI_NODEF) return 0;
    xi_set_defslot(c, def, a, df - a + 1);
    for (s = a; s <= df; s++) {
      if (!xi_set_slot(c, s, def)) return 0;
      if (s == 0xffffffffu) break;
    }
    return 1;
  }
  case BC_ADDVN: case BC_SUBVN: case BC_MULVN: case BC_DIVVN:
  case BC_MODVN:
    if (!xi_knum(c->pt, cf, &num, c->err, c->errsz)) {
      c->failed = 1; return 0;
    }
    {
      uint32_t cdef = xi_emit_const(c, b, XI_C_NUM, num, pc);
      if (cdef == XI_NODEF) return 0;
      left = c->current_def[bf]; right = cdef;
    }
    xop = (XIOp)(XI_OP_ADD + (op - BC_ADDVN));
    break;
  case BC_ADDNV: case BC_SUBNV: case BC_MULNV: case BC_DIVNV:
  case BC_MODNV:
    if (!xi_knum(c->pt, cf, &num, c->err, c->errsz)) {
      c->failed = 1; return 0;
    }
    {
      uint32_t cdef = xi_emit_const(c, b, XI_C_NUM, num, pc);
      if (cdef == XI_NODEF) return 0;
      left = cdef; right = c->current_def[bf];
    }
    xop = (XIOp)(XI_OP_ADD + (op - BC_ADDNV));
    break;
  case BC_ADDVV: case BC_SUBVV: case BC_MULVV: case BC_DIVVV:
  case BC_MODVV:
    left = c->current_def[bf]; right = c->current_def[cf];
    xop = (XIOp)(XI_OP_ADD + (op - BC_ADDVV));
    break;
  default:
    lower_seterr(c, "unsupported data opcode in lowering");
    return 0;
  }
  if (c->failed) return 0;
  def = xi_new_def(c);
  if (!xi_emit(c, b, (uint32_t)xop, def, left, right, 0, pc)) return 0;
  xi_set_defslot(c, def, a, 1);
  return xi_set_slot(c, a, def);
}

static int xi_lower_compare(LowerCtx *c, uint32_t b, uint32_t pc)
{
  BCIns ins = c->bc[pc];
  BCOp op = bc_op(ins);
  uint32_t a = bc_a(ins), d = bc_d(ins);
  uint32_t def, left, right, cdef;
  XIOp xop;
  lua_Number num;
  left = c->current_def[a];
  switch (op) {
  case BC_ISLT: xop = XI_OP_LT; right = c->current_def[d]; break;
  case BC_ISGE: xop = XI_OP_GE; right = c->current_def[d]; break;
  case BC_ISLE: xop = XI_OP_LE; right = c->current_def[d]; break;
  case BC_ISGT: xop = XI_OP_GT; right = c->current_def[d]; break;
  case BC_ISEQV: xop = XI_OP_EQ; right = c->current_def[d]; break;
  case BC_ISNEV: xop = XI_OP_NE; right = c->current_def[d]; break;
  case BC_ISEQN: case BC_ISNEN:
    if (!xi_knum(c->pt, d, &num, c->err, c->errsz)) {
      c->failed = 1; return 0;
    }
    cdef = xi_emit_const(c, b, XI_C_NUM, num, pc);
    if (cdef == XI_NODEF) return 0;
    right = cdef;
    xop = (op == BC_ISEQN) ? XI_OP_EQ : XI_OP_NE;
    break;
  case BC_ISEQS: case BC_ISNES:
    cdef = xi_emit_const_str(c, b, d, pc);
    if (cdef == XI_NODEF) return 0;
    right = cdef;
    xop = (op == BC_ISEQS) ? XI_OP_EQ : XI_OP_NE;
    break;
  case BC_ISEQP: case BC_ISNEP:
    cdef = xi_emit_const(c, b, (uint8_t)d, (lua_Number)0, pc);
    if (cdef == XI_NODEF) return 0;
    right = cdef;
    xop = (op == BC_ISEQP) ? XI_OP_EQ : XI_OP_NE;
    break;
  default:
    lower_seterr(c, "unsupported comparison in lowering");
    return 0;
  }
  def = xi_new_def(c);
  if (def == XI_NODEF) return 0;
  if (!xi_emit(c, b, (uint32_t)xop, def, left, right, 0, pc)) return 0;
  if (!xi_emit(c, b, XI_OP_BRTRUE, XI_NODEF, def, XI_NODEF, 0, pc))
    return 0;
  return 1;
}

static int xi_emit_params(LowerCtx *c, uint32_t b)
{
  uint32_t s, def;
  for (s = 0; s < c->nparams; s++) {
    def = xi_new_def(c);
    if (def == XI_NODEF) return 0;
    if (!xi_emit(c, b, XI_OP_PARAM, def, XI_NODEF, XI_NODEF, s, 0))
      return 0;
    xi_set_defslot(c, def, s, 1);
    if (!xi_set_slot(c, s, def)) return 0;
  }
  if (c->nslots > c->nparams) {
    def = xi_emit_const(c, b, XI_C_NIL, (lua_Number)0, 0);
    if (def == XI_NODEF) return 0;
    xi_set_defslot(c, def, c->nparams, c->nslots - c->nparams);
    for (s = c->nparams; s < c->nslots; s++) {
      if (!xi_set_slot(c, s, def)) return 0;
    }
  }
  return 1;
}

static int xi_lower_block(LowerCtx *c, uint32_t b)
{
  FBlock *fb = &c->blocks[b];
  uint32_t mark = c->undo.n;
  uint32_t i, pc;
  if (c->failed) return 0;
  for (i = 0; i < fb->nphis; i++) {
    TPhi *ph = &((TPhi *)c->phis.p)[fb->first_phi + i];
    if (!xi_set_slot(c, ph->slot, ph->def)) return 0;
  }
  if (b == 0) {
    if (!xi_emit_params(c, b)) return 0;
  } else if (fb->kind == BK_COPY) {
    uint32_t def = xi_new_def(c);
    if (def == XI_NODEF) return 0;
    if (!xi_emit(c, b, XI_OP_MOV, def, c->current_def[fb->copy_src],
		 XI_NODEF, 0, fb->copy_pc)) return 0;
    xi_set_defslot(c, def, fb->copy_dst, 1);
    if (!xi_set_slot(c, fb->copy_dst, def)) return 0;
  } else {
    for (pc = fb->start_pc; pc < fb->end_pc; pc++) {
      BCOp op = bc_op(c->bc[pc]);
      if (xi_is_compare(op) || xi_is_test(op) || op == BC_JMP ||
	  bc_isret(op)) {
	lower_seterr(c, "bad bytecode range in block");
	return 0;
      }
      if (!xi_lower_data(c, b, pc)) return 0;
    }
  }
  switch (fb->term) {
  case BT_BR:
    if (!xi_emit(c, b, XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0,
		 fb->end_pc)) return 0;
    break;
  case BT_COMPARE:
    if (!xi_lower_compare(c, b, fb->end_pc)) return 0;
    break;
  case BT_TEST: {
    BCOp op = fb->term_op;
    uint32_t src = bc_d(c->bc[fb->end_pc]);
    uint32_t val = c->current_def[src];
    uint32_t br = (op == BC_IST || op == BC_ISTC) ? XI_OP_BRTRUE :
		  XI_OP_BRFALSE;
    if (!xi_emit(c, b, br, XI_NODEF, val, XI_NODEF, 0, fb->end_pc))
      return 0;
    break;
  }
  case BT_RET0:
    if (!xi_emit(c, b, XI_OP_RET0, XI_NODEF, XI_NODEF, XI_NODEF, 0,
		 fb->end_pc)) return 0;
    break;
  case BT_RET1: {
    uint32_t src = bc_a(c->bc[fb->end_pc]);
    if (!xi_emit(c, b, XI_OP_RET1, XI_NODEF, c->current_def[src],
		 XI_NODEF, 0, fb->end_pc)) return 0;
    break;
  }
  case BT_BOUNDARY:
    if (!c->v7 ||
        !xi_emit(c, b, XI_OP_BOUNDARY, XI_NODEF, XI_NODEF, XI_NODEF,
                 (uint32_t)fb->term_op, fb->end_pc))
      return 0;
    break;
  case BT_RETN: {
    BCIns rins = c->bc[fb->end_pc];
    uint32_t ra = bc_a(rins), n = bc_d(rins) - 1;
    if (n == 0) {
      if (!xi_emit(c, b, XI_OP_RET0, XI_NODEF, XI_NODEF, XI_NODEF, 0,
		   fb->end_pc)) return 0;
    } else if (n == 1) {
      if (!xi_emit(c, b, XI_OP_RET1, XI_NODEF, c->current_def[ra],
		   XI_NODEF, 0, fb->end_pc)) return 0;
    } else {
      uint32_t first = c->opargs.n, k;
      for (k = 0; k < n; k++) {
	uint32_t *p = (uint32_t *)xivec_push(c->L, &c->opargs,
					     LXIR_MAX_OPARGS, c->err, c->errsz);
	if (!p) { c->failed = 1; return 0; }
	*p = c->current_def[ra + k];
      }
      if (!xi_emit(c, b, XI_OP_RETN, XI_NODEF, first, XI_NODEF, n,
		   fb->end_pc)) return 0;
    }
    break;
  }
  default:
    lower_seterr(c, "bad XI terminator");
    return 0;
  }
  for (i = 0; i < fb->nsucc; i++) {
    uint32_t t = fb->succ[i];
    uint32_t pidx = fb->succ_pred[i];
    FBlock *tf = &c->blocks[t];
    uint32_t j;
    for (j = 0; j < tf->nphis; j++) {
      TPhi *ph = &((TPhi *)c->phis.p)[tf->first_phi + j];
      if (pidx >= ph->nargs) {
	lower_seterr(c, "bad PHI predecessor index");
	return 0;
      }
      ((uint32_t *)c->phiargs.p)[ph->arg_first + pidx] =
	c->current_def[ph->slot];
    }
  }
  for (i = 0; i < c->nblocks; i++) {
    if (i != b && c->idom[i] == b) {
      if (!xi_lower_block(c, i)) return 0;
    }
  }
  while (c->undo.n > mark) {
    TUndo *u = &((TUndo *)c->undo.p)[c->undo.n-1];
    c->current_def[u->slot] = u->old;
    c->undo.n--;
  }
  return !c->failed;
}

/* -- Dominators and SSA construction ------------------------------------- */

static int xi_f_indom(LowerCtx *c, uint32_t n)
{
  lua_State *L = c->L;
  uint32_t *stack_b = NULL, *post = NULL, *rpo = NULL, *rpo_pos = NULL;
  uint8_t *stack_e = NULL, *vis = NULL;
  uint32_t top = 0, post_n = 0, i, iter, changed;
  int ok = 0;
  stack_b = lj_mem_newvec(L, n, uint32_t);
  post = lj_mem_newvec(L, n, uint32_t);
  rpo = lj_mem_newvec(L, n, uint32_t);
  rpo_pos = lj_mem_newvec(L, n, uint32_t);
  stack_e = lj_mem_newvec(L, n, uint8_t);
  vis = lj_mem_newvec(L, n, uint8_t);
  memset(vis, 0, n);
  vis[0] = 1;
  stack_b[0] = 0; stack_e[0] = 0; top = 1;
  while (top > 0) {
    uint32_t b = stack_b[top-1];
    uint8_t e = stack_e[top-1];
    if (e < c->blocks[b].nsucc) {
      uint32_t t = c->blocks[b].succ[e];
      stack_e[top-1] = (uint8_t)(e+1);
      if (!vis[t]) {
	if (top >= n) { xierr(c->err, c->errsz, "CFG cycle error"); goto done; }
	vis[t] = 1;
	stack_b[top] = t; stack_e[top] = 0; top++;
      }
    } else {
      post[post_n++] = b;
      top--;
    }
  }
  if (post_n != n) {
    xierr(c->err, c->errsz, "CFG has unreachable block");
    goto done;
  }
  for (i = 0; i < n; i++) {
    rpo[i] = post[n-1-i];
    rpo_pos[rpo[i]] = i;
  }
  c->idom = lj_mem_newvec(L, n, uint32_t);
  for (i = 0; i < n; i++) c->idom[i] = XI_NODEF;
  c->idom[0] = 0;
  for (iter = 0; iter < n*2+16; iter++) {
    changed = 0;
    for (i = 1; i < n; i++) {
      uint32_t b = rpo[i], newid = XI_NODEF;
      uint32_t pi;
      FBlock *fb = &c->blocks[b];
      for (pi = 0; pi < fb->npreds; pi++) {
	uint32_t p = c->preds[fb->first_pred + pi];
	if (c->idom[p] != XI_NODEF) {
	  if (newid == XI_NODEF) {
	    newid = p;
	  } else {
	    uint32_t x = p, y = newid;
	    while (x != y) {
	      while (rpo_pos[x] > rpo_pos[y]) x = c->idom[x];
	      while (rpo_pos[y] > rpo_pos[x]) y = c->idom[y];
	    }
	    newid = x;
	  }
	}
      }
      if (newid != XI_NODEF && c->idom[b] != newid) {
	c->idom[b] = newid;
	changed = 1;
      }
    }
    if (!changed) break;
  }
  if (changed) {
    xierr(c->err, c->errsz, "dominator computation did not converge");
    goto done;
  }
  for (i = 0; i < n; i++) {
    if (c->idom[i] == XI_NODEF) {
      xierr(c->err, c->errsz, "incomplete dominators");
      goto done;
    }
  }
  ok = 1;
done:
  if (stack_b) lj_mem_freevec(G(L), stack_b, n, uint32_t);
  if (post) lj_mem_freevec(G(L), post, n, uint32_t);
  if (rpo) lj_mem_freevec(G(L), rpo, n, uint32_t);
  if (rpo_pos) lj_mem_freevec(G(L), rpo_pos, n, uint32_t);
  if (stack_e) lj_mem_freevec(G(L), stack_e, n, uint8_t);
  if (vis) lj_mem_freevec(G(L), vis, n, uint8_t);
  return ok;
}

/* -- Parameter entry guard analysis ------------------------------------- */

/* Compute per-parameter entry guard requirements from SSA use patterns.
** Numeric guards cover parameters whose values flow (through MOV/PHI) to
** arithmetic or ordered comparison operands. Table guards cover parameters
** whose values flow to a raw table read or store base. The analysis is independent
** of the entry guard metadata itself, so the verifier can cross-check it.
*/
static int xi_compute_param_reqs(lua_State *L, const LXIR *xi, uint8_t *preq,
				 char *err, size_t errsz, int s2)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIPhi *phis = xi_phis(xi);
  const uint32_t *phiargs = xi_phiargs(xi);
  uint32_t ndefs = xi->ndefs, nparams = xi->numparams, i, j;
  uint8_t *kind = NULL, *dreq = NULL, *inq = NULL;
  uint32_t *u = NULL, *q = NULL;
  uint32_t qh = 0, qt = 0, qcap;
  int ok = 0;
  if (nparams) memset(preq, 0, nparams);
  kind = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  dreq = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  inq = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  u = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  qcap = ndefs * 2 + 8;
  q = lj_mem_newvec(L, qcap, uint32_t);
  memset(kind, 0, ndefs ? ndefs : 1);
  memset(dreq, 0, ndefs ? ndefs : 1);
  memset(inq, 0, ndefs ? ndefs : 1);
  memset(u, 0, (ndefs ? ndefs : 1) * sizeof(uint32_t));
  for (i = 0; i < xi->nphis; i++) {
    const XIPhi *p = &phis[i];
    if (p->def >= ndefs) { xierr(err, errsz, "bad PHI def in guard analysis"); goto done; }
    kind[p->def] = 1;
    u[p->def] = i;
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t op = in->op;
      if (in->def == XI_NODEF) continue;
      if (in->def >= ndefs) {
	xierr(err, errsz, "bad SSA def in guard analysis");
	goto done;
      }
      if (op == XI_OP_MOV) {
	kind[in->def] = 2;
	u[in->def] = in->a;
      } else if (op == XI_OP_PARAM) {
	kind[in->def] = 3;
	u[in->def] = in->imm;
      } else {
	kind[in->def] = 4;
      }
    }
  }
#define XI_ADDREQ(d, bits) do { \
    uint32_t xd_ = (d); \
    uint8_t nv_; \
    if (xd_ >= ndefs) { \
      xierr(err, errsz, "operand def out of range in guard analysis"); \
      goto done; \
    } \
    nv_ = (uint8_t)(dreq[xd_] | (bits)); \
    if (nv_ != dreq[xd_]) { \
      dreq[xd_] = nv_; \
      if (!inq[xd_]) { \
	if (qt >= qcap) { \
	  xierr(err, errsz, "guard worklist overflow"); \
	  goto done; \
	} \
	inq[xd_] = 1; \
	q[qt++] = xd_; \
      } \
    } \
  } while (0)
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      switch (in->op) {
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	XI_ADDREQ(in->a, XI_PREQ_NUM);
	XI_ADDREQ(in->b, XI_PREQ_NUM);
	break;
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (!s2) {
	  XI_ADDREQ(in->a, XI_PREQ_NUM);
	  XI_ADDREQ(in->b, XI_PREQ_NUM);
	}
	break;
      case XI_OP_UNM:
	XI_ADDREQ(in->a, XI_PREQ_NUM);
	break;
      case XI_OP_TGETV:
	XI_ADDREQ(in->a, XI_PREQ_TAB);
	XI_ADDREQ(in->b, 0);
	break;
      case XI_OP_TGETS: case XI_OP_TGETB:
	XI_ADDREQ(in->a, XI_PREQ_TAB);
	break;
      case XI_OP_TSETV: case XI_OP_TSETS: case XI_OP_TSETB:
	XI_ADDREQ(in->a, XI_PREQ_TAB);
	break;
      default:
	break;
      }
    }
  }
  while (qh < qt) {
    uint32_t d = q[qh++];
    uint8_t r = dreq[d];
    inq[d] = 0;
    if (kind[d] == 1) {
      const XIPhi *p = &phis[u[d]];
      uint32_t ai;
      for (ai = 0; ai < p->nargs; ai++) {
	uint32_t a = phiargs[p->arg_first + ai];
	XI_ADDREQ(a, r);
      }
    } else if (kind[d] == 2) {
      XI_ADDREQ(u[d], r);
    } else if (kind[d] == 3) {
      if (u[d] >= nparams) {
	xierr(err, errsz, "PARAM slot out of range in guard analysis");
	goto done;
      }
      preq[u[d]] |= r;
    }
  }
#undef XI_ADDREQ
  for (i = 0; i < nparams; i++) {
    if (preq[i] == (XI_PREQ_NUM|XI_PREQ_TAB)) {
      xierr(err, errsz, "conflicting parameter requirements");
      goto done;
    }
  }
  ok = 1;
done:
  if (kind) lj_mem_freevec(G(L), kind, ndefs ? ndefs : 1, uint8_t);
  if (dreq) lj_mem_freevec(G(L), dreq, ndefs ? ndefs : 1, uint8_t);
  if (inq) lj_mem_freevec(G(L), inq, ndefs ? ndefs : 1, uint8_t);
  if (u) lj_mem_freevec(G(L), u, ndefs ? ndefs : 1, uint32_t);
  if (q) lj_mem_freevec(G(L), q, qcap, uint32_t);
  return ok;
}

/* -- v4 loop metadata and JIT eligibility analysis ---------------------- */

static int xi_dom_by_idom(const uint32_t *idom, uint32_t n,
			  uint32_t a, uint32_t b)
{
  uint32_t x = b, guard = 0;
  for (;;) {
    if (x == a) return 1;
    if (x >= n || idom[x] == x) return 0;
    x = idom[x];
    if (++guard > n) return 0;
  }
}

/* Independently recompute natural loops from CFG + bytecode. The lowerer
** and verifier both call this; it does not trust packed loop metadata.
*/
static int xi_compute_loops(lua_State *L, GCproto *pt, const LXIR *xi,
			    const uint32_t *idom, XIVec *out,
			    char *err, size_t errsz)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const uint32_t *preds = xi_preds(xi);
  uint32_t n = xi->nblocks, nbc = pt->sizebc;
  uint32_t *minpc = NULL, *maxpc = NULL, *stack = NULL;
  uint32_t *indeg = NULL;
  uint8_t *mark = NULL;
  uint32_t i, j, e;
  int ok = 0;
  if (n == 0) return 1;
  minpc = lj_mem_newvec(L, n, uint32_t);
  maxpc = lj_mem_newvec(L, n, uint32_t);
  stack = lj_mem_newvec(L, n, uint32_t);
  indeg = lj_mem_newvec(L, n, uint32_t);
  mark = lj_mem_newvec(L, n, uint8_t);
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t mn = 0xffffffffu, mx = 0, k;
    if (bl->ninsns == 0 ||
	(uint64_t)bl->first_insn + bl->ninsns > xi->ninsns) {
      xierr(err, errsz, "bad loop CFG instruction range");
      goto done;
    }
    for (k = 0; k < bl->ninsns; k++) {
      const XIInsn *in = &insns[bl->first_insn + k];
      if (in->srcpc >= nbc) {
	xierr(err, errsz, "bad loop CFG source pc");
	goto done;
      }
      if (in->srcpc < mn) mn = in->srcpc;
      if (in->srcpc > mx) mx = in->srcpc;
    }
    minpc[i] = mn;
    maxpc[i] = mx;
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    for (e = 0; e < bl->nsucc; e++) {
      uint32_t h = bl->succ[e];
      uint32_t hmin;
      uint32_t top = 0, node_count = 0;
      int found_pc = 0;
      uint32_t cand_pc = 0;
      int simple = 0;
      if (h >= n) { xierr(err, errsz, "bad loop successor"); goto done; }
      if (!xi_dom_by_idom(idom, n, h, i)) continue;  /* Backedge? */
      memset(mark, 0, n);
      mark[h] = 1;
      mark[i] = 1;
      if (h != i) stack[top++] = i;
      node_count = (h == i) ? 1 : 2;
      while (top > 0) {
	uint32_t x = stack[--top];
	const XIBlock *xb = &blocks[x];
	uint32_t pi;
	for (pi = 0; pi < xb->npreds; pi++) {
	  uint32_t p = preds[xb->first_pred + pi];
	  if (p >= n) { xierr(err, errsz, "bad loop predecessor"); goto done; }
	  if (p == h) continue;
	  if (!mark[p]) {
	    mark[p] = 1;
	    node_count++;
	    if (top >= n) { xierr(err, errsz, "loop worklist overflow"); goto done; }
	    stack[top++] = p;
	  }
	}
      }
      hmin = minpc[h];
      for (j = 0; j < n; j++) {
	uint32_t mn, pc, exit_pc, jpc;
	int64_t exit64, tgt;
	int match = 0;
	if (!mark[j]) continue;
	mn = minpc[j];
	if (mn == 0 || mn > nbc) continue;
	pc = mn - 1;
	if (pc >= nbc) continue;
	{
	  BCIns bci = lj_xi_norm_bc(L, pt, pc);
	  if (bc_op(bci) != BC_LOOP) continue;
	  exit64 = (int64_t)pc + 1 + (int64_t)bc_j(bci);
	}
	if (exit64 <= (int64_t)pc || exit64 >= (int64_t)nbc) continue;
	exit_pc = (uint32_t)exit64;
	if (hmin > 0 && pc == hmin - 1) match = 1;
	jpc = exit_pc - 1;
	if (jpc < nbc && bc_op(lj_xi_norm_bc(L, pt, jpc)) == BC_JMP) {
	  tgt = (int64_t)jpc + 1 +
		(int64_t)bc_j(lj_xi_norm_bc(L, pt, jpc));
	  if (hmin > 0 && (tgt == (int64_t)hmin ||
			   tgt == (int64_t)(hmin - 1))) match = 1;
	}
	if (match) {
	  if (!found_pc) {
	    found_pc = 1;
	    cand_pc = pc;
	  } else if (cand_pc != pc) {
	    xierr(err, errsz, "ambiguous BC_LOOP for natural loop");
	    goto done;
	  }
	}
      }
      if (!found_pc) {
	xierr(err, errsz, "missing BC_LOOP for natural loop");
	goto done;
      }
      if (h != i && node_count == 2 &&
	  bl->nsucc == 1 && bl->succ[0] == h &&
	  bl->npreds == 1 && preds[bl->first_pred] == h &&
	  blocks[h].nsucc == 2 && blocks[h].npreds == 2) {
	uint32_t s0 = blocks[h].succ[0], s1 = blocks[h].succ[1];
	uint32_t p0 = preds[blocks[h].first_pred];
	uint32_t p1 = preds[blocks[h].first_pred + 1];
	if (((s0 == i) != (s1 == i)) && ((p0 == i) != (p1 == i)))
	  simple = 1;
      }
      {
	int bodycfg = 0;
	if (!simple && h != i && bl->nsucc == 1 && bl->succ[0] == h &&
	    blocks[h].npreds == 2 && node_count >= 2) {
	  uint32_t p0 = preds[blocks[h].first_pred];
	  uint32_t p1 = preds[blocks[h].first_pred + 1];
	  if (((p0 == i) != (p1 == i))) {
	    uint32_t other = (p0 == i) ? p1 : p0;
	    if (other < n && !mark[other]) {
	      /* Acyclic interior check: Kahn topological order over marked
	      ** blocks with the latch->header backedge removed.
	      */
	      uint32_t qh = 0, qt = 0, seen = 0, x;
	      for (x = 0; x < n; x++) indeg[x] = 0;
	      for (x = 0; x < n; x++) {
		if (!mark[x]) continue;
		{
		  const XIBlock *xb = &blocks[x];
		  uint32_t si;
		  for (si = 0; si < xb->nsucc; si++) {
		    uint32_t t = xb->succ[si];
		    if (t >= n) { xierr(err, errsz, "bad loop successor"); goto done; }
		    if (!mark[t]) continue;
		    if (x == i && t == h) continue;
		    indeg[t]++;
		  }
		}
	      }
	      if (indeg[h] == 0) stack[qt++] = h;
	      while (qh < qt) {
		uint32_t v = stack[qh++];
		const XIBlock *vb = &blocks[v];
		uint32_t si;
		seen++;
		for (si = 0; si < vb->nsucc; si++) {
		  uint32_t t = vb->succ[si];
		  if (!mark[t]) continue;
		  if (v == i && t == h) continue;
		  if (indeg[t] > 0) indeg[t]--;
		  if (indeg[t] == 0) {
		    if (qt >= n) {
		      xierr(err, errsz, "loop worklist overflow");
		      goto done;
		    }
		    stack[qt++] = t;
		  }
		}
	      }
	      if (seen == node_count) bodycfg = 1;
	    }
	  }
	}
	{
	  XILoop *lp = (XILoop *)xivec_push(L, out, LXIR_MAX_LOOPS,
					    err, errsz);
	  if (!lp) goto done;
	  lp->header = h;
	  lp->latch = i;
	  lp->loop_pc = cand_pc;
	  lp->entry_pc = cand_pc + 1;
	  lp->flags = simple ? XI_LOOP_SIMPLE :
		      (bodycfg ? XI_LOOP_BODY_CFG : 0);
	}
      }
    }
  }
  ok = 1;
done:
  if (minpc) lj_mem_freevec(G(L), minpc, n, uint32_t);
  if (maxpc) lj_mem_freevec(G(L), maxpc, n, uint32_t);
  if (stack) lj_mem_freevec(G(L), stack, n, uint32_t);
  if (indeg) lj_mem_freevec(G(L), indeg, n, uint32_t);
  if (mark) lj_mem_freevec(G(L), mark, n, uint8_t);
  return ok;
}

/* Check whether the verified XI IR is in the closed M4 numeric/read-only
** table loop shape. Conservative and side-effect free.
**
** Numeric defs: PREQ_NUM (or unconstrained scalar) params, numeric
** constants, MOV, arithmetic and header PHIs. Table bases: PREQ_TAB params
** and pre-loop MOV aliases, only outside the loop, with no metatable.
** Table-read results (TGETV/TGETS/TGETB, possibly moved) may only be
** consumed by numeric arithmetic, ordered comparisons and header/latch
** numeric data; they may not be table bases, live PHIs, loop-carried
** values, keys, stores/calls or outside-loop defs. Dead header PHIs for
** loop-local temporaries may carry a load result (the builder skips them).
** Everything else (stores, allocations, calls, upvalues, NOT, boolean
** PHIs, branches in the body, returns in the loop, nested loops) is rejected.
*/
static int xi_compute_eligibility_m4(lua_State *L, GCproto *pt, const LXIR *xi)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIPhi *phis = xi_phis(xi);
  const uint32_t *phiargs = xi_phiargs(xi);
  const XIConst *consts = xi_consts(xi);
  const uint32_t *preds = xi_preds(xi);
  const XIDefSlot *defslots = xi_defslots(xi);
  const XILoop *loops = xi_loops(xi);
  const uint8_t *preq = xi_paramreq(xi);
  uint32_t n = xi->nblocks, ndefs = xi->ndefs, nbc = pt->sizebc;
  const XILoop *lp;
  const XIBlock *hb, *lb;
  const XIInsn *cmp, *br;
  uint8_t *num = NULL, *tab = NULL, *dyn = NULL, *dop = NULL;
  uint8_t *live = NULL, *exituse = NULL, *hdrseen = NULL, *latchseen = NULL;
  uint32_t *dblock = NULL, *head = NULL, *to = NULL, *next = NULL, *q = NULL;
  uint64_t edgecap64 = 0;
  uint32_t edgecap = 0, edgecur = 0, qh = 0, qt = 0, i, j;
  int eligible = 0;
  if (xi->nloops != 1) return 0;
  lp = &loops[0];
  if (!(lp->flags & XI_LOOP_SIMPLE) || lp->loop_pc >= nbc ||
      lp->entry_pc != lp->loop_pc + 1 ||
      bc_op(lj_xi_norm_bc(L, pt, lp->loop_pc)) != BC_LOOP)
    return 0;
  if (lp->header >= n || lp->latch >= n || lp->header == lp->latch)
    return 0;
  hb = &blocks[lp->header];
  lb = &blocks[lp->latch];
  if (hb->ninsns < 2 || lb->ninsns < 1 || hb->nphis > xi->nphis ||
      lb->nphis != 0 ||
      (uint64_t)hb->first_insn + hb->ninsns > xi->ninsns ||
      (uint64_t)lb->first_insn + lb->ninsns > xi->ninsns ||
      (uint64_t)hb->first_phi + hb->nphis > xi->nphis ||
      (uint64_t)lb->first_phi + lb->nphis > xi->nphis ||
      (uint64_t)hb->first_pred + hb->npreds > xi->npreds ||
      (uint64_t)lb->first_pred + lb->npreds > xi->npreds ||
      hb->npreds != 2 || lb->npreds != 1 ||
      preds[lb->first_pred] != lp->header)
    return 0;
  cmp = &insns[hb->first_insn + (hb->ninsns - 2)];
  br = &insns[hb->first_insn + (hb->ninsns - 1)];
  if (cmp->op < XI_OP_EQ || cmp->op > XI_OP_GE) return 0;
  if (br->op != XI_OP_BRTRUE || br->def != XI_NODEF ||
      br->a != cmp->def || cmp->def >= ndefs)
    return 0;
  if (hb->nsucc != 2 || !((hb->succ[0] == lp->latch) ^
			   (hb->succ[1] == lp->latch)))
    return 0;
  if (lb->nsucc != 1 || lb->succ[0] != lp->header) return 0;

  num = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  tab = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  dyn = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  dop = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  live = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  exituse = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  hdrseen = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  latchseen = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  dblock = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  head = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  memset(num, 0, ndefs ? ndefs : 1);
  memset(tab, 0, ndefs ? ndefs : 1);
  memset(dyn, 0, ndefs ? ndefs : 1);
  memset(dop, 0, ndefs ? ndefs : 1);
  memset(live, 0, ndefs ? ndefs : 1);
  memset(exituse, 0, ndefs ? ndefs : 1);
  memset(hdrseen, 0, ndefs ? ndefs : 1);
  memset(latchseen, 0, ndefs ? ndefs : 1);
  for (i = 0; i < (ndefs ? ndefs : 1); i++) {
    dblock[i] = XI_NODEF;
    head[i] = XI_NODEF;
  }

  /* Classify all defs, validate the closed op/block vocabulary and collect
  ** MOV/PHI dependency edges. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if ((uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	(uint64_t)bl->first_insn + bl->ninsns > xi->ninsns)
      goto done;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= ndefs || dblock[p->def] != XI_NODEF) goto done;
      if ((uint64_t)p->arg_first + p->nargs > xi->nphiargs) goto done;
      dblock[p->def] = i;
      dop[p->def] = 255;
      num[p->def] = 1;
      edgecap64 += p->nargs;
      if (edgecap64 > LXIR_MAX_PHIARGS + LXIR_MAX_DEFS + 16) goto done;
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t op = in->op;
      if (op >= XI_OP__MAX) goto done;
      if (in->srcpc >= nbc) goto done;
      if (in->def != XI_NODEF) {
	if (in->def >= ndefs || dblock[in->def] != XI_NODEF) goto done;
	dblock[in->def] = i;
	dop[in->def] = (uint8_t)op;
      }
      switch (op) {
      case XI_OP_PARAM: {
	uint8_t r;
	if (i != 0 || in->def == XI_NODEF || in->imm >= xi->numparams)
	  goto done;
	r = preq[in->imm];
	if ((r & ~(XI_PREQ_NUM|XI_PREQ_TAB)) != 0 ||
	    ((r & XI_PREQ_NUM) != 0 && (r & XI_PREQ_TAB) != 0))
	  goto done;
	if (r & XI_PREQ_TAB) tab[in->def] = 1;
	else num[in->def] = 1;
	break;
	}
      case XI_OP_CONST:
	if (in->def == XI_NODEF || in->imm >= xi->nconsts) goto done;
	if (consts[in->imm].tag == XI_C_NUM) num[in->def] = 1;
	break;
      case XI_OP_MOV:
	if (in->def == XI_NODEF || in->a >= ndefs) goto done;
	num[in->def] = 1;
	edgecap64++;
	if (edgecap64 > LXIR_MAX_PHIARGS + LXIR_MAX_DEFS + 16) goto done;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	if (in->def == XI_NODEF || in->a >= ndefs || in->b >= ndefs)
	  goto done;
	num[in->def] = 1;
	break;
      case XI_OP_UNM:
	if (in->def == XI_NODEF || in->a >= ndefs) goto done;
	num[in->def] = 1;
	break;
      case XI_OP_TGETV:
	if (in->def == XI_NODEF || in->a >= ndefs || in->b >= ndefs)
	  goto done;
	if (i != lp->header && i != lp->latch) goto done;
	dyn[in->def] = 1;
	break;
      case XI_OP_TGETS:
	if (in->def == XI_NODEF || in->a >= ndefs) goto done;
	if (i != lp->header && i != lp->latch) goto done;
	if (in->imm >= pt->sizekgc ||
	    xi_kgc(pt, in->imm)->gch.gct != ~LJ_TSTR)
	  goto done;
	dyn[in->def] = 1;
	break;
      case XI_OP_TGETB:
	if (in->def == XI_NODEF || in->a >= ndefs) goto done;
	if (i != lp->header && i != lp->latch) goto done;
	if (in->imm > 0xffu) goto done;
	dyn[in->def] = 1;
	break;
      case XI_OP_EQ: case XI_OP_NE: case XI_OP_LT:
      case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (i != lp->header || j != hb->ninsns - 2 ||
	    in->def == XI_NODEF || in->a >= ndefs || in->b >= ndefs)
	  goto done;
	break;
      case XI_OP_BR:
	if (in->def != XI_NODEF) goto done;
	break;
      case XI_OP_BRTRUE:
	if (i != lp->header || j != hb->ninsns - 1 ||
	    in->def != XI_NODEF || in->a >= ndefs)
	  goto done;
	break;
      case XI_OP_RET0:
	if (in->def != XI_NODEF ||
	    i == lp->header || i == lp->latch)
	  goto done;
	break;
      case XI_OP_RET1:
	if (in->def != XI_NODEF || in->a >= ndefs ||
	    i == lp->header || i == lp->latch)
	  goto done;
	break;
      case XI_OP_RETN:
	if (in->def != XI_NODEF ||
	    i == lp->header || i == lp->latch ||
	    (uint64_t)in->a + in->imm > xi->nopargs)
	  goto done;
	break;
      default:
	goto done;
      }
    }
  }
  edgecap = (uint32_t)edgecap64;

  /* Uses in blocks outside the loop: remember header PHIs that escape to
  ** the exit code (they count as loop-carried) and reject other in-loop
  ** definitions escaping the loop. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (i == lp->header || i == lp->latch) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t uses[3], nu = 0, k;
      if (in->op == XI_OP_RETN) {
	for (k = 0; k < in->imm; k++) {
	  uint32_t d = xi_opargs(xi)[in->a + k];
	  if (d >= ndefs) goto done;
	  if (dblock[d] == lp->header && dop[d] == 255) exituse[d] = 1;
	  else if (dblock[d] == lp->header || dblock[d] == lp->latch)
	    goto done;
	}
	continue;
      }
      if (in->op == XI_OP_MOV || in->op == XI_OP_UNM ||
	  in->op == XI_OP_RET1) {
	uses[nu++] = in->a;
      } else if ((in->op >= XI_OP_ADD && in->op <= XI_OP_GE) ||
		 in->op == XI_OP_TGETV) {
	uses[nu++] = in->a; uses[nu++] = in->b;
      } else if (in->op == XI_OP_TGETS || in->op == XI_OP_TGETB) {
	uses[nu++] = in->a;
      }
      for (k = 0; k < nu; k++) {
	uint32_t d = uses[k];
	if (d >= ndefs) goto done;
	if (dblock[d] == lp->header && dop[d] == 255) exituse[d] = 1;
	else if (dblock[d] == lp->header || dblock[d] == lp->latch) goto done;
      }
    }
  }

  to = lj_mem_newvec(L, edgecap ? edgecap : 1, uint32_t);
  next = lj_mem_newvec(L, edgecap ? edgecap : 1, uint32_t);
  for (i = 0; i < xi->nphis; i++) {
    const XIPhi *p = &phis[i];
    if (p->def >= ndefs ||
	(uint64_t)p->arg_first + p->nargs > xi->nphiargs)
      goto done;
    for (j = 0; j < p->nargs; j++) {
      uint32_t a = phiargs[p->arg_first + j];
      if (a >= ndefs || edgecur >= edgecap) goto done;
      to[edgecur] = p->def;
      next[edgecur] = head[a];
      head[a] = edgecur++;
    }
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      if (in->def != XI_NODEF && in->op == XI_OP_MOV) {
	uint32_t a = in->a;
	if (a >= ndefs || edgecur >= edgecap) goto done;
	to[edgecur] = in->def;
	next[edgecur] = head[a];
	head[a] = edgecur++;
      }
    }
  }

  /* Greatest fixed point: any non-numeric source poisons dependent MOV/PHI. */
  q = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  for (i = 0; i < ndefs; i++) {
    if (!num[i]) {
      if (qt >= ndefs) goto done;
      q[qt++] = i;
    }
  }
  while (qh < qt) {
    uint32_t d = q[qh++];
    uint32_t e;
    for (e = head[d]; e != XI_NODEF; e = next[e]) {
      uint32_t u = to[e];
      if (num[u]) {
	num[u] = 0;
	if (qt >= ndefs) goto done;
	q[qt++] = u;
      }
    }
  }
  /* Propagate table-base kind through outside MOV aliases only. */
  qh = qt = 0;
  for (i = 0; i < ndefs; i++) {
    if (tab[i]) {
      if (qt >= ndefs) goto done;
      q[qt++] = i;
    }
  }
  while (qh < qt) {
    uint32_t d = q[qh++];
    uint32_t e;
    for (e = head[d]; e != XI_NODEF; e = next[e]) {
      uint32_t u = to[e];
      if (dop[u] == XI_OP_MOV && !tab[u]) {
	tab[u] = 1;
	if (qt >= ndefs) goto done;
	q[qt++] = u;
      }
    }
  }
  /* Propagate table-load result kind through MOVs (temporary stores). */
  qh = qt = 0;
  for (i = 0; i < ndefs; i++) {
    if (dyn[i]) {
      if (qt >= ndefs) goto done;
      q[qt++] = i;
    }
  }
  while (qh < qt) {
    uint32_t d = q[qh++];
    uint32_t e;
    for (e = head[d]; e != XI_NODEF; e = next[e]) {
      uint32_t u = to[e];
      if (dop[u] == XI_OP_MOV && !dyn[u]) {
	dyn[u] = 1;
	if (qt >= ndefs) goto done;
	q[qt++] = u;
      }
    }
  }
  for (i = 0; i < ndefs; i++) {
    if (dblock[i] == XI_NODEF) goto done;
    if (tab[i] && (num[i] || dyn[i])) goto done;
    if (dyn[i] && num[i]) goto done;
    if (tab[i] && (dblock[i] == lp->header || dblock[i] == lp->latch))
      goto done;
    if (tab[i] && dop[i] != XI_OP_PARAM && dop[i] != XI_OP_MOV)
      goto done;
    if (dyn[i] && dblock[i] != lp->header && dblock[i] != lp->latch)
      goto done;
    if (dyn[i] && dop[i] != XI_OP_MOV &&
	dop[i] != XI_OP_TGETV && dop[i] != XI_OP_TGETS &&
	dop[i] != XI_OP_TGETB)
      goto done;
  }

  /* Compute header PHIs read inside the trace (header compare, header/latch
  ** data, or latch args of other live header PHIs). */
  {
    int changed;
#define XI_MARK_HDRPHI(d_) do { \
      uint32_t d__ = (d_); \
      if (d__ < ndefs && dblock[d__] == lp->header && \
	  dop[d__] == 255 && !live[d__]) { \
	live[d__] = 1; changed = 1; \
      } \
    } while (0)
    changed = 1;
    XI_MARK_HDRPHI(cmp->a);
    XI_MARK_HDRPHI(cmp->b);
    for (j = 0; j + 2 < hb->ninsns; j++) {
      const XIInsn *in = &insns[hb->first_insn + j];
      switch (in->op) {
      case XI_OP_MOV: case XI_OP_UNM:
	XI_MARK_HDRPHI(in->a);
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	XI_MARK_HDRPHI(in->a); XI_MARK_HDRPHI(in->b);
	break;
      case XI_OP_TGETV:
	XI_MARK_HDRPHI(in->a); XI_MARK_HDRPHI(in->b);
	break;
      case XI_OP_TGETS: case XI_OP_TGETB:
	XI_MARK_HDRPHI(in->a);
	break;
      default:
	break;
      }
    }
    for (j = 0; j + 1 < lb->ninsns; j++) {
      const XIInsn *in = &insns[lb->first_insn + j];
      switch (in->op) {
      case XI_OP_MOV: case XI_OP_UNM:
	XI_MARK_HDRPHI(in->a);
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	XI_MARK_HDRPHI(in->a); XI_MARK_HDRPHI(in->b);
	break;
      case XI_OP_TGETV:
	XI_MARK_HDRPHI(in->a); XI_MARK_HDRPHI(in->b);
	break;
      case XI_OP_TGETS: case XI_OP_TGETB:
	XI_MARK_HDRPHI(in->a);
	break;
      default:
	break;
      }
    }
    while (changed) {
      changed = 0;
      for (j = 0; j < hb->nphis; j++) {
	const XIPhi *p = &phis[hb->first_phi + j];
	if (p->def < ndefs && live[p->def]) {
	  if ((uint64_t)p->arg_first + p->nargs > xi->nphiargs)
	    goto done;
	  {
	    uint32_t kk;
	    for (kk = 0; kk < p->nargs; kk++) {
	      uint32_t a = phiargs[p->arg_first + kk];
	      XI_MARK_HDRPHI(a);
	    }
	  }
	}
      }
    }
#undef XI_MARK_HDRPHI
  }

  /* Live header PHIs must be numeric with numeric incoming args; dead PHIs
  ** only need valid arg ranges, but may never merge table bases or carry a
  ** load result to exit code (loop-carried loaded value). */
  for (j = 0; j < hb->nphis; j++) {
    const XIPhi *p = &phis[hb->first_phi + j];
    if (p->def >= ndefs || p->nargs != hb->npreds ||
	(uint64_t)p->arg_first + p->nargs > xi->nphiargs)
      goto done;
    if (live[p->def]) {
      if (!num[p->def] || tab[p->def] || dyn[p->def]) goto done;
      for (i = 0; i < p->nargs; i++) {
	uint32_t a = phiargs[p->arg_first + i];
	if (a >= ndefs || !num[a] || tab[a] || dyn[a]) goto done;
	if (dblock[a] == lp->header) goto done;
      }
    } else {
      for (i = 0; i < p->nargs; i++) {
	uint32_t a = phiargs[p->arg_first + i];
	if (a >= ndefs) goto done;
	if (tab[a]) goto done;
	if (dyn[a] && exituse[p->def]) goto done;
      }
    }
  }

  /* Header comparison operands must be numeric (or load results allowed for
  ** ordered comparisons only). */
  {
    uint32_t ca[2];
    uint32_t k;
    if (cmp->a >= ndefs || cmp->b >= ndefs) goto done;
    ca[0] = cmp->a; ca[1] = cmp->b;
    for (k = 0; k < 2; k++) {
      uint32_t a = ca[k];
      if (a == cmp->def || tab[a]) goto done;
      if (!num[a] && !dyn[a]) goto done;
      if (dyn[a] && (cmp->op == XI_OP_EQ || cmp->op == XI_OP_NE))
	goto done;
      if (dblock[a] == lp->latch) goto done;
    }
  }

#define XI_ELIG_NUMOP(a_, allow_latch_, seen_) do { \
    uint32_t a__ = (a_); \
    if (a__ >= ndefs || tab[a__] || !(num[a__] || dyn[a__])) goto done; \
    if (dblock[a__] == lp->latch) { \
      if (!(allow_latch_) || !(seen_)[a__]) goto done; \
    } else if (dblock[a__] == lp->header && dop[a__] != 255 && \
	       !(seen_)[a__]) { \
      goto done; \
    } \
  } while (0)

#define XI_ELIG_CHK_TGET(in_, in_header_) do { \
    const XIInsn *ti__ = (in_); \
    uint32_t bd__ = ti__->a; \
    if (bd__ >= ndefs || !tab[bd__]) goto done; \
    if (dblock[bd__] == lp->header || dblock[bd__] == lp->latch) goto done; \
    { \
      const XIDefSlot *ds__ = &defslots[bd__]; \
      if (ds__->slot == XI_NOSLOT || ds__->nslots != 1 || \
	  ds__->slot >= xi->framesize) \
	goto done; \
    } \
    if (ti__->op == XI_OP_TGETV) { \
      uint32_t kd__ = ti__->b; \
      if (kd__ >= ndefs || !num[kd__] || tab[kd__] || dyn[kd__]) \
	goto done; \
      if (dop[kd__] == XI_OP_CONST) { \
	if (dblock[kd__] == lp->header) { \
	  if (!(in_header_) || !hdrseen[kd__]) goto done; \
	} else if (dblock[kd__] == lp->latch) { \
	  if ((in_header_) || !latchseen[kd__]) goto done; \
	} \
      } else if (dblock[kd__] == lp->header && dop[kd__] == 255) { \
	if (!live[kd__]) goto done; \
      } else if (dblock[kd__] != lp->header && \
		 dblock[kd__] != lp->latch) { \
	const XIDefSlot *kds__ = &defslots[kd__]; \
	if (kds__->slot == XI_NOSLOT || kds__->nslots != 1 || \
	    kds__->slot >= xi->framesize) \
	  goto done; \
      } else { \
	goto done; \
      } \
    } \
    if (ti__->op == XI_OP_TGETS) { \
      if (ti__->imm >= pt->sizekgc || \
	  xi_kgc(pt, ti__->imm)->gch.gct != ~LJ_TSTR) \
	goto done; \
    } \
    if (ti__->op == XI_OP_TGETB) { \
      if (ti__->imm > 0xffu) goto done; \
    } \
  } while (0)

  /* Header condition data ops: straight-line numeric/load ops consuming
  ** header PHIs, earlier header data and outside numeric/table defs. */
  for (j = 0; j + 2 < hb->ninsns; j++) {
    const XIInsn *in = &insns[hb->first_insn + j];
    uint32_t op = in->op, def = in->def;
    if (def >= ndefs || dblock[def] != lp->header || tab[def] ||
	!(num[def] || dyn[def]))
      goto done;
    switch (op) {
    case XI_OP_CONST:
      if (in->imm >= xi->nconsts ||
	  consts[in->imm].tag != XI_C_NUM || !num[def] || dyn[def])
	goto done;
      break;
    case XI_OP_MOV:
      XI_ELIG_NUMOP(in->a, 0, hdrseen);
      if (dyn[in->a] ? (!dyn[def] || num[def]) :
		       (!num[def] || dyn[def]))
	goto done;
      break;
    case XI_OP_UNM:
      XI_ELIG_NUMOP(in->a, 0, hdrseen);
      if (!num[def] || dyn[def]) goto done;
      break;
    case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
    case XI_OP_DIV: case XI_OP_MOD:
      XI_ELIG_NUMOP(in->a, 0, hdrseen);
      XI_ELIG_NUMOP(in->b, 0, hdrseen);
      if (!num[def] || dyn[def]) goto done;
      break;
    case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
      XI_ELIG_CHK_TGET(in, 1);
      if (!dyn[def] || num[def]) goto done;
      break;
    default:
      goto done;
    }
    hdrseen[def] = 1;
  }
  {
    uint32_t ca[2], k;
    ca[0] = cmp->a; ca[1] = cmp->b;
    for (k = 0; k < 2; k++) {
      uint32_t a = ca[k];
      if (dblock[a] == lp->header && dop[a] != 255 && !hdrseen[a])
	goto done;
    }
  }

  /* Latch data must be straight-line numeric/load ops; final terminator BR. */
  for (j = 0; j + 1 < lb->ninsns; j++) {
    const XIInsn *in = &insns[lb->first_insn + j];
    uint32_t op = in->op, def = in->def;
    if (def >= ndefs || dblock[def] != lp->latch || tab[def] ||
	!(num[def] || dyn[def]))
      goto done;
    switch (op) {
    case XI_OP_CONST:
      if (in->imm >= xi->nconsts ||
	  consts[in->imm].tag != XI_C_NUM || !num[def] || dyn[def])
	goto done;
      break;
    case XI_OP_MOV:
      XI_ELIG_NUMOP(in->a, 1, latchseen);
      if (dyn[in->a] ? (!dyn[def] || num[def]) :
		       (!num[def] || dyn[def]))
	goto done;
      break;
    case XI_OP_UNM:
      XI_ELIG_NUMOP(in->a, 1, latchseen);
      if (!num[def] || dyn[def]) goto done;
      break;
    case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
    case XI_OP_DIV: case XI_OP_MOD:
      XI_ELIG_NUMOP(in->a, 1, latchseen);
      XI_ELIG_NUMOP(in->b, 1, latchseen);
      if (!num[def] || dyn[def]) goto done;
      break;
    case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
      XI_ELIG_CHK_TGET(in, 0);
      if (!dyn[def] || num[def]) goto done;
      break;
    default:
      goto done;
    }
    latchseen[def] = 1;
  }
  {
    const XIInsn *last = &insns[lb->first_insn + lb->ninsns - 1];
    if (last->op != XI_OP_BR || last->def != XI_NODEF) goto done;
  }
#undef XI_ELIG_CHK_TGET
#undef XI_ELIG_NUMOP

  /* Any outside def referenced by the loop must be either a numeric CONST
  ** (constant-folded) or have a scalar destination slot for entry SLOAD. */
  {
    uint32_t uses[2], nu, k;
    for (j = 0; j < hb->nphis; j++) {
      const XIPhi *p = &phis[hb->first_phi + j];
      if (p->def >= ndefs || !live[p->def]) continue;
      for (i = 0; i < p->nargs; i++) {
	uint32_t a = phiargs[p->arg_first + i];
	if (dblock[a] != lp->header && dblock[a] != lp->latch &&
	    dop[a] != XI_OP_CONST) {
	  const XIDefSlot *ds = &defslots[a];
	  if (ds->slot == XI_NOSLOT || ds->nslots != 1 ||
	      ds->slot >= xi->framesize)
	    goto done;
	}
      }
    }
    nu = 2; uses[0] = cmp->a; uses[1] = cmp->b;
    for (k = 0; k < nu; k++) {
      uint32_t a = uses[k];
      if (dblock[a] != lp->header && dblock[a] != lp->latch &&
	  dop[a] != XI_OP_CONST) {
	const XIDefSlot *ds = &defslots[a];
	if (ds->slot == XI_NOSLOT || ds->nslots != 1 ||
	    ds->slot >= xi->framesize)
	  goto done;
      }
    }
    for (j = 0; j + 2 < hb->ninsns; j++) {
      const XIInsn *in = &insns[hb->first_insn + j];
      uint32_t op = in->op;
      if (op == XI_OP_MOV || op == XI_OP_UNM) {
	nu = 1; uses[0] = in->a;
      } else if (op == XI_OP_ADD || op == XI_OP_SUB || op == XI_OP_MUL ||
		 op == XI_OP_DIV || op == XI_OP_MOD) {
	nu = 2; uses[0] = in->a; uses[1] = in->b;
      } else if (op == XI_OP_TGETV) {
	nu = 2; uses[0] = in->a; uses[1] = in->b;
      } else if (op == XI_OP_TGETS || op == XI_OP_TGETB) {
	nu = 1; uses[0] = in->a;
      } else {
	nu = 0;
      }
      for (k = 0; k < nu; k++) {
	uint32_t a = uses[k];
	if (dblock[a] != lp->header && dblock[a] != lp->latch &&
	    dop[a] != XI_OP_CONST) {
	  const XIDefSlot *ds = &defslots[a];
	  if (ds->slot == XI_NOSLOT || ds->nslots != 1 ||
	      ds->slot >= xi->framesize)
	    goto done;
	}
      }
    }
    for (j = 0; j + 1 < lb->ninsns; j++) {
      const XIInsn *in = &insns[lb->first_insn + j];
      uint32_t op = in->op;
      if (op == XI_OP_MOV || op == XI_OP_UNM) {
	nu = 1; uses[0] = in->a;
      } else if (op == XI_OP_ADD || op == XI_OP_SUB || op == XI_OP_MUL ||
		 op == XI_OP_DIV || op == XI_OP_MOD) {
	nu = 2; uses[0] = in->a; uses[1] = in->b;
      } else if (op == XI_OP_TGETV) {
	nu = 2; uses[0] = in->a; uses[1] = in->b;
      } else if (op == XI_OP_TGETS || op == XI_OP_TGETB) {
	nu = 1; uses[0] = in->a;
      } else {
	nu = 0;
      }
      for (k = 0; k < nu; k++) {
	uint32_t a = uses[k];
	if (dblock[a] != lp->header && dblock[a] != lp->latch &&
	    dop[a] != XI_OP_CONST) {
	  const XIDefSlot *ds = &defslots[a];
	  if (ds->slot == XI_NOSLOT || ds->nslots != 1 ||
	      ds->slot >= xi->framesize)
	    goto done;
	}
      }
    }
  }
  eligible = 1;
done:
  if (num) lj_mem_freevec(G(L), num, ndefs ? ndefs : 1, uint8_t);
  if (tab) lj_mem_freevec(G(L), tab, ndefs ? ndefs : 1, uint8_t);
  if (dyn) lj_mem_freevec(G(L), dyn, ndefs ? ndefs : 1, uint8_t);
  if (dop) lj_mem_freevec(G(L), dop, ndefs ? ndefs : 1, uint8_t);
  if (live) lj_mem_freevec(G(L), live, ndefs ? ndefs : 1, uint8_t);
  if (exituse) lj_mem_freevec(G(L), exituse, ndefs ? ndefs : 1, uint8_t);
  if (hdrseen) lj_mem_freevec(G(L), hdrseen, ndefs ? ndefs : 1, uint8_t);
  if (latchseen) lj_mem_freevec(G(L), latchseen, ndefs ? ndefs : 1, uint8_t);
  if (dblock) lj_mem_freevec(G(L), dblock, ndefs ? ndefs : 1, uint32_t);
  if (head) lj_mem_freevec(G(L), head, ndefs ? ndefs : 1, uint32_t);
  if (to) lj_mem_freevec(G(L), to, edgecap ? edgecap : 1, uint32_t);
  if (next) lj_mem_freevec(G(L), next, edgecap ? edgecap : 1, uint32_t);
  if (q) lj_mem_freevec(G(L), q, ndefs ? ndefs : 1, uint32_t);
  return eligible;
}

/* M6 generalized eligibility: M5 single natural acyclic-interior loop plus
** body raw table stores (TSETV/TSETS/TSETB) to outside-loop parameter or
** local TNEW/TDUP table bases with guard-before-effect/post-effect snapshot
** ordering. No table/function values in live PHIs, no table load escaping
** to exit or used in equality/branch/key contexts, and no calls, allocations
** inside the loop, returns, or effectful table values.
*/
enum {
  XIK_NONE = 0, XIK_NUM, XIK_BOOL, XIK_TAB, XIK_DYN, XIK_SCALAR, XIK_FUNC, XIK_OTHER
};
#define XI_PHI_OP 255u


/* M8 outer-shape precheck. Runs only when GETUPVAL/CALL appear in the LXIR.
** The accepted outer must be effect-free and contain exactly one upvalue
** lookup and one direct call site in the linear loop body. This scan is
** allocation-free and rejects any table/string/allocation/store/global/
** branch/return-form operations before the generic M5-M7 eligibility path. */
static int xi_m8_outer_precheck(GCproto *pt, const LXIR *xi)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIConst *consts = xi_consts(xi);
  const XIDefSlot *defslots = xi_defslots(xi);
  const XIBlock *b0;
  uint32_t n = xi->nblocks, nbc = pt->sizebc;
  uint32_t i, j, calls = 0, ugets = 0, rets = 0, pcount = 0;
  int hadnil = 0;
  if (!pt || !xi) return 0;
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP)) return 0;
  if (xi->nblocks < 2 || xi->entry != 0) return 0;
  b0 = &blocks[0];
  if (b0->nphis != 0 || b0->npreds != 0 || b0->nsucc != 1 ||
      b0->succ[0] >= n || b0->ninsns < 2) return 0;
  if ((uint64_t)b0->first_insn + b0->ninsns > xi->ninsns) return 0;
  for (j = 0; j + 1 < b0->ninsns; j++) {
    const XIInsn *in = &insns[b0->first_insn + j];
    if (in->op == XI_OP_PARAM) {
      if (pcount >= xi->numparams || in->imm != pcount ||
	  in->def == XI_NODEF || in->def >= xi->ndefs ||
	  in->a != XI_NODEF || in->b != XI_NODEF)
	return 0;
      pcount++;
    } else if (in->op == XI_OP_CONST) {
      uint32_t d;
      if (hadnil || in->imm >= xi->nconsts || in->def == XI_NODEF ||
	  in->imm == XI_NODEF || in->a != XI_NODEF || in->b != XI_NODEF ||
	  consts[in->imm].tag != XI_C_NIL)
	return 0;
      d = in->def;
      if (d >= xi->ndefs || d >= xi->ndefslots ||
	  defslots[d].slot != xi->numparams ||
	  defslots[d].nslots != xi->framesize - xi->numparams)
	return 0;
      hadnil = 1;
    } else {
      return 0;
    }
  }
  {
    const XIInsn *last = &insns[b0->first_insn + b0->ninsns - 1];
    if (last->op != XI_OP_BR || last->def != XI_NODEF ||
	last->a != XI_NODEF || last->b != XI_NODEF)
      return 0;
  }
  if (pcount != xi->numparams) return 0;
  if (xi->framesize > xi->numparams) {
    if (!hadnil) return 0;
  } else if (hadnil) {
    return 0;
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if ((uint64_t)bl->first_insn + bl->ninsns > xi->ninsns) return 0;
    if (i == 0) continue;  /* Canonical prelude already validated above. */
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t op = in->op;
      if (op >= XI_OP__MAX || in->srcpc >= nbc) return 0;
      switch (op) {
      case XI_OP_PARAM:
	return 0;
      case XI_OP_CONST:
	if (in->imm >= xi->nconsts) return 0;
	if (consts[in->imm].tag != XI_C_NUM) return 0;
	break;
      case XI_OP_MOV: case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD: case XI_OP_UNM:
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
      case XI_OP_BR: case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	break;
      case XI_OP_GETUPVAL:
	if (in->imm >= (uint32_t)pt->sizeuv) return 0;
	ugets++;
	break;
      case XI_OP_CALL:
	if (in->imm < 1 || in->imm > 8) return 0;
	if (in->b > xi->nopargs ||
	    (uint64_t)in->b + in->imm > xi->nopargs)
	  return 0;
	calls++;
	break;
      case XI_OP_RET1:
	rets++;
	break;
      default:
	return 0;
      }
    }
  }
  return calls == 1 && ugets == 1 && rets == 1;
}

/* Fixed numeric key constant for the bounded M9 TNEW raw-array shape. */
static int xi_m9_key_value(const XIConst *consts, uint32_t nconsts,
			   const uint32_t *dop, const uint32_t *dimm,
			   uint32_t kd, uint32_t ndefs, uint32_t asize,
			   lua_Number *out)
{
  uint32_t ci;
  lua_Number v;
  if (kd >= ndefs || dop[kd] != XI_OP_CONST)
    return 0;
  ci = dimm[kd];
  if (ci >= nconsts || consts[ci].tag != XI_C_NUM)
    return 0;
  v = consts[ci].num;
  if (!(v >= 1.0 && v < (lua_Number)asize))
    return 0;
  if ((lua_Number)(int32_t)v != v)
    return 0;
  *out = v;
  return 1;
}

/* M9 precheck: one straight-line body block with exactly one body-local TNEW,
** fixed in-capacity raw array accesses on that fresh table, and every read
** supplied by a preceding same-key store. Returns -1 for an invalid candidate,
** 0 when there is no body-local TNEW (existing M4/M6/M7/M8 paths unchanged),
** 1 when the bounded M9 candidate shape is statically valid.
*/
static int xi_m9_precheck(const XIBlock *blocks, const XIInsn *insns,
			  const XIPhi *phis, const uint32_t *phiargs,
			  const uint32_t *preds, const XIConst *consts,
			  const XIDefSlot *defslots, uint32_t n, uint32_t ndefs,
			  uint32_t framesize, uint32_t nbc, uint32_t nconsts,
			  uint32_t entry, uint32_t header, uint32_t latch,
			  uint32_t entry_pc, const uint8_t *body,
			  const uint32_t *dblock, const uint32_t *dop,
			  const uint32_t *dimm)
{
  uint32_t i, j, k, q, td = XI_NODEF, tnew_pc = XI_NODEF;
  uint32_t tnew_count = 0, body_tnew_count = 0, body_count = 0;
  uint32_t tnew_idx = XI_NODEF, last_tab_pc = XI_NODEF;
  uint32_t stores = 0, reads = 0, asize = 0, phi_tnew = 0;
  const XIBlock *bb;
  for (i = 0; i < n; i++)
    if (body[i]) body_count++;
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      if (in->op == XI_OP_TNEW) {
	tnew_count++;
	if (body[i]) {
	  body_tnew_count++;
	  td = in->def;
	  tnew_pc = in->srcpc;
	  tnew_idx = j;
	}
      }
    }
  }
  if (!body_tnew_count) return 0;
  if (body_tnew_count != 1 || tnew_count != 1 ||
      td == XI_NODEF || td >= ndefs)
    return -1;
  if (body_count != 1 || !body[latch] || entry != latch ||
      blocks[latch].nphis != 0 || blocks[latch].ninsns < 2 ||
      dblock[td] != latch || dop[td] != XI_OP_TNEW)
    return -1;
  bb = &blocks[latch];
  if (tnew_idx == XI_NODEF || tnew_idx + 1 >= bb->ninsns)
    return -1;
  {
    const XIInsn *tnew = &insns[bb->first_insn + tnew_idx];
    const XIInsn *last = &insns[bb->first_insn + bb->ninsns - 1];
    if (tnew->def != td || tnew->a != XI_NODEF || tnew->b != XI_NODEF ||
	tnew->srcpc < entry_pc || tnew->srcpc >= nbc ||
	last->op != XI_OP_BR || last->def != XI_NODEF ||
	last->a != XI_NODEF || last->b != XI_NODEF ||
	bb->nsucc != 1 || bb->succ[0] != header)
      return -1;
    if (XI_TNEW_HBITS(tnew->imm) != 0)
      return -1;
    asize = XI_TNEW_ASIZE(tnew->imm);
    if (asize < 1 || asize > 0x801u)
      return -1;
    if (defslots[td].slot == XI_NOSLOT || defslots[td].nslots != 1 ||
	defslots[td].slot >= framesize)
      return -1;
  }
  /* No other allocation/call/upvalue/string-key vocabulary, no table ops
  ** outside the bounded body, and no live/escaping PHI use of the fresh
  ** table def. The unchanged workload's lowerer emits one dead frame-slot
  ** header PHI whose latch argument is the fresh TNEW def (slot matches
  ** the TNEW defslot; no body/exit use). It is skipped by liveness in the
  ** builder and is not an escaping table PHI; tolerate only that shape. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      for (k = 0; k < p->nargs; k++) {
	if (phiargs[p->arg_first + k] != td) continue;
	if (i != header || p->slot != defslots[td].slot ||
	    p->nargs != blocks[header].npreds || p->nargs != 2)
	  return -1;
	{
	  uint32_t lpred = XI_NODEF;
	  for (q = 0; q < blocks[header].npreds; q++)
	    if (preds[blocks[header].first_pred + q] == latch) {
	      if (lpred != XI_NODEF) return -1;
	      lpred = q;
	    }
	  if (lpred == XI_NODEF || k != lpred)
	    return -1;
	}
	phi_tnew++;
	if (phi_tnew > 1)
	  return -1;
      }
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t op = in->op;
      if (op == XI_OP_TDUP || op == XI_OP_GETUPVAL || op == XI_OP_CALL ||
	  op == XI_OP_TSETS || op == XI_OP_TGETS)
	return -1;
      if (!body[i] &&
	  (op == XI_OP_TNEW || op == XI_OP_TGETV || op == XI_OP_TGETB ||
	   op == XI_OP_TSETV || op == XI_OP_TSETB))
	return -1;
    }
  }
  /* Straight-line body in source order with effect/access PC ordering. */
  for (j = 0; j < bb->ninsns; j++) {
    const XIInsn *in = &insns[bb->first_insn + j];
    uint32_t op = in->op, p = in->srcpc;
    if (p < entry_pc || p >= nbc)
      return -1;
    if (j == bb->ninsns - 1)
      break;  /* Final BR validated above. */
    if (op == XI_OP_BR || op == XI_OP_BRTRUE || op == XI_OP_BRFALSE)
      return -1;
    if (op == XI_OP_TNEW) {
      if (j != tnew_idx || in->def != td || p != tnew_pc)
	return -1;
    } else if (j > tnew_idx && p <= tnew_pc) {
      return -1;
    }
    if (op == XI_OP_TSETV || op == XI_OP_TSETB ||
	op == XI_OP_TGETV || op == XI_OP_TGETB) {
      if (td == XI_NODEF || j <= tnew_idx || p <= tnew_pc ||
	  (last_tab_pc != XI_NODEF && p <= last_tab_pc))
	return -1;
      last_tab_pc = p;
      if (in->a != td)
	return -1;
      if (op == XI_OP_TSETB || op == XI_OP_TGETB) {
	lua_Number kv;
	int found = 0;
	if (in->imm < 1 || in->imm > 0xffu || in->imm >= asize)
	  return -1;
	if (op == XI_OP_TSETB) {
	  if (in->b >= ndefs)
	    return -1;
	  stores++;
	  continue;
	}
	kv = (lua_Number)in->imm;
	for (q = tnew_idx + 1; q < j; q++) {
	  const XIInsn *prev = &insns[bb->first_insn + q];
	  lua_Number pkv;
	  if (prev->a != td) continue;
	  if (prev->op == XI_OP_TSETB && prev->imm >= 1 &&
	      prev->imm < asize) {
	    if ((lua_Number)prev->imm == kv) { found = 1; break; }
	  } else if (prev->op == XI_OP_TSETV &&
		     xi_m9_key_value(consts, nconsts, dop, dimm, prev->b,
				     ndefs, asize, &pkv) && pkv == kv) {
	    found = 1; break;
	  }
	}
	if (!found)
	  return -1;
	reads++;
      } else {
	lua_Number kv;
	int found = 0;
	if (!xi_m9_key_value(consts, nconsts, dop, dimm, in->b, ndefs,
			     asize, &kv))
	  return -1;
	if (op == XI_OP_TSETV) {
	  if (in->imm >= ndefs)
	    return -1;
	  stores++;
	  continue;
	}
	for (q = tnew_idx + 1; q < j; q++) {
	  const XIInsn *prev = &insns[bb->first_insn + q];
	  lua_Number pkv;
	  if (prev->a != td) continue;
	  if (prev->op == XI_OP_TSETB && prev->imm >= 1 &&
	      prev->imm < asize) {
	    if ((lua_Number)prev->imm == kv) { found = 1; break; }
	  } else if (prev->op == XI_OP_TSETV &&
		     xi_m9_key_value(consts, nconsts, dop, dimm, prev->b,
				     ndefs, asize, &pkv) && pkv == kv) {
	    found = 1; break;
	  }
	}
	if (!found)
	  return -1;
	reads++;
      }
    }
  }
  if (stores == 0 || reads == 0)
    return -1;
  return 1;
}

static int xi_compute_eligibility(lua_State *L, GCproto *pt, const LXIR *xi)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIPhi *phis = xi_phis(xi);
  const uint32_t *phiargs = xi_phiargs(xi);
  const XIConst *consts = xi_consts(xi);
  const uint32_t *preds = xi_preds(xi);
  const uint32_t *opargs = xi_opargs(xi);
  const XIDefSlot *defslots = xi_defslots(xi);
  const uint8_t *preq = xi_paramreq(xi);
  const XILoop *lp;
  uint32_t n = xi->nblocks, ndefs = xi->ndefs, nbc = pt->sizebc;
  uint32_t nd = ndefs ? ndefs : 1;
  uint32_t loop_pc, entry_pc, entry = XI_NODEF, other;
  uint8_t *mark = NULL, *cond = NULL, *body = NULL, *entryblk = NULL;
  uint8_t *reachE = NULL, *reachL = NULL, *reachH = NULL, *canE = NULL;
  uint8_t *kind = NULL, *used = NULL, *exituse = NULL, *live = NULL;
  uint8_t *outused = NULL, *tprov = NULL, *effseen = NULL;
  uint32_t *dblock = NULL, *dop = NULL, *da = NULL, *db = NULL, *dimm = NULL;
  uint32_t *minpc = NULL, *maxpc = NULL, *stack = NULL, *indeg = NULL;
  uint32_t i, j, k, top, cnt;
  int eligible = 0;
  int m8 = 0, m9 = 0;

  if (xi_compute_eligibility_m4(L, pt, xi)) return 1;
  if (xi->nloops != 1) return 0;
  lp = &xi_loops(xi)[0];
  if ((lp->flags & ~(XI_LOOP_SIMPLE|XI_LOOP_BODY_CFG)) != 0 ||
      !(lp->flags & (XI_LOOP_SIMPLE|XI_LOOP_BODY_CFG)))
    return 0;
  if (lp->loop_pc >= nbc || lp->entry_pc != lp->loop_pc + 1 ||
      lp->entry_pc >= nbc)
    return 0;
  if (bc_op(lj_xi_norm_bc(L, pt, lp->loop_pc)) != BC_LOOP)
    return 0;
  if (lp->header >= n || lp->latch >= n || lp->header == lp->latch)
    return 0;
  loop_pc = lp->loop_pc;
  entry_pc = lp->entry_pc;
  {
    uint32_t mi;
    for (mi = 0; mi < xi->ninsns; mi++) {
      uint32_t mop = insns[mi].op;
      if (mop == XI_OP_GETUPVAL || mop == XI_OP_CALL) { m8 = 1; break; }
    }
  }
  if (m8 && !xi_m8_outer_precheck(pt, xi)) return 0;

  mark = lj_mem_newvec(L, n ? n : 1, uint8_t);
  cond = lj_mem_newvec(L, n ? n : 1, uint8_t);
  body = lj_mem_newvec(L, n ? n : 1, uint8_t);
  entryblk = lj_mem_newvec(L, n ? n : 1, uint8_t);
  reachE = lj_mem_newvec(L, n ? n : 1, uint8_t);
  reachL = lj_mem_newvec(L, n ? n : 1, uint8_t);
  reachH = lj_mem_newvec(L, n ? n : 1, uint8_t);
  canE = lj_mem_newvec(L, n ? n : 1, uint8_t);
  kind = lj_mem_newvec(L, nd, uint8_t);
  used = lj_mem_newvec(L, nd, uint8_t);
  exituse = lj_mem_newvec(L, nd, uint8_t);
  live = lj_mem_newvec(L, nd, uint8_t);
  outused = lj_mem_newvec(L, nd, uint8_t);
  tprov = lj_mem_newvec(L, nd, uint8_t);
  effseen = lj_mem_newvec(L, n ? n : 1, uint8_t);
  dblock = lj_mem_newvec(L, nd, uint32_t);
  dop = lj_mem_newvec(L, nd, uint32_t);
  da = lj_mem_newvec(L, nd, uint32_t);
  db = lj_mem_newvec(L, nd, uint32_t);
  dimm = lj_mem_newvec(L, nd, uint32_t);
  minpc = lj_mem_newvec(L, n ? n : 1, uint32_t);
  maxpc = lj_mem_newvec(L, n ? n : 1, uint32_t);
  stack = lj_mem_newvec(L, n ? n : 1, uint32_t);
  indeg = lj_mem_newvec(L, n ? n : 1, uint32_t);
  memset(mark, 0, n ? n : 1);
  memset(cond, 0, n ? n : 1);
  memset(body, 0, n ? n : 1);
  memset(entryblk, 0, n ? n : 1);
  memset(reachE, 0, n ? n : 1);
  memset(reachL, 0, n ? n : 1);
  memset(reachH, 0, n ? n : 1);
  memset(canE, 0, n ? n : 1);
  memset(kind, 0, nd);
  memset(used, 0, nd);
  memset(exituse, 0, nd);
  memset(live, 0, nd);
  memset(outused, 0, nd);
  memset(tprov, 0, nd);
  memset(effseen, 0, n ? n : 1);
  for (i = 0; i < nd; i++) {
    dblock[i] = XI_NODEF;
    dop[i] = XI_PHI_OP;
    da[i] = db[i] = dimm[i] = XI_NODEF;
  }

  /* Block/insn metadata ranges and def ownership. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if ((uint64_t)bl->first_insn + bl->ninsns > xi->ninsns ||
	(uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	(uint64_t)bl->first_pred + bl->npreds > xi->npreds ||
	bl->ninsns == 0 || bl->nsucc > 2)
      goto done;
    minpc[i] = UINT32_MAX;
    maxpc[i] = 0;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= ndefs || dblock[p->def] != XI_NODEF ||
	  (uint64_t)p->arg_first + p->nargs > xi->nphiargs)
	goto done;
      dblock[p->def] = i;
      dop[p->def] = XI_PHI_OP;
      da[p->def] = db[p->def] = dimm[p->def] = XI_NODEF;
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t op = in->op;
      if (op >= XI_OP__MAX || in->srcpc >= nbc) goto done;
      if (in->srcpc < minpc[i]) minpc[i] = in->srcpc;
      if (in->srcpc > maxpc[i]) maxpc[i] = in->srcpc;
      if (in->def != XI_NODEF) {
	if (in->def >= ndefs || dblock[in->def] != XI_NODEF) goto done;
	dblock[in->def] = i;
	dop[in->def] = op;
	da[in->def] = in->a;
	db[in->def] = in->b;
	dimm[in->def] = in->imm;
      }
      if (op == XI_OP_PARAM) {
	if (i != 0 || in->def == XI_NODEF || in->imm >= xi->numparams)
	  goto done;
      } else if (op == XI_OP_CONST) {
	if (in->def == XI_NODEF || in->imm >= xi->nconsts) goto done;
      }
    }
  }
  for (i = 0; i < nd; i++)
    if (i < ndefs && dblock[i] == XI_NODEF) goto done;

  /* Natural loop mark: all blocks reaching latch without crossing header. */
  mark[lp->header] = 1;
  mark[lp->latch] = 1;
  top = 0;
  stack[top++] = lp->latch;
  cnt = (lp->header == lp->latch) ? 1 : 2;
  if (cnt == 2) cnt = 2;
  while (top > 0) {
    uint32_t x = stack[--top];
    const XIBlock *bl = &blocks[x];
    if ((uint64_t)bl->first_pred + bl->npreds > xi->npreds) goto done;
    for (j = 0; j < bl->npreds; j++) {
      uint32_t p = preds[bl->first_pred + j];
      if (p >= n) goto done;
      if (p == lp->header) continue;
      if (!mark[p]) {
	if (cnt >= n) goto done;
	mark[p] = 1;
	cnt++;
	stack[top++] = p;
      }
    }
  }
  {
    const XIBlock *hb = &blocks[lp->header];
    const XIBlock *lb = &blocks[lp->latch];
    int saw_latch = 0;
    if (hb->npreds != 2 || lb->nsucc != 1 || lb->succ[0] != lp->header)
      goto done;
    for (j = 0; j < hb->npreds; j++) {
      uint32_t p = preds[hb->first_pred + j];
      if (p >= n) goto done;
      if (p == lp->latch) {
	if (saw_latch) goto done;
	saw_latch = 1;
      } else {
	other = p;
      }
    }
    if (!saw_latch || other >= n || other == lp->header || mark[other])
      goto done;
    for (j = 0; j < lb->npreds; j++) {
      uint32_t p = preds[lb->first_pred + j];
      if (p >= n || !mark[p]) goto done;
    }
  }

  /* Partition marked blocks into condition/body regions by source PC. */
  for (i = 0; i < n; i++) {
    if (!mark[i]) continue;
    if (maxpc[i] < loop_pc) {
      cond[i] = 1;
    } else if (minpc[i] >= entry_pc) {
      body[i] = 1;
    } else {
      goto done;
    }
  }
  if (!cond[lp->header] || !body[lp->latch]) goto done;

  /* Condition edges: condition -> condition | body entry | outside exit.
  ** Body edges: body -> body, except latch -> header. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (cond[i]) {
      if (bl->nsucc == 0 || bl->nsucc > 2) goto done;
      for (j = 0; j < bl->nsucc; j++) {
	uint32_t s = bl->succ[j];
	if (s >= n) goto done;
	if (s == lp->header) goto done;
	if (mark[s]) {
	  if (!cond[s] && s != XI_NODEF) {
	    if (i == lp->header && j < 2) {
	      /* body entry candidate is validated below; reject other body */
	      if (body[s] && minpc[s] != entry_pc) goto done;
	    } else if (body[s] && minpc[s] != entry_pc) {
	      goto done;
	    }
	  }
	}
      }
    } else if (body[i]) {
      if (i == lp->latch) continue;
      for (j = 0; j < bl->nsucc; j++) {
	uint32_t s = bl->succ[j];
	if (s >= n || !mark[s] || !body[s]) goto done;
      }
    }
  }

  /* Select unique body entry block at entry_pc whose predecessors are all
  ** condition blocks (excludes compiler BK_COPY aliases at the same srcpc). */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    int allcond = 1;
    if (!body[i] || minpc[i] != entry_pc) continue;
    if (bl->npreds == 0) continue;
    for (j = 0; j < bl->npreds; j++) {
      uint32_t p = preds[bl->first_pred + j];
      if (p >= n || !mark[p] || !cond[p]) { allcond = 0; break; }
    }
    if (allcond) {
      if (entry != XI_NODEF) goto done;
      entry = i;
    }
  }
  if (entry == XI_NODEF) goto done;
  entryblk[entry] = 1;

  /* Body forward reachability from entry and reverse reachability to latch. */
  top = 0;
  reachE[entry] = 1;
  stack[top++] = entry;
  while (top > 0) {
    uint32_t x = stack[--top];
    const XIBlock *bl = &blocks[x];
    if (x == lp->latch) continue;
    for (j = 0; j < bl->nsucc; j++) {
      uint32_t s = bl->succ[j];
      if (s < n && body[s] && !reachE[s]) {
	reachE[s] = 1;
	if (top >= n) goto done;
	stack[top++] = s;
      }
    }
  }
  reachL[lp->latch] = 1;
  {
    int changed = 1;
    while (changed) {
      changed = 0;
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	if (!body[i] || reachL[i]) continue;
	if (i != lp->latch) {
	  for (j = 0; j < bl->nsucc; j++) {
	    uint32_t s = bl->succ[j];
	    if (s < n && body[s] && reachL[s]) {
	      reachL[i] = 1; changed = 1; break;
	    }
	  }
	}
      }
    }
  }
  for (i = 0; i < n; i++) {
    if (body[i] && (!reachE[i] || !reachL[i])) goto done;
  }

  /* Condition forward reachability from header and reverse reachability to
  ** entry; all condition blocks must be on header->...->entry paths. */
  reachH[lp->header] = 1;
  top = 0;
  stack[top++] = lp->header;
  while (top > 0) {
    uint32_t x = stack[--top];
    const XIBlock *bl = &blocks[x];
    for (j = 0; j < bl->nsucc; j++) {
      uint32_t s = bl->succ[j];
      if (s < n && cond[s] && !reachH[s]) {
	reachH[s] = 1;
	if (top >= n) goto done;
	stack[top++] = s;
      }
    }
  }
  for (i = 0; i < n; i++)
    if (cond[i] && !reachH[i]) goto done;
  {
    int changed = 1;
    for (i = 0; i < n; i++) {
      const XIBlock *bl = &blocks[i];
      if (!cond[i]) continue;
      for (j = 0; j < bl->nsucc; j++) {
	if (bl->succ[j] == entry) canE[i] = 1;
      }
    }
    while (changed) {
      changed = 0;
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	if (!cond[i] || canE[i]) continue;
	for (j = 0; j < bl->nsucc; j++) {
	  uint32_t s = bl->succ[j];
	  if (s < n && cond[s] && canE[s]) {
	    canE[i] = 1; changed = 1; break;
	  }
	}
      }
    }
    for (i = 0; i < n; i++)
      if (cond[i] && !canE[i]) goto done;
  }

  /* Acyclicity of condition and body regions excluding latch->header. */
  for (i = 0; i < n; i++) indeg[i] = 0;
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!cond[i]) continue;
    for (j = 0; j < bl->nsucc; j++) {
      uint32_t s = bl->succ[j];
      if (s < n && cond[s]) indeg[s]++;
    }
  }
  top = 0;
  for (i = 0; i < n; i++)
    if (cond[i] && indeg[i] == 0) stack[top++] = i;
  cnt = 0;
  for (k = 0; k < top; ) {
    uint32_t x = stack[k++];
    const XIBlock *bl = &blocks[x];
    cnt++;
    for (j = 0; j < bl->nsucc; j++) {
      uint32_t s = bl->succ[j];
      if (s < n && cond[s] && --indeg[s] == 0) stack[top++] = s;
    }
  }
  {
    uint32_t cc = 0;
    for (i = 0; i < n; i++) if (cond[i]) cc++;
    if (cnt != cc) goto done;
  }
  for (i = 0; i < n; i++) indeg[i] = 0;
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!body[i]) continue;
    for (j = 0; j < bl->nsucc; j++) {
      uint32_t s = bl->succ[j];
      if (i != lp->latch && s < n && body[s]) indeg[s]++;
    }
  }
  top = 0;
  for (i = 0; i < n; i++)
    if (body[i] && indeg[i] == 0) stack[top++] = i;
  cnt = 0;
  for (k = 0; k < top; ) {
    uint32_t x = stack[k++];
    const XIBlock *bl = &blocks[x];
    cnt++;
    if (x == lp->latch) continue;
    for (j = 0; j < bl->nsucc; j++) {
      uint32_t s = bl->succ[j];
      if (s < n && body[s] && --indeg[s] == 0) stack[top++] = s;
    }
  }
  {
    uint32_t bc = 0;
    for (i = 0; i < n; i++) if (body[i]) bc++;
    if (cnt != bc) goto done;
  }

  /* M8 accepted outer: one straight-line body block (entry == latch), no
  ** phis or data branches, exactly one GETUPVAL followed by one CALL. */
  if (m8) {
    uint32_t bcount = 0, ng = 0, nc = 0, ugpc = XI_NODEF, cpc = XI_NODEF;
    const XIBlock *bb;
    for (i = 0; i < n; i++) if (body[i]) bcount++;
    if (bcount != 1 || entry != lp->latch ||
	blocks[lp->latch].nphis != 0)
      goto done;
    bb = &blocks[lp->latch];
    if (bb->ninsns < 2) goto done;
    for (j = 0; j + 1 < bb->ninsns; j++) {
      const XIInsn *in = &insns[bb->first_insn + j];
      uint32_t op = in->op;
      if (op == XI_OP_BR || op == XI_OP_BRTRUE || op == XI_OP_BRFALSE)
	goto done;
      if (op == XI_OP_GETUPVAL) { ng++; ugpc = in->srcpc; }
      else if (op == XI_OP_CALL) { nc++; cpc = in->srcpc; }
    }
    if (ng != 1 || nc != 1 || ugpc >= cpc ||
	ugpc < entry_pc || cpc >= nbc)
      goto done;
  }
  {
    int m9r = xi_m9_precheck(blocks, insns, phis, phiargs, preds, consts,
			     defslots, n, ndefs, xi->framesize, nbc,
			     xi->nconsts, entry, lp->header, lp->latch,
			     entry_pc, body, dblock, dop, dimm);
    if (m9r < 0) goto done;
    if (m9r > 0) m9 = 1;
  }

  /* Guard-before-effect / post-effect resume PC ordering (static): a body
  ** store must execute in source-PC forward order and no post-store body
  ** block reachable in the same iteration may start at or before it.
  */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!body[i]) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t p, q;
      if (in->op != XI_OP_TSETV && in->op != XI_OP_TSETS &&
	  in->op != XI_OP_TSETB)
	continue;
#ifdef LUAJIT_ENABLE_TABLE_BUMP
      /* Build-time table bump mutates bytecode during trace recording.
      ** M6 raw stores use the default non-bump recorder only. */
      goto done;
#endif
      p = in->srcpc;
      if (p < entry_pc) goto done;  /* Store source PC must be in the body. */
      for (q = j + 1; q < bl->ninsns; q++) {
	const XIInsn *later = &insns[bl->first_insn + q];
	if (later->srcpc <= p) goto done;
      }
      memset(effseen, 0, n ? n : 1);
      top = 0;
      stack[top++] = i;
      effseen[i] = 1;
      while (top > 0) {
	uint32_t x = stack[--top];
	const XIBlock *xb = &blocks[x];
	if (x == lp->latch) continue;
	for (q = 0; q < xb->nsucc; q++) {
	  uint32_t s = xb->succ[q];
	  if (s >= n) goto done;
	  if (minpc[s] <= p) goto done;
	  if (!body[s]) continue;
	  {
	    /* Every instruction reachable after the store in the body,
	    ** including arithmetic that may emit a numeric-string conversion
	    ** guard in M7, must have a strictly later source PC. */
	    uint32_t wi;
	    for (wi = 0; wi < blocks[s].ninsns; wi++) {
	      if (insns[blocks[s].first_insn + wi].srcpc <= p)
		goto done;
	    }
	  }
	  if (!effseen[s]) {
	    if (top >= n) goto done;
	    effseen[s] = 1;
	    stack[top++] = s;
	  }
	}
      }
    }
  }

  /* Validate PHI arg shapes and block/insn vocabulary; gather initial kinds. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= ndefs || dblock[p->def] != i || p->nargs != bl->npreds)
	goto done;
      for (k = 0; k < p->nargs; k++) {
	uint32_t a = phiargs[p->arg_first + k];
	if (a >= ndefs || dblock[a] == XI_NODEF) goto done;
      }
    }
    if (mark[i]) {
      const XIInsn *last = &insns[bl->first_insn + bl->ninsns - 1];
      uint32_t op = last->op, data_end;
      uint32_t cmpdef_here = XI_NODEF;
      int paired_cmp = 0;
      if (op == XI_OP_BR) {
	if (last->def != XI_NODEF || bl->nsucc != 1 ||
	    bl->succ[0] >= n)
	  goto done;
	if (i == lp->latch && bl->succ[0] != lp->header) goto done;
	data_end = bl->ninsns - 1;
      } else if (op == XI_OP_BRTRUE || op == XI_OP_BRFALSE) {
	if (last->def != XI_NODEF || last->a >= ndefs ||
	    bl->nsucc != 2 || bl->succ[0] >= n || bl->succ[1] >= n ||
	    bl->succ[0] == bl->succ[1])
	  goto done;
	data_end = bl->ninsns - 1;
	if (bl->ninsns >= 2) {
	  const XIInsn *prev = &insns[bl->first_insn + bl->ninsns - 2];
	  if (prev->op >= XI_OP_EQ && prev->op <= XI_OP_GE) {
	    if (op != XI_OP_BRTRUE || prev->def == XI_NODEF ||
		prev->def >= ndefs || last->a != prev->def)
	      goto done;
	    paired_cmp = 1;
	    cmpdef_here = prev->def;
	    data_end = bl->ninsns - 2;
	  }
	}
      } else {
	goto done;
      }
      for (j = 0; j < data_end; j++) {
	const XIInsn *in = &insns[bl->first_insn + j];
	uint32_t op = in->op;
	if (op == XI_OP_TSETV || op == XI_OP_TSETS ||
	    op == XI_OP_TSETB) {
	  if (in->def != XI_NODEF || !body[i]) goto done;
	  if (op == XI_OP_TSETV) {
	    if (in->a >= ndefs || in->b >= ndefs || in->imm >= ndefs)
	      goto done;
	  } else if (op == XI_OP_TSETS) {
	    if (in->a >= ndefs || in->b >= ndefs ||
		in->imm >= pt->sizekgc ||
		xi_kgc(pt, in->imm)->gch.gct != ~LJ_TSTR)
	      goto done;
	  } else {
	    if (in->a >= ndefs || in->b >= ndefs || in->imm > 0xffu)
	      goto done;
	  }
	  continue;
	}
	if (in->def == XI_NODEF || in->def >= ndefs) goto done;
	switch (op) {
	case XI_OP_CONST:
	  if (in->imm >= xi->nconsts) goto done;
	  break;
	case XI_OP_MOV: case XI_OP_UNM: case XI_OP_NOT:
	  if (in->a >= ndefs) goto done;
	  break;
	case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	case XI_OP_DIV: case XI_OP_MOD:
	  if (in->a >= ndefs || in->b >= ndefs) goto done;
	  break;
	case XI_OP_TGETV:
	  if (in->a >= ndefs || in->b >= ndefs) goto done;
	  break;
	case XI_OP_TGETS:
	  if (in->a >= ndefs) goto done;
	  if (in->imm >= pt->sizekgc ||
	      xi_kgc(pt, in->imm)->gch.gct != ~LJ_TSTR)
	    goto done;
	  break;
	case XI_OP_TGETB:
	  if (in->a >= ndefs || in->imm > 0xffu) goto done;
	  break;
	case XI_OP_TNEW:
	  if (in->def == XI_NODEF || in->def >= ndefs) goto done;
	  break;
	case XI_OP_GETUPVAL:
	  if (!m8 || !body[i] || in->imm >= (uint32_t)pt->sizeuv ||
	      in->a != XI_NODEF || in->b != XI_NODEF)
	    goto done;
	  break;
	case XI_OP_CALL:
	  if (!m8 || !body[i] || in->a >= ndefs || in->imm < 1 ||
	      in->imm > 8 || in->b > xi->nopargs ||
	      (uint64_t)in->b + in->imm > xi->nopargs)
	    goto done;
	  break;
	default:
	  goto done;
	}
      }
      if (paired_cmp && cmpdef_here != XI_NODEF) {
	const XIInsn *prev = &insns[bl->first_insn + bl->ninsns - 2];
	if (prev->a >= ndefs || prev->b >= ndefs) goto done;
      }
    } else {
      for (j = 0; j < bl->ninsns; j++) {
	const XIInsn *in = &insns[bl->first_insn + j];
	uint32_t op = in->op;
	switch (op) {
	case XI_OP_PARAM:
	  if (i != 0 || in->def == XI_NODEF || in->imm >= xi->numparams)
	    goto done;
	  break;
	case XI_OP_CONST:
	  if (in->def == XI_NODEF || in->imm >= xi->nconsts) goto done;
	  break;
	case XI_OP_MOV: case XI_OP_UNM:
	  if (in->def == XI_NODEF || in->a >= ndefs) goto done;
	  break;
	case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	case XI_OP_DIV: case XI_OP_MOD:
	  if (in->def == XI_NODEF || in->a >= ndefs || in->b >= ndefs)
	    goto done;
	  break;
	case XI_OP_TNEW: case XI_OP_TDUP:
	  if (in->def == XI_NODEF || in->def >= ndefs) goto done;
	  break;
	case XI_OP_EQ: case XI_OP_NE: case XI_OP_LT:
	case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	  if (in->def == XI_NODEF || in->a >= ndefs || in->b >= ndefs)
	    goto done;
	  break;
	case XI_OP_BR:
	  if (in->def != XI_NODEF || bl->nsucc != 1 || bl->succ[0] >= n)
	    goto done;
	  break;
	case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	  if (in->def != XI_NODEF || bl->nsucc != 2 ||
	      bl->succ[0] >= n || bl->succ[1] >= n || in->a >= ndefs)
	    goto done;
	  break;
	case XI_OP_RET0:
	  if (in->def != XI_NODEF) goto done;
	  break;
	case XI_OP_RET1:
	  if (in->def != XI_NODEF || in->a >= ndefs) goto done;
	  break;
	case XI_OP_RETN:
	  if (in->def != XI_NODEF ||
	      (uint64_t)in->a + in->imm > xi->nopargs)
	    goto done;
	  break;
	default:
	  goto done;
	}
      }
    }
  }

  /* Initial def kinds. */
  for (i = 0; i < ndefs; i++) {
    uint32_t op = dop[i];
    if (op == XI_PHI_OP) {
      kind[i] = XIK_NONE;
    } else if (op == XI_OP_PARAM) {
      uint8_t r = preq[dimm[i]];
      if ((r & ~(XI_PREQ_NUM|XI_PREQ_TAB)) != 0 ||
	  ((r & XI_PREQ_NUM) != 0 && (r & XI_PREQ_TAB) != 0))
	goto done;
      if (r & XI_PREQ_TAB) kind[i] = XIK_TAB;
      else if (r & XI_PREQ_NUM) kind[i] = XIK_NUM;
      else kind[i] = XIK_SCALAR;
    } else if (op == XI_OP_CONST) {
      uint8_t tag = consts[dimm[i]].tag;
      if (tag == XI_C_NUM) kind[i] = XIK_NUM;
      else if (tag == XI_C_NIL || tag == XI_C_FALSE || tag == XI_C_TRUE)
	kind[i] = XIK_BOOL;
      else kind[i] = XIK_OTHER;
    } else if (op == XI_OP_MOV) {
      kind[i] = XIK_NONE;
    } else if (op >= XI_OP_ADD && op <= XI_OP_UNM) {
      kind[i] = XIK_NUM;
    } else if (op == XI_OP_NOT) {
      kind[i] = XIK_BOOL;
    } else if (op >= XI_OP_EQ && op <= XI_OP_GE) {
      kind[i] = XIK_BOOL;
    } else if (op >= XI_OP_TGETV && op <= XI_OP_TGETB) {
      kind[i] = XIK_DYN;
    } else if (op == XI_OP_TNEW || op == XI_OP_TDUP) {
      kind[i] = XIK_TAB;
    } else if (op == XI_OP_GETUPVAL) {
      kind[i] = XIK_FUNC;
    } else if (op == XI_OP_CALL) {
      kind[i] = XIK_NUM;
    } else {
      kind[i] = XIK_OTHER;
    }
  }

  /* Kind fixed point through MOV and PHI. */
  {
    int changed = 1, rounds = 0;
    while (changed && rounds < (int)nd + 4) {
      changed = 0;
      rounds++;
      for (i = 0; i < ndefs; i++) {
	uint32_t op = dop[i];
	if (op == XI_OP_MOV) {
	  uint32_t s = da[i];
	  uint8_t ks;
	  if (s >= ndefs || dblock[s] == XI_NODEF) goto done;
	  ks = kind[s];
	  if (ks == XIK_NONE) continue;
	  if (kind[i] == XIK_NONE) {
	    kind[i] = ks; changed = 1;
	  } else if (kind[i] != ks && kind[i] != XIK_OTHER) {
	    kind[i] = XIK_OTHER; changed = 1;
	  }
	}
      }
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	for (j = 0; j < bl->nphis; j++) {
	  const XIPhi *p = &phis[bl->first_phi + j];
	  uint32_t d = p->def, kk;
	  uint8_t cand = XIK_NONE;
	  int conflict = 0;
	  if (kind[d] == XIK_OTHER) continue;
	  for (kk = 0; kk < p->nargs; kk++) {
	    uint32_t a = phiargs[p->arg_first + kk];
	    if (kind[a] == XIK_NONE) continue;
	    if (cand == XIK_NONE) cand = kind[a];
	    else if (kind[a] != cand) conflict = 1;
	  }
	  if (cand == XIK_NONE) continue;
	  cand = conflict ? XIK_OTHER : cand;
	  if (kind[d] == XIK_NONE) {
	    kind[d] = cand;
	    changed = 1;
	  } else if (kind[d] != cand && kind[d] != XIK_OTHER) {
	    kind[d] = XIK_OTHER;
	    changed = 1;
	  }
	}
      }
    }
  }

  /* Table-base provenance: parameter table (preq TAB) or local TNEW/TDUP,
  ** propagated through outside/loop MOV/PHI aliases only when every source
  ** def has table provenance. Stores themselves never produce values.
  */
  for (i = 0; i < ndefs; i++) {
    uint32_t op = dop[i];
    if (kind[i] == XIK_TAB &&
	(op == XI_OP_PARAM || op == XI_OP_TNEW || op == XI_OP_TDUP ||
	 op == XI_OP_MOV || op == XI_PHI_OP))
      tprov[i] = 1;
  }
  for (i = 0; i < ndefs + 2; i++) {
    int changed = 0;
    uint32_t d;
    for (d = 0; d < ndefs; d++) {
      if (tprov[d] && dop[d] == XI_OP_MOV &&
	  (da[d] >= ndefs || !tprov[da[d]])) {
	tprov[d] = 0;
	changed = 1;
      }
    }
    for (d = 0; d < n; d++) {
      const XIBlock *bl = &blocks[d];
      uint32_t pi, qi;
      for (pi = 0; pi < bl->nphis; pi++) {
	const XIPhi *p = &phis[bl->first_phi + pi];
	uint32_t pd = p->def;
	if (!tprov[pd]) continue;
	for (qi = 0; qi < p->nargs; qi++) {
	  uint32_t pa = phiargs[p->arg_first + qi];
	  if (pa >= ndefs || !tprov[pa]) {
	    tprov[pd] = 0;
	    changed = 1;
	    break;
	  }
	}
      }
    }
    if (!changed) break;
  }

  /* Validate instructions and operand kinds/consumption; mark operand uses. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t data_end, cmpdef_here = XI_NODEF;
    int paired_cmp = 0;
    const XIInsn *last;
    if (!mark[i]) continue;
    last = &insns[bl->first_insn + bl->ninsns - 1];
    data_end = bl->ninsns - 1;
    if (last->op == XI_OP_BRTRUE || last->op == XI_OP_BRFALSE) {
      if (bl->ninsns >= 2) {
	const XIInsn *prev = &insns[bl->first_insn + bl->ninsns - 2];
	if (prev->op >= XI_OP_EQ && prev->op <= XI_OP_GE) {
	  paired_cmp = 1;
	  cmpdef_here = prev->def;
	  data_end = bl->ninsns - 2;
	}
      }
    }
#define XI_USE(u_, usei_) do { \
      uint32_t u__ = (u_); \
      uint32_t ub__; \
      if (u__ >= ndefs || dblock[u__] == XI_NODEF || kind[u__] == XIK_NONE) \
	goto done; \
      if (kind[u__] == XIK_OTHER) goto done; \
      ub__ = dblock[u__]; \
      if (mark[ub__]) { \
	if (dop[u__] >= XI_OP_EQ && dop[u__] <= XI_OP_GE) { \
	  if (!(usei_) || u__ != cmpdef_here) goto done; \
	} \
	if (cond[ub__] && !(dop[u__] == XI_PHI_OP && ub__ == lp->header) && \
	    body[i]) \
	  goto done; \
	if (body[ub__] && cond[i]) goto done; \
      } \
      used[u__] = 1; \
    } while (0)

    for (j = 0; j < data_end; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t op = in->op, d = in->def;
      if (op == XI_OP_TSETV || op == XI_OP_TSETS ||
	  op == XI_OP_TSETB) {
	uint32_t bd = in->a, vd;
	const XIDefSlot *bs;
#ifdef LUAJIT_ENABLE_TABLE_BUMP
	goto done;  /* Unsupported recorder table-bump build. */
#endif
	if (in->def != XI_NODEF || !body[i] || bd >= ndefs) goto done;
	XI_USE(bd, 0);
	{
	  uint32_t m9asize = 0;
	  if (m9) {
	    if (dblock[bd] != i || dop[bd] != XI_OP_TNEW ||
		!mark[dblock[bd]] || kind[bd] != XIK_TAB || !tprov[bd])
	      goto done;
	    if (XI_TNEW_HBITS(dimm[bd]) != 0)
	      goto done;
	    m9asize = XI_TNEW_ASIZE(dimm[bd]);
	    if (m9asize < 1 || m9asize > 0x801u)
	      goto done;
	    if (op == XI_OP_TSETS)
	      goto done;
	  } else {
	    if (kind[bd] != XIK_TAB || mark[dblock[bd]] || !tprov[bd])
	      goto done;
	    if (dop[bd] != XI_OP_PARAM && dop[bd] != XI_OP_TNEW &&
		dop[bd] != XI_OP_TDUP && dop[bd] != XI_OP_MOV &&
		dop[bd] != XI_PHI_OP)
	      goto done;
	  }
	  bs = &defslots[bd];
	  if (bs->slot == XI_NOSLOT || bs->nslots != 1 ||
	      bs->slot >= xi->framesize)
	    goto done;
	if (op == XI_OP_TSETV) {
	  uint32_t kd = in->b;
	  if (kd >= ndefs) goto done;
	  XI_USE(kd, 0);
	  if (m9) {
	    lua_Number kv;
	    if (kind[kd] != XIK_NUM ||
	        !xi_m9_key_value(consts, xi->nconsts, dop, dimm, kd,
	                         ndefs, m9asize, &kv))
	      goto done;
	  } else if (!(kind[kd] == XIK_NUM || kind[kd] == XIK_SCALAR)) {
	    goto done;
	  } else if (dop[kd] == XI_OP_CONST) {
	    if (consts[dimm[kd]].tag != XI_C_NUM) goto done;
	  } else if (dblock[kd] == lp->header && dop[kd] == XI_PHI_OP) {
	    if (kind[kd] != XIK_NUM) goto done;
	  } else if (!mark[dblock[kd]]) {
	    /* outside numeric/scalar slot key */
	  } else {
	    goto done;
	  }
	  vd = in->imm;
	} else {
	  vd = in->b;
	  if (op == XI_OP_TSETS &&
	      (in->imm >= pt->sizekgc ||
	       xi_kgc(pt, in->imm)->gch.gct != ~LJ_TSTR))
	    goto done;
	  if (op == XI_OP_TSETB &&
	      (in->imm > 0xffu || (m9 && in->imm >= m9asize))) goto done;

	}
	if (vd >= ndefs) goto done;
	XI_USE(vd, 0);
	if (m9) {
	  if (!(kind[vd] == XIK_NUM || kind[vd] == XIK_DYN))
	    goto done;
	} else if (!(kind[vd] == XIK_NUM || kind[vd] == XIK_BOOL ||
		     kind[vd] == XIK_DYN)) {
	  goto done;
	}
        }
	continue;
      }
      if (d >= ndefs || dblock[d] != i) goto done;
      switch (op) {
      case XI_OP_CONST:
	if (in->imm >= xi->nconsts) goto done;
	if (kind[d] != XIK_NUM && kind[d] != XIK_BOOL) goto done;
	break;
      case XI_OP_TNEW: {
	if (!m9 || !body[i] || in->srcpc < entry_pc ||
	    in->a != XI_NODEF || in->b != XI_NODEF ||
	    XI_TNEW_HBITS(in->imm) != 0 ||
	    XI_TNEW_ASIZE(in->imm) < 1 || XI_TNEW_ASIZE(in->imm) > 0x801u)
	  goto done;
	break;
      }
      case XI_OP_MOV:
	if (in->a >= ndefs) goto done;
	XI_USE(in->a, 0);
	if (kind[d] != kind[in->a] ||
	    !(kind[d] == XIK_NUM || kind[d] == XIK_BOOL ||
	      kind[d] == XIK_DYN || kind[d] == XIK_SCALAR))
	  goto done;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	if (in->a >= ndefs || in->b >= ndefs) goto done;
	XI_USE(in->a, 0); XI_USE(in->b, 0);
	if (kind[d] != XIK_NUM) goto done;
	if (!((kind[in->a] == XIK_NUM || kind[in->a] == XIK_DYN) &&
	      (kind[in->b] == XIK_NUM || kind[in->b] == XIK_DYN)))
	  goto done;
	break;
      case XI_OP_UNM:
	if (in->a >= ndefs) goto done;
	XI_USE(in->a, 0);
	if (kind[d] != XIK_NUM ||
	    !(kind[in->a] == XIK_NUM || kind[in->a] == XIK_DYN))
	  goto done;
	break;
      case XI_OP_NOT:
	if (in->a >= ndefs) goto done;
	XI_USE(in->a, 0);
	if (kind[d] != XIK_BOOL ||
	    !(kind[in->a] == XIK_NUM || kind[in->a] == XIK_BOOL ||
	      kind[in->a] == XIK_SCALAR))
	  goto done;
	break;
      case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB: {
	uint32_t bd = in->a;
	const XIDefSlot *bs;
	uint32_t m9asize = 0;
	if (bd >= ndefs || in->def != d) goto done;

	XI_USE(bd, 0);
	if (kind[d] != XIK_DYN || kind[bd] != XIK_TAB || !tprov[bd])
	  goto done;
	if (m9) {
	  if (!body[i] || dblock[bd] != i || dop[bd] != XI_OP_TNEW ||
	      !mark[dblock[bd]])
	    goto done;
	  if (op == XI_OP_TGETS)
	    goto done;
	  if (XI_TNEW_HBITS(dimm[bd]) != 0)
	    goto done;
	  m9asize = XI_TNEW_ASIZE(dimm[bd]);
	  if (m9asize < 1 || m9asize > 0x801u)
	    goto done;
	} else {
	  if (mark[dblock[bd]])
	    goto done;
	  if (dop[bd] != XI_OP_PARAM && dop[bd] != XI_OP_TNEW &&
	      dop[bd] != XI_OP_TDUP && dop[bd] != XI_OP_MOV &&
	      dop[bd] != XI_PHI_OP)
	    goto done;
	}
	bs = &defslots[bd];
	if (bs->slot == XI_NOSLOT || bs->nslots != 1 ||
	    bs->slot >= xi->framesize)
	  goto done;
	if (op == XI_OP_TGETS &&
	    (in->imm >= pt->sizekgc ||
	     xi_kgc(pt, in->imm)->gch.gct != ~LJ_TSTR))
	  goto done;
	if (op == XI_OP_TGETB &&
	    (in->imm > 0xffu || (m9 && in->imm >= m9asize))) goto done;
	if (op == XI_OP_TGETV) {
	  uint32_t kd = in->b;
	  if (kd >= ndefs) goto done;
	  XI_USE(kd, 0);
	  if (m9) {
	    lua_Number kv;
	    if (kind[kd] != XIK_NUM ||
	        !xi_m9_key_value(consts, xi->nconsts, dop, dimm, kd,
	                         ndefs, m9asize, &kv))
	      goto done;
	  } else if (!(kind[kd] == XIK_NUM || kind[kd] == XIK_SCALAR)) {
	    goto done;
	  } else if (dop[kd] == XI_OP_CONST) {
	    if (consts[dimm[kd]].tag != XI_C_NUM) goto done;
	  } else if (dblock[kd] == lp->header && dop[kd] == XI_PHI_OP) {
	    /* live numeric header-PHI key */
	  } else if (!mark[dblock[kd]]) {
	    /* outside scalar slot key */
	  } else {
	    goto done;
	  }
	}
	break;
      }
      case XI_OP_GETUPVAL:
	if (!m8 || !body[i] || kind[d] != XIK_FUNC ||
	    in->imm >= (uint32_t)pt->sizeuv)
	  goto done;
	break;
      case XI_OP_CALL: {
	uint32_t ak;
	if (!m8 || !body[i] || in->a >= ndefs ||
	    dop[in->a] != XI_OP_GETUPVAL || kind[in->a] != XIK_FUNC ||
	    in->imm < 1 || in->imm > 8 || in->b > xi->nopargs ||
	    (uint64_t)in->b + in->imm > xi->nopargs ||
	    kind[d] != XIK_NUM)
	  goto done;
	used[in->a] = 1;
	for (ak = 0; ak < in->imm; ak++) {
	  uint32_t ad = opargs[in->b + ak];
	  if (ad >= ndefs) goto done;
	  XI_USE(ad, 0);
	  if (!(kind[ad] == XIK_NUM || kind[ad] == XIK_SCALAR))
	    goto done;
	}
	break;
      }
      default:
	goto done;
      }
    }
    if (paired_cmp) {
      const XIInsn *prev = &insns[bl->first_insn + bl->ninsns - 2];
      uint32_t op = prev->op;
      if (prev->a >= ndefs || prev->b >= ndefs) goto done;
      XI_USE(prev->a, 0); XI_USE(prev->b, 0);
      if (op == XI_OP_EQ || op == XI_OP_NE) {
	if (!(kind[prev->a] == XIK_NUM || kind[prev->a] == XIK_BOOL ||
	      kind[prev->a] == XIK_SCALAR) ||
	    !(kind[prev->b] == XIK_NUM || kind[prev->b] == XIK_BOOL ||
	      kind[prev->b] == XIK_SCALAR))
	  goto done;
      } else {
	if (!(kind[prev->a] == XIK_NUM || kind[prev->a] == XIK_DYN) ||
	    !(kind[prev->b] == XIK_NUM || kind[prev->b] == XIK_DYN))
	  goto done;
      }
      if (kind[cmpdef_here] != XIK_BOOL) goto done;
      XI_USE(cmpdef_here, 1);
    } else if (last->op == XI_OP_BRTRUE || last->op == XI_OP_BRFALSE) {
      uint32_t a = last->a;
      XI_USE(a, 0);
      if (!(kind[a] == XIK_NUM || kind[a] == XIK_BOOL ||
	    kind[a] == XIK_SCALAR))
	goto done;
    }
#undef XI_USE
  }

  /* Uses in blocks outside the loop: only live header PHIs may escape to
  ** exit code; all other loop defs must stay inside the loop. Dead compiler
  ** temp merge PHIs in exit blocks (not used by exit instructions or other
  ** live exit PHIs) do not escape their args. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (mark[i]) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t uses[3], nu = 0;
      if (in->op == XI_OP_RETN) {
	for (k = 0; k < in->imm; k++) {
	  uint32_t a = opargs[in->a + k];
	  if (a >= ndefs || dblock[a] == XI_NODEF) goto done;
	  outused[a] = 1;
	}
	continue;
      }
      if (in->op == XI_OP_MOV || in->op == XI_OP_UNM ||
	  in->op == XI_OP_RET1 || in->op == XI_OP_BRTRUE ||
	  in->op == XI_OP_BRFALSE) {
	uses[nu++] = in->a;
      } else if ((in->op >= XI_OP_ADD && in->op <= XI_OP_GE) ||
		 in->op == XI_OP_TGETV) {
	uses[nu++] = in->a; uses[nu++] = in->b;
      } else if (in->op == XI_OP_TGETS || in->op == XI_OP_TGETB ||
		 in->op == XI_OP_NOT) {
	uses[nu++] = in->a;
      }
      for (k = 0; k < nu; k++) {
	uint32_t a = uses[k];
	if (a >= ndefs || dblock[a] == XI_NODEF) goto done;
	outused[a] = 1;
      }
    }
  }
  {
    int changed = 1;
    while (changed) {
      changed = 0;
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	if (mark[i]) continue;
	for (j = 0; j < bl->nphis; j++) {
	  const XIPhi *p = &phis[bl->first_phi + j];
	  if (!outused[p->def]) continue;
	  for (k = 0; k < p->nargs; k++) {
	    uint32_t a = phiargs[p->arg_first + k];
	    if (a >= ndefs || dblock[a] == XI_NODEF) goto done;
	    if (!outused[a]) { outused[a] = 1; changed = 1; }
	  }
	}
      }
    }
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (mark[i]) continue;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (!outused[p->def]) continue;
      for (k = 0; k < p->nargs; k++) {
	uint32_t a = phiargs[p->arg_first + k];
	if (a >= ndefs || dblock[a] == XI_NODEF) goto done;
	if (mark[dblock[a]]) {
	  if (dblock[a] == lp->header && dop[a] == XI_PHI_OP) exituse[a] = 1;
	  else goto done;
	}
      }
    }
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (mark[i]) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t uses[3], nu = 0;
      if (in->op == XI_OP_RETN) {
	for (k = 0; k < in->imm; k++) {
	  uint32_t a = opargs[in->a + k];
	  if (mark[dblock[a]]) {
	    if (dblock[a] == lp->header && dop[a] == XI_PHI_OP) exituse[a] = 1;
	    else goto done;
	  }
	}
	continue;
      }
      if (in->op == XI_OP_MOV || in->op == XI_OP_UNM ||
	  in->op == XI_OP_RET1 || in->op == XI_OP_BRTRUE ||
	  in->op == XI_OP_BRFALSE) {
	uses[nu++] = in->a;
      } else if ((in->op >= XI_OP_ADD && in->op <= XI_OP_GE) ||
		 in->op == XI_OP_TGETV) {
	uses[nu++] = in->a; uses[nu++] = in->b;
      } else if (in->op == XI_OP_TGETS || in->op == XI_OP_TGETB ||
		 in->op == XI_OP_NOT) {
	uses[nu++] = in->a;
      }
      for (k = 0; k < nu; k++) {
	uint32_t a = uses[k];
	if (mark[dblock[a]]) {
	  if (dblock[a] == lp->header && dop[a] == XI_PHI_OP) exituse[a] = 1;
	  else goto done;
	}
      }
    }
  }

  /* Liveness propagation through loop PHIs (header PHIs escaping to exit
  ** count as live so traces update their slots correctly). */
  {
    int changed = 1;
    while (changed) {
      changed = 0;
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	if (!mark[i]) continue;
	for (j = 0; j < bl->nphis; j++) {
	  const XIPhi *p = &phis[bl->first_phi + j];
	  uint32_t d = p->def;
	  int islive = used[d] || (i == lp->header && exituse[d]);
	  if (!islive || live[d]) continue;
	  live[d] = 1;
	  changed = 1;
	  for (k = 0; k < p->nargs; k++) {
	    uint32_t a = phiargs[p->arg_first + k];
	    if (a >= ndefs || dblock[a] == XI_NODEF) goto done;
	    used[a] = 1;
	  }
	}
      }
    }
  }

  /* Validate loop PHIs and their args; dynamic load results may only feed
  ** dead (non-live, non-exit) header PHIs, matching M4. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!mark[i]) continue;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      uint32_t d = p->def;
      int islive = live[d] || (i == lp->header && exituse[d]);
      if (p->def >= ndefs || dblock[d] != i || p->nargs != bl->npreds)
	goto done;
      if (islive) {
	if (!(kind[d] == XIK_NUM || kind[d] == XIK_BOOL)) goto done;
	for (k = 0; k < p->nargs; k++) {
	  uint32_t a = phiargs[p->arg_first + k];
	  if (a >= ndefs || kind[a] != kind[d]) goto done;
	  if (i == lp->header && dblock[a] == lp->header) goto done;
	  if (dblock[a] == lp->latch && i != lp->header) {
	    /* latch may only feed header PHIs */
	  }
	}
      } else {
	for (k = 0; k < p->nargs; k++) {
	  uint32_t a = phiargs[p->arg_first + k];
	  if (a >= ndefs) goto done;
	  if (kind[a] == XIK_TAB &&
	      !(m9 && i == lp->header && dop[a] == XI_OP_TNEW &&
		body[dblock[a]]))
	    goto done;
	  if (kind[a] == XIK_DYN && exituse[d]) goto done;
	}
      }
      /* Region ordering for PHI args. */
      for (k = 0; k < p->nargs; k++) {
	uint32_t a = phiargs[p->arg_first + k];
	uint32_t ub = dblock[a];
	if (!mark[ub]) continue;
	if (dop[a] >= XI_OP_EQ && dop[a] <= XI_OP_GE) goto done;
	if (cond[ub] &&
	    !(dop[a] == XI_PHI_OP && ub == lp->header) && body[i])
	  goto done;
	if (body[ub] && cond[i] && i != lp->header) goto done;
      }
    }
  }

  /* Table load result consumption: only numeric/ordered ops, MOVs, and
  ** dead-header PHI args; reject in EQ/NE, keys, bases, branch tests, NOT. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!mark[i]) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t op = in->op;
      if (op == XI_OP_EQ || op == XI_OP_NE) {
	if (kind[in->a] == XIK_DYN || kind[in->b] == XIK_DYN) goto done;
	if (kind[in->a] == XIK_TAB || kind[in->b] == XIK_TAB) goto done;
      } else if (op == XI_OP_BRTRUE || op == XI_OP_BRFALSE) {
	if (kind[in->a] == XIK_DYN || kind[in->a] == XIK_TAB) goto done;
      } else if (op == XI_OP_NOT) {
	if (kind[in->a] == XIK_DYN || kind[in->a] == XIK_TAB) goto done;
      } else if (op == XI_OP_TGETV || op == XI_OP_TGETS || op == XI_OP_TGETB) {
	if (kind[in->def] != XIK_DYN) goto done;
	if (op == XI_OP_TGETV &&
	    (kind[in->b] == XIK_DYN || kind[in->b] == XIK_TAB)) goto done;
      }
    }
  }

  /* M7: arithmetic with a dynamic table-load operand may emit the official
  ** numeric-string conversion guard at its own source PC. In a body block that
  ** PC must lie in the body region; exact post-store ordering is already
  ** enforced by the source-PC forward-order check for stores above. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!body[i] || !mark[i]) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      if (in->op >= XI_OP_ADD && in->op <= XI_OP_MOD) {
	if (in->a >= ndefs || in->b >= ndefs) goto done;
	if ((kind[in->a] == XIK_DYN || kind[in->b] == XIK_DYN) &&
	    (in->srcpc < entry_pc || in->srcpc >= xi->proto_sizebc))
	  goto done;
      }
    }
  }

  /* Outside defs referenced by live loop code/PHIs must be constants or have
  ** a scalar destination slot; table bases handled separately above. */
  for (i = 0; i < ndefs; i++) {
    uint32_t b;
    if (!used[i]) continue;
    b = dblock[i];
    if (b == XI_NODEF) goto done;
    if (mark[b]) {
      if (kind[i] == XIK_NONE || kind[i] == XIK_OTHER)
	goto done;
      if (kind[i] == XIK_TAB) {
	if (!(m9 && dop[i] == XI_OP_TNEW && body[b]))
	  goto done;
	continue;
      }
      if (kind[i] == XIK_FUNC) {
	if (!m8 || dop[i] != XI_OP_GETUPVAL) goto done;
	continue;
      }
      if (kind[i] == XIK_SCALAR && dop[i] == XI_OP_CONST)
	goto done;
      continue;
    }
    if (kind[i] == XIK_NUM || kind[i] == XIK_BOOL) {
      if (dop[i] != XI_OP_CONST) {
	const XIDefSlot *ds = &defslots[i];
	if (ds->slot == XI_NOSLOT || ds->nslots != 1 ||
	    ds->slot >= xi->framesize)
	  goto done;
      }
    } else if (kind[i] == XIK_SCALAR || kind[i] == XIK_TAB) {
      const XIDefSlot *ds = &defslots[i];
      if (kind[i] == XIK_TAB &&
	  (dop[i] != XI_OP_PARAM && dop[i] != XI_OP_TNEW &&
	   dop[i] != XI_OP_TDUP && dop[i] != XI_OP_MOV &&
	   dop[i] != XI_PHI_OP))
	goto done;
      if (kind[i] == XIK_TAB && !tprov[i]) goto done;
      if (ds->slot == XI_NOSLOT || ds->nslots != 1 ||
	  ds->slot >= xi->framesize)
	goto done;
    } else {
      goto done;
    }
  }
  /* Live loop defs/PHIs must have a usable scalar kind; dead compiler-temp
  ** PHIs may carry mixed/nil/load kinds (as in M4 dead header PHIs) but may
  ** never be table-valued. */
  for (i = 0; i < ndefs; i++) {
    uint32_t b = dblock[i];
    int islive;
    if (b == XI_NODEF || !mark[b]) continue;
    islive = live[i] || (b == lp->header && exituse[i]);
    if (dop[i] == XI_PHI_OP) {
      if (kind[i] == XIK_TAB || kind[i] == XIK_FUNC) goto done;
      if (islive && !(kind[i] == XIK_NUM || kind[i] == XIK_BOOL)) goto done;
    } else if (kind[i] == XIK_FUNC) {
      if (!m8 || dop[i] != XI_OP_GETUPVAL) goto done;
    } else if (kind[i] == XIK_TAB) {
      if (!(m9 && dop[i] == XI_OP_TNEW && body[b])) goto done;
    } else if (!(kind[i] == XIK_NUM || kind[i] == XIK_BOOL ||
		 kind[i] == XIK_DYN || kind[i] == XIK_SCALAR)) {
      goto done;
    }
  }
  eligible = 1;
done:
  if (mark) lj_mem_freevec(G(L), mark, n ? n : 1, uint8_t);
  if (cond) lj_mem_freevec(G(L), cond, n ? n : 1, uint8_t);
  if (body) lj_mem_freevec(G(L), body, n ? n : 1, uint8_t);
  if (entryblk) lj_mem_freevec(G(L), entryblk, n ? n : 1, uint8_t);
  if (reachE) lj_mem_freevec(G(L), reachE, n ? n : 1, uint8_t);
  if (reachL) lj_mem_freevec(G(L), reachL, n ? n : 1, uint8_t);
  if (reachH) lj_mem_freevec(G(L), reachH, n ? n : 1, uint8_t);
  if (canE) lj_mem_freevec(G(L), canE, n ? n : 1, uint8_t);
  if (kind) lj_mem_freevec(G(L), kind, nd, uint8_t);
  if (used) lj_mem_freevec(G(L), used, nd, uint8_t);
  if (exituse) lj_mem_freevec(G(L), exituse, nd, uint8_t);
  if (live) lj_mem_freevec(G(L), live, nd, uint8_t);
  if (outused) lj_mem_freevec(G(L), outused, nd, uint8_t);
  if (tprov) lj_mem_freevec(G(L), tprov, nd, uint8_t);
  if (effseen) lj_mem_freevec(G(L), effseen, n ? n : 1, uint8_t);
  if (dblock) lj_mem_freevec(G(L), dblock, nd, uint32_t);
  if (dop) lj_mem_freevec(G(L), dop, nd, uint32_t);
  if (da) lj_mem_freevec(G(L), da, nd, uint32_t);
  if (db) lj_mem_freevec(G(L), db, nd, uint32_t);
  if (dimm) lj_mem_freevec(G(L), dimm, nd, uint32_t);
  if (minpc) lj_mem_freevec(G(L), minpc, n ? n : 1, uint32_t);
  if (maxpc) lj_mem_freevec(G(L), maxpc, n ? n : 1, uint32_t);
  if (stack) lj_mem_freevec(G(L), stack, n ? n : 1, uint32_t);
  if (indeg) lj_mem_freevec(G(L), indeg, n ? n : 1, uint32_t);
  return eligible;
}

static int xi_uses_param_store(lua_State *L, const LXIR *xi)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIPhi *phis = xi_phis(xi);
  const uint32_t *phiargs = xi_phiargs(xi);
  uint32_t n = xi->nblocks, ndefs = xi->ndefs;
  uint32_t nd = ndefs ? ndefs : 1;
  uint8_t *op = lj_mem_newvec(L, nd, uint8_t);
  uint8_t *par = lj_mem_newvec(L, nd, uint8_t);
  uint32_t *arg = lj_mem_newvec(L, nd, uint32_t);
  uint32_t i, j, d, b, pi;
  int uses = 0;
  memset(op, 0xff, nd);
  memset(par, 0, nd);
  for (d = 0; d < nd; d++) arg[d] = XI_NODEF;
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def < ndefs) op[p->def] = XI_PHI_OP;
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      if (in->def < ndefs) {
	op[in->def] = (uint8_t)in->op;
	arg[in->def] = in->a;
      }
    }
  }
  for (d = 0; d < ndefs; d++)
    if (op[d] == XI_OP_PARAM) par[d] = 1;
  for (i = 0; i < ndefs + 2; i++) {
    int changed = 0;
    for (d = 0; d < ndefs; d++) {
      if (op[d] == XI_OP_MOV && !par[d] && arg[d] < ndefs && par[arg[d]]) {
	par[d] = 1;
	changed = 1;
      }
    }
    for (b = 0; b < n; b++) {
      const XIBlock *bl = &blocks[b];
      for (pi = 0; pi < bl->nphis; pi++) {
	const XIPhi *p = &phis[bl->first_phi + pi];
	uint32_t pd = p->def, k;
	if (pd >= ndefs || par[pd]) continue;
	for (k = 0; k < p->nargs; k++) {
	  uint32_t a = phiargs[p->arg_first + k];
	  if (a < ndefs && par[a]) {
	    par[pd] = 1;
	    changed = 1;
	    break;
	  }
	}
      }
    }
    if (!changed) break;
  }
  for (i = 0; i < xi->ninsns; i++) {
    const XIInsn *in = &insns[i];
    if (in->op == XI_OP_TSETV || in->op == XI_OP_TSETS ||
	in->op == XI_OP_TSETB) {
      if (in->a < ndefs && par[in->a]) {
	uses = 1;
	break;
      }
    }
  }
  lj_mem_freevec(G(L), op, nd, uint8_t);
  lj_mem_freevec(G(L), par, nd, uint8_t);
  lj_mem_freevec(G(L), arg, nd, uint32_t);
  return uses;
}

static uint32_t xi_expected_flags(lua_State *L, GCproto *pt, const LXIR *xi)
{
  uint32_t flags;
  if (xi->version == LXIR_VERSION_V5) return XI_F_CALLFRAME;
  if (xi->version == LXIR_VERSION_V6 || xi->version == LXIR_VERSION_V7)
    return 0u;
  if (!xi_compute_eligibility(L, pt, xi)) return 0;
  flags = XI_F_JIT_ELIGIBLE;
  if (xi_uses_param_store(L, xi)) flags |= XI_F_M6_PARAM_STORE;
  return flags;
}

void lj_xi_update_flags(lua_State *L, GCproto *pt, LXIR *xi)
{
  uint32_t m = 0;
  if (!L || !pt || !xi) return;
  if (xi->version == LXIR_VERSION_V4)
    m = xi->flags & (XI_F_M11_ENTRY | XI_F_M11_VERIFIED |
		     XI_F_M11S2_ENTRY | XI_F_M11S2_VERIFIED |
		     XI_F_M12S1_ENTRY | XI_F_M12S1_VERIFIED);
  else if (xi->version == LXIR_VERSION_V6)
    m = xi->flags & (XI_F_M12S2_ENTRY | XI_F_M12S2_VERIFIED);
  else if (xi->version == LXIR_VERSION_V7)
    m = xi->flags & (XI_F_M13S1_ENTRY | XI_F_M13S1_VERIFIED);
  xi->flags = xi_expected_flags(L, pt, xi) | m;
}

/* -- Packing final LXIR -------------------------------------------------- */

static int xi_pack(LowerCtx *c, LXIR **out)
{
  lua_State *L = c->L;
  uint32_t n = c->nblocks, i, j;
  size_t pos;
  uint32_t off_blocks, off_insns, off_phis, off_phiargs, off_preds;
  uint32_t off_consts, off_opargs, off_paramreq, off_defslots, off_loops;
  uint32_t off_callsites = 0;
  const XICallFrameReq *req = c->cfreq;
  LXIR *xi = NULL;
  XIBlock *xb;
  XIInsn *xins;
  XIPhi *xph;
  uint32_t *xpa, *xpr, *xoa;
  XIConst *xco;
  XIDefSlot *xds;
  XILoop *xlp;
  XICallSite *xcs = NULL;
  XIVec loops;
  uint32_t ic;
  size_t total, base_total;
  char verr[128];
  if (c->failed) return 0;
  if (n > LXIR_MAX_BLOCKS || c->total_insns > LXIR_MAX_INSNS ||
      c->phis.n > LXIR_MAX_PHIS || c->phiargs.n > LXIR_MAX_PHIARGS ||
      c->npreds > LXIR_MAX_PREDS || c->consts.n > LXIR_MAX_CONSTS ||
      c->opargs.n > LXIR_MAX_OPARGS || c->ndefs > LXIR_MAX_DEFS ||
      c->defslots.n != c->ndefs) {
    lower_seterr(c, "XI IR limit exceeded");
    return 0;
  }
  xivec_init(&loops, sizeof(XILoop));
  pos = sizeof(LXIR);
  pos = xi_align_pos(pos);
  off_blocks = (uint32_t)pos;
  pos += (size_t)n * sizeof(XIBlock);
  pos = xi_align_pos(pos);
  off_insns = (uint32_t)pos;
  pos += (size_t)c->total_insns * sizeof(XIInsn);
  pos = xi_align_pos(pos);
  off_phis = (uint32_t)pos;
  pos += (size_t)c->phis.n * sizeof(XIPhi);
  pos = xi_align_pos(pos);
  off_phiargs = (uint32_t)pos;
  pos += (size_t)c->phiargs.n * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  off_preds = (uint32_t)pos;
  pos += (size_t)c->npreds * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  off_consts = (uint32_t)pos;
  pos += (size_t)c->consts.n * sizeof(XIConst);
  pos = xi_align_pos(pos);
  off_opargs = (uint32_t)pos;
  pos += (size_t)c->opargs.n * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  off_paramreq = (uint32_t)pos;
  pos += (size_t)c->nparams;
  pos = xi_align_pos(pos);
  off_defslots = (uint32_t)pos;
  pos += (size_t)c->defslots.n * sizeof(XIDefSlot);
  pos = xi_align_pos(pos);
  off_loops = (uint32_t)pos;
  base_total = pos;
  if (base_total > (size_t)0xffffffffu || base_total > (size_t)LJ_MAX_MEM) {
    lower_seterr(c, "XI allocation too large");
    xivec_free(L, &loops);
    return 0;
  }
  total = base_total;
  xi = (LXIR *)lj_mem_new(L, (GCSize)total);
  memset(xi, 0, total);
  xi->magic = LXIR_MAGIC;
  xi->version = req ? LXIR_VERSION_V5 :
		 (c->v7 ? LXIR_VERSION_V7 :
		  c->v6 ? LXIR_VERSION_V6 : LXIR_VERSION);
  xi->flags = 0;
  xi->size = (uint32_t)total;
  xi->numparams = c->nparams;
  xi->framesize = c->nslots;
  xi->proto_sizebc = c->nbc;
  xi->proto_sizekgc = c->pt->sizekgc;
  xi->entry = 0;
  xi->nblocks = n;
  xi->ninsns = c->total_insns;
  xi->nphis = c->phis.n;
  xi->nphiargs = c->phiargs.n;
  xi->npreds = c->npreds;
  xi->nconsts = c->consts.n;
  xi->ndefs = c->ndefs;
  xi->nopargs = c->opargs.n;
  xi->ndefslots = c->defslots.n;
  xi->nloops = 0;
  xi->ncallsites = 0;
  xi->off_callsites = 0;
  xi->off_blocks = off_blocks;
  xi->off_insns = off_insns;
  xi->off_phis = off_phis;
  xi->off_phiargs = off_phiargs;
  xi->off_preds = off_preds;
  xi->off_consts = off_consts;
  xi->off_opargs = off_opargs;
  xi->off_paramreq = off_paramreq;
  xi->off_defslots = off_defslots;
  xi->off_loops = off_loops;

  xb = (XIBlock *)((char *)xi + off_blocks);
  xins = (XIInsn *)((char *)xi + off_insns);
  xph = (XIPhi *)((char *)xi + off_phis);
  xpa = (uint32_t *)((char *)xi + off_phiargs);
  xpr = (uint32_t *)((char *)xi + off_preds);
  xco = (XIConst *)((char *)xi + off_consts);
  xoa = (uint32_t *)((char *)xi + off_opargs);
  xds = (XIDefSlot *)((char *)xi + off_defslots);

  ic = 0;
  for (i = 0; i < n; i++) {
    FBlock *fb = &c->blocks[i];
    XIBlock *ob = &xb[i];
    TBlockOut *bo = &c->out[i];
    ob->first_insn = ic;
    ob->ninsns = bo->ins.n;
    ob->first_phi = fb->first_phi;
    ob->nphis = fb->nphis;
    ob->first_pred = fb->first_pred;
    ob->npreds = fb->npreds;
    ob->succ[0] = fb->succ[0];
    ob->succ[1] = fb->succ[1];
    ob->succ_pred[0] = fb->succ_pred[0];
    ob->succ_pred[1] = fb->succ_pred[1];
    ob->nsucc = fb->nsucc;
    memcpy(&xins[ic], bo->ins.p, (size_t)bo->ins.n * sizeof(XIInsn));
    ic += bo->ins.n;
  }
  if (ic != c->total_insns) {
    lj_mem_free(G(L), xi, total);
    lower_seterr(c, "internal XI instruction count mismatch");
    return 0;
  }
  for (i = 0; i < c->phis.n; i++) {
    TPhi *p = &((TPhi *)c->phis.p)[i];
    xph[i].def = p->def;
    xph[i].arg_first = p->arg_first;
    xph[i].nargs = p->nargs;
    xph[i].slot = p->slot;
  }
  if (c->phiargs.n)
    memcpy(xpa, c->phiargs.p, (size_t)c->phiargs.n * sizeof(uint32_t));
  if (c->npreds)
    memcpy(xpr, c->preds, (size_t)c->npreds * sizeof(uint32_t));
  for (i = 0; i < c->consts.n; i++)
    xco[i] = ((XIConst *)c->consts.p)[i];
  if (c->opargs.n)
    memcpy(xoa, c->opargs.p, (size_t)c->opargs.n * sizeof(uint32_t));
  if (c->defslots.n)
    memcpy(xds, c->defslots.p, (size_t)c->defslots.n * sizeof(XIDefSlot));
  {
    char reqerr[128];
    if (!xi_compute_param_reqs(L, xi, xi_paramreq_mut(xi),
			       reqerr, sizeof(reqerr),
			       c->m11 == 2 || c->m11 == 3 || c->v6 || c->v7)) {
      lj_mem_free(G(L), xi, total);
      lower_seterr(c, reqerr[0] ? reqerr : "XI parameter guard analysis failed");
      return 0;
    }
  }
  {
    char looperr[128];
    if (!xi_compute_loops(L, c->pt, xi, c->idom, &loops,
			  looperr, sizeof(looperr))) {
      lj_mem_free(G(L), xi, total);
      xivec_free(L, &loops);
      lower_seterr(c, looperr[0] ? looperr : "XI loop metadata failed");
      return 0;
    }
    if (loops.n > LXIR_MAX_LOOPS) {
      lj_mem_free(G(L), xi, total);
      xivec_free(L, &loops);
      lower_seterr(c, "XI loop limit exceeded");
      return 0;
    }
    if (loops.n) {
      size_t new_total = base_total + (size_t)loops.n * sizeof(XILoop);
      if (new_total > (size_t)0xffffffffu || new_total > (size_t)LJ_MAX_MEM) {
	lj_mem_free(G(L), xi, total);
	xivec_free(L, &loops);
	lower_seterr(c, "XI allocation too large");
	return 0;
      }
      xi = (LXIR *)lj_mem_realloc(L, xi, (GCSize)total, (GCSize)new_total);
      total = new_total;
      xi->size = (uint32_t)total;
      xi->nloops = loops.n;
      xi->off_loops = (uint32_t)base_total;
      xlp = (XILoop *)((char *)xi + xi->off_loops);
      memcpy(xlp, loops.p, (size_t)loops.n * sizeof(XILoop));
    }
  }
  xivec_free(L, &loops);
  if (req) {
    uint32_t nc = req->has_callsite ? 1u : 0u;
    size_t aligned = xi_align_pos(total);
    size_t new_total = aligned + (size_t)nc * sizeof(XICallSite);
    if (new_total > (size_t)0xffffffffu || new_total > (size_t)LJ_MAX_MEM) {
      lj_mem_free(G(L), xi, total);
      lower_seterr(c, "XI allocation too large");
      return 0;
    }
    if (new_total > total) {
      xi = (LXIR *)lj_mem_realloc(L, xi, (GCSize)total, (GCSize)new_total);
      total = new_total;
    }
    xi->size = (uint32_t)total;
    xi->ncallsites = nc;
    xi->off_callsites = (uint32_t)aligned;
    off_callsites = (uint32_t)aligned;
    if (nc) {
      xcs = (XICallSite *)((char *)xi + off_callsites);
      memset(xcs, 0, sizeof(*xcs));
      xcs->call_srcpc = req->call_srcpc;
      xcs->ret_srcpc = req->ret_srcpc;
      xcs->nresults = req->nresults;
      xcs->nargs = req->nargs;
      xcs->effect_class = req->effect_class;
      xcs->effect_commit_pc = req->effect_commit_pc;
      xcs->reject_token = req->reject_token;
      xcs->callee_version = req->callee_version;
      xcs->callee_flags = req->callee_flags;
      xcs->callee_sizebc = req->callee_sizebc;
      xcs->callee_sizekgc = req->callee_sizekgc;
      xcs->callee_numparams = req->callee_numparams;
      xcs->callee_framesize = req->callee_framesize;
      xcs->callee_fp = req->callee_fp;
      xcs->caller_uv_hash = req->caller_uv_hash;
    }
  }
  xi->flags = xi_expected_flags(L, c->pt, xi) |
	      (c->m11 == 1 ? (XI_F_M11_ENTRY | XI_F_M11_VERIFIED) :
	       c->m11 == 2 ? (XI_F_M11S2_ENTRY | XI_F_M11S2_VERIFIED) :
	       c->m11 == 3 ? (XI_F_M12S1_ENTRY | XI_F_M12S1_VERIFIED) :
	       c->m11 == 4 ? 0u :
	       c->v7 ? 0u : 0);
  if (!lj_xi_verify(L, c->pt, xi, verr, sizeof(verr))) {
    lj_mem_free(G(L), xi, total);
    {
      char msg[160];
      snprintf(msg, sizeof(msg), "XI verify failed: %s", verr);
      lower_seterr(c, msg);
    }
    return 0;
  }
  *out = xi;
  (void)j;
  return 1;
}

/* -- Public compile entry ------------------------------------------------ */

static int xi_compile_proto_ex(lua_State *L, GCproto *pt, LXIR **out,
			       char *err, size_t errsz,
			       const XICallFrameReq *req, int m11)
{
  const BCIns *bc;
  BCIns *nbcopy = NULL;
  uint32_t nbc, nslots, nparams, pc, i;
  uint8_t *leader = NULL, *paired = NULL, *enq = NULL;
  int32_t *pc_block = NULL;
  uint32_t *queue = NULL;
  XIVec bcblocks;	/* FBlock */
  FBlock *fblocks = NULL;
  uint32_t *predcnt = NULL, *cursor = NULL;
  uint64_t *wmask = NULL, *hasphi = NULL, *df = NULL;
  uint32_t *qphi = NULL;
  uint8_t *inwork = NULL;
  uint32_t words = 0, wordslots = 0, nfinal = 0, nbcb = 0;
  LowerCtx c;
  int ok = 0;
  uint32_t qh, qt;
  char errbuf[160];

  if (err && errsz) err[0] = '\0';
  *out = NULL;
  memset(&c, 0, sizeof(c));
  c.L = L; c.pt = pt; c.err = err; c.errsz = errsz; c.cfreq = req;
  c.m11 = m11;
  c.v6 = (m11 == 4);
  c.v7 = (m11 == 5);
  xivec_init(&c.phis, sizeof(TPhi));
  xivec_init(&c.phiargs, sizeof(uint32_t));
  xivec_init(&c.consts, sizeof(XIConst));
  xivec_init(&c.opargs, sizeof(uint32_t));
  xivec_init(&c.defslots, sizeof(XIDefSlot));
  xivec_init(&c.undo, sizeof(TUndo));
  xivec_init(&bcblocks, sizeof(FBlock));
  if (!pt) { xierr(err, errsz, "invalid prototype"); return 0; }
  if ((pt->flags & (PROTO_CHILD|PROTO_FFI)) ||
      (!c.v7 && (pt->flags & PROTO_VARARG)) ||
      ((c.v6 || c.v7) && (pt->flags & (PROTO_NOJIT|PROTO_ILOOP)))) {
    xierr(err, errsz, "prototype has unsupported flags");
    return 0;
  }
  {
    uint32_t gi;
    for (gi = 0; gi < pt->sizekgc; gi++) {
      GCobj *o = xi_kgc(pt, gi);
      if (o->gch.gct != ~LJ_TSTR && o->gch.gct != ~LJ_TTAB &&
	  !(c.v7 && o->gch.gct == ~LJ_TPROTO)) {
	xierr(err, errsz, "unsupported GC constant type");
	return 0;
      }
    }
  }
  if (pt->numparams > pt->framesize || pt->framesize > 255) {
    xierr(err, errsz, "bad prototype parameter/frame layout");
    return 0;
  }
  nbc = pt->sizebc;
  bc = proto_bc(pt);
  if (nbc < 2 || nbc > LXIR_MAX_BCINS+1) {
    xierr(err, errsz, "bad prototype bytecode size");
    return 0;
  }
  {
    BCOp hdr = bc_op(lj_xi_norm_bc(L, pt, 0));
    if (hdr != BC_FUNCF && !(c.v7 && hdr == BC_FUNCV)) {
      xierr(err, errsz, "prototype header opcode mismatch");
      return 0;
    }
  }
  nslots = pt->framesize;
  nparams = pt->numparams;
  nbcopy = lj_mem_newvec(L, nbc, BCIns);
  for (i = 0; i < nbc; i++) nbcopy[i] = lj_xi_norm_bc(L, pt, i);
  bc = nbcopy;
  c.bc = nbcopy; c.nbc = nbc; c.nslots = nslots; c.nparams = nparams;

  leader = lj_mem_newvec(L, nbc, uint8_t);
  paired = lj_mem_newvec(L, nbc, uint8_t);
  memset(leader, 0, nbc);
  memset(paired, 0, nbc);
  leader[1] = 1;
  /* Pass A: validate opcodes and paired JMP structure. */
  for (pc = 1; pc < nbc; ) {
    BCOp op = bc_op(bc[pc]);
    if (!xi_op_allowed(&c, op) &&
	!(c.cfreq && (op == BC_USETV || op == BC_USETN ||
		      op == BC_USETP))) {
      xierr(err, errsz, "unsupported bytecode opcode");
      goto done;
    }
    if (xi_is_compare(op) || xi_is_test(op)) {
      if (pc+1 >= nbc || bc_op(bc[pc+1]) != BC_JMP) {
	xierr(err, errsz, "comparison/test without paired JMP");
	goto done;
      }
      paired[pc+1] = 1;
      pc += 2;
    } else {
      pc++;
    }
  }
  /* Pass B: lanes and structural validation. */
  for (pc = 1; pc < nbc; ) {
    BCIns ins = bc[pc];
    BCOp op = bc_op(ins);
    if (paired[pc]) {
      xierr(err, errsz, "paired JMP is a jump target");
      goto done;
    }
    if (xi_is_compare(op) || xi_is_test(op)) {
      uint32_t tp, fp;
      if (!xi_validate_term(&c, pc, ins, &tp, &fp)) goto done;
      leader[tp] = 1;
      leader[fp] = 1;
      pc += 2;
    } else if (op == BC_JMP) {
      uint32_t tp, fp;
      if (!xi_validate_term(&c, pc, ins, &tp, &fp)) goto done;
      leader[tp] = 1;
      if (pc+1 < nbc) leader[pc+1] = 1;
      pc++;
    } else if (bc_isret(op)) {
      if (c.v7) {
	if (!xi_validate_boundary_v7(&c, pc, ins)) goto done;
      } else {
	uint32_t tp, fp;
	if (!xi_validate_term(&c, pc, ins, &tp, &fp)) goto done;
      }
      if (pc+1 < nbc) leader[pc+1] = 1;
      pc++;
    } else if (c.v7 && xi_is_v7_boundary_op(op)) {
      if (!xi_validate_boundary_v7(&c, pc, ins)) goto done;
      if (pc+1 < nbc) leader[pc+1] = 1;
      pc++;
    } else {
      if (!xi_validate_data(&c, pc, ins)) goto done;
      pc++;
    }
  }
  for (pc = 1; pc < nbc; pc++) {
    if (leader[pc] && paired[pc]) {
      xierr(err, errsz, "branch targets paired JMP");
      goto done;
    }
  }
  /* Validate all branch/test targets point to leaders and not paired. */
  for (pc = 1; pc < nbc; ) {
    BCIns ins = bc[pc];
    BCOp op = bc_op(ins);
    if (xi_is_compare(op) || xi_is_test(op)) {
      uint32_t tp, fp;
      if (!xi_validate_term(&c, pc, ins, &tp, &fp)) goto done;
      if (!leader[tp] || !leader[fp] || paired[tp] || paired[fp]) {
	xierr(err, errsz, "invalid branch target");
	goto done;
      }
      pc += 2;
    } else if (op == BC_JMP) {
      uint32_t tp, fp;
      if (!xi_validate_term(&c, pc, ins, &tp, &fp)) goto done;
      if (!leader[tp] || paired[tp]) {
	xierr(err, errsz, "invalid JMP target");
	goto done;
      }
      pc++;
    } else if (bc_isret(op)) {
      pc++;
    } else if (op == BC_LOOP || xi_op_allowed(&c, op) ||
	       (c.cfreq && (op == BC_USETV || op == BC_USETN ||
			    op == BC_USETP))) {
      pc++;
    } else {
      xierr(err, errsz, "unsupported bytecode opcode");
      goto done;
    }
  }

  /* Build reachable CFG blocks. */
  pc_block = lj_mem_newvec(L, nbc, int32_t);
  enq = lj_mem_newvec(L, nbc, uint8_t);
  queue = lj_mem_newvec(L, nbc, uint32_t);
  for (pc = 0; pc < nbc; pc++) pc_block[pc] = -1;
  memset(enq, 0, nbc);
  qh = qt = 0;
  enq[1] = 1; queue[qt++] = 1;
#define ENQ_PC(x) do { \
  if ((x) < 1 || (x) >= nbc) { xierr(err, errsz, "bad CFG target"); goto done; } \
  if (!enq[(x)]) { enq[(x)] = 1; queue[qt++] = (x); } \
} while (0)
  while (qh < qt) {
    uint32_t start = queue[qh++];
    uint32_t id, p;
    int found = 0;
    FBlock *bp;
    if (pc_block[start] >= 0) continue;
    id = bcblocks.n;
    bp = (FBlock *)xivec_push(L, &bcblocks, LXIR_MAX_BLOCKS,
			      err, errsz);
    if (!bp) goto done;
    pc_block[start] = (int32_t)id;
    bp->start_pc = start;
    bp->kind = BK_BC;
    bp->direct[0] = bp->direct[1] = -1;
    p = start;
    while (p < nbc) {
      BCIns ins;
      BCOp op;
      if (p != start && leader[p]) {
	bp = &((FBlock *)bcblocks.p)[id];
	bp->term = BT_BR; bp->end_pc = p; bp->nsucc = 1;
	bp->target_pc[0] = p; bp->direct[0] = -1;
	ENQ_PC(p);
	found = 1;
	break;
      }
      ins = bc[p];
      op = bc_op(ins);
      if (xi_is_compare(op) || xi_is_test(op)) {
	uint32_t tp, fp;
	if (!xi_validate_term(&c, p, ins, &tp, &fp)) goto done;
	bp = &((FBlock *)bcblocks.p)[id];
	bp->end_pc = p;
	bp->term_op = (uint8_t)op;
	bp->term = xi_is_compare(op) ? BT_COMPARE : BT_TEST;
	if (op == BC_ISTC || op == BC_ISFC) {
	  uint32_t a = bc_a(ins);
	  if (a != NO_REG) {
	    uint32_t eid = bcblocks.n;
	    FBlock *ep = (FBlock *)xivec_push(L, &bcblocks, LXIR_MAX_BLOCKS,
					      err, errsz);
	    if (!ep) goto done;
	    ep->kind = BK_COPY;
	    ep->term = BT_BR;
	    ep->start_pc = ep->end_pc = p;
	    ep->copy_dst = a;
	    ep->copy_src = bc_d(ins);
	    ep->copy_pc = p;
	    ep->direct[0] = ep->direct[1] = -1;
	    ep->nsucc = 1;
	    ep->target_pc[0] = tp;
	    ENQ_PC(tp);
	    bp = &((FBlock *)bcblocks.p)[id];
	    bp->nsucc = 2;
	    bp->target_pc[0] = tp;
	    bp->direct[0] = (int32_t)eid;
	    bp->target_pc[1] = fp;
	    bp->direct[1] = -1;
	    ENQ_PC(fp);
	    found = 1;
	    break;
	  }
	}
	if (tp == fp) {
	  bp->term = BT_BR;
	  bp->nsucc = 1;
	  bp->target_pc[0] = tp;
	  bp->direct[0] = -1;
	  ENQ_PC(tp);
	} else {
	  bp->nsucc = 2;
	  bp->target_pc[0] = tp; bp->direct[0] = -1;
	  bp->target_pc[1] = fp; bp->direct[1] = -1;
	  ENQ_PC(tp); ENQ_PC(fp);
	}
	found = 1;
	break;
      } else if (op == BC_JMP) {
	uint32_t tp, fp;
	if (!xi_validate_term(&c, p, ins, &tp, &fp)) goto done;
	bp = &((FBlock *)bcblocks.p)[id];
	bp->term = BT_BR; bp->end_pc = p; bp->nsucc = 1;
	bp->target_pc[0] = tp; bp->direct[0] = -1;
	ENQ_PC(tp);
	found = 1;
	break;
      } else if (op == BC_RET0 || op == BC_RET1 || op == BC_RET ||
		 (c.v7 && op == BC_RETM)) {
	bp = &((FBlock *)bcblocks.p)[id];
	if (c.v7) {
	  bp->term = BT_BOUNDARY;
	  bp->term_op = (uint8_t)op;
	} else {
	  bp->term = (op == BC_RET0) ? BT_RET0 :
		     (op == BC_RET1) ? BT_RET1 : BT_RETN;
	}
	bp->end_pc = p; bp->nsucc = 0;
	found = 1;
	break;
      } else if (c.v7 && xi_is_v7_boundary_op(op)) {
	bp = &((FBlock *)bcblocks.p)[id];
	bp->term = BT_BOUNDARY;
	bp->term_op = (uint8_t)op;
	bp->end_pc = p; bp->nsucc = 0;
	found = 1;
	break;
      } else {
	p++;
      }
    }
    if (!found) {
      xierr(err, errsz, "fallthrough past end of bytecode");
      goto done;
    }
  }
#undef ENQ_PC
  nbcb = bcblocks.n;
  if (nbcb == 0 || pc_block[1] < 0) {
    xierr(err, errsz, "empty CFG");
    goto done;
  }
  nfinal = nbcb + 1;
  if (nfinal > LXIR_MAX_BLOCKS) {
    xierr(err, errsz, "XI block limit exceeded");
    goto done;
  }
  fblocks = lj_mem_newvec(L, nfinal, FBlock);
  memset(fblocks, 0, (size_t)nfinal * sizeof(FBlock));
  fblocks[0].kind = BK_PRE;
  fblocks[0].term = BT_BR;
  fblocks[0].nsucc = 1;
  fblocks[0].succ[0] = (uint32_t)pc_block[1] + 1;
  for (i = 0; i < nbcb; i++) {
    FBlock *src = &((FBlock *)bcblocks.p)[i];
    FBlock *dst = &fblocks[i+1];
    uint32_t e;
    memcpy(dst, src, sizeof(FBlock));
    for (e = 0; e < src->nsucc; e++) {
      uint32_t tgt;
      if (src->direct[e] >= 0) {
	tgt = (uint32_t)src->direct[e] + 1;
      } else {
	int32_t bid = pc_block[src->target_pc[e]];
	if (bid < 0) {
	  xierr(err, errsz, "target block missing");
	  goto done;
	}
	tgt = (uint32_t)bid + 1;
      }
      if (tgt >= nfinal) {
	xierr(err, errsz, "target block out of range");
	goto done;
      }
      dst->succ[e] = tgt;
    }
    if (dst->nsucc == 2 && dst->succ[0] == dst->succ[1]) {
      xierr(err, errsz, "duplicate CFG successor");
      goto done;
    }
  }
  c.blocks = fblocks;
  c.nblocks = nfinal;
  /* Build predecessor arrays. */
  predcnt = lj_mem_newvec(L, nfinal, uint32_t);
  cursor = lj_mem_newvec(L, nfinal, uint32_t);
  memset(predcnt, 0, (size_t)nfinal * sizeof(uint32_t));
  for (i = 0; i < nfinal; i++) {
    uint32_t e;
    for (e = 0; e < fblocks[i].nsucc; e++) {
      uint32_t t = fblocks[i].succ[e];
      if (t >= nfinal || t == 0) {
	xierr(err, errsz, "invalid successor block");
	goto done;
      }
      predcnt[t]++;
    }
  }
  {
    uint32_t off = 0;
    for (i = 0; i < nfinal; i++) {
      fblocks[i].first_pred = off;
      fblocks[i].npreds = predcnt[i];
      off += predcnt[i];
    }
    c.npreds = off;
    if (c.npreds > LXIR_MAX_PREDS) {
      xierr(err, errsz, "predecessor limit exceeded");
      goto done;
    }
    c.preds = lj_mem_newvec(L, c.npreds ? c.npreds : 1, uint32_t);
    for (i = 0; i < nfinal; i++) cursor[i] = fblocks[i].first_pred;
    for (i = 0; i < nfinal; i++) {
      uint32_t e;
      for (e = 0; e < fblocks[i].nsucc; e++) {
	uint32_t t = fblocks[i].succ[e];
	uint32_t pos = cursor[t]++;
	c.preds[pos] = i;
	fblocks[i].succ_pred[e] = pos - fblocks[t].first_pred;
      }
    }
  }
  if (!xi_f_indom(&c, nfinal)) goto done;

  /* Build per-block write masks. */
  wordslots = (nslots + 63) / 64;
  if (wordslots == 0) wordslots = 1;
  wmask = lj_mem_newvec(L, (size_t)nfinal * wordslots, uint64_t);
  memset(wmask, 0, (size_t)nfinal * wordslots * sizeof(uint64_t));
  for (i = 0; i < nfinal; i++) {
    FBlock *fb = &fblocks[i];
    if (i == 0) continue;
    if (fb->kind == BK_COPY) {
      if (fb->copy_dst >= nslots) { xierr(err, errsz, "bad copy dst"); goto done; }
      wmask[(size_t)i*wordslots + fb->copy_dst/64] |= (uint64_t)1 << (fb->copy_dst%64);
    } else {
      uint32_t p;
      for (p = fb->start_pc; p < fb->end_pc; p++) {
	BCIns ins = bc[p];
	BCOp op = bc_op(ins);
	uint32_t a = bc_a(ins);
	if (op == BC_LOOP) continue;
	if (op == BC_KNIL) {
	  uint32_t d = bc_d(ins), s;
	  for (s = a; s <= d; s++)
	    wmask[(size_t)i*wordslots + s/64] |= (uint64_t)1 << (s%64);
	} else if (op == BC_TSETV || op == BC_TSETS || op == BC_TSETB ||
		   op == BC_USETV || op == BC_USETN || op == BC_USETP) {
	  /* Table/upvalue stores write no register slot. */
	} else if (op == BC_CALL) {
	  if (bc_b(ins) == 2) {
	    if (a >= nslots) { xierr(err, errsz, "bad write slot"); goto done; }
	    wmask[(size_t)i*wordslots + a/64] |= (uint64_t)1 << (a%64);
	  }
	} else if (op == BC_UGET ||
		   op == BC_MOV || op == BC_NOT || op == BC_UNM ||
		   op == BC_KSHORT || op == BC_KPRI || op == BC_KNUM ||
		   op == BC_KSTR || op == BC_TNEW || op == BC_TDUP ||
		   op == BC_TGETV || op == BC_TGETS || op == BC_TGETB ||
		   op == BC_LEN || op == BC_CAT ||
		   (op >= BC_ADDVN && op <= BC_MODVV)) {
	  if (a >= nslots) { xierr(err, errsz, "bad write slot"); goto done; }
	  wmask[(size_t)i*wordslots + a/64] |= (uint64_t)1 << (a%64);
	} else {
	  xierr(err, errsz, "bad data opcode in block write scan");
	  goto done;
	}
      }
    }
  }
  /* Compute dominance frontiers. */
  words = (nfinal + 63) / 64;
  df = lj_mem_newvec(L, (size_t)nfinal * words, uint64_t);
  memset(df, 0, (size_t)nfinal * words * sizeof(uint64_t));
  for (i = 1; i < nfinal; i++) {
    FBlock *fb = &fblocks[i];
    uint32_t pi;
    if (fb->npreds < 2) continue;
    for (pi = 0; pi < fb->npreds; pi++) {
      uint32_t run = c.preds[fb->first_pred + pi];
      uint32_t guard = 0;
      while (run != c.idom[i]) {
	if (run == 0 && c.idom[i] != 0) {
	  xierr(err, errsz, "malformed dominators");
	  goto done;
	}
	df[(size_t)run*words + i/64] |= (uint64_t)1 << (i%64);
	if (run == c.idom[run]) break;
	run = c.idom[run];
	if (++guard > nfinal) {
	  xierr(err, errsz, "dominance frontier loop");
	  goto done;
	}
      }
    }
  }
  /* Insert PHIs via iterated dominance frontier per slot. */
  hasphi = lj_mem_newvec(L, (size_t)nfinal * wordslots, uint64_t);
  memset(hasphi, 0, (size_t)nfinal * wordslots * sizeof(uint64_t));
  qphi = lj_mem_newvec(L, nfinal*2+4, uint32_t);
  inwork = lj_mem_newvec(L, nfinal, uint8_t);
  for (i = 0; i < nslots; i++) {
    uint32_t head = 0, tail = 0, b;
    memset(inwork, 0, nfinal);
    for (b = 0; b < nfinal; b++) {
      if ((wmask[(size_t)b*wordslots + i/64] >> (i%64)) & 1) {
	if (!inwork[b]) { inwork[b] = 1; qphi[tail++] = b; }
      }
    }
    while (head < tail) {
      uint32_t xb = qphi[head++];
      uint32_t wi;
      inwork[xb] = 0;
      for (wi = 0; wi < words; wi++) {
	uint64_t bits = df[(size_t)xb*words + wi];
	while (bits) {
	  uint32_t bit = 0;
	  uint64_t t = bits;
	  uint32_t y;
	  while (!(t & 1)) { t >>= 1; bit++; }
	  bits &= bits - 1;
	  y = wi*64 + bit;
	  if (y >= nfinal) continue;
	  if ((hasphi[(size_t)y*wordslots + i/64] >> (i%64)) & 1)
	    continue;
	  hasphi[(size_t)y*wordslots + i/64] |= (uint64_t)1 << (i%64);
	  if (!inwork[y]) {
	    if (tail >= nfinal*2+4) {
	      xierr(err, errsz, "PHI worklist overflow");
	      goto done;
	    }
	    inwork[y] = 1;
	    qphi[tail++] = y;
	  }
	}
      }
    }
  }
  /* Materialize PHIs and phi arg array. */
  {
    uint64_t total_args = 0;
    uint32_t argcur = 0;
    for (i = 0; i < nfinal; i++) {
      uint32_t s, cnt = 0;
      for (s = 0; s < nslots; s++) {
	if ((hasphi[(size_t)i*wordslots + s/64] >> (s%64)) & 1) cnt++;
      }
      if (cnt > LXIR_MAX_PHIS || c.phis.n + cnt > LXIR_MAX_PHIS) {
	xierr(err, errsz, "PHI limit exceeded");
	goto done;
      }
      total_args += (uint64_t)cnt * fblocks[i].npreds;
    }
    if (total_args > LXIR_MAX_PHIARGS) {
      xierr(err, errsz, "PHI argument limit exceeded");
      goto done;
    }
    for (i = 0; i < nfinal; i++) {
      uint32_t s;
      fblocks[i].first_phi = c.phis.n;
      fblocks[i].nphis = 0;
      for (s = 0; s < nslots; s++) {
	if ((hasphi[(size_t)i*wordslots + s/64] >> (s%64)) & 1) {
	  TPhi *p = (TPhi *)xivec_push(L, &c.phis, LXIR_MAX_PHIS,
				       err, errsz);
	  if (!p) goto done;
	  p->def = c.phis.n - 1;
	  p->slot = s;
	  p->nargs = fblocks[i].npreds;
	  p->arg_first = argcur;
	  argcur += p->nargs;
	  fblocks[i].nphis++;
	  {
	    XIDefSlot *ds = (XIDefSlot *)xivec_push(L, &c.defslots,
					LXIR_MAX_DEFS, err, errsz);
	    if (!ds) goto done;
	    ds->slot = s;
	    ds->nslots = 1;
	  }
	}
      }
    }
    if (argcur != (uint32_t)total_args) {
      xierr(err, errsz, "internal PHI argument count");
      goto done;
    }
    if (!xivec_reserve(L, &c.phiargs, argcur, LXIR_MAX_PHIARGS,
		       err, errsz)) goto done;
    if (argcur)
      memset(c.phiargs.p, 0xff, (size_t)argcur * sizeof(uint32_t));
    c.phiargs.n = argcur;
    c.nphis = c.phis.n;
    c.ndefs = c.nphis;
  }
  c.nblocks = nfinal;
  c.blocks = fblocks;
  c.out = lj_mem_newvec(L, nfinal, TBlockOut);
  memset(c.out, 0, (size_t)nfinal * sizeof(TBlockOut));
  for (i = 0; i < nfinal; i++) xivec_init(&c.out[i].ins, sizeof(XIInsn));
  c.current_def = lj_mem_newvec(L, nslots, uint32_t);
  memset(c.current_def, 0, (size_t)nslots * sizeof(uint32_t));
  c.undo.n = 0;
  if (!xi_lower_block(&c, 0)) goto done;
  if (!xi_pack(&c, out)) goto done;
  ok = 1;
  (void)errbuf;
done:
  if (c.out) {
    for (i = 0; i < nfinal; i++) xivec_free(L, &c.out[i].ins);
    lj_mem_freevec(G(L), c.out, nfinal, TBlockOut);
  }
  if (c.current_def) lj_mem_freevec(G(L), c.current_def, nslots, uint32_t);
  if (c.idom) lj_mem_freevec(G(L), c.idom, nfinal, uint32_t);
  if (c.preds) lj_mem_freevec(G(L), c.preds, c.npreds ? c.npreds : 1, uint32_t);
  if (fblocks) lj_mem_freevec(G(L), fblocks, nfinal, FBlock);
  if (leader) lj_mem_freevec(G(L), leader, nbc, uint8_t);
  if (paired) lj_mem_freevec(G(L), paired, nbc, uint8_t);
  if (pc_block) lj_mem_freevec(G(L), pc_block, nbc, int32_t);
  if (enq) lj_mem_freevec(G(L), enq, nbc, uint8_t);
  if (queue) lj_mem_freevec(G(L), queue, nbc, uint32_t);
  if (predcnt) lj_mem_freevec(G(L), predcnt, nfinal, uint32_t);
  if (cursor) lj_mem_freevec(G(L), cursor, nfinal, uint32_t);
  if (wmask) lj_mem_freevec(G(L), wmask, (size_t)nfinal * wordslots, uint64_t);
  if (df) lj_mem_freevec(G(L), df, (size_t)nfinal * words, uint64_t);
  if (hasphi) lj_mem_freevec(G(L), hasphi, (size_t)nfinal * wordslots, uint64_t);
  if (qphi) lj_mem_freevec(G(L), qphi, nfinal*2+4, uint32_t);
  if (inwork) lj_mem_freevec(G(L), inwork, nfinal, uint8_t);
  if (nbcopy) lj_mem_freevec(G(L), nbcopy, nbc, BCIns);
  xivec_free(L, &c.phis);
  xivec_free(L, &c.phiargs);
  xivec_free(L, &c.consts);
  xivec_free(L, &c.opargs);
  xivec_free(L, &c.defslots);
  xivec_free(L, &c.undo);
  xivec_free(L, &bcblocks);
  return ok;
}

int lj_xi_compile_proto(lua_State *L, GCproto *pt, LXIR **out,
			char *err, size_t errsz)
{
  return xi_compile_proto_ex(L, pt, out, err, errsz, NULL, 0);
}

int lj_xi_compile_m11_proto(lua_State *L, GCproto *pt, LXIR **out,
			    char *err, size_t errsz)
{
  return xi_compile_proto_ex(L, pt, out, err, errsz, NULL, 1);
}

int lj_xi_compile_m11s2_proto(lua_State *L, GCproto *pt, LXIR **out,
			     char *err, size_t errsz)
{
  return xi_compile_proto_ex(L, pt, out, err, errsz, NULL, 2);
}

int lj_xi_compile_m12s1_proto(lua_State *L, GCproto *pt, LXIR **out,
				      char *err, size_t errsz)
{
  return xi_compile_proto_ex(L, pt, out, err, errsz, NULL, 3);
}

int lj_xi_compile_m12s2_proto(lua_State *L, GCproto *pt, LXIR **out,
				      char *err, size_t errsz)
{
  return xi_compile_proto_ex(L, pt, out, err, errsz, NULL, 4);
}

int lj_xi_compile_m13s1_proto(lua_State *L, GCproto *pt, LXIR **out,
				      char *err, size_t errsz)
{
  return xi_compile_proto_ex(L, pt, out, err, errsz, NULL, 5);
}

int lj_xi_compile_callframe(lua_State *L, GCproto *pt,
			    const XICallFrameReq *req, LXIR **out,
			    char *err, size_t errsz)
{
  if (!req) {
    if (out) *out = NULL;
    xierr(err, errsz, "missing callframe request");
    return 0;
  }
  return xi_compile_proto_ex(L, pt, out, err, errsz, req, 0);
}

/* -- M8 pure numeric helper predicate (shared by M2/API/JIT) ------------- */

static int xi_helper_proto_ok(GCproto *pt)
{
  if (!pt) return 0;
  if (pt->sizeuv != 0 || pt->numparams < 1 || pt->numparams > 8 ||
      pt->sizebc < 2 || pt->sizebc > 64 ||
      pt->framesize < pt->numparams || pt->framesize > 255)
    return 0;
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP))
    return 0;
  {
    BCOp op0 = bc_op(proto_bc(pt)[0]);
    /* The interpreter/default JIT may patch BC_FUNCF to its I/J variant.
    ** Both are normalized to the same original fixed-arg entry opcode. */
    if (op0 != BC_FUNCF && op0 != BC_IFUNCF && op0 != BC_JFUNCF)
      return 0;
  }
  return 1;
}

#define XI_HELPER_OFF_OK(x_, off_, count_, sz_) \
  ((uint64_t)(off_) <= (uint64_t)(x_)->size && \
   (uint64_t)(count_) <= ((uint64_t)(x_)->size - (uint64_t)(off_)) / (sz_))

static int xi_helper_sidecar_ok(GCproto *pt, const LXIR *xi)
{
  const XIBlock *bl;
  const XIInsn *in;
  const XIConst *cs;
  const XIDefSlot *ds;
  const uint32_t *pr;
  const uint8_t *preq;
  uint8_t kd[64];
  uint32_t ndefs, i, j, seen = 0, nilconst = XI_NODEF;
  int havenil = 0, retseen = 0;
  if (!pt || !xi || !xi_helper_proto_ok(pt)) return 0;
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      xi->flags != 0 || xi->size < sizeof(LXIR))
    return 0;
  if (xi->numparams != (uint32_t)pt->numparams ||
      xi->framesize != (uint32_t)pt->framesize ||
      xi->proto_sizebc != (uint32_t)pt->sizebc ||
      xi->proto_sizekgc != (uint32_t)pt->sizekgc)
    return 0;
  ndefs = xi->ndefs;
  if (xi->entry != 0 || xi->nblocks != 2 ||
      xi->ninsns < 4 || xi->ninsns > 64 ||
      xi->nphis != 0 || xi->nphiargs != 0 || xi->npreds != 1 ||
      xi->nloops != 0 || xi->nopargs != 0 ||
      ndefs == 0 || ndefs > 64 || xi->ndefslots != ndefs ||
      xi->nconsts > LXIR_MAX_CONSTS)
    return 0;
  if (!XI_HELPER_OFF_OK(xi, xi->off_blocks, 2, sizeof(XIBlock)) ||
      !XI_HELPER_OFF_OK(xi, xi->off_insns, xi->ninsns, sizeof(XIInsn)) ||
      !XI_HELPER_OFF_OK(xi, xi->off_preds, xi->npreds, sizeof(uint32_t)) ||
      !XI_HELPER_OFF_OK(xi, xi->off_consts, xi->nconsts, sizeof(XIConst)) ||
      !XI_HELPER_OFF_OK(xi, xi->off_paramreq, xi->numparams,
			sizeof(uint8_t)) ||
      !XI_HELPER_OFF_OK(xi, xi->off_defslots, xi->ndefslots,
			sizeof(XIDefSlot)))
    return 0;
  bl = xi_blocks(xi);
  in = xi_insns(xi);
  cs = xi_consts(xi);
  ds = xi_defslots(xi);
  pr = xi_preds(xi);
  preq = xi_paramreq(xi);
  if (bl[0].first_insn != 0 || bl[0].ninsns < 2 ||
      bl[0].nphis != 0 || bl[0].npreds != 0 ||
      bl[0].nsucc != 1 || bl[0].succ[0] != 1)
    return 0;
  if (bl[1].first_insn != bl[0].ninsns || bl[1].ninsns < 2 ||
      (uint64_t)bl[1].first_insn + bl[1].ninsns != xi->ninsns ||
      bl[1].nphis != 0 || bl[1].npreds != 1 || bl[1].nsucc != 0 ||
      pr[0] != 0)
    return 0;
  memset(kd, 0, sizeof(kd));
  for (i = 0; i < xi->numparams; i++) {
    const XIInsn *pi = &in[i];
    uint32_t d;
    if (pi->op != XI_OP_PARAM || pi->imm != i ||
	pi->def == XI_NODEF || pi->a != XI_NODEF ||
	pi->b != XI_NODEF || pi->def >= ndefs)
      return 0;
    d = pi->def;
    if (kd[d] != 0 || d >= 64) return 0;
    kd[d] = 1;
    if (ds[d].slot != i || ds[d].nslots != 1) return 0;
    seen++;
  }
  if (xi->framesize > xi->numparams) {
    const XIInsn *ni = &in[xi->numparams];
    uint32_t d;
    if (ni->op != XI_OP_CONST || ni->imm >= xi->nconsts ||
	ni->def == XI_NODEF || ni->def >= ndefs ||
	ni->a != XI_NODEF || ni->b != XI_NODEF ||
	cs[ni->imm].tag != XI_C_NIL || cs[ni->imm].idx != 0)
      return 0;
    d = ni->def;
    if (kd[d] != 0) return 0;
    kd[d] = 2;  /* canonical dead entry-nil constant */
    havenil = 1;
    nilconst = ni->imm;
    if (ds[d].slot != xi->numparams ||
	ds[d].nslots != xi->framesize - xi->numparams)
      return 0;
    seen++;
  }
  {
    const XIInsn *br = &in[bl[0].ninsns - 1];
    if (br->op != XI_OP_BR || br->def != XI_NODEF ||
	br->a != XI_NODEF || br->b != XI_NODEF || br->srcpc != 0)
      return 0;
  }
  for (i = 0; i < xi->nconsts; i++) {
    if (cs[i].tag == XI_C_NUM) {
      if (cs[i].idx != 0) return 0;
    } else if (cs[i].tag == XI_C_NIL) {
      if (!havenil || i != nilconst || cs[i].idx != 0) return 0;
    } else {
      return 0;
    }
  }
  for (i = 0; i < xi->numparams; i++) {
    if (preq[i] != XI_PREQ_NUM) return 0;
  }
  for (j = 0; j < bl[1].ninsns; j++) {
    const XIInsn *hi = &in[bl[1].first_insn + j];
    uint32_t op = hi->op;
    uint32_t d = hi->def;
    if (op == XI_OP_RET1) {
      if (retseen || j + 1 != bl[1].ninsns ||
	  d != XI_NODEF || hi->a >= ndefs || hi->b != XI_NODEF ||
	  kd[hi->a] != 1)
	return 0;
      retseen = 1;
      continue;
    }
    if (d == XI_NODEF || d >= ndefs || d >= 64 || kd[d] != 0)
      return 0;
    switch (op) {
    case XI_OP_CONST:
      if (hi->imm >= xi->nconsts || cs[hi->imm].tag != XI_C_NUM ||
	  cs[hi->imm].idx != 0 || hi->a != XI_NODEF ||
	  hi->b != XI_NODEF)
	return 0;
      kd[d] = 1;
      break;
    case XI_OP_MOV:
      if (hi->a >= ndefs || hi->b != XI_NODEF || kd[hi->a] != 1)
	return 0;
      kd[d] = 1;
      break;
    case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
    case XI_OP_DIV: case XI_OP_MOD:
      if (hi->a >= ndefs || hi->b >= ndefs ||
	  kd[hi->a] != 1 || kd[hi->b] != 1)
	return 0;
      kd[d] = 1;
      break;
    case XI_OP_UNM:
      if (hi->a >= ndefs || hi->b != XI_NODEF || kd[hi->a] != 1)
	return 0;
      kd[d] = 1;
      break;
    default:
      return 0;
    }
    seen++;
  }
  if (!retseen || seen != ndefs) return 0;
  return 1;
}

int lj_xi_helper_check(GCfunc *fn, const LXIR **out)
{
  GCproto *pt;
  const LXIR *xi;
  if (!fn || !isluafunc(fn) || fn->l.nupvalues != 0) return 0;
  pt = funcproto(fn);
  xi = proto_xi(pt);
  if (!xi || !xi_helper_sidecar_ok(pt, xi)) return 0;
  if (out) *out = xi;
  return 1;
}

int lj_xi_helper_prepare(lua_State *L, GCfunc *fn, const LXIR **out)
{
  GCproto *pt;
  const LXIR *xi;
  if (!L || !fn || !isluafunc(fn) || fn->l.nupvalues != 0) return 0;
  pt = funcproto(fn);
  if (!xi_helper_proto_ok(pt)) return 0;
  xi = proto_xi(pt);
  if (xi) {
    char verr[128];
    if (!lj_xi_verify(L, pt, xi, verr, sizeof(verr))) return 0;
    if (!xi_helper_sidecar_ok(pt, xi)) return 0;
    if (out) *out = xi;
    return 1;
  }
  {
    LXIR *tmp = NULL;
    char cerr[160];
    if (!lj_xi_compile_proto(L, pt, &tmp, cerr, sizeof(cerr)) || !tmp)
      return 0;
    if (!xi_helper_sidecar_ok(pt, tmp)) {
      lj_mem_free(G(L), tmp, tmp->size);
      return 0;
    }
    setmref(pt->xi, tmp);
    if (out) *out = tmp;
    return 1;
  }
}

/* -- Verifier ------------------------------------------------------------ */

typedef struct VerifyCtx {
  lua_State *L;
  GCproto *pt;
  const LXIR *xi;
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs;
  const uint32_t *preds;
  const XIConst *consts;
  const uint32_t *opargs;
  char *err;
  size_t errsz;
} VerifyCtx;

static int xi_vfail(VerifyCtx *v, const char *msg)
{
  xierr(v->err, v->errsz, msg);
  return 0;
}

#define XI_T_NIL	1u
#define XI_T_BOOL	2u
#define XI_T_NUM	4u
#define XI_T_STR	8u
#define XI_T_TAB	16u
#define XI_T_OTH	32u
#define XI_T_ANY	63u

static int xi_vstr(VerifyCtx *v, uint32_t idx)
{
  if (idx >= v->pt->sizekgc) return 0;
  return xi_kgc(v->pt, idx)->gch.gct == ~LJ_TSTR;
}

static int xi_vtab(VerifyCtx *v, uint32_t idx)
{
  if (idx >= v->pt->sizekgc) return 0;
  return xi_kgc(v->pt, idx)->gch.gct == ~LJ_TTAB;
}

static int xi_v_layout(VerifyCtx *v)
{
  const LXIR *xi = v->xi;
  size_t pos;
  uint32_t off;
  if (!xi) return xi_vfail(v, "null XI IR");
  if (!v->pt) return xi_vfail(v, "null prototype");
  if (xi->magic != LXIR_MAGIC) return xi_vfail(v, "bad XI magic");
  if (xi->version != LXIR_VERSION_V4 && xi->version != LXIR_VERSION_V5 &&
      xi->version != LXIR_VERSION_V6 && xi->version != LXIR_VERSION_V7)
    return xi_vfail(v, "bad XI version");
  if (xi->version == LXIR_VERSION_V5) {
    if (xi->flags & ~XI_F_CALLFRAME) return xi_vfail(v, "bad XI flags");
  } else if (xi->version == LXIR_VERSION_V6) {
    if (xi->flags & ~(XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED))
      return xi_vfail(v, "bad XI flags");
    if (xi->off_callsites != 0)
      return xi_vfail(v, "bad callsites offset");
  } else if (xi->version == LXIR_VERSION_V7) {
    if (xi->flags & ~(XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED))
      return xi_vfail(v, "bad XI flags");
    if (xi->off_callsites != 0)
      return xi_vfail(v, "bad callsites offset");
  } else if (xi->flags & ~(XI_F_JIT_ELIGIBLE|XI_F_M6_PARAM_STORE|
			    XI_F_M11_ENTRY|XI_F_M11_VERIFIED|
			    XI_F_M11S2_ENTRY|XI_F_M11S2_VERIFIED|
			    XI_F_M12S1_ENTRY|XI_F_M12S1_VERIFIED)) {
    return xi_vfail(v, "bad XI flags");
  }
  if (xi->size < sizeof(LXIR)) return xi_vfail(v, "XI size too small");
  if (xi->nblocks < 1 || xi->nblocks > LXIR_MAX_BLOCKS)
    return xi_vfail(v, "XI block count out of limits");
  if (xi->ninsns > LXIR_MAX_INSNS)
    return xi_vfail(v, "XI instruction count out of limits");
  if (xi->nphis > LXIR_MAX_PHIS)
    return xi_vfail(v, "XI PHI count out of limits");
  if (xi->nphiargs > LXIR_MAX_PHIARGS)
    return xi_vfail(v, "XI PHI arg count out of limits");
  if (xi->npreds > LXIR_MAX_PREDS)
    return xi_vfail(v, "XI predecessor count out of limits");
  if (xi->nconsts > LXIR_MAX_CONSTS)
    return xi_vfail(v, "XI constant count out of limits");
  if (xi->nopargs > LXIR_MAX_OPARGS)
    return xi_vfail(v, "XI call/return arg count out of limits");
  if (xi->ndefs > LXIR_MAX_DEFS)
    return xi_vfail(v, "XI def count out of limits");
  if (xi->ndefslots != xi->ndefs)
    return xi_vfail(v, "bad defslot count");
  if (xi->nloops > LXIR_MAX_LOOPS || xi->nloops > xi->nblocks*2)
    return xi_vfail(v, "XI loop count out of limits");
  if (xi->version != LXIR_VERSION_V5 && xi->ncallsites != 0)
    return xi_vfail(v, "v5 call-site count in legacy sidecar");
  if (xi->ncallsites > LXIR_MAX_CALLSITES)
    return xi_vfail(v, "v5 call-site count out of limits");
  if (xi->framesize > 255 || xi->numparams > xi->framesize)
    return xi_vfail(v, "bad frame/parameter layout");
  if (xi->proto_sizebc < 2 || xi->proto_sizebc != v->pt->sizebc)
    return xi_vfail(v, "bad proto bytecode size");
  if (xi->proto_sizekgc != v->pt->sizekgc)
    return xi_vfail(v, "proto GC constant count mismatch");
  if (xi->npreds > xi->nblocks*2)
    return xi_vfail(v, "predecessor count exceeds CFG edges");
  pos = sizeof(LXIR);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_blocks != off) return xi_vfail(v, "bad block array offset");
  pos += (size_t)xi->nblocks * sizeof(XIBlock);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_insns != off) return xi_vfail(v, "bad insn array offset");
  pos += (size_t)xi->ninsns * sizeof(XIInsn);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_phis != off) return xi_vfail(v, "bad phi array offset");
  pos += (size_t)xi->nphis * sizeof(XIPhi);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_phiargs != off) return xi_vfail(v, "bad phiargs offset");
  pos += (size_t)xi->nphiargs * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_preds != off) return xi_vfail(v, "bad preds offset");
  pos += (size_t)xi->npreds * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_consts != off) return xi_vfail(v, "bad consts offset");
  pos += (size_t)xi->nconsts * sizeof(XIConst);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_opargs != off) return xi_vfail(v, "bad opargs offset");
  pos += (size_t)xi->nopargs * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_paramreq != off) return xi_vfail(v, "bad paramreq offset");
  pos += (size_t)xi->numparams * sizeof(uint8_t);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_defslots != off) return xi_vfail(v, "bad defslots offset");
  pos += (size_t)xi->ndefslots * sizeof(XIDefSlot);
  pos = xi_align_pos(pos);
  off = (uint32_t)pos;
  if (xi->off_loops != off) return xi_vfail(v, "bad loops offset");
  pos += (size_t)xi->nloops * sizeof(XILoop);
  if (xi->version == LXIR_VERSION_V5) {
    pos = xi_align_pos(pos);
    off = (uint32_t)pos;
    if (xi->off_callsites != off)
      return xi_vfail(v, "bad callsites offset");
    pos += (size_t)xi->ncallsites * sizeof(XICallSite);
  }
  if (pos > 0xffffffffu || (uint32_t)pos != xi->size)
    return xi_vfail(v, "XI size does not match layout");
  return 1;
}

static int xi_v_compute_idom(VerifyCtx *v, uint32_t **out_idom)
{
  lua_State *L = v->L;
  const LXIR *xi = v->xi;
  const XIBlock *blocks = v->blocks;
  const uint32_t *preds = v->preds;
  uint32_t n = xi->nblocks;
  uint32_t *stack_b = NULL, *post = NULL, *rpo = NULL, *rpo_pos = NULL;
  uint8_t *stack_e = NULL, *vis = NULL;
  uint32_t *idom = NULL;
  uint32_t top = 0, post_n = 0, i, iter, changed = 0;
  int ok = 0;
  stack_b = lj_mem_newvec(L, n, uint32_t);
  post = lj_mem_newvec(L, n, uint32_t);
  rpo = lj_mem_newvec(L, n, uint32_t);
  rpo_pos = lj_mem_newvec(L, n, uint32_t);
  stack_e = lj_mem_newvec(L, n, uint8_t);
  vis = lj_mem_newvec(L, n, uint8_t);
  memset(vis, 0, n);
  vis[xi->entry] = 1;
  stack_b[0] = xi->entry; stack_e[0] = 0; top = 1;
  while (top > 0) {
    uint32_t b = stack_b[top-1];
    uint8_t e = stack_e[top-1];
    if (e < blocks[b].nsucc) {
      uint32_t t = blocks[b].succ[e];
      stack_e[top-1] = (uint8_t)(e+1);
      if (!vis[t]) {
	if (top >= n) { xi_vfail(v, "CFG traversal overflow"); goto done; }
	vis[t] = 1;
	stack_b[top] = t; stack_e[top] = 0; top++;
      }
    } else {
      post[post_n++] = b;
      top--;
    }
  }
  if (post_n != n) { xi_vfail(v, "unreachable CFG block"); goto done; }
  for (i = 0; i < n; i++) {
    rpo[i] = post[n-1-i];
    rpo_pos[rpo[i]] = i;
  }
  idom = lj_mem_newvec(L, n, uint32_t);
  for (i = 0; i < n; i++) idom[i] = XI_NODEF;
  idom[xi->entry] = xi->entry;
  for (iter = 0; iter < n*2+16; iter++) {
    changed = 0;
    for (i = 0; i < n; i++) {
      uint32_t b = rpo[i];
      uint32_t newid = XI_NODEF;
      uint32_t pi;
      const XIBlock *fb = &blocks[b];
      if (b == xi->entry) continue;
      for (pi = 0; pi < fb->npreds; pi++) {
	uint32_t p = preds[fb->first_pred + pi];
	if (idom[p] != XI_NODEF) {
	  if (newid == XI_NODEF) {
	    newid = p;
	  } else {
	    uint32_t x = p, y = newid;
	    while (x != y) {
	      while (rpo_pos[x] > rpo_pos[y]) x = idom[x];
	      while (rpo_pos[y] > rpo_pos[x]) y = idom[y];
	    }
	    newid = x;
	  }
	}
      }
      if (newid != XI_NODEF && idom[b] != newid) {
	idom[b] = newid;
	changed = 1;
      }
    }
    if (!changed) break;
  }
  if (changed) { xi_vfail(v, "dominator computation did not converge"); goto done; }
  for (i = 0; i < n; i++) {
    if (idom[i] == XI_NODEF) { xi_vfail(v, "incomplete dominators"); goto done; }
  }
  *out_idom = idom;
  idom = NULL;
  ok = 1;
done:
  if (stack_b) lj_mem_freevec(G(L), stack_b, n, uint32_t);
  if (post) lj_mem_freevec(G(L), post, n, uint32_t);
  if (rpo) lj_mem_freevec(G(L), rpo, n, uint32_t);
  if (rpo_pos) lj_mem_freevec(G(L), rpo_pos, n, uint32_t);
  if (stack_e) lj_mem_freevec(G(L), stack_e, n, uint8_t);
  if (vis) lj_mem_freevec(G(L), vis, n, uint8_t);
  if (idom) lj_mem_freevec(G(L), idom, n, uint32_t);
  return ok;
}

static int xi_v_expected_defslot(VerifyCtx *v, const XIInsn *in,
				 uint32_t *slot, uint32_t *nslots,
				 const char **msg)
{
  const LXIR *xi = v->xi;
  BCIns ins = lj_xi_norm_bc(v->L, v->pt, in->srcpc);
  BCOp bcop = bc_op(ins);
  uint32_t a = bc_a(ins);
  *slot = XI_NOSLOT;
  *nslots = 0;
  switch (in->op) {
  case XI_OP_PARAM:
    if (in->srcpc != 0 ||
	!(bcop == BC_FUNCF ||
	  (xi->version == LXIR_VERSION_V7 && bcop == BC_FUNCV)) ||
	in->imm >= xi->numparams) {
      *msg = "bad PARAM source pc";
      return 0;
    }
    if (xi->version == LXIR_VERSION_V7) {
      BCOp want = (v->pt->flags & PROTO_VARARG) ? BC_FUNCV : BC_FUNCF;
      if (bcop != want) {
	*msg = "bad PARAM header/vararg mismatch";
	return 0;
      }
    }
    *slot = in->imm; *nslots = 1;
    return 1;
  case XI_OP_CONST:
    if (in->srcpc == 0 &&
	(bcop == BC_FUNCF ||
	 (xi->version == LXIR_VERSION_V7 && bcop == BC_FUNCV))) {
      if (in->imm >= xi->nconsts ||
	  v->consts[in->imm].tag != XI_C_NIL ||
	  xi->framesize <= xi->numparams) {
	*msg = "bad entry nil constant";
	return 0;
      }
      *slot = xi->numparams;
      *nslots = xi->framesize - xi->numparams;
      return 1;
    }
    if (bcop == BC_KNIL) {
      uint32_t d = bc_d(ins);
      if (a > d || d >= xi->framesize) {
	*msg = "bad KNIL constant source";
	return 0;
      }
      *slot = a; *nslots = d - a + 1;
      return 1;
    }
    if (bcop == BC_KSHORT || bcop == BC_KPRI ||
	bcop == BC_KNUM || bcop == BC_KSTR) {
      if (a >= xi->framesize) {
	*msg = "bad constant destination slot";
	return 0;
      }
      *slot = a; *nslots = 1;
      return 1;
    }
    if ((bcop >= BC_ADDVN && bcop <= BC_MODVN) ||
	(bcop >= BC_ADDNV && bcop <= BC_MODNV) ||
	bcop == BC_ISEQN || bcop == BC_ISNEN ||
	bcop == BC_ISEQS || bcop == BC_ISNES ||
	bcop == BC_ISEQP || bcop == BC_ISNEP ||
	bcop == BC_USETN || bcop == BC_USETP) {
      *slot = XI_NOSLOT; *nslots = 0;
      return 1;
    }
    *msg = "bad CONST source opcode";
    return 0;
  case XI_OP_MOV:
    if ((bcop == BC_MOV || bcop == BC_ISTC || bcop == BC_ISFC) &&
	a < xi->framesize) {
      *slot = a; *nslots = 1;
      return 1;
    }
    *msg = "bad MOV source opcode";
    return 0;
  case XI_OP_NOT:
    if (bcop == BC_NOT && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad NOT source opcode";
    return 0;
  case XI_OP_UNM:
    if (bcop == BC_UNM && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad UNM source opcode";
    return 0;
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD: {
    uint32_t want = XI_OP__MAX;
    if (bcop >= BC_ADDVN && bcop <= BC_MODVN)
      want = XI_OP_ADD + (bcop - BC_ADDVN);
    else if (bcop >= BC_ADDNV && bcop <= BC_MODNV)
      want = XI_OP_ADD + (bcop - BC_ADDNV);
    else if (bcop >= BC_ADDVV && bcop <= BC_MODVV)
      want = XI_OP_ADD + (bcop - BC_ADDVV);
    if (want != in->op || a >= xi->framesize) {
      *msg = "bad arithmetic source opcode";
      return 0;
    }
    *slot = a; *nslots = 1;
    return 1;
    }
  case XI_OP_EQ: case XI_OP_NE: case XI_OP_LT:
  case XI_OP_LE: case XI_OP_GT: case XI_OP_GE: {
    uint32_t want = XI_OP__MAX;
    switch (bcop) {
    case BC_ISLT: want = XI_OP_LT; break;
    case BC_ISGE: want = XI_OP_GE; break;
    case BC_ISLE: want = XI_OP_LE; break;
    case BC_ISGT: want = XI_OP_GT; break;
    case BC_ISEQV: case BC_ISEQS: case BC_ISEQN: case BC_ISEQP:
      want = XI_OP_EQ; break;
    case BC_ISNEV: case BC_ISNES: case BC_ISNEN: case BC_ISNEP:
      want = XI_OP_NE; break;
    default: break;
    }
    if (want != in->op) {
      *msg = "bad comparison source opcode";
      return 0;
    }
    *slot = XI_NOSLOT; *nslots = 0;
    return 1;
    }
  case XI_OP_LEN:
    if (bcop == BC_LEN && a < xi->framesize && bc_d(ins) == in->b) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad LEN source opcode"; return 0;
  case XI_OP_CAT: {
    uint32_t b = bc_b(ins), c = bc_c(ins);
    if (bcop == BC_CAT && a < xi->framesize && b == in->b && c >= b &&
        (uint64_t)c - (uint64_t)b + 1u == (uint64_t)in->imm) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad CAT source opcode"; return 0;
    }
  case XI_OP_TNEW:
    if (bcop == BC_TNEW && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad TNEW source opcode"; return 0;
  case XI_OP_TDUP:
    if (bcop == BC_TDUP && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad TDUP source opcode"; return 0;
  case XI_OP_TGETV:
    if (bcop == BC_TGETV && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad TGETV source opcode"; return 0;
  case XI_OP_TGETS:
    if (bcop == BC_TGETS && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad TGETS source opcode"; return 0;
  case XI_OP_TGETB:
    if (bcop == BC_TGETB && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad TGETB source opcode"; return 0;
  case XI_OP_GETUPVAL:
    if (bcop == BC_UGET && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad GETUPVAL source opcode"; return 0;
  case XI_OP_SETUPVAL:
    if ((bcop == BC_USETV || bcop == BC_USETN || bcop == BC_USETP) &&
	in->imm < v->pt->sizeuv) {
      *slot = XI_NOSLOT; *nslots = 0; return 1;
    }
    *msg = "bad SETUPVAL source opcode"; return 0;
  case XI_OP_CALL:
    if (bcop == BC_CALL && bc_b(ins) == 2 && a < xi->framesize) {
      *slot = a; *nslots = 1; return 1;
    }
    *msg = "bad CALL source opcode"; return 0;
  default:
    *msg = "bad definition source opcode";
    return 0;
  }
}

static int xi_v_boundary_ok(VerifyCtx *v, const XIInsn *in, BCIns ins)
{
  const LXIR *xi = v->xi;
  GCproto *pt = v->pt;
  BCOp op = bc_op(ins);
  uint32_t a = bc_a(ins), b = bc_b(ins), c = bc_c(ins), d = bc_d(ins);
  if ((uint32_t)op != in->imm) return 0;
  if (!xi_is_v7_boundary_op(op)) return 0;
  if (in->srcpc == 0 || in->srcpc >= xi->proto_sizebc) return 0;
  switch (op) {
  case BC_CALL: case BC_CALLM: {
    uint32_t nargs, argbase, nres;
    if (a >= xi->framesize) return 0;
    if (b >= 2) {
      nres = b - 1;
      if (nres > xi->framesize - a) return 0;
    }
    if (op == BC_CALLM || c == 0) return 1;
    nargs = c - 1; argbase = a + 1 + LJ_FR2;
    if (argbase > xi->framesize) return 0;
    if (nargs > 0 && (argbase >= xi->framesize ||
		      nargs > xi->framesize - argbase)) return 0;
    return 1;
    }
  case BC_CALLT: {
    uint32_t nargs, argbase;
    if (d < 1 || a >= xi->framesize) return 0;
    nargs = d - 1; argbase = a + 1 + LJ_FR2;
    if (argbase > xi->framesize) return 0;
    return nargs == 0 || (argbase < xi->framesize &&
			  nargs <= xi->framesize - argbase);
    }
  case BC_CALLMT:
    return a < xi->framesize;
  case BC_VARG:
    if (a >= xi->framesize || c > xi->numparams) return 0;
    if (b >= 2 && b - 1 > xi->framesize - a) return 0;
    return 1;
  case BC_USETV:
    return a < pt->sizeuv && d < xi->framesize;
  case BC_USETS:
    return a < pt->sizeuv && xi_vstr(v, d);
  case BC_USETN:
    if (a >= pt->sizeuv || d >= pt->sizekn) return 0;
    {
      cTValue *tv = proto_knumtv(pt, d);
      return tvisint(tv) || tvisnum(tv);
    }
  case BC_USETP:
    return a < pt->sizeuv && d <= 2;
  case BC_TNEW:
    return a < xi->framesize && d <= 0xffffu &&
	   XI_TNEW_ASIZE(d) <= LJ_MAX_ASIZE &&
	   XI_TNEW_HBITS(d) <= LJ_MAX_HBITS;
  case BC_TDUP:
    return a < xi->framesize && xi_vtab(v, d);
  case BC_GGET: case BC_GSET:
    return a < xi->framesize && xi_vstr(v, d);
  case BC_TGETR: case BC_TSETR:
    return a < xi->framesize && b < xi->framesize &&
	   c < xi->framesize;
  case BC_TSETV:
    return a < xi->framesize && b < xi->framesize &&
	   c < xi->framesize;
  case BC_TSETS:
    return a < xi->framesize && b < xi->framesize && xi_vstr(v, c);
  case BC_TSETB:
    return a < xi->framesize && b < xi->framesize && c <= 0xffu;
  case BC_TSETM:
    if (a < 1 || a > xi->framesize || d >= pt->sizekn) return 0;
    {
      cTValue *tv = proto_knumtv(pt, d);
      return tvisint(tv) || tvisnum(tv);
    }
  case BC_FNEW:
    if (a >= xi->framesize || d >= pt->sizekgc) return 0;
    return xi_kgc(pt, d)->gch.gct == ~LJ_TPROTO;
  case BC_CAT:
    return a < xi->framesize && b < xi->framesize &&
	   c < xi->framesize && b < c;
  case BC_UCLO:
    return a <= xi->framesize;
  case BC_ITERC: case BC_ITERN: case BC_ISNEXT:
  case BC_FORI: case BC_FORL: case BC_ITERL:
    if (a > xi->framesize) return 0;
    if (op == BC_ITERC && b >= 2 && b - 1 > xi->framesize - a) return 0;
    return 1;
  case BC_POW: case BC_IDIV:
    return a < xi->framesize && b < xi->framesize &&
	   c < xi->framesize;
  case BC_COMPOUND:
    return a < xi->framesize && b < xi->framesize && c < BC__MAX;
  case BC_BNOT:
    return a < xi->framesize && d < xi->framesize;
  case BC_BAND: case BC_BOR: case BC_BXOR:
  case BC_BSHL: case BC_BSHR: case BC_BSAR:
    return a < xi->framesize && b < xi->framesize &&
	   c < xi->framesize;
  case BC_ISTYPE: case BC_ISNUM:
    return a < xi->framesize;
  case BC_RETM:
    return a < xi->framesize;
  case BC_RET: {
    uint32_t n;
    if (d < 1) return 0;
    n = d - 1;
    return n == 0 || (a < xi->framesize && n <= xi->framesize - a);
    }
  case BC_RET1:
    return a < xi->framesize;
  case BC_RET0:
    return 1;
  default:
    return 0;
  }
}

int lj_xi_verify(lua_State *L, GCproto *pt, const LXIR *xi,
		 char *err, size_t errsz)
{
  VerifyCtx v;
  uint32_t n, ndefs, i, j;
  int32_t *owner = NULL;
  uint8_t *dkind = NULL; /* 0 none, 1 phi, 2 insn */
  uint8_t *dop = NULL;
  uint32_t *da = NULL, *db = NULL, *dimm = NULL;
  uint32_t *idom = NULL;
  uint8_t *param_seen = NULL;
  uint8_t *preq_calc = NULL;
  uint64_t *dom = NULL;
  uint8_t *dtype = NULL;
  uint8_t *local = NULL;
  uint32_t *dephead = NULL, *depuser = NULL, *depnext = NULL;
  uint32_t *workq = NULL;
  uint8_t *inwork = NULL;
  uint32_t *lqueue = NULL;
  uint8_t *insn_seen = NULL;
  uint64_t depcount = 0, depcur = 0;
  uint32_t words;
  int ok = 0, s2 = 0;
  memset(&v, 0, sizeof(v));
  v.L = L; v.pt = pt; v.xi = xi; v.err = err; v.errsz = errsz;
  if (err && errsz) err[0] = '\0';
  if (!pt) return xi_vfail(&v, "null prototype");
  if (!xi_v_layout(&v)) return 0;
  s2 = xi->version == LXIR_VERSION_V6 || xi->version == LXIR_VERSION_V7 ||
       (xi->flags & (XI_F_M11S2_ENTRY | XI_F_M11S2_VERIFIED |
		     XI_F_M12S1_ENTRY | XI_F_M12S1_VERIFIED)) != 0;
  n = xi->nblocks;
  ndefs = xi->ndefs;
  v.blocks = xi_blocks(xi);
  v.insns = xi_insns(xi);
  v.phis = xi_phis(xi);
  v.phiargs = xi_phiargs(xi);
  v.preds = xi_preds(xi);
  v.consts = xi_consts(xi);
  v.opargs = xi_opargs(xi);

  /* Validate v5 call-site rows and their matching XI_OP_CALL instructions. */
  if (xi->version == LXIR_VERSION_V5) {
    const XICallSite *cs = xi_callsites(xi);
    uint32_t ci, ncalls = 0;
    if (xi->ncallsites > 1u)
      return xi_vfail(&v, "v5 S1 accepts at most one call site");
    for (i = 0; i < n; i++) {
      const XIBlock *b = &v.blocks[i];
      for (j = 0; j < b->ninsns; j++) {
	const XIInsn *in = &v.insns[b->first_insn + j];
	if (in->op == XI_OP_CALL) ncalls++;
      }
    }
    if (xi->ncallsites == 0) {
      if (ncalls != 0)
	return xi_vfail(&v, "v5 callee has an undeclared call");
    } else {
      uint32_t found = 0;
      BCIns cins;
      BCOp cop;
      if (ncalls != 1)
	return xi_vfail(&v, "v5 caller call count mismatch");
      cs = &cs[0];
      if (cs->call_srcpc >= xi->proto_sizebc ||
	  cs->ret_srcpc != cs->call_srcpc + 1u ||
	  cs->ret_srcpc >= xi->proto_sizebc)
	return xi_vfail(&v, "bad v5 call source pc");
      cins = lj_xi_norm_bc(L, pt, cs->call_srcpc);
      cop = bc_op(cins);
      if (cop != BC_CALL || bc_b(cins) != 2u ||
	  cs->nresults != 1u || bc_c(cins) == 0u ||
	  cs->nargs != (uint32_t)bc_c(cins) - 1u)
	return xi_vfail(&v, "bad v5 call source opcode/arity");
      for (ci = 0; ci < n; ci++) {
	const XIBlock *b = &v.blocks[ci];
	for (j = 0; j < b->ninsns; j++) {
	  const XIInsn *in = &v.insns[b->first_insn + j];
	  if (in->op == XI_OP_CALL &&
	      in->srcpc == cs->call_srcpc &&
	      in->imm == cs->nargs)
	    found++;
	}
      }
      if (found != 1u)
	return xi_vfail(&v, "v5 call-site instruction mismatch");
      if (cs->reject_token != 0 ||
	  cs->caller_uv_hash == 0 ||
	  cs->callee_version != LXIR_VERSION_V5 ||
	  cs->callee_flags != 0 ||
	  cs->callee_sizebc < 2u ||
	  cs->callee_numparams > cs->callee_framesize ||
	  cs->callee_framesize > 255u ||
	  cs->effect_class > XI_CF_FX_TABLE_STORE)
	return xi_vfail(&v, "bad v5 call-site callee metadata");
      if (cs->effect_class == XI_CF_FX_NONE) {
	if (cs->effect_commit_pc != XI_NO_EFFECT_PC)
	  return xi_vfail(&v, "bad v5 call-site effect pc");
      } else if (cs->effect_commit_pc >= pt->sizebc) {
	return xi_vfail(&v, "bad v5 call-site effect pc");
      }
    }
  }

  /* Validate constant pool (string constants reference proto KGc strings). */
  for (i = 0; i < xi->nconsts; i++) {
    const XIConst *k = &v.consts[i];
    if (k->tag > XI_C_STR)
      return xi_vfail(&v, "bad CONST tag");
    if (k->tag == XI_C_STR) {
      if (!xi_vstr(&v, k->idx))
	return xi_vfail(&v, "bad string constant index/tag");
    } else if (k->idx != 0) {
      return xi_vfail(&v, "bad non-string constant index");
    }
  }

  /* Structural CFG checks. */
  for (i = 0; i < n; i++) {
    const XIBlock *b = &v.blocks[i];
    uint64_t o;
    if (b->ninsns < 1) return xi_vfail(&v, "empty block");
    o = (uint64_t)b->first_insn + b->ninsns;
    if (o > xi->ninsns) return xi_vfail(&v, "instruction range out of bounds");
    o = (uint64_t)b->first_phi + b->nphis;
    if (o > xi->nphis) return xi_vfail(&v, "PHI range out of bounds");
    o = (uint64_t)b->first_pred + b->npreds;
    if (o > xi->npreds) return xi_vfail(&v, "predecessor range out of bounds");
    if (b->nsucc > 2) return xi_vfail(&v, "too many successors");
    if (b->nsucc == 2 && b->succ[0] == b->succ[1])
      return xi_vfail(&v, "duplicate successors");
    for (j = 0; j < b->nsucc; j++) {
      uint32_t t = b->succ[j];
      uint64_t pidx;
      if (t >= n) return xi_vfail(&v, "successor out of range");
      if (v.blocks[t].first_pred > xi->npreds ||
	  v.blocks[t].npreds > xi->npreds - v.blocks[t].first_pred ||
	  b->succ_pred[j] >= v.blocks[t].npreds)
	return xi_vfail(&v, "successor pred index out of range");
      pidx = (uint64_t)v.blocks[t].first_pred + b->succ_pred[j];
      if (pidx >= xi->npreds || v.preds[pidx] != i)
	return xi_vfail(&v, "CFG edge/pred mismatch");
    }
  }
  if (xi->entry >= n) return xi_vfail(&v, "entry out of range");
  if (v.blocks[xi->entry].npreds != 0)
    return xi_vfail(&v, "entry block has predecessors");
  for (i = 0; i < n; i++) {
    const XIBlock *b = &v.blocks[i];
    for (j = 0; j < b->npreds; j++) {
      uint32_t p = v.preds[b->first_pred + j];
      uint32_t e;
      int found = 0;
      if (p >= n) return xi_vfail(&v, "predecessor out of range");
      for (e = 0; e < v.blocks[p].nsucc; e++) {
	if (v.blocks[p].succ[e] == i) {
	  if (v.blocks[p].succ_pred[e] != j)
	    return xi_vfail(&v, "predecessor index mismatch");
	  found = 1;
	  break;
	}
      }
      if (!found) return xi_vfail(&v, "predecessor has no matching edge");
    }
  }

  /* Every payload instruction must be covered by exactly one block. */
  insn_seen = lj_mem_newvec(L, xi->ninsns ? xi->ninsns : 1, uint8_t);
  memset(insn_seen, 0, xi->ninsns ? xi->ninsns : 1);
  for (i = 0; i < n; i++) {
    const XIBlock *b = &v.blocks[i];
    for (j = 0; j < b->ninsns; j++) {
      uint32_t idx = b->first_insn + j;
      if (insn_seen[idx]) do { xi_vfail(&v, "duplicate instruction coverage"); goto done; } while (0);
      insn_seen[idx] = 1;
    }
  }
  for (i = 0; i < xi->ninsns; i++) {
    if (!insn_seen[i]) do { xi_vfail(&v, "uncovered instruction"); goto done; } while (0);
  }

  owner = lj_mem_newvec(L, ndefs ? ndefs : 1, int32_t);
  dkind = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  dop = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  da = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  db = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  dimm = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  dtype = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  local = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  param_seen = lj_mem_newvec(L, xi->numparams ? xi->numparams : 1, uint8_t);
  preq_calc = lj_mem_newvec(L, xi->numparams ? xi->numparams : 1, uint8_t);
  for (i = 0; i < ndefs; i++) {
    owner[i] = -1; dkind[i] = 0; dop[i] = 0;
    da[i] = XI_NODEF; db[i] = XI_NODEF; dimm[i] = XI_NODEF; dtype[i] = 0;
    local[i] = 0;
  }
  memset(param_seen, 0, xi->numparams ? xi->numparams : 1);
  memset(preq_calc, 0, xi->numparams ? xi->numparams : 1);

  /* PHIs and instruction definitions/uses. */
  for (i = 0; i < n; i++) {
    const XIBlock *b = &v.blocks[i];
    if (i == xi->entry && b->nphis != 0)
      do { xi_vfail(&v, "PHI in entry block"); goto done; } while (0);
    for (j = 0; j < b->nphis; j++) {
      const XIPhi *p = &v.phis[b->first_phi + j];
      uint32_t pj;
      if (p->def >= ndefs)
	do { xi_vfail(&v, "PHI def out of range"); goto done; } while (0);
      if (owner[p->def] != -1)
	do { xi_vfail(&v, "duplicate SSA def"); goto done; } while (0);
      owner[p->def] = (int32_t)i;
      dkind[p->def] = 1;
      dop[p->def] = 255; /* PHI marker */
      da[p->def] = p->arg_first;
      db[p->def] = p->nargs;
      if (p->slot >= xi->framesize)
	do { xi_vfail(&v, "PHI slot out of range"); goto done; } while (0);
      if (p->nargs != b->npreds)
	do { xi_vfail(&v, "PHI arity mismatch"); goto done; } while (0);
      if (b->nphis > xi->framesize)
	do { xi_vfail(&v, "too many PHIs in block"); goto done; } while (0);
      for (pj = 0; pj < j; pj++) {
	if (v.phis[b->first_phi + pj].slot == p->slot)
	  do { xi_vfail(&v, "duplicate PHI slot"); goto done; } while (0);
      }
      if ((uint64_t)p->arg_first + p->nargs > xi->nphiargs)
	do { xi_vfail(&v, "PHI args out of range"); goto done; } while (0);
    }
    for (j = 0; j < b->ninsns; j++) {
      const XIInsn *in = &v.insns[b->first_insn + j];
      uint32_t op = in->op;
      int isterm = (op == XI_OP_BR || op == XI_OP_BRTRUE ||
		    op == XI_OP_BRFALSE || op == XI_OP_RET0 ||
		    op == XI_OP_RET1 || op == XI_OP_RETN ||
		    op == XI_OP_BOUNDARY);
      int isstore = (op == XI_OP_TSETV || op == XI_OP_TSETS ||
		     op == XI_OP_TSETB);
      if (op >= XI_OP__MAX)
	do { xi_vfail(&v, "unknown XI opcode"); goto done; } while (0);
      if (op == XI_OP_BOUNDARY && xi->version != LXIR_VERSION_V7)
	do { xi_vfail(&v, "v7-only XI opcode"); goto done; } while (0);
      if ((op == XI_OP_LEN && xi->version != LXIR_VERSION_V6 &&
	   xi->version != LXIR_VERSION_V7) ||
	  (op == XI_OP_CAT && xi->version != LXIR_VERSION_V6))
	do { xi_vfail(&v, "v6-only XI opcode"); goto done; } while (0);
      if (xi->version == LXIR_VERSION_V6) {
	switch (op) {
	case XI_OP_TNEW: case XI_OP_TDUP:
	case XI_OP_TSETV: case XI_OP_TSETS: case XI_OP_TSETB:
	case XI_OP_SETUPVAL: case XI_OP_CALL:
	  do { xi_vfail(&v, "v6 out-of-contract effect opcode"); goto done; } while (0);
	default:
	  break;
	}
      } else if (xi->version == LXIR_VERSION_V7) {
	switch (op) {
	case XI_OP_TNEW: case XI_OP_TDUP:
	case XI_OP_TSETV: case XI_OP_TSETS: case XI_OP_TSETB:
	case XI_OP_SETUPVAL: case XI_OP_CALL: case XI_OP_CAT:
	  do { xi_vfail(&v, "v7 out-of-contract direct effect opcode"); goto done; } while (0);
	default:
	  break;
	}
      }
      if (in->srcpc >= xi->proto_sizebc)
	do { xi_vfail(&v, "source map pc out of range"); goto done; } while (0);
      if (j+1 == b->ninsns) {
	if (!isterm)
	  do { xi_vfail(&v, "block does not end in terminator"); goto done; } while (0);
      } else {
	if (isterm)
	  do { xi_vfail(&v, "terminator before block end"); goto done; } while (0);
      }
      if (op == XI_OP_BR) {
	if (b->nsucc != 1) do { xi_vfail(&v, "BR successor count"); goto done; } while (0);
	if (in->def != XI_NODEF) do { xi_vfail(&v, "BR has def"); goto done; } while (0);
      } else if (op == XI_OP_BRTRUE || op == XI_OP_BRFALSE) {
	if (b->nsucc != 2)
	  do { xi_vfail(&v, "conditional successor count"); goto done; } while (0);
	if (in->def != XI_NODEF) do { xi_vfail(&v, "branch has def"); goto done; } while (0);
	if (in->a >= ndefs)
	  do { xi_vfail(&v, "branch operand out of range"); goto done; } while (0);
      } else if (op == XI_OP_RET0) {
	if (b->nsucc != 0) do { xi_vfail(&v, "RET0 successor count"); goto done; } while (0);
	if (in->def != XI_NODEF) do { xi_vfail(&v, "RET0 has def"); goto done; } while (0);
      } else if (op == XI_OP_RET1) {
	if (b->nsucc != 0) do { xi_vfail(&v, "RET1 successor count"); goto done; } while (0);
	if (in->def != XI_NODEF) do { xi_vfail(&v, "RET1 has def"); goto done; } while (0);
	if (in->a >= ndefs)
	  do { xi_vfail(&v, "RET1 operand out of range"); goto done; } while (0);
      } else if (op == XI_OP_RETN) {
	if (b->nsucc != 0) do { xi_vfail(&v, "RETN successor count"); goto done; } while (0);
	if (in->def != XI_NODEF) do { xi_vfail(&v, "RETN has def"); goto done; } while (0);
	if (in->b != XI_NODEF) do { xi_vfail(&v, "bad RETN operand field"); goto done; } while (0);
	if (in->imm < 2 || in->imm > xi->framesize)
	  do { xi_vfail(&v, "bad RETN result count"); goto done; } while (0);
	if ((uint64_t)in->a + in->imm > xi->nopargs)
	  do { xi_vfail(&v, "RETN operands out of range"); goto done; } while (0);
	{
	  uint32_t ak;
	  for (ak = 0; ak < in->imm; ak++) {
	    if (v.opargs[in->a + ak] >= ndefs)
	      do { xi_vfail(&v, "RETN operand def out of range"); goto done; } while (0);
	  }
	}
      } else if (op == XI_OP_BOUNDARY) {
	BCIns bins;
	if (b->nsucc != 0)
	  do { xi_vfail(&v, "BOUNDARY successor count"); goto done; } while (0);
	if (in->def != XI_NODEF || in->a != XI_NODEF || in->b != XI_NODEF)
	  do { xi_vfail(&v, "BOUNDARY has unexpected operands"); goto done; } while (0);
	if (in->imm >= BC__MAX)
	  do { xi_vfail(&v, "BOUNDARY opcode out of range"); goto done; } while (0);
	bins = lj_xi_norm_bc(L, pt, in->srcpc);
	if (!xi_v_boundary_ok(&v, in, bins))
	  do { xi_vfail(&v, "bad BOUNDARY source opcode/operands"); goto done; } while (0);
      } else if (isstore) {
	if (in->def != XI_NODEF)
	  do { xi_vfail(&v, "table store has def"); goto done; } while (0);
	if (op == XI_OP_TSETV) {
	  if (in->a >= ndefs || in->b >= ndefs || in->imm >= ndefs)
	    do { xi_vfail(&v, "table store operand out of range"); goto done; } while (0);
	} else if (op == XI_OP_TSETS) {
	  if (in->a >= ndefs || in->b >= ndefs)
	    do { xi_vfail(&v, "table store operand out of range"); goto done; } while (0);
	  if (!xi_vstr(&v, in->imm))
	    do { xi_vfail(&v, "bad table store string key"); goto done; } while (0);
	} else { /* TSETB */
	  if (in->a >= ndefs || in->b >= ndefs)
	    do { xi_vfail(&v, "table store operand out of range"); goto done; } while (0);
	  if (in->imm > 0xffu)
	    do { xi_vfail(&v, "bad table store byte key"); goto done; } while (0);
	}
      } else if (op == XI_OP_SETUPVAL) {
	if (in->def != XI_NODEF)
	  do { xi_vfail(&v, "SETUPVAL has def"); goto done; } while (0);
	if (in->a >= ndefs)
	  do { xi_vfail(&v, "SETUPVAL value operand out of range"); goto done; } while (0);
	if (in->b != XI_NODEF)
	  do { xi_vfail(&v, "bad SETUPVAL operand field"); goto done; } while (0);
	if (in->imm >= v.pt->sizeuv)
	  do { xi_vfail(&v, "SETUPVAL upvalue index out of range"); goto done; } while (0);
      } else if (op == XI_OP_CALL) {
	uint32_t ak;
	if (in->a >= ndefs)
	  do { xi_vfail(&v, "CALL callee operand out of range"); goto done; } while (0);
	if (in->imm > xi->framesize)
	  do { xi_vfail(&v, "CALL argument count out of range"); goto done; } while (0);
	if (in->b > xi->nopargs ||
	    (uint64_t)in->b + in->imm > xi->nopargs)
	  do { xi_vfail(&v, "CALL arguments out of range"); goto done; } while (0);
	for (ak = 0; ak < in->imm; ak++) {
	  if (v.opargs[in->b + ak] >= ndefs)
	    do { xi_vfail(&v, "CALL argument def out of range"); goto done; } while (0);
	}
	if (in->def != XI_NODEF) {
	  if (in->def >= ndefs)
	    do { xi_vfail(&v, "CALL result def out of range"); goto done; } while (0);
	  if (owner[in->def] != -1)
	    do { xi_vfail(&v, "duplicate SSA def"); goto done; } while (0);
	  owner[in->def] = (int32_t)i;
	  dkind[in->def] = 2;
	  dop[in->def] = (uint8_t)op;
	  da[in->def] = in->a;
	  db[in->def] = in->b;
	  dimm[in->def] = in->imm;
	}
      } else {
	if (in->def == XI_NODEF || in->def >= ndefs)
	  do { xi_vfail(&v, "non-terminator def out of range"); goto done; } while (0);
	if (owner[in->def] != -1) do { xi_vfail(&v, "duplicate SSA def"); goto done; } while (0);
	owner[in->def] = (int32_t)i;
	dkind[in->def] = 2;
	dop[in->def] = (uint8_t)op;
	da[in->def] = in->a;
	db[in->def] = in->b;
	dimm[in->def] = in->imm;
	switch (op) {
	case XI_OP_PARAM:
	  if (i != xi->entry) do { xi_vfail(&v, "PARAM outside entry"); goto done; } while (0);
	  if (in->imm >= xi->numparams)
	    do { xi_vfail(&v, "PARAM slot out of range"); goto done; } while (0);
	  if (param_seen[in->imm]) do { xi_vfail(&v, "duplicate PARAM"); goto done; } while (0);
	  param_seen[in->imm] = 1;
	  break;
	case XI_OP_CONST:
	  if (in->imm >= xi->nconsts)
	    do { xi_vfail(&v, "CONST index out of range"); goto done; } while (0);
	  break;
	case XI_OP_MOV: case XI_OP_UNM: case XI_OP_NOT:
	  if (in->a >= ndefs) do { xi_vfail(&v, "operand out of range"); goto done; } while (0);
	  break;
	case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	case XI_OP_DIV: case XI_OP_MOD:
	case XI_OP_EQ: case XI_OP_NE: case XI_OP_LT:
	case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	  if (in->a >= ndefs || in->b >= ndefs)
	    do { xi_vfail(&v, "binary operand out of range"); goto done; } while (0);
	  break;
	case XI_OP_GETUPVAL:
	  if (in->imm >= v.pt->sizeuv)
	    do { xi_vfail(&v, "bad upvalue index"); goto done; } while (0);
	  if (in->a != XI_NODEF || in->b != XI_NODEF)
	    do { xi_vfail(&v, "bad GETUPVAL operands"); goto done; } while (0);
	  break;
	case XI_OP_TNEW:
	  if (in->imm > 0xffffu ||
	      XI_TNEW_ASIZE(in->imm) > LJ_MAX_ASIZE ||
	      XI_TNEW_HBITS(in->imm) > LJ_MAX_HBITS)
	    do { xi_vfail(&v, "bad TNEW size encoding"); goto done; } while (0);
	  break;
	case XI_OP_TDUP:
	  if (!xi_vtab(&v, in->imm))
	    do { xi_vfail(&v, "bad TDUP table constant index/tag"); goto done; } while (0);
	  break;
	case XI_OP_TGETV:
	  if (in->a >= ndefs || in->b >= ndefs)
	    do { xi_vfail(&v, "table read operand out of range"); goto done; } while (0);
	  break;
	case XI_OP_TGETS:
	  if (in->a >= ndefs)
	    do { xi_vfail(&v, "table read operand out of range"); goto done; } while (0);
	  if (!xi_vstr(&v, in->imm))
	    do { xi_vfail(&v, "bad table read string key"); goto done; } while (0);
	  break;
	case XI_OP_TGETB:
	  if (in->a >= ndefs)
	    do { xi_vfail(&v, "table read operand out of range"); goto done; } while (0);
	  if (in->imm > 0xffu)
	    do { xi_vfail(&v, "bad table read byte key"); goto done; } while (0);
	  break;
	case XI_OP_LEN:
	  if (in->a >= ndefs || in->b >= xi->framesize || in->imm != 0)
	    do { xi_vfail(&v, "LEN operand/register out of range"); goto done; } while (0);
	  if (in->a == in->def)
	    do { xi_vfail(&v, "LEN self-use operand"); goto done; } while (0);
	  break;
	case XI_OP_CAT: {
	  uint32_t ak;
	  if (in->a > xi->nopargs ||
	      (uint64_t)in->a + in->imm > xi->nopargs ||
	      in->imm < 2u || in->imm > xi->framesize ||
	      in->b >= xi->framesize ||
	      (uint64_t)in->b + in->imm > xi->framesize)
	    do { xi_vfail(&v, "CAT operand range invalid"); goto done; } while (0);
	  for (ak = 0; ak < in->imm; ak++) {
	    uint32_t ad = v.opargs[in->a + ak];
	    if (ad >= ndefs || ad == in->def)
	      do { xi_vfail(&v, "CAT operand def invalid/self-use"); goto done; } while (0);
	  }
	  break;
	  }
	default:
	  do { xi_vfail(&v, "unexpected non-terminator opcode"); goto done; } while (0);
	}
      }
    }
  }
  for (i = 0; i < xi->numparams; i++) {
    if (!param_seen[i]) do { xi_vfail(&v, "missing PARAM definition"); goto done; } while (0);
  }
  for (i = 0; i < ndefs; i++) {
    if (owner[i] == -1) do { xi_vfail(&v, "undefined SSA def"); goto done; } while (0);
  }
  for (i = 0; i < xi->nphis; i++) {
    const XIPhi *p = &v.phis[i];
    for (j = 0; j < p->nargs; j++) {
      uint32_t d = v.phiargs[p->arg_first + j];
      if (d >= ndefs) do { xi_vfail(&v, "PHI arg out of range"); goto done; } while (0);
    }
  }
  /* Recompute/validate def -> slot metadata against bytecode. */
  {
    const XIDefSlot *ds = xi_defslots(xi);
    for (i = 0; i < xi->nphis; i++) {
      const XIPhi *p = &v.phis[i];
      if (p->def >= ndefs || ds[p->def].slot != p->slot ||
	  ds[p->def].nslots != 1)
	do { xi_vfail(&v, "bad PHI def slot metadata"); goto done; } while (0);
    }
    for (i = 0; i < n; i++) {
      const XIBlock *bl = &v.blocks[i];
      for (j = 0; j < bl->ninsns; j++) {
	const XIInsn *in = &v.insns[bl->first_insn + j];
	uint32_t eslot, en, d;
	const char *msg = NULL;
	if (in->def == XI_NODEF) continue;
	if (in->def >= ndefs)
	  do { xi_vfail(&v, "def out of range in slot metadata"); goto done; } while (0);
	if (!xi_v_expected_defslot(&v, in, &eslot, &en, &msg))
	  do { xi_vfail(&v, msg ? msg : "bad def slot metadata"); goto done; } while (0);
	d = in->def;
	if (ds[d].slot != eslot || ds[d].nslots != en)
	  do { xi_vfail(&v, "def slot metadata mismatch"); goto done; } while (0);
      }
    }
    /* LEN/CAT operands must be materialized at their exact bytecode source
    ** register slots before the guard/fast path is entered. */
    for (i = 0; i < n; i++) {
      const XIBlock *bl = &v.blocks[i];
      for (j = 0; j < bl->ninsns; j++) {
	const XIInsn *in = &v.insns[bl->first_insn + j];
	if (in->op == XI_OP_LEN) {
	  const XIDefSlot *src;
	  if (in->a >= ndefs ||
	      (src = &ds[in->a])->nslots == 0 || src->slot >= xi->framesize ||
	      src->nslots > xi->framesize - src->slot ||
	      in->b < src->slot ||
	      (uint64_t)in->b >= (uint64_t)src->slot + src->nslots)
	    do { xi_vfail(&v, "LEN source def slot coverage"); goto done; } while (0);
	} else if (in->op == XI_OP_CAT) {
	  uint32_t ak;
	  for (ak = 0; ak < in->imm; ak++) {
	    uint32_t ad = v.opargs[in->a + ak];
	    const XIDefSlot *src;
	    uint32_t reg = in->b + ak;
	    if (ad >= ndefs ||
		(src = &ds[ad])->nslots == 0 || src->slot >= xi->framesize ||
		src->nslots > xi->framesize - src->slot ||
		reg < src->slot ||
		(uint64_t)reg >= (uint64_t)src->slot + src->nslots)
	      do { xi_vfail(&v, "CAT operand def slot coverage"); goto done; } while (0);
	  }
	}
      }
    }
  }
  /* Dominators and dominance/use checks. */
  if (!xi_v_compute_idom(&v, &idom)) goto done;
  /* Independently recompute/validate natural loop metadata from CFG+bytecode. */
  {
    XIVec loops;
    char looperr[128];
    int lok;
    xivec_init(&loops, sizeof(XILoop));
    looperr[0] = '\0';
    lok = xi_compute_loops(L, pt, xi, idom, &loops, looperr, sizeof(looperr));
    if (!lok) {
      xi_vfail(&v, looperr[0] ? looperr : "bad loop metadata");
      xivec_free(L, &loops);
      goto done;
    }
    if (loops.n != xi->nloops) {
      xi_vfail(&v, "bad loop metadata count");
      xivec_free(L, &loops);
      goto done;
    }
    for (i = 0; i < loops.n; i++) {
      const XILoop *a = &((const XILoop *)loops.p)[i];
      const XILoop *b = &xi_loops(xi)[i];
      if (a->header != b->header || a->latch != b->latch ||
	  a->loop_pc != b->loop_pc || a->entry_pc != b->entry_pc ||
	  a->flags != b->flags) {
	xi_vfail(&v, "bad loop metadata");
	xivec_free(L, &loops);
	goto done;
      }
    }
    xivec_free(L, &loops);
  }
  words = (n + 63) / 64;
  dom = lj_mem_newvec(L, (size_t)n * words, uint64_t);
  memset(dom, 0, (size_t)n * words * sizeof(uint64_t));
  for (i = 0; i < n; i++) {
    uint32_t x = i, guard = 0;
    for (;;) {
      dom[(size_t)i*words + x/64] |= (uint64_t)1 << (x%64);
      if (x == idom[x]) break;
      x = idom[x];
      if (++guard > n) do { xi_vfail(&v, "dominator cycle"); goto done; } while (0);
    }
  }
#define XI_DOM(a, b) (((dom[(size_t)(b)*words + (a)/64] >> ((a)%64)) & 1) != 0)
  for (i = 0; i < n; i++) {
    const XIBlock *b = &v.blocks[i];
    for (j = 0; j < b->nphis; j++) {
      const XIPhi *p = &v.phis[b->first_phi + j];
      uint32_t ai;
      for (ai = 0; ai < p->nargs; ai++) {
	uint32_t d = v.phiargs[p->arg_first + ai];
	uint32_t pred = v.preds[b->first_pred + ai];
	uint32_t ob = (uint32_t)owner[d];
	if (!XI_DOM(ob, pred))
	  do { xi_vfail(&v, "PHI arg def does not dominate predecessor"); goto done; } while (0);
      }
    }
    for (j = 0; j < b->ninsns; j++) {
      const XIInsn *in = &v.insns[b->first_insn + j];
      uint32_t op = in->op;
      if (op == XI_OP_CALL) {
        uint32_t ak;
        if (!XI_DOM((uint32_t)owner[in->a], i))
          do { xi_vfail(&v, "CALL callee def does not dominate use"); goto done; } while (0);
        for (ak = 0; ak < in->imm; ak++) {
          uint32_t ad = v.opargs[in->b + ak];
          if (!XI_DOM((uint32_t)owner[ad], i))
            do { xi_vfail(&v, "CALL argument def does not dominate use"); goto done; } while (0);
        }
        continue;
      } else if (op == XI_OP_RETN) {
        uint32_t ak;
        for (ak = 0; ak < in->imm; ak++) {
          uint32_t ad = v.opargs[in->a + ak];
          if (!XI_DOM((uint32_t)owner[ad], i))
            do { xi_vfail(&v, "RETN operand def does not dominate use"); goto done; } while (0);
        }
        continue;
      } else if (op == XI_OP_CAT) {
	uint32_t ak;
	for (ak = 0; ak < in->imm; ak++) {
	  uint32_t ad = v.opargs[in->a + ak];
	  if (!XI_DOM((uint32_t)owner[ad], i))
	    do { xi_vfail(&v, "CAT operand def does not dominate use"); goto done; } while (0);
	}
	continue;
      }
      uint32_t uses[3]; uint32_t nu = 0, k;
      if (op == XI_OP_MOV || op == XI_OP_UNM || op == XI_OP_NOT ||
	  op == XI_OP_BRTRUE || op == XI_OP_BRFALSE ||
	  op == XI_OP_RET1 || op == XI_OP_LEN) {
	uses[nu++] = in->a;
      } else if (op >= XI_OP_ADD && op <= XI_OP_GE) {
	uses[nu++] = in->a; uses[nu++] = in->b;
      } else if (op == XI_OP_TGETV) {
	uses[nu++] = in->a; uses[nu++] = in->b;
      } else if (op == XI_OP_TGETS || op == XI_OP_TGETB) {
	uses[nu++] = in->a;
      } else if (op == XI_OP_TSETV) {
	uses[nu++] = in->a; uses[nu++] = in->b; uses[nu++] = in->imm;
      } else if (op == XI_OP_TSETS || op == XI_OP_TSETB) {
	uses[nu++] = in->a; uses[nu++] = in->b;
      } else if (op == XI_OP_SETUPVAL) {
	uses[nu++] = in->a;
      }
      for (k = 0; k < nu; k++) {
	uint32_t d = uses[k];
	uint32_t ob = (uint32_t)owner[d];
	if (!XI_DOM(ob, i))
	  do { xi_vfail(&v, "operand def does not dominate use"); goto done; } while (0);
      }
    }
  }
#undef XI_DOM

  /* Build dependency graph for MOV/PHI value propagation. */
  depcount = 0;
  for (i = 0; i < ndefs; i++) {
    if (dkind[i] == 2 && dop[i] == XI_OP_MOV) depcount++;
    if (dkind[i] == 1) depcount += db[i];
  }
  dephead = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  depuser = lj_mem_newvec(L, depcount ? (uint32_t)depcount : 1, uint32_t);
  depnext = lj_mem_newvec(L, depcount ? (uint32_t)depcount : 1, uint32_t);
  for (i = 0; i < (ndefs ? ndefs : 1); i++) dephead[i] = XI_NODEF;
  depcur = 0;
  for (i = 0; i < ndefs; i++) {
    if (dkind[i] == 2 && dop[i] == XI_OP_MOV) {
      uint32_t src = da[i];
      depuser[depcur] = i;
      depnext[depcur] = dephead[src];
      dephead[src] = (uint32_t)depcur++;
    } else if (dkind[i] == 1) {
      for (j = 0; j < db[i]; j++) {
	uint32_t src = v.phiargs[da[i] + j];
	if (src >= ndefs)
	  do { xi_vfail(&v, "PHI arg def out of range"); goto done; } while (0);
	depuser[depcur] = i;
	depnext[depcur] = dephead[src];
	dephead[src] = (uint32_t)depcur++;
      }
    }
  }

  /* Entry parameter guard metadata must match an exact derived requirement
  ** table. S2 verification accepts either the exact S2 derivation (used for
  ** S2-compiled sidecars) or the exact legacy derivation (stored in legacy v4
  ** sidecars before runtime-only S2 opt-in), since S2 relaxes ordered-
  ** comparison parameter requirements to allow string operands. Static type
  ** analysis below always uses preq_calc from the exact S2 derivation, and
  ** runtime per-op guards remain fail-closed. Any other stored preq is
  ** rejected as malformed metadata.
  */
  {
    char reqerr[128];
    int matched = 1;
    if (!xi_compute_param_reqs(L, xi, preq_calc, reqerr, sizeof(reqerr), s2))
      do { xi_vfail(&v, reqerr[0] ? reqerr : "parameter guard analysis failed"); goto done; } while (0);
    for (i = 0; i < xi->numparams; i++) {
      if (preq_calc[i] == (XI_PREQ_NUM|XI_PREQ_TAB))
	do { xi_vfail(&v, "conflicting parameter requirements"); goto done; } while (0);
      if (preq_calc[i] != xi_paramreq(xi)[i]) matched = 0;
    }
    if (!matched && s2) {
      uint32_t np = xi->numparams ? xi->numparams : 1u;
      uint8_t *preq_legacy = lj_mem_newvec(L, np, uint8_t);
      memset(preq_legacy, 0, np);
      reqerr[0] = '\0';
      if (xi_compute_param_reqs(L, xi, preq_legacy, reqerr, sizeof(reqerr), 0)) {
	matched = 1;
	for (i = 0; i < xi->numparams; i++) {
	  if (preq_legacy[i] != xi_paramreq(xi)[i]) {
	    matched = 0;
	    break;
	  }
	}
      }
      lj_mem_freevec(G(L), preq_legacy, np, uint8_t);
    }
    if (!matched)
      do { xi_vfail(&v, "bad parameter guard metadata"); goto done; } while (0);
  }

  /* Local table provenance (must be TNEW/TDUP, propagated through MOV and
  ** PHI where all incoming defs are local). Greatest fixed point by
  ** propagating non-local defs to dependent MOV/PHI defs. M6 additionally
  ** admits a raw table parameter as a store/read base only for a single-loop
  ** prototype; its transient flag keeps the M2 runtime on the safe original
  ** fallback path instead of restarting after an observable parameter write.
  */
  for (i = 0; i < ndefs; i++) {
    if (dkind[i] == 2 && (dop[i] == XI_OP_TNEW || dop[i] == XI_OP_TDUP ||
			  dop[i] == XI_OP_MOV))
      local[i] = 1;
    else if (dkind[i] == 2 && dop[i] == XI_OP_PARAM &&
		     dimm[i] < xi->numparams &&
		     (preq_calc[dimm[i]] & XI_PREQ_TAB) != 0 &&
		     (xi->nloops == 1 ||
		      (xi->flags & (XI_F_M11_ENTRY|XI_F_M11_VERIFIED|
				    XI_F_M11S2_ENTRY|XI_F_M11S2_VERIFIED|
				    XI_F_M12S1_ENTRY|XI_F_M12S1_VERIFIED)) != 0))
      local[i] = 1;
    else if (dkind[i] == 1)
      local[i] = 1;
    else
      local[i] = 0;
  }
  lqueue = lj_mem_newvec(L, ndefs ? ndefs : 1, uint32_t);
  {
    uint32_t lh = 0, lt = 0;
    for (i = 0; i < ndefs; i++) {
      if (!local[i]) lqueue[lt++] = i;
    }
    while (lh < lt) {
      uint32_t d = lqueue[lh++];
      uint32_t e;
      for (e = dephead[d]; e != XI_NODEF; e = depnext[e]) {
	uint32_t u = depuser[e];
	if (local[u]) {
	  local[u] = 0;
	  lqueue[lt++] = u;
	}
      }
    }
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &v.blocks[i];
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &v.insns[bl->first_insn + j];
      if (in->op == XI_OP_TSETV || in->op == XI_OP_TSETS ||
	  in->op == XI_OP_TSETB) {
	if (!local[in->a])
	  do { xi_vfail(&v, "table store base is not a local table"); goto done; } while (0);
      }
    }
  }

  /* Abstract type inference over SSA defs (worklist). */
  workq = lj_mem_newvec(L, ndefs + 8, uint32_t);
  inwork = lj_mem_newvec(L, ndefs ? ndefs : 1, uint8_t);
  memset(inwork, 0, ndefs ? ndefs : 1);
  {
    uint32_t qcap = ndefs + 8;
    uint32_t qh = 0, qt = 0, qn = 0;
#define XI_ENQ(x) do { \
    uint32_t ex_ = (x); \
    if (!inwork[ex_]) { \
      inwork[ex_] = 1; \
      workq[qt++] = ex_; \
      if (qt == qcap) qt = 0; \
      qn++; \
    } \
  } while (0)
    for (i = 0; i < ndefs; i++) XI_ENQ(i);
    while (qn) {
      uint32_t d = workq[qh++];
      uint8_t nt = 0;
      uint8_t old = dtype[d];
      if (qh == qcap) qh = 0;
      qn--;
      inwork[d] = 0;
      if (dkind[d] == 1) {
	uint32_t ai;
	for (ai = 0; ai < db[d]; ai++)
	  nt |= dtype[v.phiargs[da[d] + ai]];
      } else {
	switch (dop[d]) {
	case XI_OP_PARAM: {
	  uint8_t r = preq_calc[dimm[d]];
	  nt = (r & XI_PREQ_NUM) ? XI_T_NUM :
	       (r & XI_PREQ_TAB) ? XI_T_TAB : XI_T_ANY;
	  break;
	  }
	case XI_OP_CONST: {
	  uint8_t tag = v.consts[dimm[d]].tag;
	  nt = (tag == XI_C_NUM) ? XI_T_NUM :
	       (tag == XI_C_NIL) ? XI_T_NIL :
	       (tag == XI_C_STR) ? XI_T_STR : XI_T_BOOL;
	  break;
	  }
	case XI_OP_MOV: nt = dtype[da[d]]; break;
	case XI_OP_TNEW: case XI_OP_TDUP: nt = XI_T_TAB; break;
	case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
	case XI_OP_GETUPVAL: case XI_OP_CALL:
	  nt = XI_T_ANY; break;
	case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	case XI_OP_DIV: case XI_OP_MOD: case XI_OP_UNM:
	case XI_OP_LEN:
	  nt = XI_T_NUM; break;
	case XI_OP_CAT:
	  nt = XI_T_STR; break;
	case XI_OP_EQ: case XI_OP_NE: case XI_OP_LT:
	case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	case XI_OP_NOT:
	  nt = XI_T_BOOL; break;
	default: nt = 0; break;
	}
      }
      nt |= old;
      if (nt != old) {
	uint32_t e;
	dtype[d] = nt;
	for (e = dephead[d]; e != XI_NODEF; e = depnext[e])
	  XI_ENQ(depuser[e]);
      }
    }
#undef XI_ENQ
  }
  for (i = 0; i < ndefs; i++) {
    if (dtype[i] == 0 || (dtype[i] & ~XI_T_ANY) != 0)
      do { xi_vfail(&v, "untyped or invalid SSA value"); goto done; } while (0);
  }
  /* Check types of every instruction and def. */
  {
    uint32_t b;
    for (b = 0; b < n; b++) {
      const XIBlock *bl = &v.blocks[b];
      for (j = 0; j < bl->ninsns; j++) {
	const XIInsn *in = &v.insns[bl->first_insn + j];
	uint32_t op = in->op;
	if (op == XI_OP_PARAM) {
	  uint8_t r = preq_calc[in->imm];
	  uint8_t want = (r & XI_PREQ_NUM) ? XI_T_NUM :
			 (r & XI_PREQ_TAB) ? XI_T_TAB : XI_T_ANY;
	  if (dtype[in->def] != want)
	    do { xi_vfail(&v, "bad PARAM type"); goto done; } while (0);
	} else if (op == XI_OP_CONST) {
	  uint8_t tag = v.consts[in->imm].tag;
	  uint8_t want = (tag == XI_C_NUM) ? XI_T_NUM :
			 (tag == XI_C_NIL) ? XI_T_NIL :
			 (tag == XI_C_STR) ? XI_T_STR : XI_T_BOOL;
	  if (dtype[in->def] != want)
	    do { xi_vfail(&v, "bad CONST type"); goto done; } while (0);
	} else if (op == XI_OP_MOV) {
	  if (dtype[in->def] != dtype[in->a])
	    do { xi_vfail(&v, "bad MOV type"); goto done; } while (0);
	} else if (op == XI_OP_TNEW || op == XI_OP_TDUP) {
	  if (dtype[in->def] != XI_T_TAB)
	    do { xi_vfail(&v, "bad table allocation type"); goto done; } while (0);
	} else if (op == XI_OP_TGETV || op == XI_OP_TGETS ||
			   op == XI_OP_TGETB) {
	  if ((dtype[in->a] & XI_T_TAB) == 0)
	    do { xi_vfail(&v, "bad table read base type"); goto done; } while (0);
	  if (dtype[in->def] != XI_T_ANY)
	    do { xi_vfail(&v, "bad table read type"); goto done; } while (0);
	} else if (op == XI_OP_TSETV || op == XI_OP_TSETS ||
			   op == XI_OP_TSETB) {
	  if ((dtype[in->a] & XI_T_TAB) == 0)
	    do { xi_vfail(&v, "bad table store base type"); goto done; } while (0);
	} else if (op == XI_OP_SETUPVAL) {
	  if (dtype[in->a] == 0)
	    do { xi_vfail(&v, "bad SETUPVAL value type"); goto done; } while (0);
	} else if (op == XI_OP_GETUPVAL ||
		   (op == XI_OP_CALL && in->def != XI_NODEF)) {
	  if (dtype[in->def] != XI_T_ANY)
	    do { xi_vfail(&v, "bad upvalue/call result type"); goto done; } while (0);
	} else if (op == XI_OP_ADD || op == XI_OP_SUB || op == XI_OP_MUL ||
		   op == XI_OP_DIV || op == XI_OP_MOD) {
	  if ((dtype[in->a] & XI_T_NUM) == 0 ||
	      (dtype[in->b] & XI_T_NUM) == 0 ||
	      dtype[in->def] != XI_T_NUM)
	    do { xi_vfail(&v, "bad arithmetic operand type"); goto done; } while (0);
	} else if (op == XI_OP_UNM) {
	  if ((dtype[in->a] & XI_T_NUM) == 0 ||
	      dtype[in->def] != XI_T_NUM)
	    do { xi_vfail(&v, "bad UNM operand type"); goto done; } while (0);
	} else if (op == XI_OP_LEN) {
	  if (dtype[in->a] == 0 || dtype[in->a] == XI_T_OTH ||
	      dtype[in->def] != XI_T_NUM)
	    do { xi_vfail(&v, "bad LEN operand/result type"); goto done; } while (0);
	} else if (op == XI_OP_CAT) {
	  uint32_t ak;
	  if (dtype[in->def] != XI_T_STR)
	    do { xi_vfail(&v, "bad CAT result type"); goto done; } while (0);
	  for (ak = 0; ak < in->imm; ak++) {
	    uint32_t ad = v.opargs[in->a + ak];
	    uint8_t t = ad < ndefs ? dtype[ad] : 0;
	    if (t == 0 || (t & (XI_T_NUM|XI_T_STR)) == 0)
	      do { xi_vfail(&v, "bad CAT operand type"); goto done; } while (0);
	  }
	} else if (op == XI_OP_LT || op == XI_OP_LE ||
		   op == XI_OP_GT || op == XI_OP_GE) {
	  if (s2) {
	    if ((dtype[in->a] & (XI_T_NUM|XI_T_STR)) == 0 ||
		(dtype[in->b] & (XI_T_NUM|XI_T_STR)) == 0 ||
		dtype[in->def] != XI_T_BOOL)
	      do { xi_vfail(&v, "bad ordered comparison type"); goto done; } while (0);
	  } else if ((dtype[in->a] & XI_T_NUM) == 0 ||
	      (dtype[in->b] & XI_T_NUM) == 0 ||
	      dtype[in->def] != XI_T_BOOL)
	    do { xi_vfail(&v, "bad ordered comparison type"); goto done; } while (0);
	} else if (op == XI_OP_EQ || op == XI_OP_NE) {
	  if (dtype[in->def] != XI_T_BOOL)
	    do { xi_vfail(&v, "bad equality comparison type"); goto done; } while (0);
	} else if (op == XI_OP_NOT) {
	  if (dtype[in->def] != XI_T_BOOL)
	    do { xi_vfail(&v, "bad NOT operand type"); goto done; } while (0);
	}
      }
    }
  }
  /* Transient flags are never serialized: lj_xi_ser.c verifies with flags
  ** cleared, then recomputes them via lj_xi_update_flags(). Nonzero flags
  ** must exactly match freshly derived eligibility and parameter-store bit;
  ** M11 runtime/verifier-only bits are ignored by this legacy eligibility
  ** comparison and are never serialized. */
  {
    uint32_t flags = xi->flags & ~(XI_F_M11_ENTRY | XI_F_M11_VERIFIED |
				   XI_F_M11S2_ENTRY | XI_F_M11S2_VERIFIED |
				   XI_F_M12S1_ENTRY | XI_F_M12S1_VERIFIED |
				   XI_F_M12S2_ENTRY | XI_F_M12S2_VERIFIED |
					   XI_F_M13S1_ENTRY | XI_F_M13S1_VERIFIED);
    if (flags != 0 && flags != xi_expected_flags(L, pt, xi))
      do { xi_vfail(&v, "bad JIT eligibility flag"); goto done; } while (0);
  }
  ok = 1;
done:
  if (owner) lj_mem_freevec(G(L), owner, ndefs ? ndefs : 1, int32_t);
  if (dkind) lj_mem_freevec(G(L), dkind, ndefs ? ndefs : 1, uint8_t);
  if (dop) lj_mem_freevec(G(L), dop, ndefs ? ndefs : 1, uint8_t);
  if (da) lj_mem_freevec(G(L), da, ndefs ? ndefs : 1, uint32_t);
  if (db) lj_mem_freevec(G(L), db, ndefs ? ndefs : 1, uint32_t);
  if (dimm) lj_mem_freevec(G(L), dimm, ndefs ? ndefs : 1, uint32_t);
  if (dtype) lj_mem_freevec(G(L), dtype, ndefs ? ndefs : 1, uint8_t);
  if (local) lj_mem_freevec(G(L), local, ndefs ? ndefs : 1, uint8_t);
  if (param_seen) lj_mem_freevec(G(L), param_seen, xi->numparams ? xi->numparams : 1, uint8_t);
  if (preq_calc) lj_mem_freevec(G(L), preq_calc, xi->numparams ? xi->numparams : 1, uint8_t);
  if (idom) lj_mem_freevec(G(L), idom, n, uint32_t);
  if (dom) lj_mem_freevec(G(L), dom, (size_t)n * words, uint64_t);
  if (dephead) lj_mem_freevec(G(L), dephead, ndefs ? ndefs : 1, uint32_t);
  if (depuser) lj_mem_freevec(G(L), depuser, depcount ? (uint32_t)depcount : 1, uint32_t);
  if (depnext) lj_mem_freevec(G(L), depnext, depcount ? (uint32_t)depcount : 1, uint32_t);
  if (workq) lj_mem_freevec(G(L), workq, ndefs + 8, uint32_t);
  if (inwork) lj_mem_freevec(G(L), inwork, ndefs ? ndefs : 1, uint8_t);
  if (lqueue) lj_mem_freevec(G(L), lqueue, ndefs ? ndefs : 1, uint32_t);
  if (insn_seen) lj_mem_freevec(G(L), insn_seen, xi->ninsns ? xi->ninsns : 1, uint8_t);
  return ok;
}

/* -- M11-S1 / M11-S2 verifier-derived whole-function metadata ---------- */

/* Derive conservative per-op guard/effect/commit/resume metadata from an
** already verified v4 LXIR and prove every admitted opcode's exact source-PC
** resume mapping and effect boundary. Legacy M11-S1 (s2 == 0) rejects
** allocations/calls/upvalues/string-key ops and string constants. M11-S2
** (s2 != 0) admits the bounded generalized subset over the same v4 opcodes:
** string constants, primitive/string equality, ordered string comparisons,
** raw string-key table reads/existing-slot stores, dynamic primitive/string
** keys and read-only upvalue reads. No allocation/GC/metamethod/error op is
** admitted by either mode.
*/
static int xi_m11_derive_str_ok(GCproto *pt, uint32_t idx)
{
  if (!pt || idx >= (uint32_t)pt->sizekgc) return 0;
  return xi_kgc(pt, idx)->gch.gct == ~LJ_TSTR;
}

static int xi_m11_derive_impl(lua_State *L, GCproto *pt, const LXIR *xi,
			      XIM11Meta *meta, char *err, size_t errsz, int s2)
{
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIConst *consts;
  const uint32_t *opargs;
  XIM11OpMeta *ops;
  uint32_t i, s, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  if (err && errsz) err[0] = '\0';
  if (!pt || !xi || !meta) {
    xierr(err, errsz, "M11 metadata arguments invalid");
    return 0;
  }
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR)) {
    xierr(err, errsz, "M11 requires verified v4 LXIR");
    return 0;
  }
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP)) {
    xierr(err, errsz, "M11 prototype has unsupported flags");
    return 0;
  }
  if (xi->ndefs > XI_M11_MAX_DEFS || xi->framesize > 255 ||
      xi->framesize < xi->numparams || xi->ninsns > LXIR_MAX_INSNS ||
      xi->proto_sizebc != (uint32_t)pt->sizebc) {
    xierr(err, errsz, "M11 frame/def limit or prototype mismatch");
    return 0;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  meta->magic = s2 ? XI_M11S2_META_MAGIC : XI_M11_META_MAGIC;
  meta->ninsns = xi->ninsns;
  meta->ndefs = xi->ndefs;
  meta->framesize = xi->framesize;
  meta->numparams = xi->numparams;
  meta->nblocks = xi->nblocks;
  meta->neffects = 0;
  meta->first_effect_commit_pc = XI_NO_EFFECT_PC;
  meta->live_mask[0] = meta->live_mask[1] = 0;
  meta->live_mask[2] = meta->live_mask[3] = 0;
  for (s = 0; s < xi->framesize && s < 256; s++)
    meta->live_mask[s >> 6] |= (uint64_t)1 << (s & 63);
  ops = xi_m11_ops(meta);
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t j;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn) {
      xierr(err, errsz, "M11 block instruction range invalid");
      return 0;
    }
    if (bl->nphis > XI_M11_MAX_PHIS) {
      xierr(err, errsz, "M11 block PHI count exceeds runtime limit");
      return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      XIM11OpMeta *om = &ops[bl->first_insn + j];
      BCOp bcop;
      uint16_t guards = 0;
      uint8_t fx = XI_M11_FX_NONE;
      uint32_t commit = XI_NO_EFFECT_PC;
      if (in->srcpc >= xi->proto_sizebc) {
	xierr(err, errsz, "M11 source pc out of range");
	return 0;
      }
      bcop = bc_op(lj_xi_norm_bc(L, pt, in->srcpc));
      switch (in->op) {
      case XI_OP_PARAM:
	if (in->def >= xi->ndefs || in->imm >= xi->numparams) goto bad_meta;
	break;
      case XI_OP_CONST:
	if (in->def >= xi->ndefs || in->imm >= xi->nconsts) goto bad_meta;
	if (consts[in->imm].tag == XI_C_STR) {
	  if (!s2) {
	    xierr(err, errsz, "M11 string constants unsupported");
	    return 0;
	  }
	  if (!xi_m11_derive_str_ok(pt, consts[in->imm].idx)) goto bad_meta;
	}
	break;
      case XI_OP_MOV:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_NOT:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_TGETV:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || bcop != BC_TGETV) goto bad_meta;
	guards = XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_KEY;
	if (s2) guards |= XI_M11_G_STRKEY;
	break;
      case XI_OP_TGETS:
	if (!s2) goto bad_unsupported;
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    !xi_m11_derive_str_ok(pt, in->imm) || bcop != BC_TGETS)
	  goto bad_meta;
	guards = XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_STR;
	break;
      case XI_OP_TGETB:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->imm > 0xffu || bcop != BC_TGETB) goto bad_meta;
	guards = XI_M11_G_TAB|XI_M11_G_META;
	break;
      case XI_OP_TSETV:
	if (in->a >= xi->ndefs || in->b >= xi->ndefs ||
	    in->imm >= xi->ndefs || bcop != BC_TSETV) goto bad_meta;
	guards = XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_KEY|XI_M11_G_EXIST;
	if (s2) guards |= XI_M11_G_STRKEY|XI_M11_G_SCALARVAL;
	fx = XI_M11_FX_TABLE_STORE;
	if (in->srcpc + 1 >= xi->proto_sizebc) {
	  xierr(err, errsz, "M11 table store has no legal commit pc");
	  return 0;
	}
	commit = in->srcpc + 1;
	break;
      case XI_OP_TSETS:
	if (!s2) goto bad_unsupported;
	if (in->a >= xi->ndefs || in->b >= xi->ndefs ||
	    !xi_m11_derive_str_ok(pt, in->imm) || bcop != BC_TSETS)
	  goto bad_meta;
	guards = XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_EXIST|
		 XI_M11_G_STR|XI_M11_G_SCALARVAL;
	fx = XI_M11_FX_TABLE_STORE;
	if (in->srcpc + 1 >= xi->proto_sizebc) {
	  xierr(err, errsz, "M11 table store has no legal commit pc");
	  return 0;
	}
	commit = in->srcpc + 1;
	break;
      case XI_OP_TSETB:
	if (in->a >= xi->ndefs || in->b >= xi->ndefs ||
	    in->imm > 0xffu || bcop != BC_TSETB) goto bad_meta;
	guards = XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_EXIST;
	if (s2) guards |= XI_M11_G_SCALARVAL;
	fx = XI_M11_FX_TABLE_STORE;
	if (in->srcpc + 1 >= xi->proto_sizebc) {
	  xierr(err, errsz, "M11 table store has no legal commit pc");
	  return 0;
	}
	commit = in->srcpc + 1;
	break;
      case XI_OP_GETUPVAL:
	if (!s2) goto bad_unsupported;
	if (in->def >= xi->ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->a != XI_NODEF || in->b != XI_NODEF || bcop != BC_UGET)
	  goto bad_meta;
	guards = XI_M11_G_UPVAL;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) goto bad_meta;
	guards = XI_M11_G_NUM;
	break;
      case XI_OP_UNM:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) goto bad_meta;
	guards = XI_M11_G_NUM;
	break;
      case XI_OP_EQ: case XI_OP_NE:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) goto bad_meta;
	guards = XI_M11_G_PRIM;
	break;
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) goto bad_meta;
	guards = XI_M11_G_NUM;
	if (s2) guards |= XI_M11_G_STRCMP;
	break;
      case XI_OP_BR:
	break;
      case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	if (in->a >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_RET0:
	if (bcop != BC_RET0) goto bad_ret;
	fx = XI_M11_FX_RETURN;
	break;
      case XI_OP_RET1:
	if (in->a >= xi->ndefs || bcop != BC_RET1) goto bad_ret;
	fx = XI_M11_FX_RETURN;
	break;
      case XI_OP_RETN: {
	uint32_t k;
	if (in->imm < 2 || in->imm > 256 || in->imm > xi->framesize ||
	    in->a > xi->nopargs ||
	    (uint64_t)in->a + in->imm > xi->nopargs) goto bad_ret;
	for (k = 0; k < in->imm; k++) {
	  if (opargs[in->a + k] >= xi->ndefs) goto bad_ret;
	}
	if (bcop != BC_RET) goto bad_ret;
	fx = XI_M11_FX_RETURN;
	break;
	}
      case XI_OP_TNEW: case XI_OP_TDUP:
      case XI_OP_SETUPVAL: case XI_OP_CALL:
	goto bad_unsupported;
      default:
	xierr(err, errsz, "M11 unknown opcode");
	return 0;
      }
      om->srcpc = in->srcpc;
      om->resume_pc = in->srcpc;
      om->commit_pc = commit;
      om->guard_mask = guards;
      om->effect_class = fx;
      om->op = (uint8_t)in->op;
      if (fx == XI_M11_FX_TABLE_STORE) {
	if (neffects == 0 || commit < first_commit) first_commit = commit;
	neffects++;
      }
      continue;
    bad_unsupported:
      xierr(err, errsz, "M11 unsupported opcode (allocation/call/upvalue/string)");
      return 0;
    bad_ret:
      xierr(err, errsz, "M11 return source-PC mapping invalid");
      return 0;
    bad_meta:
      xierr(err, errsz, "M11 operand metadata invalid");
      return 0;
    }
  }
  meta->neffects = neffects;
  meta->first_effect_commit_pc = first_commit;
  return 1;
}

int lj_xi_m11_derive(lua_State *L, GCproto *pt, const LXIR *xi,
		     XIM11Meta *meta, char *err, size_t errsz)
{
  return xi_m11_derive_impl(L, pt, xi, meta, err, errsz, 0);
}

int lj_xi_m11s2_derive(lua_State *L, GCproto *pt, const LXIR *xi,
		       XIM11Meta *meta, char *err, size_t errsz)
{
  return xi_m11_derive_impl(L, pt, xi, meta, err, errsz, 1);
}

/* -- M12-S1 verifier-derived whole-function metadata ------------------ */

static int xi_m12_derive_tab_ok(GCproto *pt, uint32_t idx)
{
  if (!pt || idx >= (uint32_t)pt->sizekgc) return 0;
  return xi_kgc(pt, idx)->gch.gct == ~LJ_TTAB;
}

static int xi_m12_derive_slot_ok(const LXIR *xi, uint32_t def, uint32_t slot)
{
  const XIDefSlot *ds;
  if (def >= xi->ndefs || def >= xi->ndefslots) return 0;
  ds = &xi_defslots(xi)[def];
  return ds->slot == slot && ds->nslots == 1;
}

static int xi_m12_derive_op_admitted(uint32_t op)
{
  switch (op) {
  case XI_OP_PARAM: case XI_OP_CONST:
  case XI_OP_MOV: case XI_OP_NOT: case XI_OP_UNM:
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD:
  case XI_OP_EQ: case XI_OP_NE:
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
  case XI_OP_BR: case XI_OP_BRTRUE: case XI_OP_BRFALSE:
  case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
  case XI_OP_TSETV: case XI_OP_TSETS: case XI_OP_TSETB:
  case XI_OP_TNEW: case XI_OP_TDUP:
  case XI_OP_GETUPVAL:
  case XI_OP_RET0: case XI_OP_RET1: case XI_OP_RETN:
    return 1;
  default:
    return 0;
  }
}

static uint16_t xi_m12_derive_guard(uint32_t op)
{
  switch (op) {
  case XI_OP_TGETV:
    return XI_M12_G_TAB|XI_M12_G_META|XI_M12_G_KEY|XI_M12_G_STRKEY;
  case XI_OP_TGETS:
    return XI_M12_G_TAB|XI_M12_G_META|XI_M12_G_STR;
  case XI_OP_TGETB:
    return XI_M12_G_TAB|XI_M12_G_META;
  case XI_OP_TSETV:
    return XI_M12_G_TAB|XI_M12_G_META|XI_M12_G_KEY|XI_M12_G_STRKEY|
	   XI_M12_G_STOREVAL|XI_M12_G_STORE_GATE;
  case XI_OP_TSETS:
    return XI_M12_G_TAB|XI_M12_G_META|XI_M12_G_STR|
	   XI_M12_G_STOREVAL|XI_M12_G_STORE_GATE;
  case XI_OP_TSETB:
    return XI_M12_G_TAB|XI_M12_G_META|
	   XI_M12_G_STOREVAL|XI_M12_G_STORE_GATE;
  case XI_OP_TNEW: case XI_OP_TDUP:
    return XI_M12_G_ALLOC_GATE;
  case XI_OP_GETUPVAL:
    return XI_M12_G_UPVAL;
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD:
  case XI_OP_UNM:
    return XI_M12_G_NUM;
  case XI_OP_EQ: case XI_OP_NE:
    return XI_M12_G_PRIM;
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
    return XI_M12_G_NUM|XI_M12_G_STRCMP;
  default:
    return 0;
  }
}

int lj_xi_m12s1_derive(lua_State *L, GCproto *pt, const LXIR *xi,
			 XIM12Meta *meta, char *err, size_t errsz)
{
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIConst *consts;
  const uint32_t *opargs;
  XIM12OpMeta *ops;
  uint32_t i, s, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  if (err && errsz) err[0] = '\0';
  if (!pt || !xi || !meta) {
    xierr(err, errsz, "M12 metadata arguments invalid");
    return 0;
  }
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR)) {
    xierr(err, errsz, "M12 requires verified v4 LXIR");
    return 0;
  }
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP)) {
    xierr(err, errsz, "M12 prototype has unsupported flags");
    return 0;
  }
  if (xi->ndefs > XI_M12_MAX_DEFS || xi->framesize > 255 ||
      xi->framesize < xi->numparams || xi->ninsns > LXIR_MAX_INSNS ||
      xi->proto_sizebc != (uint32_t)pt->sizebc) {
    xierr(err, errsz, "M12 frame/def limit or prototype mismatch");
    return 0;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  meta->magic = XI_M12_META_MAGIC;
  meta->ninsns = xi->ninsns;
  meta->ndefs = xi->ndefs;
  meta->framesize = xi->framesize;
  meta->numparams = xi->numparams;
  meta->nblocks = xi->nblocks;
  meta->neffects = 0;
  meta->first_effect_commit_pc = XI_NO_EFFECT_PC;
  meta->live_mask[0] = meta->live_mask[1] = 0;
  meta->live_mask[2] = meta->live_mask[3] = 0;
  for (s = 0; s < xi->framesize && s < 256; s++)
    meta->live_mask[s >> 6] |= (uint64_t)1 << (s & 63);
  ops = xi_m12_ops(meta);
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t j;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn) {
      xierr(err, errsz, "M12 block instruction range invalid");
      return 0;
    }
    if (bl->nphis > XI_M12_MAX_PHIS) {
      xierr(err, errsz, "M12 block PHI count exceeds runtime limit");
      return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      XIM12OpMeta *om = &ops[bl->first_insn + j];
      BCIns norm_ins;
      BCOp bcop_op;
      uint16_t guards;
      uint8_t fx = XI_M12_FX_NONE;
      uint32_t commit = XI_NO_EFFECT_PC;
      uint32_t resume;
      if (in->srcpc >= xi->proto_sizebc) {
	xierr(err, errsz, "M12 source pc out of range");
	return 0;
      }
      if (!xi_m12_derive_op_admitted(in->op)) {
	xierr(err, errsz, "M12 unsupported opcode (call/write/unknown)");
	return 0;
      }
      norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
      bcop_op = bc_op(norm_ins);
      guards = xi_m12_derive_guard(in->op);
      resume = in->srcpc;
      switch (in->op) {
      case XI_OP_PARAM:
	if (in->def >= xi->ndefs || in->imm >= xi->numparams) goto bad_meta;
	break;
      case XI_OP_CONST:
	if (in->def >= xi->ndefs || in->imm >= xi->nconsts) goto bad_meta;
	if (consts[in->imm].tag == XI_C_STR) {
	  if (!xi_m11_derive_str_ok(pt, consts[in->imm].idx)) goto bad_meta;
	} else if (consts[in->imm].tag != XI_C_NIL &&
		   consts[in->imm].tag != XI_C_FALSE &&
		   consts[in->imm].tag != XI_C_TRUE &&
		   consts[in->imm].tag != XI_C_NUM) {
	  goto bad_meta;
	}
	break;
      case XI_OP_MOV: case XI_OP_NOT:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_TGETV:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0 || bcop_op != BC_TGETV)
	  goto bad_meta;
	if (!xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	break;
      case XI_OP_TGETS:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TGETS ||
	    !xi_m11_derive_str_ok(pt, in->imm) ||
	    in->imm != bc_c(norm_ins)) goto bad_meta;
	if (!xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	break;
      case XI_OP_TGETB:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TGETB ||
	    in->imm > 0xffu || in->imm != bc_c(norm_ins)) goto bad_meta;
	if (!xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	break;
      case XI_OP_TSETV:
	if (in->def != XI_NODEF || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->imm >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TSETV) goto bad_meta;
	fx = XI_M12_FX_TABLE_STORE;
	if (in->srcpc + 1 >= xi->proto_sizebc) goto bad_commit;
	commit = in->srcpc + 1;
	break;
      case XI_OP_TSETS:
	if (in->def != XI_NODEF || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0 || bcop_op != BC_TSETS ||
	    !xi_m11_derive_str_ok(pt, in->imm) ||
	    in->imm != bc_c(norm_ins)) goto bad_meta;
	fx = XI_M12_FX_TABLE_STORE;
	if (in->srcpc + 1 >= xi->proto_sizebc) goto bad_commit;
	commit = in->srcpc + 1;
	break;
      case XI_OP_TSETB:
	if (in->def != XI_NODEF || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0 || bcop_op != BC_TSETB ||
	    in->imm > 0xffu || in->imm != bc_c(norm_ins)) goto bad_meta;
	fx = XI_M12_FX_TABLE_STORE;
	if (in->srcpc + 1 >= xi->proto_sizebc) goto bad_commit;
	commit = in->srcpc + 1;
	break;
      case XI_OP_TNEW:
	if (in->def >= xi->ndefs || in->a != XI_NODEF ||
	    in->b != XI_NODEF || in->srcpc == 0 || bcop_op != BC_TNEW ||
	    in->imm > 0xffffu || in->imm != bc_d(norm_ins) ||
	    XI_TNEW_ASIZE(in->imm) > LJ_MAX_ASIZE ||
	    XI_TNEW_HBITS(in->imm) > LJ_MAX_HBITS) goto bad_meta;
	if (!xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	fx = XI_M12_FX_ALLOC;
	if (in->srcpc + 1 >= xi->proto_sizebc) goto bad_commit;
	commit = in->srcpc + 1;
	break;
      case XI_OP_TDUP:
	if (in->def >= xi->ndefs || in->a != XI_NODEF ||
	    in->b != XI_NODEF || in->srcpc == 0 || bcop_op != BC_TDUP ||
	    !xi_m12_derive_tab_ok(pt, in->imm) ||
	    in->imm != bc_d(norm_ins)) goto bad_meta;
	if (!xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	fx = XI_M12_FX_ALLOC;
	if (in->srcpc + 1 >= xi->proto_sizebc) goto bad_commit;
	commit = in->srcpc + 1;
	break;
      case XI_OP_GETUPVAL:
	if (in->def >= xi->ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->a != XI_NODEF || in->b != XI_NODEF || bcop_op != BC_UGET)
	  goto bad_meta;
	break;
      case XI_OP_UNM:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
      case XI_OP_EQ: case XI_OP_NE:
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_BR:
	break;
      case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	if (in->a >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_RET0:
	if (bcop_op != BC_RET0 || in->srcpc == 0) goto bad_ret;
	fx = XI_M12_FX_RETURN;
	commit = in->srcpc;
	break;
      case XI_OP_RET1:
	if (in->a >= xi->ndefs || bcop_op != BC_RET1 ||
	    in->srcpc == 0) goto bad_ret;
	fx = XI_M12_FX_RETURN;
	commit = in->srcpc;
	break;
      case XI_OP_RETN: {
	uint32_t k;
	if (in->imm < 2 || in->imm > 256 || in->imm > xi->framesize ||
	    in->a > xi->nopargs ||
	    (uint64_t)in->a + in->imm > xi->nopargs ||
	    bcop_op != BC_RET || in->srcpc == 0) goto bad_ret;
	for (k = 0; k < in->imm; k++) {
	  if (opargs[in->a + k] >= xi->ndefs) goto bad_ret;
	}
	fx = XI_M12_FX_RETURN;
	commit = in->srcpc;
	break;
	}
      default:
	goto bad_meta;
      }
      om->srcpc = in->srcpc;
      om->resume_pc = resume;
      om->commit_pc = commit;
      om->guard_mask = guards;
      om->effect_class = fx;
      om->op = (uint8_t)in->op;
      if (fx == XI_M12_FX_ALLOC || fx == XI_M12_FX_TABLE_STORE) {
	if (neffects == 0 || commit < first_commit) first_commit = commit;
	neffects++;
      }
      continue;
    bad_commit:
      xierr(err, errsz, "M12 effect has no legal commit pc");
      return 0;
    bad_ret:
      xierr(err, errsz, "M12 return source-PC mapping invalid");
      return 0;
    bad_meta:
      xierr(err, errsz, "M12 operand/instruction metadata invalid");
      return 0;
    }
  }
  meta->neffects = neffects;
  meta->first_effect_commit_pc = first_commit;
  return 1;
}

/* -- M12-S2 v6 verifier-derived metadata ------------------------------ */

static int xi_m12s2_derive_op_admitted(uint32_t op)
{
  switch (op) {
  case XI_OP_PARAM: case XI_OP_CONST:
  case XI_OP_MOV: case XI_OP_NOT: case XI_OP_UNM:
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD:
  case XI_OP_EQ: case XI_OP_NE:
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
  case XI_OP_BR: case XI_OP_BRTRUE: case XI_OP_BRFALSE:
  case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
  case XI_OP_GETUPVAL:
  case XI_OP_LEN: case XI_OP_CAT:
  case XI_OP_RET0: case XI_OP_RET1: case XI_OP_RETN:
    return 1;
  default:
    return 0;
  }
}

static uint16_t xi_m12s2_derive_guard(uint32_t op)
{
  switch (op) {
  case XI_OP_TGETV:
    return XI_M12S2_G_TAB|XI_M12S2_G_META|XI_M12S2_G_KEY|XI_M12S2_G_STRKEY;
  case XI_OP_TGETS:
    return XI_M12S2_G_TAB|XI_M12S2_G_META|XI_M12S2_G_STR;
  case XI_OP_TGETB:
    return XI_M12S2_G_TAB|XI_M12S2_G_META;
  case XI_OP_GETUPVAL:
    return XI_M12S2_G_UPVAL;
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD:
  case XI_OP_UNM:
    return XI_M12S2_G_NUM;
  case XI_OP_EQ: case XI_OP_NE:
    return XI_M12S2_G_PRIM;
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
    return XI_M12S2_G_NUM|XI_M12S2_G_STRCMP;
  case XI_OP_LEN:
    return XI_M12S2_G_LEN;
  case XI_OP_CAT:
    return XI_M12S2_G_CAT;
  default:
    return 0;
  }
}

static int xi_m12s2_derive_covers(const LXIR *xi, uint32_t def, uint32_t reg)
{
  const XIDefSlot *ds;
  if (!xi || def >= xi->ndefs || def >= xi->ndefslots) return 0;
  ds = &xi_defslots(xi)[def];
  if (ds->nslots == 0 || ds->slot >= xi->framesize ||
      ds->nslots > xi->framesize - ds->slot)
    return 0;
  return reg >= ds->slot &&
	 (uint64_t)reg < (uint64_t)ds->slot + (uint64_t)ds->nslots;
}

int lj_xi_m12s2_derive(lua_State *L, GCproto *pt, const LXIR *xi,
		       XIM12S2Meta *meta, char *err, size_t errsz)
{
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIConst *consts;
  const uint32_t *opargs;
  XIM12S2OpMeta *ops;
  uint32_t i, s, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  if (err && errsz) err[0] = '\0';
  if (!L || !pt || !xi || !meta) {
    xierr(err, errsz, "M12-S2 metadata arguments invalid");
    return 0;
  }
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V6 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      (xi->flags & ~(XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) != 0) {
    xierr(err, errsz, "M12-S2 requires verified v6 LXIR");
    return 0;
  }
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP)) {
    xierr(err, errsz, "M12-S2 prototype has unsupported flags");
    return 0;
  }
  if (xi->ndefs > XI_M12S2_MAX_DEFS || xi->framesize > 255 ||
      xi->framesize < xi->numparams || xi->ninsns > LXIR_MAX_INSNS ||
      xi->proto_sizebc != (uint32_t)pt->sizebc ||
      xi->proto_sizekgc != (uint32_t)pt->sizekgc ||
      xi->numparams != (uint32_t)pt->numparams ||
      xi->framesize != (uint32_t)pt->framesize) {
    xierr(err, errsz, "M12-S2 frame/def limit or prototype mismatch");
    return 0;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  meta->magic = XI_M12S2_META_MAGIC;
  meta->ninsns = xi->ninsns;
  meta->ndefs = xi->ndefs;
  meta->framesize = xi->framesize;
  meta->numparams = xi->numparams;
  meta->nblocks = xi->nblocks;
  meta->neffects = 0;
  meta->first_effect_commit_pc = XI_NO_EFFECT_PC;
  meta->live_mask[0] = meta->live_mask[1] = 0;
  meta->live_mask[2] = meta->live_mask[3] = 0;
  for (s = 0; s < xi->framesize && s < 256; s++)
    meta->live_mask[s >> 6] |= (uint64_t)1 << (s & 63);
  ops = xi_m12s2_ops(meta);
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t j;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn) {
      xierr(err, errsz, "M12-S2 block instruction range invalid");
      return 0;
    }
    if (bl->nphis > XI_M12S2_MAX_PHIS) {
      xierr(err, errsz, "M12-S2 block PHI count exceeds runtime limit");
      return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      XIM12S2OpMeta *om = &ops[bl->first_insn + j];
      BCIns norm_ins;
      BCOp bcop_op;
      uint16_t guards;
      uint8_t fx = XI_M12S2_FX_NONE;
      uint32_t commit = XI_NO_EFFECT_PC;
      uint32_t resume;
      if (in->srcpc >= xi->proto_sizebc) {
	xierr(err, errsz, "M12-S2 source pc out of range");
	return 0;
      }
      if (!xi_m12s2_derive_op_admitted(in->op)) {
	xierr(err, errsz, "M12-S2 unsupported/effect opcode");
	return 0;
      }
      norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
      bcop_op = bc_op(norm_ins);
      guards = xi_m12s2_derive_guard(in->op);
      resume = in->srcpc;
      switch (in->op) {
      case XI_OP_PARAM:
	if (in->def >= xi->ndefs || in->imm >= xi->numparams ||
	    !xi_m12_derive_slot_ok(xi, in->def, in->imm))
	  goto bad_meta;
	break;
      case XI_OP_CONST:
	if (in->def >= xi->ndefs || in->imm >= xi->nconsts) goto bad_meta;
	if (consts[in->imm].tag == XI_C_STR) {
	  if (!xi_m11_derive_str_ok(pt, consts[in->imm].idx)) goto bad_meta;
	} else if (consts[in->imm].tag != XI_C_NIL &&
		   consts[in->imm].tag != XI_C_FALSE &&
		   consts[in->imm].tag != XI_C_TRUE &&
		   consts[in->imm].tag != XI_C_NUM) {
	  goto bad_meta;
	}
	break;
      case XI_OP_MOV: case XI_OP_NOT: case XI_OP_UNM:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_TGETV:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0 || bcop_op != BC_TGETV)
	  goto bad_meta;
	if (!xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	break;
      case XI_OP_TGETS:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TGETS ||
	    !xi_m11_derive_str_ok(pt, in->imm) ||
	    in->imm != bc_c(norm_ins)) goto bad_meta;
	if (!xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	break;
      case XI_OP_TGETB:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TGETB ||
	    in->imm > 0xffu || in->imm != bc_c(norm_ins)) goto bad_meta;
	if (!xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	break;
      case XI_OP_GETUPVAL:
	if (in->def >= xi->ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->a != XI_NODEF || in->b != XI_NODEF || bcop_op != BC_UGET ||
	    !xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
      case XI_OP_EQ: case XI_OP_NE:
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_BR:
	if (in->def != XI_NODEF) goto bad_meta;
	break;
      case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	if (in->def != XI_NODEF || in->a >= xi->ndefs) goto bad_meta;
	break;
      case XI_OP_LEN:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->framesize || in->imm != 0 ||
	    in->a == in->def || in->srcpc == 0 || bcop_op != BC_LEN ||
	    bc_d(norm_ins) != in->b || bc_a(norm_ins) >= xi->framesize ||
	    !xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)) ||
	    !xi_m12s2_derive_covers(xi, in->a, in->b))
	  goto bad_meta;
	break;
      case XI_OP_CAT: {
	uint32_t ak;
	uint32_t b = bc_b(norm_ins), c = bc_c(norm_ins);
	if (in->def >= xi->ndefs || in->a > xi->nopargs ||
	    (uint64_t)in->a + in->imm > xi->nopargs ||
	    in->imm < 2u || in->imm > xi->framesize ||
	    in->b >= xi->framesize ||
	    (uint64_t)in->b + in->imm > xi->framesize ||
	    in->srcpc == 0 || bcop_op != BC_CAT || b != in->b ||
	    c < in->b || (uint64_t)c - (uint64_t)in->b + 1u != in->imm ||
	    bc_a(norm_ins) >= xi->framesize ||
	    !xi_m12_derive_slot_ok(xi, in->def, bc_a(norm_ins)))
	  goto bad_meta;
	for (ak = 0; ak < in->imm; ak++) {
	  uint32_t ad = opargs[in->a + ak];
	  if (ad >= xi->ndefs || ad == in->def ||
	      !xi_m12s2_derive_covers(xi, ad, in->b + ak))
	    goto bad_meta;
	}
	fx = XI_M12S2_FX_CAT;
	if (in->srcpc + 1 >= xi->proto_sizebc) goto bad_commit;
	commit = in->srcpc + 1;
	break;
	}
      case XI_OP_RET0:
	if (in->def != XI_NODEF || bcop_op != BC_RET0 || in->srcpc == 0)
	  goto bad_ret;
	fx = XI_M12S2_FX_RETURN;
	commit = in->srcpc;
	break;
      case XI_OP_RET1:
	if (in->def != XI_NODEF || in->a >= xi->ndefs ||
	    bcop_op != BC_RET1 || in->srcpc == 0) goto bad_ret;
	fx = XI_M12S2_FX_RETURN;
	commit = in->srcpc;
	break;
      case XI_OP_RETN: {
	uint32_t ak;
	if (in->def != XI_NODEF || in->b != XI_NODEF ||
	    in->imm < 2 || in->imm > 256 || in->imm > xi->framesize ||
	    in->a > xi->nopargs ||
	    (uint64_t)in->a + in->imm > xi->nopargs ||
	    bcop_op != BC_RET || in->srcpc == 0) goto bad_ret;
	for (ak = 0; ak < in->imm; ak++) {
	  if (opargs[in->a + ak] >= xi->ndefs) goto bad_ret;
	}
	fx = XI_M12S2_FX_RETURN;
	commit = in->srcpc;
	break;
	}
      default:
	goto bad_meta;
      }
      om->srcpc = in->srcpc;
      om->resume_pc = resume;
      om->commit_pc = commit;
      om->guard_mask = guards;
      om->effect_class = fx;
      om->op = (uint8_t)in->op;
      if (fx == XI_M12S2_FX_CAT) {
	if (neffects == 0 || commit < first_commit) first_commit = commit;
	neffects++;
      }
      continue;
    bad_commit:
      xierr(err, errsz, "M12-S2 effect has no legal commit pc");
      return 0;
    bad_ret:
      xierr(err, errsz, "M12-S2 return source-PC mapping invalid");
      return 0;
    bad_meta:
      xierr(err, errsz, "M12-S2 operand/instruction metadata invalid");
      return 0;
    }
  }
  meta->neffects = neffects;
  meta->first_effect_commit_pc = first_commit;
  return 1;
}

/* -- M13-S1 v7 exact-PC prefix boundary metadata ------------------------- */

static int xi_m13s1_derive_pure_admitted(uint32_t op)
{
  switch (op) {
  case XI_OP_PARAM: case XI_OP_CONST:
  case XI_OP_MOV: case XI_OP_NOT: case XI_OP_UNM:
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD:
  case XI_OP_EQ: case XI_OP_NE:
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
  case XI_OP_BR: case XI_OP_BRTRUE: case XI_OP_BRFALSE:
  case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
  case XI_OP_GETUPVAL: case XI_OP_LEN:
    return 1;
  default:
    return 0;
  }
}

int lj_xi_m13s1_derive(lua_State *L, GCproto *pt, const LXIR *xi,
		       XIM13S1Meta *meta, char *err, size_t errsz)
{
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIConst *consts;
  XIM13S1OpMeta *ops;
  VerifyCtx vv;
  uint32_t i, s, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  if (err && errsz) err[0] = '\0';
  if (!L || !pt || !xi || !meta) {
    xierr(err, errsz, "M13-S1 metadata arguments invalid");
    return 0;
  }
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V7 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      (xi->flags & ~(XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) != 0) {
    xierr(err, errsz, "M13-S1 requires verified v7 LXIR");
    return 0;
  }
  if (pt->flags & (PROTO_CHILD|PROTO_FFI|PROTO_NOJIT|PROTO_ILOOP)) {
    xierr(err, errsz, "M13-S1 prototype has unsupported flags");
    return 0;
  }
  if (xi->ndefs > XI_M13S1_MAX_DEFS || xi->framesize > 255 ||
      xi->framesize < xi->numparams || xi->ninsns > LXIR_MAX_INSNS ||
      xi->proto_sizebc != (uint32_t)pt->sizebc ||
      xi->proto_sizekgc != (uint32_t)pt->sizekgc ||
      xi->numparams != (uint32_t)pt->numparams ||
      xi->framesize != (uint32_t)pt->framesize) {
    xierr(err, errsz, "M13-S1 frame/def limit or prototype mismatch");
    return 0;
  }
  memset(&vv, 0, sizeof(vv));
  vv.L = L; vv.pt = pt; vv.xi = xi;
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  consts = xi_consts(xi);
  meta->magic = XI_M13S1_META_MAGIC;
  meta->ninsns = xi->ninsns;
  meta->ndefs = xi->ndefs;
  meta->framesize = xi->framesize;
  meta->numparams = xi->numparams;
  meta->nblocks = xi->nblocks;
  meta->neffects = 0;
  meta->first_effect_commit_pc = XI_NO_EFFECT_PC;
  meta->vararg = (pt->flags & PROTO_VARARG) ? 1 : 0;
  meta->live_mask[0] = meta->live_mask[1] = 0;
  meta->live_mask[2] = meta->live_mask[3] = 0;
  for (s = 0; s < xi->framesize && s < 256; s++)
    meta->live_mask[s >> 6] |= (uint64_t)1 << (s & 63);
  ops = xi_m13s1_ops(meta);
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t j;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn) {
      xierr(err, errsz, "M13-S1 block instruction range invalid");
      return 0;
    }
    if (bl->nphis > XI_M13S1_MAX_PHIS) {
      xierr(err, errsz, "M13-S1 block PHI count exceeds runtime limit");
      return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      XIM13S1OpMeta *om = &ops[bl->first_insn + j];
      BCIns norm_ins;
      BCOp bcop_op;
      uint32_t a, b, c, d;
      uint32_t cont = XI_NO_EFFECT_PC;
      uint32_t arg_first = XI_NODEF, arg_count = 0;
      uint32_t res_first = XI_NODEF, res_count = 0;
      uint8_t kind = XI_M13S1_BK_NONE;
      uint8_t fx = XI_M13S1_FX_NONE;
      uint16_t guards = 0;
      if (in->srcpc >= xi->proto_sizebc) {
	xierr(err, errsz, "M13-S1 source pc out of range");
	return 0;
      }
      norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
      bcop_op = bc_op(norm_ins);
      a = bc_a(norm_ins); b = bc_b(norm_ins);
      c = bc_c(norm_ins); d = bc_d(norm_ins);
      if (in->op == XI_OP_BOUNDARY) {
	if (in->srcpc == 0 || in->def != XI_NODEF ||
	    in->a != XI_NODEF || in->b != XI_NODEF ||
	    in->imm >= BC__MAX || !xi_v_boundary_ok(&vv, in, norm_ins)) {
	  xierr(err, errsz, "M13-S1 boundary source/operands invalid");
	  return 0;
	}
	fx = XI_M13S1_FX_BOUNDARY;
	cont = xi_m13s1_bc_cont(bcop_op, in->srcpc, xi->proto_sizebc);
	switch (bcop_op) {
	case BC_CALL: {
	  uint32_t nres;
	  kind = XI_M13S1_BK_CALL;
	  if (c == 0) {
	    arg_first = XI_NODEF; arg_count = XI_NODEF;
	  } else if (c == 1) {
	    arg_first = XI_NODEF; arg_count = 0;
	  } else {
	    arg_first = a + 1 + LJ_FR2; arg_count = c - 1;
	  }
	  if (b == 0) {
	    res_first = a; res_count = XI_NODEF;
	  } else if (b == 1) {
	    res_first = XI_NODEF; res_count = 0;
	  } else {
	    nres = b - 1;
	    res_first = a; res_count = nres;
	  }
	  break;
	  }
	case BC_CALLM:
	  kind = XI_M13S1_BK_CALL;
	  arg_first = XI_NODEF;
	  arg_count = XI_NODEF;
	  if (b == 0) {
	    res_first = a; res_count = XI_NODEF;
	  } else if (b == 1) {
	    res_first = XI_NODEF; res_count = 0;
	  } else {
	    res_first = a; res_count = b - 1;
	  }
	  break;
	case BC_CALLT:
	  kind = XI_M13S1_BK_TAILCALL;
	  if (d == 1) {
	    arg_first = XI_NODEF; arg_count = 0;
	  } else {
	    arg_first = a + 1 + LJ_FR2; arg_count = d - 1;
	  }
	  res_first = XI_NODEF;
	  res_count = 0;
	  break;
	case BC_CALLMT:
	  kind = XI_M13S1_BK_TAILCALL;
	  arg_first = XI_NODEF;
	  arg_count = XI_NODEF;
	  res_first = XI_NODEF;
	  res_count = 0;
	  break;
	case BC_VARG:
	  kind = XI_M13S1_BK_VARARG;
	  if (b == 0) {
	    res_first = a; res_count = XI_NODEF;
	  } else if (b == 1) {
	    res_first = XI_NODEF; res_count = 0;
	  } else {
	    res_first = a; res_count = b - 1;
	  }
	  break;
	case BC_USETV:
	  kind = XI_M13S1_BK_UPWRITE;
	  arg_first = d; arg_count = 1;
	  break;
	case BC_USETS: case BC_USETN: case BC_USETP:
	  kind = XI_M13S1_BK_UPWRITE;
	  break;
	case BC_TNEW: case BC_TDUP: case BC_GGET: case BC_TGETR:
	case BC_FNEW: case BC_POW: case BC_IDIV: case BC_COMPOUND:
	case BC_BNOT: case BC_BAND: case BC_BOR: case BC_BXOR:
	case BC_BSHL: case BC_BSHR: case BC_BSAR:
	  kind = XI_M13S1_BK_OTHER;
	  res_first = a; res_count = 1;
	  if (bcop_op == BC_POW || bcop_op == BC_IDIV ||
	      bcop_op == BC_BAND || bcop_op == BC_BOR ||
	      bcop_op == BC_BXOR || bcop_op == BC_BSHL ||
	      bcop_op == BC_BSHR || bcop_op == BC_BSAR) {
	    uint32_t lo = b < c ? b : c, hi = b < c ? c : b;
	    arg_first = lo; arg_count = hi - lo + 1;
	  } else if (bcop_op == BC_COMPOUND) {
	    uint32_t lo = a < b ? a : b, hi = a < b ? b : a;
	    arg_first = lo; arg_count = hi - lo + 1;
	  } else if (bcop_op == BC_BNOT) {
	    arg_first = d; arg_count = 1;
	  } else if (bcop_op == BC_TGETR) {
	    uint32_t lo = b < c ? b : c, hi = b < c ? c : b;
	    arg_first = lo; arg_count = hi - lo + 1;
	  }
	  break;
	case BC_GSET:
	  kind = XI_M13S1_BK_OTHER;
	  arg_first = a; arg_count = 1;
	  break;
	case BC_TSETR: {
	  uint32_t lo = a < b ? a : b, hi = a < b ? b : a;
	  if (c < lo) lo = c;
	  if (c > hi) hi = c;
	  kind = XI_M13S1_BK_OTHER;
	  arg_first = lo; arg_count = hi - lo + 1;
	  break;
	  }
	case BC_TSETV: {
	  uint32_t lo = a < b ? a : b, hi = a < b ? b : a;
	  if (c < lo) lo = c;
	  if (c > hi) hi = c;
	  kind = XI_M13S1_BK_OTHER;
	  arg_first = lo; arg_count = hi - lo + 1;
	  break;
	  }
	case BC_TSETS: case BC_TSETB: {
	  uint32_t lo = a < b ? a : b, hi = a < b ? b : a;
	  kind = XI_M13S1_BK_OTHER;
	  arg_first = lo; arg_count = hi - lo + 1;
	  break;
	  }
	case BC_TSETM:
	  kind = XI_M13S1_BK_OTHER;
	  arg_first = XI_NODEF; arg_count = XI_NODEF;
	  break;
	case BC_CAT:
	  kind = XI_M13S1_BK_OTHER;
	  arg_first = b; arg_count = c - b + 1;
	  res_first = a; res_count = 1;
	  break;
	case BC_ISTYPE: case BC_ISNUM:
	  kind = XI_M13S1_BK_OTHER;
	  arg_first = a; arg_count = 1;
	  break;
	case BC_UCLO:
	case BC_ITERC: case BC_ITERN: case BC_ISNEXT:
	case BC_FORI: case BC_FORL: case BC_ITERL:
	  kind = XI_M13S1_BK_OTHER;
	  arg_first = XI_NODEF; arg_count = XI_NODEF;
	  res_first = XI_NODEF; res_count = XI_NODEF;
	  break;
	case BC_RETM:
	  kind = XI_M13S1_BK_RETURN;
	  res_first = a; res_count = XI_NODEF;
	  break;
	case BC_RET: {
	  uint32_t n = d - 1;
	  kind = XI_M13S1_BK_RETURN;
	  if (n == 0) {
	    res_first = XI_NODEF; res_count = 0;
	  } else {
	    res_first = a; res_count = n;
	  }
	  break;
	  }
	case BC_RET1:
	  kind = XI_M13S1_BK_RETURN;
	  res_first = a; res_count = 1;
	  break;
	case BC_RET0:
	  kind = XI_M13S1_BK_RETURN;
	  res_first = XI_NODEF; res_count = 0;
	  break;
	default:
	  xierr(err, errsz, "M13-S1 unsupported boundary opcode");
	  return 0;
	}
      } else if (in->op == XI_OP_RET0 || in->op == XI_OP_RET1 ||
		 in->op == XI_OP_RETN) {
	xierr(err, errsz, "M13-S1 direct return opcode must be boundary");
	return 0;
      } else if (xi_m13s1_derive_pure_admitted(in->op)) {
	guards = xi_m12s2_derive_guard(in->op);
	if (in->op == XI_OP_PARAM) {
	  if (in->def >= xi->ndefs || in->imm >= xi->numparams ||
	      !xi_m12_derive_slot_ok(xi, in->def, in->imm)) goto bad_meta;
	} else if (in->op == XI_OP_CONST) {
	  if (in->def >= xi->ndefs || in->imm >= xi->nconsts) goto bad_meta;
	  if (consts[in->imm].tag == XI_C_STR) {
	    if (!xi_m11_derive_str_ok(pt, consts[in->imm].idx)) goto bad_meta;
	  } else if (consts[in->imm].tag != XI_C_NIL &&
		     consts[in->imm].tag != XI_C_FALSE &&
		     consts[in->imm].tag != XI_C_TRUE &&
		     consts[in->imm].tag != XI_C_NUM) goto bad_meta;
	} else if (in->op == XI_OP_MOV || in->op == XI_OP_NOT ||
		   in->op == XI_OP_UNM) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs) goto bad_meta;
	} else if (in->op == XI_OP_TGETV) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	      in->b >= xi->ndefs || in->srcpc == 0 ||
	      bcop_op != BC_TGETV) goto bad_meta;
	} else if (in->op == XI_OP_TGETS) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	      in->srcpc == 0 || bcop_op != BC_TGETS ||
	      !xi_m11_derive_str_ok(pt, in->imm) ||
	      in->imm != c) goto bad_meta;
	} else if (in->op == XI_OP_TGETB) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	      in->srcpc == 0 || bcop_op != BC_TGETB ||
	      in->imm > 0xffu || in->imm != c) goto bad_meta;
	} else if (in->op == XI_OP_GETUPVAL) {
	  if (in->def >= xi->ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	      in->a != XI_NODEF || in->b != XI_NODEF ||
	      bcop_op != BC_UGET) goto bad_meta;
	} else if (in->op == XI_OP_ADD || in->op == XI_OP_SUB ||
		   in->op == XI_OP_MUL || in->op == XI_OP_DIV ||
		   in->op == XI_OP_MOD || in->op == XI_OP_EQ ||
		   in->op == XI_OP_NE || in->op == XI_OP_LT ||
		   in->op == XI_OP_LE || in->op == XI_OP_GT ||
		   in->op == XI_OP_GE) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	      in->b >= xi->ndefs) goto bad_meta;
	} else if (in->op == XI_OP_LEN) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	      in->b >= xi->framesize || in->imm != 0 || in->a == in->def ||
	      in->srcpc == 0 || bcop_op != BC_LEN || in->b != d) goto bad_meta;
	} else if (in->op == XI_OP_BR) {
	  if (in->def != XI_NODEF) goto bad_meta;
	} else if (in->op == XI_OP_BRTRUE || in->op == XI_OP_BRFALSE) {
	  if (in->def != XI_NODEF || in->a >= xi->ndefs) goto bad_meta;
	}
      } else {
	xierr(err, errsz, "M13-S1 unsupported direct opcode");
	return 0;
      }
      om->srcpc = in->srcpc;
      om->resume_pc = in->srcpc;
      om->span = 1;
      om->arg_first = arg_first;
      om->arg_count = arg_count;
      om->result_first = res_first;
      om->result_count = res_count;
      om->continuation_pc = cont;
      om->guard_mask = guards;
      om->effect_class = fx;
      om->boundary_kind = kind;
      om->op = (uint8_t)in->op;
      if (fx == XI_M13S1_FX_BOUNDARY) {
	if (neffects == 0 || in->srcpc < first_commit)
	  first_commit = in->srcpc;
	neffects++;
      }
      continue;
    bad_meta:
      xierr(err, errsz, "M13-S1 operand/instruction metadata invalid");
      return 0;
    }
  }
  meta->neffects = neffects;
  meta->first_effect_commit_pc = first_commit;
  return 1;
}

/* -- Verifier negative selftest ------------------------------------------ */

typedef union XIBuf {
  uint64_t align;
  unsigned char b[4096];
} XIBuf;

static size_t xi_selftest_setup(unsigned char *buf,
				uint32_t nblocks, uint32_t ninsns,
				uint32_t nphis, uint32_t nphiargs,
				uint32_t npreds, uint32_t nconsts, uint32_t nopargs,
				uint32_t nparams, uint32_t nslots,
				uint32_t ndefs, uint32_t nloops)
{
  LXIR *xi = (LXIR *)buf;
  size_t pos;
  memset(buf, 0, sizeof(XIBuf));
  pos = sizeof(LXIR);
  pos = xi_align_pos(pos);
  xi->off_blocks = (uint32_t)pos; pos += (size_t)nblocks * sizeof(XIBlock);
  pos = xi_align_pos(pos);
  xi->off_insns = (uint32_t)pos; pos += (size_t)ninsns * sizeof(XIInsn);
  pos = xi_align_pos(pos);
  xi->off_phis = (uint32_t)pos; pos += (size_t)nphis * sizeof(XIPhi);
  pos = xi_align_pos(pos);
  xi->off_phiargs = (uint32_t)pos; pos += (size_t)nphiargs * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  xi->off_preds = (uint32_t)pos; pos += (size_t)npreds * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  xi->off_consts = (uint32_t)pos; pos += (size_t)nconsts * sizeof(XIConst);
  pos = xi_align_pos(pos);
  xi->off_opargs = (uint32_t)pos; pos += (size_t)nopargs * sizeof(uint32_t);
  pos = xi_align_pos(pos);
  xi->off_paramreq = (uint32_t)pos; pos += (size_t)nparams;
  pos = xi_align_pos(pos);
  xi->off_defslots = (uint32_t)pos; pos += (size_t)ndefs * sizeof(XIDefSlot);
  pos = xi_align_pos(pos);
  xi->off_loops = (uint32_t)pos; pos += (size_t)nloops * sizeof(XILoop);
  xi->magic = LXIR_MAGIC;
  xi->version = LXIR_VERSION;
  xi->flags = 0;
  xi->size = (uint32_t)pos;
  xi->numparams = nparams;
  xi->framesize = nslots;
  xi->proto_sizebc = 64;
  xi->proto_sizekgc = 1;
  xi->entry = 0;
  xi->nblocks = nblocks;
  xi->ninsns = ninsns;
  xi->nphis = nphis;
  xi->nphiargs = nphiargs;
  xi->npreds = npreds;
  xi->nconsts = nconsts;
  xi->nopargs = nopargs;
  xi->ndefs = ndefs;
  xi->ndefslots = ndefs;
  xi->nloops = nloops;
  return pos;
}

static void xi_selftest_fakeproto(GCproto *pt, GCRef *kref, GCobj *str)
{
  memset(pt, 0, sizeof(*pt));
  memset((char *)pt + sizeof(GCproto), 0, 64 * sizeof(BCIns));
  memset(kref, 0, 2 * sizeof(GCRef));
  setgcref(kref[0], str);
  setmref(pt->k, &kref[1]);
  pt->sizekgc = 1;
  pt->sizebc = 64;
  pt->sizeuv = 2;
  proto_bc(pt)[0] = BCINS_AD(BC_FUNCF, 0, 0);
}

/* Build a small known-good diamond CFG:
** B0: param d0; const 0 d1; lt d2=d0<d1; brt d2 -> B1/B2
** B1: const 1 d3; br -> B3
** B2: const 2 d4; br -> B3
** B3: phi d5(d3,d4); ret1 d5
*/
static size_t xi_selftest_base(unsigned char *buf)
{
  LXIR *xi = (LXIR *)buf;
  XIBlock *bl;
  XIInsn *in;
  XIPhi *ph;
  uint32_t *pa, *pr;
  XIConst *co;
  XIDefSlot *ds;
  xi_selftest_setup(buf, 4, 9, 1, 2, 4, 3, 0, 1, 2, 6, 0);
  xi_paramreq_mut(xi)[0] = XI_PREQ_NUM;
  bl = (XIBlock *)(buf + xi->off_blocks);
  in = (XIInsn *)(buf + xi->off_insns);
  ph = (XIPhi *)(buf + xi->off_phis);
  pa = (uint32_t *)(buf + xi->off_phiargs);
  pr = (uint32_t *)(buf + xi->off_preds);
  co = (XIConst *)(buf + xi->off_consts);
  ds = (XIDefSlot *)(buf + xi->off_defslots);
  bl[0].first_insn = 0; bl[0].ninsns = 4; bl[0].first_phi = 0; bl[0].nphis = 0;
  bl[0].first_pred = 0; bl[0].npreds = 0; bl[0].nsucc = 2;
  bl[0].succ[0] = 1; bl[0].succ[1] = 2; bl[0].succ_pred[0] = 0; bl[0].succ_pred[1] = 0;
  bl[1].first_insn = 4; bl[1].ninsns = 2; bl[1].first_phi = 0; bl[1].nphis = 0;
  bl[1].first_pred = 0; bl[1].npreds = 1; bl[1].nsucc = 1;
  bl[1].succ[0] = 3; bl[1].succ_pred[0] = 0;
  bl[2].first_insn = 6; bl[2].ninsns = 2; bl[2].first_phi = 0; bl[2].nphis = 0;
  bl[2].first_pred = 1; bl[2].npreds = 1; bl[2].nsucc = 1;
  bl[2].succ[0] = 3; bl[2].succ_pred[0] = 1;
  bl[3].first_insn = 8; bl[3].ninsns = 1; bl[3].first_phi = 0; bl[3].nphis = 1;
  bl[3].first_pred = 2; bl[3].npreds = 2; bl[3].nsucc = 0;
  in[0] = (XIInsn){ XI_OP_PARAM, 0, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[1] = (XIInsn){ XI_OP_CONST, 1, XI_NODEF, XI_NODEF, 0, 1, 1 };
  in[2] = (XIInsn){ XI_OP_LT, 2, 0, 1, 0, 2, 1 };
  in[3] = (XIInsn){ XI_OP_BRTRUE, XI_NODEF, 2, XI_NODEF, 0, 2, 1 };
  in[4] = (XIInsn){ XI_OP_CONST, 3, XI_NODEF, XI_NODEF, 1, 4, 2 };
  in[5] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 5, 2 };
  in[6] = (XIInsn){ XI_OP_CONST, 4, XI_NODEF, XI_NODEF, 2, 6, 3 };
  in[7] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 7, 3 };
  in[8] = (XIInsn){ XI_OP_RET1, XI_NODEF, 5, XI_NODEF, 0, 8, 4 };
  ph[0].def = 5; ph[0].arg_first = 0; ph[0].nargs = 2; ph[0].slot = 1;
  pa[0] = 3; pa[1] = 4;
  pr[0] = 0; pr[1] = 0; pr[2] = 1; pr[3] = 2;
  co[0].tag = XI_C_NUM; co[0].num = 0;
  co[1].tag = XI_C_NUM; co[1].num = 1;
  co[2].tag = XI_C_NUM; co[2].num = 2;
  ds[0] = (XIDefSlot){ 0, 1 };
  ds[1] = (XIDefSlot){ 1, 1 };
  ds[2] = (XIDefSlot){ XI_NOSLOT, 0 };
  ds[3] = (XIDefSlot){ 1, 1 };
  ds[4] = (XIDefSlot){ 1, 1 };
  ds[5] = (XIDefSlot){ 1, 1 };
  return xi->size;
}

/* Known-good single-block M1 template:
** param d0; const "x" d1; tnew d2; tset d2["x"]=d0; tget d3=d2["x"]; ret d3
*/
static size_t xi_selftest_m1(unsigned char *buf)
{
  LXIR *xi = (LXIR *)buf;
  XIBlock *bl;
  XIInsn *in;
  XIConst *co;
  XIDefSlot *ds;
  xi_selftest_setup(buf, 1, 6, 0, 0, 0, 1, 0, 1, 2, 4, 0);
  bl = (XIBlock *)(buf + xi->off_blocks);
  in = (XIInsn *)(buf + xi->off_insns);
  co = (XIConst *)(buf + xi->off_consts);
  ds = (XIDefSlot *)(buf + xi->off_defslots);
  bl[0].first_insn = 0; bl[0].ninsns = 6; bl[0].nsucc = 0;
  in[0] = (XIInsn){ XI_OP_PARAM, 0, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[1] = (XIInsn){ XI_OP_CONST, 1, XI_NODEF, XI_NODEF, 0, 2, 2 };
  in[2] = (XIInsn){ XI_OP_TNEW, 2, XI_NODEF, XI_NODEF, 0, 3, 3 };
  in[3] = (XIInsn){ XI_OP_TSETS, XI_NODEF, 2, 0, 0, 4, 4 };
  in[4] = (XIInsn){ XI_OP_TGETS, 3, 2, XI_NODEF, 0, 5, 5 };
  in[5] = (XIInsn){ XI_OP_RET1, XI_NODEF, 3, XI_NODEF, 0, 6, 6 };
  co[0].tag = XI_C_STR; co[0].idx = 0; co[0].num = 0;
  ds[0] = (XIDefSlot){ 0, 1 };
  ds[1] = (XIDefSlot){ 1, 1 };
  ds[2] = (XIDefSlot){ 1, 1 };
  ds[3] = (XIDefSlot){ 1, 1 };
  return xi->size;
}

/* Known-good diamond M1 template with local-table PHI + table store:
** B0: param d0; tnew d1; brt d0 -> B1/B2
** B1: mov d2=d1; br -> B3
** B2: tnew d3; br -> B3
** B3: phi d4(d2,d3); tset d4["x"]=d0; ret d4
*/
static size_t xi_selftest_m1phi(unsigned char *buf)
{
  LXIR *xi = (LXIR *)buf;
  XIBlock *bl;
  XIInsn *in;
  XIPhi *ph;
  uint32_t *pa, *pr;
  XIConst *co;
  XIDefSlot *ds;
  xi_selftest_setup(buf, 4, 9, 1, 2, 4, 1, 0, 1, 2, 5, 0);
  bl = (XIBlock *)(buf + xi->off_blocks);
  in = (XIInsn *)(buf + xi->off_insns);
  ph = (XIPhi *)(buf + xi->off_phis);
  pa = (uint32_t *)(buf + xi->off_phiargs);
  pr = (uint32_t *)(buf + xi->off_preds);
  co = (XIConst *)(buf + xi->off_consts);
  ds = (XIDefSlot *)(buf + xi->off_defslots);
  bl[0].first_insn = 0; bl[0].ninsns = 3; bl[0].first_pred = 0; bl[0].npreds = 0;
  bl[0].nsucc = 2; bl[0].succ[0] = 1; bl[0].succ[1] = 2;
  bl[0].succ_pred[0] = 0; bl[0].succ_pred[1] = 0;
  bl[1].first_insn = 3; bl[1].ninsns = 2; bl[1].first_pred = 0; bl[1].npreds = 1;
  bl[1].nsucc = 1; bl[1].succ[0] = 3; bl[1].succ_pred[0] = 0;
  bl[2].first_insn = 5; bl[2].ninsns = 2; bl[2].first_pred = 1; bl[2].npreds = 1;
  bl[2].nsucc = 1; bl[2].succ[0] = 3; bl[2].succ_pred[0] = 1;
  bl[3].first_insn = 7; bl[3].ninsns = 2; bl[3].first_phi = 0; bl[3].nphis = 1;
  bl[3].first_pred = 2; bl[3].npreds = 2; bl[3].nsucc = 0;
  in[0] = (XIInsn){ XI_OP_PARAM, 0, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[1] = (XIInsn){ XI_OP_TNEW, 1, XI_NODEF, XI_NODEF, 0, 1, 2 };
  in[2] = (XIInsn){ XI_OP_BRTRUE, XI_NODEF, 0, XI_NODEF, 0, 2, 3 };
  in[3] = (XIInsn){ XI_OP_MOV, 2, 1, XI_NODEF, 0, 3, 4 };
  in[4] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 4, 5 };
  in[5] = (XIInsn){ XI_OP_TNEW, 3, XI_NODEF, XI_NODEF, 0, 5, 6 };
  in[6] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 6, 7 };
  in[7] = (XIInsn){ XI_OP_TSETS, XI_NODEF, 4, 0, 0, 7, 8 };
  in[8] = (XIInsn){ XI_OP_RET1, XI_NODEF, 4, XI_NODEF, 0, 8, 9 };
  ph[0].def = 4; ph[0].arg_first = 0; ph[0].nargs = 2; ph[0].slot = 1;
  pa[0] = 2; pa[1] = 3;
  pr[0] = 0; pr[1] = 0; pr[2] = 1; pr[3] = 2;
  co[0].tag = XI_C_STR; co[0].idx = 0; co[0].num = 0;
  ds[0] = (XIDefSlot){ 0, 1 };
  ds[1] = (XIDefSlot){ 1, 1 };
  ds[2] = (XIDefSlot){ 1, 1 };
  ds[3] = (XIDefSlot){ 1, 1 };
  ds[4] = (XIDefSlot){ 1, 1 };
  return xi->size;
}

/* Known-good M2 template: upvalue read, one-result call, RETN(2):
** param d0; getupval d1(1); const "x" d2; call d3 = d1(d0); retn d2,d3
*/
static size_t xi_selftest_m2(unsigned char *buf)
{
  LXIR *xi = (LXIR *)buf;
  XIBlock *bl;
  XIInsn *in;
  XIConst *co;
  uint32_t *oa;
  XIDefSlot *ds;
  xi_selftest_setup(buf, 1, 5, 0, 0, 0, 1, 3, 1, 2, 4, 0);
  bl = (XIBlock *)(buf + xi->off_blocks);
  in = (XIInsn *)(buf + xi->off_insns);
  co = (XIConst *)(buf + xi->off_consts);
  oa = (uint32_t *)(buf + xi->off_opargs);
  ds = (XIDefSlot *)(buf + xi->off_defslots);
  bl[0].first_insn = 0; bl[0].ninsns = 5; bl[0].nsucc = 0;
  in[0] = (XIInsn){ XI_OP_PARAM, 0, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[1] = (XIInsn){ XI_OP_GETUPVAL, 1, XI_NODEF, XI_NODEF, 1, 1, 2 };
  in[2] = (XIInsn){ XI_OP_CONST, 2, XI_NODEF, XI_NODEF, 0, 2, 3 };
  in[3] = (XIInsn){ XI_OP_CALL, 3, 1, 0, 1, 3, 4 };
  in[4] = (XIInsn){ XI_OP_RETN, XI_NODEF, 1, XI_NODEF, 2, 4, 5 };
  co[0].tag = XI_C_STR; co[0].idx = 0; co[0].num = 0;
  oa[0] = 0; oa[1] = 2; oa[2] = 3;
  ds[0] = (XIDefSlot){ 0, 1 };
  ds[1] = (XIDefSlot){ 1, 1 };
  ds[2] = (XIDefSlot){ 1, 1 };
  ds[3] = (XIDefSlot){ 1, 1 };
  return xi->size;
}

/* Known-good M2 zero-result CALL template:
** param d0; getupval d1; call (no def) d1(d0); ret0
*/
static size_t xi_selftest_m2call0(unsigned char *buf)
{
  LXIR *xi = (LXIR *)buf;
  XIBlock *bl;
  XIInsn *in;
  uint32_t *oa;
  XIDefSlot *ds;
  xi_selftest_setup(buf, 1, 4, 0, 0, 0, 0, 1, 1, 2, 2, 0);
  bl = (XIBlock *)(buf + xi->off_blocks);
  in = (XIInsn *)(buf + xi->off_insns);
  oa = (uint32_t *)(buf + xi->off_opargs);
  ds = (XIDefSlot *)(buf + xi->off_defslots);
  bl[0].first_insn = 0; bl[0].ninsns = 4; bl[0].nsucc = 0;
  in[0] = (XIInsn){ XI_OP_PARAM, 0, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[1] = (XIInsn){ XI_OP_GETUPVAL, 1, XI_NODEF, XI_NODEF, 1, 1, 2 };
  in[2] = (XIInsn){ XI_OP_CALL, XI_NODEF, 1, 0, 1, 2, 3 };
  in[3] = (XIInsn){ XI_OP_RET0, XI_NODEF, XI_NODEF, XI_NODEF, 0, 3, 4 };
  oa[0] = 0;
  ds[0] = (XIDefSlot){ 0, 1 };
  ds[1] = (XIDefSlot){ 1, 1 };
  return xi->size;
}

/* Known-good v4 M3 simple numeric loop template:
** B0: param n d0; entry nil d1 (slots 1..2); br -> B1
** B1: const 0 d2 (i); const 0 d3 (s); br -> B2
** B2: phi i d4, phi s d5; ge d6 = i >= n; brt d6 -> B4/B3
** B3: add d7 = s + i; const 1 d8; add d9 = i + 1; br -> B2
** B4: ret1 d5
*/
static size_t xi_selftest_m3loop(unsigned char *buf)
{
  LXIR *xi = (LXIR *)buf;
  XIBlock *bl;
  XIInsn *in;
  XIPhi *ph;
  uint32_t *pa, *pr;
  XIConst *co;
  XIDefSlot *ds;
  XILoop *lp;
  xi_selftest_setup(buf, 5, 13, 2, 4, 5, 4, 0, 1, 3, 10, 1);
  xi_paramreq_mut(xi)[0] = XI_PREQ_NUM;
  bl = (XIBlock *)(buf + xi->off_blocks);
  in = (XIInsn *)(buf + xi->off_insns);
  ph = (XIPhi *)(buf + xi->off_phis);
  pa = (uint32_t *)(buf + xi->off_phiargs);
  pr = (uint32_t *)(buf + xi->off_preds);
  co = (XIConst *)(buf + xi->off_consts);
  ds = (XIDefSlot *)(buf + xi->off_defslots);
  lp = (XILoop *)(buf + xi->off_loops);
  bl[0].first_insn = 0; bl[0].ninsns = 3; bl[0].first_pred = 0; bl[0].npreds = 0;
  bl[0].nsucc = 1; bl[0].succ[0] = 1; bl[0].succ_pred[0] = 0;
  bl[1].first_insn = 3; bl[1].ninsns = 3; bl[1].first_pred = 0; bl[1].npreds = 1;
  bl[1].nsucc = 1; bl[1].succ[0] = 2; bl[1].succ_pred[0] = 0;
  bl[2].first_insn = 6; bl[2].ninsns = 2; bl[2].first_phi = 0; bl[2].nphis = 2;
  bl[2].first_pred = 1; bl[2].npreds = 2; bl[2].nsucc = 2;
  bl[2].succ[0] = 4; bl[2].succ[1] = 3;
  bl[2].succ_pred[0] = 0; bl[2].succ_pred[1] = 0;
  bl[3].first_insn = 8; bl[3].ninsns = 4; bl[3].first_pred = 3; bl[3].npreds = 1;
  bl[3].nsucc = 1; bl[3].succ[0] = 2; bl[3].succ_pred[0] = 1;
  bl[4].first_insn = 12; bl[4].ninsns = 1; bl[4].first_pred = 4; bl[4].npreds = 1;
  bl[4].nsucc = 0;
  in[0] = (XIInsn){ XI_OP_PARAM, 0, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[1] = (XIInsn){ XI_OP_CONST, 1, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[2] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[3] = (XIInsn){ XI_OP_CONST, 2, XI_NODEF, XI_NODEF, 1, 1, 2 };
  in[4] = (XIInsn){ XI_OP_CONST, 3, XI_NODEF, XI_NODEF, 2, 2, 2 };
  in[5] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 3, 2 };
  in[6] = (XIInsn){ XI_OP_GE, 6, 4, 0, 0, 3, 3 };
  in[7] = (XIInsn){ XI_OP_BRTRUE, XI_NODEF, 6, XI_NODEF, 0, 3, 3 };
  in[8] = (XIInsn){ XI_OP_ADD, 7, 5, 4, 0, 6, 4 };
  in[9] = (XIInsn){ XI_OP_CONST, 8, XI_NODEF, XI_NODEF, 3, 7, 4 };
  in[10] = (XIInsn){ XI_OP_ADD, 9, 4, 8, 0, 7, 4 };
  in[11] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 8, 4 };
  in[12] = (XIInsn){ XI_OP_RET1, XI_NODEF, 5, XI_NODEF, 0, 9, 5 };
  ph[0].def = 4; ph[0].arg_first = 0; ph[0].nargs = 2; ph[0].slot = 1;
  ph[1].def = 5; ph[1].arg_first = 2; ph[1].nargs = 2; ph[1].slot = 2;
  pa[0] = 2; pa[1] = 9; pa[2] = 3; pa[3] = 7;
  pr[0] = 0; pr[1] = 1; pr[2] = 3; pr[3] = 2; pr[4] = 2;
  co[0].tag = XI_C_NIL; co[0].num = 0;
  co[1].tag = XI_C_NUM; co[1].num = 0;
  co[2].tag = XI_C_NUM; co[2].num = 0;
  co[3].tag = XI_C_NUM; co[3].num = 1;
  ds[0] = (XIDefSlot){ 0, 1 };
  ds[1] = (XIDefSlot){ 1, 2 };
  ds[2] = (XIDefSlot){ 1, 1 };
  ds[3] = (XIDefSlot){ 2, 1 };
  ds[4] = (XIDefSlot){ 1, 1 };
  ds[5] = (XIDefSlot){ 2, 1 };
  ds[6] = (XIDefSlot){ XI_NOSLOT, 0 };
  ds[7] = (XIDefSlot){ 2, 1 };
  ds[8] = (XIDefSlot){ XI_NOSLOT, 0 };
  ds[9] = (XIDefSlot){ 1, 1 };
  lp[0].header = 2; lp[0].latch = 3; lp[0].loop_pc = 5;
  lp[0].entry_pc = 6; lp[0].flags = XI_LOOP_SIMPLE;
  xi->flags = XI_F_JIT_ELIGIBLE;
  return xi->size;
}


/* Known-good v4 M4 read-only table loop template:
** params t (TAB) d0, n (NUM) d1; entry nil d2 (slots 2..6); br -> B1
** B1: const 0 d3 (i), const 0 d4 (s); br -> B2
** B2: phi i d5, phi s d6; ge d7 = i >= n; brt d7 -> B4/B3
** B3: tgetv d8 = t[i] (slot4); add d9 = s + d8; tgetb d10 = t[1] (slot5);
**     add d11 = d9 + d10; tgets d12 = t["x"] (slot6);
**     add d13 = d11 + d12; const 1 d14; add d15 = i + 1; br -> B2
** B4: ret1 d6
*/
static size_t xi_selftest_m4loop(unsigned char *buf)
{
  LXIR *xi = (LXIR *)buf;
  XIBlock *bl;
  XIInsn *in;
  XIPhi *ph;
  uint32_t *pa, *pr;
  XIConst *co;
  XIDefSlot *ds;
  XILoop *lp;
  xi_selftest_setup(buf, 5, 19, 2, 4, 5, 4, 0, 2, 7, 16, 1);
  xi_paramreq_mut(xi)[0] = XI_PREQ_TAB;
  xi_paramreq_mut(xi)[1] = XI_PREQ_NUM;
  bl = (XIBlock *)(buf + xi->off_blocks);
  in = (XIInsn *)(buf + xi->off_insns);
  ph = (XIPhi *)(buf + xi->off_phis);
  pa = (uint32_t *)(buf + xi->off_phiargs);
  pr = (uint32_t *)(buf + xi->off_preds);
  co = (XIConst *)(buf + xi->off_consts);
  ds = (XIDefSlot *)(buf + xi->off_defslots);
  lp = (XILoop *)(buf + xi->off_loops);
  bl[0].first_insn = 0; bl[0].ninsns = 4; bl[0].first_pred = 0; bl[0].npreds = 0;
  bl[0].nsucc = 1; bl[0].succ[0] = 1; bl[0].succ_pred[0] = 0;
  bl[1].first_insn = 4; bl[1].ninsns = 3; bl[1].first_pred = 0; bl[1].npreds = 1;
  bl[1].nsucc = 1; bl[1].succ[0] = 2; bl[1].succ_pred[0] = 0;
  bl[2].first_insn = 7; bl[2].ninsns = 2; bl[2].first_phi = 0; bl[2].nphis = 2;
  bl[2].first_pred = 1; bl[2].npreds = 2; bl[2].nsucc = 2;
  bl[2].succ[0] = 4; bl[2].succ[1] = 3;
  bl[2].succ_pred[0] = 0; bl[2].succ_pred[1] = 0;
  bl[3].first_insn = 9; bl[3].ninsns = 9; bl[3].first_pred = 3; bl[3].npreds = 1;
  bl[3].nsucc = 1; bl[3].succ[0] = 2; bl[3].succ_pred[0] = 1;
  bl[4].first_insn = 18; bl[4].ninsns = 1; bl[4].first_pred = 4; bl[4].npreds = 1;
  bl[4].nsucc = 0;
  in[0] = (XIInsn){ XI_OP_PARAM, 0, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[1] = (XIInsn){ XI_OP_PARAM, 1, XI_NODEF, XI_NODEF, 1, 0, 1 };
  in[2] = (XIInsn){ XI_OP_CONST, 2, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[3] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 0, 1 };
  in[4] = (XIInsn){ XI_OP_CONST, 3, XI_NODEF, XI_NODEF, 1, 1, 2 };
  in[5] = (XIInsn){ XI_OP_CONST, 4, XI_NODEF, XI_NODEF, 2, 2, 2 };
  in[6] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 3, 2 };
  in[7] = (XIInsn){ XI_OP_GE, 7, 5, 1, 0, 3, 3 };
  in[8] = (XIInsn){ XI_OP_BRTRUE, XI_NODEF, 7, XI_NODEF, 0, 3, 3 };
  in[9] = (XIInsn){ XI_OP_TGETV, 8, 0, 5, 0, 6, 4 };
  in[10] = (XIInsn){ XI_OP_ADD, 9, 6, 8, 0, 7, 4 };
  in[11] = (XIInsn){ XI_OP_TGETB, 10, 0, XI_NODEF, 1, 8, 4 };
  in[12] = (XIInsn){ XI_OP_ADD, 11, 9, 10, 0, 9, 4 };
  in[13] = (XIInsn){ XI_OP_TGETS, 12, 0, XI_NODEF, 0, 10, 4 };
  in[14] = (XIInsn){ XI_OP_ADD, 13, 11, 12, 0, 11, 4 };
  in[15] = (XIInsn){ XI_OP_CONST, 14, XI_NODEF, XI_NODEF, 3, 12, 4 };
  in[16] = (XIInsn){ XI_OP_ADD, 15, 5, 14, 0, 12, 4 };
  in[17] = (XIInsn){ XI_OP_BR, XI_NODEF, XI_NODEF, XI_NODEF, 0, 13, 4 };
  in[18] = (XIInsn){ XI_OP_RET1, XI_NODEF, 6, XI_NODEF, 0, 14, 5 };
  ph[0].def = 5; ph[0].arg_first = 0; ph[0].nargs = 2; ph[0].slot = 2;
  ph[1].def = 6; ph[1].arg_first = 2; ph[1].nargs = 2; ph[1].slot = 3;
  pa[0] = 3; pa[1] = 15; pa[2] = 4; pa[3] = 13;
  pr[0] = 0; pr[1] = 1; pr[2] = 3; pr[3] = 2; pr[4] = 2;
  co[0].tag = XI_C_NIL; co[0].num = 0;
  co[1].tag = XI_C_NUM; co[1].num = 0;
  co[2].tag = XI_C_NUM; co[2].num = 0;
  co[3].tag = XI_C_NUM; co[3].num = 1;
  ds[0] = (XIDefSlot){ 0, 1 };
  ds[1] = (XIDefSlot){ 1, 1 };
  ds[2] = (XIDefSlot){ 2, 5 };
  ds[3] = (XIDefSlot){ 2, 1 };
  ds[4] = (XIDefSlot){ 3, 1 };
  ds[5] = (XIDefSlot){ 2, 1 };
  ds[6] = (XIDefSlot){ 3, 1 };
  ds[7] = (XIDefSlot){ XI_NOSLOT, 0 };
  ds[8] = (XIDefSlot){ 4, 1 };
  ds[9] = (XIDefSlot){ 3, 1 };
  ds[10] = (XIDefSlot){ 5, 1 };
  ds[11] = (XIDefSlot){ 3, 1 };
  ds[12] = (XIDefSlot){ 6, 1 };
  ds[13] = (XIDefSlot){ 3, 1 };
  ds[14] = (XIDefSlot){ XI_NOSLOT, 0 };
  ds[15] = (XIDefSlot){ 2, 1 };
  lp[0].header = 2; lp[0].latch = 3; lp[0].loop_pc = 5;
  lp[0].entry_pc = 6; lp[0].flags = XI_LOOP_SIMPLE;
  xi->flags = XI_F_JIT_ELIGIBLE;
  return xi->size;
}

int lj_xi_verify_selftest(lua_State *L, char *err, size_t errsz)
{
  XIBuf base, mut;
  union {
    GCproto pt;
    unsigned char raw[sizeof(GCproto) + 64 * sizeof(BCIns) + 16];
  } fakep;
  LXIR *xi;
  GCproto *pt = &fakep.pt;
  GCRef kref[2];
  GCobj *str;
  BCIns *bc;
  char verr[128];
  int k;
  if (err && errsz) err[0] = '\0';
  lua_pushliteral(L, "xi");
  str = obj2gco(strV(L->top-1));
  memset(&fakep, 0, sizeof(fakep));
  xi_selftest_fakeproto(pt, kref, str);
#define XI_BC_RESET() do { \
    bc = proto_bc(pt); \
    memset(bc, 0, 64 * sizeof(BCIns)); \
    bc[0] = BCINS_AD(BC_FUNCF, 0, 0); \
  } while (0)
#define XI_BC_SET(pc, ins) (bc[(pc)] = (ins))

  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_KSHORT, 1, 0));
  XI_BC_SET(2, BCINS_AD(BC_ISLT, 0, 1));
  XI_BC_SET(3, BCINS_AD(BC_JMP, 0, 0x8002));
  XI_BC_SET(4, BCINS_AD(BC_KSHORT, 1, 1));
  XI_BC_SET(5, BCINS_AD(BC_JMP, 0, 0x8002));
  XI_BC_SET(6, BCINS_AD(BC_KSHORT, 1, 2));
  XI_BC_SET(7, BCINS_AD(BC_JMP, 0, 0x8000));
  XI_BC_SET(8, BCINS_AD(BC_RET1, 1, 1));
  xi_selftest_base(base.b);
  if (!lj_xi_verify(L, pt, (const LXIR *)base.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good template rejected: %s", verr);
    L->top--;
    return 0;
  }

  XI_BC_RESET();
  XI_BC_SET(2, BCINS_AD(BC_KSTR, 1, 0));
  XI_BC_SET(3, BCINS_AD(BC_TNEW, 1, 0));
  XI_BC_SET(4, BCINS_AD(BC_TSETS, 1, 0));
  XI_BC_SET(5, BCINS_AD(BC_TGETS, 1, 0));
  XI_BC_SET(6, BCINS_AD(BC_RET1, 1, 1));
  xi_selftest_m1(base.b);
  if (!lj_xi_verify(L, pt, (const LXIR *)base.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good M1 template rejected: %s", verr);
    L->top--;
    return 0;
  }

  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_TNEW, 1, 0));
  XI_BC_SET(2, BCINS_AD(BC_IST, 0, 0));
  XI_BC_SET(3, BCINS_AD(BC_MOV, 1, 1));
  XI_BC_SET(4, BCINS_AD(BC_JMP, 0, 0x8002));
  XI_BC_SET(5, BCINS_AD(BC_TNEW, 1, 0));
  XI_BC_SET(6, BCINS_AD(BC_JMP, 0, 0x8000));
  XI_BC_SET(7, BCINS_AD(BC_TSETS, 1, 0));
  XI_BC_SET(8, BCINS_AD(BC_RET1, 1, 1));
  xi_selftest_m1phi(base.b);
  if (!lj_xi_verify(L, pt, (const LXIR *)base.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good M1 PHI template rejected: %s", verr);
    L->top--;
    return 0;
  }

  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_UGET, 1, 1));
  XI_BC_SET(2, BCINS_AD(BC_KSTR, 1, 0));
  XI_BC_SET(3, BCINS_ABC(BC_CALL, 1, 2, 2));
  XI_BC_SET(4, BCINS_AD(BC_RET, 1, 3));
  xi_selftest_m2(base.b);
  if (!lj_xi_verify(L, pt, (const LXIR *)base.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good M2 template rejected: %s", verr);
    L->top--;
    return 0;
  }

  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_UGET, 1, 1));
  XI_BC_SET(2, BCINS_ABC(BC_CALL, 1, 1, 2));
  XI_BC_SET(3, BCINS_AD(BC_RET0, 0, 0));
  xi_selftest_m2call0(base.b);
  if (!lj_xi_verify(L, pt, (const LXIR *)base.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good M2 call0 template rejected: %s", verr);
    L->top--;
    return 0;
  }

  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_KSHORT, 1, 0));
  XI_BC_SET(2, BCINS_AD(BC_KSHORT, 2, 0));
  XI_BC_SET(3, BCINS_AD(BC_ISGE, 1, 0));
  XI_BC_SET(4, BCINS_AD(BC_JMP, 0, 0x8004));
  XI_BC_SET(5, BCINS_AD(BC_LOOP, 2, 0x8003));
  XI_BC_SET(6, BCINS_ABC(BC_ADDVV, 2, 2, 1));
  XI_BC_SET(7, BCINS_ABC(BC_ADDVN, 1, 1, 0));
  XI_BC_SET(8, BCINS_AD(BC_JMP, 0, 0x7ffa));
  XI_BC_SET(9, BCINS_AD(BC_RET1, 2, 2));
  xi_selftest_m3loop(base.b);
  if (!lj_xi_verify(L, pt, (const LXIR *)base.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good M3 loop template rejected: %s", verr);
    L->top--;
    return 0;
  }
  /* Deserializer verifies with transient flags cleared before updating. */
  memcpy(mut.b, base.b, sizeof(base.b));
  ((LXIR *)mut.b)->flags = 0;
  if (!lj_xi_verify(L, pt, (const LXIR *)mut.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good M3 loop template (flags=0) rejected: %s", verr);
    L->top--;
    return 0;
  }

  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_KSHORT, 2, 0));
  XI_BC_SET(2, BCINS_AD(BC_KSHORT, 3, 0));
  XI_BC_SET(3, BCINS_AD(BC_ISGE, 2, 1));
  XI_BC_SET(4, BCINS_AD(BC_JMP, 0, 0x8009));
  XI_BC_SET(5, BCINS_AD(BC_LOOP, 2, 0x8008));
  XI_BC_SET(6, BCINS_ABC(BC_TGETV, 4, 0, 2));
  XI_BC_SET(7, BCINS_ABC(BC_ADDVV, 3, 3, 4));
  XI_BC_SET(8, BCINS_ABC(BC_TGETB, 5, 0, 1));
  XI_BC_SET(9, BCINS_ABC(BC_ADDVV, 3, 3, 5));
  XI_BC_SET(10, BCINS_ABC(BC_TGETS, 6, 0, 0));
  XI_BC_SET(11, BCINS_ABC(BC_ADDVV, 3, 3, 6));
  XI_BC_SET(12, BCINS_ABC(BC_ADDVN, 2, 2, 0));
  XI_BC_SET(13, BCINS_AD(BC_JMP, 0, 0x7ff5));
  XI_BC_SET(14, BCINS_AD(BC_RET1, 3, 3));
  xi_selftest_m4loop(base.b);
  if (!lj_xi_verify(L, pt, (const LXIR *)base.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good M4 table loop template rejected: %s", verr);
    L->top--;
    return 0;
  }
  memcpy(mut.b, base.b, sizeof(base.b));
  ((LXIR *)mut.b)->flags = 0;
  if (!lj_xi_verify(L, pt, (const LXIR *)mut.b, verr, sizeof(verr))) {
    if (err && errsz)
      snprintf(err, errsz, "known-good M4 table loop template (flags=0) rejected: %s", verr);
    L->top--;
    return 0;
  }

  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_KSHORT, 1, 0));
  XI_BC_SET(2, BCINS_AD(BC_ISLT, 0, 1));
  XI_BC_SET(3, BCINS_AD(BC_JMP, 0, 0x8002));
  XI_BC_SET(4, BCINS_AD(BC_KSHORT, 1, 1));
  XI_BC_SET(5, BCINS_AD(BC_JMP, 0, 0x8002));
  XI_BC_SET(6, BCINS_AD(BC_KSHORT, 1, 2));
  XI_BC_SET(7, BCINS_AD(BC_JMP, 0, 0x8000));
  XI_BC_SET(8, BCINS_AD(BC_RET1, 1, 1));
  xi_selftest_base(base.b);
#define XI_NEG(casename, code) do { \
    memcpy(mut.b, base.b, sizeof(base.b)); \
    xi = (LXIR *)mut.b; \
    code; \
    if (lj_xi_verify(L, pt, xi, verr, sizeof(verr))) { \
      if (err && errsz) \
	snprintf(err, errsz, "negative case accepted: %s", casename); \
      L->top--; \
      return 0; \
    } \
  } while (0)
  for (k = 0; k < 7; k++) {
    const char *names[7] = {
      "malformed magic", "malformed layout", "limit nblocks", "limit ninsns",
      "malformed flags", "bad proto bytecode size", "limit nopargs"
    };
    XI_NEG(names[k], switch (k) {
      case 0: xi->magic = 0; break;
      case 1: xi->size += 8; break;
      case 2: xi->nblocks = LXIR_MAX_BLOCKS + 1; break;
      case 3: xi->ninsns = LXIR_MAX_INSNS + 1; break;
      case 4: xi->flags = 4; break;
      case 5: xi->proto_sizebc = 63; break;
      default: xi->nopargs = LXIR_MAX_OPARGS + 1; break;
    });
  }
  XI_NEG("CFG successor out of range", ((XIBlock *)(mut.b + xi->off_blocks))[0].succ[0] = 9);
  XI_NEG("CFG edge/pred mismatch", ((uint32_t *)(mut.b + xi->off_preds))[2] = 0);
  XI_NEG("unreachable block / CFG", {
    XIBlock *b = (XIBlock *)(mut.b + xi->off_blocks);
    b[0].nsucc = 1;
  });
  XI_NEG("no terminator at block end", ((XIBlock *)(mut.b + xi->off_blocks))[1].ninsns = 1);
  XI_NEG("unknown opcode", ((XIInsn *)(mut.b + xi->off_insns))[0].op = XI_OP__MAX);
  XI_NEG("undominated operand use", ((XIInsn *)(mut.b + xi->off_insns))[8].a = 3);
  XI_NEG("duplicate SSA def", ((XIInsn *)(mut.b + xi->off_insns))[6].def = 3);
  XI_NEG("PHI arity mismatch", ((XIPhi *)(mut.b + xi->off_phis))[0].nargs = 1);
  XI_NEG("PHI arg target out of range", ((uint32_t *)(mut.b + xi->off_phiargs))[0] = 99);
  XI_NEG("PHI arg does not dominate predecessor", ((uint32_t *)(mut.b + xi->off_phiargs))[0] = 4);
  XI_NEG("bad arithmetic operand type", {
    XIInsn *ins = (XIInsn *)(mut.b + xi->off_insns);
    ins[4].op = XI_OP_ADD; ins[4].a = 2; ins[4].b = 1; ins[4].imm = 0;
  });
  XI_NEG("bad CONST tag", ((XIConst *)(mut.b + xi->off_consts))[0].tag = 9);
  XI_NEG("bad block instruction range", ((XIBlock *)(mut.b + xi->off_blocks))[1].first_insn = 99);
  XI_NEG("bad parameter guard metadata", xi_paramreq_mut(xi)[0] = XI_PREQ_TAB);
  /* v4 metadata negative mutations on non-eligible template. */
  XI_NEG("bad defslot count", xi->ndefslots = 5);
  XI_NEG("bad defslots offset", xi->off_defslots += 8);
  XI_NEG("bad loops offset", xi->off_loops += 8);
  XI_NEG("bad defslot slot", ((XIDefSlot *)(mut.b + xi->off_defslots))[3].slot = 0);
  XI_NEG("bad defslot span", ((XIDefSlot *)(mut.b + xi->off_defslots))[1].nslots = 2);
  XI_NEG("bad temp defslot", ((XIDefSlot *)(mut.b + xi->off_defslots))[2].slot = 1);
  XI_NEG("bad phi defslot", ((XIDefSlot *)(mut.b + xi->off_defslots))[5].slot = 0);
  XI_NEG("bad eligibility flag on noneligible", xi->flags = XI_F_JIT_ELIGIBLE);
  XI_NEG("bad parameter store flag without eligibility",
         xi->flags = XI_F_M6_PARAM_STORE);
  XI_NEG("bad loop count", xi->nloops = 1);
  XI_NEG("bad loop limit", xi->nloops = LXIR_MAX_LOOPS + 1);

  /* M1 table/string/PHI negative mutations. */
  XI_BC_RESET();
  XI_BC_SET(2, BCINS_AD(BC_KSTR, 1, 0));
  XI_BC_SET(3, BCINS_AD(BC_TNEW, 1, 0));
  XI_BC_SET(4, BCINS_AD(BC_TSETS, 1, 0));
  XI_BC_SET(5, BCINS_AD(BC_TGETS, 1, 0));
  XI_BC_SET(6, BCINS_AD(BC_RET1, 1, 1));
  xi_selftest_m1(base.b);
  XI_NEG("bad string const tag", ((XIConst *)(mut.b + xi->off_consts))[0].tag = 9);
  XI_NEG("bad string const index", ((XIConst *)(mut.b + xi->off_consts))[0].idx = 99);
  XI_NEG("bad TNEW hbits", ((XIInsn *)(mut.b + xi->off_insns))[2].imm =
	 (uint32_t)(LJ_MAX_HBITS+1) << 11);
  XI_NEG("bad table read base type", ((XIInsn *)(mut.b + xi->off_insns))[4].a = 1);
  XI_NEG("illegal table set to non-local", ((XIInsn *)(mut.b + xi->off_insns))[3].a = 0);
  XI_NEG("invalid table read operand def", ((XIInsn *)(mut.b + xi->off_insns))[4].a = 99);
  XI_NEG("invalid table store operand def", ((XIInsn *)(mut.b + xi->off_insns))[3].b = 99);
  XI_NEG("bad TGETS string key index", ((XIInsn *)(mut.b + xi->off_insns))[4].imm = 1);
  XI_NEG("bad TSETS string key index", ((XIInsn *)(mut.b + xi->off_insns))[3].imm = 1);

  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_TNEW, 1, 0));
  XI_BC_SET(2, BCINS_AD(BC_IST, 0, 0));
  XI_BC_SET(3, BCINS_AD(BC_MOV, 1, 1));
  XI_BC_SET(4, BCINS_AD(BC_JMP, 0, 0x8002));
  XI_BC_SET(5, BCINS_AD(BC_TNEW, 1, 0));
  XI_BC_SET(6, BCINS_AD(BC_JMP, 0, 0x8000));
  XI_BC_SET(7, BCINS_AD(BC_TSETS, 1, 0));
  XI_BC_SET(8, BCINS_AD(BC_RET1, 1, 1));
  xi_selftest_m1phi(base.b);
  XI_NEG("bad PHI local-table merge",
	 ((uint32_t *)(mut.b + xi->off_phiargs))[0] = 0);

  /* M2 upvalue/call/multi-return negative mutations. */
  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_UGET, 1, 1));
  XI_BC_SET(2, BCINS_AD(BC_KSTR, 1, 0));
  XI_BC_SET(3, BCINS_ABC(BC_CALL, 1, 2, 2));
  XI_BC_SET(4, BCINS_AD(BC_RET, 1, 3));
  xi_selftest_m2(base.b);
  XI_NEG("bad GETUPVAL upvalue index",
	 ((XIInsn *)(mut.b + xi->off_insns))[1].imm = 2);
  XI_NEG("bad GETUPVAL operands",
	 ((XIInsn *)(mut.b + xi->off_insns))[1].a = 0);
  XI_NEG("bad CALL callee def",
	 ((XIInsn *)(mut.b + xi->off_insns))[3].a = 99);
  XI_NEG("bad CALL result def range",
	 ((XIInsn *)(mut.b + xi->off_insns))[3].def = 99);
  XI_NEG("bad CALL argument def",
	 ((uint32_t *)(mut.b + xi->off_opargs))[0] = 99);
  XI_NEG("bad CALL argument span", {
    XIInsn *in = (XIInsn *)(mut.b + xi->off_insns);
    in[3].b = 2; in[3].imm = 2;
  });
  XI_NEG("bad CALL argument count",
	 ((XIInsn *)(mut.b + xi->off_insns))[3].imm = 3);
  XI_NEG("duplicate CALL result def",
	 ((XIInsn *)(mut.b + xi->off_insns))[3].def = 2);
  XI_NEG("bad RETN count zero",
	 ((XIInsn *)(mut.b + xi->off_insns))[4].imm = 0);
  XI_NEG("bad RETN count one",
	 ((XIInsn *)(mut.b + xi->off_insns))[4].imm = 1);
  XI_NEG("bad RETN count too large",
	 ((XIInsn *)(mut.b + xi->off_insns))[4].imm = 3);
  XI_NEG("bad RETN operand span",
	 ((XIInsn *)(mut.b + xi->off_insns))[4].a = 2);
  XI_NEG("bad RETN operand def",
	 ((uint32_t *)(mut.b + xi->off_opargs))[1] = 99);
  XI_NEG("bad RETN def operand field",
	 ((XIInsn *)(mut.b + xi->off_insns))[4].b = 0);
  XI_NEG("bad opargs offset", xi->off_opargs += 8);
  XI_NEG("bad CALL result def missing", {
    XIInsn *in = (XIInsn *)(mut.b + xi->off_insns);
    in[3].def = XI_NODEF;
  });
  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_UGET, 1, 1));
  XI_BC_SET(2, BCINS_ABC(BC_CALL, 1, 1, 2));
  XI_BC_SET(3, BCINS_AD(BC_RET0, 0, 0));
  xi_selftest_m2call0(base.b);
  XI_NEG("bad zero-result CALL result def",
	 ((XIInsn *)(mut.b + xi->off_insns))[2].def = 0);

  /* M3 loop metadata/defslot negative mutations. */
  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_KSHORT, 1, 0));
  XI_BC_SET(2, BCINS_AD(BC_KSHORT, 2, 0));
  XI_BC_SET(3, BCINS_AD(BC_ISGE, 1, 0));
  XI_BC_SET(4, BCINS_AD(BC_JMP, 0, 0x8004));
  XI_BC_SET(5, BCINS_AD(BC_LOOP, 2, 0x8003));
  XI_BC_SET(6, BCINS_ABC(BC_ADDVV, 2, 2, 1));
  XI_BC_SET(7, BCINS_ABC(BC_ADDVN, 1, 1, 0));
  XI_BC_SET(8, BCINS_AD(BC_JMP, 0, 0x7ffa));
  XI_BC_SET(9, BCINS_AD(BC_RET1, 2, 2));
  xi_selftest_m3loop(base.b);
  XI_NEG("bad M3 loop header", ((XILoop *)(mut.b + xi->off_loops))[0].header = 1);
  XI_NEG("bad M3 loop latch", ((XILoop *)(mut.b + xi->off_loops))[0].latch = 4);
  XI_NEG("bad M3 loop pc", ((XILoop *)(mut.b + xi->off_loops))[0].loop_pc = 4);
  XI_NEG("bad M3 loop entry pc", ((XILoop *)(mut.b + xi->off_loops))[0].entry_pc = 7);
  XI_NEG("bad M3 loop flags", ((XILoop *)(mut.b + xi->off_loops))[0].flags = 0);
  XI_NEG("bad M3 loop count", xi->nloops = 0);
  XI_NEG("bad M3 loop limit", xi->nloops = LXIR_MAX_LOOPS + 1);
  XI_NEG("bad M3 defslot dest", ((XIDefSlot *)(mut.b + xi->off_defslots))[7].slot = 1);
  XI_NEG("bad M3 defslot temp", ((XIDefSlot *)(mut.b + xi->off_defslots))[8].slot = 2);
  XI_NEG("bad M3 defslot span", ((XIDefSlot *)(mut.b + xi->off_defslots))[1].nslots = 1);
  XI_NEG("bad M3 defslot param", ((XIDefSlot *)(mut.b + xi->off_defslots))[0].slot = 1);
  XI_NEG("bad M3 unknown flag", xi->flags = 4);
  XI_NEG("bad M3 defslots offset", xi->off_defslots += 8);
  XI_NEG("bad M3 loops offset", xi->off_loops += 8);

  /* M4 table loop/eligibility negative mutations. */
  XI_BC_RESET();
  XI_BC_SET(1, BCINS_AD(BC_KSHORT, 2, 0));
  XI_BC_SET(2, BCINS_AD(BC_KSHORT, 3, 0));
  XI_BC_SET(3, BCINS_AD(BC_ISGE, 2, 1));
  XI_BC_SET(4, BCINS_AD(BC_JMP, 0, 0x8009));
  XI_BC_SET(5, BCINS_AD(BC_LOOP, 2, 0x8008));
  XI_BC_SET(6, BCINS_ABC(BC_TGETV, 4, 0, 2));
  XI_BC_SET(7, BCINS_ABC(BC_ADDVV, 3, 3, 4));
  XI_BC_SET(8, BCINS_ABC(BC_TGETB, 5, 0, 1));
  XI_BC_SET(9, BCINS_ABC(BC_ADDVV, 3, 3, 5));
  XI_BC_SET(10, BCINS_ABC(BC_TGETS, 6, 0, 0));
  XI_BC_SET(11, BCINS_ABC(BC_ADDVV, 3, 3, 6));
  XI_BC_SET(12, BCINS_ABC(BC_ADDVN, 2, 2, 0));
  XI_BC_SET(13, BCINS_AD(BC_JMP, 0, 0x7ff5));
  XI_BC_SET(14, BCINS_AD(BC_RET1, 3, 3));
  xi_selftest_m4loop(base.b);
  XI_NEG("bad M4 table base not table kind",
	 ((XIInsn *)(mut.b + xi->off_insns))[9].a = 1);
  XI_NEG("bad M4 TGETV key is load result",
	 ((XIInsn *)(mut.b + xi->off_insns))[9].b = 8);
  XI_NEG("bad M4 TGETV key is latch arith",
	 ((XIInsn *)(mut.b + xi->off_insns))[9].b = 9);
  XI_NEG("bad M4 TGETV key nil const",
	 ((XIInsn *)(mut.b + xi->off_insns))[9].b = 2);
  XI_NEG("bad M4 TGETB base is load result",
	 ((XIInsn *)(mut.b + xi->off_insns))[11].a = 8);
  XI_NEG("bad M4 TGET result loop-carried phi",
	 ((uint32_t *)(mut.b + xi->off_phiargs))[3] = 8);
  XI_NEG("bad M4 table base slot metadata",
	 ((XIDefSlot *)(mut.b + xi->off_defslots))[0].slot = 1);
  XI_NEG("bad M4 TGETS key constant index",
	 ((XIInsn *)(mut.b + xi->off_insns))[13].imm = 1);
  XI_NEG("bad M4 TGETB key range",
	 ((XIInsn *)(mut.b + xi->off_insns))[11].imm = 256);
  XI_NEG("bad M4 table paramreq",
	 xi_paramreq_mut(xi)[0] = XI_PREQ_NUM);
#undef XI_BC_SET
#undef XI_BC_RESET
#undef XI_NEG
  L->top--;
  return 1;
}
