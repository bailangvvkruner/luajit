/*
** XI-SSA runtime, Lua API and statistics (M2 subset, M7 numeric-string
** arithmetic coercion via official lj_strscan_num/lj_vm_foldarith).
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Executes immutable XI IR over real Lua TValue stack slots. The wrapper
** never re-enters the bytecode interpreter on its XI path: unsupported
** argument types fall back to the original Lua function before any XI
** effect; mid-run guards fall back safely because XI can only mutate
** tables allocated by the same call. Nested strict XI calls run the callee
** IR in strict mode (no original fallback inside the nested execution) and
** abort the whole outer XI call on any guard/non-wrapper/depth failure so
** the outer wrapper restarts the original caller once, side-effect-free.
*/

#define lj_xi_c
#define LUA_CORE

#include <stdio.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#include "lj_obj.h"
#include "lj_gc.h"
#include "lj_err.h"
#include "lj_func.h"
#include "lj_state.h"
#include "lj_lib.h"
#include "lj_ir.h"
#include "lj_vm.h"
#include "lj_frame.h"
#include "lj_dispatch.h"
#include "lj_tab.h"
#include "lj_str.h"
#include "lj_strscan.h"
#include "lj_meta.h"
#include "lj_buf.h"
#include "lj_strfmt.h"
#include "lj_xi.h"
#if LJ_HASJIT
#include "lj_trace.h"
#endif

/* Shared M8 pure-helper predicate/lifecycle (defined in lj_xi_lower.c). */
int lj_xi_helper_check(GCfunc *fn, const LXIR **out);
int lj_xi_helper_prepare(lua_State *L, GCfunc *fn, const LXIR **out);
int lj_xi_m8_helper_lookup(lua_State *L, GCfunc *orig, const LXIR *xi,
			   int attach, const LXIR **out);

/* -- Statistics ---------------------------------------------------------- */

typedef struct XIStats {
  uint64_t compiled;
  uint64_t rejected;
  uint64_t fallbacks;
  uint64_t executed;
  uint64_t xi_insns;
  uint64_t reused;
  uint64_t midfallbacks;
  uint64_t deopts;
} XIStats;

static XIStats xi_stats;

/* M11 whole-function entry metadata registry (runtime-only, keyed by proto).
** Never serialized or reconstructed from a blob; lj_xi_free removes entries
** on prototype destruction. */
typedef struct XIM11Stats {
  uint64_t compiled;
  uint64_t rejected;
  uint64_t executed;
  uint64_t deopts;
  uint64_t guard_failures;
  uint64_t replays;
  uint64_t declined;
  uint64_t insns;
  uint64_t effects;
  uint64_t ret_resumes;
  uint64_t precommit_deopts;
  uint64_t postcommit_deopts;
} XIM11Stats;

typedef struct XIM11Entry {
  GCproto *pt;
  LXIR *xi;
  XIM11Meta *meta;
  uint8_t mode;			/* 0 = M11-S1, 1 = M11-S2 */
  struct XIM11Entry *next;
} XIM11Entry;

static XIM11Stats xi_m11_stats;
static XIM11Stats xi_m11s2_stats;
static XIM11Entry *xi_m11_entries;

typedef struct XIM12Stats {
  uint64_t compiled;
  uint64_t rejected;
  uint64_t executed;
  uint64_t deopts;
  uint64_t guard_failures;
  uint64_t replays;
  uint64_t declined;
  uint64_t postcommit_deopts;
  uint64_t alloc_commits;
  uint64_t store_commits;
  uint64_t insns;
  uint64_t effects;
  uint64_t ret_resumes;
  uint64_t precommit_deopts;
} XIM12Stats;

typedef struct XIM12Entry {
  GCproto *pt;
  LXIR *xi;
  XIM12Meta *meta;
  struct XIM12Entry *next;
} XIM12Entry;

static XIM12Stats xi_m12_stats;
static XIM12Entry *xi_m12_entries;

/* M12-S2 v6 runtime-only whole-function entry registry/stats. Distinct from
** all M11/M12-S1 markers; metadata/markers are never serialized. */
typedef struct XIM12S2Stats {
  uint64_t compiled;
  uint64_t rejected;
  uint64_t executed;
  uint64_t deopts;
  uint64_t guard_failures;
  uint64_t replays;
  uint64_t declined;
  uint64_t postcommit_deopts;
  uint64_t cat_commits;
  uint64_t len_commits;
  uint64_t insns;
  uint64_t effects;
  uint64_t ret_resumes;
  uint64_t precommit_deopts;
} XIM12S2Stats;

typedef struct XIM12S2Entry {
  GCproto *pt;
  LXIR *xi;
  XIM12S2Meta *meta;
  struct XIM12S2Entry *next;
} XIM12S2Entry;

static XIM12S2Stats xi_m12s2_stats;
static XIM12S2Entry *xi_m12s2_entries;

/* M13-S1 v7 runtime-only exact-PC prefix entry registry and canonical
** 13-entry counter keyset (7 core + 6 handoff classes). Never serialized. */
typedef struct XIM13S1Stats {
  uint64_t compiled;
  uint64_t rejected;
  uint64_t executed;
  uint64_t deopts;
  uint64_t guard_failures;
  uint64_t replays;
  uint64_t declined;
  uint64_t call_boundaries;
  uint64_t tailcall_boundaries;
  uint64_t vararg_boundaries;
  uint64_t upvalue_write_boundaries;
  uint64_t return_boundaries;
  uint64_t other_boundaries;
} XIM13S1Stats;

typedef struct XIM13S1Entry {
  GCproto *pt;
  LXIR *xi;
  XIM13S1Meta *meta;
  struct XIM13S1Entry *next;
} XIM13S1Entry;

static XIM13S1Stats xi_m13s1_stats;
static XIM13S1Entry *xi_m13s1_entries;

/* M11 raw-store guards: stores are restricted to numeric keys and primitive
** numeric values, so they never require GC barriers, allocation, resize, or
** invoke metamethod/coercion paths.
*/
static LJ_AINLINE int xi_m11_numkey_ok(cTValue *o)
{
  if (tvisint(o)) return 1;
  if (tvisnum(o)) return !tvisnan(o);
  return 0;
}

static LJ_AINLINE int xi_m11_numval_ok(cTValue *o)
{
  return tvisnumber(o);
}

/* M11-S2 raw-store value guard: numeric/boolean/nil scalars only, so stores
** never require a GC write barrier or GC-object value lifetime tracking.
*/
static LJ_AINLINE int xi_m11s2_scalarval_ok(cTValue *o)
{
  return tvisnumber(o) || tvisbool(o) || tvisnil(o);
}

static LJ_AINLINE int xi_m11s2_str_idx_ok(GCproto *pt, uint32_t idx)
{
  if (!pt || idx >= (uint32_t)pt->sizekgc) return 0;
  return xi_kgc(pt, idx)->gch.gct == ~LJ_TSTR;
}

static LJ_AINLINE int xi_m12s1_str_idx_ok(GCproto *pt, uint32_t idx)
{
  if (!pt || idx >= (uint32_t)pt->sizekgc) return 0;
  return xi_kgc(pt, idx)->gch.gct == ~LJ_TSTR;
}

static LJ_AINLINE int xi_m12s1_tab_idx_ok(GCproto *pt, uint32_t idx)
{
  if (!pt || idx >= (uint32_t)pt->sizekgc) return 0;
  return xi_kgc(pt, idx)->gch.gct == ~LJ_TTAB;
}

/* M12-S1 raw-store value guard: nil/boolean/number/string/table only.
** Function/userdata/thread/cdata/lightuserdata fail closed pre-effect.
*/
static LJ_AINLINE int xi_m12s1_storeval_ok(cTValue *o)
{
  return tvisnil(o) || tvisbool(o) || tvisnumber(o) ||
	 tvisstr(o) || tvistab(o);
}

static XIM11Entry *xi_m11_find(GCproto *pt, const LXIR *xi, int mode);
static void xi_m11_registry_remove(global_State *g, GCproto *pt);
static void xi_m11_clear_entry(global_State *g, GCproto *pt, LXIR *xi);
static int xi_m11_attach_meta(lua_State *L, GCproto *pt, LXIR *xi,
			      char *err, size_t errsz);
static int xi_m11_attach_meta_s2(lua_State *L, GCproto *pt, LXIR *xi,
				 char *err, size_t errsz);
static int xi_m11s2_entry_run(lua_State *L, TValue *base, GCfunc *fn,
			      GCproto *pt, LXIR *xi);
static XIM12Entry *xi_m12_find(GCproto *pt, const LXIR *xi);
static void xi_m12_registry_remove(global_State *g, GCproto *pt);
static int xi_m12_attach_meta(lua_State *L, GCproto *pt, LXIR *xi,
			      char *err, size_t errsz);
static int xi_m12s1_entry_run(lua_State *L, TValue *base, GCfunc *fn,
			      GCproto *pt, LXIR *xi);
static XIM12S2Entry *xi_m12s2_find(GCproto *pt, const LXIR *xi);
static void xi_m12s2_registry_remove(global_State *g, GCproto *pt);
static int xi_m12s2_entry_run(lua_State *L, TValue *base, GCfunc *fn,
			      GCproto *pt, LXIR *xi);
static XIM13S1Entry *xi_m13s1_find(GCproto *pt, const LXIR *xi);
static void xi_m13s1_registry_remove(global_State *g, GCproto *pt);
static int xi_m13s1_attach_meta(lua_State *L, GCproto *pt, LXIR *xi,
				char *err, size_t errsz);
static int xi_m13s1_entry_run(lua_State *L, TValue *base, GCfunc *fn,
			      GCproto *pt, LXIR *xi);

/* -- Numeric / boolean / primitive helpers ------------------------------- */

static LJ_AINLINE lua_Number xi_tonum(cTValue *o)
{
  if (LJ_UNLIKELY(tvisint(o)))
    return (lua_Number)intV(o);
  return numV(o);
}

/* Official arithmetic operand coercion matching lj_meta.c str2num():
** numbers convert directly, strings only via official lj_strscan_num().
** Returns 0 for unsupported/nonnumeric operands (existing whole-call fallback).
*/
static LJ_AINLINE int xi_arith_num(cTValue *o, TValue *tmp, lua_Number *out,
				   int allowstr)
{
  if (tvisnum(o)) {
    *out = numV(o);
    return 1;
  } else if (tvisint(o)) {
    *out = (lua_Number)intV(o);
    return 1;
  } else if (allowstr && tvisstr(o) && lj_strscan_num(strV(o), tmp)) {
    *out = numberVnum(tmp);
    return 1;
  }
  return 0;
}

#if LJ_DUALNUM
/* Floor-modulo matching the dual-number integer VM handler. */
static LJ_AINLINE int32_t xi_modi32(int32_t a, int32_t b)
{
  uint32_t ua, ub, y;
  ua = a < 0 ? ~(uint32_t)a + 1u : (uint32_t)a;
  ub = b < 0 ? ~(uint32_t)b + 1u : (uint32_t)b;
  y = ua % ub;
  if (y != 0 && (a ^ b) < 0) y = y - ub;
  if (((int32_t)y ^ b) < 0) y = ~y + 1u;
  return (int32_t)y;
}
#endif

static LJ_AINLINE int xi_truthy(cTValue *o)
{
  return !tvisnil(o) && !tvisfalse(o);
}

/* Raw primitive equality support. Returns 0 to request fallback. */
static int xi_equal_dyn(cTValue *a, cTValue *b, int *res)
{
  if ((tvisnil(a) || tvisbool(a) || tvisnumber(a) || tvisstr(a)) &&
      (tvisnil(b) || tvisbool(b) || tvisnumber(b) || tvisstr(b))) {
    if (tvisnumber(a) && tvisnumber(b)) {
      *res = (xi_tonum(a) == xi_tonum(b));
    } else if (tvisnil(a) || tvisnil(b)) {
      *res = (tvisnil(a) && tvisnil(b));
    } else if (tvisbool(a)) {
      *res = (tvisbool(b) && boolV(a) == boolV(b));
    } else if (tvisstr(a)) {
      *res = (tvisstr(b) && lj_str_cmp(strV(a), strV(b)) == 0);
    } else {
      *res = 0;  /* Different primitive types are never equal. */
    }
    return 1;
  }
  return 0;
}

/* Keys accepted by raw TGETV/TSETV guards. Unsupported keys fall back. */
static LJ_AINLINE int xi_key_ok(cTValue *o)
{
  if (tvisstr(o) || tvisbool(o) || tvisint(o))
    return 1;
  if (tvisnum(o))
    return !tvisnan(o);
  return 0;
}

static int xi_set_const(lua_State *L, TValue *o, const XIConst *k,
			GCproto *pt)
{
  switch (k->tag) {
  case XI_C_NIL: setnilV(o); return 1;
  case XI_C_FALSE: setboolV(o, 0); return 1;
  case XI_C_TRUE: setboolV(o, 1); return 1;
  case XI_C_NUM:
#if LJ_DUALNUM
    {
      TValue tv;
      int64_t i64;
      int32_t iv;
      setnumV(&tv, k->num);
      /* The dual-number parser/proto normalizes every integral int32 numeric
      ** constant to an integer TValue (and -0 is never a constant). Preserve
      ** that subtype in XI so mixed integer/constant arithmetic and sign of
      ** zero match the VM instead of promoting constants to doubles.
      */
      if (lj_num2int_check(k->num, i64, iv) && !tvismzero(&tv))
	setintV(o, iv);
      else
	setnumV(o, k->num);
      return 1;
    }
#else
    setnumV(o, k->num); return 1;
#endif
  case XI_C_STR: {
    GCobj *g;
    if (!pt || k->idx >= pt->sizekgc) return 0;
    g = xi_kgc(pt, k->idx);
    if (g->gch.gct != ~LJ_TSTR) return 0;
    setstrV(L, o, gco2str(g));
    return 1;
    }
  default:
    return 0;
  }
}

/* -- Bytecode-free XI execution ------------------------------------------ */

#define XI_EXEC_ENTRY_FALLBACK	(-2)
#define XI_EXEC_FALLBACK	(-1)
#define XI_MAX_CALL_DEPTH	64

static int xi_call(lua_State *L);

/* Identify an XI wrapper C closure robustly: C function pointer must be
** xi_call, it must carry exactly one upvalue, and that upvalue must be the
** original Lua closure whose prototype owns the XI sidecar.
*/
static int xi_wrapper_info(cTValue *tv, GCfunc **orig_out, GCproto **pt_out,
			   const LXIR **xi_out)
{
  GCfunc *fn;
  GCfunc *orig;
  GCproto *pt;
  const LXIR *xi;
  if (!tvisfunc(tv)) return 0;
  fn = funcV(tv);
  if (!iscfunc(fn) || fn->c.f != xi_call || fn->c.nupvalues != 1)
    return 0;
  if (!tvisfunc(&fn->c.upvalue[0]) ||
      !isluafunc(funcV(&fn->c.upvalue[0])))
    return 0;
  orig = funcV(&fn->c.upvalue[0]);
  pt = funcproto(orig);
  xi = proto_xi(pt);
  if (!xi) return 0;
  *orig_out = orig;
  *pt_out = pt;
  *xi_out = xi;
  return 1;
}

/* M8 helper-sidecar discovery/qualification from the live outer closure.
** Returns -1 when the outer LXIR has no call/upvalue shape (not an M8
** outer), 0 when a call shape is present but not qualified, and 1 when the
** live upvalue is a closure satisfying the shared pure-helper predicate.
** With attach != 0, compile/preload APIs may attach/reuse the helper
** proto->xi sidecar using the existing compiler/verifier/GC lifetime. */
int lj_xi_m8_helper_lookup(lua_State *L, GCfunc *orig, const LXIR *xi,
			   int attach, const LXIR **out)
{
  const XIInsn *insns;
  uint32_t i, uget_imm = 0, uget_def = XI_NODEF;
  uint32_t nu = 0, nc = 0, call_nargs = 0, call_def = XI_NODEF, call_callee = 0;
  int have_call = 0, have_uget = 0;
  GCupval *uvp;
  cTValue *tv;
  GCfunc *hfn;
  const LXIR *hxi;
  if (out) *out = NULL;
  if (!xi || xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      xi->size < sizeof(LXIR))
    return 0;
  insns = xi_insns(xi);
  if (!insns) return 0;
  for (i = 0; i < xi->ninsns; i++) {
    const XIInsn *in = &insns[i];
    if (in->op == XI_OP_GETUPVAL) {
      have_uget = 1; nu++;
      uget_imm = in->imm;
      uget_def = in->def;
    } else if (in->op == XI_OP_CALL) {
      have_call = 1; nc++;
      call_nargs = in->imm;
      call_def = in->def;
      call_callee = in->a;
    }
  }
  /* Legacy M1/M2/preload shapes with only an upvalue read or only a call
  ** (for example read-only upvalues or strict nested calls) remain accepted
  ** by preload/compile; M8 only classifies shapes containing both a GETUPVAL
  ** and a CALL as helper-call candidates. */
  if (!have_call || !have_uget) return -1;
  if (nu != 1 || nc != 1 || uget_def == XI_NODEF || call_def == XI_NODEF ||
      call_callee != uget_def || call_nargs < 1 || call_nargs > 8 ||
      !(xi->flags & XI_F_JIT_ELIGIBLE) || !orig || !isluafunc(orig))
    return 0;
  if (uget_imm >= (uint32_t)funcproto(orig)->sizeuv ||
      uget_imm >= (uint32_t)orig->l.nupvalues)
    return 0;
  if (gcref(orig->l.uvptr[uget_imm]) == NULL) return 0;
  uvp = gco2uv(gcref(orig->l.uvptr[uget_imm]));
  tv = uvval(uvp);
  if (!tvisfunc(tv) || !isluafunc(funcV(tv))) return 0;
  hfn = funcV(tv);
  if ((uint32_t)funcproto(hfn)->numparams != call_nargs) return 0;
  if (attach) {
    if (!L || !lj_xi_helper_prepare(L, hfn, &hxi)) return 0;
#if LJ_HASJIT
    /* Default-JIT root traces may already exist for a hot helper executed by
    ** a caller/oracle. Flush them on sidecar attach and reclaim the detached
    ** trace slot with official GC so the M8 candidate owns a single
    ** loop-linked XI trace and no unrelated helper root trace. */
    if (funcproto(hfn)->trace) {
      lj_trace_flushproto(G(L), funcproto(hfn));
      lj_gc_fullgc(L);
    }
#endif
  } else {
    if (!lj_xi_helper_check(hfn, &hxi)) return 0;
  }
  if (!hxi || hxi->numparams != call_nargs) return 0;
  if (out) *out = hxi;
  return 1;
}

static int xi_entry_ok(GCproto *pt, const LXIR *xi, TValue *args, int nargs)
{
  const uint8_t *preq = xi_paramreq(xi);
  uint32_t i;
  if (!pt || !xi) return 0;
  if (xi->numparams != (uint32_t)pt->numparams ||
      xi->framesize != (uint32_t)pt->framesize)
    return 0;
  for (i = 0; i < xi->numparams; i++) {
    uint8_t r = preq[i];
    if (r & XI_PREQ_NUM) {
      if ((int)i >= nargs || !tvisnumber(&args[i]))
	return 0;
    }
    if (r & XI_PREQ_TAB) {
      if ((int)i >= nargs || !tvistab(&args[i]) ||
	  tabref(tabV(&args[i])->metatable) != NULL)
	return 0;
    }
  }
  return 1;
}

/* M2 entry safety classification. A non-JIT-eligible sidecar may execute
** legacy M0-M2 scalar/local-table shapes, but it must never mutate a table
** visible outside the XI call before a possible whole-call fallback. Parameter
** table stores and call-bearing effectful shapes are therefore rejected
** before any XI instruction (entry fallback to original bytecode once).
** JIT-eligible M6/M7/M8 shapes have their own eligibility/transient-flag
** guards; parameter-store shapes are already rejected by the flag check in
** xi_exec. This static scan is allocation-free and only runs for flags==0.
*/
static int xi_m2_def_maybe_param_table(const LXIR *xi, uint32_t def,
				       uint32_t *path, uint32_t npath)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIPhi *phis = xi_phis(xi);
  const uint32_t *phiargs = xi_phiargs(xi);
  const uint8_t *preq = xi_paramreq(xi);
  uint32_t i, j;
  if (npath >= 64) return 1;
  for (i = 0; i < npath; i++)
    if (path[i] == def) return 0;
  path[npath] = def;
  npath++;
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t k, first, end;
    if ((uint64_t)bl->first_insn + bl->ninsns > xi->ninsns) return 1;
    first = bl->first_insn;
    end = first + bl->ninsns;
    for (k = first; k < end; k++) {
      const XIInsn *in = &insns[k];
      if (in->def != def) continue;
      if (in->op == XI_OP_PARAM) {
	if (in->imm >= xi->numparams) return 1;
	return (preq[in->imm] & XI_PREQ_TAB) != 0;
      }
      if (in->op == XI_OP_MOV)
	return xi_m2_def_maybe_param_table(xi, in->a, path, npath);
      if (in->op == XI_OP_TNEW || in->op == XI_OP_TDUP)
	return 0;
      return 1;
    }
  }
  if ((uint64_t)xi->nphis > 0 &&
      (xi->nphis > LXIR_MAX_PHIS || xi->nphiargs > LXIR_MAX_PHIARGS))
    return 1;
  for (i = 0; i < xi->nphis; i++) {
    const XIPhi *p = &phis[i];
    if (p->def != def) continue;
    if (p->arg_first > xi->nphiargs ||
	(uint64_t)p->arg_first + p->nargs > xi->nphiargs)
      return 1;
    for (j = 0; j < p->nargs; j++) {
      uint32_t a = phiargs[p->arg_first + j];
      if (xi_m2_def_maybe_param_table(xi, a, path, npath)) return 1;
    }
    return 0;
  }
  return 1;  /* Unknown def: stay conservative. */
}

static int xi_m2_has_param_table_store(const LXIR *xi)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  uint32_t path[64];
  uint32_t i;
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t j, first, end;
    if ((uint64_t)bl->first_insn + bl->ninsns > xi->ninsns) return 1;
    first = bl->first_insn;
    end = first + bl->ninsns;
    for (j = first; j < end; j++) {
      const XIInsn *in = &insns[j];
      if (in->op != XI_OP_TSETV && in->op != XI_OP_TSETS &&
	  in->op != XI_OP_TSETB)
	continue;
      if (xi_m2_def_maybe_param_table(xi, in->a, path, 0))
	return 1;
    }
  }
  return 0;
}

static int xi_m2_call_effect_unsafe(const LXIR *xi)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIConst *consts = xi_consts(xi);
  uint32_t i;
  int have_call = 0, have_uget = 0, have_effect = 0;
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t j, first, end;
    if ((uint64_t)bl->first_insn + bl->ninsns > xi->ninsns) return 1;
    first = bl->first_insn;
    end = first + bl->ninsns;
    for (j = first; j < end; j++) {
      const XIInsn *in = &insns[j];
      switch (in->op) {
      case XI_OP_CALL:
	have_call = 1;
	break;
      case XI_OP_GETUPVAL:
	have_uget = 1;
	break;
      case XI_OP_TNEW: case XI_OP_TDUP:
      case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
      case XI_OP_TSETV: case XI_OP_TSETS: case XI_OP_TSETB:
	have_effect = 1;
	break;
      case XI_OP_CONST:
	if (in->imm >= xi->nconsts ||
	    consts[in->imm].tag == XI_C_STR)
	  have_effect = 1;
	break;
      default:
	break;
      }
    }
  }
  if (!have_call || !have_effect) return 0;
  /* Helper-call bearing shapes with allocation/table/string operations are
  ** never accepted M8 shapes; legacy straight-line generic CALL+local-table
  ** shapes (no GETUPVAL callee) keep their existing safe internal replay.
  ** Loop CALL+effect shapes are rejected before any iteration effect. */
  if (have_uget) return 1;
  if (xi->nloops >= 1) return 1;
  return 0;
}

static int xi_m2_entry_safe(const LXIR *xi)
{
  if (xi->flags & XI_F_CALLFRAME) return 0;
  if (xi->flags & XI_F_JIT_ELIGIBLE) return 1;
  if (xi_m2_call_effect_unsafe(xi)) return 0;
  if (xi_m2_has_param_table_store(xi)) return 0;
  return 1;
}

