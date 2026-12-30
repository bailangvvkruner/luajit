/*
** XI-SSA M7 JIT consumer: verified scalar loop, effect-safe table stores,
** and official numeric-string coercion for binary arithmetic.
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** The builder runs inside the standard trace state machine at root hotloop
** setup (BC_LOOP) and consumes the verified v4 LXIR sidecar directly. It
** emits trace IR with the official IR emitter/folder, uses the real loop
** frame and snapshots, and stops via lj_record_stop() so the standard loop
** optimizer, assembler, exit stubs and bytecode patching are reused.
*/

#define lj_xi_jit_c
#define LUA_CORE

#include <string.h>
#include <stdio.h>
#include <stdint.h>

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#include "lj_obj.h"
#include "lj_state.h"
#include "lj_gc.h"
#include "lj_err.h"
#include "lj_bc.h"
#include "lj_xi.h"

#if LJ_HASJIT
#include "lj_ir.h"
#include "lj_jit.h"
#include "lj_iropt.h"
#include "lj_trace.h"
#include "lj_snap.h"
#include "lj_record.h"
#include "lj_vm.h"
#include "lj_tab.h"
#include "lj_meta.h"
#include "lj_strscan.h"
#endif

/* Shared M8 pure-helper predicate/lifecycle (defined in lj_xi_lower.c). */
int lj_xi_helper_check(GCfunc *fn, const LXIR **out);
int lj_xi_helper_prepare(lua_State *L, GCfunc *fn, const LXIR **out);
int lj_xi_m8_helper_lookup(lua_State *L, GCfunc *orig, const LXIR *xi,
			   int attach, const LXIR **out);

/* -- Separate M5 JIT statistics ----------------------------------------- */

typedef struct XIJitStats {
  uint64_t compile_attempts;
  uint64_t compile_rejections;
  uint64_t trace_built;
  uint64_t trace_aborts;
  uint64_t callframe_compiled;
  uint64_t callframe_rejects;
  uint64_t callframe_trace_built;
  uint64_t callframe_trace_aborts;
  uint32_t last_reject_token;
} XIJitStats;

static XIJitStats xi_jit_stats;

static int xi_jit_stats_lua(lua_State *L)
{
  lua_createtable(L, 0, 9);
  lua_pushnumber(L, (lua_Number)xi_jit_stats.compile_attempts);
  lua_setfield(L, -2, "compile_attempts");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.compile_rejections);
  lua_setfield(L, -2, "compile_rejections");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.trace_built);
  lua_setfield(L, -2, "trace_built");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.trace_aborts);
  lua_setfield(L, -2, "trace_aborts");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.callframe_compiled);
  lua_setfield(L, -2, "callframe_compiled");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.callframe_rejects);
  lua_setfield(L, -2, "callframe_rejects");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.callframe_trace_built);
  lua_setfield(L, -2, "callframe_trace_built");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.callframe_trace_aborts);
  lua_setfield(L, -2, "callframe_trace_aborts");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.last_reject_token);
  lua_setfield(L, -2, "last_reject_token");
  return 1;
}

static int xi_jit_statsreset_lua(lua_State *L)
{
  memset(&xi_jit_stats, 0, sizeof(xi_jit_stats));
  return 0;
}

static int xi_jit_call(lua_State *L)
{
  int nargs = (int)(L->top - L->base);
  return lj_xi_call_original(L, nargs);
}

#if LJ_HASJIT
/* -- v5 callframe static admission/reject map ---------------------------- */

static const char *xi_cf_token_name(uint32_t tok)
{
  switch (tok) {
  case XI_CF_REJ_NONE: return "NONE";
  case XI_CF_REJ_PROTO_FLAGS: return "PROTO_FLAGS";
  case XI_CF_REJ_VARARG: return "VARARG";
  case XI_CF_REJ_FFI: return "FFI";
  case XI_CF_REJ_CALLM: return "CALLM";
  case XI_CF_REJ_CALLT: return "CALLT";
  case XI_CF_REJ_TAILCALL: return "TAILCALL";
  case XI_CF_REJ_METAMETHOD: return "METAMETHOD";
  case XI_CF_REJ_ALLOC: return "ALLOC";
  case XI_CF_REJ_WEAK_GC: return "WEAK_GC";
  case XI_CF_REJ_RECURSION: return "RECURSION";
  case XI_CF_REJ_STACK_OVERFLOW: return "STACK_OVERFLOW";
  case XI_CF_REJ_CLOSURE_SWAP: return "CLOSURE_SWAP";
  case XI_CF_REJ_UPVALUEJOIN: return "UPVALUEJOIN";
  case XI_CF_REJ_NARGS_CHANGE: return "NARGS_CHANGE";
  case XI_CF_REJ_MULTI_CALL: return "MULTI_CALL";
  case XI_CF_REJ_SHAPE: return "SHAPE";
  case XI_CF_REJ_NOT_LOOP: return "NOT_LOOP";
  case XI_CF_REJ_CALLEE_SIDECAR: return "CALLEE_SIDECAR";
  case XI_CF_REJ_CALLEE_UNVERIFIED: return "CALLEE_UNVERIFIED";
  default: return "UNKNOWN";
  }
}

static int xi_cf_reject(lua_State *L, uint32_t tok, const char *msg)
{
  char buf[256];
  xi_jit_stats.callframe_rejects++;
  xi_jit_stats.last_reject_token = tok;
  snprintf(buf, sizeof(buf), "XI_CF_REJ_%s: %s",
	   xi_cf_token_name(tok), msg ? msg : "rejected");
  lua_pushnil(L);
  lua_pushstring(L, buf);
  return 2;
}

static uint64_t xi_cf_uv_hash(lua_State *L, GCfunc *fn, uint32_t uv)
{
  uint64_t x = U64x(cbf29ce4, 84222325);
  cTValue *tv;
  if (!fn || !isluafunc(fn) || uv >= fn->l.nupvalues) return 0;
  tv = uvval(&gcref(fn->l.uvptr[uv])->uv);
  if (tvisfunc(tv)) {
    GCfunc *cf = funcV(tv);
    if (isluafunc(cf))
      x ^= lj_xi_proto_fingerprint(L, funcproto(cf));
    else
      x ^= U64x(9e3779b9, 7f4a7c15);
  } else if (tvisnumber(tv)) {
    x ^= tv->u64;
  } else if (tvisstr(tv)) {
    GCstr *s = strV(tv);
    const char *p = strdata(s);
    uint32_t i;
    for (i = 0; i < s->len; i++)
      x = (x ^ (uint8_t)p[i]) * U64x(00000100, 000001b3);
  } else {
    x ^= (uint64_t)(uint32_t)itype(tv);
  }
  x ^= x >> 33;
  x *= U64x(ff51afd7, eded558c);
  x ^= x >> 33;
  return x ? x : 1;
}

/* Resolve the callee operand of a single BC_CALL to a lexical UGET (with
** optional simple MOV forwarding). Reject values coming from globals/tables
** or arbitrary mutable slots as closure-swap shapes.
*/
static int xi_cf_find_uget(lua_State *L, GCproto *pt, uint32_t callpc,
			   uint32_t func, uint32_t *uv_out)
{
  uint32_t pc = callpc, want = func, steps = 0;
  while (pc > 0 && steps < 8) {
    BCIns ins = lj_xi_norm_bc(L, pt, --pc);
    BCOp op = bc_op(ins);
    if (bc_a(ins) != want) continue;
    if (op == BC_UGET) {
      if (uv_out) *uv_out = bc_d(ins);
      return 1;
    }
    if (op == BC_MOV) {
      want = bc_d(ins);
      steps++;
      continue;
    }
    return 0;
  }
  return 0;
}

static GCfunc *xi_cf_resolve_fn(lua_State *L, GCfunc *fn, GCproto *pt,
				uint32_t callpc, uint32_t *uv_out)
{
  uint32_t uv = 0, cpc;
  GCfunc *cfn;
  cTValue *tv;
  if (!fn || !isluafunc(fn) || callpc >= pt->sizebc) return NULL;
  cpc = callpc;
  {
    BCIns cins = lj_xi_norm_bc(L, pt, cpc);
    if (bc_op(cins) != BC_CALL) return NULL;
    if (!xi_cf_find_uget(L, pt, cpc, bc_a(cins), &uv))
      return NULL;
  }
  if (uv >= fn->l.nupvalues) return NULL;
  if (gcref(fn->l.uvptr[uv]) == NULL) return NULL;
  tv = uvval(&gcref(fn->l.uvptr[uv])->uv);
  if (!tvisfunc(tv)) return NULL;
  cfn = funcV(tv);
  if (!isluafunc(cfn)) return NULL;
  if (uv_out) *uv_out = uv;
  return cfn;
}

static int xi_cf_caller_op_ok(BCOp op)
{
  switch (op) {
  case BC_MOV: case BC_NOT: case BC_UNM:
  case BC_KSHORT: case BC_KNUM: case BC_KPRI:
  case BC_ADDVN: case BC_SUBVN: case BC_MULVN:
  case BC_DIVVN: case BC_MODVN: case BC_ADDNV: case BC_SUBNV:
  case BC_MULNV: case BC_DIVNV: case BC_MODNV:
  case BC_ADDVV: case BC_SUBVV: case BC_MULVV:
  case BC_DIVVV: case BC_MODVV:
  case BC_ISLT: case BC_ISGE: case BC_ISLE: case BC_ISGT:
  case BC_ISEQV: case BC_ISNEV: case BC_ISEQS: case BC_ISNES:
  case BC_ISEQN: case BC_ISNEN: case BC_ISEQP: case BC_ISNEP:
  case BC_IST: case BC_ISF: case BC_ISTC: case BC_ISFC:
  case BC_JMP: case BC_LOOP:
  case BC_RET0: case BC_RET1: case BC_RET:
  case BC_UGET:
  case BC_USETV: case BC_USETN: case BC_USETP:
    return 1;
  default:
    return 0;
  }
}

static int xi_cf_callee_op_ok(BCOp op)
{
  switch (op) {
  case BC_MOV: case BC_NOT: case BC_UNM:
  case BC_KSHORT: case BC_KNUM: case BC_KPRI:
  case BC_ADDVN: case BC_SUBVN: case BC_MULVN:
  case BC_DIVVN: case BC_MODVN: case BC_ADDNV: case BC_SUBNV:
  case BC_MULNV: case BC_DIVNV: case BC_MODNV:
  case BC_ADDVV: case BC_SUBVV: case BC_MULVV:
  case BC_DIVVV: case BC_MODVV:
  case BC_ISLT: case BC_ISGE: case BC_ISLE: case BC_ISGT:
  case BC_ISEQV: case BC_ISNEV: case BC_ISEQS: case BC_ISNES:
  case BC_ISEQN: case BC_ISNEN: case BC_ISEQP: case BC_ISNEP:
  case BC_IST: case BC_ISF: case BC_ISTC: case BC_ISFC:
  case BC_JMP: case BC_TSETV: case BC_TSETS: case BC_TSETB:
  case BC_TGETV: case BC_TGETS: case BC_TGETB:
  case BC_USETV: case BC_USETN: case BC_USETP:
  case BC_RET0: case BC_RET1: case BC_RET:
    return 1;
  default:
    return 0;
  }
}

static uint32_t xi_cf_first_bad_usetv(lua_State *L, GCproto *pt);

static int xi_cf_scan_caller(lua_State *L, GCproto *pt, uint32_t *tok,
			     const char **msg, uint32_t *callpc,
			     uint32_t *nargs, uint32_t *eff_pc,
			     uint64_t *uset_mask)
{
  uint32_t i, ncalls = 0, nloops = 0, looppc = 0, bad_usetv;
  uint8_t owned[256];
  uint8_t rkind[256];  /* 0 unknown, 1 numeric, 2 primitive bool/nil */
  if (pt->flags & PROTO_VARARG) {
    *tok = XI_CF_REJ_VARARG; *msg = "caller is vararg"; return 0;
  }
  if (pt->flags & PROTO_FFI) {
    *tok = XI_CF_REJ_FFI; *msg = "caller has FFI flag"; return 0;
  }
  if (pt->flags & (PROTO_CHILD|PROTO_NOJIT|PROTO_ILOOP)) {
    *tok = XI_CF_REJ_PROTO_FLAGS; *msg = "caller has unsupported flags"; return 0;
  }
  if (pt->sizebc < 2 || pt->sizebc > LXIR_MAX_BCINS+1) {
    *tok = XI_CF_REJ_SHAPE; *msg = "caller bytecode size out of limits"; return 0;
  }
  if (bc_op(lj_xi_norm_bc(L, pt, 0)) != BC_FUNCF) {
    *tok = XI_CF_REJ_PROTO_FLAGS; *msg = "caller is not a fixed-arg Lua function"; return 0;
  }
  /* Locate the single natural loop header first, so pre-loop allocation
  ** and closure prologue region is distinguished from the traced body.
  ** Also pre-scan multi-result/tailcall opcodes so their explicit tokens are
  ** not shadowed by an inner fixed-result BC_CALL.
  */
  for (i = 1; i < pt->sizebc; i++) {
    BCOp op = bc_op(lj_xi_norm_bc(L, pt, i));
    if (op == BC_CALLM || op == BC_CALLMT) {
      *tok = XI_CF_REJ_CALLM; *msg = "multi-result CALLM/CALLMT rejected"; return 0;
    }
    if (op == BC_CALLT) {
      *tok = XI_CF_REJ_CALLT; *msg = "tail call CALLT rejected"; return 0;
    }
    if (op == BC_LOOP) {
      nloops++;
      if (nloops == 1) looppc = i;
      else {
	*tok = XI_CF_REJ_NOT_LOOP; *msg = "caller must have one BC_LOOP"; return 0;
      }
    }
  }
  if (nloops != 1) {
    *tok = XI_CF_REJ_NOT_LOOP; *msg = "caller requires exactly one BC_LOOP"; return 0;
  }
  memset(owned, 0, sizeof(owned));
  memset(rkind, 0, sizeof(rkind));
  {
    uint32_t pk;
    for (pk = 0; pk < pt->numparams && pk < 256u; pk++)
      rkind[pk] = 4;  /* caller parameter: runtime primitive-checked */
  }
  *callpc = XI_NODEF;
  *nargs = 0;
  *eff_pc = XI_NO_EFFECT_PC;
  *uset_mask = 0;
  bad_usetv = xi_cf_first_bad_usetv(L, pt);
  for (i = 1; i < pt->sizebc; i++) {
    BCIns ins = lj_xi_norm_bc(L, pt, i);
    BCOp op = bc_op(ins);
    uint32_t ra = bc_a(ins);
    int prologue = (i < looppc);
    if (bcmode_a(op) == BCMdst && ra < 256) {
      owned[ra] = 0;
      rkind[ra] = 0;
    }
    switch (op) {
    case BC_CALLM:
    case BC_CALLMT:
    case BC_CALLT:
      /* Handled by the pre-scan above. */
      break;
    case BC_CALL:
      ncalls++;
      if (ncalls > 1) {
	*tok = XI_CF_REJ_MULTI_CALL; *msg = "S1 accepts one BC_CALL site"; return 0;
      }
      if (bc_b(ins) == 0 || bc_c(ins) == 0) {
	*tok = XI_CF_REJ_NARGS_CHANGE; *msg = "CALL must have fixed result count and fixed nargs"; return 0;
      }
      *callpc = i;
      *nargs = (uint32_t)bc_c(ins) - 1u;
      break;
    case BC_ITERC: case BC_ITERN:
      *tok = XI_CF_REJ_RECURSION; *msg = "iterator call rejected"; return 0;
    case BC_VARG:
      *tok = XI_CF_REJ_VARARG; *msg = "caller vararg opcode rejected"; return 0;
    case BC_TNEW: case BC_TDUP:
      if (!prologue) {
	*tok = XI_CF_REJ_ALLOC; *msg = "caller allocation inside loop rejected"; return 0;
      }
      if (ra < 256) owned[ra] = 1;
      break;
    case BC_KSTR: case BC_KCDATA:
      *tok = XI_CF_REJ_ALLOC; *msg = "caller string/GC constant rejected"; return 0;
    case BC_FNEW: case BC_UCLO:
      *tok = XI_CF_REJ_CLOSURE_SWAP; *msg = "caller closure creation rejected"; return 0;
    case BC_GGET: case BC_GSET:
      *tok = XI_CF_REJ_CLOSURE_SWAP; *msg = "non-lexical callee lookup rejected"; return 0;
    case BC_TGETV: case BC_TGETS: case BC_TGETB: {
      uint32_t base = bc_b(ins);
      if (base >= 256 || !owned[base]) {
	*tok = XI_CF_REJ_METAMETHOD; *msg = "caller table read on non-owned base rejected"; return 0;
      }
      break;
    }
    case BC_TSETV: case BC_TSETS: case BC_TSETB: {
      uint32_t base = bc_b(ins);
      if (base >= 256 || !owned[base]) {
	*tok = XI_CF_REJ_SHAPE; *msg = "caller parameter/aliased table store rejected"; return 0;
      }
      if (!prologue && *eff_pc == XI_NO_EFFECT_PC)
	*eff_pc = i;  /* caller-owned table-store effect commit source PC */
      break;
    }
    case BC_USETV: {
      uint32_t vd = bc_d(ins);
      uint8_t vk = (vd < 256) ? rkind[vd] : 0;
      if (i == bad_usetv || vd >= 256 || (vk & 7u) == 0 ||
	  (vk == 4 && vd >= pt->numparams)) {
	*tok = XI_CF_REJ_UPVALUEJOIN;
	*msg = (i == bad_usetv) ?
	  "caller loop-carried non-primitive upvalue store rejected" :
	  "caller non-primitive upvalue store rejected";
	return 0;
      }
      /* fall through */
    }
    case BC_USETN: case BC_USETP:
      if (ra >= 64u) {
	*tok = XI_CF_REJ_UPVALUEJOIN;
	*msg = "caller upvalue store index out of S1 limit";
	return 0;
      }
      *uset_mask |= (uint64_t)1u << ra;
      /* Numeric/primitive upvalue stores are official-recorder effects;
      ** the callframe trace uses per-bytecode pre-instruction hook guards
      ** so post-effect exits resume strictly at the next bytecode. */
      break;
    case BC_USETS:
      *tok = XI_CF_REJ_UPVALUEJOIN; *msg = "caller string upvalue store rejected"; return 0;
    case BC_LOOP:
      break;
    case BC_KSHORT: case BC_KNUM:
    case BC_ADDVN: case BC_SUBVN: case BC_MULVN: case BC_DIVVN:
    case BC_MODVN: case BC_ADDNV: case BC_SUBNV: case BC_MULNV:
    case BC_DIVNV: case BC_MODNV: case BC_ADDVV: case BC_SUBVV:
    case BC_MULVV: case BC_DIVVV: case BC_MODVV: case BC_UNM:
      if (ra < 256) rkind[ra] = 1;
      break;
    case BC_KPRI: case BC_NOT:
      if (ra < 256) rkind[ra] = 2;
      break;
    case BC_FORI: case BC_FORL: case BC_ITERL:
      *tok = XI_CF_REJ_NOT_LOOP; *msg = "numeric/generic loop rejected in S1"; return 0;
    case BC_MOV:
      if (ra < 256) {
	uint32_t md = bc_d(ins);
	if (md < 256) {
	  if (owned[md]) owned[ra] = 1;
	  if (md < 256) rkind[ra] = rkind[md];
	} else {
	  rkind[ra] = 0;
	}
      }
      break;
    default:
      if (!xi_cf_caller_op_ok(op)) {
	*tok = XI_CF_REJ_SHAPE; *msg = "caller opcode outside S1 shape"; return 0;
      }
      break;
    }
  }
  if (ncalls != 1) {
    *tok = XI_CF_REJ_MULTI_CALL; *msg = "caller requires exactly one BC_CALL"; return 0;
  }
  return 1;
}

