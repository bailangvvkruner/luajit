/*
** XI-SSA M4 JIT consumer: verified numeric/read-only-table loop XI IR -> trace IR.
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

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#include "lj_obj.h"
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
#endif

/* -- Separate M4 JIT statistics ----------------------------------------- */

typedef struct XIJitStats {
  uint64_t compile_attempts;
  uint64_t compile_rejections;
  uint64_t trace_built;
  uint64_t trace_aborts;
} XIJitStats;

static XIJitStats xi_jit_stats;

static int xi_jit_stats_lua(lua_State *L)
{
  lua_createtable(L, 0, 4);
  lua_pushnumber(L, (lua_Number)xi_jit_stats.compile_attempts);
  lua_setfield(L, -2, "compile_attempts");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.compile_rejections);
  lua_setfield(L, -2, "compile_rejections");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.trace_built);
  lua_setfield(L, -2, "trace_built");
  lua_pushnumber(L, (lua_Number)xi_jit_stats.trace_aborts);
  lua_setfield(L, -2, "trace_aborts");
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
  if (pt->flags & (PROTO_VARARG|PROTO_CHILD|PROTO_FFI)) {
    xi_jit_stats.compile_rejections++;
    lua_pushnil(L);
    lua_pushliteral(L, "prototype has unsupported flags for M4 JIT");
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
      lua_pushliteral(L, "XI IR is not eligible for M4 numeric/table loop JIT");
      return 2;
    }
    if (!attached && tmp) setmref(pt->xi, tmp);
    lj_trace_flushproto(G(L), pt);
  }
  lua_pushvalue(L, 1);
  lua_pushcclosure(L, xi_jit_call, 1);
  return 1;
#endif
}

void lj_xi_jit_reg(lua_State *L)
{
  lua_createtable(L, 0, 3);
  lua_pushcfunction(L, xi_jit_compile_lua);
  lua_setfield(L, -2, "compile");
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
  XI_DK_TAB = 2,
  XI_DK_DYN = 3,	/* table-load result (or MOV of one) */
  XI_DK_OTHER = 4
};

typedef struct XIRecScratch {
  TRef *trefs;		/* SSA def -> numeric/table TRef (0 = unset) */
  TRef *rawtrefs;	/* SSA def -> original TRef for snapshots/slot map */
  TRef *slotnum;	/* slot cache for numeric entry SLOADs */
  TRef *slottab;	/* slot cache for table entry SLOADs */
  uint32_t *defconst;	/* def -> constant index or XI_NODEF */
  uint8_t *definloop;	/* 0 outside, 1 header, 2 latch */
  uint8_t *defkind;	/* XI_DK_* */
  uint8_t *defphi;	/* def is a PHI (header/other) */
  uint8_t *tabguarded;	/* per table base def metatable guard emitted */
  uint32_t ndefs;
  uint32_t framesize;
} XIRecScratch;

static void xi_jit_free_scratch(jit_State *J)
{
  if (J->xi_tmp) {
    lj_mem_free(G(J->L), J->xi_tmp, J->xi_tmpsz);
    J->xi_tmp = NULL;
    J->xi_tmpsz = 0;
  }
}

void lj_xi_jit_trace_stopped(struct jit_State *J)
{
  xi_jit_free_scratch(J);
  if (J->xi_trace) {
    xi_jit_stats.trace_built++;
    J->xi_trace = 0;
  }
}

void lj_xi_jit_trace_aborted(struct jit_State *J)
{
  xi_jit_free_scratch(J);
  if (J->xi_trace) {
    xi_jit_stats.trace_aborts++;
    J->xi_trace = 0;
  }
}

int lj_xi_jit_root_blocked(struct jit_State *J)
{
  LXIR *xi;
  if (!J->pt || !J->pc) return 0;
  xi = proto_xi(J->pt);
  if (!xi || xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION ||
      !(xi->flags & XI_F_JIT_ELIGIBLE))
    return 0;
  if (bc_op(*J->pc) == BC_LOOP && xi->nloops == 1 &&
      proto_bcpos(J->pt, J->pc) == xi_loops(xi)[0].loop_pc)
    return 0;
  return 1;
}