/* Execute one XI frame. Args are the nargs TValue slots immediately below
** L->top. On success leaves res >= 0 results at the args base and sets
** L->top = args_base + res. On failure returns XI_EXEC_ENTRY_FALLBACK (outer
** pre-execution entry/stack failure) or XI_EXEC_FALLBACK (mid-run guard or
** strict nested abort). allow_fallback is 1 only for the outer wrapper;
** nested strict calls pass 0 and never invoke original bytecode.
*/
static int xi_exec(lua_State *L, GCfunc *orig, GCproto *pt,
		   const LXIR *xi, int nargs, int allow_fallback, int depth)
{
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs;
  const XIConst *consts;
  const uint32_t *opargs;
  uint32_t ndefs;
  TValue phitmp[256];
  TValue rettmp[256];
  TValue *vals;
  uint32_t bcur, predidx, i;
  if (!xi || !pt || !orig || nargs < 0 || !isluafunc(orig))
    return allow_fallback ? XI_EXEC_ENTRY_FALLBACK : XI_EXEC_FALLBACK;
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      (xi->flags & ~XI_F_JIT_ELIGIBLE) != 0 || xi->size < sizeof(LXIR) ||
      xi->ndefs > LXIR_MAX_DEFS)
    return allow_fallback ? XI_EXEC_ENTRY_FALLBACK : XI_EXEC_FALLBACK;
  if (!xi_m2_entry_safe(xi))
    return allow_fallback ? XI_EXEC_ENTRY_FALLBACK : XI_EXEC_FALLBACK;
  if (!xi_entry_ok(pt, xi, L->top - nargs, nargs))
    return allow_fallback ? XI_EXEC_ENTRY_FALLBACK : XI_EXEC_FALLBACK;
  {
    uint32_t need = xi->ndefs > xi->framesize ? xi->ndefs : xi->framesize;
    if (!lua_checkstack(L, (int)need + 4))
      return allow_fallback ? XI_EXEC_ENTRY_FALLBACK : XI_EXEC_FALLBACK;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  phis = xi_phis(xi);
  phiargs = xi_phiargs(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  ndefs = xi->ndefs;
  vals = L->top;
  for (i = 0; i < ndefs; i++) setnilV(&vals[i]);
  L->top = vals + ndefs;
  bcur = xi->entry;
  predidx = 0;
  for (;;) {
    const XIBlock *bl = &blocks[bcur];
    const XIInsn *in;
    uint32_t next_edge = 0;
    uint32_t j;
    if (bl->nphis) {
      if (bl->nphis > 256)
	return XI_EXEC_FALLBACK;
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	uint32_t arg = phiargs[p->arg_first + predidx];
	if (arg >= ndefs)
	  return XI_EXEC_FALLBACK;
	phitmp[j] = vals[arg];
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	vals[p->def] = phitmp[j];
      }
      xi_stats.xi_insns += bl->nphis;
    }
    in = &insns[bl->first_insn];
    for (j = 0; j < bl->ninsns; j++, in++) {
      uint32_t op = in->op;
      uint32_t def = in->def;
      xi_stats.xi_insns++;
      switch (op) {
      case XI_OP_PARAM: {
	TValue *args = vals - nargs;
	if (in->imm < (uint32_t)nargs)
	  copyTV(L, &vals[def], &args[in->imm]);
	else
	  setnilV(&vals[def]);
	break;
	}
      case XI_OP_CONST:
	if (!xi_set_const(L, &vals[def], &consts[in->imm], pt))
	  return XI_EXEC_FALLBACK;
	break;
      case XI_OP_MOV:
	copyTV(L, &vals[def], &vals[in->a]);
	break;
      case XI_OP_GETUPVAL: {
	GCupval *uvp;
	if (in->imm >= (uint32_t)pt->sizeuv ||
	    in->imm >= (uint32_t)orig->l.nupvalues)
	  return XI_EXEC_FALLBACK;
	if (gcref(orig->l.uvptr[in->imm]) == NULL)
	  return XI_EXEC_FALLBACK;
	uvp = gco2uv(gcref(orig->l.uvptr[in->imm]));
	copyTV(L, &vals[def], uvval(uvp));
	break;
	}
      case XI_OP_CALL: {
	GCfunc *corig;
	GCproto *cpt;
	const LXIR *cxi;
	uint32_t callee_def = in->a;
	uint32_t nargs_c = in->imm;
	uint32_t arg_first = in->b;
	uint32_t k;
	int nres;
	ptrdiff_t call_end_off;
	TValue *call_end;
	if (callee_def >= ndefs || nargs_c > xi->framesize ||
	    arg_first > xi->nopargs ||
	    (uint64_t)arg_first + nargs_c > xi->nopargs)
	  return XI_EXEC_FALLBACK;
	for (k = 0; k < nargs_c; k++) {
	  if (opargs[arg_first + k] >= ndefs)
	    return XI_EXEC_FALLBACK;
	}
	if (!xi_wrapper_info(&vals[callee_def], &corig, &cpt, &cxi)) {
	  /* M8 pure-helper strict XI execution. The accepted outer shape is
	  ** effect-free and verified at compile/preload; the live callee/upvalue
	  ** must satisfy the shared pure predicate and exact numeric arity.
	  ** No VM/lua_call/original-JIT/helper bytecode execution occurs here. */
	  if ((xi->flags & XI_F_JIT_ELIGIBLE) != 0 && xi->nloops == 1 &&
	      nargs_c >= 1 && nargs_c <= 8 && def != XI_NODEF &&
	      tvisfunc(&vals[callee_def]) &&
	      isluafunc(funcV(&vals[callee_def]))) {
	    GCfunc *hfn = funcV(&vals[callee_def]);
	    GCproto *hpt = funcproto(hfn);
	    const LXIR *hxi = NULL;
	    if (lj_xi_helper_check(hfn, &hxi) &&
		hxi->numparams == nargs_c &&
		(uint32_t)hpt->numparams == nargs_c) {
	      for (k = 0; k < nargs_c; k++) {
		uint32_t ad = opargs[arg_first + k];
		if (!tvisnumber(&vals[ad]))
		  return XI_EXEC_FALLBACK;
	      }
	      if (depth >= XI_MAX_CALL_DEPTH)
		return XI_EXEC_FALLBACK;
	      {
		uint32_t hneed = hxi->ndefs > hxi->framesize ?
				 hxi->ndefs : hxi->framesize;
		if (!lua_checkstack(L, (int)nargs_c + (int)hneed + 6))
		  return XI_EXEC_FALLBACK;
	      }
	      vals = L->top - ndefs;
	      call_end_off = savestack(L, L->top);
	      {
		TValue *hbase = L->top;
		L->top = hbase + nargs_c;
		for (k = 0; k < nargs_c; k++) {
		  uint32_t ad = opargs[arg_first + k];
		  copyTV(L, &hbase[k], &vals[ad]);
		}
	      }
	      nres = xi_exec(L, hfn, hpt, hxi, (int)nargs_c, 0,
			     depth + 1);
	      call_end = restorestack(L, call_end_off);
	      vals = call_end - ndefs;
	      if (nres != 1 || !tvisnumber(&call_end[0])) {
		L->top = call_end;
		return XI_EXEC_FALLBACK;
	      }
	      copyTV(L, &vals[def], &call_end[0]);
	      L->top = call_end;
	      break;
	    }
	  }
	  return XI_EXEC_FALLBACK;
	}
	if (depth >= XI_MAX_CALL_DEPTH)
	  return XI_EXEC_FALLBACK;
	{
	  uint32_t cneed = cxi->ndefs > cxi->framesize ?
			   cxi->ndefs : cxi->framesize;
	  if (!lua_checkstack(L, (int)nargs_c + (int)cneed + 6))
	    return XI_EXEC_FALLBACK;
	}
	vals = L->top - ndefs;
	call_end_off = savestack(L, L->top);
	{
	  TValue *args_base = L->top;
	  L->top = args_base + nargs_c;
	  for (k = 0; k < nargs_c; k++) {
	    uint32_t ad = opargs[arg_first + k];
	    copyTV(L, &args_base[k], &vals[ad]);
	  }
	}
	nres = xi_exec(L, corig, cpt, cxi, (int)nargs_c, 0, depth + 1);
	if (nres < 0) {
	  L->top = restorestack(L, call_end_off);
	  return XI_EXEC_FALLBACK;
	}
	call_end = restorestack(L, call_end_off);
	vals = call_end - ndefs;
	if (def != XI_NODEF) {
	  if (def >= ndefs) {
	    L->top = call_end;
	    return XI_EXEC_FALLBACK;
	  }
	  if (nres > 0)
	    copyTV(L, &vals[def], &call_end[0]);
	  else
	    setnilV(&vals[def]);
	}
	L->top = call_end;
	break;
	}
      case XI_OP_TNEW: {
	uint32_t d = in->imm & 0xffffu;
	uint32_t asize = XI_TNEW_ASIZE(d);
	uint32_t hbits = XI_TNEW_HBITS(d);
	GCtab *t;
	if (hbits > LJ_MAX_HBITS)
	  return XI_EXEC_FALLBACK;
	setnilV(&vals[def]);
	lj_gc_check_fixtop(L);
	vals = L->top - ndefs;
	t = lj_tab_new(L, asize, hbits);
	vals = L->top - ndefs;
	settabV(L, &vals[def], t);
	break;
	}
      case XI_OP_TDUP: {
	GCobj *g;
	GCtab *t;
	if (in->imm >= pt->sizekgc)
	  return XI_EXEC_FALLBACK;
	g = xi_kgc(pt, in->imm);
	if (g->gch.gct != ~LJ_TTAB)
	  return XI_EXEC_FALLBACK;
	setnilV(&vals[def]);
	lj_gc_check_fixtop(L);
	vals = L->top - ndefs;
	t = lj_tab_dup(L, gco2tab(g));
	vals = L->top - ndefs;
	settabV(L, &vals[def], t);
	break;
	}
      case XI_OP_TGETV: {
	cTValue *btv = &vals[in->a];
	TValue key;
	cTValue *tv;
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL)
	  return XI_EXEC_FALLBACK;
	copyTV(L, &key, &vals[in->b]);
	if (!xi_key_ok(&key))
	  return XI_EXEC_FALLBACK;
	tv = lj_tab_get(L, tabV(btv), &key);
	copyTV(L, &vals[def], tv);
	break;
	}
      case XI_OP_TGETS: {
	cTValue *btv = &vals[in->a];
	GCobj *g;
	cTValue *tv;
	if (in->imm >= pt->sizekgc)
	  return XI_EXEC_FALLBACK;
	g = xi_kgc(pt, in->imm);
	if (g->gch.gct != ~LJ_TSTR)
	  return XI_EXEC_FALLBACK;
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL)
	  return XI_EXEC_FALLBACK;
	tv = lj_tab_getstr(tabV(btv), gco2str(g));
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	break;
	}
      case XI_OP_TGETB: {
	cTValue *btv = &vals[in->a];
	cTValue *tv;
	if (in->imm > 0xffu)
	  return XI_EXEC_FALLBACK;
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL)
	  return XI_EXEC_FALLBACK;
	tv = lj_tab_getint(tabV(btv), (int32_t)in->imm);
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	break;
	}
      case XI_OP_TSETV: {
	cTValue *btv = &vals[in->a];
	TValue key;
	GCtab *t;
	TValue *dst;
	if (in->imm >= ndefs || in->b >= ndefs)
	  return XI_EXEC_FALLBACK;
	if (!tvistab(btv))
	  return XI_EXEC_FALLBACK;
	t = tabV(btv);
	if (tabref(t->metatable) != NULL)
	  return XI_EXEC_FALLBACK;
	copyTV(L, &key, &vals[in->b]);
	if (!xi_key_ok(&key))
	  return XI_EXEC_FALLBACK;
	dst = lj_tab_set(L, t, &key);
	vals = L->top - ndefs;
	copyTV(L, dst, &vals[in->imm]);
	lj_gc_barriert(L, t, dst);
	break;
	}
      case XI_OP_TSETS: {
	cTValue *btv = &vals[in->a];
	TValue key;
	GCobj *g;
	GCtab *t;
	TValue *dst;
	if (in->imm >= pt->sizekgc || in->b >= ndefs)
	  return XI_EXEC_FALLBACK;
	g = xi_kgc(pt, in->imm);
	if (g->gch.gct != ~LJ_TSTR)
	  return XI_EXEC_FALLBACK;
	if (!tvistab(btv))
	  return XI_EXEC_FALLBACK;
	t = tabV(btv);
	if (tabref(t->metatable) != NULL)
	  return XI_EXEC_FALLBACK;
	setstrV(L, &key, gco2str(g));
	dst = lj_tab_set(L, t, &key);
	vals = L->top - ndefs;
	copyTV(L, dst, &vals[in->b]);
	lj_gc_barriert(L, t, dst);
	break;
	}
      case XI_OP_TSETB: {
	cTValue *btv = &vals[in->a];
	TValue key;
	GCtab *t;
	TValue *dst;
	if (in->imm > 0xffu || in->b >= ndefs)
	  return XI_EXEC_FALLBACK;
	if (!tvistab(btv))
	  return XI_EXEC_FALLBACK;
	t = tabV(btv);
	if (tabref(t->metatable) != NULL)
	  return XI_EXEC_FALLBACK;
	setintV(&key, (int32_t)in->imm);
	dst = lj_tab_set(L, t, &key);
	vals = L->top - ndefs;
	copyTV(L, dst, &vals[in->b]);
	lj_gc_barriert(L, t, dst);
	break;
	}
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD: {
	lua_Number x, y;
	int aop, allowstr;
	TValue ta, tb;
	setnilV(&ta);
	setnilV(&tb);
	/* M7 string coercion is scoped to the verified M6/M7 closed-loop shape
	** (XI_F_JIT_ELIGIBLE); legacy M1/M2 straight-line shapes keep their
	** original whole-call fallback behavior unchanged. */
	allowstr = (xi->flags & XI_F_JIT_ELIGIBLE) != 0;
	if (!xi_arith_num(&vals[in->a], &ta, &x, allowstr) ||
	    !xi_arith_num(&vals[in->b], &tb, &y, allowstr))
	  return XI_EXEC_FALLBACK;
#if LJ_DUALNUM
	if (!tvisstr(&vals[in->a]) && !tvisstr(&vals[in->b]) &&
	    op != XI_OP_DIV &&
	    tvisint(&vals[in->a]) && tvisint(&vals[in->b])) {
	  int32_t ia = intV(&vals[in->a]);
	  int32_t ib = intV(&vals[in->b]);
	  if (op == XI_OP_MOD) {
	    if (ib != 0) {
	      setintV(&vals[def], xi_modi32(ia, ib));
	      break;
	    }
	  } else {
	    int64_t r;
	    if (op == XI_OP_ADD) r = (int64_t)ia + (int64_t)ib;
	    else if (op == XI_OP_SUB) r = (int64_t)ia - (int64_t)ib;
	    else r = (int64_t)ia * (int64_t)ib;
	    if (r >= -2147483648LL && r <= 2147483647LL) {
	      setintV(&vals[def], (int32_t)r);
	      break;
	    }
	  }
	}
#endif
	switch (op) {
	case XI_OP_ADD: aop = IR_ADD - IR_ADD; break;
	case XI_OP_SUB: aop = IR_SUB - IR_ADD; break;
	case XI_OP_MUL: aop = IR_MUL - IR_ADD; break;
	case XI_OP_DIV: aop = IR_DIV - IR_ADD; break;
	default: aop = IR_MOD - IR_ADD; break;
	}
	setnumV(&vals[def], lj_vm_foldarith(x, y, aop));
	break;
	}
      case XI_OP_UNM:
	if (!tvisnumber(&vals[in->a]))
	  return XI_EXEC_FALLBACK;
#if LJ_DUALNUM
	if (tvisint(&vals[in->a])) {
	  int32_t v = intV(&vals[in->a]);
	  if (v == 0)
	    setnumV(&vals[def], -0.0);
	  else if (v == -2147483647 - 1)
	    setnumV(&vals[def], 2147483648.0);
	  else
	    setintV(&vals[def], -v);
	  break;
	}
#endif
	setnumV(&vals[def], -xi_tonum(&vals[in->a]));
	break;
      case XI_OP_EQ: case XI_OP_NE: {
	int r;
	if (!xi_equal_dyn(&vals[in->a], &vals[in->b], &r))
	  return XI_EXEC_FALLBACK;
	setboolV(&vals[def], op == XI_OP_EQ ? r : !r);
	break;
	}
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE: {
	lua_Number x, y;
	int r;
	if (!tvisnumber(&vals[in->a]) || !tvisnumber(&vals[in->b]))
	  return XI_EXEC_FALLBACK;
	x = xi_tonum(&vals[in->a]);
	y = xi_tonum(&vals[in->b]);
	switch (op) {
	case XI_OP_LT: r = (x < y); break;
	case XI_OP_LE: r = (x <= y); break;
	/* LuaJIT's paired-JMP branch semantics: GE/GT branch on unordered. */
	case XI_OP_GT: r = !(x <= y); break;
	default: r = !(x < y); break;
	}
	setboolV(&vals[def], r);
	break;
	}
      case XI_OP_NOT:
	setboolV(&vals[def], !xi_truthy(&vals[in->a]));
	break;
      case XI_OP_BR:
	next_edge = 0;
	goto xi_term;
      case XI_OP_BRTRUE:
	next_edge = xi_truthy(&vals[in->a]) ? 0 : 1;
	goto xi_term;
      case XI_OP_BRFALSE:
	next_edge = xi_truthy(&vals[in->a]) ? 1 : 0;
	goto xi_term;
      case XI_OP_RET0: {
	TValue *vnow = L->top - ndefs;
	TValue *args_base = vnow - nargs;
	L->top = args_base;
	return 0;
	}
      case XI_OP_RET1: {
	TValue *vnow = L->top - ndefs;
	TValue *args_base = vnow - nargs;
	TValue rv = vnow[in->a];
	L->top = args_base;
	copyTV(L, L->top, &rv);
	L->top++;
	return 1;
	}
      case XI_OP_RETN: {
	uint32_t n = in->imm, k;
	TValue *vnow = L->top - ndefs;
	TValue *args_base = vnow - nargs;
	if (n < 2 || n > xi->framesize || n > 256 ||
	    in->a > xi->nopargs ||
	    (uint64_t)in->a + n > xi->nopargs)
	  return XI_EXEC_FALLBACK;
	for (k = 0; k < n; k++) {
	  uint32_t rd = opargs[in->a + k];
	  if (rd >= ndefs)
	    return XI_EXEC_FALLBACK;
	  rettmp[k] = vnow[rd];
	}
	L->top = args_base;
	for (k = 0; k < n; k++) {
	  copyTV(L, L->top, &rettmp[k]);
	  L->top++;
	}
	return (int)n;
	}
      default:
	return XI_EXEC_FALLBACK;
      }
    }
  xi_term:
    if (next_edge >= bl->nsucc)
      return XI_EXEC_FALLBACK;
    predidx = bl->succ_pred[next_edge];
    bcur = bl->succ[next_edge];
  }
}

/* -- Fallback and C wrapper ---------------------------------------------- */

int lj_xi_call_original(lua_State *L, int nargs)
{
  ptrdiff_t oldoff;
  int i;
  if (!lua_checkstack(L, nargs + 3))
    return luaL_error(L, "XI stack overflow");
  oldoff = savestack(L, L->top);
  lua_pushvalue(L, lua_upvalueindex(1));  /* original Lua function */
  for (i = 0; i < nargs; i++)
    lua_pushvalue(L, i + 1);
  lua_call(L, nargs, LUA_MULTRET);
  {
    TValue *resbase = restorestack(L, oldoff);
    return (int)(L->top - resbase);
  }
}

static int xi_fallback(lua_State *L, int nargs)
{
  xi_stats.fallbacks++;
  return lj_xi_call_original(L, nargs);
}

static int xi_call(lua_State *L)
{
  cTValue *uv = lj_lib_upvalue(L, 1);
  GCfunc *orig;
  GCproto *pt;
  const LXIR *xi;
  int nargs = (int)(L->top - L->base);
  int res;
  if (!tvisfunc(uv) || !isluafunc(funcV(uv)))
    return xi_fallback(L, nargs);
  orig = funcV(uv);
  pt = funcproto(orig);
  xi = proto_xi(pt);
  if (!xi)
    return xi_fallback(L, nargs);
  res = xi_exec(L, orig, pt, xi, nargs, 1, 0);
  if (res == XI_EXEC_FALLBACK) {
    L->top = L->base + nargs;
    xi_stats.midfallbacks++;
    xi_stats.deopts++;
    return xi_fallback(L, nargs);
  }
  if (res == XI_EXEC_ENTRY_FALLBACK) {
    L->top = L->base + nargs;
    return xi_fallback(L, nargs);
  }
  if (res >= 0)
    xi_stats.executed++;
  return res;
}

/* -- GC lifetime --------------------------------------------------------- */

void lj_xi_initproto(GCproto *pt)
{
  setmref(pt->xi, NULL);
}

void lj_xi_free(global_State *g, GCproto *pt)
{
  LXIR *xi = proto_xi(pt);
  xi_m11_registry_remove(g, pt);
  xi_m12_registry_remove(g, pt);
  xi_m12s2_registry_remove(g, pt);
  xi_m13s1_registry_remove(g, pt);
  if (xi) {
    if (xi->magic == LXIR_MAGIC && xi->size >= sizeof(LXIR))
      lj_mem_free(g, xi, xi->size);
    setmref(pt->xi, NULL);
  }
}

/* -- Lua API ------------------------------------------------------------- */

static int xi_compile_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi;
  char err[160];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base))) {
    xi_stats.rejected++;
    lua_pushnil(L);
    lua_pushliteral(L, "expected a Lua function");
    return 2;
  }
  fn = funcV(L->base);
  pt = funcproto(fn);
  xi = proto_xi(pt);
  if (xi && xi_is_callframe(xi)) {
    xi_stats.rejected++;
    lua_pushnil(L);
    lua_pushliteral(L, "XI v5 callframe sidecar rejected by legacy compile API");
    return 2;
  }
  if (xi && xi->version == LXIR_VERSION_V6) {
    xi_stats.rejected++;
    lua_pushnil(L);
    lua_pushliteral(L, "XI v6 sidecar rejected by legacy compile API");
    return 2;
  }
  if (xi && xi->version == LXIR_VERSION_V7) {
    xi_stats.rejected++;
    lua_pushnil(L);
    lua_pushliteral(L, "XI v7 sidecar rejected by legacy compile API");
    return 2;
  }
  if (!xi) {
    if (!lj_xi_compile_proto(L, pt, &xi, err, sizeof(err))) {
      xi_stats.rejected++;
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "XI compile failed");
      return 2;
    }
    setmref(pt->xi, xi);
  } else {
    xi_stats.reused++;
  }
  {
    const LXIR *hxi = NULL;
    /* Compile-time helper-sidecar discovery/attachment (internal; no public
    ** stats/API row). Non-pure/missing runtime helpers remain on the safe
    ** historical whole-call fallback path. */
    (void)lj_xi_m8_helper_lookup(L, fn, xi, 1, &hxi);
  }
  xi_stats.compiled++;
  lua_pushvalue(L, 1);
  lua_pushcclosure(L, xi_call, 1);
  return 1;
}

static int xi_dump_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi, *tmp = NULL;
  char *buf = NULL;
  size_t sz = 0;
  char err[160];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base))) {
    lua_pushnil(L);
    lua_pushliteral(L, "expected a Lua function");
    return 2;
  }
  fn = funcV(L->base);
  pt = funcproto(fn);
  xi = proto_xi(pt);
  if (!xi) {
    if (!lj_xi_compile_proto(L, pt, &tmp, err, sizeof(err))) {
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "XI compile failed");
      return 2;
    }
    xi = tmp;
  }
  if (!lj_xi_serialize(L, pt, xi, &buf, &sz, err, sizeof(err))) {
    if (tmp) lj_mem_free(G(L), tmp, tmp->size);
    lua_pushnil(L);
    lua_pushstring(L, err[0] ? err : "XI serialize failed");
    return 2;
  }
  if (tmp) {
    lj_mem_free(G(L), tmp, tmp->size);
    tmp = NULL;
  }
  lua_pushlstring(L, buf, sz);
  lj_mem_free(G(L), buf, sz);
  return 1;
}

static int xi_preload_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *existing, *xi = NULL;
  const TValue *arg;
  const char *data;
  size_t size;
  char *buf = NULL;
  size_t bsz = 0;
  char err[160];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base))) {
    lua_pushnil(L);
    lua_pushliteral(L, "expected a Lua function");
    return 2;
  }
  arg = L->base+1;
  if (arg >= L->top || !tvisstr(arg)) {
    lua_pushnil(L);
    lua_pushliteral(L, "expected serialized XI IR string");
    return 2;
  }
  data = strVdata(arg);
  size = strV(arg)->len;
  fn = funcV(L->base);
  pt = funcproto(fn);
  existing = proto_xi(pt);
  if (existing) {
    if (xi_is_callframe(existing)) {
      lua_pushnil(L);
      lua_pushliteral(L, "XI v5 callframe sidecar rejected by legacy preload API");
      return 2;
    }
    if (!lj_xi_serialize(L, pt, existing, &buf, &bsz, err, sizeof(err))) {
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "existing XI IR invalid");
      return 2;
    }
    if (bsz == size && memcmp(buf, data, size) == 0) {
      const LXIR *hxi = NULL;
      int is_v6 = (existing->version == LXIR_VERSION_V6 ||
		   existing->version == LXIR_VERSION_V7);
      lj_mem_free(G(L), buf, bsz);
      if (!is_v6 && lj_xi_m8_helper_lookup(L, fn, existing, 1, &hxi) == 0) {
	lua_pushnil(L);
	lua_pushliteral(L, "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT");
	return 2;
      }
      /* Plan 4.4: a successful preload clears every runtime-only entry marker
      ** and metadata registry, even for same-blob idempotent preload. V6
      ** skips legacy M8 helper eligibility and remains inert. */
      xi_m11_clear_entry(G(L), pt, existing);
      lua_pushboolean(L, 1);
      return 1;
    }
    lj_mem_free(G(L), buf, bsz);
    lua_pushnil(L);
    lua_pushliteral(L, "XI IR already attached");
    return 2;
  }
  if (!lj_xi_deserialize(L, pt, data, size, &xi, err, sizeof(err))) {
    lua_pushnil(L);
    lua_pushstring(L, err[0] ? err : "XI deserialize failed");
    return 2;
  }
  if (xi_is_callframe(xi)) {
    lj_mem_free(G(L), xi, xi->size);
    lua_pushnil(L);
    lua_pushliteral(L, "XI v5 callframe sidecar rejected by legacy preload API");
    return 2;
  }
  if (xi->version == LXIR_VERSION_V6 || xi->version == LXIR_VERSION_V7) {
    LXIR *tmp = NULL;
    int is_v7 = (xi->version == LXIR_VERSION_V7);
    if (is_v7) {
      if (!lj_xi_compile_m13s1_proto(L, pt, &tmp, err, sizeof(err))) {
	lj_mem_free(G(L), xi, xi->size);
	lua_pushnil(L);
	lua_pushstring(L, err[0] ? err : "XI compile failed");
	return 2;
      }
    } else if (!lj_xi_compile_m12s2_proto(L, pt, &tmp, err, sizeof(err))) {
      lj_mem_free(G(L), xi, xi->size);
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "XI compile failed");
      return 2;
    }
    if (!lj_xi_ir_equal(xi, tmp)) {
      lj_mem_free(G(L), tmp, tmp->size);
      lj_mem_free(G(L), xi, xi->size);
      lua_pushnil(L);
      lua_pushliteral(L, "XI blob does not match prototype lowering");
      return 2;
    }
    lj_mem_free(G(L), tmp, tmp->size);
    setmref(pt->xi, xi);
    /* V6/V7 preload is an inert generic sidecar: never activate M12-S2,
    ** M13-S1 or any legacy runtime entry, but clear all runtime modes on
    ** success. */
    xi_m11_clear_entry(G(L), pt, xi);
    lua_pushboolean(L, 1);
    return 1;
  }
  {
    LXIR *tmp = NULL;
    if (!lj_xi_compile_proto(L, pt, &tmp, err, sizeof(err))) {
      lj_mem_free(G(L), xi, xi->size);
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "XI compile failed");
      return 2;
    }
    if (!lj_xi_ir_equal(xi, tmp)) {
      lj_mem_free(G(L), tmp, tmp->size);
      lj_mem_free(G(L), xi, xi->size);
      lua_pushnil(L);
      lua_pushliteral(L, "XI blob does not match prototype lowering");
      return 2;
    }
    lj_mem_free(G(L), tmp, tmp->size);
  }
  setmref(pt->xi, xi);
  {
    const LXIR *hxi = NULL;
    if (lj_xi_m8_helper_lookup(L, fn, xi, 1, &hxi) == 0) {
      setmref(pt->xi, NULL);
      lj_mem_free(G(L), xi, xi->size);
      lua_pushnil(L);
      lua_pushliteral(L, "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT");
      return 2;
    }
  }
  /* Any successful deserialize/preload path leaves a legacy-only sidecar:
  ** clear any runtime M11 marker/registry entry for this prototype. */
  xi_m11_clear_entry(G(L), pt, xi);
  lua_pushboolean(L, 1);
  return 1;
}

static int xi_stats_lua(lua_State *L)
{
  lua_createtable(L, 0, 10);
  lua_pushnumber(L, (lua_Number)xi_stats.compiled);
  lua_setfield(L, -2, "compiled");
  lua_pushnumber(L, (lua_Number)xi_stats.rejected);
  lua_setfield(L, -2, "rejected");
  lua_pushnumber(L, (lua_Number)xi_stats.fallbacks);
  lua_setfield(L, -2, "fallbacks");
  lua_pushnumber(L, (lua_Number)xi_stats.executed);
  lua_setfield(L, -2, "executed");
  lua_pushnumber(L, (lua_Number)xi_stats.xi_insns);
  lua_setfield(L, -2, "xi_insns");
  lua_pushnumber(L, (lua_Number)xi_stats.reused);
  lua_setfield(L, -2, "reused");
  lua_pushnumber(L, (lua_Number)xi_stats.midfallbacks);
  lua_setfield(L, -2, "midfallbacks");
  lua_pushnumber(L, (lua_Number)xi_stats.deopts);
  lua_setfield(L, -2, "deopts");
  return 1;
}

static int xi_statsreset_lua(lua_State *L)
{
  memset(&xi_stats, 0, sizeof(xi_stats));
  return 0;
}

/* -- M11-S1 whole-function frame execution ------------------------------- */

static LJ_AINLINE void xi_m11_materialize(lua_State *L, TValue *base,
					 TValue *slots, uint32_t framesize)
{
  uint32_t s;
  for (s = 0; s < framesize; s++)
    copyTV(L, &base[s], &slots[s]);
}

static int xi_m11_store_def(lua_State *L, const LXIR *xi, TValue *slots,
			    uint32_t def, const TValue *val)
{
  const XIDefSlot *ds;
  uint32_t k;
  if (def >= xi->ndefs || def >= xi->ndefslots) return 0;
  ds = &xi_defslots(xi)[def];
  if (ds->slot == XI_NOSLOT || ds->nslots == 0) return 1;
  if (ds->slot >= xi->framesize ||
      ds->nslots > xi->framesize - ds->slot)
    return 0;
  for (k = 0; k < ds->nslots; k++)
    copyTV(L, &slots[ds->slot + k], val);
  return 1;
}

/* Numeric-only arithmetic with the exact dual-number semantics of the
** existing XI runtime. Non-numbers (including numeric strings/metamethods)
** fail before any effect and resume at the exact source PC.
*/
static int xi_m11_arith(lua_State *L, uint32_t op, cTValue *va, cTValue *vb,
			TValue *dst)
{
  lua_Number x, y;
  TValue ta, tb;
  int aop;
  setnilV(&ta);
  setnilV(&tb);
  if (!xi_arith_num(va, &ta, &x, 0) || !xi_arith_num(vb, &tb, &y, 0))
    return 0;
#if LJ_DUALNUM
  if (tvisint(va) && tvisint(vb) && op != XI_OP_DIV) {
    int32_t ia = intV(va);
    int32_t ib = intV(vb);
    if (op == XI_OP_MOD) {
      if (ib != 0) {
	setintV(dst, xi_modi32(ia, ib));
	return 1;
      }
    } else {
      int64_t r;
      if (op == XI_OP_ADD) r = (int64_t)ia + (int64_t)ib;
      else if (op == XI_OP_SUB) r = (int64_t)ia - (int64_t)ib;
      else r = (int64_t)ia * (int64_t)ib;
      if (r >= -2147483648LL && r <= 2147483647LL) {
	setintV(dst, (int32_t)r);
	return 1;
      }
    }
  }
#endif
  switch (op) {
  case XI_OP_ADD: aop = IR_ADD - IR_ADD; break;
  case XI_OP_SUB: aop = IR_SUB - IR_ADD; break;
  case XI_OP_MUL: aop = IR_MUL - IR_ADD; break;
  case XI_OP_DIV: aop = IR_DIV - IR_ADD; break;
  default: aop = IR_MOD - IR_ADD; break;
  }
  setnumV(dst, lj_vm_foldarith(x, y, aop));
  return 1;
}

