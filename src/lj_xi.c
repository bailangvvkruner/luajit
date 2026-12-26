/*
** XI-SSA runtime, Lua API and statistics (M1 subset).
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Executes immutable XI IR over real Lua TValue stack slots. The wrapper
** never re-enters the bytecode interpreter on its XI path: unsupported
** argument types fall back to the original Lua function before any XI
** effect; mid-run guards fall back safely because XI can only mutate
** tables allocated by the same call.
*/

#define lj_xi_c
#define LUA_CORE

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
#include "lj_tab.h"
#include "lj_str.h"
#include "lj_xi.h"

#define XI_EXEC_FALLBACK	(-1)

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

/* -- Numeric / boolean / primitive helpers ------------------------------- */

static LJ_AINLINE lua_Number xi_tonum(cTValue *o)
{
  if (LJ_UNLIKELY(tvisint(o)))
    return (lua_Number)intV(o);
  return numV(o);
}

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
  case XI_C_NUM: setnumV(o, k->num); return 1;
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

static int xi_exec(lua_State *L, GCproto *pt, const LXIR *xi, int nargs)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIPhi *phis = xi_phis(xi);
  const uint32_t *phiargs = xi_phiargs(xi);
  const XIConst *consts = xi_consts(xi);
  uint32_t ndefs = xi->ndefs;
  TValue phitmp[256];
  TValue *vals;
  uint32_t bcur = xi->entry;
  uint32_t predidx = 0;
  uint32_t i;

  if (!lua_checkstack(L, (int)ndefs + 4))
    return luaL_error(L, "XI stack overflow");
  vals = L->top;
  for (i = 0; i < ndefs; i++) setnilV(&vals[i]);
  L->top = vals + ndefs;

  for (;;) {
    const XIBlock *bl = &blocks[bcur];
    const XIInsn *in;
    uint32_t next_edge = 0;
    uint32_t j;
    if (bl->nphis) {
      if (bl->nphis > 256)
	return luaL_error(L, "XI PHI overflow");
      for (j = 0; j < bl->nphis; j++) {
	const XIPhi *p = &phis[bl->first_phi + j];
	uint32_t arg = phiargs[p->arg_first + predidx];
	if (arg >= ndefs)
	  return luaL_error(L, "XI PHI arg out of range");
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
      case XI_OP_PARAM:
	if (in->imm < (uint32_t)nargs)
	  vals[def] = L->base[in->imm];
	else
	  setnilV(&vals[def]);
	break;
      case XI_OP_CONST:
	if (!xi_set_const(L, &vals[def], &consts[in->imm], pt))
	  return XI_EXEC_FALLBACK;
	break;
      case XI_OP_MOV:
	vals[def] = vals[in->a];
	break;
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
	if (in->imm >= ndefs)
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
	if (in->imm >= pt->sizekgc)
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
	if (in->imm > 0xffu)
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
	int aop;
	if (!tvisnumber(&vals[in->a]) || !tvisnumber(&vals[in->b]))
	  return XI_EXEC_FALLBACK;
	x = xi_tonum(&vals[in->a]);
	y = xi_tonum(&vals[in->b]);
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
      case XI_OP_RET0:
	L->top = L->base;
	return 0;
      case XI_OP_RET1: {
	TValue rv = vals[in->a];
	L->top = L->base;
	copyTV(L, L->top++, &rv);
	return 1;
      }
      default:
	L->top = L->base;
	return luaL_error(L, "XI invalid opcode");
      }
    }
  xi_term:
    if (next_edge >= bl->nsucc)
      return luaL_error(L, "XI invalid branch edge");
    predidx = bl->succ_pred[next_edge];
    bcur = bl->succ[next_edge];
  }
}

/* -- Fallback and C wrapper ---------------------------------------------- */

static int xi_fallback(lua_State *L, int nargs)
{
  ptrdiff_t oldoff;
  int i;
  xi_stats.fallbacks++;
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

static int xi_call(lua_State *L)
{
  GCfunc *orig = funcV(lj_lib_upvalue(L, 1));
  GCproto *pt = funcproto(orig);
  const LXIR *xi = proto_xi(pt);
  int nargs = (int)(L->top - L->base);
  const uint8_t *preq;
  uint32_t i;
  int res;
  if (!xi)
    return xi_fallback(L, nargs);
  preq = xi_paramreq(xi);
  for (i = 0; i < xi->numparams; i++) {
    uint8_t r = preq[i];
    if (r & XI_PREQ_NUM) {
      if (i >= (uint32_t)nargs || !tvisnumber(&L->base[i]))
	return xi_fallback(L, nargs);
    }
    if (r & XI_PREQ_TAB) {
      if (i >= (uint32_t)nargs || !tvistab(&L->base[i]) ||
	  tabref(tabV(&L->base[i])->metatable) != NULL)
	return xi_fallback(L, nargs);
    }
  }
  res = xi_exec(L, pt, xi, nargs);
  if (res == XI_EXEC_FALLBACK) {
    L->top = L->base + nargs;
    xi_stats.midfallbacks++;
    xi_stats.deopts++;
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
  xi_stats.compiled++;
  lua_pushvalue(L, 1);
  lua_pushcclosure(L, xi_call, 1);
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
  lua_createtable(L, 0, 5);
  lua_pushcfunction(L, xi_compile_lua);
  lua_setfield(L, -2, "compile");
  lua_pushcfunction(L, xi_stats_lua);
  lua_setfield(L, -2, "stats");
  lua_pushcfunction(L, xi_statsreset_lua);
  lua_setfield(L, -2, "statsreset");
  lua_pushcfunction(L, xi_selftest_lua);
  lua_setfield(L, -2, "_verify_selftest");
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