static int xi_cf_scan_callee(lua_State *L, GCproto *pt, uint32_t *tok,
			     const char **msg, uint32_t *eff_class,
			     uint32_t *eff_pc, uint64_t *uset_mask)
{
  uint32_t i, bad_usetv;
  int retseen = 0;
  uint8_t rkind[256];
  memset(rkind, 0, sizeof(rkind));
  {
    uint32_t pk;
    for (pk = 0; pk < pt->numparams && pk < 256u; pk++)
      rkind[pk] = 4;  /* callee parameter: runtime primitive-checked */
  }
  *uset_mask = 0;
  if (pt->flags & PROTO_VARARG) {
    *tok = XI_CF_REJ_VARARG; *msg = "callee is vararg"; return 0;
  }
  if (pt->flags & PROTO_FFI) {
    *tok = XI_CF_REJ_FFI; *msg = "callee has FFI flag"; return 0;
  }
  if (pt->flags & (PROTO_CHILD|PROTO_NOJIT|PROTO_ILOOP)) {
    *tok = XI_CF_REJ_PROTO_FLAGS; *msg = "callee has unsupported flags"; return 0;
  }
  if (pt->sizebc < 2 || pt->sizebc > LXIR_MAX_BCINS+1) {
    *tok = XI_CF_REJ_SHAPE; *msg = "callee bytecode size out of limits"; return 0;
  }
  if (bc_op(lj_xi_norm_bc(L, pt, 0)) != BC_FUNCF) {
    *tok = XI_CF_REJ_PROTO_FLAGS; *msg = "callee is not a fixed-arg Lua function"; return 0;
  }
  *eff_class = XI_CF_FX_NONE;
  *eff_pc = XI_NO_EFFECT_PC;
  bad_usetv = xi_cf_first_bad_usetv(L, pt);
  for (i = 1; i < pt->sizebc; i++) {
    BCOp op = bc_op(lj_xi_norm_bc(L, pt, i));
    if (op == BC_CALLM || op == BC_CALLMT) {
      *tok = XI_CF_REJ_CALLM; *msg = "callee CALLM rejected"; return 0;
    }
    if (op == BC_CALLT) {
      *tok = XI_CF_REJ_TAILCALL; *msg = "callee tailcall rejected"; return 0;
    }
  }
  for (i = 1; i < pt->sizebc; i++) {
    BCIns ins = lj_xi_norm_bc(L, pt, i);
    BCOp op = bc_op(ins);
    uint32_t ra = bc_a(ins);
    if (bcmode_a(op) == BCMdst && ra < 256)
      rkind[ra] = 0;
    switch (op) {
    case BC_TSETV: case BC_TSETS: case BC_TSETB:
      *tok = XI_CF_REJ_SHAPE;
      *msg = "callee parameter/aliased table store rejected";
      return 0;
    case BC_TGETV: case BC_TGETS: case BC_TGETB:
      break;
    case BC_CALL:
      *tok = XI_CF_REJ_RECURSION; *msg = "nested callee call rejected"; return 0;
    case BC_CALLM: case BC_CALLMT:
    case BC_CALLT:
      /* Handled by the pre-scan above. */
      break;
    case BC_ITERC: case BC_ITERN: case BC_ITERL:
    case BC_FORI: case BC_FORL: case BC_LOOP:
      *tok = XI_CF_REJ_RECURSION; *msg = "callee loop/iterator rejected"; return 0;
    case BC_VARG:
      *tok = XI_CF_REJ_VARARG; *msg = "callee vararg opcode rejected"; return 0;
    case BC_UGET:
      break;
    case BC_USETV: {
      uint32_t vd = bc_d(ins);
      uint8_t vk = (vd < 256) ? rkind[vd] : 0;
      if (i == bad_usetv || vd >= 256 || (vk & 7u) == 0 ||
	  (vk == 4 && vd >= pt->numparams)) {
	*tok = XI_CF_REJ_UPVALUEJOIN;
	*msg = (i == bad_usetv) ?
	  "callee loop-carried non-primitive upvalue store rejected" :
	  "callee non-primitive upvalue store rejected";
	return 0;
      }
      /* fall through */
    }
    case BC_USETN: case BC_USETP:
      if (ra >= 64u) {
	*tok = XI_CF_REJ_UPVALUEJOIN;
	*msg = "callee upvalue store index out of S1 limit";
	return 0;
      }
      *uset_mask |= (uint64_t)1u << ra;
      /* Numeric/primitive callee upvalue mutation (P6) is recorded by the
      ** official recorder with USTORE/OBAR barriers and pre-instruction
      ** guards; string (GC) upvalue stores stay rejected pre-effect. */
      break;
    case BC_USETS:
      *tok = XI_CF_REJ_UPVALUEJOIN;
      *msg = "callee string upvalue store rejected in S1";
      return 0;
    case BC_KSHORT: case BC_KNUM:
    case BC_ADDVN: case BC_SUBVN: case BC_MULVN: case BC_DIVVN:
    case BC_MODVN: case BC_ADDNV: case BC_SUBNV: case BC_MULNV:
    case BC_DIVNV: case BC_MODNV: case BC_ADDVV: case BC_SUBVV:
    case BC_MULVV: case BC_DIVVV: case BC_MODVV: case BC_UNM:
      if (ra < 256) rkind[ra] = 1;
      break;
    case BC_KPRI: case BC_NOT:
      if (ra < 256) rkind[ra] = 2;
      break;
    case BC_MOV:
      if (ra < 256 && bc_d(ins) < 256) rkind[ra] = rkind[bc_d(ins)];
      break;
    case BC_TNEW: case BC_TDUP: case BC_KSTR: case BC_KCDATA:
      *tok = XI_CF_REJ_ALLOC; *msg = "callee allocation/replacement rejected"; return 0;
    case BC_FNEW: case BC_UCLO:
      *tok = XI_CF_REJ_CLOSURE_SWAP; *msg = "callee closure creation rejected"; return 0;
    case BC_GGET: case BC_GSET:
      *tok = XI_CF_REJ_METAMETHOD; *msg = "callee global access rejected"; return 0;
    case BC_RET0: case BC_RET1: case BC_RET:
      retseen = 1;
      break;
    default:
      if (!xi_cf_callee_op_ok(op)) {
	*tok = XI_CF_REJ_SHAPE; *msg = "callee opcode outside S1 profile"; return 0;
      }
      break;
    }
  }
  if (!retseen) {
    *tok = XI_CF_REJ_SHAPE; *msg = "callee has no return"; return 0;
  }
  return 1;
}

static int xi_cf_callee_uses_table(lua_State *L, GCproto *cpt)
{
  uint32_t i;
  for (i = 1; i < cpt->sizebc; i++) {
    BCOp op = bc_op(lj_xi_norm_bc(L, cpt, i));
    switch (op) {
    case BC_TSETV: case BC_TSETS: case BC_TSETB:
    case BC_TGETV: case BC_TGETS: case BC_TGETB:
      return 1;
    default:
      break;
    }
  }
  return 0;
}

static int xi_cf_value_reject(lua_State *L, cTValue *tv, int check_mt,
			      uint32_t *tok)
{
  if (tvistab(tv)) {
    GCtab *mt = tabref(tabV(tv)->metatable);
    if (mt != NULL) {
      const TValue *mode = lj_meta_fastg(G(L), mt, MM_mode);
      if (mode && tvisstr(mode)) {
	const char *p = strVdata(mode);
	while (*p) {
	  if (*p == 'k' || *p == 'v') {
	    *tok = XI_CF_REJ_WEAK_GC;
	    return 1;
	  }
	  p++;
	}
      }
      if (check_mt) {
	*tok = XI_CF_REJ_METAMETHOD;
	return 1;
      }
    }
  } else if (tvisudata(tv)) {
    GCtab *mt = tabref(udataV(tv)->metatable);
    if (mt != NULL) {
      if (lj_meta_fastg(G(L), mt, MM_gc) != NULL) {
	*tok = XI_CF_REJ_WEAK_GC;
	return 1;
      }
      if (check_mt) {
	*tok = XI_CF_REJ_METAMETHOD;
	return 1;
      }
    }
  }
  return 0;
}

static int xi_cf_upvalues_reject(lua_State *L, GCfunc *fn, int check_mt,
				 uint32_t *tok)
{
  uint32_t k;
  if (!L || !fn || !isluafunc(fn)) return 0;
  for (k = 0; k < fn->l.nupvalues; k++) {
    GCupval *uv;
    if (gcref(fn->l.uvptr[k]) == NULL) continue;
    uv = &gcref(fn->l.uvptr[k])->uv;
    if (xi_cf_value_reject(L, uvval(uv), check_mt, tok)) return 1;
  }
  return 0;
}

static int xi_cf_store_upvalues_reject(lua_State *L, GCfunc *fn,
				       uint64_t mask, uint32_t *tok)
{
  uint32_t k;
  if (!L || !fn || !isluafunc(fn)) return 0;
  for (k = 0; k < fn->l.nupvalues && k < 64u; k++) {
    GCupval *uv;
    cTValue *tv;
    if (!(mask & ((uint64_t)1u << k))) continue;
    if (gcref(fn->l.uvptr[k]) == NULL) continue;
    uv = &gcref(fn->l.uvptr[k])->uv;
    tv = uvval(uv);
    if (tvisnumber(tv) || tvisnil(tv) || tvistrue(tv) || tvisfalse(tv))
      continue;
    *tok = XI_CF_REJ_UPVALUEJOIN;
    return 1;
  }
  return 0;
}

static int xi_cf_primitive_tv(cTValue *tv)
{
  return tvisnumber(tv) || tvisnil(tv) || tvistrue(tv) || tvisfalse(tv);
}

static uint64_t xi_cf_uset_mask_proto(lua_State *L, GCproto *pt)
{
  uint64_t mask = 0;
  uint32_t i;
  if (!L || !pt) return 0;
  for (i = 1; i < pt->sizebc; i++) {
    BCIns ins = lj_xi_norm_bc(L, pt, i);
    BCOp op = bc_op(ins);
    if (op == BC_USETV || op == BC_USETN || op == BC_USETP) {
      uint32_t ra = bc_a(ins);
      if (ra < 64u) mask |= (uint64_t)1u << ra;
    }
  }
  return mask;
}

/* Clearing the immutable hint for callframe closures forces the official
** recorder to emit guarded ULOAD/UREFC accesses instead of constifying
** closed upvalues. A later debug.setupvalue/upvaluejoin must guard-exit
** before the call/store and never execute a stale helper closure.
*/
static void xi_cf_deconstify_upvalues(GCfunc *fn)
{
  uint32_t k;
  if (!fn || !isluafunc(fn)) return;
  for (k = 0; k < fn->l.nupvalues; k++) {
    GCupval *uv;
    if (gcref(fn->l.uvptr[k]) == NULL) continue;
    uv = &gcref(fn->l.uvptr[k])->uv;
    uv->immutable = 0;
  }
}

static uint8_t xi_cf_join_kind(uint8_t a, uint8_t b)
{
  if (a == 0 || b == 0) return 0;
  return (uint8_t)(a | b);
}

static void xi_cf_kind_transfer(lua_State *L, GCproto *pt, uint32_t pc,
				uint8_t *kind)
{
  BCIns ins = lj_xi_norm_bc(L, pt, pc);
  BCOp op = bc_op(ins);
  uint32_t ra = bc_a(ins);
  if (ra >= 256) return;
  switch (op) {
  case BC_MOV: {
    uint32_t rd = bc_d(ins);
    kind[ra] = (rd < 256) ? kind[rd] : 0;
    break;
  }
  case BC_KSHORT: case BC_KNUM:
  case BC_ADDVN: case BC_SUBVN: case BC_MULVN: case BC_DIVVN:
  case BC_MODVN: case BC_ADDNV: case BC_SUBNV: case BC_MULNV:
  case BC_DIVNV: case BC_MODNV: case BC_ADDVV: case BC_SUBVV:
  case BC_MULVV: case BC_DIVVV: case BC_MODVV: case BC_UNM:
    kind[ra] = 1;
    break;
  case BC_KPRI: case BC_NOT:
    kind[ra] = 2;
    break;
  default:
    if (bcmode_a(op) == BCMdst)
      kind[ra] = 0;
    break;
  }
}

static void xi_cf_scan_kinds(lua_State *L, GCproto *pt,
			     uint32_t from, uint32_t to,
			     uint8_t *kind, uint32_t *bad)
{
  uint32_t i;
  for (i = from; i <= to && i < pt->sizebc; i++) {
    BCIns ins = lj_xi_norm_bc(L, pt, i);
    if (bc_op(ins) == BC_USETV) {
      uint32_t d = bc_d(ins);
      if (d >= 256 || kind[d] == 0)
	if (i < *bad) *bad = i;
    }
    xi_cf_kind_transfer(L, pt, i, kind);
  }
}

/* Find the first USETV whose source register may carry a non-primitive at
** runtime, including loop-carried values across the backedge. Register kind
** 0 is unknown/non-primitive; non-zero bits are numeric(1), bool/nil(2), and
** runtime-checked parameter(4). The loop header is iterated to a fixed point
** so a value written later in the loop (e.g. z = s) is seen at the earlier
** USETV on the next iteration.
*/
static uint32_t xi_cf_first_bad_usetv(lua_State *L, GCproto *pt)
{
  uint8_t kind[256], hstate[256], state[256], newh[256];
  uint32_t i, pk, looppc = 0, loop_end, bad;
  int hasloop = 0, hasback = 0;
  if (!L || !pt || pt->sizebc < 2) return 0;
  bad = pt->sizebc;
  memset(kind, 0, sizeof(kind));
  for (pk = 0; pk < pt->numparams && pk < 256u; pk++)
    kind[pk] = 4;
  for (i = 1; i < pt->sizebc; i++) {
    if (bc_op(lj_xi_norm_bc(L, pt, i)) == BC_LOOP && !hasloop) {
      looppc = i; hasloop = 1;
    }
  }
  if (!hasloop) {
    xi_cf_scan_kinds(L, pt, 1, pt->sizebc - 1, kind, &bad);
    return bad;
  }
  if (looppc > 1)
    xi_cf_scan_kinds(L, pt, 1, looppc - 1, kind, &bad);
  memcpy(hstate, kind, sizeof(hstate));
  loop_end = pt->sizebc - 1;
  for (i = looppc + 1; i < pt->sizebc; i++) {
    BCIns ins = lj_xi_norm_bc(L, pt, i);
    if (bc_op(ins) == BC_JMP) {
      int64_t t = (int64_t)i + 1 + (int64_t)bc_j(ins);
      if (t >= 1 && t <= (int64_t)looppc) {
	loop_end = i; hasback = 1;
      }
    }
  }
  if (!hasback) loop_end = pt->sizebc - 1;
  memcpy(state, hstate, sizeof(state));
  for (i = 0; i < 32u; i++) {
    uint32_t r;
    memcpy(state, hstate, sizeof(state));
    xi_cf_scan_kinds(L, pt, looppc, loop_end, state, &bad);
    for (r = 0; r < 256u; r++)
      newh[r] = xi_cf_join_kind(hstate[r], state[r]);
    if (memcmp(newh, hstate, sizeof(hstate)) == 0)
      break;
    memcpy(hstate, newh, sizeof(hstate));
  }
  /* Post-loop code executes once with the loop-exit state (conservative). */
  if (loop_end + 1 < pt->sizebc)
    xi_cf_scan_kinds(L, pt, loop_end + 1, pt->sizebc - 1, state, &bad);
  return bad;
}

static int xi_cf_param_uset_reject(lua_State *L, GCproto *pt,
				   uint32_t base, uint32_t *tok)
{
  uint32_t i;
  if (!L || !pt) return 0;
  for (i = 1; i < pt->sizebc; i++) {
    BCIns ins = lj_xi_norm_bc(L, pt, i);
    if (bc_op(ins) == BC_USETV) {
      uint32_t d = bc_d(ins);
      if (d < pt->numparams) {
	uint32_t slot = base + d;
	if (slot >= 256u || !xi_cf_primitive_tv(&L->base[slot])) {
	  *tok = XI_CF_REJ_UPVALUEJOIN;
	  return 1;
	}
      }
    }
  }
  return 0;
}

static int xi_cf_meta_reject(const XICallSite *cs, GCproto *cpt, lua_State *L,
			     BCReg callbase, uint32_t *tok)
{
  uint32_t k;
  int check_mt;
  if (!cs || !cpt || !L) return 0;
  check_mt = xi_cf_callee_uses_table(L, cpt);
  for (k = 0; k < cs->nargs; k++) {
    uint32_t slot = (uint32_t)callbase + 1u + LJ_FR2 + k;
    cTValue *tv;
    if (slot >= 256u) continue;
    tv = &L->base[slot];
    if (xi_cf_value_reject(L, tv, check_mt, tok)) return 1;
  }
  return 0;
}

static int xi_cf_scope_reject(lua_State *L, GCproto *pt, GCfunc *fn,
			      GCfunc *cfn, const XICallSite *cs,
			      BCReg callbase, uint32_t *tok, int at_entry)
{
  uint32_t k;
  int check_mt;
  if (!cs || !pt || !L) return 0;
  for (k = 0; k < pt->numparams && k < 255u; k++) {
    if (xi_cf_value_reject(L, &L->base[k], 0, tok)) return 1;
  }
  if (xi_cf_upvalues_reject(L, fn, 0, tok)) return 1;
  if (cfn) {
    check_mt = xi_cf_callee_uses_table(L, funcproto(cfn));
    if (xi_cf_upvalues_reject(L, cfn, check_mt, tok)) return 1;
  }
  if (xi_cf_store_upvalues_reject(L, fn, xi_cf_uset_mask_proto(L, pt), tok))
    return 1;
  if (cfn && xi_cf_store_upvalues_reject(L, cfn,
					 xi_cf_uset_mask_proto(L, funcproto(cfn)), tok))
    return 1;
  if (xi_cf_param_uset_reject(L, pt, 0, tok)) return 1;
  /* At function entry the call-site argument slots in this frame have not
  ** been evaluated yet. Only checks over parameters, upvalues and store
  ** targets are meaningful until the call executes. */
  if (!at_entry) {
    if (cfn && xi_cf_param_uset_reject(L, funcproto(cfn),
				       (uint32_t)callbase + 1u + LJ_FR2, tok))
      return 1;
    if (xi_cf_meta_reject(cs, cfn ? funcproto(cfn) : NULL, L, callbase, tok))
      return 1;
  }
  return 0;
}

#endif /* LJ_HASJIT */


static int xi_jit_compile_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi;
  char err[160];
  xi_jit_stats.compile_attempts++;
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base))) {
    xi_jit_stats.compile_rejections++;
    lua_pushnil(L);
    lua_pushliteral(L, "expected a Lua function");
    return 2;
  }
  fn = funcV(L->base);
  pt = funcproto(fn);
#if !LJ_HASJIT
  UNUSED(xi);
  UNUSED(err);
  UNUSED(pt);
  xi_jit_stats.compile_rejections++;
  lua_pushnil(L);
  lua_pushliteral(L, "JIT compiler not available");
  return 2;
#else
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP)) {
    xi_jit_stats.compile_rejections++;
    lua_pushnil(L);
    lua_pushliteral(L, "prototype has unsupported flags for M8 JIT");
    return 2;
  }
  {
    LXIR *tmp = NULL;
    int attached = 0;
    xi = proto_xi(pt);
    if (!xi) {
      if (!lj_xi_compile_proto(L, pt, &tmp, err, sizeof(err))) {
	xi_jit_stats.compile_rejections++;
	lua_pushnil(L);
	lua_pushstring(L, err[0] ? err : "XI compile failed");
	return 2;
      }
      xi = tmp;
    } else {
      attached = 1;
    }
    if (xi->magic == LXIR_MAGIC && xi->size >= sizeof(LXIR) &&
	xi_is_callframe(xi)) {
      if (tmp) lj_mem_free(G(L), tmp, tmp->size);
      xi_jit_stats.compile_rejections++;
      lua_pushnil(L);
      lua_pushliteral(L, "XI v5 callframe sidecar rejected by legacy compile API");
      return 2;
    }
    if (!lj_xi_verify(L, pt, xi, err, sizeof(err))) {
      if (tmp) lj_mem_free(G(L), tmp, tmp->size);
      xi_jit_stats.compile_rejections++;
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "XI verify failed");
      return 2;
    }
    lj_xi_update_flags(L, pt, xi);
    if (!(xi->flags & XI_F_JIT_ELIGIBLE)) {
      if (tmp) lj_mem_free(G(L), tmp, tmp->size);
      xi_jit_stats.compile_rejections++;
      lua_pushnil(L);
      lua_pushliteral(L, "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT");
      return 2;
    }
    {
      const LXIR *hxi = NULL;
      if (lj_xi_m8_helper_lookup(L, fn, xi, 1, &hxi) == 0) {
	if (tmp) lj_mem_free(G(L), tmp, tmp->size);
	xi_jit_stats.compile_rejections++;
	lua_pushnil(L);
	lua_pushliteral(L, "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT");
	return 2;
      }
    }
    if (!attached && tmp) setmref(pt->xi, tmp);
    lj_trace_flushproto(G(L), pt);
  }
  lua_pushvalue(L, 1);
  lua_pushcclosure(L, xi_jit_call, 1);
  return 1;
#endif
}

static int xi_jit_compile_callframe_lua(lua_State *L)
{
  GCfunc *fn, *cfn;
  GCproto *pt, *cpt;
  LXIR *existing, *cxi;
  LXIR *tmp = NULL;
  XICallFrameReq req;
  uint32_t tok = XI_CF_REJ_SHAPE, callpc = 0, nargs = 0;
  uint32_t eff_class = XI_CF_FX_NONE, eff_pc = XI_NO_EFFECT_PC, uv = 0;
  uint32_t caller_eff_pc = XI_NO_EFFECT_PC;
  uint64_t caller_uset = 0, callee_uset = 0;
  uint64_t fp;
  const char *msg = "rejected";
  char err[192];
  xi_jit_stats.compile_attempts++;
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base))) {
    return xi_cf_reject(L, XI_CF_REJ_SHAPE, "expected a Lua function");
  }
  if (L->top > L->base + 1) {
    return xi_cf_reject(L, XI_CF_REJ_SHAPE,
			"compile_callframe takes one argument; use preload_callframe for blobs");
  }
  fn = funcV(L->base);
  pt = funcproto(fn);