static XIM11Entry *xi_m11_find(GCproto *pt, const LXIR *xi, int mode)
{
  XIM11Entry *e = xi_m11_entries;
  uint32_t magic = mode ? XI_M11S2_META_MAGIC : XI_M11_META_MAGIC;
  while (e) {
    if (e->pt == pt && e->xi == xi && e->mode == (uint8_t)mode &&
	e->meta && e->meta->magic == magic)
      return e;
    e = e->next;
  }
  return NULL;
}

static void xi_m11_registry_remove(global_State *g, GCproto *pt)
{
  XIM11Entry **pp = &xi_m11_entries;
  while (*pp) {
    XIM11Entry *e = *pp;
    if (e->pt == pt) {
      *pp = e->next;
      if (e->meta)
	lj_mem_free(g, e->meta, e->meta->total_size);
      lj_mem_free(g, e, (GCSize)sizeof(XIM11Entry));
    } else {
      pp = &e->next;
    }
  }
}

static void xi_m11_clear_entry(global_State *g, GCproto *pt, LXIR *xi)
{
  xi_m11_registry_remove(g, pt);
  xi_m12_registry_remove(g, pt);
  xi_m12s2_registry_remove(g, pt);
  xi_m13s1_registry_remove(g, pt);
  if (xi) {
    /* Plan 4.4 across all runtime modes: clear every runtime entry marker
    ** and registry. The *_VERIFIED provenance bits are inert, never serialized
    ** or trusted from a blob; they cannot activate entry execution and remain
    ** solely so an in-memory sidecar can still be re-dumped byte-identically.
    */
    xi->flags &= ~(XI_F_M11_ENTRY | XI_F_M11S2_ENTRY | XI_F_M12S1_ENTRY |
		   XI_F_M12S2_ENTRY | XI_F_M13S1_ENTRY);
  }
}

static int xi_m11_attach_meta(lua_State *L, GCproto *pt, LXIR *xi,
			      char *err, size_t errsz)
{
  global_State *g = G(L);
  size_t total;
  XIM11Meta *meta;
  XIM11Entry *e;
  char derr[160];
  derr[0] = '\0';
  if (!L || !pt || !xi) {
    if (err && errsz) snprintf(err, errsz, "M11 attach arguments invalid");
    return 0;
  }
  if (xi->version == LXIR_VERSION_V7) {
    if (err && errsz)
      snprintf(err, errsz, "M11-S1 attach rejected: v7 sidecar unsupported");
    return 0;
  }
  if ((xi->flags & (XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) ||
      xi_m12s2_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M11-S1 attach rejected: active M12-S2 entry marker");
    return 0;
  }
  if ((xi->flags & (XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) ||
      xi_m13s1_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M11-S1 attach rejected: active/incompatible M13-S1 marker");
    return 0;
  }
  if ((xi->flags & XI_F_M12S1_ENTRY) || xi_m12_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M11-S1 attach rejected: active M12-S1 entry marker");
    return 0;
  }
  if ((xi->flags & (XI_F_M11S2_ENTRY | XI_F_M11S2_VERIFIED)) ||
      xi_m11_find(pt, xi, 1)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M11-S1 attach rejected: M11-S2 marker/provenance present");
    return 0;
  }
  total = sizeof(XIM11Meta) + (size_t)xi->ninsns * sizeof(XIM11OpMeta);
  if (total > (size_t)0xffffffffu || total > (size_t)LJ_MAX_MEM) {
    if (err && errsz) snprintf(err, errsz, "M11 metadata too large");
    return 0;
  }
  meta = (XIM11Meta *)lj_mem_new(L, (GCSize)total);
  memset(meta, 0, total);
  meta->total_size = (uint32_t)total;
  if (!lj_xi_m11_derive(L, pt, xi, meta, derr, sizeof(derr))) {
    lj_mem_free(g, meta, total);
    if (err && errsz)
      snprintf(err, errsz, "%s", derr[0] ? derr : "M11 metadata rejected");
    return 0;
  }
  xi_m11_registry_remove(g, pt);
  e = (XIM11Entry *)lj_mem_new(L, (GCSize)sizeof(XIM11Entry));
  e->pt = pt;
  e->xi = xi;
  e->meta = meta;
  e->mode = 0;
  e->next = xi_m11_entries;
  xi_m11_entries = e;
  xi->flags |= XI_F_M11_ENTRY | XI_F_M11_VERIFIED;
  return 1;
}

static int xi_m11_attach_meta_s2(lua_State *L, GCproto *pt, LXIR *xi,
				 char *err, size_t errsz)
{
  global_State *g = G(L);
  size_t total;
  XIM11Meta *meta;
  XIM11Entry *e;
  char derr[160];
  derr[0] = '\0';
  if (!L || !pt || !xi) {
    if (err && errsz) snprintf(err, errsz, "M11-S2 attach arguments invalid");
    return 0;
  }
  if (xi->version == LXIR_VERSION_V7) {
    if (err && errsz)
      snprintf(err, errsz, "M11-S2 attach rejected: v7 sidecar unsupported");
    return 0;
  }
  if ((xi->flags & (XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) ||
      xi_m12s2_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz, "M11-S2 attach rejected: active M12-S2 marker");
    return 0;
  }
  if ((xi->flags & (XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) ||
      xi_m13s1_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz, "M11-S2 attach rejected: active/incompatible M13-S1 marker");
    return 0;
  }
  if ((xi->flags & XI_F_M12S1_ENTRY) || xi_m12_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz, "M11-S2 attach rejected: active M12-S1 marker");
    return 0;
  }
  if ((xi->flags & XI_F_M11_ENTRY) || xi_m11_find(pt, xi, 0)) {
    if (err && errsz)
      snprintf(err, errsz, "M11-S2 attach rejected: active M11-S1 marker");
    return 0;
  }
  total = sizeof(XIM11Meta) + (size_t)xi->ninsns * sizeof(XIM11OpMeta);
  if (total > (size_t)0xffffffffu || total > (size_t)LJ_MAX_MEM) {
    if (err && errsz) snprintf(err, errsz, "M11-S2 metadata too large");
    return 0;
  }
  meta = (XIM11Meta *)lj_mem_new(L, (GCSize)total);
  memset(meta, 0, total);
  meta->total_size = (uint32_t)total;
  if (!lj_xi_m11s2_derive(L, pt, xi, meta, derr, sizeof(derr))) {
    lj_mem_free(g, meta, total);
    if (err && errsz)
      snprintf(err, errsz, "%s", derr[0] ? derr : "M11-S2 metadata rejected");
    return 0;
  }
  xi_m11_registry_remove(g, pt);
  e = (XIM11Entry *)lj_mem_new(L, (GCSize)sizeof(XIM11Entry));
  e->pt = pt;
  e->xi = xi;
  e->meta = meta;
  e->mode = 1;
  e->next = xi_m11_entries;
  xi_m11_entries = e;
  xi->flags |= XI_F_M11S2_ENTRY | XI_F_M11S2_VERIFIED;
  return 1;
}

/* -- M12-S1 runtime-only registry and metadata ------------------------- */

static XIM12Entry *xi_m12_find(GCproto *pt, const LXIR *xi)
{
  XIM12Entry *e = xi_m12_entries;
  while (e) {
    if (e->pt == pt && e->xi == xi && e->meta &&
	e->meta->magic == XI_M12_META_MAGIC)
      return e;
    e = e->next;
  }
  return NULL;
}

static void xi_m12_registry_remove(global_State *g, GCproto *pt)
{
  XIM12Entry **pp = &xi_m12_entries;
  while (*pp) {
    XIM12Entry *e = *pp;
    if (e->pt == pt) {
      *pp = e->next;
      if (e->meta)
	lj_mem_free(g, e->meta, e->meta->total_size);
      lj_mem_free(g, e, (GCSize)sizeof(XIM12Entry));
    } else {
      pp = &e->next;
    }
  }
}

static int xi_m12_attach_meta(lua_State *L, GCproto *pt, LXIR *xi,
			      char *err, size_t errsz)
{
  global_State *g = G(L);
  size_t total;
  XIM12Meta *meta;
  XIM12Entry *e;
  char derr[160];
  derr[0] = '\0';
  if (!L || !pt || !xi) {
    if (err && errsz) snprintf(err, errsz, "M12 attach arguments invalid");
    return 0;
  }
  if (xi->version == LXIR_VERSION_V7) {
    if (err && errsz)
      snprintf(err, errsz, "M12-S1 attach rejected: v7 sidecar unsupported");
    return 0;
  }
  if ((xi->flags & (XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) ||
      xi_m12s2_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M12-S1 attach rejected: active M12-S2 entry marker");
    return 0;
  }
  if ((xi->flags & (XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) ||
      xi_m13s1_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M12-S1 attach rejected: active/incompatible M13-S1 marker");
    return 0;
  }
  if ((xi->flags & (XI_F_M11_ENTRY | XI_F_M11S2_ENTRY)) ||
      xi_m11_find(pt, xi, 0) || xi_m11_find(pt, xi, 1)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M12-S1 attach rejected: active M11 entry marker");
    return 0;
  }
  /* Fresh compile-mode-3 sidecars arrive with the M12 entry marker already
  ** set (not yet attached/visible). Existing-sidecar idempotency/inconsistency
  ** is handled fail-closed by the opt-in API before calling attach. */
  total = sizeof(XIM12Meta) + (size_t)xi->ninsns * sizeof(XIM12OpMeta);
  if (total > (size_t)0xffffffffu || total > (size_t)LJ_MAX_MEM) {
    if (err && errsz) snprintf(err, errsz, "M12 metadata too large");
    return 0;
  }
  meta = (XIM12Meta *)lj_mem_new(L, (GCSize)total);
  memset(meta, 0, total);
  meta->total_size = (uint32_t)total;
  if (!lj_xi_m12s1_derive(L, pt, xi, meta, derr, sizeof(derr))) {
    lj_mem_free(g, meta, total);
    if (err && errsz)
      snprintf(err, errsz, "%s", derr[0] ? derr : "M12 metadata rejected");
    return 0;
  }
  xi_m12_registry_remove(g, pt);
  e = (XIM12Entry *)lj_mem_new(L, (GCSize)sizeof(XIM12Entry));
  e->pt = pt;
  e->xi = xi;
  e->meta = meta;
  e->next = xi_m12_entries;
  xi_m12_entries = e;
  xi->flags |= XI_F_M12S1_ENTRY | XI_F_M12S1_VERIFIED;
  return 1;
}

/* -- M12-S2 v6 runtime-only registry and metadata ----------------------- */

static XIM12S2Entry *xi_m12s2_find(GCproto *pt, const LXIR *xi)
{
  XIM12S2Entry *e = xi_m12s2_entries;
  while (e) {
    if (e->pt == pt && e->xi == xi && e->meta &&
	e->meta->magic == XI_M12S2_META_MAGIC)
      return e;
    e = e->next;
  }
  return NULL;
}

static void xi_m12s2_registry_remove(global_State *g, GCproto *pt)
{
  XIM12S2Entry **pp = &xi_m12s2_entries;
  while (*pp) {
    XIM12S2Entry *e = *pp;
    if (e->pt == pt) {
      *pp = e->next;
      if (e->meta)
	lj_mem_free(g, e->meta, e->meta->total_size);
      lj_mem_free(g, e, (GCSize)sizeof(XIM12S2Entry));
    } else {
      pp = &e->next;
    }
  }
}

static int xi_m12s2_attach_meta(lua_State *L, GCproto *pt, LXIR *xi,
				char *err, size_t errsz)
{
  global_State *g = G(L);
  size_t total;
  XIM12S2Meta *meta;
  XIM12S2Entry *e;
  char derr[160];
  derr[0] = '\0';
  if (!L || !pt || !xi) {
    if (err && errsz) snprintf(err, errsz, "M12-S2 attach arguments invalid");
    return 0;
  }
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V6 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR)) {
    if (err && errsz)
      snprintf(err, errsz, "M12-S2 attach requires verified v6 LXIR");
    return 0;
  }
  if (xi->flags & (XI_F_M11_ENTRY|XI_F_M11S2_ENTRY|XI_F_M11S2_VERIFIED|
		   XI_F_M12S1_ENTRY|XI_F_M12S1_VERIFIED|
		   XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED) ||
      xi_m11_find(pt, xi, 0) || xi_m11_find(pt, xi, 1) ||
      xi_m12_find(pt, xi) || xi_m13s1_find(pt, xi) ||
      xi_is_callframe(xi)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M12-S2 attach rejected: active/incompatible other-mode marker");
    return 0;
  }
  if ((xi->flags & (XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) ==
	(XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED) ||
      (xi->flags & XI_F_M12S2_ENTRY) || xi_m12s2_find(pt, xi)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M12-S2 attach rejected: active/inconsistent M12-S2 marker");
    return 0;
  }
  total = sizeof(XIM12S2Meta) + (size_t)xi->ninsns * sizeof(XIM12S2OpMeta);
  if (total > (size_t)0xffffffffu || total > (size_t)LJ_MAX_MEM) {
    if (err && errsz) snprintf(err, errsz, "M12-S2 metadata too large");
    return 0;
  }
  meta = (XIM12S2Meta *)lj_mem_new(L, (GCSize)total);
  memset(meta, 0, total);
  meta->total_size = (uint32_t)total;
  if (!lj_xi_m12s2_derive(L, pt, xi, meta, derr, sizeof(derr))) {
    lj_mem_free(g, meta, total);
    if (err && errsz)
      snprintf(err, errsz, "%s", derr[0] ? derr : "M12-S2 metadata rejected");
    return 0;
  }
  xi_m12s2_registry_remove(g, pt);
  e = (XIM12S2Entry *)lj_mem_new(L, (GCSize)sizeof(XIM12S2Entry));
  e->pt = pt;
  e->xi = xi;
  e->meta = meta;
  e->next = xi_m12s2_entries;
  xi_m12s2_entries = e;
  xi->flags |= XI_F_M12S2_ENTRY | XI_F_M12S2_VERIFIED;
  return 1;
}

/* -- M13-S1 v7 runtime-only registry and boundary metadata -------------- */

static XIM13S1Entry *xi_m13s1_find(GCproto *pt, const LXIR *xi)
{
  XIM13S1Entry *e = xi_m13s1_entries;
  while (e) {
    if (e->pt == pt && e->xi == xi && e->meta &&
	e->meta->magic == XI_M13S1_META_MAGIC)
      return e;
    e = e->next;
  }
  return NULL;
}

static void xi_m13s1_registry_remove(global_State *g, GCproto *pt)
{
  XIM13S1Entry **pp = &xi_m13s1_entries;
  while (*pp) {
    XIM13S1Entry *e = *pp;
    if (e->pt == pt) {
      *pp = e->next;
      if (e->meta)
	lj_mem_free(g, e->meta, e->meta->total_size);
      lj_mem_free(g, e, (GCSize)sizeof(XIM13S1Entry));
    } else {
      pp = &e->next;
    }
  }
}

static int xi_m13s1_attach_meta(lua_State *L, GCproto *pt, LXIR *xi,
				char *err, size_t errsz)
{
  global_State *g = G(L);
  size_t total;
  XIM13S1Meta *meta;
  XIM13S1Entry *e;
  char derr[160];
  derr[0] = '\0';
  if (!L || !pt || !xi) {
    if (err && errsz) snprintf(err, errsz, "M13-S1 attach arguments invalid");
    return 0;
  }
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V7 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR)) {
    if (err && errsz)
      snprintf(err, errsz, "M13-S1 attach requires verified v7 LXIR");
    return 0;
  }
  if ((xi->flags & ~(XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) != 0 ||
      (xi->flags & XI_F_M13S1_ENTRY) || xi_m13s1_find(pt, xi) ||
      xi_m11_find(pt, xi, 0) || xi_m11_find(pt, xi, 1) ||
      xi_m12_find(pt, xi) || xi_m12s2_find(pt, xi) || xi_is_callframe(xi)) {
    if (err && errsz)
      snprintf(err, errsz,
	"M13-S1 attach rejected: active/incompatible other-mode marker");
    return 0;
  }
  total = sizeof(XIM13S1Meta) + (size_t)xi->ninsns * sizeof(XIM13S1OpMeta);
  if (total > (size_t)0xffffffffu || total > (size_t)LJ_MAX_MEM) {
    if (err && errsz) snprintf(err, errsz, "M13-S1 metadata too large");
    return 0;
  }
  meta = (XIM13S1Meta *)lj_mem_new(L, (GCSize)total);
  memset(meta, 0, total);
  meta->total_size = (uint32_t)total;
  if (!lj_xi_m13s1_derive(L, pt, xi, meta, derr, sizeof(derr))) {
    lj_mem_free(g, meta, total);
    if (err && errsz)
      snprintf(err, errsz, "%s", derr[0] ? derr : "M13-S1 metadata rejected");
    return 0;
  }
  xi_m13s1_registry_remove(g, pt);
  e = (XIM13S1Entry *)lj_mem_new(L, (GCSize)sizeof(XIM13S1Entry));
  e->pt = pt;
  e->xi = xi;
  e->meta = meta;
  e->next = xi_m13s1_entries;
  xi_m13s1_entries = e;
  xi->flags |= XI_F_M13S1_ENTRY | XI_F_M13S1_VERIFIED;
  return 1;
}

/* Fail-closed metadata preflight. Check the complete per-op effect/commit
** ledger and PHI ranges against the verified IR before executing any op, so a
** metadata mismatch can never occur after a committed effect. */
static uint16_t xi_m11_expected_guard(uint32_t op)
{
  switch (op) {
  case XI_OP_TGETV:
    return XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_KEY;
  case XI_OP_TGETB:
    return XI_M11_G_TAB|XI_M11_G_META;
  case XI_OP_TSETV:
    return XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_KEY|XI_M11_G_EXIST;
  case XI_OP_TSETB:
    return XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_EXIST;
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD:
  case XI_OP_UNM:
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
    return XI_M11_G_NUM;
  case XI_OP_EQ: case XI_OP_NE:
    return XI_M11_G_PRIM;
  default:
    return 0;
  }
}

static int xi_m11_op_admitted(uint32_t op)
{
  switch (op) {
  case XI_OP_PARAM: case XI_OP_CONST:
  case XI_OP_MOV: case XI_OP_NOT: case XI_OP_UNM:
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD:
  case XI_OP_EQ: case XI_OP_NE:
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
  case XI_OP_BR: case XI_OP_BRTRUE: case XI_OP_BRFALSE:
  case XI_OP_TGETV: case XI_OP_TGETB:
  case XI_OP_TSETV: case XI_OP_TSETB:
  case XI_OP_RET0: case XI_OP_RET1: case XI_OP_RETN:
    return 1;
  default:
    return 0;
  }
}

static int xi_m11_meta_preflight(const LXIR *xi, const XIM11Meta *meta,
				 const XIBlock *blocks, const XIInsn *insns,
				 const XIPhi *phis, const uint32_t *phiargs,
				 const XIConst *consts, const uint32_t *opargs,
				 const XIM11OpMeta *ops)
{
  uint32_t i, j, k, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  uint64_t live[4] = { 0, 0, 0, 0 };
  const XIDefSlot *ds = xi_defslots(xi);
  if (xi->entry >= xi->nblocks || xi->ndefs > XI_M11_MAX_DEFS ||
      xi->framesize > 255 || xi->ndefslots != xi->ndefs || !ds)
    return 0;
  for (i = 0; i < xi->framesize && i < 256; i++)
    live[i >> 6] |= (uint64_t)1 << (i & 63);
  if (memcmp(meta->live_mask, live, sizeof(live)) != 0)
    return 0;
  for (i = 0; i < xi->ndefs; i++) {
    if (ds[i].slot == XI_NOSLOT) {
      if (ds[i].nslots != 0) return 0;
    } else if (ds[i].slot >= xi->framesize ||
	       ds[i].nslots > xi->framesize - ds[i].slot) {
      return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn ||
	bl->first_pred > xi->npreds ||
	bl->npreds > xi->npreds - bl->first_pred ||
	bl->nphis > XI_M11_MAX_PHIS ||
	(uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	bl->nsucc > 2)
      return 0;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ[e] >= xi->nblocks) return 0;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= xi->ndefs || p->slot >= xi->framesize ||
	  ds[p->def].slot != p->slot || ds[p->def].nslots != 1 ||
	  p->nargs != bl->npreds ||
	  p->arg_first > xi->nphiargs ||
	  (uint64_t)p->nargs > xi->nphiargs - p->arg_first)
	return 0;
      for (k = 0; k < p->nargs; k++)
	if (phiargs[p->arg_first + k] >= xi->ndefs) return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in = &insns[idx];
      const XIM11OpMeta *om = &ops[idx];
      uint32_t commit = XI_NO_EFFECT_PC;
      if (om->op != in->op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc ||
	  om->guard_mask != xi_m11_expected_guard(in->op) ||
	  !xi_m11_op_admitted(in->op) ||
	  in->srcpc >= xi->proto_sizebc)
	return 0;
      switch (in->op) {
      case XI_OP_PARAM:
	if (in->def >= xi->ndefs || in->imm >= xi->numparams ||
	    in->imm >= xi->framesize) return 0;
	break;
      case XI_OP_CONST:
	if (in->def >= xi->ndefs || in->imm >= xi->nconsts ||
	    (consts[in->imm].tag != XI_C_NIL &&
	     consts[in->imm].tag != XI_C_FALSE &&
	     consts[in->imm].tag != XI_C_TRUE &&
	     consts[in->imm].tag != XI_C_NUM)) return 0;
	break;
      case XI_OP_MOV: case XI_OP_NOT:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_UNM:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
      case XI_OP_EQ: case XI_OP_NE:
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) return 0;
	break;
      case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	if (in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_TGETV:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0) return 0;
	break;
      case XI_OP_TGETB:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->imm > 0xffu || in->srcpc == 0) return 0;
	break;
      case XI_OP_TSETV:
	if (in->a >= xi->ndefs || in->b >= xi->ndefs ||
	    in->imm >= xi->ndefs || in->srcpc == 0) return 0;
	break;
      case XI_OP_TSETB:
	if (in->a >= xi->ndefs || in->b >= xi->ndefs ||
	    in->imm > 0xffu || in->srcpc == 0) return 0;
	break;
      case XI_OP_RET1:
	if (in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_RETN:
	if (in->imm < 2 || in->imm > 256 || in->imm > xi->framesize ||
	    in->a > xi->nopargs ||
	    (uint64_t)in->a + in->imm > xi->nopargs) return 0;
	for (k = 0; k < in->imm; k++)
	  if (opargs[in->a + k] >= xi->ndefs) return 0;
	break;
      default:
	break;
      }
      if (in->op == XI_OP_TSETV || in->op == XI_OP_TSETB) {
	if (om->effect_class != XI_M11_FX_TABLE_STORE ||
	    in->srcpc + 1 >= xi->proto_sizebc)
	  return 0;
	commit = in->srcpc + 1;
	if (neffects == 0 || commit < first_commit) first_commit = commit;
	neffects++;
      } else if (in->op == XI_OP_RET0 || in->op == XI_OP_RET1 ||
		 in->op == XI_OP_RETN) {
	if (om->effect_class != XI_M11_FX_RETURN ||
	    om->resume_pc == 0 || om->resume_pc >= xi->proto_sizebc)
	  return 0;
      } else if (om->effect_class != XI_M11_FX_NONE) {
	return 0;
      }
      if (om->commit_pc != commit) return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ_pred[e] >= blocks[bl->succ[e]].npreds) return 0;
  }
  if (meta->neffects != neffects ||
      meta->first_effect_commit_pc != first_commit)
    return 0;
  return 1;
}

static uint16_t xi_m11s2_expected_guard(uint32_t op)
{
  switch (op) {
  case XI_OP_TGETV:
    return XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_KEY|XI_M11_G_STRKEY;
  case XI_OP_TGETS:
    return XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_STR;
  case XI_OP_TGETB:
    return XI_M11_G_TAB|XI_M11_G_META;
  case XI_OP_TSETV:
    return XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_KEY|XI_M11_G_STRKEY|
	   XI_M11_G_EXIST|XI_M11_G_SCALARVAL;
  case XI_OP_TSETS:
    return XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_EXIST|
	   XI_M11_G_STR|XI_M11_G_SCALARVAL;
  case XI_OP_TSETB:
    return XI_M11_G_TAB|XI_M11_G_META|XI_M11_G_EXIST|
	   XI_M11_G_SCALARVAL;
  case XI_OP_GETUPVAL:
    return XI_M11_G_UPVAL;
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
  case XI_OP_DIV: case XI_OP_MOD:
  case XI_OP_UNM:
    return XI_M11_G_NUM;
  case XI_OP_EQ: case XI_OP_NE:
    return XI_M11_G_PRIM;
  case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
    return XI_M11_G_NUM|XI_M11_G_STRCMP;
  default:
    return 0;
  }
}

static int xi_m11s2_op_admitted(uint32_t op)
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
  case XI_OP_GETUPVAL:
  case XI_OP_RET0: case XI_OP_RET1: case XI_OP_RETN:
    return 1;
  default:
    return 0;
  }
}

static int xi_m11s2_meta_preflight(GCproto *pt, const LXIR *xi,
				   const XIM11Meta *meta,
				   const XIBlock *blocks, const XIInsn *insns,
				   const XIPhi *phis, const uint32_t *phiargs,
				   const XIConst *consts, const uint32_t *opargs,
				   const XIM11OpMeta *ops)
{
  uint32_t i, j, k, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  uint64_t live[4] = { 0, 0, 0, 0 };
  const XIDefSlot *ds = xi_defslots(xi);
  if (!pt || xi->proto_sizebc != (uint32_t)pt->sizebc ||
      xi->entry >= xi->nblocks || xi->ndefs > XI_M11_MAX_DEFS ||
      xi->framesize > 255 || xi->ndefslots != xi->ndefs || !ds)
    return 0;
  for (i = 0; i < xi->framesize && i < 256; i++)
    live[i >> 6] |= (uint64_t)1 << (i & 63);
  if (memcmp(meta->live_mask, live, sizeof(live)) != 0)
    return 0;
  for (i = 0; i < xi->ndefs; i++) {
    if (ds[i].slot == XI_NOSLOT) {
      if (ds[i].nslots != 0) return 0;
    } else if (ds[i].slot >= xi->framesize ||
	       ds[i].nslots > xi->framesize - ds[i].slot) {
      return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn ||
	bl->first_pred > xi->npreds ||
	bl->npreds > xi->npreds - bl->first_pred ||
	bl->nphis > XI_M11_MAX_PHIS ||
	(uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	bl->nsucc > 2)
      return 0;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ[e] >= xi->nblocks) return 0;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= xi->ndefs || p->slot >= xi->framesize ||
	  ds[p->def].slot != p->slot || ds[p->def].nslots != 1 ||
	  p->nargs != bl->npreds ||
	  p->arg_first > xi->nphiargs ||
	  (uint64_t)p->nargs > xi->nphiargs - p->arg_first)
	return 0;
      for (k = 0; k < p->nargs; k++)
	if (phiargs[p->arg_first + k] >= xi->ndefs) return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in = &insns[idx];
      const XIM11OpMeta *om = &ops[idx];
      uint32_t commit = XI_NO_EFFECT_PC;
      if (om->op != in->op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc ||
	  om->guard_mask != xi_m11s2_expected_guard(in->op) ||
	  !xi_m11s2_op_admitted(in->op) ||
	  in->srcpc >= xi->proto_sizebc)
	return 0;
      switch (in->op) {
      case XI_OP_PARAM:
	if (in->def >= xi->ndefs || in->imm >= xi->numparams ||
	    in->imm >= xi->framesize) return 0;
	break;
      case XI_OP_CONST:
	if (in->def >= xi->ndefs || in->imm >= xi->nconsts) return 0;
	if (consts[in->imm].tag == XI_C_STR) {
	  if (!xi_m11s2_str_idx_ok(pt, consts[in->imm].idx)) return 0;
	} else if (consts[in->imm].tag != XI_C_NIL &&
		   consts[in->imm].tag != XI_C_FALSE &&
		   consts[in->imm].tag != XI_C_TRUE &&
		   consts[in->imm].tag != XI_C_NUM) {
	  return 0;
	}
	break;
      case XI_OP_MOV: case XI_OP_NOT:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_UNM:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
      case XI_OP_EQ: case XI_OP_NE:
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) return 0;
	break;
      case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	if (in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_GETUPVAL:
	if (in->def >= xi->ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->a != XI_NODEF || in->b != XI_NODEF) return 0;
	break;
      case XI_OP_TGETV:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0) return 0;
	break;
      case XI_OP_TGETS:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    !xi_m11s2_str_idx_ok(pt, in->imm) || in->srcpc == 0) return 0;
	break;
      case XI_OP_TGETB:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->imm > 0xffu || in->srcpc == 0) return 0;
	break;
      case XI_OP_TSETV:
	if (in->a >= xi->ndefs || in->b >= xi->ndefs ||
	    in->imm >= xi->ndefs || in->srcpc == 0) return 0;
	break;
      case XI_OP_TSETS:
	if (in->a >= xi->ndefs || in->b >= xi->ndefs ||
	    !xi_m11s2_str_idx_ok(pt, in->imm) || in->srcpc == 0) return 0;
	break;
      case XI_OP_TSETB:
	if (in->a >= xi->ndefs || in->b >= xi->ndefs ||
	    in->imm > 0xffu || in->srcpc == 0) return 0;
	break;
      case XI_OP_RET1:
	if (in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_RETN:
	if (in->imm < 2 || in->imm > 256 || in->imm > xi->framesize ||
	    in->a > xi->nopargs ||
	    (uint64_t)in->a + in->imm > xi->nopargs) return 0;
	for (k = 0; k < in->imm; k++)
	  if (opargs[in->a + k] >= xi->ndefs) return 0;
	break;
      default:
	break;
      }
      if (in->op == XI_OP_TSETV || in->op == XI_OP_TSETS ||
	  in->op == XI_OP_TSETB) {
	if (om->effect_class != XI_M11_FX_TABLE_STORE ||
	    in->srcpc + 1 >= xi->proto_sizebc)
	  return 0;
	commit = in->srcpc + 1;
	if (neffects == 0 || commit < first_commit) first_commit = commit;
	neffects++;
      } else if (in->op == XI_OP_RET0 || in->op == XI_OP_RET1 ||
		 in->op == XI_OP_RETN) {
	if (om->effect_class != XI_M11_FX_RETURN ||
	    om->resume_pc == 0 || om->resume_pc >= xi->proto_sizebc)
	  return 0;
      } else if (om->effect_class != XI_M11_FX_NONE) {
	return 0;
      }
      if (om->commit_pc != commit) return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ_pred[e] >= blocks[bl->succ[e]].npreds) return 0;
  }
  if (meta->neffects != neffects ||
      meta->first_effect_commit_pc != first_commit)
    return 0;
  return 1;
}