int lj_xi_jit_side_blocked(struct jit_State *J)
{
  LXIR *xi;
  if (J->pt) {
    xi = proto_xi(J->pt);
    if (xi && xi->magic == LXIR_MAGIC && xi->version == LXIR_VERSION &&
	(xi->flags & XI_F_JIT_ELIGIBLE))
      return 1;
  }
  if (J->parent > 0 && (MSize)J->parent < J->sizetrace &&
      gcref(J->trace[J->parent]) != NULL) {
    GCtrace *T = traceref(J, J->parent);
    GCproto *pt = &gcref(T->startpt)->pt;
    if (pt) {
      xi = proto_xi(pt);
      if (xi && xi->magic == LXIR_MAGIC && xi->version == LXIR_VERSION &&
	  (xi->flags & XI_F_JIT_ELIGIBLE))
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

/* Typed entry SLOAD with typecheck, cached once per slot/type. The actual
** runtime value is validated at trace-build time so table/key TValues used
** by the recorder are concrete; future mismatches exit via the SLOAD guard.
*/
static TRef xi_load_slot(jit_State *J, XIRecScratch *sc,
			 uint32_t slot, IRType t)
{
  TRef tr;
  TRef *cache;
  const TValue *tv;
  if (slot >= sc->framesize)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (t == IRT_NUM)
    cache = &sc->slotnum[slot];
  else if (t == IRT_TAB)
    cache = &sc->slottab[slot];
  else
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (*cache) return *cache;
  tv = &J->L->base[slot];
  if (t == IRT_NUM) {
    if (!tvisnumber(tv))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
  } else {
    if (!tvistab(tv))
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    /* Trace build requires a plain table; mutations are guarded in-trace. */
    if (tabref(tabV(tv)->metatable) != NULL)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
  }
  tr = xi_emitir_raw(J, IRTG(IR_SLOAD, t),
		     (int32_t)J->baseslot + (int32_t)slot,
		     IRSLOAD_TYPECHECK);
  *cache = tr;
  J->base[slot] = tr;
  return tr;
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

static void xi_write_defslot(jit_State *J, XIRecScratch *sc,
			     const XIDefSlot *ds, TRef tr)
{
  uint32_t k;
  if (ds->slot == XI_NOSLOT) return;
  if (ds->nslots == 0 || ds->slot >= sc->framesize ||
      ds->slot + ds->nslots > sc->framesize)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  for (k = 0; k < ds->nslots; k++)
    J->base[ds->slot + k] = tr;
}

/* Emit a raw read-only table load via the official raw-index recorder
** (idxchain == 0), with an exit snapshot at the source table PC and a
** one-time metatable-null guard per base def. Returns the normalized
** numeric TRef for numeric uses and stores the original load TRef in
** *raw_out for snapshot/slot fidelity. Non-table/meta bases, nonnumeric
** keys and nonnumeric load results abort the trace cleanly.
*/
static TRef xi_emit_table_read(jit_State *J, XIRecScratch *sc,
			       const XIInsn *in, const LXIR *xi,
			       const XIConst *consts,
			       const XIDefSlot *defslots,
			       const BCIns *bc, GCproto *pt,
			       TRef *raw_out)
{
  RecordIndex ix;
  TValue keyv;
  TRef base, key = 0, loaded, numtr;
  uint32_t bd = in->a, kd;
  const TValue *btv;
  const XIDefSlot *ds;
  if (bd >= sc->ndefs || bd >= xi->ndefs ||
      sc->defkind[bd] != XI_DK_TAB || sc->definloop[bd] != 0)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  ds = &defslots[bd];
  if (ds->slot == XI_NOSLOT || ds->nslots != 1 || ds->slot >= sc->framesize)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  base = xi_get_tref(J, sc, bd);
  if (!tref_istab(base))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  btv = &J->L->base[ds->slot];
  if (!tvistab(btv))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (tabref(tabV(btv)->metatable) != NULL)
    lj_trace_err(J, LJ_TRERR_BADTYPE);

  switch (in->op) {
  case XI_OP_TGETS: {
    GCobj *g;
    if (in->imm >= pt->sizekgc || in->imm >= xi->proto_sizekgc)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    g = xi_kgc(pt, in->imm);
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
    const TValue *ktv;
    const XIDefSlot *kds;
    kd = in->b;
    if (kd >= sc->ndefs || kd >= xi->ndefs ||
	sc->defkind[kd] != XI_DK_NUM)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    if (sc->defconst[kd] != XI_NODEF) {
      const XIConst *k;
      if (sc->defconst[kd] >= xi->nconsts)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      k = &consts[sc->defconst[kd]];
      if (k->tag != XI_C_NUM)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      setnumV(&keyv, k->num);
    } else if (sc->defphi[kd]) {
      kds = &defslots[kd];
      if (kds->slot == XI_NOSLOT || kds->nslots != 1 ||
	  kds->slot >= sc->framesize)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      ktv = &J->L->base[kds->slot];
      if (!tvisnumber(ktv))
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      copyTV(J->L, &keyv, ktv);
    } else if (sc->definloop[kd] == 0) {
      kds = &defslots[kd];
      if (kds->slot == XI_NOSLOT || kds->nslots != 1 ||
	  kds->slot >= sc->framesize)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      ktv = &J->L->base[kds->slot];
      if (!tvisnumber(ktv))
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      copyTV(J->L, &keyv, ktv);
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

  if (in->srcpc >= pt->sizebc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  J->pc = bc + in->srcpc;
  /* Exit snapshot at the table instruction: any guard below re-executes
  ** exactly this bytecode instruction in the interpreter. */
  lj_snap_add(J);

  if (!sc->tabguarded[bd]) {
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
  if (!tref_isnum(loaded) && !tref_isint(loaded))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (tref_isint(loaded))
    numtr = xi_emitir(J, IRTN(IR_CONV), loaded, IRCONV_NUM_INT);
  else
    numtr = loaded;
  *raw_out = loaded;
  return numtr;
}

static void xi_emit_numeric_data(jit_State *J, XIRecScratch *sc,
				 const XIInsn *in, const LXIR *xi,
				 const XIConst *consts,
				 const XIDefSlot *defslots,
				 const BCIns *bc, GCproto *pt)
{
  uint32_t op = in->op, def = in->def;
  TRef tr, raw = 0, ra, rb;
  if (def >= sc->ndefs) lj_trace_err(J, LJ_TRERR_BADTYPE);
  switch (op) {
  case XI_OP_CONST: {
    const XIConst *k;
    if (in->imm >= xi->nconsts) lj_trace_err(J, LJ_TRERR_BADTYPE);
    k = &consts[in->imm];
    if (k->tag == XI_C_NUM) tr = lj_ir_knum(J, k->num);
    else if (k->tag == XI_C_NIL) tr = TREF_NIL;
    else if (k->tag == XI_C_FALSE) tr = TREF_FALSE;
    else if (k->tag == XI_C_TRUE) tr = TREF_TRUE;
    else lj_trace_err(J, LJ_TRERR_BADTYPE);
    break;
    }
  case XI_OP_MOV:
    tr = xi_get_tref(J, sc, in->a);
    raw = xi_get_rawtref(J, sc, in->a);
    break;
  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL: case XI_OP_DIV: {
    IROp irop = (IROp)((int)IR_ADD + (int)(op - XI_OP_ADD));
    ra = xi_get_tref(J, sc, in->a);
    rb = xi_get_tref(J, sc, in->b);
    tr = xi_emitir(J, IRTN(irop), ra, rb);
    break;
    }
  case XI_OP_MOD: {
    TRef q, m;
    ra = xi_get_tref(J, sc, in->a);
    rb = xi_get_tref(J, sc, in->b);
    q = xi_emitir(J, IRTN(IR_DIV), ra, rb);
    q = xi_emitir(J, IRTN(IR_FPMATH), q, IRFPM_FLOOR);
    m = xi_emitir(J, IRTN(IR_MUL), q, rb);
    tr = xi_emitir(J, IRTN(IR_SUB), ra, m);
    break;
    }
  case XI_OP_UNM:
    ra = xi_get_tref(J, sc, in->a);
    tr = xi_emitir(J, IRTN(IR_NEG), ra, lj_ir_ksimd(J, LJ_KSIMD_NEG));
    break;
  case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
    tr = xi_emit_table_read(J, sc, in, xi, consts, defslots, bc, pt, &raw);
    break;
  default:
    lj_trace_err(J, LJ_TRERR_BADTYPE);
    return;
  }
  if (raw == 0) raw = tr;
  sc->trefs[def] = tr;
  sc->rawtrefs[def] = raw;
  xi_write_defslot(J, sc, &defslots[def], raw);
}

/* Build a root loop trace directly from verified v4 XI IR (M4: closed
** numeric loop with optional read-only table loads).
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
  const uint32_t *phiargs;
  const uint32_t *preds;
  const XIConst *consts;
  const XIDefSlot *defslots;
  const XILoop *lp;
  const XIBlock *hb, *lb;
  const XIInsn *cmp, *br;
  BCIns *bc;
  uint32_t n, ndefs, framesize, i, j;
  uint32_t header, latch, loop_pc, entry_pc, exit_pc;
  uint32_t predidx_latch = XI_NODEF;
  int latch_is_succ0;
  size_t off_trefs, off_rawtrefs, off_slotnum, off_slottab;
  size_t off_defconst, off_definloop, off_defkind, off_defphi;
  size_t off_tabguarded, off_philive, tmpsz;
  XIRecScratch *sc;
  void *mem;
  TRef tr, raw, ra, rb;

  if (!pt || !J->startpc || J->parent != 0 || J->exitno != 0) return 0;
  xi = proto_xi(pt);
  if (!xi || xi->magic != LXIR_MAGIC || xi->version != LXIR_VERSION ||
      xi->size < sizeof(LXIR) || !(xi->flags & XI_F_JIT_ELIGIBLE))
    return 0;
  /* From here on this trace is an XI trace attempt. */
  J->xi_trace = 1;
  if (xi->nloops != 1) lj_trace_err(J, LJ_TRERR_BADTYPE);
  lp = &xi_loops(xi)[0];
  if (!(lp->flags & XI_LOOP_SIMPLE) ||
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
  hb = &blocks[header];
  lb = &blocks[latch];
  if (hb->ninsns < 2 || lb->ninsns < 1 ||
      (uint64_t)hb->first_insn + hb->ninsns > xi->ninsns ||
      (uint64_t)lb->first_insn + lb->ninsns > xi->ninsns ||
      (uint64_t)hb->first_phi + hb->nphis > xi->nphis ||
      (uint64_t)hb->first_pred + hb->npreds > xi->npreds ||
      (uint64_t)lb->first_pred + lb->npreds > xi->npreds ||
      hb->npreds != 2 || lb->npreds != 1 ||
      preds[lb->first_pred] != header)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  cmp = &insns[hb->first_insn + hb->ninsns - 2];
  br = &insns[hb->first_insn + hb->ninsns - 1];
  if (br->op != XI_OP_BRTRUE || br->a != cmp->def ||
      hb->nsucc != 2 ||
      !((hb->succ[0] == latch) ^ (hb->succ[1] == latch)))
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  latch_is_succ0 = (hb->succ[0] == latch);
  for (i = 0; i < hb->npreds; i++) {
    if (preds[hb->first_pred + i] == latch) {
      predidx_latch = i;
      break;
    }
  }
  if (predidx_latch == XI_NODEF)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  if (cmp->srcpc + 1 >= pt->sizebc ||
      bc_op(bc[cmp->srcpc + 1]) != BC_JMP)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  {
    uint32_t cmp_pc = cmp->srcpc;
    int64_t taken = (int64_t)cmp_pc + 2 + (int64_t)bc_j(bc[cmp_pc + 1]);
    uint32_t fall = cmp_pc + 2;
    if (taken < 0 || taken >= (int64_t)pt->sizebc)
      lj_trace_err(J, LJ_TRERR_BADTYPE);
    exit_pc = latch_is_succ0 ? fall : (uint32_t)taken;
  }
  if (exit_pc >= pt->sizebc || exit_pc == loop_pc || exit_pc == entry_pc)
    lj_trace_err(J, LJ_TRERR_BADTYPE);

  /* Allocate one scratch block and register it for abort cleanup. */
  off_trefs = 0;
  off_rawtrefs = (off_trefs + (size_t)ndefs * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_slotnum = (off_rawtrefs + (size_t)ndefs * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_slottab = (off_slotnum + (size_t)framesize * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_defconst = (off_slottab + (size_t)framesize * sizeof(TRef) + 3u) & ~(size_t)3u;
  off_definloop = (off_defconst + (size_t)ndefs * sizeof(uint32_t) + 3u) & ~(size_t)3u;
  off_defkind = off_definloop + (size_t)ndefs;
  off_defphi = off_defkind + (size_t)ndefs;
  off_tabguarded = off_defphi + (size_t)ndefs;
  off_philive = (off_tabguarded + (size_t)ndefs + 3u) & ~(size_t)3u;
  tmpsz = off_philive + (size_t)hb->nphis;
  if (tmpsz > (size_t)LJ_MAX_MEM)
    lj_trace_err(J, LJ_TRERR_BADTYPE);
  mem = lj_mem_new(J->L, (GCSize)tmpsz);
  J->xi_tmp = mem;
  J->xi_tmpsz = tmpsz;
  {
    /* Recompute pointers using local variables (no separate allocation). */
    TRef *trefs = (TRef *)((char *)mem + off_trefs);
    TRef *rawtrefs = (TRef *)((char *)mem + off_rawtrefs);
    TRef *slotnum = (TRef *)((char *)mem + off_slotnum);
    TRef *slottab = (TRef *)((char *)mem + off_slottab);
    uint32_t *defconst = (uint32_t *)((char *)mem + off_defconst);
    uint8_t *definloop = (uint8_t *)((char *)mem + off_definloop);
    uint8_t *defkind = (uint8_t *)((char *)mem + off_defkind);
    uint8_t *defphi = (uint8_t *)((char *)mem + off_defphi);
    uint8_t *tabguarded = (uint8_t *)((char *)mem + off_tabguarded);
    uint8_t *philive = (uint8_t *)((char *)mem + off_philive);
    XIRecScratch local;
    local.trefs = trefs;
    local.rawtrefs = rawtrefs;
    local.slotnum = slotnum;
    local.slottab = slottab;
    local.defconst = defconst;
    local.definloop = definloop;
    local.defkind = defkind;
    local.defphi = defphi;
    local.tabguarded = tabguarded;
    local.ndefs = ndefs;
    local.framesize = framesize;
    sc = &local;
    memset(trefs, 0, (size_t)ndefs * sizeof(TRef));
    memset(rawtrefs, 0, (size_t)ndefs * sizeof(TRef));
    memset(slotnum, 0, (size_t)framesize * sizeof(TRef));
    memset(slottab, 0, (size_t)framesize * sizeof(TRef));
    for (i = 0; i < ndefs; i++) defconst[i] = XI_NODEF;
    memset(definloop, 0, ndefs);
    memset(defkind, 0, ndefs);
    memset(defphi, 0, ndefs);
    memset(tabguarded, 0, ndefs);
    memset(philive, 0, hb->nphis);
    for (i = 0; i < n; i++) {
      const XIBlock *bl = &blocks[i];
      if ((uint64_t)bl->first_phi + bl->nphis > xi->nphis ||
	  (uint64_t)bl->first_insn + bl->ninsns > xi->ninsns)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	if (p->def >= ndefs || p->slot >= framesize)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
	if (i == header) definloop[p->def] = 1;
	defphi[p->def] = 1;
	defkind[p->def] = XI_DK_NUM;
      }
      for (j = 0; j < bl->ninsns; j++) {
	const XIInsn *in = &insns[bl->first_insn + j];
	if (in->def != XI_NODEF) {
	  if (in->def >= ndefs) lj_trace_err(J, LJ_TRERR_BADTYPE);
	  if (in->op == XI_OP_CONST) {
	    if (in->imm >= xi->nconsts) lj_trace_err(J, LJ_TRERR_BADTYPE);
	    defconst[in->def] = in->imm;
	  }
	  if (i == header) definloop[in->def] = 1;
	  else if (i == latch) definloop[in->def] = 2;
	  switch (in->op) {
	  case XI_OP_PARAM: {
	    uint8_t r;
	    if (in->imm >= xi->numparams)
	      lj_trace_err(J, LJ_TRERR_BADTYPE);
	    r = xi_paramreq(xi)[in->imm];
	    if ((r & ~(XI_PREQ_NUM|XI_PREQ_TAB)) != 0 ||
		((r & XI_PREQ_NUM) != 0 && (r & XI_PREQ_TAB) != 0))
	      lj_trace_err(J, LJ_TRERR_BADTYPE);
	    defkind[in->def] = (r & XI_PREQ_TAB) ? XI_DK_TAB : XI_DK_NUM;
	    break;
	    }
	  case XI_OP_CONST:
	    defkind[in->def] = (consts[in->imm].tag == XI_C_NUM) ?
			       XI_DK_NUM : XI_DK_OTHER;
	    break;
	  case XI_OP_MOV:
	    break;
	  case XI_OP_TGETV: case XI_OP_TGETS: case XI_OP_TGETB:
	    defkind[in->def] = XI_DK_DYN;
	    break;
	  case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	  case XI_OP_DIV: case XI_OP_MOD: case XI_OP_UNM:
	    defkind[in->def] = XI_DK_NUM;
	    break;
	  default:
	    defkind[in->def] = XI_DK_OTHER;
	    break;
	  }
	}
      }
    }
    /* Resolve MOV def kinds through their source chain. */
    for (i = 0; i <= ndefs; i++) {
      int changed = 0;
      uint32_t bi, bj;
      for (bi = 0; bi < n; bi++) {
	const XIBlock *bl = &blocks[bi];
	for (bj = 0; bj < bl->ninsns; bj++) {
	  const XIInsn *in = &insns[bl->first_insn + bj];
	  if (in->op == XI_OP_MOV && in->def != XI_NODEF) {
	    uint32_t d = in->def, a = in->a;
	    uint8_t k;
	    if (d >= ndefs || a >= ndefs)
	      lj_trace_err(J, LJ_TRERR_BADTYPE);
	    k = defkind[a];
	    if (k != XI_DK_NONE && defkind[d] != k) {
	      defkind[d] = k;
	      changed = 1;
	    }
	  }
	}
      }
      if (!changed) break;
    }
    for (i = 0; i < ndefs; i++) {
      if (defkind[i] == XI_DK_NONE)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
    }
    for (j = 0; j < hb->nphis; j++) {
      const XIPhi *p = &phis[hb->first_phi + j];
      if (p->def >= ndefs || p->slot >= framesize)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      definloop[p->def] = 1;
    }

    J->maxslot = framesize;
    J->pc = bc + entry_pc;
    /* Snapshot #0: empty slot map at loop body entry. */
    lj_snap_add(J);

    /* Determine which header PHIs are read inside the trace. Dead PHIs
    ** (typically loop-local temps with an entry-nil incoming value) are
    ** not SLOADed/guarded and need no entry TRef. */
    {
      int changed = 1;
#define XI_MARK_PHIDEF(d_) do { \
	uint32_t d__ = (d_); \
	for (pj = 0; pj < hb->nphis; pj++) { \
	  if (phis[hb->first_phi + pj].def == d__ && !philive[pj]) { \
	    philive[pj] = 1; changed = 1; \
	  } \
	} \
      } while (0)
      uint32_t pj;
      XI_MARK_PHIDEF(cmp->a);
      XI_MARK_PHIDEF(cmp->b);
      for (j = 0; j + 2 < hb->ninsns; j++) {
	const XIInsn *in = &insns[hb->first_insn + j];
	switch (in->op) {
	case XI_OP_MOV: case XI_OP_UNM:
	  XI_MARK_PHIDEF(in->a);
	  break;
	case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	case XI_OP_DIV: case XI_OP_MOD:
	  XI_MARK_PHIDEF(in->a); XI_MARK_PHIDEF(in->b);
	  break;
	case XI_OP_TGETV:
	  XI_MARK_PHIDEF(in->a); XI_MARK_PHIDEF(in->b);
	  break;
	case XI_OP_TGETS: case XI_OP_TGETB:
	  XI_MARK_PHIDEF(in->a);
	  break;
	default:
	  break;
	}
      }
      for (j = 0; j + 1 < lb->ninsns; j++) {
	const XIInsn *in = &insns[lb->first_insn + j];
	switch (in->op) {
	case XI_OP_MOV: case XI_OP_UNM:
	  XI_MARK_PHIDEF(in->a);
	  break;
	case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	case XI_OP_DIV: case XI_OP_MOD:
	  XI_MARK_PHIDEF(in->a); XI_MARK_PHIDEF(in->b);
	  break;
	case XI_OP_TGETV:
	  XI_MARK_PHIDEF(in->a); XI_MARK_PHIDEF(in->b);
	  break;
	case XI_OP_TGETS: case XI_OP_TGETB:
	  XI_MARK_PHIDEF(in->a);
	  break;
	default:
	  break;
	}
      }
      while (changed) {
	changed = 0;
	for (pj = 0; pj < hb->nphis; pj++) {
	  const XIPhi *p = &phis[hb->first_phi + pj];
	  if (philive[pj]) {
	    uint32_t k;
	    if (p->nargs != hb->npreds ||
		(uint64_t)p->arg_first + p->nargs > xi->nphiargs)
	      lj_trace_err(J, LJ_TRERR_BADTYPE);
	    for (k = 0; k < p->nargs; k++)
	      XI_MARK_PHIDEF(phiargs[p->arg_first + k]);
	  }
	}
      }
#undef XI_MARK_PHIDEF
    }

    /* Initial values of live header PHIs from real stack slots. */
    for (j = 0; j < hb->nphis; j++) {
      const XIPhi *p = &phis[hb->first_phi + j];
      if (!philive[j]) continue;
      if (p->def >= ndefs || p->slot >= framesize)
	lj_trace_err(J, LJ_TRERR_BADTYPE);
      tr = xi_load_slot(J, sc, p->slot, IRT_NUM);
      trefs[p->def] = tr;
      rawtrefs[p->def] = tr;
    }

    /* Preload all outside defs referenced by compare/latch/header/TGET/PHI. */
    {
#define XI_PRELOAD_REF(d_) do { \
	uint32_t d__ = (d_); \
	TRef tr__ = 0; \
	if (d__ >= ndefs) lj_trace_err(J, LJ_TRERR_BADTYPE); \
	if (definloop[d__] == 0 && trefs[d__] == 0) { \
	  uint8_t kd__ = defkind[d__]; \
	  if (kd__ == XI_DK_TAB) { \
	    const XIDefSlot *ds__ = &defslots[d__]; \
	    if (ds__->slot == XI_NOSLOT || ds__->nslots != 1 || \
		ds__->slot >= framesize) \
	      lj_trace_err(J, LJ_TRERR_BADTYPE); \
	    tr__ = xi_load_slot(J, sc, ds__->slot, IRT_TAB); \
	  } else if (kd__ == XI_DK_NUM) { \
	    if (defconst[d__] != XI_NODEF) { \
	      const XIConst *k__ = &consts[defconst[d__]]; \
	      if (k__->tag != XI_C_NUM) \
		lj_trace_err(J, LJ_TRERR_BADTYPE); \
	      tr__ = lj_ir_knum(J, k__->num); \
	    } else { \
	      const XIDefSlot *ds__ = &defslots[d__]; \
	      if (ds__->slot == XI_NOSLOT || ds__->nslots != 1 || \
		  ds__->slot >= framesize) \
		lj_trace_err(J, LJ_TRERR_BADTYPE); \
	      tr__ = xi_load_slot(J, sc, ds__->slot, IRT_NUM); \
	    } \
	  } else { \
	    lj_trace_err(J, LJ_TRERR_BADTYPE); \
	  } \
	  trefs[d__] = tr__; \
	  rawtrefs[d__] = tr__; \
	} \
      } while (0)
      XI_PRELOAD_REF(cmp->a);
      XI_PRELOAD_REF(cmp->b);
      for (j = 0; j + 2 < hb->ninsns; j++) {
	const XIInsn *in = &insns[hb->first_insn + j];
	switch (in->op) {
	case XI_OP_MOV: case XI_OP_UNM:
	  XI_PRELOAD_REF(in->a);
	  break;
	case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	case XI_OP_DIV: case XI_OP_MOD:
	  XI_PRELOAD_REF(in->a);
	  XI_PRELOAD_REF(in->b);
	  break;
	case XI_OP_TGETV:
	  XI_PRELOAD_REF(in->a);
	  XI_PRELOAD_REF(in->b);
	  break;
	case XI_OP_TGETS: case XI_OP_TGETB:
	  XI_PRELOAD_REF(in->a);
	  break;
	default:
	  break;
	}
      }
      for (j = 0; j + 1 < lb->ninsns; j++) {
	const XIInsn *in = &insns[lb->first_insn + j];
	switch (in->op) {
	case XI_OP_MOV: case XI_OP_UNM:
	  XI_PRELOAD_REF(in->a);
	  break;
	case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
	case XI_OP_DIV: case XI_OP_MOD:
	  XI_PRELOAD_REF(in->a);
	  XI_PRELOAD_REF(in->b);
	  break;
	case XI_OP_TGETV:
	  XI_PRELOAD_REF(in->a);
	  XI_PRELOAD_REF(in->b);
	  break;
	case XI_OP_TGETS: case XI_OP_TGETB:
	  XI_PRELOAD_REF(in->a);
	  break;
	default:
	  break;
	}
      }
      for (j = 0; j < hb->nphis; j++) {
	const XIPhi *p = &phis[hb->first_phi + j];
	uint32_t ad;
	if (!philive[j]) continue;
	if (predidx_latch >= p->nargs)
	  lj_trace_err(J, LJ_TRERR_BADTYPE);
	ad = phiargs[p->arg_first + predidx_latch];
	XI_PRELOAD_REF(ad);
      }
#undef XI_PRELOAD_REF
    }

    /* Emit latch straight-line numeric/table body. */
    for (j = 0; j + 1 < lb->ninsns; j++) {
      const XIInsn *in = &insns[lb->first_insn + j];
      xi_emit_numeric_data(J, sc, in, xi, consts, defslots, bc, pt);
    }

    /* Update live header PHI values from latch incoming args. */
    for (j = 0; j < hb->nphis; j++) {
      const XIPhi *p = &phis[hb->first_phi + j];
      uint32_t ad;
      if (!philive[j]) continue;
      ad = phiargs[p->arg_first + predidx_latch];
      tr = xi_get_tref(J, sc, ad);
      raw = xi_get_rawtref(J, sc, ad);
      trefs[p->def] = tr;
      rawtrefs[p->def] = raw;
      J->base[p->slot] = raw;
    }

    /* Emit header condition data ops for the next iteration's guard. */
    for (j = 0; j + 2 < hb->ninsns; j++) {
      const XIInsn *in = &insns[hb->first_insn + j];
      xi_emit_numeric_data(J, sc, in, xi, consts, defslots, bc, pt);
    }

    /* Header comparison guard: pass only on the latch branch. */
    {
      IROp irop = xi_cmp_irop(cmp->op);
      if (!latch_is_succ0) irop = xi_cmp_neg_irop(irop);
      ra = xi_get_tref(J, sc, cmp->a);
      rb = xi_get_tref(J, sc, cmp->b);
      J->pc = bc + exit_pc;
      lj_snap_add(J);
      xi_emitir(J, IRTG(irop, IRT_NUM), ra, rb);
    }

    /* Loop snapshot at entry_pc, then standard stop. */
    J->pc = bc + entry_pc;
    lj_record_stop(J, LJ_TRLINK_LOOP, J->cur.traceno);
  }
  xi_jit_free_scratch(J);
  return 1;
}

#else  /* !LJ_HASJIT */

void lj_xi_jit_trace_stopped(struct jit_State *J) { UNUSED(J); }
void lj_xi_jit_trace_aborted(struct jit_State *J) { UNUSED(J); }
int lj_xi_jit_side_blocked(struct jit_State *J) { UNUSED(J); return 0; }
int lj_xi_jit_root_blocked(struct jit_State *J) { UNUSED(J); return 0; }
int lj_xi_jit_record_loop(struct jit_State *J) { UNUSED(J); return 0; }

#endif

#undef xi_emitir
#undef xi_emitir_raw