#if !LJ_HASJIT
  xi_jit_stats.callframe_rejects++;
  xi_jit_stats.last_reject_token = XI_CF_REJ_PROTO_FLAGS;
  lua_pushnil(L);
  lua_pushliteral(L, "JIT compiler not available");
  return 2;
#else
  if (!xi_cf_scan_caller(L, pt, &tok, &msg, &callpc, &nargs,
			 &caller_eff_pc, &caller_uset))
    return xi_cf_reject(L, tok, msg);
  cfn = xi_cf_resolve_fn(L, fn, pt, callpc, &uv);
  if (!cfn)
    return xi_cf_reject(L, XI_CF_REJ_CLOSURE_SWAP,
			"callee operand is not a stable lexical UGET closure");
  cpt = funcproto(cfn);
  if (!xi_cf_scan_callee(L, cpt, &tok, &msg, &eff_class, &eff_pc,
			 &callee_uset))
    return xi_cf_reject(L, tok, msg);
  xi_cf_deconstify_upvalues(fn);
  xi_cf_deconstify_upvalues(cfn);
  if (xi_cf_store_upvalues_reject(L, fn, caller_uset, &tok) ||
      xi_cf_store_upvalues_reject(L, cfn, callee_uset, &tok))
    return xi_cf_reject(L, tok,
			"string/GC upvalue store target rejected");
  if (nargs > (uint32_t)cpt->numparams)
    return xi_cf_reject(L, XI_CF_REJ_NARGS_CHANGE,
			"callee called with more args than fixed parameters");
  if (xi_cf_upvalues_reject(L, fn, 0, &tok) ||
      xi_cf_upvalues_reject(L, cfn, xi_cf_callee_uses_table(L, cpt), &tok))
    return xi_cf_reject(L, tok,
			"weak/finalizer or metatable capture rejected");
  if (caller_eff_pc != XI_NO_EFFECT_PC) {
    eff_class = XI_CF_FX_TABLE_STORE;
    eff_pc = caller_eff_pc;
  }
  if (1u + pt->framesize + 1u + LJ_FR2 + cpt->framesize >= LJ_MAX_JSLOTS)
    return xi_cf_reject(L, XI_CF_REJ_STACK_OVERFLOW,
			"inline caller+callee frame exceeds Lua stack slots");
  fp = lj_xi_proto_fingerprint(L, cpt);
  memset(&req, 0, sizeof(req));
  req.has_callsite = 1;
  req.call_srcpc = callpc;
  req.ret_srcpc = callpc + 1u;
  req.nresults = 1;
  req.nargs = nargs;
  req.effect_class = eff_class;
  req.effect_commit_pc = eff_pc;
  req.reject_token = 0;
  req.callee_version = LXIR_VERSION_V5;
  req.callee_flags = 0;
  req.callee_sizebc = cpt->sizebc;
  req.callee_sizekgc = cpt->sizekgc;
  req.callee_numparams = cpt->numparams;
  req.callee_framesize = cpt->framesize;
  req.callee_fp = fp;
  req.caller_uv_hash = xi_cf_uv_hash(L, fn, uv);
  existing = proto_xi(pt);
  if (existing) {
    if (existing->magic == LXIR_MAGIC &&
	existing->size >= sizeof(LXIR) &&
	existing->version == LXIR_VERSION_V5 &&
	existing->flags == XI_F_CALLFRAME &&
	existing->ncallsites == 1u &&
	existing->off_callsites < existing->size &&
	existing->nloops == 1u) {
      const XICallSite *row = xi_callsites(existing);
      if (row->call_srcpc == req.call_srcpc &&
	  row->ret_srcpc == req.ret_srcpc &&
	  row->nresults == req.nresults &&
	  row->nargs == req.nargs &&
	  row->effect_class == req.effect_class &&
	  row->effect_commit_pc == req.effect_commit_pc &&
	  row->callee_fp == req.callee_fp &&
	  row->caller_uv_hash == req.caller_uv_hash &&
	  lj_xi_verify(L, pt, existing, err, sizeof(err))) {
	xi_jit_stats.last_reject_token = XI_CF_REJ_NONE;
	lua_pushvalue(L, 1);
	return 1;
      }
    }
    return xi_cf_reject(L, XI_CF_REJ_CALLEE_SIDECAR,
			"caller already has an incompatible sidecar");
  }
  cxi = proto_xi(cpt);
  if (cxi) {
    if (cxi->magic != LXIR_MAGIC || cxi->size < sizeof(LXIR) ||
	cxi->version != LXIR_VERSION_V5 ||
	cxi->flags != XI_F_CALLFRAME || cxi->ncallsites != 0u ||
	!lj_xi_verify(L, cpt, cxi, err, sizeof(err)))
      return xi_cf_reject(L, XI_CF_REJ_CALLEE_SIDECAR,
			  "callee has an incompatible sidecar");
  } else {
    XICallFrameReq creq;
    memset(&creq, 0, sizeof(creq));
    creq.has_callsite = 0;
    if (!lj_xi_compile_callframe(L, cpt, &creq, &tmp,
				 err, sizeof(err))) {
      return xi_cf_reject(L, XI_CF_REJ_CALLEE_UNVERIFIED,
			  err[0] ? err : "callee v5 sidecar compile failed");
    }
    if (!tmp || !lj_xi_verify(L, cpt, tmp, err, sizeof(err))) {
      if (tmp) lj_mem_free(G(L), tmp, tmp->size);
      return xi_cf_reject(L, XI_CF_REJ_CALLEE_UNVERIFIED,
			  err[0] ? err : "callee v5 sidecar verify failed");
    }
    setmref(cpt->xi, tmp);
    lj_trace_flushproto(G(L), cpt);
    cxi = tmp;
    tmp = NULL;
  }
  (void)cxi;
  if (!lj_xi_compile_callframe(L, pt, &req, &tmp, err, sizeof(err))) {
    if (tmp) lj_mem_free(G(L), tmp, tmp->size);
    return xi_cf_reject(L, XI_CF_REJ_SHAPE,
			err[0] ? err : "caller v5 sidecar compile failed");
  }
  if (!tmp || !lj_xi_verify(L, pt, tmp, err, sizeof(err))) {
    if (tmp) lj_mem_free(G(L), tmp, tmp->size);
    return xi_cf_reject(L, XI_CF_REJ_SHAPE,
			err[0] ? err : "caller v5 sidecar verify failed");
  }
  setmref(pt->xi, tmp);
  lj_trace_flushproto(G(L), pt);
  xi_jit_stats.callframe_compiled++;
  xi_jit_stats.last_reject_token = XI_CF_REJ_NONE;
  lua_pushvalue(L, 1);
  return 1;
#endif
}

static int xi_cf_preload_fail(lua_State *L, const char *msg)
{
  char buf[256];
  snprintf(buf, sizeof(buf), "XI v5 callframe preload rejected: %s",
	   msg ? msg : "invalid blob");
  lua_pushnil(L);
  lua_pushstring(L, buf);
  return 2;
}

static int xi_jit_preload_callframe_lua(lua_State *L)
{
  GCfunc *fn, *cfn;
  GCproto *pt, *cpt;
  LXIR *existing, *cxi;
  LXIR *xi = NULL;
  LXIR *tmp = NULL;
  XICallFrameReq req;
  const TValue *arg;
  const char *data;
  size_t size;
  uint32_t tok = XI_CF_REJ_SHAPE, callpc = 0, nargs = 0;
  uint32_t eff_class = XI_CF_FX_NONE, eff_pc = XI_NO_EFFECT_PC, uv = 0;
  uint32_t caller_eff_pc = XI_NO_EFFECT_PC;
  uint64_t caller_uset = 0, callee_uset = 0;
  uint64_t fp;
  const char *msg = "rejected";
  char err[192];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base))) {
    return xi_cf_preload_fail(L, "expected a Lua function");
  }
  arg = L->base + 1;
  if (arg >= L->top || !tvisstr(arg)) {
    return xi_cf_preload_fail(L,
      "expected serialized XI v5 callframe IR string");
  }
  data = strVdata(arg);
  size = strV(arg)->len;
  fn = funcV(L->base);
  pt = funcproto(fn);
#if !LJ_HASJIT
  UNUSED(fn); UNUSED(pt); UNUSED(data); UNUSED(size); UNUSED(arg);
  UNUSED(xi); UNUSED(tmp); UNUSED(existing); UNUSED(cxi); UNUSED(req);
  UNUSED(tok); UNUSED(callpc); UNUSED(nargs); UNUSED(eff_class);
  UNUSED(eff_pc); UNUSED(caller_eff_pc); UNUSED(caller_uset);
  UNUSED(callee_uset); UNUSED(uv); UNUSED(fp); UNUSED(msg); UNUSED(err);
  return xi_cf_preload_fail(L, "JIT compiler not available");
#else
  if (!xi_cf_scan_caller(L, pt, &tok, &msg, &callpc, &nargs,
			 &caller_eff_pc, &caller_uset))
    return xi_cf_preload_fail(L, msg);
  cfn = xi_cf_resolve_fn(L, fn, pt, callpc, &uv);
  if (!cfn)
    return xi_cf_preload_fail(L,
      "callee operand is not a stable lexical UGET closure");
  cpt = funcproto(cfn);
  if (!xi_cf_scan_callee(L, cpt, &tok, &msg, &eff_class, &eff_pc,
			 &callee_uset))
    return xi_cf_preload_fail(L, msg);
  xi_cf_deconstify_upvalues(fn);
  xi_cf_deconstify_upvalues(cfn);
  if (xi_cf_store_upvalues_reject(L, fn, caller_uset, &tok) ||
      xi_cf_store_upvalues_reject(L, cfn, callee_uset, &tok))
    return xi_cf_preload_fail(L,
      "string/GC upvalue store target rejected");
  if (nargs > (uint32_t)cpt->numparams)
    return xi_cf_preload_fail(L,
      "callee called with more args than fixed parameters");
  if (xi_cf_upvalues_reject(L, fn, 0, &tok) ||
      xi_cf_upvalues_reject(L, cfn, xi_cf_callee_uses_table(L, cpt), &tok))
    return xi_cf_preload_fail(L,
      "weak/finalizer or metatable capture rejected");
  if (caller_eff_pc != XI_NO_EFFECT_PC) {
    eff_class = XI_CF_FX_TABLE_STORE;
    eff_pc = caller_eff_pc;
  }
  if (1u + pt->framesize + 1u + LJ_FR2 + cpt->framesize >= LJ_MAX_JSLOTS)
    return xi_cf_preload_fail(L,
      "inline caller+callee frame exceeds Lua stack slots");
  fp = lj_xi_proto_fingerprint(L, cpt);
  memset(&req, 0, sizeof(req));
  req.has_callsite = 1;
  req.call_srcpc = callpc;
  req.ret_srcpc = callpc + 1u;
  req.nresults = 1;
  req.nargs = nargs;
  req.effect_class = eff_class;
  req.effect_commit_pc = eff_pc;
  req.reject_token = 0;
  req.callee_version = LXIR_VERSION_V5;
  req.callee_flags = 0;
  req.callee_sizebc = cpt->sizebc;
  req.callee_sizekgc = cpt->sizekgc;
  req.callee_numparams = cpt->numparams;
  req.callee_framesize = cpt->framesize;
  req.callee_fp = fp;
  req.caller_uv_hash = xi_cf_uv_hash(L, fn, uv);
  if (!lj_xi_deserialize(L, pt, data, size, &xi, err, sizeof(err)))
    return xi_cf_preload_fail(L, err[0] ? err : "deserialize failed");
  if (!xi_is_callframe(xi) || xi->flags != XI_F_CALLFRAME ||
      xi->ncallsites != 1u) {
    lj_mem_free(G(L), xi, xi->size);
    return xi_cf_preload_fail(L,
      "blob is not a v5 callframe sidecar with one call-site row");
  }
  if (!lj_xi_compile_callframe(L, pt, &req, &tmp, err, sizeof(err))) {
    if (tmp) lj_mem_free(G(L), tmp, tmp->size);
    lj_mem_free(G(L), xi, xi->size);
    return xi_cf_preload_fail(L, err[0] ? err : "caller v5 sidecar compile failed");
  }
  if (!tmp || !lj_xi_verify(L, pt, tmp, err, sizeof(err))) {
    if (tmp) lj_mem_free(G(L), tmp, tmp->size);
    lj_mem_free(G(L), xi, xi->size);
    return xi_cf_preload_fail(L, err[0] ? err : "caller v5 sidecar verify failed");
  }
  if (!lj_xi_ir_equal(xi, tmp)) {
    lj_mem_free(G(L), tmp, tmp->size);
    lj_mem_free(G(L), xi, xi->size);
    return xi_cf_preload_fail(L,
      "blob does not match prototype v5 callframe lowering");
  }
  lj_mem_free(G(L), tmp, tmp->size);
  tmp = NULL;
  existing = proto_xi(pt);
  if (existing) {
    if (lj_xi_ir_equal(existing, xi)) {
      lj_mem_free(G(L), xi, xi->size);
      lua_pushboolean(L, 1);
      return 1;
    }
    lj_mem_free(G(L), xi, xi->size);
    return xi_cf_preload_fail(L, "XI IR already attached");
  }
  cxi = proto_xi(cpt);
  if (cxi) {
    if (cxi->magic != LXIR_MAGIC || cxi->size < sizeof(LXIR) ||
	cxi->version != LXIR_VERSION_V5 ||
	cxi->flags != XI_F_CALLFRAME || cxi->ncallsites != 0u ||
	!lj_xi_verify(L, cpt, cxi, err, sizeof(err))) {
      lj_mem_free(G(L), xi, xi->size);
      return xi_cf_preload_fail(L, "callee has an incompatible sidecar");
    }
  } else {
    XICallFrameReq creq;
    memset(&creq, 0, sizeof(creq));
    creq.has_callsite = 0;
    if (!lj_xi_compile_callframe(L, cpt, &creq, &tmp,
				 err, sizeof(err))) {
      lj_mem_free(G(L), xi, xi->size);
      return xi_cf_preload_fail(L,
	err[0] ? err : "callee v5 sidecar compile failed");
    }
    if (!tmp || !lj_xi_verify(L, cpt, tmp, err, sizeof(err))) {
      if (tmp) lj_mem_free(G(L), tmp, tmp->size);
      lj_mem_free(G(L), xi, xi->size);
      return xi_cf_preload_fail(L,
	err[0] ? err : "callee v5 sidecar verify failed");
    }
    setmref(cpt->xi, tmp);
    lj_trace_flushproto(G(L), cpt);
    tmp = NULL;
  }
  setmref(pt->xi, xi);
  lj_trace_flushproto(G(L), pt);
  xi_jit_stats.callframe_compiled++;
  xi_jit_stats.last_reject_token = XI_CF_REJ_NONE;
  lua_pushboolean(L, 1);
  return 1;
#endif
}

void lj_xi_jit_reg(lua_State *L)
{
  lua_createtable(L, 0, 8);
  lua_pushcfunction(L, xi_jit_compile_lua);
  lua_setfield(L, -2, "compile");
  lua_pushcfunction(L, xi_jit_compile_callframe_lua);
  lua_setfield(L, -2, "compile_callframe");
  lua_pushcfunction(L, xi_jit_preload_callframe_lua);
  lua_setfield(L, -2, "preload_callframe");
  lua_pushcfunction(L, xi_jit_preload_callframe_lua);
  lua_setfield(L, -2, "attach_callframe");
  lua_pushcfunction(L, xi_jit_preload_callframe_lua);
  lua_setfield(L, -2, "callframe_preload");
  lua_pushcfunction(L, xi_jit_preload_callframe_lua);
  lua_setfield(L, -2, "callframe_attach");
  lua_pushcfunction(L, xi_jit_stats_lua);
  lua_setfield(L, -2, "stats");
  lua_pushcfunction(L, xi_jit_statsreset_lua);
  lua_setfield(L, -2, "statsreset");
  lua_setfield(L, -2, "jit");
}

#if LJ_HASJIT

#define xi_emitir(J, ot, a, b) \
  ((void)lj_ir_set((J), (ot), (IRRef1)(a), (IRRef1)(b)), lj_opt_fold(J))
#define xi_emitir_raw(J, ot, a, b) \
  ((void)lj_ir_set((J), (ot), (IRRef1)(a), (IRRef1)(b)), lj_ir_emit(J))

/* Per-def static kind derived defensively from verified metadata/ops. */
enum {
  XI_DK_NONE = 0,
  XI_DK_NUM = 1,
  XI_DK_BOOL = 2,
  XI_DK_TAB = 3,
  XI_DK_DYN = 4,	/* table-load result (or MOV of one) */
  XI_DK_SCALAR = 5,
  XI_DK_OTHER = 6,
  XI_DK_FUNC = 7
};

enum {
  XICV_NONE = 0,
  XICV_NIL = 1,
  XICV_BOOL = 2,
  XICV_NUM = 3,
  XICV_TAB = 4,
  XICV_STR = 5
};

typedef struct XICVal {
  uint8_t tag;
  uint8_t b;
  lua_Number num;
} XICVal;

/* Build-time pending store record for effect-free store-to-load forwarding
** within one traced loop iteration. The interpreter has not executed the
** body while the builder runs, so official lj_record_idx() would observe the
** pre-store concrete table value for a later read; a matching earlier store
** in this trace is the exact value the runtime read observes.
*/
typedef struct XIPendingStore {
  TRef base;
  TRef key;
  TRef raw;
  GCtab *tabptr;
  XICVal cv;
  lua_Number keynum;	/* concrete numeric key when keyconst */
  const GCstr *keystr;	/* constant string key when keyisstr */
  uint8_t keyconst;	/* compile-time constant key (string or number) */
  uint8_t keyisstr;
} XIPendingStore;

#define XI_CLEANUP_MAGIC 0x4d39434cu

typedef struct XICleanup {
  uint32_t magic;
  uint8_t root_active;
  uint8_t pad[3];
  ptrdiff_t top_off;
} XICleanup;

typedef struct XIRecScratch {
  /* Metadata pointers. */
  const LXIR *xi;
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs;
  const uint32_t *preds;
  const uint32_t *opargs;
  const XIConst *consts;
  const XIDefSlot *defslots;
  const uint8_t *preq;
  const BCIns *bc;
  GCproto *pt;
  uint32_t nblocks, ndefs, framesize;
  uint32_t header, latch, entry, loop_pc, entry_pc;
  uint32_t last_effect_pc;	/* last completed store source PC in this iteration */
  XIPendingStore *pending;	/* pending stores in this iteration, ordered */
  uint32_t npending;
  /* M9 recording-only concrete table for a body-local TNEW. */
  XICleanup *cleanup;
  GCtab *m9shadow;
  uint32_t m9tabdef;
  /* Per-def arrays. */
  TRef *trefs;		/* numeric/boolean/table TRef (0 = unset) */
  TRef *rawtrefs;	/* original TRef for snapshots/slot map */
  XICVal *cv;		/* build-time concrete value for path choices */
  uint32_t *defblock;
  uint32_t *defop;
  uint32_t *defconst;
  uint32_t *defa;
  uint32_t *defb;
  uint8_t *defkind;
  uint8_t *defphi;
  uint8_t *defused;	/* operand/live-PHI closure for preload/resolution */
  uint8_t *defexituse;
  uint8_t *tabguarded;
  /* M8 runtime helper guard/inline state (one call site per trace). */
  GCfunc *m8hfn;
  const LXIR *m8hxi;
  uint32_t m8uget_def;
  /* Per-slot SLOAD caches. */
  TRef *slotnum;
  TRef *slottab;
  TRef *slotprim;
  TRef *slotscalar;
  /* Per-block loop-CFG arrays. */
  uint8_t *bmark;
  uint8_t *bcond;
  uint8_t *bbody;
  uint8_t *breachL;
  uint8_t *bcanE;
  uint32_t *bminpc;
  uint32_t *bmaxpc;
  uint32_t *bstack;
  uint32_t *bindeg;
} XIRecScratch;

static int xi_m9_fresh_base(XIRecScratch *sc, uint32_t bd)
{
  return sc->m9tabdef != XI_NODEF && bd == sc->m9tabdef;
}

static int xi_base_nonalias(XIRecScratch *sc, TRef a, TRef b)
{
  uint32_t da = XI_NODEF, db = XI_NODEF, i;
  if (a == b) return 0;
  for (i = 0; i < sc->ndefs; i++) {
    if (sc->trefs[i] == a &&
	(sc->defop[i] == XI_OP_TNEW || sc->defop[i] == XI_OP_TDUP))
      da = i;
    if (sc->trefs[i] == b &&
	(sc->defop[i] == XI_OP_TNEW || sc->defop[i] == XI_OP_TDUP))
      db = i;
  }
  return da != XI_NODEF && db != XI_NODEF && da != db;
}