static uint16_t xi_m12s1_expected_guard(uint32_t op)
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

static int xi_m12s1_op_admitted(uint32_t op)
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

static int xi_m12_slot_ok(const LXIR *xi, const XIDefSlot *ds,
			  uint32_t def, uint32_t slot)
{
  if (def >= xi->ndefs || def >= xi->ndefslots) return 0;
  return ds[def].slot == slot && ds[def].nslots == 1;
}

static int xi_m12s1_meta_preflight(lua_State *L, GCproto *pt,
				   const LXIR *xi, const XIM12Meta *meta,
				   const XIBlock *blocks, const XIInsn *insns,
				   const XIPhi *phis, const uint32_t *phiargs,
				   const XIConst *consts, const uint32_t *opargs,
				   const XIM12OpMeta *ops)
{
  uint32_t i, j, k, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  uint64_t live[4] = { 0, 0, 0, 0 };
  const XIDefSlot *ds = xi_defslots(xi);
  if (!L || !pt || !xi || !meta || !blocks || !insns || !ops || !ds ||
      xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      xi->proto_sizebc != (uint32_t)pt->sizebc ||
      meta->magic != XI_M12_META_MAGIC ||
      meta->ninsns != xi->ninsns || meta->ndefs != xi->ndefs ||
      meta->framesize != xi->framesize ||
      meta->numparams != xi->numparams ||
      meta->nblocks != xi->nblocks ||
      meta->total_size != (uint32_t)(sizeof(XIM12Meta) +
				     (size_t)xi->ninsns * sizeof(XIM12OpMeta)) ||
      xi->entry >= xi->nblocks || xi->ndefs > XI_M12_MAX_DEFS ||
      xi->framesize > 255 || xi->framesize < xi->numparams ||
      xi->ndefslots != xi->ndefs)
    return 0;
  for (i = 0; i < xi->framesize && i < 256; i++)
    live[i >> 6] |= (uint64_t)1 << (i & 63);
  if (memcmp(meta->live_mask, live, sizeof(live)) != 0)
    return 0;
  for (i = 0; i < xi->ndefs; i++) {
    if (ds[i].slot == XI_NOSLOT) {
      if (ds[i].nslots != 0) return 0;
    } else if (ds[i].slot >= xi->framesize ||
	       ds[i].nslots > xi->framesize - ds[i].slot) {
      return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn ||
	bl->first_pred > xi->npreds ||
	bl->npreds > xi->npreds - bl->first_pred ||
	bl->nphis > XI_M12_MAX_PHIS ||
	(uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	bl->nsucc > 2)
      return 0;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ[e] >= xi->nblocks) return 0;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= xi->ndefs || p->slot >= xi->framesize ||
	  ds[p->def].slot != p->slot || ds[p->def].nslots != 1 ||
	  p->nargs != bl->npreds ||
	  p->arg_first > xi->nphiargs ||
	  (uint64_t)p->nargs > xi->nphiargs - p->arg_first)
	return 0;
      for (k = 0; k < p->nargs; k++)
	if (phiargs[p->arg_first + k] >= xi->ndefs) return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in = &insns[idx];
      const XIM12OpMeta *om = &ops[idx];
      BCIns norm_ins;
      BCOp bcop_op;
      uint32_t commit = XI_NO_EFFECT_PC;
      if (om->op != in->op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc ||
	  om->guard_mask != xi_m12s1_expected_guard(in->op) ||
	  !xi_m12s1_op_admitted(in->op) ||
	  in->srcpc >= xi->proto_sizebc)
	return 0;
      norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
      bcop_op = bc_op(norm_ins);
      switch (in->op) {
      case XI_OP_PARAM:
	if (in->def >= xi->ndefs || in->imm >= xi->numparams ||
	    in->imm >= xi->framesize) return 0;
	break;
      case XI_OP_CONST:
	if (in->def >= xi->ndefs || in->imm >= xi->nconsts) return 0;
	if (consts[in->imm].tag == XI_C_STR) {
	  if (!xi_m12s1_str_idx_ok(pt, consts[in->imm].idx)) return 0;
	} else if (consts[in->imm].tag != XI_C_NIL &&
		   consts[in->imm].tag != XI_C_FALSE &&
		   consts[in->imm].tag != XI_C_TRUE &&
		   consts[in->imm].tag != XI_C_NUM) {
	  return 0;
	}
	break;
      case XI_OP_MOV: case XI_OP_NOT: case XI_OP_UNM:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
      case XI_OP_EQ: case XI_OP_NE:
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) return 0;
	break;
      case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	if (in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_BR:
	break;
      case XI_OP_GETUPVAL:
	if (in->def >= xi->ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->a != XI_NODEF || in->b != XI_NODEF ||
	    bcop_op != BC_UGET) return 0;
	break;
      case XI_OP_TGETV:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0 ||
	    bcop_op != BC_TGETV ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	break;
      case XI_OP_TGETS:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TGETS ||
	    !xi_m12s1_str_idx_ok(pt, in->imm) ||
	    in->imm != bc_c(norm_ins) ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	break;
      case XI_OP_TGETB:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TGETB ||
	    in->imm > 0xffu || in->imm != bc_c(norm_ins) ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	break;
      case XI_OP_TSETV:
	if (in->def != XI_NODEF || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->imm >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TSETV) return 0;
	commit = in->srcpc + 1;
	break;
      case XI_OP_TSETS:
	if (in->def != XI_NODEF || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0 ||
	    bcop_op != BC_TSETS || !xi_m12s1_str_idx_ok(pt, in->imm) ||
	    in->imm != bc_c(norm_ins)) return 0;
	commit = in->srcpc + 1;
	break;
      case XI_OP_TSETB:
	if (in->def != XI_NODEF || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0 ||
	    bcop_op != BC_TSETB || in->imm > 0xffu ||
	    in->imm != bc_c(norm_ins)) return 0;
	commit = in->srcpc + 1;
	break;
      case XI_OP_TNEW:
	if (in->def >= xi->ndefs || in->a != XI_NODEF ||
	    in->b != XI_NODEF || in->srcpc == 0 || bcop_op != BC_TNEW ||
	    in->imm > 0xffffu || in->imm != bc_d(norm_ins) ||
	    XI_TNEW_ASIZE(in->imm) > LJ_MAX_ASIZE ||
	    XI_TNEW_HBITS(in->imm) > LJ_MAX_HBITS ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	commit = in->srcpc + 1;
	break;
      case XI_OP_TDUP:
	if (in->def >= xi->ndefs || in->a != XI_NODEF ||
	    in->b != XI_NODEF || in->srcpc == 0 || bcop_op != BC_TDUP ||
	    !xi_m12s1_tab_idx_ok(pt, in->imm) ||
	    in->imm != bc_d(norm_ins) ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	commit = in->srcpc + 1;
	break;
      case XI_OP_RET0:
	if (bcop_op != BC_RET0 || in->srcpc == 0) return 0;
	commit = in->srcpc;
	break;
      case XI_OP_RET1:
	if (in->a >= xi->ndefs || bcop_op != BC_RET1 ||
	    in->srcpc == 0) return 0;
	commit = in->srcpc;
	break;
      case XI_OP_RETN:
	if (in->def != XI_NODEF || in->imm < 2 || in->imm > 256 ||
	    in->imm > xi->framesize || in->a > xi->nopargs ||
	    (uint64_t)in->a + in->imm > xi->nopargs ||
	    bcop_op != BC_RET || in->srcpc == 0) return 0;
	for (k = 0; k < in->imm; k++)
	  if (opargs[in->a + k] >= xi->ndefs) return 0;
	commit = in->srcpc;
	break;
      default:
	return 0;
      }
      if (in->op == XI_OP_TNEW || in->op == XI_OP_TDUP) {
	if (om->effect_class != XI_M12_FX_ALLOC ||
	    commit >= xi->proto_sizebc) return 0;
	if (neffects == 0 || commit < first_commit) first_commit = commit;
	neffects++;
      } else if (in->op == XI_OP_TSETV || in->op == XI_OP_TSETS ||
		 in->op == XI_OP_TSETB) {
	if (om->effect_class != XI_M12_FX_TABLE_STORE ||
	    commit >= xi->proto_sizebc) return 0;
	if (neffects == 0 || commit < first_commit) first_commit = commit;
	neffects++;
      } else if (in->op == XI_OP_RET0 || in->op == XI_OP_RET1 ||
		 in->op == XI_OP_RETN) {
	if (om->effect_class != XI_M12_FX_RETURN ||
	    om->resume_pc != in->srcpc || om->resume_pc == 0 ||
	    om->resume_pc >= xi->proto_sizebc) return 0;
      } else if (om->effect_class != XI_M12_FX_NONE) {
	return 0;
      }
      if (om->commit_pc != commit) return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ_pred[e] >= blocks[bl->succ[e]].npreds) return 0;
  }
  if (meta->neffects != neffects ||
      meta->first_effect_commit_pc != first_commit)
    return 0;
  return 1;
}

/* -- M12-S1 whole-function entry execution ------------------------------- */

static int xi_m12s1_store_def(lua_State *L, const LXIR *xi, TValue *base,
			      TValue *slots, uint32_t def, const TValue *val)
{
  const XIDefSlot *ds;
  uint32_t k;
  if (def >= xi->ndefs || def >= xi->ndefslots) return 0;
  ds = &xi_defslots(xi)[def];
  if (ds->slot == XI_NOSLOT || ds->nslots == 0) {
    /* Missing-slot defs can only be non-GC temporaries or prototype-rooted
    ** string constants produced for comparison lowering. Other GC values
    ** without a frame slot fail closed before any effect. */
    return !tvisgcv(val) || tvisstr(val);
  }
  if (ds->slot >= xi->framesize ||
      ds->nslots > xi->framesize - ds->slot)
    return 0;
  for (k = 0; k < ds->nslots; k++) {
    copyTV(L, &slots[ds->slot + k], val);
    copyTV(L, &base[ds->slot + k], val);
  }
  return 1;
}

static LJ_AINLINE void xi_m12s1_fill_frame(lua_State *L, TValue *base,
					   TValue *slots, uint32_t framesize)
{
  xi_m11_materialize(L, base, slots, framesize);
  L->base = base;
  L->top = base + framesize;
}

static void xi_m12s1_set_exact_pc(lua_State *L, GCproto *pt, uint32_t srcpc,
				  const BCIns **oldpc, int *has_cf)
{
  void *cf = cframe_raw(L->cframe);
  *oldpc = NULL;
  *has_cf = 0;
  if (cf) {
    *oldpc = cframe_pc(cf);
    *has_cf = 1;
    setcframe_pc(cf, &proto_bc(pt)[srcpc + 1]);
  }
}

static void xi_m12s1_restore_pc(lua_State *L, const BCIns *oldpc, int has_cf)
{
  if (has_cf) {
    void *cf = cframe_raw(L->cframe);
    if (cf) setcframe_pc(cf, oldpc);
  }
}

static int xi_m12s1_alloc_defslot_ok(const LXIR *xi, uint32_t def)
{
  const XIDefSlot *ds;
  if (def >= xi->ndefs || def >= xi->ndefslots) return 0;
  ds = &xi_defslots(xi)[def];
  return ds->slot != XI_NOSLOT && ds->nslots == 1 &&
	 ds->slot < xi->framesize;
}


/* -- M12-S2 v6 metadata guard/preflight -------------------------------- */

static uint16_t xi_m12s2_expected_guard(uint32_t op)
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

static int xi_m12s2_op_admitted(uint32_t op)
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

static int xi_m12s2_slot_covers(const LXIR *xi, const XIDefSlot *ds,
				uint32_t def, uint32_t reg)
{
  if (def >= xi->ndefs || def >= xi->ndefslots) return 0;
  if (ds[def].nslots == 0 || ds[def].slot >= xi->framesize ||
      ds[def].nslots > xi->framesize - ds[def].slot)
    return 0;
  return reg >= ds[def].slot &&
	 (uint64_t)reg < (uint64_t)ds[def].slot + (uint64_t)ds[def].nslots;
}

static int xi_m12s2_meta_preflight(lua_State *L, GCproto *pt,
				   const LXIR *xi, const XIM12S2Meta *meta,
				   const XIBlock *blocks, const XIInsn *insns,
				   const XIPhi *phis, const uint32_t *phiargs,
				   const XIConst *consts, const uint32_t *opargs,
				   const XIM12S2OpMeta *ops)
{
  uint32_t i, j, k, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  uint64_t live[4] = { 0, 0, 0, 0 };
  const XIDefSlot *ds = xi_defslots(xi);
  if (!L || !pt || !xi || !meta || !blocks || !insns || !ops || !ds ||
      xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V6 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      (xi->flags & ~(XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) != 0 ||
      xi->proto_sizebc != (uint32_t)pt->sizebc ||
      xi->proto_sizekgc != (uint32_t)pt->sizekgc ||
      xi->numparams != (uint32_t)pt->numparams ||
      xi->framesize != (uint32_t)pt->framesize ||
      meta->magic != XI_M12S2_META_MAGIC ||
      meta->ninsns != xi->ninsns || meta->ndefs != xi->ndefs ||
      meta->framesize != xi->framesize ||
      meta->numparams != xi->numparams ||
      meta->nblocks != xi->nblocks ||
      meta->total_size != (uint32_t)(sizeof(XIM12S2Meta) +
				     (size_t)xi->ninsns * sizeof(XIM12S2OpMeta)) ||
      xi->entry >= xi->nblocks || xi->ndefs > XI_M12S2_MAX_DEFS ||
      xi->framesize > 255 || xi->framesize < xi->numparams ||
      xi->ndefslots != xi->ndefs)
    return 0;
  for (i = 0; i < xi->framesize && i < 256; i++)
    live[i >> 6] |= (uint64_t)1 << (i & 63);
  if (memcmp(meta->live_mask, live, sizeof(live)) != 0)
    return 0;
  for (i = 0; i < xi->ndefs; i++) {
    if (ds[i].slot == XI_NOSLOT) {
      if (ds[i].nslots != 0) return 0;
    } else if (ds[i].slot >= xi->framesize ||
	       ds[i].nslots > xi->framesize - ds[i].slot) {
      return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn ||
	bl->first_pred > xi->npreds ||
	bl->npreds > xi->npreds - bl->first_pred ||
	bl->nphis > XI_M12S2_MAX_PHIS ||
	(uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	bl->nsucc > 2)
      return 0;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ[e] >= xi->nblocks) return 0;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= xi->ndefs || p->slot >= xi->framesize ||
	  !xi_m12_slot_ok(xi, ds, p->def, p->slot) ||
	  p->nargs != bl->npreds ||
	  p->arg_first > xi->nphiargs ||
	  (uint64_t)p->nargs > xi->nphiargs - p->arg_first)
	return 0;
      for (k = 0; k < p->nargs; k++)
	if (phiargs[p->arg_first + k] >= xi->ndefs) return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in = &insns[idx];
      const XIM12S2OpMeta *om = &ops[idx];
      BCIns norm_ins;
      BCOp bcop_op;
      uint32_t commit = XI_NO_EFFECT_PC;
      if (om->op != in->op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc ||
	  om->guard_mask != xi_m12s2_expected_guard(in->op) ||
	  !xi_m12s2_op_admitted(in->op) ||
	  in->srcpc >= xi->proto_sizebc)
	return 0;
      norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
      bcop_op = bc_op(norm_ins);
      switch (in->op) {
      case XI_OP_PARAM:
	if (in->def >= xi->ndefs || in->imm >= xi->numparams ||
	    in->imm >= xi->framesize ||
	    !xi_m12_slot_ok(xi, ds, in->def, in->imm)) return 0;
	break;
      case XI_OP_CONST:
	if (in->def >= xi->ndefs || in->imm >= xi->nconsts) return 0;
	if (consts[in->imm].tag == XI_C_STR) {
	  if (!xi_m12s1_str_idx_ok(pt, consts[in->imm].idx)) return 0;
	} else if (consts[in->imm].tag != XI_C_NIL &&
		   consts[in->imm].tag != XI_C_FALSE &&
		   consts[in->imm].tag != XI_C_TRUE &&
		   consts[in->imm].tag != XI_C_NUM) {
	  return 0;
	}
	break;
      case XI_OP_MOV: case XI_OP_NOT: case XI_OP_UNM:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
      case XI_OP_EQ: case XI_OP_NE:
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs) return 0;
	break;
      case XI_OP_BR:
	if (in->def != XI_NODEF) return 0;
	break;
      case XI_OP_BRTRUE: case XI_OP_BRFALSE:
	if (in->def != XI_NODEF || in->a >= xi->ndefs) return 0;
	break;
      case XI_OP_GETUPVAL:
	if (in->def >= xi->ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->a != XI_NODEF || in->b != XI_NODEF ||
	    bcop_op != BC_UGET) return 0;
	if (!xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	break;
      case XI_OP_TGETV:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->b >= xi->ndefs || in->srcpc == 0 ||
	    bcop_op != BC_TGETV ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	break;
      case XI_OP_TGETS:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TGETS ||
	    !xi_m12s1_str_idx_ok(pt, in->imm) ||
	    in->imm != bc_c(norm_ins) ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	break;
      case XI_OP_TGETB:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->srcpc == 0 || bcop_op != BC_TGETB ||
	    in->imm > 0xffu || in->imm != bc_c(norm_ins) ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	break;
      case XI_OP_LEN:
	if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	    in->a == in->def || in->b >= xi->framesize ||
	    in->imm != 0 || in->srcpc == 0 || bcop_op != BC_LEN ||
	    bc_d(norm_ins) != in->b ||
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins)) ||
	    !xi_m12s2_slot_covers(xi, ds, in->a, in->b)) return 0;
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
	    !xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins)))
	  return 0;
	for (ak = 0; ak < in->imm; ak++) {
	  uint32_t ad = opargs[in->a + ak];
	  if (ad >= xi->ndefs || ad == in->def ||
	      !xi_m12s2_slot_covers(xi, ds, ad, in->b + ak))
	    return 0;
	}
	if (in->srcpc + 1 >= xi->proto_sizebc) return 0;
	commit = in->srcpc + 1;
	break;
	}
      case XI_OP_RET0:
	if (in->def != XI_NODEF || bcop_op != BC_RET0 || in->srcpc == 0)
	  return 0;
	commit = in->srcpc;
	break;
      case XI_OP_RET1:
	if (in->def != XI_NODEF || in->a >= xi->ndefs ||
	    bcop_op != BC_RET1 || in->srcpc == 0) return 0;
	commit = in->srcpc;
	break;
      case XI_OP_RETN:
	if (in->def != XI_NODEF || in->b != XI_NODEF ||
	    in->imm < 2 || in->imm > 256 || in->imm > xi->framesize ||
	    in->a > xi->nopargs ||
	    (uint64_t)in->a + in->imm > xi->nopargs ||
	    bcop_op != BC_RET || in->srcpc == 0) return 0;
	for (k = 0; k < in->imm; k++)
	  if (opargs[in->a + k] >= xi->ndefs) return 0;
	commit = in->srcpc;
	break;
      default:
	return 0;
      }
      if (in->op == XI_OP_CAT) {
	if (om->effect_class != XI_M12S2_FX_CAT ||
	    commit == XI_NO_EFFECT_PC || commit >= xi->proto_sizebc) return 0;
	if (neffects == 0 || commit < first_commit) first_commit = commit;
	neffects++;
      } else if (in->op == XI_OP_RET0 || in->op == XI_OP_RET1 ||
		 in->op == XI_OP_RETN) {
	if (commit >= xi->proto_sizebc) return 0;
	if (om->effect_class != XI_M12S2_FX_RETURN ||
	    om->resume_pc != in->srcpc || om->resume_pc == 0 ||
	    om->resume_pc >= xi->proto_sizebc) return 0;
      } else if (om->effect_class != XI_M12S2_FX_NONE) {
	return 0;
      }
      if (om->commit_pc != commit) return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ_pred[e] >= blocks[bl->succ[e]].npreds) return 0;
  }
  if (meta->neffects != neffects ||
      meta->first_effect_commit_pc != first_commit)
    return 0;
  return 1;
}

#define XI_M12S2_STR_MAXCOLL 32u
#define XI_M12S2_MAX_TLEN 0xffffffffu

static int xi_m12s2_strtab_guard(global_State *g)
{
  MSize mask, bi;
  if (!g || !g->str.tab || g->str.num > g->str.mask) return 0;
  mask = g->str.mask;
  if (mask >= (MSize)(LJ_MAX_STRTAB - 1)) return 0;
  for (bi = 0; ; bi++) {
    uintptr_t u = gcrefu(g->str.tab[bi]);
    if (!(u & (uintptr_t)1)) {
      GCobj *o = (GCobj *)(u & ~(uintptr_t)1);
      uint32_t n = 0;
      StrHash hs[XI_M12S2_STR_MAXCOLL];
      MSize ls[XI_M12S2_STR_MAXCOLL];
      while (o) {
	GCstr *s = gco2str(o);
	if (n >= XI_M12S2_STR_MAXCOLL) return 0;
	hs[n] = s->hash;
	ls[n] = s->len;
	n++;
	o = gcnext(o);
      }
      if (n) {
	uint32_t a, b, best = 0;
	for (a = 0; a < n; a++) {
	  uint32_t c = 0;
	  for (b = 0; b < n; b++)
	    if (hs[a] == hs[b] && ls[a] == ls[b]) c++;
	  if (c > best) best = c;
	}
	if ((uint64_t)n + (uint64_t)best >
	    (uint64_t)XI_M12S2_STR_MAXCOLL)
	  return 0;
      }
    }
    if (bi == mask) break;
  }
  return 1;
}

static int xi_m12s2_tmpbuf_guard(global_State *g, uint64_t tlen,
				 uint64_t *out_tmp_delta)
{
  SBuf *sb = &g->tmpbuf;
  GCSize flag = sbufflag(sb);
  char *b = sb->b, *e = sb->e, *w = sb->w;
  uint64_t osz, nsz, tmp_delta;
  if ((flag & (GCSize)SBUF_MASK_FLAG) != 0) return 0;
  if (b == NULL) {
    if (e != NULL || w != NULL) return 0;
    osz = 0;
  } else {
    uintptr_t ub = (uintptr_t)b, ue = (uintptr_t)e, uw = (uintptr_t)w;
    if (e == NULL || w == NULL || uw < ub || uw > ue) return 0;
    osz = (uint64_t)(ue - ub);
    if (osz == 0 || osz > (uint64_t)LJ_MAX_BUF ||
	osz > (uint64_t)XI_M12S2_MAX_TLEN)
      return 0;
  }
  if (tlen > (uint64_t)LJ_MAX_BUF ||
      tlen > (uint64_t)XI_M12S2_MAX_TLEN || tlen > (uint64_t)LJ_MAX_MEM32)
    return 0;
  nsz = osz < (uint64_t)LJ_MIN_SBUF ? (uint64_t)LJ_MIN_SBUF : osz;
  while (nsz < tlen) {
    if (nsz > ((uint64_t)LJ_MAX_BUF >> 1)) {
      nsz = (uint64_t)LJ_MAX_BUF;
      break;
    }
    nsz += nsz;
  }
  if (nsz > (uint64_t)LJ_MAX_BUF) nsz = (uint64_t)LJ_MAX_BUF;
  if (tlen > nsz || nsz > (uint64_t)LJ_MAX_ALLOC ||
      nsz > (uint64_t)LJ_MAX_MEM)
    return 0;
  tmp_delta = (tlen > osz) ? (nsz - osz) : 0;
  *out_tmp_delta = tmp_delta;
  return 1;
}

static int xi_m12s2_cat_guard(lua_State *L, uint64_t tlen,
			      uint64_t *out_max_delta)
{
  global_State *g = G(L);
  uint64_t tmp_delta = 0, str_max, max_delta;
  if (!g) return 0;
  if (g->gc.gc_busy != 0 || g->gc.alloclimit != 0 ||
      g->gc.limit_pending != 0 || g->gc.limit_busy != 0 ||
      g->gc.limit_suspend != 0 || g->gc.limit_bypass != 0 ||
      (int)g->gc.state > (int)GCSatomic)
    return 0;
  if (tlen >= (uint64_t)LJ_MAX_STR ||
      tlen > (uint64_t)LJ_MAX_BUF ||
      tlen > (uint64_t)XI_M12S2_MAX_TLEN ||
      tlen > (uint64_t)LJ_MAX_MEM32)
    return 0;
  if (!xi_m12s2_strtab_guard(g)) return 0;
  if (!xi_m12s2_tmpbuf_guard(g, tlen, &tmp_delta)) return 0;
  str_max = (uint64_t)lj_str_size((MSize)tlen);
  if (str_max > (uint64_t)LJ_MAX_ALLOC ||
      tmp_delta > (uint64_t)LJ_MAX_MEM ||
      str_max > (uint64_t)LJ_MAX_MEM ||
      tmp_delta > (uint64_t)LJ_MAX_MEM - str_max)
    return 0;
  max_delta = tmp_delta + str_max;
  if (max_delta > (uint64_t)LJ_MAX_MEM ||
      g->gc.total > (uint64_t)LJ_MAX_MEM - max_delta)
    return 0;
  if (g->gc.total >= g->gc.threshold ||
      max_delta >= (uint64_t)g->gc.threshold)
    return 0;
  if (g->gc.total >= (uint64_t)g->gc.threshold - max_delta)
    return 0;
  *out_max_delta = max_delta;
  return 1;
}