/* Return true when the pending store's key is provably distinct from the
** read key at compile time. Dynamic keys and canonical-equal/NaN numbers are
** never treated as distinct. */
static int xi_key_distinct(const XIPendingStore *p, TRef key,
			   const TValue *keyv, int readconst, int readstr,
			   lua_Number readnum)
{
  int pstr;
  if (!p->keyconst || !readconst) return 0;
  pstr = p->keyisstr != 0;
  if (pstr || readstr) {
    if (pstr && readstr) {
      if (p->key == key) return 0;
      return p->keystr != strV(keyv);
    }
    return 1;  /* String and number table keys can never alias. */
  }
  if (p->keynum != p->keynum || readnum != readnum) return 0;
  return p->keynum != readnum;  /* +0/-0 compare equal, so never distinct. */
}

/* Find the pending store that determines this read value on the traced path.
** Only exact symbolic base/key forwarding or a runtime table-identity guard
** for a same-concrete-table alias is allowed; a later store with a dynamic or
** possibly aliasing key blocks forwarding (clean fallback instead).
*/
static XIPendingStore *xi_pending_find(XIRecScratch *sc, TRef base, TRef key,
				       const TValue *keyv, GCtab *readtab,
				       int *needguard)
{
  uint32_t i;
  int readconst = 0, readstr = 0;
  lua_Number readnum = 0;
  if (tref_isstr(key) && tref_isk(key)) {
    readconst = 1;
    readstr = 1;
  } else if (tref_isnumber(key) && tref_isk(key)) {
    if (tvisint(keyv)) {
      readconst = 1; readnum = (lua_Number)intV(keyv);
    } else if (tvisnum(keyv)) {
      readconst = 1; readnum = numV(keyv);
    }
  }
  *needguard = 0;
  for (i = sc->npending; i > 0; i--) {
    XIPendingStore *p = &sc->pending[i-1];
    if (xi_key_distinct(p, key, keyv, readconst, readstr, readnum))
      continue;
    if (p->base == base) {
      if (p->key == key) return p;
      /* Integral constant keys can have distinct TRef encodings (KINT from
      ** TSETB vs KNUM from a constant-register TGETV/TSETV). If both are
      ** provably equal constant numbers, they name the same array slot. */
      if (p->keyconst && readconst && !p->keyisstr && !readstr &&
	  p->keynum == p->keynum && readnum == readnum &&
	  p->keynum == readnum)
	return p;
      return NULL;  /* Same table, later key expression may alias at runtime. */
    }
    if (xi_base_nonalias(sc, base, p->base))
      continue;  /* Distinct local allocations cannot observe this store. */
    if (p->key != key)
      return NULL;
    if (p->tabptr == readtab) {
      *needguard = 1;
      return p;
    }
    return NULL;
  }
  return NULL;
}

static void xi_shadow_cleanup(jit_State *J)
{
  XICleanup *cl;
  lua_State *L;
  TValue *root;
  if (!J->xi_tmp || J->xi_tmpsz < sizeof(XICleanup))
    return;
  cl = (XICleanup *)J->xi_tmp;
  if (cl->magic != XI_CLEANUP_MAGIC || !cl->root_active)
    return;
  L = J->L;
  root = restorestack(L, cl->top_off);
  if (root >= tvref(L->stack) && root < tvref(L->stack) + L->stacksize) {
    if (L->top == root + 1) {
      if (tvistab(root)) {
	/* Normal cleanup: drop the shadow root slot. */
	setnilV(root);
	L->top = root;
      }
      /* Otherwise the trace error object already occupies the root slot
      ** (and trace_abort will pop it with L->top--); leave top unchanged. */
    } else if (L->top > root + 1) {
      /* Preserve the pending trace error object at top-1 while removing the
      ** shadow root slot below it, so the standard trace_abort L->top--
      ** restores exactly the pre-shadow top. */
      TValue *errp = L->top - 1;
      TValue *p;
      copyTV(L, root, errp);
      for (p = root + 1; p < errp; p++) setnilV(p);
      if (errp != root) setnilV(errp);
      L->top = root + 1;
    } else if (tvistab(root)) {
      setnilV(root);
    }
  }
  cl->root_active = 0;
}

static GCtab *xi_shadow_create(jit_State *J, XIRecScratch *sc,
			       uint32_t asize, uint32_t hbits)
{
  lua_State *L = J->L;
  XICleanup *cl = sc->cleanup;
  GCtab *t;
  TValue *root;
  if (!cl || cl->magic != XI_CLEANUP_MAGIC || cl->root_active ||
      sc->m9shadow != NULL)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (hbits != 0 || asize < 1 || asize > 0x801u)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (L->top + 2 > tvref(L->maxstack))
    lj_trace_err(J, LJ_TRERR_STACKOV);
  t = lj_tab_new1(L, asize | (hbits << 24));
  root = L->top;
  settabV(L, root, t);
  L->top = root + 1;
  cl->top_off = savestack(L, root);
  cl->root_active = 1;
  sc->m9shadow = t;
  return t;
}

static void xi_shadow_release(jit_State *J, XIRecScratch *sc)
{
  XICleanup *cl = sc->cleanup;
  lua_State *L = J->L;
  TValue *root;
  if (!cl || cl->magic != XI_CLEANUP_MAGIC || !cl->root_active)
    return;
  root = restorestack(L, cl->top_off);
  if (L->top != root + 1 || !tvistab(root))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  setnilV(root);
  L->top = root;
  cl->root_active = 0;
  sc->m9shadow = NULL;
}

static void xi_jit_free_scratch(jit_State *J)
{
  if (J->xi_tmp) {
    xi_shadow_cleanup(J);
    lj_mem_free(G(J->L), J->xi_tmp, J->xi_tmpsz);
    J->xi_tmp = NULL;
    J->xi_tmpsz = 0;
  }
}

static int xi_cf_runtime_match(jit_State *J, const XICallSite *cs,
			       uint32_t *tok)
{
  lua_State *L = J->L;
  GCfunc *fn = J->fn;
  GCfunc *cfn;
  GCproto *cpt;
  LXIR *cxi;
  uint32_t uv = 0;
  uint64_t fp;
  if (!cs || !L || !fn || !J->pt || cs->call_srcpc >= J->pt->sizebc) {
    *tok = XI_CF_REJ_SHAPE;
    return 0;
  }
  cfn = xi_cf_resolve_fn(L, fn, J->pt, cs->call_srcpc, &uv);
  if (!cfn) {
    *tok = XI_CF_REJ_CLOSURE_SWAP;
    return 0;
  }
  if (xi_cf_uv_hash(L, fn, uv) != cs->caller_uv_hash) {
    *tok = XI_CF_REJ_UPVALUEJOIN;
    return 0;
  }
  cpt = funcproto(cfn);
  if (cpt->sizebc != cs->callee_sizebc ||
      cpt->sizekgc != cs->callee_sizekgc ||
      cpt->numparams != cs->callee_numparams ||
      cpt->framesize != cs->callee_framesize) {
    *tok = XI_CF_REJ_CLOSURE_SWAP;
    return 0;
  }
  fp = lj_xi_proto_fingerprint(L, cpt);
  if (fp != cs->callee_fp) {
    *tok = XI_CF_REJ_CLOSURE_SWAP;
    return 0;
  }
  cxi = proto_xi(cpt);
  if (!cxi || cxi->magic != LXIR_MAGIC || cxi->size < sizeof(LXIR) ||
      cxi->version != LXIR_VERSION_V5 ||
      cxi->flags != XI_F_CALLFRAME || cxi->ncallsites != 0u ||
      cxi->proto_sizebc != cs->callee_sizebc ||
      cxi->proto_sizekgc != cs->callee_sizekgc ||
      cxi->numparams != cs->callee_numparams ||
      cxi->framesize != cs->callee_framesize) {
    *tok = XI_CF_REJ_CALLEE_UNVERIFIED;
    return 0;
  }
  return 1;
}

static int xi_cf_root_blocked(jit_State *J, LXIR *xi)
{
  uint32_t tok = XI_CF_REJ_SHAPE;
  const XICallSite *cs;
  const XILoop *lp;
  GCfunc *fn, *cfn;
  uint32_t callbase, dummy;
  if (!xi || xi->size < sizeof(LXIR) ||
      xi->flags != XI_F_CALLFRAME || xi->ncallsites != 1u ||
      xi->nloops != 1u || xi->off_callsites >= xi->size ||
      xi->off_callsites > (uint32_t)xi->size - sizeof(XICallSite) ||
      xi->off_loops > xi->size) {
    xi_jit_stats.callframe_rejects++;
    xi_jit_stats.last_reject_token = tok;
    return 1;
  }
  lp = &xi_loops(xi)[0];
  if (!J->pc || bc_op(*J->pc) != BC_LOOP ||
      proto_bcpos(J->pt, J->pc) != lp->loop_pc) {
    tok = XI_CF_REJ_NOT_LOOP;
    xi_jit_stats.callframe_rejects++;
    xi_jit_stats.last_reject_token = tok;
    return 1;
  }
  cs = xi_callsites(xi);
  if (cs->reject_token != 0 || cs->effect_class > XI_CF_FX_TABLE_STORE ||
      cs->callee_version != LXIR_VERSION_V5 || cs->callee_flags != 0 ||
      cs->caller_uv_hash == 0 ||
      (cs->effect_class == XI_CF_FX_NONE &&
       cs->effect_commit_pc != XI_NO_EFFECT_PC) ||
      (cs->effect_class != XI_CF_FX_NONE &&
       cs->effect_commit_pc >= J->pt->sizebc)) {
    tok = XI_CF_REJ_CALLEE_UNVERIFIED;
    xi_jit_stats.callframe_rejects++;
    xi_jit_stats.last_reject_token = tok;
    return 1;
  }
  if (!xi_cf_runtime_match(J, cs, &tok)) {
    xi_jit_stats.callframe_rejects++;
    xi_jit_stats.last_reject_token = tok;
    return 1;
  }
  fn = J->fn;
  cfn = xi_cf_resolve_fn(J->L, fn, J->pt, cs->call_srcpc, &dummy);
  callbase = (uint32_t)bc_a(lj_xi_norm_bc(J->L, J->pt, cs->call_srcpc));
  if (xi_cf_scope_reject(J->L, J->pt, fn, cfn, cs, callbase, &tok, 0)) {
    xi_jit_stats.callframe_rejects++;
    xi_jit_stats.last_reject_token = tok;
    return 1;
  }
  return 0;
}

void lj_xi_callframe_entry_guard(lua_State *L, TValue *base)
{
  GCfunc *fn, *cfn;
  GCproto *pt;
  LXIR *xi;
  const XICallSite *cs;
  BCReg callbase;
  uint32_t tok = XI_CF_REJ_NONE;
  if (!L || !base) return;
#if LJ_HASJIT
  /* Historical no-JIT contract: with runtime JIT disabled, no guard runs
  ** and no reject token/counters, PROTO flags or trace flushes are touched.
  */
  if (!(G2J(G(L))->flags & JIT_F_ON)) return;
#else
  return;
#endif
  L->base = base;
  fn = curr_func(L);
  if (!fn || !isluafunc(fn)) return;
  pt = funcproto(fn);
  xi = proto_xi(pt);
  if (!xi || xi->magic != LXIR_MAGIC || xi->size < sizeof(LXIR) ||
      !xi_is_callframe(xi) || xi->flags != XI_F_CALLFRAME ||
      xi->ncallsites != 1u || xi->off_callsites >= xi->size ||
      xi->off_callsites > (uint32_t)xi->size - sizeof(XICallSite))
    return;
  cs = xi_callsites(xi);
  if (cs->call_srcpc >= pt->sizebc) return;
  {
    BCIns cins = lj_xi_norm_bc(L, pt, cs->call_srcpc);
    if (bc_op(cins) != BC_CALL) return;
    callbase = (BCReg)bc_a(cins);
  }
  cfn = xi_cf_resolve_fn(L, fn, pt, cs->call_srcpc, NULL);
  if (xi_cf_scope_reject(L, pt, fn, cfn, cs, callbase, &tok, 1)) {
    xi_jit_stats.callframe_rejects++;
    xi_jit_stats.last_reject_token = tok;
    pt->flags |= PROTO_NOJIT;
#if LJ_HASJIT
    if (pt->trace)
      lj_trace_flushproto(G(L), pt);
#endif
  }
}

static LJ_AINLINE int xi_v7_entry_active(const LXIR *xi)
{
  return xi != NULL && xi->magic == LXIR_MAGIC &&
	 xi->version == LXIR_VERSION_V7 &&
	 (xi->flags & XI_F_M13S1_ENTRY) != 0;
}

/* Bounded direct V7 callee guard for the existing recorder call hook.
** Only the directly called closure and a directly resolvable __call
** metamethod are inspected; legacy V5 callframe token/stat logic below
** remains untouched when the caller is a valid callframe sidecar.
*/
static void xi_m13s1_before_call_guard(jit_State *J, uint32_t func)
{
  cTValue *ftv;
  GCproto *cpt = NULL;
  if (!J || !J->pt || !J->L || func >= J->pt->framesize) return;
  ftv = &J->L->base[func];
  if (tvisfunc(ftv)) {
    GCfunc *fn = funcV(ftv);
    if (isluafunc(fn)) cpt = funcproto(fn);
  } else {
    cTValue *mo = lj_meta_lookup(J->L, ftv, MM_call);
    if (tvisfunc(mo)) {
      GCfunc *fn = funcV(mo);
      if (isluafunc(fn)) cpt = funcproto(fn);
    }
  }
  if (cpt && xi_v7_entry_active(proto_xi(cpt)))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
}

/* A2 tailcall guard: same bounded active-V7 direct callee/__call check,
** used only by lj_record_tailcall. Does not touch legacy V5 callframe paths.
*/
void lj_xi_m13s1_tailcall_guard(jit_State *J, uint32_t func)
{
  xi_m13s1_before_call_guard(J, func);
}

void lj_xi_callframe_before_call(jit_State *J, uint32_t func, int32_t nargs)
{
  LXIR *xi;
  const XICallSite *cs;
  uint32_t tok = 0, uv = 0;
  GCfunc *cfn;
  GCproto *cpt;
  cTValue *ftv;
  uint64_t fp;
  if (!J || !J->pt || !J->L) return;
  xi = proto_xi(J->pt);
  if (!xi || xi->magic != LXIR_MAGIC || !xi_is_callframe(xi) ||
      xi->flags != XI_F_CALLFRAME || xi->ncallsites != 1u ||
      xi->off_callsites >= xi->size ||
      xi->off_callsites > (uint32_t)xi->size - sizeof(XICallSite)) {
    xi_m13s1_before_call_guard(J, func);
    return;
  }
  cs = xi_callsites(xi);
  if ((uint32_t)nargs != cs->nargs) {
    tok = XI_CF_REJ_NARGS_CHANGE;
  } else if (!J->fn || !xi_cf_find_uget(J->L, J->pt, cs->call_srcpc,
					func, &uv) ||
	     uv >= J->fn->l.nupvalues ||
	     xi_cf_uv_hash(J->L, J->fn, uv) != cs->caller_uv_hash) {
    tok = XI_CF_REJ_UPVALUEJOIN;
  } else if (func >= J->pt->framesize ||
	     !tvisfunc(&J->L->base[func]) ||
	     !isluafunc((cfn = funcV(&J->L->base[func])))) {
    tok = XI_CF_REJ_CLOSURE_SWAP;
  } else {
    ftv = &J->L->base[func];
    cfn = funcV(ftv);
    cpt = funcproto(cfn);
    fp = lj_xi_proto_fingerprint(J->L, cpt);
    if (cpt->sizebc != cs->callee_sizebc || fp != cs->callee_fp) {
      tok = XI_CF_REJ_CLOSURE_SWAP;
    } else {
      LXIR *cxi = proto_xi(cpt);
      if (!cxi || cxi->magic != LXIR_MAGIC ||
	  cxi->size < sizeof(LXIR) ||
	  cxi->version != LXIR_VERSION_V5 ||
	  cxi->flags != XI_F_CALLFRAME || cxi->ncallsites != 0u) {
	tok = XI_CF_REJ_CALLEE_UNVERIFIED;
      } else if (xi_cf_scope_reject(J->L, J->pt, J->fn, cfn, cs,
				     (BCReg)func, &tok, 0)) {
	/* tok set */
      }
    }
  }
  if (tok != XI_CF_REJ_NONE) {
    xi_jit_stats.last_reject_token = tok;
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  }
}

void lj_xi_jit_trace_stopped(jit_State *J)
{
  xi_jit_free_scratch(J);
  if (J->xi_trace) {
    xi_jit_stats.trace_built++;
    if (J->xi_callframe)
      xi_jit_stats.callframe_trace_built++;
    J->xi_trace = 0;
    J->xi_callframe = 0;
    J->xi_effect_epoch = 0;
    J->xi_effect_proto = NULL;
    J->xi_effect_pc = 0xffffffffu;
  }
}

void lj_xi_jit_trace_aborted(jit_State *J)
{
  xi_jit_free_scratch(J);
  if (J->xi_trace) {
    xi_jit_stats.trace_aborts++;
    if (J->xi_callframe)
      xi_jit_stats.callframe_trace_aborts++;
    J->xi_trace = 0;
    J->xi_callframe = 0;
    J->xi_effect_epoch = 0;
    J->xi_effect_proto = NULL;
    J->xi_effect_pc = 0xffffffffu;
  }
}

int lj_xi_jit_root_blocked(jit_State *J)
{
  LXIR *xi;
  if (!J->pt || !J->pc) return 0;
  xi = proto_xi(J->pt);
  if (!xi || xi->magic != LXIR_MAGIC) return 0;
  if (xi->version == LXIR_VERSION_V7)
    return xi_v7_entry_active(xi) ? 1 : 0;
  if (xi->version != LXIR_VERSION_V4 && xi->version != LXIR_VERSION_V5)
    return 0;
  if (xi_is_callframe(xi)) {
    /* A pure callee-only sidecar attached to the helper proto must block
    ** a separate default-JIT root trace at helper entry, but must not
    ** overwrite caller-facing callframe reject token/stats. */
    if (xi->size >= sizeof(LXIR) && xi->ncallsites == 0u)
      return 1;
    return xi_cf_root_blocked(J, xi);
  }
  if (xi->version != LXIR_VERSION_V4)
    return 1;
  if (!(xi->flags & XI_F_JIT_ELIGIBLE)) {
    /* Pure helper sidecars have no loops; block default-JIT root traces at
    ** their function entry so an oracle/warmup call cannot create an
    ** unrelated helper trace alongside the M8 loop trace. Semantics of the
    ** pure numeric helper are unchanged when interpreted by the VM. */
    return J->fn && lj_xi_helper_check(J->fn, NULL);
  }
  if (bc_op(*J->pc) == BC_LOOP && xi->nloops == 1 &&
      proto_bcpos(J->pt, J->pc) == xi_loops(xi)[0].loop_pc)
    return 0;
  return 1;
}

int lj_xi_jit_side_blocked(jit_State *J)
{
  LXIR *xi;
  if (J->pt) {
    xi = proto_xi(J->pt);
    if (xi && xi->magic == LXIR_MAGIC &&
	((xi->version == LXIR_VERSION_V4 &&
	  (xi->flags & XI_F_JIT_ELIGIBLE)) ||
	 xi_is_callframe(xi) || xi_v7_entry_active(xi)))
      return 1;
  }
  if (J->parent > 0 && (MSize)J->parent < J->sizetrace &&
      gcref(J->trace[J->parent]) != NULL) {
    GCtrace *T = traceref(J, J->parent);
    GCproto *pt = &gcref(T->startpt)->pt;
    if (pt) {
      xi = proto_xi(pt);
      if (xi && xi->magic == LXIR_MAGIC &&
	  ((xi->version == LXIR_VERSION_V4 &&
	    (xi->flags & XI_F_JIT_ELIGIBLE)) ||
	   xi_is_callframe(xi) || xi_v7_entry_active(xi)))
	return 1;
    }
  }
  return 0;
}

static LJ_AINLINE IROp xi_cmp_irop(uint32_t op)
{
  switch (op) {
  case XI_OP_LT: return IR_LT;
  case XI_OP_LE: return IR_LE;
  case XI_OP_GT: return IR_UGT;
  case XI_OP_GE: return IR_UGE;
  case XI_OP_EQ: return IR_EQ;
  default: return IR_NE;  /* XI_OP_NE */
  }
}

static LJ_AINLINE IROp xi_cmp_neg_irop(IROp op)
{
  switch (op) {
  case IR_LT: return IR_UGE;
  case IR_LE: return IR_UGT;
  case IR_UGT: return IR_LE;
  case IR_UGE: return IR_LT;
  case IR_EQ: return IR_NE;
  default: return IR_EQ;  /* IR_NE */
  }
}

static void xi_cv_clear(XICVal *cv)
{
  cv->tag = XICV_NONE;
  cv->b = 0;
  cv->num = 0;
}

static void xi_cv_tv(XICVal *cv, cTValue *tv)
{
  cv->b = 0;
  cv->num = 0;
  if (tvisnil(tv)) {
    cv->tag = XICV_NIL;
  } else if (tvisbool(tv)) {
    cv->tag = XICV_BOOL;
    cv->b = boolV(tv) ? 1 : 0;
  } else if (tvisnumber(tv)) {
    cv->tag = XICV_NUM;
    cv->num = numberVnum(tv);
  } else if (tvistab(tv)) {
    cv->tag = XICV_TAB;
  } else if (tvisstr(tv)) {
    cv->tag = XICV_STR;
  } else {
    cv->tag = XICV_NONE;
  }
}