static int xi_m12s2_entry_run(lua_State *L, TValue *base, GCfunc *fn,
			      GCproto *pt, LXIR *xi)
{
  XIM12S2Entry *ent;
  XIM12S2Meta *meta;
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs;
  const XIConst *consts;
  const uint32_t *opargs;
  XIM12S2OpMeta *ops;
  const XIDefSlot *ds;
  TValue vals[XI_M12S2_MAX_DEFS];
  TValue slots[256];
  TValue phitmp[XI_M12S2_MAX_PHIS];
  global_State *g;
  const BCIns *saved_oldpc = NULL;
  int saved_has_cf = 0;
  uint32_t bcur, predidx, i, j, ndefs, framesize;
  uint32_t last_pc = 1, resume_pc = 1;
  int had_effect = 0;
  if (!L || !base || !fn || !isluafunc(fn) || !pt || !xi) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if ((xi->flags & (XI_F_M11_ENTRY | XI_F_M11S2_ENTRY |
		    XI_F_M12S1_ENTRY)) ||
      !(xi->flags & XI_F_M12S2_ENTRY)) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  ent = xi_m12s2_find(pt, xi);
  if (!ent) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  g = G(L);
  if (g->hookmask || g->userhookmask || g->bpactive ||
#if LJ_HASJIT
      G2J(g)->state != LJ_TRACE_IDLE || tvref(g->jit_base) != NULL ||
#endif
      L != mainthread(g)) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if (g->gc.gc_busy != 0 || g->gc.alloclimit != 0 ||
      g->gc.limit_pending != 0 || g->gc.limit_busy != 0 ||
      g->gc.limit_suspend != 0 || g->gc.limit_bypass != 0 ||
      (int)g->gc.state > (int)GCSatomic) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP)) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  meta = ent->meta;
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V6 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      !meta || meta->magic != XI_M12S2_META_MAGIC ||
      meta->ninsns != xi->ninsns || meta->ndefs != xi->ndefs ||
      meta->framesize != xi->framesize ||
      meta->numparams != xi->numparams ||
      meta->nblocks != xi->nblocks ||
      xi->ndefs > XI_M12S2_MAX_DEFS || xi->framesize > 255 ||
      meta->total_size != (uint32_t)(sizeof(XIM12S2Meta) +
				(size_t)xi->ninsns * sizeof(XIM12S2OpMeta))) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  phis = xi_phis(xi);
  phiargs = xi_phiargs(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  ops = xi_m12s2_ops(meta);
  ds = xi_defslots(xi);
  ndefs = xi->ndefs;
  framesize = xi->framesize;
  if (!xi_m12s2_meta_preflight(L, pt, xi, meta, blocks, insns, phis,
			       phiargs, consts, opargs, ops)) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  for (i = 0; i < ndefs; i++) setnilV(&vals[i]);
  for (i = 0; i < framesize; i++) setnilV(&slots[i]);
  for (i = 0; i < xi->numparams && i < framesize; i++)
    copyTV(L, &slots[i], &base[i]);
  bcur = xi->entry;
  predidx = 0;
  if (bcur >= xi->nblocks) {
    xi_m12s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  {
    void *cf = cframe_raw(L->cframe);
    saved_oldpc = cf ? cframe_pc(cf) : NULL;
    saved_has_cf = cf != NULL;
  }
  xi_m12s1_fill_frame(L, base, slots, framesize);
  for (;;) {
    const XIBlock *bl;
    uint32_t next_edge = 0;
    if (bcur >= xi->nblocks) {
      resume_pc = last_pc;
      goto m12s2_deopt;
    }
    bl = &blocks[bcur];
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn) {
      resume_pc = last_pc;
      goto m12s2_deopt;
    }
    if (bl->nphis) {
      if (bl->nphis > XI_M12S2_MAX_PHIS ||
	  (uint64_t)bl->first_phi + bl->nphis > xi->nphis) {
	resume_pc = last_pc;
	goto m12s2_deopt;
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	uint32_t arg;
	if ((uint64_t)p->arg_first + predidx >= xi->nphiargs) {
	  resume_pc = last_pc;
	  goto m12s2_deopt;
	}
	arg = phiargs[p->arg_first + predidx];
	if (arg >= ndefs) {
	  resume_pc = last_pc;
	  goto m12s2_deopt;
	}
	phitmp[j] = vals[arg];
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	if (p->def >= ndefs || p->slot >= framesize ||
	    !xi_m12_slot_ok(xi, ds, p->def, p->slot)) {
	  resume_pc = last_pc;
	  goto m12s2_deopt;
	}
	copyTV(L, &vals[p->def], &phitmp[j]);
	if (!xi_m12s1_store_def(L, xi, base, slots, p->def,
				&vals[p->def])) {
	  resume_pc = last_pc;
	  goto m12s2_deopt;
	}
      }
      xi_m12s2_stats.insns += bl->nphis;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in;
      const XIM12S2OpMeta *om;
      uint32_t op, def;
      if (idx >= xi->ninsns) {
	resume_pc = last_pc;
	goto m12s2_deopt;
      }
      in = &insns[idx];
      om = &ops[idx];
      op = in->op;
      def = in->def;
      xi_m12s2_stats.insns++;
      last_pc = in->srcpc;
      if (om->op != op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc ||
	  !xi_m12s2_op_admitted(op)) {
	resume_pc = in->srcpc;
	goto m12s2_deopt;
      }
      switch (op) {
      case XI_OP_PARAM:
	if (def >= ndefs || in->imm >= xi->numparams ||
	    in->imm >= framesize) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	copyTV(L, &vals[def], &base[in->imm]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
      case XI_OP_CONST:
	if (def >= ndefs || in->imm >= xi->nconsts ||
	    (consts[in->imm].tag == XI_C_STR &&
	     !xi_m12s1_str_idx_ok(pt, consts[in->imm].idx)) ||
	    !xi_set_const(L, &vals[def], &consts[in->imm], pt) ||
	    !xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
      case XI_OP_MOV:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	copyTV(L, &vals[def], &vals[in->a]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
      case XI_OP_GETUPVAL: {
	GCobj *uvo;
	GCupval *uv;
	if (def >= ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->imm >= (uint32_t)fn->l.nupvalues ||
	    in->a != XI_NODEF || in->b != XI_NODEF) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	uvo = gcref(fn->l.uvptr[in->imm]);
	if (!uvo) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	uv = gco2uv(uvo);
	copyTV(L, &vals[def], uvval(uv));
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
	}
      case XI_OP_TGETV: {
	cTValue *btv;
	TValue key;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	copyTV(L, &key, &vals[in->b]);
	if (!xi_key_ok(&key)) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	tv = lj_tab_get(L, tabV(btv), &key);
	copyTV(L, &vals[def], tv);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
	}
      case XI_OP_TGETS: {
	cTValue *btv;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs ||
	    !xi_m12s1_str_idx_ok(pt, in->imm) || om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	tv = lj_tab_getstr(tabV(btv), gco2str(xi_kgc(pt, in->imm)));
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
	}
      case XI_OP_TGETB: {
	cTValue *btv;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs || in->imm > 0xffu ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	tv = lj_tab_getint(tabV(btv), (int32_t)in->imm);
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
	}
      case XI_OP_LEN: {
	MSize len;
	if (def >= ndefs || in->a >= ndefs || in->b >= framesize ||
	    in->imm != 0 || in->a == def ||
	    om->effect_class != XI_M12S2_FX_NONE ||
	    om->commit_pc != XI_NO_EFFECT_PC ||
	    om->guard_mask != XI_M12S2_G_LEN ||
	    !xi_m12s2_slot_covers(xi, ds, in->a, in->b) ||
	    !xi_m12s1_alloc_defslot_ok(xi, def)) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	if (tvisstr(&vals[in->a])) {
	  len = strV(&vals[in->a])->len;
	} else if (tvistab(&vals[in->a]) &&
		   tabref(tabV(&vals[in->a])->metatable) == NULL) {
	  len = lj_tab_len(tabV(&vals[in->a]));
	} else {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
#if LJ_DUALNUM
	setintV(&vals[def], (int32_t)len);
#else
	setnumV(&vals[def], (lua_Number)(int32_t)len);
#endif
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	xi_m12s2_stats.len_commits++;
	break;
	}
      case XI_OP_CAT: {
	uint32_t n = in->imm, k, first = in->a;
	uint64_t tlen = 0, max_delta = 0;
	const BCIns *hop;
	int hcf;
	if (def >= ndefs || first > xi->nopargs ||
	    (uint64_t)first + n > xi->nopargs ||
	    n < 2u || n > framesize || in->b >= framesize ||
	    (uint64_t)in->b + n > framesize || in->srcpc == 0 ||
	    in->srcpc + 1 >= xi->proto_sizebc ||
	    om->effect_class != XI_M12S2_FX_CAT ||
	    om->commit_pc != in->srcpc + 1 ||
	    om->guard_mask != XI_M12S2_G_CAT ||
	    !xi_m12s1_alloc_defslot_ok(xi, def)) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	for (k = 0; k < n; k++) {
	  uint32_t ad = opargs[first + k];
	  uint64_t add;
	  cTValue *v;
	  if (ad >= ndefs || ad == def ||
	      !xi_m12s2_slot_covers(xi, ds, ad, in->b + k)) {
	    resume_pc = om->resume_pc;
	    goto m12s2_deopt;
	  }
	  v = &vals[ad];
	  if (tvisstr(v)) {
	    add = (uint64_t)strV(v)->len;
	  } else if (tvisnumber(v)) {
	    add = (uint64_t)STRFMT_MAXBUF_NUM;
	  } else {
	    resume_pc = om->resume_pc;
	    goto m12s2_deopt;
	  }
	  if (add > UINT64_MAX - tlen) {
	    resume_pc = om->resume_pc;
	    goto m12s2_deopt;
	  }
	  tlen += add;
	  if (tlen >= (uint64_t)LJ_MAX_STR ||
	      tlen > (uint64_t)LJ_MAX_BUF ||
	      tlen > (uint64_t)LJ_MAX_MEM32 ||
	      tlen > (uint64_t)XI_M12S2_MAX_TLEN) {
	    resume_pc = om->resume_pc;
	    goto m12s2_deopt;
	  }
	}
	if (!xi_m12s2_cat_guard(L, tlen, &max_delta)) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	(void)max_delta;
	/* Pre-effect guards passed. Materialize exact operands in the rooted
	** Lua frame and set the exact source-PC cframe convention before
	** calling the official helper. */
	for (k = 0; k < n; k++) {
	  uint32_t ad = opargs[first + k];
	  copyTV(L, &slots[in->b + k], &vals[ad]);
	}
	xi_m12s1_fill_frame(L, base, slots, framesize);
	for (k = 0; k < n; k++) {
	  uint32_t ad = opargs[first + k];
	  copyTV(L, &base[in->b + k], &vals[ad]);
	}
	xi_m12s1_set_exact_pc(L, pt, in->srcpc, &hop, &hcf);
	{
	  TValue *res = lj_meta_cat(L, &base[in->b + n - 1],
				    (int)(n - 1));
	  xi_m12s1_restore_pc(L, hop, hcf);
	  if (res != NULL) {
	    /* Unreachable under the operand/GC guards; fail closed. */
	    L->base = base;
	    L->top = base + framesize;
	    resume_pc = om->resume_pc;
	    goto m12s2_deopt;
	  }
	}
	L->base = base;
	L->top = base + framesize;
	/* Snapshot rooted result from base[B] and synchronize exact post-CAT
	** bytecode frame/slots: B=result, B+1..C=operands, then copy result
	** to A last to implement the VM RB->RA copy without replay. */
	copyTV(L, &vals[def], &base[in->b]);
	copyTV(L, &slots[in->b], &vals[def]);
	copyTV(L, &base[in->b], &vals[def]);
	for (k = 1; k < n; k++) {
	  uint32_t ad = opargs[first + k];
	  copyTV(L, &slots[in->b + k], &vals[ad]);
	  copyTV(L, &base[in->b + k], &vals[ad]);
	}
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  had_effect = 1;
	  resume_pc = om->commit_pc;
	  goto m12s2_deopt;
	}
	xi_m12s2_stats.cat_commits++;
	xi_m12s2_stats.effects++;
	had_effect = 1;
	break;
	}
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_m11_arith(L, op, &vals[in->a], &vals[in->b],
			  &vals[def]) ||
	    !xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
      case XI_OP_UNM:
	if (def >= ndefs || in->a >= ndefs ||
	    !tvisnumber(&vals[in->a])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
#if LJ_DUALNUM
	if (tvisint(&vals[in->a])) {
	  int32_t v = intV(&vals[in->a]);
	  if (v == 0)
	    setnumV(&vals[def], -0.0);
	  else if (v == -2147483647 - 1)
	    setnumV(&vals[def], 2147483648.0);
	  else
	    setintV(&vals[def], -v);
	} else {
	  setnumV(&vals[def], -xi_tonum(&vals[in->a]));
	}
#else
	setnumV(&vals[def], -xi_tonum(&vals[in->a]));
#endif
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
      case XI_OP_EQ: case XI_OP_NE: {
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_equal_dyn(&vals[in->a], &vals[in->b], &r)) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	setboolV(&vals[def], op == XI_OP_EQ ? r : !r);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
	}
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE: {
	cTValue *va = &vals[in->a];
	cTValue *vb = &vals[in->b];
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	if (tvisnumber(va) && tvisnumber(vb)) {
	  lua_Number x = xi_tonum(va);
	  lua_Number y = xi_tonum(vb);
	  switch (op) {
	  case XI_OP_LT: r = (x < y); break;
	  case XI_OP_LE: r = (x <= y); break;
	  case XI_OP_GT: r = !(x <= y); break;
	  default: r = !(x < y); break;
	  }
	} else if (tvisstr(va) && tvisstr(vb)) {
	  int32_t cr = lj_str_cmp(strV(va), strV(vb));
	  switch (op) {
	  case XI_OP_LT: r = (cr < 0); break;
	  case XI_OP_LE: r = (cr <= 0); break;
	  case XI_OP_GT: r = (cr > 0); break;
	  default: r = (cr >= 0); break;
	  }
	} else {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	setboolV(&vals[def], r);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
	}
      case XI_OP_NOT:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	setboolV(&vals[def], !xi_truthy(&vals[in->a]));
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	break;
      case XI_OP_BR:
	next_edge = 0;
	goto m12s2_term;
      case XI_OP_BRTRUE:
      case XI_OP_BRFALSE:
	if (in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s2_deopt;
	}
	next_edge = op == XI_OP_BRTRUE ?
	  (xi_truthy(&vals[in->a]) ? 0 : 1) :
	  (xi_truthy(&vals[in->a]) ? 1 : 0);
	goto m12s2_term;
      case XI_OP_RET0:
      case XI_OP_RET1:
      case XI_OP_RETN:
	if ((op == XI_OP_RET1 && in->a >= ndefs) ||
	    (op == XI_OP_RET0 && in->def != XI_NODEF) ||
	    (op == XI_OP_RET1 && in->def != XI_NODEF) ||
	    (op == XI_OP_RETN && in->def != XI_NODEF) ||
	    om->effect_class != XI_M12S2_FX_RETURN ||
	    om->resume_pc != in->srcpc ||
	    om->commit_pc != in->srcpc ||
	    om->resume_pc == 0 ||
	    om->resume_pc >= xi->proto_sizebc) {
	  resume_pc = om->resume_pc ? om->resume_pc : last_pc;
	  goto m12s2_deopt;
	}
	xi_m12s1_fill_frame(L, base, slots, framesize);
	xi_m12s1_restore_pc(L, saved_oldpc, saved_has_cf);
	xi_m12s2_stats.ret_resumes++;
	xi_m12s2_stats.executed++;
	return (int)om->resume_pc;
      default:
	resume_pc = om->resume_pc;
	goto m12s2_deopt;
      }
      continue;
    }
  m12s2_term:
    {
      uint32_t tgt;
      if (next_edge >= bl->nsucc) {
	resume_pc = last_pc;
	goto m12s2_deopt;
      }
      tgt = bl->succ[next_edge];
      if (tgt >= xi->nblocks ||
	  bl->succ_pred[next_edge] >= blocks[tgt].npreds) {
	resume_pc = last_pc;
	goto m12s2_deopt;
      }
      predidx = bl->succ_pred[next_edge];
      bcur = tgt;
    }
  }
m12s2_deopt:
  if (resume_pc == 0 || resume_pc >= xi->proto_sizebc)
    resume_pc = (last_pc > 0 && last_pc < xi->proto_sizebc) ? last_pc : 1;
  xi_m12s1_fill_frame(L, base, slots, framesize);
  xi_m12s1_restore_pc(L, saved_oldpc, saved_has_cf);
  xi_m12s2_stats.deopts++;
  xi_m12s2_stats.guard_failures++;
  if (had_effect)
    xi_m12s2_stats.postcommit_deopts++;
  else
    xi_m12s2_stats.precommit_deopts++;
  return (int)resume_pc;
}

/* Core M11 interpreter over the real Lua frame. Returns -1 to decline before
** any XI effect (execute original bytecode from PC 1), or a positive exact
** source bytecode PC (1..sizebc-1) to resume in the current Lua frame:
** normal returns resume at their official RET bytecode PC; guard failures
** materialize all frame slots and resume at the exact source PC. Effects are
** never replayed and no C wrapper/closure frame is created.
*/
int lj_xi_m11_entry(lua_State *L, TValue *base)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi;
  XIM11Entry *ent;
  XIM11Meta *meta;
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs;
  const XIConst *consts;
  const uint32_t *opargs;
  XIM11OpMeta *ops;
  TValue vals[XI_M11_MAX_DEFS];
  TValue slots[256];
  TValue phitmp[XI_M11_MAX_PHIS];
  global_State *g;
  uint32_t bcur, predidx, i, j, ndefs, framesize, last_pc = 1, resume_pc = 1;
  int had_effect = 0;
  if (!L || !base) return XI_EXEC_ENTRY_FALLBACK;
  fn = frame_func(base - 1);
  if (!isluafunc(fn)) return XI_EXEC_ENTRY_FALLBACK;
  pt = funcproto(fn);
  xi = proto_xi(pt);
  if (!xi) return XI_EXEC_ENTRY_FALLBACK;
  if (xi->flags & XI_F_M13S1_ENTRY) {
    if (xi->flags & (XI_F_M11_ENTRY | XI_F_M11S2_ENTRY |
                     XI_F_M12S1_ENTRY | XI_F_M12S2_ENTRY |
                     XI_F_CALLFRAME)) {
      xi_m13s1_stats.declined++;
      return XI_EXEC_ENTRY_FALLBACK;
    }
    return xi_m13s1_entry_run(L, base, fn, pt, xi);
  }
  if (xi->flags & XI_F_M12S2_ENTRY) {
    if (xi->flags & (XI_F_M11_ENTRY | XI_F_M11S2_ENTRY |
                     XI_F_M12S1_ENTRY | XI_F_M13S1_ENTRY)) {
      xi_m12s2_stats.declined++;
      return XI_EXEC_ENTRY_FALLBACK;
    }
    return xi_m12s2_entry_run(L, base, fn, pt, xi);
  }
  if (xi->flags & XI_F_M12S1_ENTRY) {
    if (xi->flags & (XI_F_M11_ENTRY | XI_F_M11S2_ENTRY)) {
      xi_m12_stats.declined++;
      return XI_EXEC_ENTRY_FALLBACK;
    }
    return xi_m12s1_entry_run(L, base, fn, pt, xi);
  }
  if (xi->flags & XI_F_M11S2_ENTRY) {
    if (xi->flags & XI_F_M11_ENTRY) {
      xi_m11s2_stats.declined++;
      return XI_EXEC_ENTRY_FALLBACK;
    }
    return xi_m11s2_entry_run(L, base, fn, pt, xi);
  }
  if (!(xi->flags & XI_F_M11_ENTRY))
    return XI_EXEC_ENTRY_FALLBACK;
  ent = xi_m11_find(pt, xi, 0);
  if (!ent) {
    xi_m11_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  g = G(L);
  if (g->hookmask || g->userhookmask || g->bpactive ||
#if LJ_HASJIT
      G2J(g)->state != LJ_TRACE_IDLE ||
#endif
      L != mainthread(g)) {
    xi_m11_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  meta = ent->meta;
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      !meta || meta->magic != XI_M11_META_MAGIC ||
      meta->ninsns != xi->ninsns || meta->ndefs != xi->ndefs ||
      meta->framesize != xi->framesize ||
      meta->numparams != xi->numparams ||
      meta->nblocks != xi->nblocks ||
      xi->ndefs > XI_M11_MAX_DEFS || xi->framesize > 255 ||
      meta->total_size != (uint32_t)(sizeof(XIM11Meta) +
			(size_t)xi->ninsns * sizeof(XIM11OpMeta))) {
    xi_m11_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  phis = xi_phis(xi);
  phiargs = xi_phiargs(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  ops = xi_m11_ops(meta);
  ndefs = xi->ndefs;
  framesize = xi->framesize;
  if (!xi_m11_meta_preflight(xi, meta, blocks, insns, phis, phiargs,
			    consts, opargs, ops)) {
    xi_m11_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  for (i = 0; i < ndefs; i++) setnilV(&vals[i]);
  for (i = 0; i < framesize; i++) setnilV(&slots[i]);
  for (i = 0; i < xi->numparams && i < framesize; i++)
    copyTV(L, &slots[i], &base[i]);
  bcur = xi->entry;
  predidx = 0;
  if (bcur >= xi->nblocks) {
    xi_m11_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  for (;;) {
    const XIBlock *bl;
    uint32_t next_edge = 0;
    if (bcur >= xi->nblocks) {
      resume_pc = last_pc;
      goto m11_deopt;
    }
    bl = &blocks[bcur];
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn) {
      resume_pc = last_pc;
      goto m11_deopt;
    }
    if (bl->nphis) {
      if (bl->nphis > XI_M11_MAX_PHIS ||
	  (uint64_t)bl->first_phi + bl->nphis > xi->nphis) {
	resume_pc = last_pc;
	goto m11_deopt;
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	uint32_t arg;
	if ((uint64_t)p->arg_first + predidx >= xi->nphiargs) {
	  resume_pc = last_pc;
	  goto m11_deopt;
	}
	arg = phiargs[p->arg_first + predidx];
	if (arg >= ndefs) {
	  resume_pc = last_pc;
	  goto m11_deopt;
	}
	phitmp[j] = vals[arg];
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	if (p->def >= ndefs || p->slot >= framesize) {
	  resume_pc = last_pc;
	  goto m11_deopt;
	}
	vals[p->def] = phitmp[j];
	slots[p->slot] = phitmp[j];
      }
      xi_m11_stats.insns += bl->nphis;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in = &insns[idx];
      const XIM11OpMeta *om = &ops[idx];
      uint32_t op = in->op;
      uint32_t def = in->def;
      xi_m11_stats.insns++;
      last_pc = in->srcpc;
      if (om->op != op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc) {
	resume_pc = in->srcpc;
	goto m11_deopt;
      }
      switch (op) {
      case XI_OP_PARAM:
	if (def >= ndefs || in->imm >= xi->numparams ||
	    in->imm >= framesize) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	copyTV(L, &vals[def], &base[in->imm]);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
      case XI_OP_CONST:
	if (def >= ndefs || in->imm >= xi->nconsts ||
	    !xi_set_const(L, &vals[def], &consts[in->imm], pt) ||
	    !xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
      case XI_OP_MOV:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	copyTV(L, &vals[def], &vals[in->a]);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
      case XI_OP_TGETV: {
	cTValue *btv;
	TValue key;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	copyTV(L, &key, &vals[in->b]);
	if (!xi_key_ok(&key)) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	tv = lj_tab_get(L, tabV(btv), &key);
	copyTV(L, &vals[def], tv);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
	}
      case XI_OP_TGETB: {
	cTValue *btv;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs || in->imm > 0xffu ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	tv = lj_tab_getint(tabV(btv), (int32_t)in->imm);
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
	}
      case XI_OP_TSETV: {
	cTValue *btv;
	TValue key;
	GCtab *t;
	cTValue *ctv;
	TValue *dst;
	if (in->a >= ndefs || in->b >= ndefs || in->imm >= ndefs ||
	    om->srcpc == 0 || om->commit_pc == XI_NO_EFFECT_PC) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv))
	  goto m11_store_deopt;
	t = tabV(btv);
	if (tabref(t->metatable) != NULL)
	  goto m11_store_deopt;
	copyTV(L, &key, &vals[in->b]);
	if (!xi_m11_numkey_ok(&key) ||
	    !xi_m11_numval_ok(&vals[in->imm]))
	  goto m11_store_deopt;
	ctv = lj_tab_get(L, t, &key);
	if (ctv == niltv(L))
	  goto m11_store_deopt;
	dst = (TValue *)ctv;
	copyTV(L, dst, &vals[in->imm]);
	xi_m11_stats.effects++;
	had_effect = 1;
	break;
      }
      case XI_OP_TSETB: {
	cTValue *btv;
	TValue key;
	GCtab *t;
	cTValue *ctv;
	TValue *dst;
	if (in->a >= ndefs || in->b >= ndefs || in->imm > 0xffu ||
	    om->srcpc == 0 || om->commit_pc == XI_NO_EFFECT_PC) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv))
	  goto m11_store_deopt;
	t = tabV(btv);
	if (tabref(t->metatable) != NULL)
	  goto m11_store_deopt;
	if (!xi_m11_numval_ok(&vals[in->b]))
	  goto m11_store_deopt;
	setintV(&key, (int32_t)in->imm);
	ctv = lj_tab_get(L, t, &key);
	if (ctv == niltv(L))
	  goto m11_store_deopt;
	dst = (TValue *)ctv;
	copyTV(L, dst, &vals[in->b]);
	xi_m11_stats.effects++;
	had_effect = 1;
	break;
      }
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_m11_arith(L, op, &vals[in->a], &vals[in->b],
			  &vals[def]) ||
	    !xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
      case XI_OP_UNM:
	if (def >= ndefs || in->a >= ndefs ||
	    !tvisnumber(&vals[in->a])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
#if LJ_DUALNUM
	if (tvisint(&vals[in->a])) {
	  int32_t v = intV(&vals[in->a]);
	  if (v == 0)
	    setnumV(&vals[def], -0.0);
	  else if (v == -2147483647 - 1)
	    setnumV(&vals[def], 2147483648.0);
	  else
	    setintV(&vals[def], -v);
	} else {
	  setnumV(&vals[def], -xi_tonum(&vals[in->a]));
	}
#else
	setnumV(&vals[def], -xi_tonum(&vals[in->a]));
#endif
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
      case XI_OP_EQ: case XI_OP_NE: {
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_equal_dyn(&vals[in->a], &vals[in->b], &r)) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	setboolV(&vals[def], op == XI_OP_EQ ? r : !r);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
	}
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE: {
	lua_Number x, y;
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !tvisnumber(&vals[in->a]) || !tvisnumber(&vals[in->b])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	x = xi_tonum(&vals[in->a]);
	y = xi_tonum(&vals[in->b]);
	switch (op) {
	case XI_OP_LT: r = (x < y); break;
	case XI_OP_LE: r = (x <= y); break;
	case XI_OP_GT: r = !(x <= y); break;
	default: r = !(x < y); break;
	}
	setboolV(&vals[def], r);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
	}
      case XI_OP_NOT:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	setboolV(&vals[def], !xi_truthy(&vals[in->a]));
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	break;
      case XI_OP_BR:
	next_edge = 0;
	goto m11_term;
      case XI_OP_BRTRUE:
      case XI_OP_BRFALSE:
	if (in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	next_edge = op == XI_OP_BRTRUE ?
	  (xi_truthy(&vals[in->a]) ? 0 : 1) :
	  (xi_truthy(&vals[in->a]) ? 1 : 0);
	goto m11_term;
      case XI_OP_RET0:
      case XI_OP_RET1:
      case XI_OP_RETN:
	if (op == XI_OP_RET1 && in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11_deopt;
	}
	if (om->effect_class != XI_M11_FX_RETURN ||
	    om->resume_pc == 0 || om->resume_pc >= xi->proto_sizebc) {
	  resume_pc = om->resume_pc ? om->resume_pc : last_pc;
	  goto m11_deopt;
	}
	xi_m11_materialize(L, base, slots, framesize);
	xi_m11_stats.ret_resumes++;
	xi_m11_stats.executed++;
	return (int)om->resume_pc;
      default:
	resume_pc = om->resume_pc;
	goto m11_deopt;
      }
      continue;
    m11_store_deopt:
      resume_pc = om->resume_pc;
      goto m11_deopt;
    }
  m11_term:
    {
      uint32_t tgt;
      if (next_edge >= bl->nsucc) {
	resume_pc = last_pc;
	goto m11_deopt;
      }
      tgt = bl->succ[next_edge];
      if (tgt >= xi->nblocks ||
	  bl->succ_pred[next_edge] >= blocks[tgt].npreds) {
	resume_pc = last_pc;
	goto m11_deopt;
      }
      predidx = bl->succ_pred[next_edge];
      bcur = tgt;
    }
  }
m11_deopt:
  if (resume_pc == 0 || resume_pc >= xi->proto_sizebc)
    resume_pc = (last_pc > 0 && last_pc < xi->proto_sizebc) ? last_pc : 1;
  xi_m11_materialize(L, base, slots, framesize);
  xi_m11_stats.deopts++;
  xi_m11_stats.guard_failures++;
  if (had_effect)
    xi_m11_stats.postcommit_deopts++;
  else
    xi_m11_stats.precommit_deopts++;
  return (int)resume_pc;
}

static int xi_m11s2_entry_run(lua_State *L, TValue *base, GCfunc *fn,
			      GCproto *pt, LXIR *xi)
{
  XIM11Entry *ent;
  XIM11Meta *meta;
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs;
  const XIConst *consts;
  const uint32_t *opargs;
  XIM11OpMeta *ops;
  TValue vals[XI_M11_MAX_DEFS];
  TValue slots[256];
  TValue phitmp[XI_M11_MAX_PHIS];
  global_State *g;
  uint32_t bcur, predidx, i, j, ndefs, framesize, last_pc = 1, resume_pc = 1;
  int had_effect = 0;
  if (!L || !base || !fn || !isluafunc(fn) || !pt || !xi) {
    xi_m11s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if ((xi->flags & XI_F_M11_ENTRY) || !(xi->flags & XI_F_M11S2_ENTRY)) {
    xi_m11s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  ent = xi_m11_find(pt, xi, 1);
  if (!ent) {
    xi_m11s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  g = G(L);
  if (g->hookmask || g->userhookmask || g->bpactive ||
#if LJ_HASJIT
      G2J(g)->state != LJ_TRACE_IDLE ||
#endif
      L != mainthread(g)) {
    xi_m11s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  meta = ent->meta;
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      !meta || meta->magic != XI_M11S2_META_MAGIC ||
      meta->ninsns != xi->ninsns || meta->ndefs != xi->ndefs ||
      meta->framesize != xi->framesize ||
      meta->numparams != xi->numparams ||
      meta->nblocks != xi->nblocks ||
      xi->ndefs > XI_M11_MAX_DEFS || xi->framesize > 255 ||
      meta->total_size != (uint32_t)(sizeof(XIM11Meta) +
			(size_t)xi->ninsns * sizeof(XIM11OpMeta))) {
    xi_m11s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  phis = xi_phis(xi);
  phiargs = xi_phiargs(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  ops = xi_m11_ops(meta);
  ndefs = xi->ndefs;
  framesize = xi->framesize;
  if (!xi_m11s2_meta_preflight(pt, xi, meta, blocks, insns, phis, phiargs,
			       consts, opargs, ops)) {
    xi_m11s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  for (i = 0; i < ndefs; i++) setnilV(&vals[i]);
  for (i = 0; i < framesize; i++) setnilV(&slots[i]);
  for (i = 0; i < xi->numparams && i < framesize; i++)
    copyTV(L, &slots[i], &base[i]);
  bcur = xi->entry;
  predidx = 0;
  if (bcur >= xi->nblocks) {
    xi_m11s2_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  for (;;) {
    const XIBlock *bl;
    uint32_t next_edge = 0;
    if (bcur >= xi->nblocks) {
      resume_pc = last_pc;
      goto m11s2_deopt;
    }
    bl = &blocks[bcur];
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn) {
      resume_pc = last_pc;
      goto m11s2_deopt;
    }
    if (bl->nphis) {
      if (bl->nphis > XI_M11_MAX_PHIS ||
	  (uint64_t)bl->first_phi + bl->nphis > xi->nphis) {
	resume_pc = last_pc;
	goto m11s2_deopt;
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	uint32_t arg;
	if ((uint64_t)p->arg_first + predidx >= xi->nphiargs) {
	  resume_pc = last_pc;
	  goto m11s2_deopt;
	}
	arg = phiargs[p->arg_first + predidx];
	if (arg >= ndefs) {
	  resume_pc = last_pc;
	  goto m11s2_deopt;
	}
	phitmp[j] = vals[arg];
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	if (p->def >= ndefs || p->slot >= framesize) {
	  resume_pc = last_pc;
	  goto m11s2_deopt;
	}
	vals[p->def] = phitmp[j];
	slots[p->slot] = phitmp[j];
      }
      xi_m11s2_stats.insns += bl->nphis;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in = &insns[idx];
      const XIM11OpMeta *om = &ops[idx];
      uint32_t op = in->op;
      uint32_t def = in->def;
      xi_m11s2_stats.insns++;
      last_pc = in->srcpc;
      if (om->op != op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc) {
	resume_pc = in->srcpc;
	goto m11s2_deopt;
      }
      switch (op) {
      case XI_OP_PARAM:
	if (def >= ndefs || in->imm >= xi->numparams ||
	    in->imm >= framesize) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	copyTV(L, &vals[def], &base[in->imm]);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
      case XI_OP_CONST:
	if (def >= ndefs || in->imm >= xi->nconsts ||
	    !xi_set_const(L, &vals[def], &consts[in->imm], pt) ||
	    !xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
      case XI_OP_MOV:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	copyTV(L, &vals[def], &vals[in->a]);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
      case XI_OP_GETUPVAL: {
	GCobj *uvo;
	GCupval *uv;
	if (def >= ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->imm >= (uint32_t)fn->l.nupvalues ||
	    in->a != XI_NODEF || in->b != XI_NODEF) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	uvo = gcref(fn->l.uvptr[in->imm]);
	if (!uvo) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	uv = gco2uv(uvo);
	copyTV(L, &vals[def], uvval(uv));
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
	}
      case XI_OP_TGETV: {
	cTValue *btv;
	TValue key;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	copyTV(L, &key, &vals[in->b]);
	if (!xi_key_ok(&key)) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	tv = lj_tab_get(L, tabV(btv), &key);
	copyTV(L, &vals[def], tv);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
	}
      case XI_OP_TGETS: {
	cTValue *btv;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs ||
	    !xi_m11s2_str_idx_ok(pt, in->imm) || om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	tv = lj_tab_getstr(tabV(btv), gco2str(xi_kgc(pt, in->imm)));
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
	}
      case XI_OP_TGETB: {
	cTValue *btv;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs || in->imm > 0xffu ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	tv = lj_tab_getint(tabV(btv), (int32_t)in->imm);
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
	}
      case XI_OP_TSETV: {
	cTValue *btv;
	TValue key;
	GCtab *t;
	cTValue *ctv;
	TValue *dst;
	if (in->a >= ndefs || in->b >= ndefs || in->imm >= ndefs ||
	    om->srcpc == 0 || om->commit_pc == XI_NO_EFFECT_PC) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv))
	  goto m11s2_store_deopt;
	t = tabV(btv);
	if (tabref(t->metatable) != NULL)
	  goto m11s2_store_deopt;
	copyTV(L, &key, &vals[in->b]);
	if (!xi_key_ok(&key) || !xi_m11s2_scalarval_ok(&vals[in->imm]))
	  goto m11s2_store_deopt;
	ctv = lj_tab_get(L, t, &key);
	if (ctv == niltv(L))
	  goto m11s2_store_deopt;
	dst = (TValue *)ctv;
	copyTV(L, dst, &vals[in->imm]);
	xi_m11s2_stats.effects++;
	had_effect = 1;
	break;
      }
      case XI_OP_TSETS: {
	cTValue *btv;
	GCtab *t;
	cTValue *ctv;
	TValue *dst;
	if (in->a >= ndefs || in->b >= ndefs ||
	    !xi_m11s2_str_idx_ok(pt, in->imm) ||
	    om->srcpc == 0 || om->commit_pc == XI_NO_EFFECT_PC) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv))
	  goto m11s2_store_deopt;
	t = tabV(btv);
	if (tabref(t->metatable) != NULL)
	  goto m11s2_store_deopt;
	if (!xi_m11s2_scalarval_ok(&vals[in->b]))
	  goto m11s2_store_deopt;
	ctv = lj_tab_getstr(t, gco2str(xi_kgc(pt, in->imm)));
	if (ctv == NULL)
	  goto m11s2_store_deopt;
	dst = (TValue *)ctv;
	copyTV(L, dst, &vals[in->b]);
	xi_m11s2_stats.effects++;
	had_effect = 1;
	break;
      }
      case XI_OP_TSETB: {
	cTValue *btv;
	TValue key;
	GCtab *t;
	cTValue *ctv;
	TValue *dst;
	if (in->a >= ndefs || in->b >= ndefs || in->imm > 0xffu ||
	    om->srcpc == 0 || om->commit_pc == XI_NO_EFFECT_PC) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv))
	  goto m11s2_store_deopt;
	t = tabV(btv);
	if (tabref(t->metatable) != NULL)
	  goto m11s2_store_deopt;
	if (!xi_m11s2_scalarval_ok(&vals[in->b]))
	  goto m11s2_store_deopt;
	setintV(&key, (int32_t)in->imm);
	ctv = lj_tab_get(L, t, &key);
	if (ctv == niltv(L))
	  goto m11s2_store_deopt;
	dst = (TValue *)ctv;
	copyTV(L, dst, &vals[in->b]);
	xi_m11s2_stats.effects++;
	had_effect = 1;
	break;
      }
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_m11_arith(L, op, &vals[in->a], &vals[in->b],
			  &vals[def]) ||
	    !xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
      case XI_OP_UNM:
	if (def >= ndefs || in->a >= ndefs ||
	    !tvisnumber(&vals[in->a])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
#if LJ_DUALNUM
	if (tvisint(&vals[in->a])) {
	  int32_t v = intV(&vals[in->a]);
	  if (v == 0)
	    setnumV(&vals[def], -0.0);
	  else if (v == -2147483647 - 1)
	    setnumV(&vals[def], 2147483648.0);
	  else
	    setintV(&vals[def], -v);
	} else {
	  setnumV(&vals[def], -xi_tonum(&vals[in->a]));
	}
#else
	setnumV(&vals[def], -xi_tonum(&vals[in->a]));
#endif
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
      case XI_OP_EQ: case XI_OP_NE: {
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_equal_dyn(&vals[in->a], &vals[in->b], &r)) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	setboolV(&vals[def], op == XI_OP_EQ ? r : !r);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
	}
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE: {
	cTValue *va = &vals[in->a];
	cTValue *vb = &vals[in->b];
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	if (tvisnumber(va) && tvisnumber(vb)) {
	  lua_Number x = xi_tonum(va);
	  lua_Number y = xi_tonum(vb);
	  switch (op) {
	  case XI_OP_LT: r = (x < y); break;
	  case XI_OP_LE: r = (x <= y); break;
	  case XI_OP_GT: r = !(x <= y); break;
	  default: r = !(x < y); break;
	  }
	} else if (tvisstr(va) && tvisstr(vb)) {
	  int32_t cr = lj_str_cmp(strV(va), strV(vb));
	  switch (op) {
	  case XI_OP_LT: r = (cr < 0); break;
	  case XI_OP_LE: r = (cr <= 0); break;
	  case XI_OP_GT: r = (cr > 0); break;
	  default: r = (cr >= 0); break;
	  }
	} else {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	setboolV(&vals[def], r);
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
	}
      case XI_OP_NOT:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	setboolV(&vals[def], !xi_truthy(&vals[in->a]));
	if (!xi_m11_store_def(L, xi, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	break;
      case XI_OP_BR:
	next_edge = 0;
	goto m11s2_term;
      case XI_OP_BRTRUE:
      case XI_OP_BRFALSE:
	if (in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	next_edge = op == XI_OP_BRTRUE ?
	  (xi_truthy(&vals[in->a]) ? 0 : 1) :
	  (xi_truthy(&vals[in->a]) ? 1 : 0);
	goto m11s2_term;
      case XI_OP_RET0:
      case XI_OP_RET1:
      case XI_OP_RETN:
	if (op == XI_OP_RET1 && in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m11s2_deopt;
	}
	if (om->effect_class != XI_M11_FX_RETURN ||
	    om->resume_pc == 0 || om->resume_pc >= xi->proto_sizebc) {
	  resume_pc = om->resume_pc ? om->resume_pc : last_pc;
	  goto m11s2_deopt;
	}
	xi_m11_materialize(L, base, slots, framesize);
	xi_m11s2_stats.ret_resumes++;
	xi_m11s2_stats.executed++;
	return (int)om->resume_pc;
      default:
	resume_pc = om->resume_pc;
	goto m11s2_deopt;
      }
      continue;
    m11s2_store_deopt:
      resume_pc = om->resume_pc;
      goto m11s2_deopt;
    }
  m11s2_term:
    {
      uint32_t tgt;
      if (next_edge >= bl->nsucc) {
	resume_pc = last_pc;
	goto m11s2_deopt;
      }
      tgt = bl->succ[next_edge];
      if (tgt >= xi->nblocks ||
	  bl->succ_pred[next_edge] >= blocks[tgt].npreds) {
	resume_pc = last_pc;
	goto m11s2_deopt;
      }
      predidx = bl->succ_pred[next_edge];
      bcur = tgt;
    }
  }
m11s2_deopt:
  if (resume_pc == 0 || resume_pc >= xi->proto_sizebc)
    resume_pc = (last_pc > 0 && last_pc < xi->proto_sizebc) ? last_pc : 1;
  xi_m11_materialize(L, base, slots, framesize);
  xi_m11s2_stats.deopts++;
  xi_m11s2_stats.guard_failures++;
  if (had_effect)
    xi_m11s2_stats.postcommit_deopts++;
  else
    xi_m11s2_stats.precommit_deopts++;
  return (int)resume_pc;
}


static int xi_m12s1_entry_run(lua_State *L, TValue *base, GCfunc *fn,
			      GCproto *pt, LXIR *xi)
{
  XIM12Entry *ent;
  XIM12Meta *meta;
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs;
  const XIConst *consts;
  const uint32_t *opargs;
  XIM12OpMeta *ops;
  TValue vals[XI_M12_MAX_DEFS];
  TValue slots[256];
  TValue phitmp[XI_M12_MAX_PHIS];
  global_State *g;
  const BCIns *saved_oldpc = NULL;
  int saved_has_cf = 0;
  uint32_t bcur, predidx, i, j, ndefs, framesize;
  uint32_t last_pc = 1, resume_pc = 1;
  int had_effect = 0;
  if (!L || !base || !fn || !isluafunc(fn) || !pt || !xi) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if ((xi->flags & (XI_F_M11_ENTRY | XI_F_M11S2_ENTRY)) ||
      !(xi->flags & XI_F_M12S1_ENTRY)) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  ent = xi_m12_find(pt, xi);
  if (!ent) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  g = G(L);
  if (g->hookmask || g->userhookmask || g->bpactive ||
#if LJ_HASJIT
      G2J(g)->state != LJ_TRACE_IDLE || tvref(g->jit_base) != NULL ||
#endif
      L != mainthread(g)) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if (g->gc.gc_busy != 0 || g->gc.alloclimit != 0 ||
      g->gc.limit_pending != 0 || g->gc.state == GCSfinalize) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  /* Fail closed if prototype flags become unsupported after opt-in (e.g.
  ** jit.off(f) sets PROTO_NOJIT or a trace patches PROTO_ILOOP bytecode).
  ** Delegate to original bytecode before any LXIR effect. */
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP)) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  meta = ent->meta;
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V4 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      !meta || meta->magic != XI_M12_META_MAGIC ||
      meta->ninsns != xi->ninsns || meta->ndefs != xi->ndefs ||
      meta->framesize != xi->framesize ||
      meta->numparams != xi->numparams ||
      meta->nblocks != xi->nblocks ||
      xi->ndefs > XI_M12_MAX_DEFS || xi->framesize > 255 ||
      meta->total_size != (uint32_t)(sizeof(XIM12Meta) +
				(size_t)xi->ninsns * sizeof(XIM12OpMeta))) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  phis = xi_phis(xi);
  phiargs = xi_phiargs(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  ops = xi_m12_ops(meta);
  ndefs = xi->ndefs;
  framesize = xi->framesize;
  if (!xi_m12s1_meta_preflight(L, pt, xi, meta, blocks, insns, phis,
			       phiargs, consts, opargs, ops)) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  for (i = 0; i < ndefs; i++) setnilV(&vals[i]);
  for (i = 0; i < framesize; i++) setnilV(&slots[i]);
  for (i = 0; i < xi->numparams && i < framesize; i++)
    copyTV(L, &slots[i], &base[i]);
  bcur = xi->entry;
  predidx = 0;
  if (bcur >= xi->nblocks) {
    xi_m12_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  {
    void *cf = cframe_raw(L->cframe);
    saved_oldpc = cf ? cframe_pc(cf) : NULL;
    saved_has_cf = cf != NULL;
  }
  xi_m12s1_fill_frame(L, base, slots, framesize);
  for (;;) {
    const XIBlock *bl;
    uint32_t next_edge = 0;
    if (bcur >= xi->nblocks) {
      resume_pc = last_pc;
      goto m12s1_deopt;
    }
    bl = &blocks[bcur];
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn) {
      resume_pc = last_pc;
      goto m12s1_deopt;
    }
    if (bl->nphis) {
      if (bl->nphis > XI_M12_MAX_PHIS ||
	  (uint64_t)bl->first_phi + bl->nphis > xi->nphis) {
	resume_pc = last_pc;
	goto m12s1_deopt;
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	uint32_t arg;
	if ((uint64_t)p->arg_first + predidx >= xi->nphiargs) {
	  resume_pc = last_pc;
	  goto m12s1_deopt;
	}
	arg = phiargs[p->arg_first + predidx];
	if (arg >= ndefs) {
	  resume_pc = last_pc;
	  goto m12s1_deopt;
	}
	phitmp[j] = vals[arg];
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	if (p->def >= ndefs || p->slot >= framesize) {
	  resume_pc = last_pc;
	  goto m12s1_deopt;
	}
	copyTV(L, &vals[p->def], &phitmp[j]);
	if (!xi_m12s1_store_def(L, xi, base, slots, p->def,
				&vals[p->def])) {
	  resume_pc = last_pc;
	  goto m12s1_deopt;
	}
      }
      xi_m12_stats.insns += bl->nphis;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in = &insns[idx];
      const XIM12OpMeta *om = &ops[idx];
      uint32_t op = in->op;
      uint32_t def = in->def;
      xi_m12_stats.insns++;
      last_pc = in->srcpc;
      if (om->op != op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc) {
	resume_pc = in->srcpc;
	goto m12s1_deopt;
      }
      switch (op) {
      case XI_OP_PARAM:
	if (def >= ndefs || in->imm >= xi->numparams ||
	    in->imm >= framesize) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	copyTV(L, &vals[def], &base[in->imm]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
      case XI_OP_CONST:
	if (def >= ndefs || in->imm >= xi->nconsts ||
	    (consts[in->imm].tag == XI_C_STR &&
	     !xi_m12s1_str_idx_ok(pt, consts[in->imm].idx)) ||
	    !xi_set_const(L, &vals[def], &consts[in->imm], pt) ||
	    !xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
      case XI_OP_MOV:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	copyTV(L, &vals[def], &vals[in->a]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
      case XI_OP_GETUPVAL: {
	GCobj *uvo;
	GCupval *uv;
	if (def >= ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->imm >= (uint32_t)fn->l.nupvalues ||
	    in->a != XI_NODEF || in->b != XI_NODEF) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	uvo = gcref(fn->l.uvptr[in->imm]);
	if (!uvo) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	uv = gco2uv(uvo);
	copyTV(L, &vals[def], uvval(uv));
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
	}
      case XI_OP_TGETV: {
	cTValue *btv;
	TValue key;
	cTValue *tv;
	GCtab *t;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	t = tabV(btv);
	if (tabref(t->metatable) != NULL || (t->marked & LJ_GC_WEAK)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	copyTV(L, &key, &vals[in->b]);
	if (!xi_key_ok(&key)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	tv = lj_tab_get(L, t, &key);
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
	}
      case XI_OP_TGETS: {
	cTValue *btv;
	cTValue *tv;
	GCtab *t;
	if (def >= ndefs || in->a >= ndefs ||
	    !xi_m12s1_str_idx_ok(pt, in->imm) || om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	t = tabV(btv);
	if (tabref(t->metatable) != NULL || (t->marked & LJ_GC_WEAK)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	tv = lj_tab_getstr(t, gco2str(xi_kgc(pt, in->imm)));
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
	}
      case XI_OP_TGETB: {
	cTValue *btv;
	cTValue *tv;
	GCtab *t;
	if (def >= ndefs || in->a >= ndefs || in->imm > 0xffu ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	t = tabV(btv);
	if (tabref(t->metatable) != NULL || (t->marked & LJ_GC_WEAK)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	tv = lj_tab_getint(t, (int32_t)in->imm);
	if (tv)
	  copyTV(L, &vals[def], tv);
	else
	  setnilV(&vals[def]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
	}
      case XI_OP_TSETV:
      case XI_OP_TSETS:
      case XI_OP_TSETB: {
	cTValue *btv;
	GCtab *t;
	TValue key;
	cTValue *vv;
	TValue *dst;
	const BCIns *hop;
	int hcf;
	if (in->a >= ndefs || in->b >= ndefs ||
	    (op == XI_OP_TSETV ? in->imm >= ndefs : 0)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	if (om->effect_class != XI_M12_FX_TABLE_STORE ||
	    om->srcpc == 0 || om->commit_pc != in->srcpc + 1 ||
	    om->commit_pc >= xi->proto_sizebc ||
	    !(om->guard_mask & XI_M12_G_STORE_GATE) ||
	    !(om->guard_mask & XI_M12_G_STOREVAL)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	t = tabV(btv);
	if (tabref(t->metatable) != NULL || (t->marked & LJ_GC_WEAK)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	if (op == XI_OP_TSETV) {
	  copyTV(L, &key, &vals[in->b]);
	  if (!xi_key_ok(&key)) {
	    resume_pc = om->resume_pc;
	    goto m12s1_deopt;
	  }
	  vv = &vals[in->imm];
	} else if (op == XI_OP_TSETS) {
	  if (!xi_m12s1_str_idx_ok(pt, in->imm)) {
	    resume_pc = om->resume_pc;
	    goto m12s1_deopt;
	  }
	  setstrV(L, &key, gco2str(xi_kgc(pt, in->imm)));
	  vv = &vals[in->b];
	} else {
	  if (in->imm > 0xffu) {
	    resume_pc = om->resume_pc;
	    goto m12s1_deopt;
	  }
	  setintV(&key, (int32_t)in->imm);
	  vv = &vals[in->b];
	}
	if (!xi_m12s1_storeval_ok(vv)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	if (g->gc.gc_busy != 0 || g->gc.alloclimit != 0 ||
	    g->gc.limit_pending != 0 || g->gc.state == GCSfinalize ||
	    (g->gc.state == GCSpause && isblack(obj2gco(t)))) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	/* All pre-effect guards have passed. Materialize the whole live frame
	** and exact-source next-PC before calling the official table helper. */
	xi_m12s1_fill_frame(L, base, slots, framesize);
	xi_m12s1_set_exact_pc(L, pt, in->srcpc, &hop, &hcf);
	dst = lj_tab_set(L, t, &key);
	xi_m12s1_restore_pc(L, hop, hcf);
	L->base = base;
	L->top = base + framesize;
	copyTV(L, dst, vv);
	lj_gc_barriert(L, t, dst);
	xi_m12_stats.store_commits++;
	xi_m12_stats.effects++;
	had_effect = 1;
	break;
	}
      case XI_OP_TNEW:
      case XI_OP_TDUP: {
	GCtab *nt;
	const BCIns *hop;
	int hcf;
	if (def >= ndefs ||
	    om->effect_class != XI_M12_FX_ALLOC ||
	    om->srcpc == 0 || om->commit_pc != in->srcpc + 1 ||
	    om->commit_pc >= xi->proto_sizebc ||
	    !(om->guard_mask & XI_M12_G_ALLOC_GATE) ||
	    !xi_m12s1_alloc_defslot_ok(xi, def)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	if (g->gc.total >= g->gc.threshold ||
	    g->gc.gc_busy != 0 || g->gc.alloclimit != 0 ||
	    g->gc.limit_pending != 0 || g->gc.state == GCSfinalize) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	if (op == XI_OP_TNEW) {
	  if (in->imm > 0xffffu ||
	      XI_TNEW_ASIZE(in->imm) > LJ_MAX_ASIZE ||
	      XI_TNEW_HBITS(in->imm) > LJ_MAX_HBITS) {
	    resume_pc = om->resume_pc;
	    goto m12s1_deopt;
	  }
	  xi_m12s1_fill_frame(L, base, slots, framesize);
	  xi_m12s1_set_exact_pc(L, pt, in->srcpc, &hop, &hcf);
	  nt = lj_tab_new(L, XI_TNEW_ASIZE(in->imm),
			  XI_TNEW_HBITS(in->imm));
	  xi_m12s1_restore_pc(L, hop, hcf);
	} else {
	  if (!xi_m12s1_tab_idx_ok(pt, in->imm)) {
	    resume_pc = om->resume_pc;
	    goto m12s1_deopt;
	  }
	  xi_m12s1_fill_frame(L, base, slots, framesize);
	  xi_m12s1_set_exact_pc(L, pt, in->srcpc, &hop, &hcf);
	  nt = lj_tab_dup(L, gco2tab(xi_kgc(pt, in->imm)));
	  xi_m12s1_restore_pc(L, hop, hcf);
	}
	L->base = base;
	L->top = base + framesize;
	settabV(L, &vals[def], nt);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	xi_m12_stats.alloc_commits++;
	xi_m12_stats.effects++;
	had_effect = 1;
	break;
	}
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_m11_arith(L, op, &vals[in->a], &vals[in->b],
			  &vals[def]) ||
	    !xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
      case XI_OP_UNM:
	if (def >= ndefs || in->a >= ndefs ||
	    !tvisnumber(&vals[in->a])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
#if LJ_DUALNUM
	if (tvisint(&vals[in->a])) {
	  int32_t v = intV(&vals[in->a]);
	  if (v == 0)
	    setnumV(&vals[def], -0.0);
	  else if (v == -2147483647 - 1)
	    setnumV(&vals[def], 2147483648.0);
	  else
	    setintV(&vals[def], -v);
	} else {
	  setnumV(&vals[def], -xi_tonum(&vals[in->a]));
	}
#else
	setnumV(&vals[def], -xi_tonum(&vals[in->a]));
#endif
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
      case XI_OP_EQ: case XI_OP_NE: {
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_equal_dyn(&vals[in->a], &vals[in->b], &r)) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	setboolV(&vals[def], op == XI_OP_EQ ? r : !r);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
	}
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE: {
	cTValue *va = &vals[in->a];
	cTValue *vb = &vals[in->b];
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	if (tvisnumber(va) && tvisnumber(vb)) {
	  lua_Number x = xi_tonum(va);
	  lua_Number y = xi_tonum(vb);
	  switch (op) {
	  case XI_OP_LT: r = (x < y); break;
	  case XI_OP_LE: r = (x <= y); break;
	  case XI_OP_GT: r = !(x <= y); break;
	  default: r = !(x < y); break;
	  }
	} else if (tvisstr(va) && tvisstr(vb)) {
	  int32_t cr = lj_str_cmp(strV(va), strV(vb));
	  switch (op) {
	  case XI_OP_LT: r = (cr < 0); break;
	  case XI_OP_LE: r = (cr <= 0); break;
	  case XI_OP_GT: r = (cr > 0); break;
	  default: r = (cr >= 0); break;
	  }
	} else {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	setboolV(&vals[def], r);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
	}
      case XI_OP_NOT:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	setboolV(&vals[def], !xi_truthy(&vals[in->a]));
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	break;
      case XI_OP_BR:
	next_edge = 0;
	goto m12s1_term;
      case XI_OP_BRTRUE:
      case XI_OP_BRFALSE:
	if (in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	next_edge = op == XI_OP_BRTRUE ?
	  (xi_truthy(&vals[in->a]) ? 0 : 1) :
	  (xi_truthy(&vals[in->a]) ? 1 : 0);
	goto m12s1_term;
      case XI_OP_RET0:
      case XI_OP_RET1:
      case XI_OP_RETN:
	if (op == XI_OP_RET1 && in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m12s1_deopt;
	}
	if (om->effect_class != XI_M12_FX_RETURN ||
	    om->resume_pc != in->srcpc ||
	    om->commit_pc != in->srcpc ||
	    om->resume_pc == 0 || om->resume_pc >= xi->proto_sizebc) {
	  resume_pc = om->resume_pc ? om->resume_pc : last_pc;
	  goto m12s1_deopt;
	}
	xi_m12s1_fill_frame(L, base, slots, framesize);
	xi_m12s1_restore_pc(L, saved_oldpc, saved_has_cf);
	xi_m12_stats.ret_resumes++;
	xi_m12_stats.executed++;
	return (int)om->resume_pc;
      default:
	resume_pc = om->resume_pc;
	goto m12s1_deopt;
      }
      continue;
    }
  m12s1_term:
    {
      uint32_t tgt;
      if (next_edge >= bl->nsucc) {
	resume_pc = last_pc;
	goto m12s1_deopt;
      }
      tgt = bl->succ[next_edge];
      if (tgt >= xi->nblocks ||
	  bl->succ_pred[next_edge] >= blocks[tgt].npreds) {
	resume_pc = last_pc;
	goto m12s1_deopt;
      }
      predidx = bl->succ_pred[next_edge];
      bcur = tgt;
    }
  }
m12s1_deopt:
  if (resume_pc == 0 || resume_pc >= xi->proto_sizebc)
    resume_pc = (last_pc > 0 && last_pc < xi->proto_sizebc) ? last_pc : 1;
  xi_m12s1_fill_frame(L, base, slots, framesize);
  xi_m12s1_restore_pc(L, saved_oldpc, saved_has_cf);
  xi_m12_stats.deopts++;
  xi_m12_stats.guard_failures++;
  if (had_effect)
    xi_m12_stats.postcommit_deopts++;
  else
    xi_m12_stats.precommit_deopts++;
  return (int)resume_pc;
}

/* -- M13-S1 v7 exact-PC prefix entry / boundary handoff --------------- */

static uint8_t xi_m13s1_bc_kind(BCOp op)
{
  switch (op) {
  case BC_CALL: case BC_CALLM:
    return XI_M13S1_BK_CALL;
  case BC_CALLT: case BC_CALLMT:
    return XI_M13S1_BK_TAILCALL;
  case BC_VARG:
    return XI_M13S1_BK_VARARG;
  case BC_USETV: case BC_USETS: case BC_USETN: case BC_USETP:
    return XI_M13S1_BK_UPWRITE;
  case BC_RET: case BC_RET0: case BC_RET1: case BC_RETM:
    return XI_M13S1_BK_RETURN;
  case BC_TNEW: case BC_TDUP:
  case BC_GGET: case BC_GSET:
  case BC_TGETR: case BC_TSETR:
  case BC_TSETV: case BC_TSETS: case BC_TSETB: case BC_TSETM:
  case BC_CAT:
  case BC_FNEW: case BC_UCLO:
  case BC_ITERC: case BC_ITERN: case BC_ISNEXT:
  case BC_FORI: case BC_FORL: case BC_ITERL:
  case BC_POW: case BC_IDIV: case BC_COMPOUND:
  case BC_BNOT: case BC_BAND: case BC_BOR: case BC_BXOR:
  case BC_BSHL: case BC_BSHR: case BC_BSAR:
  case BC_ISTYPE: case BC_ISNUM:
    return XI_M13S1_BK_OTHER;
  default:
    return XI_M13S1_BK_NONE;
  }
}

static uint32_t xi_m13s1_bc_cont(BCOp op, uint32_t pc, uint32_t nbc)
{
  switch (op) {
  case BC_CALLT: case BC_CALLMT:
  case BC_RETM: case BC_RET: case BC_RET0: case BC_RET1:
    return 0u;
  case BC_UCLO: case BC_FORI: case BC_FORL:
  case BC_ITERL: case BC_ISNEXT: case BC_ITERN:
    return XI_NO_EFFECT_PC;
  default:
    return pc + 1u < nbc ? pc + 1u : 0u;
  }
}

static int xi_m13s1_pure_admitted(uint32_t op)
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

static int xi_m13s1_meta_preflight(lua_State *L, GCproto *pt, GCfunc *fn,
				   const LXIR *xi, const XIM13S1Meta *meta,
				   const XIBlock *blocks, const XIInsn *insns,
				   const XIPhi *phis, const uint32_t *phiargs,
				   const XIConst *consts, const uint32_t *opargs,
				   const XIM13S1OpMeta *ops)
{
  uint32_t i, j, k, neffects = 0, first_commit = XI_NO_EFFECT_PC;
  uint64_t live[4] = { 0, 0, 0, 0 };
  const XIDefSlot *ds = xi_defslots(xi);
  if (!L || !pt || !fn || !xi || !meta || !blocks || !insns || !ops || !ds ||
      xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V7 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      (xi->flags & ~(XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) != 0 ||
      xi->proto_sizebc != (uint32_t)pt->sizebc ||
      xi->proto_sizekgc != (uint32_t)pt->sizekgc ||
      xi->numparams != (uint32_t)pt->numparams ||
      xi->framesize != (uint32_t)pt->framesize ||
      meta->magic != XI_M13S1_META_MAGIC ||
      meta->ninsns != xi->ninsns || meta->ndefs != xi->ndefs ||
      meta->framesize != xi->framesize ||
      meta->numparams != xi->numparams ||
      meta->nblocks != xi->nblocks ||
      meta->total_size != (uint32_t)(sizeof(XIM13S1Meta) +
				     (size_t)xi->ninsns * sizeof(XIM13S1OpMeta)) ||
      meta->vararg != ((pt->flags & PROTO_VARARG) ? 1 : 0) ||
      xi->entry >= xi->nblocks || xi->ndefs > XI_M13S1_MAX_DEFS ||
      xi->framesize > 255 || xi->framesize < xi->numparams ||
      xi->ndefslots != xi->ndefs)
    return 0;
  for (i = 0; i < xi->framesize && i < 256; i++)
    live[i >> 6] |= (uint64_t)1 << (i & 63);
  if (memcmp(meta->live_mask, live, sizeof(live)) != 0)
    return 0;
  for (i = 0; i < xi->ndefs; i++) {
    if (ds[i].slot == XI_NOSLOT) {
      if (ds[i].nslots != 0) return 0;
    } else if (ds[i].slot >= xi->framesize ||
	       ds[i].nslots > xi->framesize - ds[i].slot) {
      return 0;
    }
  }
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *bl = &blocks[i];
    uint32_t e;
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn ||
	bl->ninsns == 0 ||
	bl->first_pred > xi->npreds ||
	bl->npreds > xi->npreds - bl->first_pred ||
	bl->nphis > XI_M13S1_MAX_PHIS ||
	(uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	bl->nsucc > 2)
      return 0;
    for (e = 0; e < bl->nsucc; e++)
      if (bl->succ[e] >= xi->nblocks) return 0;
    for (j = 0; j < bl->nphis; j++) {
      const XIPhi *p = &phis[bl->first_phi + j];
      if (p->def >= xi->ndefs || p->slot >= xi->framesize ||
	  !xi_m12_slot_ok(xi, ds, p->def, p->slot) ||
	  p->nargs != bl->npreds ||
	  p->arg_first > xi->nphiargs ||
	  (uint64_t)p->nargs > xi->nphiargs - p->arg_first)
	return 0;
      for (k = 0; k < p->nargs; k++)
	if (phiargs[p->arg_first + k] >= xi->ndefs) return 0;
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in = &insns[idx];
      const XIM13S1OpMeta *om = &ops[idx];
      BCIns norm_ins;
      BCOp bcop_op;
      uint32_t kind = XI_M13S1_BK_NONE;
      uint32_t cont = XI_NO_EFFECT_PC;
      uint32_t op = in->op;
      int isb = (op == XI_OP_BOUNDARY || op == XI_OP_RET0 ||
		 op == XI_OP_RET1 || op == XI_OP_RETN);
      if (in->srcpc >= xi->proto_sizebc || om->op != in->op ||
	  om->srcpc != in->srcpc || om->resume_pc != in->srcpc ||
	  om->span != 1) return 0;
      if (!isb) {
	if (!xi_m13s1_pure_admitted(op) ||
	    om->effect_class != XI_M13S1_FX_NONE ||
	    om->boundary_kind != XI_M13S1_BK_NONE ||
	    om->continuation_pc != XI_NO_EFFECT_PC ||
	    om->guard_mask != xi_m12s2_expected_guard(op))
	  return 0;
	if (op == XI_OP_PARAM) {
	  if (in->def >= xi->ndefs || in->imm >= xi->numparams ||
	      in->imm >= xi->framesize ||
	      !xi_m12_slot_ok(xi, ds, in->def, in->imm)) return 0;
	} else if (op == XI_OP_CONST) {
	  if (in->def >= xi->ndefs || in->imm >= xi->nconsts) return 0;
	  if (consts[in->imm].tag == XI_C_STR) {
	    if (!xi_m12s1_str_idx_ok(pt, consts[in->imm].idx)) return 0;
	  } else if (consts[in->imm].tag != XI_C_NIL &&
		     consts[in->imm].tag != XI_C_FALSE &&
		     consts[in->imm].tag != XI_C_TRUE &&
		     consts[in->imm].tag != XI_C_NUM) return 0;
	} else if (op == XI_OP_MOV || op == XI_OP_NOT ||
		   op == XI_OP_UNM) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs) return 0;
	} else if (op == XI_OP_ADD || op == XI_OP_SUB ||
		   op == XI_OP_MUL || op == XI_OP_DIV ||
		   op == XI_OP_MOD || op == XI_OP_EQ ||
		   op == XI_OP_NE || op == XI_OP_LT ||
		   op == XI_OP_LE || op == XI_OP_GT ||
		   op == XI_OP_GE) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	      in->b >= xi->ndefs) return 0;
	} else if (op == XI_OP_BR) {
	  if (in->def != XI_NODEF) return 0;
	} else if (op == XI_OP_BRTRUE || op == XI_OP_BRFALSE) {
	  if (in->def != XI_NODEF || in->a >= xi->ndefs) return 0;
	} else if (op == XI_OP_GETUPVAL) {
	  if (in->def >= xi->ndefs ||
	      in->imm >= (uint32_t)pt->sizeuv ||
	      in->imm >= (uint32_t)fn->l.nupvalues ||
	      in->a != XI_NODEF || in->b != XI_NODEF) return 0;
	  if (lj_xi_norm_bc(L, pt, in->srcpc) == 0 ||
	      bc_op(lj_xi_norm_bc(L, pt, in->srcpc)) != BC_UGET)
	    return 0;
	  if (!xi_m12_slot_ok(xi, ds, in->def,
			      bc_a(lj_xi_norm_bc(L, pt, in->srcpc)))) return 0;
	} else if (op == XI_OP_TGETV || op == XI_OP_TGETS ||
		   op == XI_OP_TGETB) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	      in->srcpc == 0) return 0;
	  norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
	  bcop_op = bc_op(norm_ins);
	  if (op == XI_OP_TGETV) {
	    if (in->b >= xi->ndefs || bcop_op != BC_TGETV) return 0;
	  } else if (op == XI_OP_TGETS) {
	    if (bcop_op != BC_TGETS ||
		!xi_m12s1_str_idx_ok(pt, in->imm) ||
		in->imm != bc_c(norm_ins)) return 0;
	  } else {
	    if (bcop_op != BC_TGETB || in->imm > 0xffu ||
		in->imm != bc_c(norm_ins)) return 0;
	  }
	  if (!xi_m12_slot_ok(xi, ds, in->def, bc_a(norm_ins))) return 0;
	} else if (op == XI_OP_LEN) {
	  if (in->def >= xi->ndefs || in->a >= xi->ndefs ||
	      in->a == in->def || in->b >= xi->framesize ||
	      in->imm != 0 || in->srcpc == 0 ||
	      !xi_m12_slot_ok(xi, ds, in->def,
			      bc_a(lj_xi_norm_bc(L, pt, in->srcpc))))
	    return 0;
	  norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
	  if (bc_op(norm_ins) != BC_LEN || bc_d(norm_ins) != in->b ||
	      !xi_m12s2_slot_covers(xi, ds, in->a, in->b)) return 0;
	}
	continue;
      }
      if (bl->nsucc != 0 || j + 1 != bl->ninsns || in->srcpc == 0)
	return 0;
      norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
      bcop_op = bc_op(norm_ins);
      if (op == XI_OP_BOUNDARY) {
	if (in->imm >= BC__MAX || (uint32_t)bcop_op != in->imm)
	  return 0;
	kind = xi_m13s1_bc_kind(bcop_op);
      } else {
	uint32_t d = bc_d(norm_ins);
	if ((op == XI_OP_RET0 && !(bcop_op == BC_RET0 ||
				   (bcop_op == BC_RET && d == 1))) ||
	    (op == XI_OP_RET1 && !(bcop_op == BC_RET1 ||
				   (bcop_op == BC_RET && d == 2))) ||
	    (op == XI_OP_RETN && !(bcop_op == BC_RET &&
				   in->imm >= 2 && d == in->imm + 1)))
	  return 0;
	kind = XI_M13S1_BK_RETURN;
      }
      if (kind == XI_M13S1_BK_NONE ||
	  om->effect_class != XI_M13S1_FX_BOUNDARY ||
	  om->boundary_kind != kind || om->guard_mask != 0)
	return 0;
      cont = xi_m13s1_bc_cont(bcop_op, in->srcpc, xi->proto_sizebc);
      if (om->continuation_pc != cont) return 0;
      if (om->arg_count != XI_NODEF && om->arg_count > xi->framesize)
	return 0;
      if (om->result_count != XI_NODEF &&
	  om->result_count > xi->framesize) return 0;
      if (om->arg_count != XI_NODEF && om->arg_count > 0 &&
	  (om->arg_first == XI_NODEF || om->arg_first >= xi->framesize ||
	   om->arg_count > xi->framesize - om->arg_first))
	return 0;
      if (om->result_count != XI_NODEF && om->result_count > 0 &&
	  (om->result_first == XI_NODEF ||
	   om->result_first >= xi->framesize ||
	   om->result_count > xi->framesize - om->result_first)) return 0;
      if (om->arg_count == XI_NODEF &&
	  !(kind == XI_M13S1_BK_CALL || kind == XI_M13S1_BK_TAILCALL ||
	    kind == XI_M13S1_BK_OTHER)) return 0;
      if (om->result_count == XI_NODEF &&
	  !(kind == XI_M13S1_BK_CALL || kind == XI_M13S1_BK_VARARG ||
	    kind == XI_M13S1_BK_RETURN || kind == XI_M13S1_BK_OTHER)) return 0;
      /* Boundary is the only block exit; opaque dynamic ranges cannot flow
      ** into LXIR successors. Explicitly fail closed if any successor exists. */
      if (bl->nsucc != 0) return 0;
      if (neffects == 0 || in->srcpc < first_commit)
	first_commit = in->srcpc;
      neffects++;
    }
  }
  if (meta->neffects != neffects ||
      meta->first_effect_commit_pc != first_commit)
    return 0;
  return 1;
}

static int xi_m13s1_entry_run(lua_State *L, TValue *base, GCfunc *fn,
			      GCproto *pt, LXIR *xi)
{
  XIM13S1Entry *ent;
  XIM13S1Meta *meta;
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs;
  const XIConst *consts;
  const uint32_t *opargs;
  XIM13S1OpMeta *ops;
  const XIDefSlot *ds;
  TValue vals[XI_M13S1_MAX_DEFS];
  TValue slots[256];
  TValue phitmp[XI_M13S1_MAX_PHIS];
  global_State *g;
  uint32_t bcur, predidx, i, j, ndefs, framesize;
  uint32_t last_pc = 1, resume_pc = 1;
  if (!L || !base || !fn || !isluafunc(fn) || !pt || !xi) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if ((xi->flags & (XI_F_M11_ENTRY | XI_F_M11S2_ENTRY |
		    XI_F_M12S1_ENTRY | XI_F_M12S2_ENTRY |
		    XI_F_CALLFRAME)) ||
      !(xi->flags & XI_F_M13S1_ENTRY)) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  ent = xi_m13s1_find(pt, xi);
  if (!ent) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  g = G(L);
  if (g->hookmask || g->userhookmask || g->bpactive ||
#if LJ_HASJIT
      G2J(g)->state != LJ_TRACE_IDLE || tvref(g->jit_base) != NULL ||
#endif
      L != mainthread(g)) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if (g->gc.gc_busy != 0 || g->gc.alloclimit != 0 ||
      g->gc.limit_pending != 0 || g->gc.limit_busy != 0 ||
      g->gc.limit_suspend != 0 || g->gc.limit_bypass != 0 ||
      (int)g->gc.state > (int)GCSatomic) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  if (pt->flags & (PROTO_CHILD|PROTO_FFI|PROTO_NOJIT|PROTO_ILOOP)) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  meta = ent->meta;
  if (xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION_V7 ||
      xi->ncallsites != 0 || xi->size < sizeof(LXIR) ||
      !meta || meta->magic != XI_M13S1_META_MAGIC ||
      xi->ndefs > XI_M13S1_MAX_DEFS || xi->framesize > 255 ||
      meta->total_size != (uint32_t)(sizeof(XIM13S1Meta) +
				    (size_t)xi->ninsns * sizeof(XIM13S1OpMeta))) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  phis = xi_phis(xi);
  phiargs = xi_phiargs(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  ops = xi_m13s1_ops(meta);
  ds = xi_defslots(xi);
  ndefs = xi->ndefs;
  framesize = xi->framesize;
  if (!xi_m13s1_meta_preflight(L, pt, fn, xi, meta, blocks, insns, phis,
			       phiargs, consts, opargs, ops)) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  for (i = 0; i < ndefs; i++) setnilV(&vals[i]);
  for (i = 0; i < framesize; i++) setnilV(&slots[i]);
  for (i = 0; i < xi->numparams && i < framesize; i++)
    copyTV(L, &slots[i], &base[i]);
  bcur = xi->entry;
  predidx = 0;
  if (bcur >= xi->nblocks) {
    xi_m13s1_stats.declined++;
    return XI_EXEC_ENTRY_FALLBACK;
  }
  xi_m12s1_fill_frame(L, base, slots, framesize);
  for (;;) {
    const XIBlock *bl;
    uint32_t next_edge = 0;
    if (bcur >= xi->nblocks) {
      resume_pc = last_pc;
      goto m13s1_deopt;
    }
    bl = &blocks[bcur];
    if (bl->first_insn > xi->ninsns ||
	bl->ninsns > xi->ninsns - bl->first_insn ||
	bl->ninsns == 0) {
      resume_pc = last_pc;
      goto m13s1_deopt;
    }
    if (bl->nphis) {
      if (bl->nphis > XI_M13S1_MAX_PHIS ||
	  (uint64_t)bl->first_phi + bl->nphis > xi->nphis) {
	resume_pc = last_pc;
	goto m13s1_deopt;
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	uint32_t arg;
	if ((uint64_t)p->arg_first + predidx >= xi->nphiargs) {
	  resume_pc = last_pc;
	  goto m13s1_deopt;
	}
	arg = phiargs[p->arg_first + predidx];
	if (arg >= ndefs) {
	  resume_pc = last_pc;
	  goto m13s1_deopt;
	}
	phitmp[j] = vals[arg];
      }
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	if (p->def >= ndefs || p->slot >= framesize ||
	    !xi_m12_slot_ok(xi, ds, p->def, p->slot)) {
	  resume_pc = last_pc;
	  goto m13s1_deopt;
	}
	copyTV(L, &vals[p->def], &phitmp[j]);
	if (!xi_m12s1_store_def(L, xi, base, slots, p->def,
				&vals[p->def])) {
	  resume_pc = last_pc;
	  goto m13s1_deopt;
	}
      }
    }
    for (j = 0; j < bl->ninsns; j++) {
      uint32_t idx = bl->first_insn + j;
      const XIInsn *in;
      const XIM13S1OpMeta *om;
      uint32_t op, def;
      if (idx >= xi->ninsns) {
	resume_pc = last_pc;
	goto m13s1_deopt;
      }
      in = &insns[idx];
      om = &ops[idx];
      op = in->op;
      def = in->def;
      last_pc = in->srcpc;
      if (om->op != op || om->srcpc != in->srcpc ||
	  om->resume_pc != in->srcpc || in->srcpc >= xi->proto_sizebc) {
	resume_pc = in->srcpc;
	goto m13s1_deopt;
      }
      switch (op) {
      case XI_OP_PARAM:
	if (def >= ndefs || in->imm >= xi->numparams ||
	    in->imm >= framesize) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	copyTV(L, &vals[def], &base[in->imm]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
      case XI_OP_CONST:
	if (def >= ndefs || in->imm >= xi->nconsts ||
	    (consts[in->imm].tag == XI_C_STR &&
	     !xi_m12s1_str_idx_ok(pt, consts[in->imm].idx)) ||
	    !xi_set_const(L, &vals[def], &consts[in->imm], pt) ||
	    !xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
      case XI_OP_MOV:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	copyTV(L, &vals[def], &vals[in->a]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
      case XI_OP_GETUPVAL: {
	GCobj *uvo;
	GCupval *uv;
	if (def >= ndefs || in->imm >= (uint32_t)pt->sizeuv ||
	    in->imm >= (uint32_t)fn->l.nupvalues ||
	    in->a != XI_NODEF || in->b != XI_NODEF) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	uvo = gcref(fn->l.uvptr[in->imm]);
	if (!uvo) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	uv = gco2uv(uvo);
	copyTV(L, &vals[def], uvval(uv));
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
	}
      case XI_OP_TGETV: {
	cTValue *btv;
	TValue key;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	copyTV(L, &key, &vals[in->b]);
	if (!xi_key_ok(&key)) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	tv = lj_tab_get(L, tabV(btv), &key);
	copyTV(L, &vals[def], tv);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
	}
      case XI_OP_TGETS: {
	cTValue *btv;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs ||
	    !xi_m12s1_str_idx_ok(pt, in->imm) || om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	tv = lj_tab_getstr(tabV(btv), gco2str(xi_kgc(pt, in->imm)));
	if (tv) copyTV(L, &vals[def], tv); else setnilV(&vals[def]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
	}
      case XI_OP_TGETB: {
	cTValue *btv;
	cTValue *tv;
	if (def >= ndefs || in->a >= ndefs || in->imm > 0xffu ||
	    om->srcpc == 0) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	btv = &vals[in->a];
	if (!tvistab(btv) || tabref(tabV(btv)->metatable) != NULL) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	tv = lj_tab_getint(tabV(btv), (int32_t)in->imm);
	if (tv) copyTV(L, &vals[def], tv); else setnilV(&vals[def]);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
	}
      case XI_OP_LEN: {
	MSize len;
	if (def >= ndefs || in->a >= ndefs || in->b >= framesize ||
	    in->imm != 0 || in->a == def ||
	    !xi_m12s2_slot_covers(xi, ds, in->a, in->b)) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	if (tvisstr(&vals[in->a])) {
	  len = strV(&vals[in->a])->len;
	} else if (tvistab(&vals[in->a]) &&
		   tabref(tabV(&vals[in->a])->metatable) == NULL) {
	  len = lj_tab_len(tabV(&vals[in->a]));
	} else {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
#if LJ_DUALNUM
	setintV(&vals[def], (int32_t)len);
#else
	setnumV(&vals[def], (lua_Number)(int32_t)len);
#endif
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
	}
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD:
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_m11_arith(L, op, &vals[in->a], &vals[in->b],
			  &vals[def]) ||
	    !xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
      case XI_OP_UNM:
	if (def >= ndefs || in->a >= ndefs ||
	    !tvisnumber(&vals[in->a])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
#if LJ_DUALNUM
	if (tvisint(&vals[in->a])) {
	  int32_t v = intV(&vals[in->a]);
	  if (v == 0) setnumV(&vals[def], -0.0);
	  else if (v == -2147483647 - 1)
	    setnumV(&vals[def], 2147483648.0);
	  else setintV(&vals[def], -v);
	} else {
	  setnumV(&vals[def], -xi_tonum(&vals[in->a]));
	}
#else
	setnumV(&vals[def], -xi_tonum(&vals[in->a]));
#endif
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
      case XI_OP_EQ: case XI_OP_NE: {
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs ||
	    !xi_equal_dyn(&vals[in->a], &vals[in->b], &r)) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	setboolV(&vals[def], op == XI_OP_EQ ? r : !r);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
	}
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE: {
	cTValue *va = &vals[in->a];
	cTValue *vb = &vals[in->b];
	int r;
	if (def >= ndefs || in->a >= ndefs || in->b >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	if (tvisnumber(va) && tvisnumber(vb)) {
	  lua_Number x = xi_tonum(va), y = xi_tonum(vb);
	  switch (op) {
	  case XI_OP_LT: r = (x < y); break;
	  case XI_OP_LE: r = (x <= y); break;
	  case XI_OP_GT: r = !(x <= y); break;
	  default: r = !(x < y); break;
	  }
	} else if (tvisstr(va) && tvisstr(vb)) {
	  int32_t cr = lj_str_cmp(strV(va), strV(vb));
	  switch (op) {
	  case XI_OP_LT: r = (cr < 0); break;
	  case XI_OP_LE: r = (cr <= 0); break;
	  case XI_OP_GT: r = (cr > 0); break;
	  default: r = (cr >= 0); break;
	  }
	} else {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	setboolV(&vals[def], r);
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
	}
      case XI_OP_NOT:
	if (def >= ndefs || in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	setboolV(&vals[def], !xi_truthy(&vals[in->a]));
	if (!xi_m12s1_store_def(L, xi, base, slots, def, &vals[def])) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	break;
      case XI_OP_BR:
	next_edge = 0;
	goto m13s1_term;
      case XI_OP_BRTRUE:
      case XI_OP_BRFALSE:
	if (in->a >= ndefs) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	next_edge = op == XI_OP_BRTRUE ?
	  (xi_truthy(&vals[in->a]) ? 0 : 1) :
	  (xi_truthy(&vals[in->a]) ? 1 : 0);
	goto m13s1_term;
      case XI_OP_BOUNDARY:
      case XI_OP_RET0:
      case XI_OP_RET1:
      case XI_OP_RETN: {
	uint32_t kind = om->boundary_kind;
	BCIns norm_ins = lj_xi_norm_bc(L, pt, in->srcpc);
	BCOp bcop = bc_op(norm_ins);
	{
	  uint32_t want_cont =
	    xi_m13s1_bc_cont(bcop, in->srcpc, xi->proto_sizebc);
	  if (om->effect_class != XI_M13S1_FX_BOUNDARY ||
	    om->guard_mask != 0 || in->srcpc == 0 ||
	    om->continuation_pc != want_cont ||
	    (op == XI_OP_BOUNDARY &&
	     (in->imm >= BC__MAX || (uint32_t)bcop != in->imm ||
	      kind != xi_m13s1_bc_kind(bcop))) ||
	    (op != XI_OP_BOUNDARY && kind != XI_M13S1_BK_RETURN)) {
	  resume_pc = om->resume_pc;
	  goto m13s1_deopt;
	}
	}
	xi_m12s1_fill_frame(L, base, slots, framesize);
	xi_m13s1_stats.executed++;
	switch (kind) {
	case XI_M13S1_BK_CALL: xi_m13s1_stats.call_boundaries++; break;
	case XI_M13S1_BK_TAILCALL:
	  xi_m13s1_stats.tailcall_boundaries++; break;
	case XI_M13S1_BK_VARARG:
	  xi_m13s1_stats.vararg_boundaries++; break;
	case XI_M13S1_BK_UPWRITE:
	  xi_m13s1_stats.upvalue_write_boundaries++; break;
	case XI_M13S1_BK_RETURN:
	  xi_m13s1_stats.return_boundaries++; break;
	default:
	  xi_m13s1_stats.other_boundaries++; break;
	}
	return (int)in->srcpc;
	}
      default:
	resume_pc = om->resume_pc;
	goto m13s1_deopt;
      }
      continue;
    m13s1_term:
      {
	uint32_t tgt;
	if (next_edge >= bl->nsucc) {
	  resume_pc = last_pc;
	  goto m13s1_deopt;
	}
	tgt = bl->succ[next_edge];
	if (tgt >= xi->nblocks ||
	    bl->succ_pred[next_edge] >= blocks[tgt].npreds) {
	  resume_pc = last_pc;
	  goto m13s1_deopt;
	}
	predidx = bl->succ_pred[next_edge];
	bcur = tgt;
      }
    }
  }
 m13s1_deopt:
  if (resume_pc == 0 || resume_pc >= xi->proto_sizebc)
    resume_pc = (last_pc > 0 && last_pc < xi->proto_sizebc) ? last_pc : 1;
  xi_m12s1_fill_frame(L, base, slots, framesize);
  xi_m13s1_stats.deopts++;
  xi_m13s1_stats.guard_failures++;
  return (int)resume_pc;
}

static int xi_m11_reject_lua(lua_State *L, const char *msg)
{
  xi_m11_stats.rejected++;
  lua_pushnil(L);
  lua_pushstring(L, msg && msg[0] ? msg : "M11 reject");
  return 2;
}

static int xi_m11_optin_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi, *nxi = NULL;
  XIM11Entry *ent;
  char err[160];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base)))
    return xi_m11_reject_lua(L, "expected a Lua function");
  fn = funcV(L->base);
  pt = funcproto(fn);
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP))
    return xi_m11_reject_lua(L, "XI M11 prototype has unsupported flags");
  xi = proto_xi(pt);
  if (xi) {
    if (xi_is_callframe(xi))
      return xi_m11_reject_lua(L,
	"XI v5 callframe sidecar rejected by M11 opt-in");
    if (xi->version == LXIR_VERSION_V7)
      return xi_m11_reject_lua(L,
	"M11 opt-in rejected: v7 sidecar unsupported (M13-S1 only)");
    if ((xi->flags & (XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) ||
	xi_m12s2_find(pt, xi))
      return xi_m11_reject_lua(L,
	"M11 opt-in rejected: active M12-S2 entry marker");
    if ((xi->flags & (XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) ||
	xi_m13s1_find(pt, xi))
      return xi_m11_reject_lua(L,
	"M11 opt-in rejected: active/incompatible M13-S1 marker");
    if ((xi->flags & XI_F_M12S1_ENTRY) || xi_m12_find(pt, xi))
      return xi_m11_reject_lua(L,
	"M11 opt-in rejected: active M12-S1 entry marker");
    if ((xi->flags & XI_F_M11S2_ENTRY) || xi_m11_find(pt, xi, 1))
      return xi_m11_reject_lua(L,
	"M11 opt-in rejected: active M11-S2 entry marker");
    if (xi->flags & XI_F_M11S2_VERIFIED)
      return xi_m11_reject_lua(L,
	"M11 opt-in rejected: M11-S2 sidecar provenance present");
    ent = xi_m11_find(pt, xi, 0);
    if (ent && (xi->flags & XI_F_M11_ENTRY)) {
      /* Idempotent runtime opt-in: no wrapper/recompile/attach side effect. */
      lua_pushvalue(L, 1);
      return 1;
    }
    err[0] = '\0';
    {
      char verr[160];
      verr[0] = '\0';
      if (!lj_xi_verify(L, pt, xi, verr, sizeof(verr))) {
        char msg[200];
        snprintf(msg, sizeof(msg), "M11 requires verified v4 LXIR: %s",
                 verr[0] ? verr : "verification failed");
        return xi_m11_reject_lua(L, msg);
      }
    }
    if (!xi_m11_attach_meta(L, pt, xi, err, sizeof(err))) {
      xi_m11_stats.rejected++;
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "M11 metadata rejected");
      return 2;
    }
    xi_m11_stats.compiled++;
    lua_pushvalue(L, 1);
    return 1;
  }
  err[0] = '\0';
  if (!lj_xi_compile_m11_proto(L, pt, &nxi, err, sizeof(err))) {
    return xi_m11_reject_lua(L, err[0] ? err : "XI compile failed");
  }
  if (!xi_m11_attach_meta(L, pt, nxi, err, sizeof(err))) {
    lj_mem_free(G(L), nxi, nxi->size);
    xi_m11_stats.rejected++;
    lua_pushnil(L);
    lua_pushstring(L, err[0] ? err : "M11 metadata rejected");
    return 2;
  }
  setmref(pt->xi, nxi);
  xi_m11_stats.compiled++;
  lua_pushvalue(L, 1);
  return 1;
}

static int xi_m11s2_reject_lua(lua_State *L, const char *msg)
{
  xi_m11s2_stats.rejected++;
  lua_pushnil(L);
  lua_pushstring(L, msg && msg[0] ? msg : "M11-S2 reject");
  return 2;
}

static int xi_m11s2_optin_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi, *nxi = NULL;
  XIM11Entry *ent;
  char err[160];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base)))
    return xi_m11s2_reject_lua(L, "expected a Lua function");
  fn = funcV(L->base);
  pt = funcproto(fn);
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP))
    return xi_m11s2_reject_lua(L,
      "XI M11-S2 prototype has unsupported flags");
  xi = proto_xi(pt);
  if (xi) {
    if (xi_is_callframe(xi))
      return xi_m11s2_reject_lua(L,
	"XI v5 callframe sidecar rejected by M11-S2 opt-in");
    if (xi->version == LXIR_VERSION_V7)
      return xi_m11s2_reject_lua(L,
	"M11-S2 opt-in rejected: v7 sidecar unsupported (M13-S1 only)");
    if ((xi->flags & (XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) ||
	xi_m12s2_find(pt, xi))
      return xi_m11s2_reject_lua(L,
	"M11-S2 opt-in rejected: active M12-S2 entry marker");
    if ((xi->flags & (XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) ||
	xi_m13s1_find(pt, xi))
      return xi_m11s2_reject_lua(L,
	"M11-S2 opt-in rejected: active/incompatible M13-S1 marker");
    if ((xi->flags & XI_F_M12S1_ENTRY) || xi_m12_find(pt, xi))
      return xi_m11s2_reject_lua(L,
	"M11-S2 opt-in rejected: active M12-S1 entry marker");
    if ((xi->flags & XI_F_M11_ENTRY) || xi_m11_find(pt, xi, 0))
      return xi_m11s2_reject_lua(L,
	"M11-S2 opt-in rejected: active M11-S1 entry marker");
    if (xi->flags & XI_F_M11S2_ENTRY) {
      ent = xi_m11_find(pt, xi, 1);
      if (ent) {
	/* Idempotent runtime opt-in: no wrapper/recompile/attach effect. */
	lua_pushvalue(L, 1);
	return 1;
      }
      return xi_m11s2_reject_lua(L,
	"M11-S2 opt-in rejected: inconsistent M11-S2 entry marker");
    }
    if (xi_m11_find(pt, xi, 1))
      return xi_m11s2_reject_lua(L,
	"M11-S2 opt-in rejected: inconsistent M11-S2 entry registry");
    err[0] = '\0';
    {
      char verr[160];
      verr[0] = '\0';
      if (!lj_xi_verify(L, pt, xi, verr, sizeof(verr))) {
	char msg[200];
	snprintf(msg, sizeof(msg),
		 "M11-S2 requires verified v4 LXIR: %s",
		 verr[0] ? verr : "verification failed");
	return xi_m11s2_reject_lua(L, msg);
      }
    }
    if (!xi_m11_attach_meta_s2(L, pt, xi, err, sizeof(err))) {
      xi_m11s2_stats.rejected++;
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "M11-S2 metadata rejected");
      return 2;
    }
    xi_m11s2_stats.compiled++;
    lua_pushvalue(L, 1);
    return 1;
  }
  err[0] = '\0';
  if (!lj_xi_compile_m11s2_proto(L, pt, &nxi, err, sizeof(err))) {
    return xi_m11s2_reject_lua(L, err[0] ? err : "XI compile failed");
  }
  if (!xi_m11_attach_meta_s2(L, pt, nxi, err, sizeof(err))) {
    lj_mem_free(G(L), nxi, nxi->size);
    xi_m11s2_stats.rejected++;
    lua_pushnil(L);
    lua_pushstring(L, err[0] ? err : "M11-S2 metadata rejected");
    return 2;
  }
  setmref(pt->xi, nxi);
  xi_m11s2_stats.compiled++;
  lua_pushvalue(L, 1);
  return 1;
}

static void xi_m11_push_stat(lua_State *L, const char *name, uint64_t v)
{
  lua_pushnumber(L, (lua_Number)v);
  lua_setfield(L, -2, name);
}

static int xi_m11_stats_lua(lua_State *L)
{
  /* Canonical M11-S1 entry counters only. Keep this surface minimal: the
  ** W3 verifier enumerates numeric stats keys and its own probe loops must
  ** stay below the LuaJIT hotloop threshold when JIT is enabled. Internal
  ** detail counters remain in xi_m11_stats for implementation accounting.
  */
  lua_createtable(L, 0, 8);
  xi_m11_push_stat(L, "entry_compiled", xi_m11_stats.compiled);
  xi_m11_push_stat(L, "entry_rejected", xi_m11_stats.rejected);
  xi_m11_push_stat(L, "entry_executed", xi_m11_stats.executed);
  xi_m11_push_stat(L, "entry_deopts", xi_m11_stats.deopts);
  xi_m11_push_stat(L, "entry_guard_failures", xi_m11_stats.guard_failures);
  xi_m11_push_stat(L, "entry_replays", xi_m11_stats.replays);
  xi_m11_push_stat(L, "entry_declined", xi_m11_stats.declined);
  return 1;
}

static int xi_m11_statsreset_lua(lua_State *L)
{
  memset(&xi_m11_stats, 0, sizeof(xi_m11_stats));
  return 0;
}

static int xi_m11s2_stats_lua(lua_State *L)
{
  lua_createtable(L, 0, 8);
  xi_m11_push_stat(L, "entry_compiled", xi_m11s2_stats.compiled);
  xi_m11_push_stat(L, "entry_rejected", xi_m11s2_stats.rejected);
  xi_m11_push_stat(L, "entry_executed", xi_m11s2_stats.executed);
  xi_m11_push_stat(L, "entry_deopts", xi_m11s2_stats.deopts);
  xi_m11_push_stat(L, "entry_guard_failures",
		   xi_m11s2_stats.guard_failures);
  xi_m11_push_stat(L, "entry_replays", xi_m11s2_stats.replays);
  xi_m11_push_stat(L, "entry_declined", xi_m11s2_stats.declined);
  return 1;
}

static int xi_m11s2_statsreset_lua(lua_State *L)
{
  memset(&xi_m11s2_stats, 0, sizeof(xi_m11s2_stats));
  return 0;
}


static int xi_m12_reject_lua(lua_State *L, const char *msg)
{
  xi_m12_stats.rejected++;
  lua_pushnil(L);
  lua_pushstring(L, msg && msg[0] ? msg : "M12-S1 reject");
  return 2;
}

static int xi_m12_optin_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi, *nxi = NULL;
  XIM12Entry *ent;
  char err[160];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base)))
    return xi_m12_reject_lua(L, "expected a Lua function");
  fn = funcV(L->base);
  pt = funcproto(fn);
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
		   PROTO_NOJIT|PROTO_ILOOP))
    return xi_m12_reject_lua(L,
      "XI M12-S1 prototype has unsupported flags");
  xi = proto_xi(pt);
  if (xi) {
    if (xi_is_callframe(xi))
      return xi_m12_reject_lua(L,
	"XI v5 callframe sidecar rejected by M12-S1 opt-in");
    if (xi->version == LXIR_VERSION_V7)
      return xi_m12_reject_lua(L,
	"M12-S1 opt-in rejected: v7 sidecar unsupported (M13-S1 only)");
    if ((xi->flags & (XI_F_M12S2_ENTRY|XI_F_M12S2_VERIFIED)) ||
	xi_m12s2_find(pt, xi))
      return xi_m12_reject_lua(L,
	"M12-S1 opt-in rejected: active M12-S2 entry marker");
    if ((xi->flags & (XI_F_M13S1_ENTRY|XI_F_M13S1_VERIFIED)) ||
	xi_m13s1_find(pt, xi))
      return xi_m12_reject_lua(L,
	"M12-S1 opt-in rejected: active/incompatible M13-S1 marker");
    if ((xi->flags & XI_F_M11_ENTRY) || xi_m11_find(pt, xi, 0))
      return xi_m12_reject_lua(L,
	"M12-S1 opt-in rejected: active M11-S1 entry marker");
    if ((xi->flags & XI_F_M11S2_ENTRY) || xi_m11_find(pt, xi, 1))
      return xi_m12_reject_lua(L,
	"M12-S1 opt-in rejected: active M11-S2 entry marker");
    if (xi->flags & XI_F_M12S1_ENTRY) {
      ent = xi_m12_find(pt, xi);
      if (ent) {
	lua_pushvalue(L, 1);
	return 1; /* idempotent: original function identity, no recompile */
      }
      return xi_m12_reject_lua(L,
	"M12-S1 opt-in rejected: inconsistent M12-S1 entry marker");
    }
    if (xi_m12_find(pt, xi))
      return xi_m12_reject_lua(L,
	"M12-S1 opt-in rejected: inconsistent M12-S1 entry registry");
    err[0] = '\0';
    {
      char verr[160];
      verr[0] = '\0';
      if (!lj_xi_verify(L, pt, xi, verr, sizeof(verr))) {
	char msg[200];
	snprintf(msg, sizeof(msg),
		 "M12-S1 requires verified v4 LXIR: %s",
		 verr[0] ? verr : "verification failed");
	return xi_m12_reject_lua(L, msg);
      }
    }
    if (!xi_m12_attach_meta(L, pt, xi, err, sizeof(err))) {
      xi_m12_stats.rejected++;
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "M12-S1 metadata rejected");
      return 2;
    }
    xi_m12_stats.compiled++;
    lua_pushvalue(L, 1);
    return 1;
  }
  err[0] = '\0';
  if (!lj_xi_compile_m12s1_proto(L, pt, &nxi, err, sizeof(err)))
    return xi_m12_reject_lua(L, err[0] ? err : "XI compile failed");
  if (!xi_m12_attach_meta(L, pt, nxi, err, sizeof(err))) {
    lj_mem_free(G(L), nxi, nxi->size);
    xi_m12_stats.rejected++;
    lua_pushnil(L);
    lua_pushstring(L, err[0] ? err : "M12-S1 metadata rejected");
    return 2;
  }
  setmref(pt->xi, nxi);
  xi_m12_stats.compiled++;
  lua_pushvalue(L, 1);
  return 1;
}

static int xi_m12s2_reject_lua(lua_State *L, const char *msg)
{
  xi_m12s2_stats.rejected++;
  lua_pushnil(L);
  lua_pushstring(L, msg && msg[0] ? msg : "M12-S2 reject");
  return 2;
}

static int xi_m12s2_optin_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi, *nxi = NULL;
  XIM12S2Entry *ent;
  char err[160];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base)))
    return xi_m12s2_reject_lua(L, "expected a Lua function");
  fn = funcV(L->base);
  pt = funcproto(fn);
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI|
                   PROTO_NOJIT|PROTO_ILOOP))
    return xi_m12s2_reject_lua(L,
      "XI M12-S2 prototype has unsupported flags");
  xi = proto_xi(pt);
  if (xi) {
    if (xi_is_callframe(xi))
      return xi_m12s2_reject_lua(L,
        "XI v5 callframe sidecar rejected by M12-S2 opt-in");
    if ((xi->flags & (XI_F_M11_ENTRY|XI_F_M11S2_ENTRY|
                      XI_F_M11S2_VERIFIED|XI_F_M12S1_ENTRY|
                      XI_F_M12S1_VERIFIED|XI_F_M13S1_ENTRY|
                      XI_F_M13S1_VERIFIED|XI_F_CALLFRAME)) ||
        xi_m11_find(pt, xi, 0) || xi_m11_find(pt, xi, 1) ||
        xi_m12_find(pt, xi) || xi_m13s1_find(pt, xi))
      return xi_m12s2_reject_lua(L,
        "M12-S2 opt-in rejected: active/incompatible other-mode entry marker");
    if (xi->flags & XI_F_M12S2_ENTRY) {
      ent = xi_m12s2_find(pt, xi);
      if (ent) {
        /* Idempotent runtime opt-in: exact original identity, no recompile,
        ** no metadata/registry mutation and no entry_compiled increment. */
        lua_pushvalue(L, 1);
        return 1;
      }
      return xi_m12s2_reject_lua(L,
        "M12-S2 opt-in rejected: inconsistent M12-S2 entry marker");
    }
    if (xi_m12s2_find(pt, xi))
      return xi_m12s2_reject_lua(L,
        "M12-S2 opt-in rejected: inconsistent M12-S2 entry registry");
    if (xi->version != LXIR_VERSION_V6)
      return xi_m12s2_reject_lua(L,
        "M12-S2 requires verified v6 LXIR sidecar (existing v4/v5 not replaced)");
    err[0] = '\0';
    {
      char verr[160];
      verr[0] = '\0';
      if (!lj_xi_verify(L, pt, xi, verr, sizeof(verr))) {
        char msg[200];
        snprintf(msg, sizeof(msg), "M12-S2 requires verified v6 LXIR: %s",
                 verr[0] ? verr : "verification failed");
        return xi_m12s2_reject_lua(L, msg);
      }
    }
    if (!xi_m12s2_attach_meta(L, pt, xi, err, sizeof(err))) {
      xi_m12s2_stats.rejected++;
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "M12-S2 metadata rejected");
      return 2;
    }
    xi_m12s2_stats.compiled++;
    lua_pushvalue(L, 1);
    return 1;
  }
  err[0] = '\0';
  if (!lj_xi_compile_m12s2_proto(L, pt, &nxi, err, sizeof(err)))
    return xi_m12s2_reject_lua(L, err[0] ? err : "XI compile failed");
  if (!xi_m12s2_attach_meta(L, pt, nxi, err, sizeof(err))) {
    lj_mem_free(G(L), nxi, nxi->size);
    xi_m12s2_stats.rejected++;
    lua_pushnil(L);
    lua_pushstring(L, err[0] ? err : "M12-S2 metadata rejected");
    return 2;
  }
  setmref(pt->xi, nxi);
  xi_m12s2_stats.compiled++;
  lua_pushvalue(L, 1);
  return 1;
}

static int xi_m12s2_stats_lua(lua_State *L)
{
  lua_createtable(L, 0, 10);
  xi_m11_push_stat(L, "entry_compiled", xi_m12s2_stats.compiled);
  xi_m11_push_stat(L, "entry_rejected", xi_m12s2_stats.rejected);
  xi_m11_push_stat(L, "entry_executed", xi_m12s2_stats.executed);
  xi_m11_push_stat(L, "entry_deopts", xi_m12s2_stats.deopts);
  xi_m11_push_stat(L, "entry_guard_failures",
                   xi_m12s2_stats.guard_failures);
  xi_m11_push_stat(L, "entry_replays", xi_m12s2_stats.replays);
  xi_m11_push_stat(L, "entry_declined", xi_m12s2_stats.declined);
  xi_m11_push_stat(L, "entry_postcommit_deopts",
                   xi_m12s2_stats.postcommit_deopts);
  xi_m11_push_stat(L, "entry_cat_commits", xi_m12s2_stats.cat_commits);
  xi_m11_push_stat(L, "entry_len_commits", xi_m12s2_stats.len_commits);
  return 1;
}

static int xi_m12s2_statsreset_lua(lua_State *L)
{
  memset(&xi_m12s2_stats, 0, sizeof(xi_m12s2_stats));
  return 0;
}

static int xi_m13s1_reject_lua(lua_State *L, const char *msg)
{
  xi_m13s1_stats.rejected++;
  lua_pushnil(L);
  lua_pushstring(L, msg && msg[0] ? msg : "M13-S1 reject");
  return 2;
}

#if LJ_HASJIT
/* M13-S1 clean activation must not leave pre-existing default-JIT traces on
** the proto (e.g. patched BC_JFUNCF headers) that would bypass the M13 entry
** marker. Refuse opt-in pre-effect while JIT/GC trace hazards are active so
** no partial marker/flush state can occur.
*/
static int xi_m13s1_jit_optin_hazard(lua_State *L)
{
  global_State *g = G(L);
  jit_State *J = L2J(L);
  return (g->hookmask & HOOK_GC) != 0 ||
	 J->state != LJ_TRACE_IDLE ||
	 tvref(g->jit_base) != NULL;
}
#endif

static int xi_m13s1_optin_lua(lua_State *L)
{
  GCfunc *fn;
  GCproto *pt;
  LXIR *xi, *nxi = NULL;
  XIM13S1Entry *ent;
  char err[160];
  if (L->base >= L->top || !tvisfunc(L->base) ||
      !isluafunc(funcV(L->base)))
    return xi_m13s1_reject_lua(L, "expected a Lua function");
  fn = funcV(L->base);
  pt = funcproto(fn);
  if (pt->flags & (PROTO_CHILD|PROTO_FFI|PROTO_NOJIT|PROTO_ILOOP))
    return xi_m13s1_reject_lua(L,
      "XI M13-S1 prototype has unsupported flags");
#if LJ_HASJIT
  if (xi_m13s1_jit_optin_hazard(L))
    return xi_m13s1_reject_lua(L,
      "M13-S1 opt-in rejected: active JIT/GC trace hazard");
#endif
  xi = proto_xi(pt);
  if (xi) {
    if (xi_is_callframe(xi))
      return xi_m13s1_reject_lua(L,
	"XI v5 callframe sidecar rejected by M13-S1 opt-in");
    if ((xi->flags & (XI_F_M11_ENTRY|XI_F_M11S2_ENTRY|
		      XI_F_M11S2_VERIFIED|XI_F_M12S1_ENTRY|
		      XI_F_M12S1_VERIFIED|XI_F_M12S2_ENTRY|
		      XI_F_M12S2_VERIFIED|XI_F_CALLFRAME)) ||
	xi_m11_find(pt, xi, 0) || xi_m11_find(pt, xi, 1) ||
	xi_m12_find(pt, xi) || xi_m12s2_find(pt, xi))
      return xi_m13s1_reject_lua(L,
	"M13-S1 opt-in rejected: active/incompatible other-mode entry marker");
    if (xi->flags & XI_F_M13S1_ENTRY) {
      ent = xi_m13s1_find(pt, xi);
      if (ent) {
	lua_pushvalue(L, 1);
	return 1;  /* idempotent: original identity, no recompile/mutation */
      }
      return xi_m13s1_reject_lua(L,
	"M13-S1 opt-in rejected: inconsistent M13-S1 entry marker");
    }
    if (xi_m13s1_find(pt, xi))
      return xi_m13s1_reject_lua(L,
	"M13-S1 opt-in rejected: inconsistent M13-S1 entry registry");
    if (xi->version != LXIR_VERSION_V7)
      return xi_m13s1_reject_lua(L,
	"M13-S1 requires verified v7 LXIR sidecar (existing v4/v5/v6 not replaced)");
    err[0] = '\0';
    {
      char verr[160];
      verr[0] = '\0';
      if (!lj_xi_verify(L, pt, xi, verr, sizeof(verr))) {
	char msg[200];
	snprintf(msg, sizeof(msg), "M13-S1 requires verified v7 LXIR: %s",
		 verr[0] ? verr : "verification failed");
	return xi_m13s1_reject_lua(L, msg);
      }
    }
    if (!xi_m13s1_attach_meta(L, pt, xi, err, sizeof(err))) {
      xi_m13s1_stats.rejected++;
      lua_pushnil(L);
      lua_pushstring(L, err[0] ? err : "M13-S1 metadata rejected");
      return 2;
    }
#if LJ_HASJIT
    if (pt->trace)
      lj_trace_flushproto(G(L), pt);
#endif
    xi_m13s1_stats.compiled++;
    lua_pushvalue(L, 1);
    return 1;
  }
  err[0] = '\0';
  if (!lj_xi_compile_m13s1_proto(L, pt, &nxi, err, sizeof(err)))
    return xi_m13s1_reject_lua(L, err[0] ? err : "XI compile failed");
  if (!xi_m13s1_attach_meta(L, pt, nxi, err, sizeof(err))) {
    lj_mem_free(G(L), nxi, nxi->size);
    xi_m13s1_stats.rejected++;
    lua_pushnil(L);
    lua_pushstring(L, err[0] ? err : "M13-S1 metadata rejected");
    return 2;
  }
  setmref(pt->xi, nxi);
#if LJ_HASJIT
  if (pt->trace)
    lj_trace_flushproto(G(L), pt);
#endif
  xi_m13s1_stats.compiled++;
  lua_pushvalue(L, 1);
  return 1;
}

static int xi_m13s1_stats_lua(lua_State *L)
{
  lua_createtable(L, 0, 13);
  xi_m11_push_stat(L, "entry_compiled", xi_m13s1_stats.compiled);
  xi_m11_push_stat(L, "entry_rejected", xi_m13s1_stats.rejected);
  xi_m11_push_stat(L, "entry_executed", xi_m13s1_stats.executed);
  xi_m11_push_stat(L, "entry_deopts", xi_m13s1_stats.deopts);
  xi_m11_push_stat(L, "entry_guard_failures",
		   xi_m13s1_stats.guard_failures);
  xi_m11_push_stat(L, "entry_replays", xi_m13s1_stats.replays);
  xi_m11_push_stat(L, "entry_declined", xi_m13s1_stats.declined);
  xi_m11_push_stat(L, "entry_call_boundaries",
		   xi_m13s1_stats.call_boundaries);
  xi_m11_push_stat(L, "entry_tailcall_boundaries",
		   xi_m13s1_stats.tailcall_boundaries);
  xi_m11_push_stat(L, "entry_vararg_boundaries",
		   xi_m13s1_stats.vararg_boundaries);
  xi_m11_push_stat(L, "entry_upvalue_write_boundaries",
		   xi_m13s1_stats.upvalue_write_boundaries);
  xi_m11_push_stat(L, "entry_return_boundaries",
		   xi_m13s1_stats.return_boundaries);
  xi_m11_push_stat(L, "entry_other_boundaries",
		   xi_m13s1_stats.other_boundaries);
  return 1;
}

static int xi_m13s1_statsreset_lua(lua_State *L)
{
  memset(&xi_m13s1_stats, 0, sizeof(xi_m13s1_stats));
  return 0;
}

static int xi_m12_stats_lua(lua_State *L)
{
  lua_createtable(L, 0, 10);
  xi_m11_push_stat(L, "entry_compiled", xi_m12_stats.compiled);
  xi_m11_push_stat(L, "entry_rejected", xi_m12_stats.rejected);
  xi_m11_push_stat(L, "entry_executed", xi_m12_stats.executed);
  xi_m11_push_stat(L, "entry_deopts", xi_m12_stats.deopts);
  xi_m11_push_stat(L, "entry_guard_failures",
		   xi_m12_stats.guard_failures);
  xi_m11_push_stat(L, "entry_replays", xi_m12_stats.replays);
  xi_m11_push_stat(L, "entry_declined", xi_m12_stats.declined);
  xi_m11_push_stat(L, "entry_postcommit_deopts",
		   xi_m12_stats.postcommit_deopts);
  xi_m11_push_stat(L, "entry_alloc_commits", xi_m12_stats.alloc_commits);
  xi_m11_push_stat(L, "entry_store_commits", xi_m12_stats.store_commits);
  return 1;
}

static int xi_m12_statsreset_lua(lua_State *L)
{
  memset(&xi_m12_stats, 0, sizeof(xi_m12_stats));
  return 0;
}

static int xi_selftest_lua(lua_State *L)
{
  char err[160];
  if (!lj_xi_verify_selftest(L, err, sizeof(err)))
    return luaL_error(L, "XI verifier selftest failed: %s",
		      err[0] ? err : "unknown error");
  lua_pushboolean(L, 1);
  return 1;
}

LUALIB_API int luaopen_jit_xi(lua_State *L)
{
  lua_createtable(L, 0, 8);
  lua_pushcfunction(L, xi_compile_lua);
  lua_setfield(L, -2, "compile");
  lua_pushcfunction(L, xi_dump_lua);
  lua_setfield(L, -2, "dump");
  lua_pushcfunction(L, xi_preload_lua);
  lua_setfield(L, -2, "preload");
  lua_pushcfunction(L, xi_stats_lua);
  lua_setfield(L, -2, "stats");
  lua_pushcfunction(L, xi_statsreset_lua);
  lua_setfield(L, -2, "statsreset");
  lua_pushcfunction(L, xi_selftest_lua);
  lua_setfield(L, -2, "_verify_selftest");
  lua_createtable(L, 0, 3);
  lua_pushcfunction(L, xi_m11_optin_lua);
  lua_setfield(L, -2, "optin");
  lua_pushcfunction(L, xi_m11_stats_lua);
  lua_setfield(L, -2, "stats");
  lua_pushcfunction(L, xi_m11_statsreset_lua);
  lua_setfield(L, -2, "statsreset");
  lua_setfield(L, -2, "m11");
  lua_createtable(L, 0, 3);
  lua_pushcfunction(L, xi_m11s2_optin_lua);
  lua_setfield(L, -2, "optin");
  lua_pushcfunction(L, xi_m11s2_stats_lua);
  lua_setfield(L, -2, "stats");
  lua_pushcfunction(L, xi_m11s2_statsreset_lua);
  lua_setfield(L, -2, "statsreset");
  lua_setfield(L, -2, "m11s2");
  lua_createtable(L, 0, 3);
  lua_pushcfunction(L, xi_m12_optin_lua);
  lua_setfield(L, -2, "optin");
  lua_pushcfunction(L, xi_m12_stats_lua);
  lua_setfield(L, -2, "stats");
  lua_pushcfunction(L, xi_m12_statsreset_lua);
  lua_setfield(L, -2, "statsreset");
  lua_setfield(L, -2, "m12s1");
  lua_createtable(L, 0, 3);
  lua_pushcfunction(L, xi_m12s2_optin_lua);
  lua_setfield(L, -2, "optin");
  lua_pushcfunction(L, xi_m12s2_stats_lua);
  lua_setfield(L, -2, "stats");
  lua_pushcfunction(L, xi_m12s2_statsreset_lua);
  lua_setfield(L, -2, "statsreset");
  lua_setfield(L, -2, "m12s2");
  lua_createtable(L, 0, 3);
  lua_pushcfunction(L, xi_m13s1_optin_lua);
  lua_setfield(L, -2, "optin");
  lua_pushcfunction(L, xi_m13s1_stats_lua);
  lua_setfield(L, -2, "stats");
  lua_pushcfunction(L, xi_m13s1_statsreset_lua);
  lua_setfield(L, -2, "statsreset");
  lua_setfield(L, -2, "m13s1");
  lj_xi_jit_reg(L);
  return 1;
}

void lj_xi_reg(lua_State *L)
{
  ptrdiff_t topoff = savestack(L, L->top);
  lua_getfield(L, LUA_GLOBALSINDEX, LUA_JITLIBNAME);
  if (tvistab(L->top-1)) {
    luaopen_jit_xi(L);
    lua_pushvalue(L, -1);
    lua_setfield(L, -3, "xi");
    luaL_findtable(L, LUA_REGISTRYINDEX, "_LOADED", 4);
    lua_pushvalue(L, -2);  /* module */
    lua_setfield(L, -2, LUA_JITLIBNAME ".xi");
    L->top--;  /* pop _LOADED */
  }
  L->top = restorestack(L, topoff);
  lj_lib_prereg(L, LUA_JITLIBNAME ".xi", luaopen_jit_xi, tabref(L->env));
}