static void xi_cv_const(XICVal *cv, const XIConst *k)
{
  cv->b = 0;
  cv->num = 0;
  if (k->tag == XI_C_NUM) {
    cv->tag = XICV_NUM;
    cv->num = k->num;
  } else if (k->tag == XI_C_NIL) {
    cv->tag = XICV_NIL;
  } else if (k->tag == XI_C_FALSE || k->tag == XI_C_TRUE) {
    cv->tag = XICV_BOOL;
    cv->b = (k->tag == XI_C_TRUE);
  } else {
    cv->tag = XICV_NONE;
  }
}

/* Typed/bool/scalar entry SLOAD with typecheck, cached per slot/type.
** Runtime values are validated at trace-build time for concrete recorder
** operands; later type mismatches exit via the SLOAD guard.
*/
static TRef xi_load_slot(jit_State *J, XIRecScratch *sc,
			 uint32_t slot, uint8_t dk)
{
  TRef tr;
  const TValue *tv;
  if (slot >= sc->framesize)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (dk == XI_DK_NUM) {
    if (sc->slotnum[slot]) return sc->slotnum[slot];
    tv = &J->L->base[slot];
    if (!tvisnumber(tv))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    tr = xi_emitir_raw(J, IRTG(IR_SLOAD, IRT_NUM),
		       (int32_t)J->baseslot + (int32_t)slot,
		       IRSLOAD_TYPECHECK);
    sc->slotnum[slot] = tr;
    J->base[slot] = tr;
    return tr;
  }
  if (dk == XI_DK_TAB) {
    if (sc->slottab[slot]) return sc->slottab[slot];
    tv = &J->L->base[slot];
    if (!tvistab(tv))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (tabref(tabV(tv)->metatable) != NULL)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    tr = xi_emitir_raw(J, IRTG(IR_SLOAD, IRT_TAB),
		       (int32_t)J->baseslot + (int32_t)slot,
		       IRSLOAD_TYPECHECK);
    sc->slottab[slot] = tr;
    J->base[slot] = tr;
    return tr;
  }
  if (dk == XI_DK_BOOL) {
    IRType t;
    if (sc->slotprim[slot]) return sc->slotprim[slot];
    tv = &J->L->base[slot];
    if (!tvisnil(tv) && !tvisbool(tv))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    t = itype2irt(tv);
    tr = xi_emitir_raw(J, IRTG(IR_SLOAD, t),
		       (int32_t)J->baseslot + (int32_t)slot,
		       IRSLOAD_TYPECHECK);
    if (irtype_ispri(t)) tr = TREF_PRI(t);
    sc->slotprim[slot] = tr;
    J->base[slot] = tr;
    return tr;
  }
  if (dk == XI_DK_SCALAR) {
    if (sc->slotscalar[slot]) return sc->slotscalar[slot];
    tv = &J->L->base[slot];
    if (tvisnumber(tv)) {
      tr = xi_load_slot(J, sc, slot, XI_DK_NUM);
    } else if (tvisnil(tv) || tvisbool(tv)) {
      tr = xi_load_slot(J, sc, slot, XI_DK_BOOL);
    } else if (tvistab(tv)) {
      tr = xi_load_slot(J, sc, slot, XI_DK_TAB);
    } else {
      lj_trace_err(J, LJ_TRERR_BADTYPE);
      return 0;
    }
    sc->slotscalar[slot] = tr;
    J->base[slot] = tr;
    return tr;
  }
  lj_trace_err(J, LJ_TRERR_BADTYPE);
  return 0;
}

static TRef xi_get_tref(jit_State *J, XIRecScratch *sc, uint32_t def)
{
  TRef tr;
  if (def >= sc->ndefs)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  tr = sc->trefs[def];
  if (!tr)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  return tr;
}

static TRef xi_get_rawtref(jit_State *J, XIRecScratch *sc, uint32_t def)
{
  TRef tr;
  if (def >= sc->ndefs)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  tr = sc->rawtrefs[def];
  if (!tr)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  return tr;
}

static void xi_write_defslot(jit_State *J, XIRecScratch *sc, uint32_t def,
			     TRef tr)
{
  const XIDefSlot *ds;
  uint32_t k;
  if (def >= sc->ndefs) lj_trace_err(J, LJ_TRERR_BADTYPE);
  ds = &sc->defslots[def];
  if (ds->slot == XI_NOSLOT) return;
  if (ds->nslots == 0 || ds->slot >= sc->framesize ||
      ds->slot + ds->nslots > sc->framesize)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  for (k = 0; k < ds->nslots; k++)
    J->base[ds->slot + k] = tr;
}

static TRef xi_to_num_tref(jit_State *J, TRef tr)
{
  if (tref_isint(tr))
    return xi_emitir(J, IRTN(IR_CONV), tr, IRCONV_NUM_INT);
  if (tref_isnum(tr))
    return tr;
  lj_trace_err(J, LJ_TRERR_BADTYPE);
  return 0;
}

static void xi_snap_at(jit_State *J, XIRecScratch *sc, uint32_t pc);
static void xi_snap_for_guard(jit_State *J, XIRecScratch *sc, uint32_t pc);
static void xi_check_post_effect_guard_pc(jit_State *J, XIRecScratch *sc,
					  uint32_t pc);

/* A concrete string load is newly accepted only when it reaches one of the
** five binary arithmetic ops directly or through MOV aliases; dead loads and
** non-arithmetic consumers keep the historical clean pre-effect abort.
*/
static int xi_string_reaches_arith(XIRecScratch *sc, uint32_t def, uint32_t depth)
{
  uint32_t i;
  if (depth > 64) return 0;
  for (i = 0; i < sc->xi->ninsns; i++) {
    const XIInsn *in = &sc->insns[i];
    if (in->op >= XI_OP_ADD && in->op <= XI_OP_MOD) {
      if (in->a == def || in->b == def) return 1;
    } else if (in->op == XI_OP_MOV && in->a == def) {
      if (xi_string_reaches_arith(sc, in->def, depth + 1)) return 1;
    }
  }
  return 0;
}

/* Emit a raw read-only table load via the official raw-index recorder
** (idxchain == 0), with an exit snapshot at the source table PC and a
** one-time metatable-null guard per base def. Non-table/meta bases,
** nonnumeric keys and nonnumeric load results abort the trace cleanly.
*/
static TRef xi_emit_table_read(jit_State *J, XIRecScratch *sc,
			       const XIInsn *in, TRef *raw_out,
			       XICVal *outcv)
{
  RecordIndex ix;
  TValue keyv, tabv;
  TRef base, key = 0, loaded, numtr;
  uint32_t bd = in->a, kd;
  const TValue *btv;
  const XIDefSlot *ds;
  const XIConst *consts = sc->consts;
  cTValue *tvres = NULL;
  xi_cv_clear(outcv);
  if (bd >= sc->ndefs || bd >= sc->xi->ndefs ||
      sc->defkind[bd] != XI_DK_TAB ||
      (sc->bmark[sc->defblock[bd]] && !xi_m9_fresh_base(sc, bd)))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  ds = &sc->defslots[bd];
  if (ds->slot == XI_NOSLOT || ds->nslots != 1 || ds->slot >= sc->framesize)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  base = xi_get_tref(J, sc, bd);
  if (!tref_istab(base))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (xi_m9_fresh_base(sc, bd)) {
    if (!sc->m9shadow)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    settabV(J->L, &tabv, sc->m9shadow);
    btv = &tabv;
  } else {
    btv = &J->L->base[ds->slot];
  }
  if (!tvistab(btv))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (tabref(tabV(btv)->metatable) != NULL)
    lj_trace_err(J, LJ_TRERR_BADTYPE);

  switch (in->op) {
  case XI_OP_TGETS: {
    GCobj *g;
    if (in->imm >= sc->pt->sizekgc || in->imm >= sc->xi->proto_sizekgc)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    g = xi_kgc(sc->pt, in->imm);
    if (g->gch.gct != ~LJ_TSTR)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    setstrV(J->L, &keyv, gco2str(g));
    key = lj_ir_kstr(J, gco2str(g));
    break;
    }
  case XI_OP_TGETB:
    if (in->imm > 0xffu)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    setintV(&keyv, (int32_t)in->imm);
    key = lj_ir_kint(J, (int32_t)in->imm);
    break;
  case XI_OP_TGETV: {
    const XIDefSlot *kds;
    uint8_t kdk;
    kd = in->b;
    if (kd >= sc->ndefs || kd >= sc->xi->ndefs)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    kdk = sc->defkind[kd];
    if (kdk != XI_DK_NUM && kdk != XI_DK_SCALAR)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (sc->defconst[kd] != XI_NODEF) {
      const XIConst *k;
      if (sc->defconst[kd] >= sc->xi->nconsts)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      k = &consts[sc->defconst[kd]];
      if (k->tag != XI_C_NUM)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      setnumV(&keyv, k->num);
    } else if (sc->defblock[kd] == sc->header && sc->defphi[kd]) {
      kds = &sc->defslots[kd];
      if (kds->slot == XI_NOSLOT || kds->nslots != 1 ||
	  kds->slot >= sc->framesize || sc->cv[kd].tag != XICV_NUM)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      setnumV(&keyv, sc->cv[kd].num);
    } else if (!sc->bmark[sc->defblock[kd]]) {
      if (sc->cv[kd].tag != XICV_NUM)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      setnumV(&keyv, sc->cv[kd].num);
    } else {
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    }
    key = xi_get_tref(J, sc, kd);
    if (!tref_isnumber(key))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    break;
    }
  default:
    lj_trace_err(J, LJ_TRERR_BADTYPE);
    return 0;
  }

  if (in->srcpc >= sc->pt->sizebc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (sc->bbody[sc->defblock[in->def]] &&
      sc->last_effect_pc != XI_NODEF &&
      in->srcpc <= sc->last_effect_pc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  {
    int needguard = 0;
    XIPendingStore *ps = xi_pending_find(sc, base, key, &keyv,
					     tabV(btv), &needguard);
    if (ps) {
      /* A preceding store supplies this read's value on the traced path.
      ** For an exact same-base/same-key store the runtime reads the stored
      ** value directly; for a distinct slot proven equal only at build time,
      ** a runtime table-identity guard at this post-store source PC makes the
      ** substitution exact and exits before any further source effect. */
      if (ps->cv.tag != XICV_NUM || !tref_isnumber(ps->raw))
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      /* Preserve an exact source-PC snapshot for every table read, even
      ** when the value is forwarded from a preceding store. */
      xi_snap_at(J, sc, in->srcpc);
      if (needguard)
	xi_emitir(J, IRTG(IR_EQ, IRT_TAB), base, ps->base);
      *raw_out = ps->raw;
      *outcv = ps->cv;
      return xi_to_num_tref(J, ps->raw);
    }
  }
  /* Exit snapshot at the table instruction: any guard below re-executes
  ** exactly this bytecode instruction in the interpreter. */
  xi_snap_at(J, sc, in->srcpc);

  if (!sc->tabguarded[bd] && !xi_m9_fresh_base(sc, bd)) {
    TRef mt = xi_emitir(J, IRT(IR_FLOAD, IRT_TAB), base, IRFL_TAB_META);
    xi_emitir(J, IRTG(IR_EQ, IRT_TAB), mt, lj_ir_knull(J, IRT_TAB));
    sc->tabguarded[bd] = 1;
  }

  memset(&ix, 0, sizeof(ix));
  copyTV(J->L, &ix.tabv, btv);
  copyTV(J->L, &ix.keyv, &keyv);
  ix.tab = base;
  ix.key = key;
  ix.val = 0;
  ix.idxchain = 0;
  loaded = lj_record_idx(J, &ix);
  tvres = lj_tab_get(J->L, tabV(btv), &keyv);
  if (!tref_isnum(loaded) && !tref_isint(loaded) && !tref_isstr(loaded))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (tref_isstr(loaded)) {
    TValue numtmp;
    if (!tvres || !tvisstr(tvres))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (!lj_strscan_num(strV(tvres), &numtmp))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (!xi_string_reaches_arith(sc, in->def, 0))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    outcv->tag = XICV_STR;
    outcv->b = 0;
    outcv->num = 0;
    *raw_out = loaded;
    return loaded;
  }
  if (tref_isint(loaded))
    numtr = xi_emitir(J, IRTN(IR_CONV), loaded, IRCONV_NUM_INT);
  else
    numtr = loaded;
  *raw_out = loaded;
  if (tvres && tvisnumber(tvres)) {
    outcv->tag = XICV_NUM;
    outcv->b = 0;
    outcv->num = numberVnum(tvres);
  } else {
    uint32_t di;
    for (di = 0; di < sc->ndefs; di++) {
      if ((sc->trefs[di] == loaded || sc->rawtrefs[di] == loaded) &&
	  sc->cv[di].tag == XICV_NUM) {
	outcv->tag = XICV_NUM;
	outcv->b = 0;
	outcv->num = sc->cv[di].num;
	break;
      }
    }
    if (outcv->tag != XICV_NUM && tref_isnum(loaded) && tref_isk(loaded)) {
      IRIns *ir = &J->cur.ir[tref_ref(loaded)];
      if (ir->o == IR_KNUM) {
	outcv->tag = XICV_NUM;
	outcv->b = 0;
	outcv->num = ir_knum(ir)->n;
      }
    }
  }
  return numtr;
}

/* Emit one raw table store through the official indexed-recorder store path.
** All builder checks and source-PC/meta/key/old-value guards precede the
** ASTORE/HSTORE/NEWREF/TBAR effect; the pre-store snapshot is at the exact
** TSET PC and last_effect_pc gates later body snapshots.
*/
static void xi_emit_table_store(jit_State *J, XIRecScratch *sc,
				const XIInsn *in)
{
  RecordIndex ix;
  TValue keyv, valv, tabv;
  TRef base, key = 0, val;
  uint32_t bd = in->a, vd, b;
  const TValue *btv;
  const XIDefSlot *ds;
  const XICVal *vcv;
  uint8_t bdk, vdk, kconst = 0, kstr = 0;
  lua_Number knum = 0;
  const GCstr *kstrp = NULL;
  if (in->def != XI_NODEF || bd >= sc->ndefs || bd >= sc->xi->ndefs)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  b = sc->defblock[bd];
  if (b >= sc->nblocks ||
      (sc->bmark[b] && !xi_m9_fresh_base(sc, bd)))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  bdk = sc->defkind[bd];
  if (bdk != XI_DK_TAB) lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (sc->defop[bd] != XI_OP_PARAM && sc->defop[bd] != XI_OP_TNEW &&
      sc->defop[bd] != XI_OP_TDUP && sc->defop[bd] != XI_OP_MOV &&
      !(sc->defop[bd] == 255 && sc->defphi[bd]))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  ds = &sc->defslots[bd];
  if (ds->slot == XI_NOSLOT || ds->nslots != 1 || ds->slot >= sc->framesize)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (in->srcpc < sc->entry_pc || in->srcpc >= sc->pt->sizebc ||
      (sc->last_effect_pc != XI_NODEF && in->srcpc <= sc->last_effect_pc))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  base = xi_get_tref(J, sc, bd);
  if (!tref_istab(base)) lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (xi_m9_fresh_base(sc, bd)) {
    if (!sc->m9shadow)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    settabV(J->L, &tabv, sc->m9shadow);
    btv = &tabv;
  } else {
    btv = &J->L->base[ds->slot];
  }
  if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL)
    lj_trace_err(J, LJ_TRERR_BADTYPE);

  if (in->op == XI_OP_TSETV) {
    uint32_t kd = in->b;
    if (kd >= sc->ndefs || kd >= sc->xi->ndefs)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (sc->defkind[kd] != XI_DK_NUM && sc->defkind[kd] != XI_DK_SCALAR)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (sc->cv[kd].tag != XICV_NUM)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    setnumV(&keyv, sc->cv[kd].num);
    key = xi_get_tref(J, sc, kd);
    if (!tref_isnumber(key)) lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (sc->defconst[kd] != XI_NODEF) {
      kconst = 1;
      knum = sc->cv[kd].num;
    }
    vd = in->imm;
  } else if (in->op == XI_OP_TSETS) {
    GCobj *g;
    if (in->imm >= sc->pt->sizekgc || in->imm >= sc->xi->proto_sizekgc)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    g = xi_kgc(sc->pt, in->imm);
    if (g->gch.gct != ~LJ_TSTR) lj_trace_err(J, LJ_TRERR_BADTYPE);
    setstrV(J->L, &keyv, gco2str(g));
    key = lj_ir_kstr(J, gco2str(g));
    kconst = 1; kstr = 1; kstrp = gco2str(g);
    vd = in->b;
  } else if (in->op == XI_OP_TSETB) {
    if (in->imm > 0xffu) lj_trace_err(J, LJ_TRERR_BADTYPE);
    setintV(&keyv, (int32_t)in->imm);
    key = lj_ir_kint(J, (int32_t)in->imm);
    kconst = 1; knum = (lua_Number)in->imm;
    vd = in->b;
  } else {
    lj_trace_err(J, LJ_TRERR_BADTYPE);
    return;
  }
  if (vd >= sc->ndefs || vd >= sc->xi->ndefs)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  vdk = sc->defkind[vd];
  if (vdk != XI_DK_NUM && vdk != XI_DK_BOOL && vdk != XI_DK_DYN)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  val = xi_get_rawtref(J, sc, vd);
  if (tref_isgcv(val)) lj_trace_err(J, LJ_TRERR_BADTYPE);
  vcv = &sc->cv[vd];
  if (vcv->tag == XICV_NUM) {
    if (!tref_isnumber(val)) lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (tref_isint(val)) {
      if ((lua_Number)(int32_t)vcv->num != vcv->num)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      setintV(&valv, (int32_t)vcv->num);
    } else {
      setnumV(&valv, vcv->num);
    }
  } else if (vcv->tag == XICV_BOOL) {
    if (val != TREF_TRUE && val != TREF_FALSE)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    setboolV(&valv, vcv->b != 0);
  } else if (vcv->tag == XICV_NIL) {
    if (val != TREF_NIL) lj_trace_err(J, LJ_TRERR_BADTYPE);
    setnilV(&valv);
  } else {
    lj_trace_err(J, LJ_TRERR_BADTYPE);
    return;
  }

  xi_snap_at(J, sc, in->srcpc);
  if (!sc->tabguarded[bd] && !xi_m9_fresh_base(sc, bd)) {
    TRef mt = xi_emitir(J, IRT(IR_FLOAD, IRT_TAB), base, IRFL_TAB_META);
    xi_emitir(J, IRTG(IR_EQ, IRT_TAB), mt, lj_ir_knull(J, IRT_TAB));
    sc->tabguarded[bd] = 1;
  }
  memset(&ix, 0, sizeof(ix));
  copyTV(J->L, &ix.tabv, btv);
  copyTV(J->L, &ix.keyv, &keyv);
  copyTV(J->L, &ix.valv, &valv);
  ix.tab = base;
  ix.key = key;
  ix.val = val;
  ix.idxchain = 0;
  (void)lj_record_idx(J, &ix);
  if (sc->npending >= sc->xi->ninsns)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  {
    XIPendingStore *ps = &sc->pending[sc->npending++];
    ps->base = base;
    ps->key = key;
    ps->raw = val;
    ps->tabptr = tabV(btv);
    ps->cv = *vcv;
    ps->keyconst = kconst;
    ps->keyisstr = kstr;
    ps->keynum = knum;
    ps->keystr = kstrp;
  }
  sc->last_effect_pc = in->srcpc;
}

static void xi_prepare_arith(jit_State *J, XIRecScratch *sc,
			      const XIInsn *in, TRef *ra, TRef *rb)
{
  TRef a = xi_get_tref(J, sc, in->a);
  TRef b = xi_get_tref(J, sc, in->b);
  if (tref_isstr(a) || tref_isstr(b)) {
    /* M7: official numeric-string conversion guard at the exact arithmetic
    ** source PC, after check_post_effect_pc and before dependent arithmetic/
    ** effect IR. The snapshot restores the original string operands so a
    ** failed conversion resumes this arithmetic instruction once in the
    ** interpreter (which owns metamethod/error semantics). */
    xi_check_post_effect_guard_pc(J, sc, in->srcpc);
    xi_snap_for_guard(J, sc, in->srcpc);
    if (tref_isstr(a))
      a = xi_emitir(J, IRTG(IR_STRTO, IRT_NUM), a, 0);
    if (tref_isstr(b))
      b = xi_emitir(J, IRTG(IR_STRTO, IRT_NUM), b, 0);
  }
  *ra = xi_to_num_tref(J, a);
  *rb = xi_to_num_tref(J, b);
}

/* M8: emit the runtime frame-function SLOAD, guarded UREFC/ULOAD and exact
** helper-closure equality guard at the real GETUPVAL source PC. No
** constification or static GCupval* address is allowed. */
static void xi_emit_m8_getupval(jit_State *J, XIRecScratch *sc,
				const XIInsn *in)
{
  uint32_t imm = in->imm;
  GCupval *uvp;
  cTValue *tv;
  GCfunc *hfn;
  const LXIR *hxi = NULL;
  TRef fn, uref, loaded;
  uint32_t uv;
  if (in->def >= sc->ndefs || in->a != XI_NODEF || in->b != XI_NODEF)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (imm >= (uint32_t)sc->pt->sizeuv ||
      imm >= (uint32_t)J->fn->l.nupvalues ||
      gcref(J->fn->l.uvptr[imm]) == NULL)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  uvp = gco2uv(gcref(J->fn->l.uvptr[imm]));
  tv = uvval(uvp);
  if (!tvisfunc(tv) || !isluafunc(funcV(tv)))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  hfn = funcV(tv);
  if (!lj_xi_helper_check(hfn, &hxi))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (in->srcpc < sc->entry_pc || in->srcpc >= sc->pt->sizebc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  xi_check_post_effect_guard_pc(J, sc, in->srcpc);
  /* One source-PC snapshot for all guards below; any failure exits at the
  ** original GETUPVAL bytecode and re-issues GETUPVAL+CALL once. */
  xi_snap_for_guard(J, sc, in->srcpc);
  fn = xi_emitir_raw(J, IRTG(IR_SLOAD, IRT_FUNC),
		     (int32_t)J->baseslot - 1 - LJ_FR2,
		     IRSLOAD_TYPECHECK | IRSLOAD_READONLY);
  J->base[-1-LJ_FR2] = fn;
  uv = ((imm & 0x7fu) << 8) |
       (hashrot(uvp->dhash, uvp->dhash + HASH_BIAS) & 0xffu);
  uref = xi_emitir(J, IRTG(IR_UREFC, IRT_PGC), fn, uv);
  loaded = xi_emitir(J, IRTG(IR_ULOAD, IRT_FUNC), uref, 0);
  xi_emitir(J, IRTG(IR_EQ, IRT_FUNC), loaded, lj_ir_kfunc(J, hfn));
  sc->m8hfn = hfn;
  sc->m8hxi = hxi;
  sc->m8uget_def = in->def;
  sc->trefs[in->def] = loaded;
  sc->rawtrefs[in->def] = loaded;
  xi_cv_clear(&sc->cv[in->def]);
}

/* M8: inline the verified straight-line pure-helper numeric sidecar using
** only official IR arithmetic/constant emitters and stack-local mapping (no
** calls, frames, allocations, tables, strings, barriers, guards, or heap
** scratch). All runtime guards were emitted at GETUPVAL before this point. */
static void xi_emit_m8_call(jit_State *J, XIRecScratch *sc, const XIInsn *in,
			    TRef *tr_out, XICVal *cv_out)
{
  const LXIR *hxi = sc->m8hxi;
  const XIBlock *hb;
  const XIInsn *hi;
  const XIConst *hconsts;
  TRef htr[64];
  XICVal hcv[64];
  uint8_t hkind[64];
  TRef argtr[8];
  XICVal argcv[8];
  uint32_t k, j, nargs = in->imm, retseen = 0;
  TRef res = 0;
  XICVal rescv;
  xi_cv_clear(&rescv);
  if (!hxi || !sc->m8hfn || in->a != sc->m8uget_def ||
      in->a >= sc->ndefs || in->def == XI_NODEF ||
      in->def >= sc->ndefs || nargs < 1 || nargs > 8 ||
      hxi->ndefs == 0 || hxi->ndefs > 64 ||
      hxi->ninsns == 0 || hxi->ninsns > 64 ||
      hxi->nblocks != 2 || hxi->numparams != nargs ||
      hxi->proto_sizebc != (uint32_t)funcproto(sc->m8hfn)->sizebc ||
      in->b > sc->xi->nopargs ||
      (uint64_t)in->b + nargs > sc->xi->nopargs ||
      in->srcpc < sc->entry_pc || in->srcpc >= sc->pt->sizebc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  memset(htr, 0, sizeof(htr));
  memset(hkind, 0, sizeof(hkind));
  for (k = 0; k < nargs; k++) {
    uint32_t ad = sc->opargs[in->b + k];
    TRef atr;
    if (ad >= sc->ndefs || sc->cv[ad].tag != XICV_NUM)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    atr = xi_get_tref(J, sc, ad);
    if (!tref_isnumber(atr))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    argtr[k] = xi_to_num_tref(J, atr);
    argcv[k] = sc->cv[ad];
    argcv[k].tag = XICV_NUM;
  }
  if (!lj_xi_helper_check(sc->m8hfn, &hxi) || hxi != sc->m8hxi)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  hb = xi_blocks(hxi);
  hi = xi_insns(hxi);
  hconsts = xi_consts(hxi);
  if (hb[0].first_insn != 0 || hb[0].nphis != 0 ||
      hb[1].first_insn != hb[0].ninsns || hb[1].nphis != 0 ||
      (uint64_t)hb[1].first_insn + hb[1].ninsns != hxi->ninsns)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  for (j = 0; j < hb[0].ninsns; j++) {
    const XIInsn *pi = &hi[j];
    if (pi->op == XI_OP_PARAM) {
      uint32_t p = pi->imm, d = pi->def;
      if (p >= nargs || d >= 64 || hkind[d] != 0)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      htr[d] = argtr[p];
      hcv[d] = argcv[p];
      hkind[d] = 1;
    } else if (pi->op == XI_OP_CONST) {
      uint32_t d = pi->def;
      if (pi->imm >= hxi->nconsts || d >= 64 || hkind[d] != 0 ||
	  hconsts[pi->imm].tag != XI_C_NIL)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      hkind[d] = 2;  /* canonical dead entry-nil constant */
    } else if (pi->op == XI_OP_BR) {
      if (j + 1 != hb[0].ninsns)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
    } else {
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    }
  }
  for (j = 0; j < hb[1].ninsns; j++) {
    const XIInsn *o = &hi[hb[1].first_insn + j];
    uint32_t d = o->def;
    if (o->op == XI_OP_RET1) {
      if (retseen || j + 1 != hb[1].ninsns || o->a >= 64 ||
	  hkind[o->a] != 1 || htr[o->a] == 0)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      res = htr[o->a];
      rescv = hcv[o->a];
      rescv.tag = XICV_NUM;
      retseen = 1;
      continue;
    }
    if (d >= 64 || hkind[d] != 0)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    switch (o->op) {
    case XI_OP_CONST: {
      const XIConst *kc;
      if (o->imm >= hxi->nconsts ||
	  hconsts[o->imm].tag != XI_C_NUM)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      kc = &hconsts[o->imm];
      htr[d] = lj_ir_knum(J, kc->num);
      hcv[d].tag = XICV_NUM;
      hcv[d].b = 0;
      hcv[d].num = kc->num;
      hkind[d] = 1;
      break;
    }
    case XI_OP_MOV:
      if (o->a >= 64 || hkind[o->a] != 1 || htr[o->a] == 0)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      htr[d] = htr[o->a];
      hcv[d] = hcv[o->a];
      hkind[d] = 1;
      break;
    case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
    case XI_OP_DIV: case XI_OP_MOD: {
      IROp irop = (IROp)((int)IR_ADD + (int)(o->op - XI_OP_ADD));
      TRef ra, rb, tr;
      if (o->a >= 64 || o->b >= 64 ||
	  hkind[o->a] != 1 || hkind[o->b] != 1 ||
	  htr[o->a] == 0 || htr[o->b] == 0 ||
	  hcv[o->a].tag != XICV_NUM || hcv[o->b].tag != XICV_NUM)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      ra = xi_to_num_tref(J, htr[o->a]);
      rb = xi_to_num_tref(J, htr[o->b]);
      if (o->op == XI_OP_MOD) {
	TRef q = xi_emitir(J, IRTN(IR_DIV), ra, rb);
	q = xi_emitir(J, IRTN(IR_FPMATH), q, IRFPM_FLOOR);
	tr = xi_emitir(J, IRTN(IR_MUL), q, rb);
	tr = xi_emitir(J, IRTN(IR_SUB), ra, tr);
      } else {
	tr = xi_emitir(J, IRTN(irop), ra, rb);
      }
      htr[d] = tr;
      hcv[d].tag = XICV_NUM;
      hcv[d].b = 0;
      hcv[d].num = lj_vm_foldarith(hcv[o->a].num, hcv[o->b].num,
				    (int)irop - (int)IR_ADD);
      hkind[d] = 1;
      break;
    }
    case XI_OP_UNM: {
      TRef tr;
      if (o->a >= 64 || hkind[o->a] != 1 || htr[o->a] == 0 ||
	  hcv[o->a].tag != XICV_NUM)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      tr = xi_emitir(J, IRTN(IR_NEG), xi_to_num_tref(J, htr[o->a]),
		     lj_ir_ksimd(J, LJ_KSIMD_NEG));
      htr[d] = tr;
      hcv[d].tag = XICV_NUM;
      hcv[d].b = 0;
      hcv[d].num = -hcv[o->a].num;
      hkind[d] = 1;
      break;
    }
    default:
      lj_trace_err(J, LJ_TRERR_BADTYPE);
      return;
    }
  }
  if (!retseen || res == 0 || rescv.tag != XICV_NUM || !tref_isnumber(res))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  *tr_out = res;
  *cv_out = rescv;
}

static void xi_emit_data(jit_State *J, XIRecScratch *sc, const XIInsn *in)
{
  uint32_t op = in->op, def = in->def;
  TRef tr = 0, raw = 0, ra, rb;
  XICVal out;
  xi_cv_clear(&out);
  if (op == XI_OP_TSETV || op == XI_OP_TSETS || op == XI_OP_TSETB) {
    xi_emit_table_store(J, sc, in);
    return;
  }
  if (op == XI_OP_GETUPVAL) {
    xi_emit_m8_getupval(J, sc, in);
    return;
  }
  if (def >= sc->ndefs) lj_trace_err(J, LJ_TRERR_BADTYPE);
  switch (op) {
  case XI_OP_CONST: {
    const XIConst *k;
    if (in->imm >= sc->xi->nconsts) lj_trace_err(J, LJ_TRERR_BADTYPE);
    k = &sc->consts[in->imm];
    if (k->tag == XI_C_NUM) tr = lj_ir_knum(J, k->num);
    else if (k->tag == XI_C_NIL) tr = TREF_NIL;
    else if (k->tag == XI_C_FALSE) tr = TREF_FALSE;
    else if (k->tag == XI_C_TRUE) tr = TREF_TRUE;
    else lj_trace_err(J, LJ_TRERR_BADTYPE);
    xi_cv_const(&out, k);
    break;
    }
  case XI_OP_MOV:
    tr = xi_get_tref(J, sc, in->a);
    raw = xi_get_rawtref(J, sc, in->a);
    out = sc->cv[in->a];
    break;
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL: case XI_OP_DIV: {
    IROp irop = (IROp)((int)IR_ADD + (int)(op - XI_OP_ADD));
    xi_prepare_arith(J, sc, in, &ra, &rb);
    tr = xi_emitir(J, IRTN(irop), ra, rb);
    if (sc->cv[in->a].tag == XICV_NUM &&
	sc->cv[in->b].tag == XICV_NUM) {
      out.tag = XICV_NUM;
      out.num = lj_vm_foldarith(sc->cv[in->a].num, sc->cv[in->b].num,
				(int)irop - (int)IR_ADD);
    }
    break;
    }
  case XI_OP_MOD: {
    TRef q, m;
    xi_prepare_arith(J, sc, in, &ra, &rb);
    q = xi_emitir(J, IRTN(IR_DIV), ra, rb);
    q = xi_emitir(J, IRTN(IR_FPMATH), q, IRFPM_FLOOR);
    m = xi_emitir(J, IRTN(IR_MUL), q, rb);
    tr = xi_emitir(J, IRTN(IR_SUB), ra, m);
    if (sc->cv[in->a].tag == XICV_NUM &&
	sc->cv[in->b].tag == XICV_NUM) {
      out.tag = XICV_NUM;
      out.num = lj_vm_foldarith(sc->cv[in->a].num, sc->cv[in->b].num,
				(int)IR_MOD - (int)IR_ADD);
    }
    break;
    }
  case XI_OP_UNM:
    ra = xi_to_num_tref(J, xi_get_tref(J, sc, in->a));
    tr = xi_emitir(J, IRTN(IR_NEG), ra, lj_ir_ksimd(J, LJ_KSIMD_NEG));
    if (sc->cv[in->a].tag == XICV_NUM) {
      out.tag = XICV_NUM;
      out.num = -sc->cv[in->a].num;
    }
    break;
  case XI_OP_NOT: {
    int truthy;
    ra = xi_get_tref(J, sc, in->a);
    if (sc->cv[in->a].tag == XICV_NIL) {
      truthy = 0;
    } else if (sc->cv[in->a].tag == XICV_BOOL) {
      truthy = sc->cv[in->a].b != 0;
    } else if (sc->cv[in->a].tag == XICV_NUM ||
	       sc->cv[in->a].tag == XICV_TAB) {
      truthy = 1;
    } else {
      truthy = tref_istruecond(ra) != 0;
    }
    tr = truthy ? TREF_FALSE : TREF_TRUE;
    raw = tr;
    out.tag = XICV_BOOL;
    out.b = truthy ? 0 : 1;
    break;
    }
  case XI_OP_TNEW: {
    uint32_t asize, hbits;
    if (sc->m9tabdef != XI_NODEF)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (in->a != XI_NODEF || in->b != XI_NODEF)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (in->srcpc < sc->entry_pc || in->srcpc >= sc->pt->sizebc)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (sc->last_effect_pc != XI_NODEF && in->srcpc <= sc->last_effect_pc)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (sc->defblock[def] != sc->latch || !sc->bbody[sc->latch])
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    hbits = XI_TNEW_HBITS(in->imm);
    asize = XI_TNEW_ASIZE(in->imm);
    if (hbits != 0 || asize < 1 || asize > 0x801u)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    xi_snap_at(J, sc, in->srcpc);
    (void)xi_shadow_create(J, sc, asize, hbits);
    tr = xi_emitir(J, IRTG(IR_TNEW, IRT_TAB), asize, hbits);
    raw = tr;
    out.tag = XICV_TAB;
    out.b = 0;
    out.num = 0;
    sc->m9tabdef = def;
    sc->last_effect_pc = in->srcpc;
    break;
    }
  case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
    tr = xi_emit_table_read(J, sc, in, &raw, &out);
    break;
  case XI_OP_CALL:
    xi_emit_m8_call(J, sc, in, &tr, &out);
    break;
  default:
    lj_trace_err(J, LJ_TRERR_BADTYPE);
    return;
  }
  if (raw == 0) raw = tr;
  sc->trefs[def] = tr;
  sc->rawtrefs[def] = raw;
  sc->cv[def] = out;
  xi_write_defslot(J, sc, def, raw);
}

static void xi_resolve_phis(jit_State *J, XIRecScratch *sc,
			    uint32_t target, uint32_t prev)
{
  const XIBlock *tb = &sc->blocks[target];
  uint32_t j, predidx = XI_NODEF;
  for (j = 0; j < tb->npreds; j++) {
    if (sc->preds[tb->first_pred + j] == prev) {
      predidx = j;
      break;
    }
  }
  if (predidx == XI_NODEF)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  for (j = 0; j < tb->nphis; j++) {
    const XIPhi *p = &sc->phis[tb->first_phi + j];
    uint32_t d = p->def, arg;
    TRef tr, raw;
    if (!sc->defused[d]) continue;
    if (p->nargs != tb->npreds ||
	(uint64_t)p->arg_first + p->nargs > sc->xi->nphiargs)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    arg = sc->phiargs[p->arg_first + predidx];
    tr = xi_get_tref(J, sc, arg);
    raw = xi_get_rawtref(J, sc, arg);
    if (sc->defkind[d] == XI_DK_BOOL) {
      if (!tref_ispri(raw))
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      if (sc->rawtrefs[d] && sc->rawtrefs[d] != raw)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
    }
    if (p->slot >= sc->framesize)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    sc->trefs[d] = tr;
    sc->rawtrefs[d] = raw;
    sc->cv[d] = sc->cv[arg];
    J->base[p->slot] = raw;
  }
}

static uint32_t xi_block_pc(XIRecScratch *sc, uint32_t b)
{
  if (b >= sc->nblocks) return XI_NODEF;
  return sc->bminpc[b];
}

/* Emit a non-merging source-PC snapshot. A NOP boundary is inserted when the
** previous snapshot has the same IR ref (no instruction in between) or merge
** is pending, so distinct source PCs are never folded together. */
static void xi_snap_at(jit_State *J, XIRecScratch *sc, uint32_t pc)
{
  if (pc >= sc->pt->sizebc || pc == sc->loop_pc ||
      pc == XI_NODEF || pc == UINT32_MAX)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  J->pc = sc->bc + pc;
  if (J->cur.nsnap > 0 &&
      (J->cur.snap[J->cur.nsnap-1].ref == J->cur.nins ||
       (J->mergesnap && !irt_isguard(J->guardemit))))
    xi_emitir_raw(J, IRT(IR_NOP, IRT_NIL), 0, 0);
  J->mergesnap = 0;
  lj_snap_add(J);
}

/* Emit a guard snapshot at a verified source bytecode PC. */
static void xi_snap_for_guard(jit_State *J, XIRecScratch *sc, uint32_t pc)
{
  xi_snap_at(J, sc, pc);
}

static void xi_check_post_effect_guard_pc(jit_State *J, XIRecScratch *sc,
					  uint32_t pc)
{
  /* After an emitted store all later guard exit snapshots must advance to a
  ** strictly later source PC. The latch loop-stop snapshot at entry_pc is
  ** emitted separately and is not a guard exit. */
  if (sc->last_effect_pc != XI_NODEF && pc <= sc->last_effect_pc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
}

/* Known build-time comparison result from concrete values, if available. */
static int xi_cmp_known(XIRecScratch *sc, const XIInsn *cmp, int *known_true)
{
  const XICVal *ca = &sc->cv[cmp->a], *cb = &sc->cv[cmp->b];
  if (cmp->op >= XI_OP_LT && cmp->op <= XI_OP_GE) {
    if (ca->tag != XICV_NUM || cb->tag != XICV_NUM) return 0;
    /* Both concrete values are numbers: use the same IR predicate as the
    ** executor/runtime (GT = !(a <= b), GE = !(a < b) for unordered NaN). */
    *known_true = lj_ir_numcmp(ca->num, cb->num, xi_cmp_irop(cmp->op));
    return 1;
  }
  if (cmp->op == XI_OP_EQ || cmp->op == XI_OP_NE) {
    int eq;
    if (ca->tag == XICV_NONE || cb->tag == XICV_NONE) return 0;
    if (ca->tag == XICV_NIL || cb->tag == XICV_NIL) {
      eq = (ca->tag == XICV_NIL && cb->tag == XICV_NIL);
    } else if (ca->tag == XICV_BOOL && cb->tag == XICV_BOOL) {
      eq = (ca->b == cb->b);
    } else if (ca->tag == XICV_NUM && cb->tag == XICV_NUM) {
      eq = (ca->num == cb->num);
    } else if (ca->tag == XICV_TAB && cb->tag == XICV_TAB) {
      return 0;
    } else {
      eq = 0;
    }
    *known_true = (cmp->op == XI_OP_EQ) ? eq : !eq;
    return 1;
  }
  return 0;
}

/* Emit a comparison branch guard for chosen_true at this CFG edge. The
** snapshot PC is the untaken bytecode target so a guard failure resumes
** exactly on the other edge without re-executing the comparison.
*/
static void xi_emit_compare_guard(jit_State *J, XIRecScratch *sc,
				  const XIInsn *cmp, int chosen_true,
				  uint32_t untaken_pc)
{
  TRef ra = xi_get_tref(J, sc, cmp->a);
  TRef rb = xi_get_tref(J, sc, cmp->b);
  if (cmp->op >= XI_OP_LT && cmp->op <= XI_OP_GE) {
    IROp irop;
    ra = xi_to_num_tref(J, ra);
    rb = xi_to_num_tref(J, rb);
    if (tref_isk2(ra, rb)) {
      int known_true;
      if (!xi_cmp_known(sc, cmp, &known_true) || known_true != chosen_true)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      return;
    }
    xi_check_post_effect_guard_pc(J, sc, untaken_pc);
    xi_snap_for_guard(J, sc, untaken_pc);
    irop = xi_cmp_irop(cmp->op);
    if (!chosen_true) irop = xi_cmp_neg_irop(irop);
    xi_emitir(J, IRTG(irop, IRT_NUM), ra, rb);
    return;
  }
  /* Equality/inequality. */
  if (tref_ispri(ra) && tref_ispri(rb)) {
    int eq = (tref_ref(ra) == tref_ref(rb));
    int res = (cmp->op == XI_OP_EQ) ? eq : !eq;
    if (res != chosen_true)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    return;
  }
  if (tref_isnumber(ra) && tref_isnumber(rb)) {
    IROp irop;
    ra = xi_to_num_tref(J, ra);
    rb = xi_to_num_tref(J, rb);
    if (tref_isk2(ra, rb)) {
      int known_true;
      if (!xi_cmp_known(sc, cmp, &known_true) || known_true != chosen_true)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      return;
    }
    xi_check_post_effect_guard_pc(J, sc, untaken_pc);
    xi_snap_for_guard(J, sc, untaken_pc);
    if (cmp->op == XI_OP_EQ)
      irop = chosen_true ? IR_EQ : IR_NE;
    else
      irop = chosen_true ? IR_NE : IR_EQ;
    xi_emitir(J, IRTG(irop, IRT_NUM), ra, rb);
    return;
  }
  if (tref_istab(ra) && tref_istab(rb))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (tref_istab(ra) || tref_istab(rb) ||
      (tref_ispri(ra) && tref_isnumber(rb)) ||
      (tref_isnumber(ra) && tref_ispri(rb))) {
    int eq = 0;
    int res = (cmp->op == XI_OP_EQ) ? eq : !eq;
    if (res != chosen_true)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    return;
  }
  lj_trace_err(J, LJ_TRERR_BADTYPE);
}

/* Emit one block's straight-line data ops (everything before the final
** terminator and, for comparison branches, before the comparison insn).
*/
static void xi_emit_block_data(jit_State *J, XIRecScratch *sc, uint32_t b)
{
  const XIBlock *bl = &sc->blocks[b];
  const XIInsn *last = &sc->insns[bl->first_insn + bl->ninsns - 1];
  uint32_t end = bl->ninsns - 1, j;
  if ((last->op == XI_OP_BRTRUE || last->op == XI_OP_BRFALSE) &&
      bl->ninsns >= 2) {
    const XIInsn *prev = &sc->insns[bl->first_insn + bl->ninsns - 2];
    if (prev->op >= XI_OP_EQ && prev->op <= XI_OP_GE)
      end = bl->ninsns - 2;
  }
  for (j = 0; j < end; j++)
    xi_emit_data(J, sc, &sc->insns[bl->first_insn + j]);
}

static void xi_builder_mark_use(jit_State *J, XIRecScratch *sc, uint32_t d)
{
  if (d >= sc->ndefs)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  sc->defused[d] = 1;
}

static uint32_t xi_builder_insn_uses(XIRecScratch *sc, const XIInsn *in,
				     uint32_t uses[9])
{
  switch (in->op) {
  case XI_OP_MOV: case XI_OP_UNM: case XI_OP_NOT:
  case XI_OP_TGETS: case XI_OP_TGETB: case XI_OP_RET1:
  case XI_OP_BRTRUE: case XI_OP_BRFALSE:
    uses[0] = in->a; return 1;
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD: case XI_OP_EQ: case XI_OP_NE:
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
  case XI_OP_TGETV:
    uses[0] = in->a; uses[1] = in->b; return 2;
  case XI_OP_TSETV:
    uses[0] = in->a; uses[1] = in->b; uses[2] = in->imm; return 3;
  case XI_OP_TSETS: case XI_OP_TSETB:
    uses[0] = in->a; uses[1] = in->b; return 2;
  case XI_OP_GETUPVAL:
    return 0;
  case XI_OP_CALL: {
    uint32_t k, imm = in->imm;
    if (in->b > sc->xi->nopargs ||
	(uint64_t)in->b + imm > sc->xi->nopargs || imm > 8)
      return 0;
    uses[0] = in->a;
    for (k = 0; k < imm; k++)
      uses[1 + k] = sc->opargs[in->b + k];
    return 1 + imm;
    }
  default:
    return 0;
  }
}

/* Build a root loop trace directly from verified v4 XI IR (M6: M5 single
** natural acyclic-interior loop plus effect-safe body raw table stores to
** outside-loop parameter/local TNEW/TDUP bases).
** Returns 1 if this root BC_LOOP was handled (state is now LJ_TRACE_END),
** 0 if the sidecar is absent/non-eligible (caller uses normal recorder).
** For an eligible sidecar a mismatched start PC aborts the trace so no
** bytecode-recorded root trace can masquerade as an XI trace.
*/
int lj_xi_jit_record_loop(jit_State *J)
{
  GCproto *pt = J->pt;
  LXIR *xi;
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs, *preds, *opargs;
  const XIConst *consts;
  const XIDefSlot *defslots;
  const XILoop *lp;
  BCIns *bc;
  uint32_t n, ndefs, framesize, i, j, k;
  uint32_t header, latch, entry = XI_NODEF, loop_pc, entry_pc;
  int m8 = 0;
  size_t off_cleanup, off_trefs, off_rawtrefs, off_cv, off_defblock, off_defop;
  size_t off_defconst, off_defa, off_defb, off_defkind, off_defphi;
  size_t off_defused, off_defexituse, off_tabguarded;
  size_t off_slotnum, off_slottab, off_slotprim, off_slotscalar;
  size_t off_bmark, off_bcond, off_bbody, off_breachL, off_bcanE;
  size_t off_bminpc, off_bmaxpc, off_bstack, off_bindeg, off_pending;
  size_t tmpsz;
  XIRecScratch *scp;
  XIRecScratch sc;
  XICleanup *cleanup;
  void *mem;
  uint32_t *defblock, *defop, *defconst, *defa, *defb;
  uint8_t *defkind, *defphi, *defused, *defexituse, *tabguarded;
  TRef *trefs, *rawtrefs, *slotnum, *slottab, *slotprim, *slotscalar;
  XICVal *cv;
  XIPendingStore *pending;
  uint8_t *bmark, *bcond, *bbody, *breachL, *bcanE;
  uint32_t *bminpc, *bmaxpc, *bstack, *bindeg;

  if (!pt || !J->startpc || J->parent != 0 || J->exitno != 0) return 0;
  xi = proto_xi(pt);
  if (!xi || xi->magic != LXIR_MAGIC || xi->size < sizeof(LXIR))
    return 0;
  if (xi_is_callframe(xi)) {
    if (xi->flags != XI_F_CALLFRAME || xi->ncallsites != 1u ||
	xi->nloops != 1u)
      return 0;
    J->xi_trace = 1;
    J->xi_callframe = 1;
    xi_cf_deconstify_upvalues(J->fn);
    if (xi->off_callsites < xi->size &&
	xi->off_callsites <= (uint32_t)xi->size - sizeof(XICallSite)) {
      const XICallSite *cs = xi_callsites(xi);
      uint32_t uv = 0;
      GCfunc *cfn = xi_cf_resolve_fn(J->L, J->fn, pt, cs->call_srcpc, &uv);
      if (cfn) xi_cf_deconstify_upvalues(cfn);
    }
    return 0;
  }
  if (xi->version != LXIR_VERSION_V4 || !(xi->flags & XI_F_JIT_ELIGIBLE))
    return 0;
  /* From here on this trace is an XI trace attempt. */
  J->xi_trace = 1;
  if (xi->nloops != 1) lj_trace_err(J, LJ_TRERR_BADTYPE);
  lp = &xi_loops(xi)[0];
  if (!(lp->flags & (XI_LOOP_SIMPLE|XI_LOOP_BODY_CFG)) ||
      bc_op(*J->startpc) != BC_LOOP ||
      proto_bcpos(pt, J->startpc) != lp->loop_pc ||
      !J->pc || proto_bcpos(pt, J->pc) != lp->entry_pc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (1 + pt->framesize >= LJ_MAX_JSLOTS)
    lj_trace_err(J, LJ_TRERR_STACKOV);

  n = xi->nblocks;
  ndefs = xi->ndefs;
  framesize = xi->framesize;
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  phis = xi_phis(xi);
  phiargs = xi_phiargs(xi);
  preds = xi_preds(xi);
  opargs = xi_opargs(xi);
  consts = xi_consts(xi);
  defslots = xi_defslots(xi);
  bc = proto_bc(pt);
  header = lp->header;
  latch = lp->latch;
  loop_pc = lp->loop_pc;
  entry_pc = lp->entry_pc;
  if (header >= n || latch >= n || header == latch ||
      framesize > 255 || ndefs > LXIR_MAX_DEFS ||
      loop_pc >= pt->sizebc || entry_pc >= pt->sizebc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);

  /* Allocate one scratch block and register it for abort cleanup. */
  off_cleanup = 0;
  off_trefs = (sizeof(XICleanup) + 3u) & ~(size_t)3u;
  off_rawtrefs = (off_trefs + (size_t)ndefs * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_cv = (off_rawtrefs + (size_t)ndefs * sizeof(TRef) + 7u) & ~(size_t)7u;
  off_defblock = (off_cv + (size_t)ndefs * sizeof(XICVal) + 3u) & ~(size_t)3u;
  off_defop = (off_defblock + (size_t)ndefs * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_defconst = (off_defop + (size_t)ndefs * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_defa = (off_defconst + (size_t)ndefs * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_defb = (off_defa + (size_t)ndefs * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_defkind = (off_defb + (size_t)ndefs * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_defphi = off_defkind + (size_t)ndefs;
  off_defused = off_defphi + (size_t)ndefs;
  off_defexituse = off_defused + (size_t)ndefs;
  off_tabguarded = off_defexituse + (size_t)ndefs;
  off_slotnum = (off_tabguarded + (size_t)ndefs + 3u) & ~(size_t)3u;
  off_slottab = (off_slotnum + (size_t)framesize * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_slotprim = (off_slottab + (size_t)framesize * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_slotscalar = (off_slotprim + (size_t)framesize * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_bmark = (off_slotscalar + (size_t)framesize * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_bcond = off_bmark + (size_t)n;
  off_bbody = off_bcond + (size_t)n;
  off_breachL = off_bbody + (size_t)n;
  off_bcanE = off_breachL + (size_t)n;
  off_bminpc = (off_bcanE + (size_t)n + 3u) & ~(size_t)3u;
  off_bmaxpc = (off_bminpc + (size_t)n * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_bstack = (off_bmaxpc + (size_t)n * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_bindeg = (off_bstack + (size_t)n * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_pending = (off_bindeg + (size_t)n * sizeof(uint32_t) + 7u) & ~(size_t)7u;
  tmpsz = off_pending + (size_t)xi->ninsns * sizeof(XIPendingStore);
  if (tmpsz > (size_t)LJ_MAX_MEM)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  mem = lj_mem_new(J->L, (GCSize)tmpsz);
  J->xi_tmp = mem;
  J->xi_tmpsz = tmpsz;
  cleanup = (XICleanup *)((char *)mem + off_cleanup);
  memset(cleanup, 0, sizeof(*cleanup));
  cleanup->magic = XI_CLEANUP_MAGIC;

  trefs = (TRef *)((char *)mem + off_trefs);
  rawtrefs = (TRef *)((char *)mem + off_rawtrefs);
  cv = (XICVal *)((char *)mem + off_cv);
  defblock = (uint32_t *)((char *)mem + off_defblock);
  defop = (uint32_t *)((char *)mem + off_defop);
  defconst = (uint32_t *)((char *)mem + off_defconst);
  defa = (uint32_t *)((char *)mem + off_defa);
  defb = (uint32_t *)((char *)mem + off_defb);
  defkind = (uint8_t *)((char *)mem + off_defkind);
  defphi = (uint8_t *)((char *)mem + off_defphi);
  defused = (uint8_t *)((char *)mem + off_defused);
  defexituse = (uint8_t *)((char *)mem + off_defexituse);
  tabguarded = (uint8_t *)((char *)mem + off_tabguarded);
  slotnum = (TRef *)((char *)mem + off_slotnum);
  slottab = (TRef *)((char *)mem + off_slottab);
  slotprim = (TRef *)((char *)mem + off_slotprim);
  slotscalar = (TRef *)((char *)mem + off_slotscalar);
  bmark = (uint8_t *)((char *)mem + off_bmark);
  bcond = (uint8_t *)((char *)mem + off_bcond);
  bbody = (uint8_t *)((char *)mem + off_bbody);
  breachL = (uint8_t *)((char *)mem + off_breachL);
  bcanE = (uint8_t *)((char *)mem + off_bcanE);
  bminpc = (uint32_t *)((char *)mem + off_bminpc);
  bmaxpc = (uint32_t *)((char *)mem + off_bmaxpc);
  bstack = (uint32_t *)((char *)mem + off_bstack);
  bindeg = (uint32_t *)((char *)mem + off_bindeg);
  pending = (XIPendingStore *)((char *)mem + off_pending);

  memset(&sc, 0, sizeof(sc));
  sc.xi = xi;
  sc.blocks = blocks;
  sc.insns = insns;
  sc.phis = phis;
  sc.phiargs = phiargs;
  sc.preds = preds;
  sc.opargs = opargs;
  sc.consts = consts;
  sc.defslots = defslots;
  sc.preq = xi_paramreq(xi);
  sc.bc = bc;
  sc.pt = pt;
  sc.nblocks = n;
  sc.ndefs = ndefs;
  sc.framesize = framesize;
  sc.header = header;
  sc.latch = latch;
  sc.entry_pc = entry_pc;
  sc.loop_pc = loop_pc;
  sc.last_effect_pc = XI_NODEF;
  sc.pending = pending;
  sc.npending = 0;
  sc.cleanup = cleanup;
  sc.m9shadow = NULL;
  sc.m9tabdef = XI_NODEF;
  sc.trefs = trefs;
  sc.rawtrefs = rawtrefs;
  sc.cv = cv;
  sc.defblock = defblock;
  sc.defop = defop;
  sc.defconst = defconst;
  sc.defa = defa;
  sc.defb = defb;
  sc.defkind = defkind;
  sc.defphi = defphi;
  sc.defused = defused;
  sc.defexituse = defexituse;
  sc.tabguarded = tabguarded;
  sc.slotnum = slotnum;
  sc.slottab = slottab;
  sc.slotprim = slotprim;
  sc.slotscalar = slotscalar;
  sc.bmark = bmark;
  sc.bcond = bcond;
  sc.bbody = bbody;
  sc.breachL = breachL;
  sc.bcanE = bcanE;
  sc.bminpc = bminpc;
  sc.bmaxpc = bmaxpc;
  sc.bstack = bstack;
  sc.bindeg = bindeg;
  scp = &sc;

  memset(trefs, 0, (size_t)ndefs * sizeof(TRef));
  memset(rawtrefs, 0, (size_t)ndefs * sizeof(TRef));
  memset(cv, 0, (size_t)ndefs * sizeof(XICVal));
  memset(slotnum, 0, (size_t)framesize * sizeof(TRef));
  memset(slottab, 0, (size_t)framesize * sizeof(TRef));
  memset(slotprim, 0, (size_t)framesize * sizeof(TRef));
  memset(slotscalar, 0, (size_t)framesize * sizeof(TRef));
  memset(bmark, 0, n);
  memset(bcond, 0, n);
  memset(bbody, 0, n);
  memset(breachL, 0, n);
  memset(bcanE, 0, n);
  memset(defphi, 0, ndefs);
  memset(defused, 0, ndefs);
  memset(defexituse, 0, ndefs);
  memset(tabguarded, 0, ndefs);
  for (i = 0; i < ndefs; i++) {
    defblock[i] = XI_NODEF;
    defop[i] = 255;
    defconst[i] = XI_NODEF;
    defa[i] = defb[i] = XI_NODEF;
    defkind[i] = XI_DK_NONE;
  }

  /* Metadata pass: block PCs, def ownership, constants and initial kinds. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if ((uint64_t)bl->first_insn + bl->ninsns > xi->ninsns ||
	(uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	(uint64_t)bl->first_pred + bl->npreds > xi->npreds ||
	bl->ninsns == 0 || bl->nsucc > 2)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    bminpc[i] = UINT32_MAX;
    bmaxpc[i] = 0;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= ndefs || defblock[p->def] != XI_NODEF ||
	  (uint64_t)p->arg_first + p->nargs > xi->nphiargs)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      defblock[p->def] = i;
      defphi[p->def] = 1;
      defop[p->def] = 255;
    }
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      if (in->op >= XI_OP__MAX || in->srcpc >= pt->sizebc)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      if (in->srcpc < bminpc[i]) bminpc[i] = in->srcpc;
      if (in->srcpc > bmaxpc[i]) bmaxpc[i] = in->srcpc;
      if (in->def != XI_NODEF) {
	if (in->def >= ndefs || defblock[in->def] != XI_NODEF)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
	defblock[in->def] = i;
	defop[in->def] = in->op;
	defa[in->def] = (in->op == XI_OP_PARAM) ? in->imm : in->a;
	defb[in->def] = in->b;
	if (in->op == XI_OP_CONST) {
	  if (in->imm >= xi->nconsts) lj_trace_err(J, LJ_TRERR_BADTYPE);
	  defconst[in->def] = in->imm;
	}
      }
    }
  }
  for (i = 0; i < ndefs; i++)
    if (defblock[i] == XI_NODEF)
      lj_trace_err(J, LJ_TRERR_BADTYPE);

  /* M8 call-shape detection and defensive metadata validation. */
  {
    uint32_t calls = 0, ugets = 0, udef = XI_NODEF, cdef = XI_NODEF;
    uint32_t cpc = XI_NODEF, upc = XI_NODEF;
    for (i = 0; i < xi->ninsns; i++) {
      const XIInsn *in = &insns[i];
      if (in->op == XI_OP_GETUPVAL) {
	ugets++;
	udef = in->def;
	upc = in->srcpc;
	if (in->def == XI_NODEF || in->def >= ndefs ||
	    in->imm >= (uint32_t)pt->sizeuv ||
	    in->a != XI_NODEF || in->b != XI_NODEF)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
      } else if (in->op == XI_OP_CALL) {
	calls++;
	cdef = in->def;
	cpc = in->srcpc;
	if (in->def == XI_NODEF || in->def >= ndefs ||
	    in->a >= ndefs || in->imm < 1 || in->imm > 8 ||
	    in->b > xi->nopargs ||
	    (uint64_t)in->b + in->imm > xi->nopargs ||
	    in->srcpc >= pt->sizebc)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
	for (k = 0; k < in->imm; k++) {
	  uint32_t ad = opargs[in->b + k];
	  if (ad >= ndefs || defblock[ad] == XI_NODEF)
	    lj_trace_err(J, LJ_TRERR_BADTYPE);
	}
      }
    }
    if (calls || ugets) {
      m8 = 1;
      if (calls != 1 || ugets != 1 || udef == XI_NODEF ||
	  cdef == XI_NODEF || upc >= cpc ||
	  upc >= pt->sizebc)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      for (i = 0; i < xi->ninsns; i++) {
	const XIInsn *in = &insns[i];
	if (in->op == XI_OP_CALL && in->a != udef)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
      }
    }
  }

  /* Mark natural loop, partition cond/body, find body entry. */
  bmark[header] = 1;
  bmark[latch] = 1;
  {
    uint32_t top = 0, cnt = 2;
    bstack[top++] = latch;
    while (top > 0) {
      uint32_t x = bstack[--top];
      const XIBlock *bl = &blocks[x];
      for (j = 0; j < bl->npreds; j++) {
	uint32_t p = preds[bl->first_pred + j];
	if (p >= n) lj_trace_err(J, LJ_TRERR_BADTYPE);
	if (p == header) continue;
	if (!bmark[p]) {
	  if (cnt >= n) lj_trace_err(J, LJ_TRERR_BADTYPE);
	  bmark[p] = 1;
	  cnt++;
	  bstack[top++] = p;
	}
      }
    }
  }
  for (i = 0; i < n; i++) {
    if (!bmark[i]) continue;
    if (bmaxpc[i] < loop_pc) bcond[i] = 1;
    else if (bminpc[i] >= entry_pc) bbody[i] = 1;
    else lj_trace_err(J, LJ_TRERR_BADTYPE);
  }
  if (!bcond[header] || !bbody[latch])
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!bbody[i] || bminpc[i] != entry_pc) continue;
    {
      int allcond = 1;
      if (bl->npreds == 0) continue;
      for (j = 0; j < bl->npreds; j++) {
	uint32_t p = preds[bl->first_pred + j];
	if (p >= n || !bmark[p] || !bcond[p]) { allcond = 0; break; }
      }
      if (allcond) {
	if (entry != XI_NODEF)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
	entry = i;
      }
    }
  }
  if (entry == XI_NODEF) lj_trace_err(J, LJ_TRERR_BADTYPE);
  sc.entry = entry;

  /* M8 accepted outer: one straight-line body block, no PHIs/data branches,
  ** exactly one GETUPVAL followed by one CALL. */
  if (m8) {
    uint32_t bcount = 0, ng = 0, nc = 0, ugpc = XI_NODEF, cpc = XI_NODEF;
    const XIBlock *bb;
    for (i = 0; i < n; i++) if (bbody[i]) bcount++;
    if (bcount != 1 || entry != latch || blocks[latch].nphis != 0)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    bb = &blocks[latch];
    if (bb->ninsns < 2) lj_trace_err(J, LJ_TRERR_BADTYPE);
    for (j = 0; j + 1 < bb->ninsns; j++) {
      const XIInsn *in = &insns[bb->first_insn + j];
      if (in->op == XI_OP_BR || in->op == XI_OP_BRTRUE ||
	  in->op == XI_OP_BRFALSE)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      if (in->op == XI_OP_GETUPVAL) { ng++; ugpc = in->srcpc; }
      else if (in->op == XI_OP_CALL) { nc++; cpc = in->srcpc; }
    }
    if (ng != 1 || nc != 1 || ugpc >= cpc ||
	ugpc < entry_pc || cpc >= pt->sizebc)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
  }

  /* Body reverse reachability to latch, condition forward reach to entry. */
  breachL[latch] = 1;
  {
    int changed = 1;
    while (changed) {
      changed = 0;
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	if (!bbody[i] || breachL[i] || i == latch) continue;
	for (j = 0; j < bl->nsucc; j++) {
	  uint32_t s = bl->succ[j];
	  if (s < n && bbody[s] && breachL[s]) {
	    breachL[i] = 1; changed = 1; break;
	  }
	}
      }
    }
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!bcond[i]) continue;
    for (j = 0; j < bl->nsucc; j++)
      if (bl->succ[j] == entry) bcanE[i] = 1;
  }
  {
    int changed = 1;
    while (changed) {
      changed = 0;
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	if (!bcond[i] || bcanE[i]) continue;
	for (j = 0; j < bl->nsucc; j++) {
	  uint32_t s = bl->succ[j];
	  if (s < n && bcond[s] && bcanE[s]) {
	    bcanE[i] = 1; changed = 1; break;
	  }
	}
      }
    }
  }

  /* Initial def kinds from verified metadata/ops. */
  for (i = 0; i < ndefs; i++) {
    uint32_t op = defop[i];
    if (op == 255) {
      defkind[i] = XI_DK_NONE;
    } else if (op == XI_OP_PARAM) {
      uint8_t r;
      if (defa[i] >= xi->numparams) lj_trace_err(J, LJ_TRERR_BADTYPE);
      r = sc.preq[defa[i]];
      if ((r & ~(XI_PREQ_NUM|XI_PREQ_TAB)) != 0 ||
	  ((r & XI_PREQ_NUM) != 0 && (r & XI_PREQ_TAB) != 0))
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      if (r & XI_PREQ_TAB) defkind[i] = XI_DK_TAB;
      else if (r & XI_PREQ_NUM) defkind[i] = XI_DK_NUM;
      else defkind[i] = XI_DK_SCALAR;
    } else if (op == XI_OP_CONST) {
      uint8_t tag;
      if (defconst[i] >= xi->nconsts)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      tag = consts[defconst[i]].tag;
      if (tag == XI_C_NUM) defkind[i] = XI_DK_NUM;
      else if (tag == XI_C_NIL || tag == XI_C_FALSE || tag == XI_C_TRUE)
	defkind[i] = XI_DK_BOOL;
      else defkind[i] = XI_DK_OTHER;
    } else if (op == XI_OP_MOV) {
      defkind[i] = XI_DK_NONE;
    } else if (op >= XI_OP_ADD && op <= XI_OP_UNM) {
      defkind[i] = XI_DK_NUM;
    } else if (op == XI_OP_NOT) {
      defkind[i] = XI_DK_BOOL;
    } else if (op >= XI_OP_EQ && op <= XI_OP_GE) {
      defkind[i] = XI_DK_BOOL;
    } else if (op >= XI_OP_TGETV && op <= XI_OP_TGETB) {
      defkind[i] = XI_DK_DYN;
    } else if (op == XI_OP_TNEW || op == XI_OP_TDUP) {
      defkind[i] = XI_DK_TAB;
    } else if (op == XI_OP_GETUPVAL) {
      defkind[i] = XI_DK_FUNC;
    } else if (op == XI_OP_CALL) {
      defkind[i] = XI_DK_NUM;
    } else {
      defkind[i] = XI_DK_OTHER;
    }
  }
  /* Resolve MOV/PHI kinds to a fixed point. */
  {
    int changed = 1, rounds = 0;
    while (changed && rounds < (int)ndefs + 4) {
      changed = 0;
      rounds++;
      for (i = 0; i < ndefs; i++) {
	if (defop[i] == XI_OP_MOV) {
	  uint32_t s = defa[i];
	  uint8_t ks;
	  if (s >= ndefs) lj_trace_err(J, LJ_TRERR_BADTYPE);
	  ks = defkind[s];
	  if (ks == XI_DK_NONE) continue;
	  if (defkind[i] == XI_DK_NONE) {
	    defkind[i] = ks; changed = 1;
	  } else if (defkind[i] != ks && defkind[i] != XI_DK_OTHER) {
	    defkind[i] = XI_DK_OTHER; changed = 1;
	  }
	}
      }
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	for (j = 0; j < bl->nphis; j++) {
	  const XIPhi *p = &phis[bl->first_phi + j];
	  uint32_t d = p->def, kk;
	  uint8_t cand = XI_DK_NONE;
	  int conflict = 0;
	  if (defkind[d] == XI_DK_OTHER) continue;
	  for (kk = 0; kk < p->nargs; kk++) {
	    uint32_t a = phiargs[p->arg_first + kk];
	    if (defkind[a] == XI_DK_NONE) continue;
	    if (cand == XI_DK_NONE) cand = defkind[a];
	    else if (defkind[a] != cand) conflict = 1;
	  }
	  if (cand == XI_DK_NONE) continue;
	  cand = conflict ? XI_DK_OTHER : cand;
	  if (defkind[d] == XI_DK_NONE) {
	    defkind[d] = cand; changed = 1;
	  } else if (defkind[d] != cand && defkind[d] != XI_DK_OTHER) {
	    defkind[d] = XI_DK_OTHER; changed = 1;
	  }
	}
      }
    }
  }
  for (i = 0; i < ndefs; i++)
    if (defkind[i] == XI_DK_NONE)
      lj_trace_err(J, LJ_TRERR_BADTYPE);

  /* Mark operand/liveness closure and exit-escaping header PHIs. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (!bmark[i]) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t uses[9], nu, u;
      if (in->op == XI_OP_RETN) {
	for (k = 0; k < in->imm; k++) {
	  uint32_t d = opargs[in->a + k];
	  xi_builder_mark_use(J, scp, d);
	}
	continue;
      }
      nu = xi_builder_insn_uses(scp, in, uses);
      for (u = 0; u < nu; u++)
	xi_builder_mark_use(J, scp, uses[u]);
    }
  }
  /* Outside exit liveness: mark outside instruction operands, then
  ** propagate backward through live outside PHIs. Dead compiler-temp exit
  ** PHIs and their loop-def args do not escape to exit code. Temporarily
  ** use tabguarded as the out-used map; clear it before tracing. */
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (bmark[i]) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t uses[9], nu, u;
      if (in->op == XI_OP_RETN) {
	for (k = 0; k < in->imm; k++) {
	  uint32_t a = opargs[in->a + k];
	  if (a >= ndefs || defblock[a] == XI_NODEF)
	    lj_trace_err(J, LJ_TRERR_BADTYPE);
	  tabguarded[a] = 1;
	}
	continue;
      }
      nu = xi_builder_insn_uses(scp, in, uses);
      for (u = 0; u < nu; u++) {
	uint32_t a = uses[u];
	if (a >= ndefs || defblock[a] == XI_NODEF)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
	tabguarded[a] = 1;
      }
    }
  }
  {
    int changed = 1;
    while (changed) {
      changed = 0;
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	if (bmark[i]) continue;
	for (j = 0; j < bl->nphis; j++) {
	  const XIPhi *p = &phis[bl->first_phi + j];
	  if (!tabguarded[p->def]) continue;
	  for (k = 0; k < p->nargs; k++) {
	    uint32_t a = phiargs[p->arg_first + k];
	    if (a >= ndefs || defblock[a] == XI_NODEF)
	      lj_trace_err(J, LJ_TRERR_BADTYPE);
	    if (!tabguarded[a]) { tabguarded[a] = 1; changed = 1; }
	  }
	}
      }
    }
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (bmark[i]) continue;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (!tabguarded[p->def]) continue;
      for (k = 0; k < p->nargs; k++) {
	uint32_t a = phiargs[p->arg_first + k];
	if (a >= ndefs || defblock[a] == XI_NODEF)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
	if (bmark[defblock[a]]) {
	  if (defblock[a] == header && defphi[a]) defexituse[a] = 1;
	  else lj_trace_err(J, LJ_TRERR_BADTYPE);
	}
      }
    }
  }
  for (i = 0; i < n; i++) {
    const XIBlock *bl = &blocks[i];
    if (bmark[i]) continue;
    for (j = 0; j < bl->ninsns; j++) {
      const XIInsn *in = &insns[bl->first_insn + j];
      uint32_t uses[9], nu, u;
      if (in->op == XI_OP_RETN) {
	for (k = 0; k < in->imm; k++) {
	  uint32_t a = opargs[in->a + k];
	  if (bmark[defblock[a]]) {
	    if (defblock[a] == header && defphi[a]) defexituse[a] = 1;
	    else lj_trace_err(J, LJ_TRERR_BADTYPE);
	  }
	}
	continue;
      }
      nu = xi_builder_insn_uses(scp, in, uses);
      for (u = 0; u < nu; u++) {
	uint32_t a = uses[u];
	if (bmark[defblock[a]]) {
	  if (defblock[a] == header && defphi[a]) defexituse[a] = 1;
	  else lj_trace_err(J, LJ_TRERR_BADTYPE);
	}
      }
    }
  }
  memset(tabguarded, 0, ndefs);
  {
    int changed = 1;
    while (changed) {
      changed = 0;
      for (i = 0; i < n; i++) {
	const XIBlock *bl = &blocks[i];
	if (!bmark[i]) continue;
	for (j = 0; j < bl->nphis; j++) {
	  const XIPhi *p = &phis[bl->first_phi + j];
	  uint32_t d = p->def, kk;
	  if (!defused[d] && i == header && defexituse[d]) {
	    defused[d] = 1; changed = 1;
	  }
	  if (defused[d]) {
	    for (kk = 0; kk < p->nargs; kk++) {
	      uint32_t a = phiargs[p->arg_first + kk];
	      if (!defused[a]) { defused[a] = 1; changed = 1; }
	    }
	  }
	}
      }
    }
  }

  J->maxslot = framesize;
  J->pc = bc + entry_pc;
  /* Snapshot #0: empty slot map at loop body entry. */
  lj_snap_add(J);
#ifdef LUAJIT_ENABLE_CHECKHOOK
  /* Pre-body volatile hookmask guard bound to snapshot #0. */
  lj_record_emit_checkhook_guard(J);
#endif

  /* Initial values of live header and body-entry PHIs from stack slots. */
#define XI_LOAD_INIT_PHIS(blk_) do { \
    const XIBlock *ipb__ = &blocks[(blk_)]; \
    for (j = 0; j < ipb__->nphis; j++) { \
      const XIPhi *p__ = &phis[ipb__->first_phi + j]; \
      uint32_t d__ = p__->def; \
      uint8_t dk__; \
      TRef tr__; \
      if (!defused[d__]) continue; \
      if (p__->slot >= framesize) lj_trace_err(J, LJ_TRERR_BADTYPE); \
      dk__ = defkind[d__]; \
      if (dk__ != XI_DK_NUM && dk__ != XI_DK_BOOL) \
	lj_trace_err(J, LJ_TRERR_BADTYPE); \
      tr__ = xi_load_slot(J, scp, p__->slot, dk__); \
      trefs[d__] = tr__; \
      rawtrefs[d__] = tr__; \
      xi_cv_tv(&cv[d__], &J->L->base[p__->slot]); \
      J->base[p__->slot] = tr__; \
    } \
  } while (0)
  XI_LOAD_INIT_PHIS(header);
  if (entry != header) XI_LOAD_INIT_PHIS(entry);
#undef XI_LOAD_INIT_PHIS

  /* Preload all outside defs referenced by loop instructions/PHIs. */
  for (i = 0; i < ndefs; i++) {
    uint8_t dk;
    TRef tr, raw;
    if (!defused[i] || bmark[defblock[i]] || trefs[i]) continue;
    dk = defkind[i];
    if (defconst[i] != XI_NODEF) {
      const XIConst *k = &consts[defconst[i]];
      if (dk == XI_DK_NUM && k->tag == XI_C_NUM) {
	tr = lj_ir_knum(J, k->num); raw = tr;
      } else if (dk == XI_DK_BOOL &&
		 (k->tag == XI_C_NIL || k->tag == XI_C_FALSE ||
		  k->tag == XI_C_TRUE)) {
	if (k->tag == XI_C_NIL) tr = TREF_NIL;
	else if (k->tag == XI_C_FALSE) tr = TREF_FALSE;
	else tr = TREF_TRUE;
	raw = tr;
      } else {
	lj_trace_err(J, LJ_TRERR_BADTYPE);
	return 0;
      }
      xi_cv_const(&cv[i], k);
    } else {
      const XIDefSlot *ds = &defslots[i];
      if (ds->slot == XI_NOSLOT || ds->nslots != 1 ||
	  ds->slot >= framesize)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      if (dk == XI_DK_NUM || dk == XI_DK_BOOL ||
	  dk == XI_DK_SCALAR || dk == XI_DK_TAB) {
	tr = xi_load_slot(J, scp, ds->slot, dk);
	raw = tr;
	xi_cv_tv(&cv[i], &J->L->base[ds->slot]);
      } else {
	lj_trace_err(J, LJ_TRERR_BADTYPE);
	return 0;
      }
    }
    trefs[i] = tr;
    rawtrefs[i] = raw;
  }

  /* Trace one path through the acyclic body from entry to latch. */
  {
    uint32_t cur = entry, prev = XI_NODEF, steps = 0;
    while (cur != latch) {
      const XIBlock *bl = &blocks[cur];
      const XIInsn *last;
      uint32_t next;
      if (++steps > n + 4)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      if (prev != XI_NODEF)
	xi_resolve_phis(J, scp, cur, prev);
      last = &insns[bl->first_insn + bl->ninsns - 1];
      xi_emit_block_data(J, scp, cur);
      if (last->op == XI_OP_BR) {
	next = bl->succ[0];
	if (next >= n || !bbody[next] || !breachL[next])
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
      } else if (last->op == XI_OP_BRTRUE || last->op == XI_OP_BRFALSE) {
	const XIInsn *previns = NULL;
	int paired = 0;
	if (bl->ninsns >= 2) {
	  previns = &insns[bl->first_insn + bl->ninsns - 2];
	  if (previns->op >= XI_OP_EQ && previns->op <= XI_OP_GE)
	    paired = 1;
	}
	if (paired) {
	  int known = 0, known_true = 0, feas0, feas1, chosen_true;
	  uint32_t untaken;
	  feas0 = (bl->succ[0] < n && bbody[bl->succ[0]] &&
		   breachL[bl->succ[0]]);
	  feas1 = (bl->succ[1] < n && bbody[bl->succ[1]] &&
		   breachL[bl->succ[1]]);
	  if (!feas0 && !feas1)
	    lj_trace_err(J, LJ_TRERR_BADTYPE);
	  known = xi_cmp_known(scp, previns, &known_true);
	  if (known && ((known_true && feas0) || (!known_true && feas1))) {
	    chosen_true = known_true;
	  } else if (feas0) {
	    chosen_true = 1;
	  } else {
	    chosen_true = 0;
	  }
	  next = chosen_true ? bl->succ[0] : bl->succ[1];
	  if (next >= n || !bbody[next] || !breachL[next])
	    lj_trace_err(J, LJ_TRERR_BADTYPE);
	  untaken = chosen_true ? bl->succ[1] : bl->succ[0];
	  xi_emit_compare_guard(J, scp, previns, chosen_true,
				xi_block_pc(scp, untaken));
	} else {
	  TRef ta = xi_get_tref(J, scp, last->a);
	  int truthy = tref_istruecond(ta) != 0;
	  if (last->op == XI_OP_BRTRUE)
	    next = truthy ? bl->succ[0] : bl->succ[1];
	  else
	    next = truthy ? bl->succ[1] : bl->succ[0];
	  if (next >= n || !bbody[next] || !breachL[next])
	    lj_trace_err(J, LJ_TRERR_BADTYPE);
	}
      } else {
	lj_trace_err(J, LJ_TRERR_BADTYPE);
	next = 0;
      }
      prev = cur;
      cur = next;
    }
    /* Latch block data + latch->header edge PHI resolution. */
    if (prev != XI_NODEF)
      xi_resolve_phis(J, scp, latch, prev);
    {
      const XIBlock *lb = &blocks[latch];
      const XIInsn *last = &insns[lb->first_insn + lb->ninsns - 1];
      if (last->op != XI_OP_BR || lb->nsucc != 1 ||
	  lb->succ[0] != header)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
    }
    xi_emit_block_data(J, scp, latch);
    xi_resolve_phis(J, scp, header, latch);
  }

  /* Pending store forwarding is scoped to the traced body path; the header
  ** condition path closes the loop backedge and cannot observe an aliasing
  ** loop-carried loaded value under the accepted read contract. */
  scp->npending = 0;
  /* Trace the header condition DAG path back to body entry. */
  {
    uint32_t cur = header, prev = XI_NODEF, steps = 0;
    for (;;) {
      const XIBlock *bl = &blocks[cur];
      const XIInsn *last;
      uint32_t next;
      int to_entry = 0;
      if (++steps > n + 4)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      if (prev != XI_NODEF)
	xi_resolve_phis(J, scp, cur, prev);
      last = &insns[bl->first_insn + bl->ninsns - 1];
      xi_emit_block_data(J, scp, cur);
      if (last->op == XI_OP_BR) {
	next = bl->succ[0];
	if (next == entry) {
	  to_entry = 1;
	} else if (next >= n || !bcond[next] || !bcanE[next]) {
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
	}
      } else if (last->op == XI_OP_BRTRUE || last->op == XI_OP_BRFALSE) {
	const XIInsn *previns = NULL;
	int paired = 0;
	if (bl->ninsns >= 2) {
	  previns = &insns[bl->first_insn + bl->ninsns - 2];
	  if (previns->op >= XI_OP_EQ && previns->op <= XI_OP_GE)
	    paired = 1;
	}
	if (paired) {
	  int known = 0, known_true = 0, feas0, feas1, chosen_true;
	  uint32_t untaken;
	  feas0 = (bl->succ[0] == entry ||
		   (bl->succ[0] < n && bcond[bl->succ[0]] &&
		    bcanE[bl->succ[0]]));
	  feas1 = (bl->succ[1] == entry ||
		   (bl->succ[1] < n && bcond[bl->succ[1]] &&
		    bcanE[bl->succ[1]]));
	  if (!feas0 && !feas1)
	    lj_trace_err(J, LJ_TRERR_BADTYPE);
	  known = xi_cmp_known(scp, previns, &known_true);
	  if (known && ((known_true && feas0) || (!known_true && feas1))) {
	    chosen_true = known_true;
	  } else if (feas0) {
	    chosen_true = 1;
	  } else {
	    chosen_true = 0;
	  }
	  next = chosen_true ? bl->succ[0] : bl->succ[1];
	  if (next != entry &&
	      (next >= n || !bcond[next] || !bcanE[next]))
	    lj_trace_err(J, LJ_TRERR_BADTYPE);
	  untaken = chosen_true ? bl->succ[1] : bl->succ[0];
	  xi_emit_compare_guard(J, scp, previns, chosen_true,
				xi_block_pc(scp, untaken));
	  if (next == entry) to_entry = 1;
	} else {
	  TRef ta = xi_get_tref(J, scp, last->a);
	  int truthy = tref_istruecond(ta) != 0;
	  if (last->op == XI_OP_BRTRUE)
	    next = truthy ? bl->succ[0] : bl->succ[1];
	  else
	    next = truthy ? bl->succ[1] : bl->succ[0];
	  if (next == entry) {
	    to_entry = 1;
	  } else if (next >= n || !bcond[next] || !bcanE[next]) {
	    lj_trace_err(J, LJ_TRERR_BADTYPE);
	  }
	}
      } else {
	lj_trace_err(J, LJ_TRERR_BADTYPE);
	next = 0;
      }
      if (to_entry) {
	xi_resolve_phis(J, scp, entry, cur);
	break;
      }
      prev = cur;
      cur = next;
    }
  }

  /* Release the recording-only concrete shadow, then emit the loop snapshot
  ** at entry_pc and standard stop. */
  xi_shadow_release(J, scp);
  J->pc = bc + entry_pc;
  lj_record_stop(J, LJ_TRLINK_LOOP, J->cur.traceno);
  xi_jit_free_scratch(J);
  return 1;
}

#else  /* !LJ_HASJIT */

void lj_xi_callframe_entry_guard(lua_State *L, TValue *base)
{
  UNUSED(L);
  UNUSED(base);
}
void lj_xi_jit_trace_stopped(struct jit_State *J) { UNUSED(J); }
void lj_xi_jit_trace_aborted(struct jit_State *J) { UNUSED(J); }
int lj_xi_jit_side_blocked(struct jit_State *J) { UNUSED(J); return 0; }
int lj_xi_jit_root_blocked(struct jit_State *J) { UNUSED(J); return 0; }
int lj_xi_jit_record_loop(struct jit_State *J) { UNUSED(J); return 0; }

#endif

#undef xi_emitir
#undef xi_emitir_raw
