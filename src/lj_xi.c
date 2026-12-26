/*
** XI-SSA runtime, Lua API and statistics (M0 subset).
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Executes immutable XI IR over real Lua TValue stack slots. The wrapper
** never re-enters the bytecode interpreter on its XI path: unsupported
** argument types fall back to the original Lua function before any effect.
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
#include "lj_xi.h"

/* -- Statistics ---------------------------------------------------------- */

typedef struct XIStats {
  uint64_t compiled;
  uint64_t rejected;
  uint64_t fallbacks;
  uint64_t executed;
  uint64_t xi_insns;
  uint64_t reused;
} XIStats;

static XIStats xi_stats;

/* -- Numeric / boolean helpers ------------------------------------------- */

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

static int xi_equal(cTValue *a, cTValue *b)
{
  if (tvisnumber(a) && tvisnumber(b)) {
    lua_Number x = xi_tonum(a), y = xi_tonum(b);
    return x == y;
  }
  if (tvisnil(a)) return tvisnil(b);
  if (tvisbool(a)) return tvisbool(b) && boolV(a) == boolV(b);
  return 0;
}

static LJ_AINLINE void xi_set_const(TValue *o, const XIConst *k)
{
  switch (k->tag) {
  case XI_C_NIL: setnilV(o); break;
  case XI_C_FALSE: setboolV(o, 0); break;
  case XI_C_TRUE: setboolV(o, 1); break;
  case XI_C_NUM: setnumV(o, k->num); break;
  default: setnilV(o); break;  /* verifier prevents this */
  }
}

/* -- Bytecode-free XI execution ------------------------------------------ */

static int xi_exec(lua_State *L, const LXIR *xi, int nargs)
{
  const XIBlock *blocks = xi_blocks(xi);
  const XIInsn *insns = xi_insns(xi);
  const XIPhi *phis = xi_phis(xi);
  const uint32_t *phiargs = xi_phiargs(xi);
  const XIConst *consts = xi_consts(xi);
  uint32_t ndefs = xi->ndefs;
  uint32_t nparams = xi->numparams;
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
	vals[def] = L->base[in->imm];
	break;
      case XI_OP_CONST:
	xi_set_const(&vals[def], &consts[in->imm]);
	break;
      case XI_OP_MOV:
	vals[def] = vals[in->a];
	break;
      case XI_OP_ADD: case XI_OP_SUB: case XI_OP_MUL:
      case XI_OP_DIV: case XI_OP_MOD: {
	lua_Number x = xi_tonum(&vals[in->a]);
	lua_Number y = xi_tonum(&vals[in->b]);
	int aop;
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
	setnumV(&vals[def], -xi_tonum(&vals[in->a]));
	break;
      case XI_OP_EQ:
	setboolV(&vals[def], xi_equal(&vals[in->a], &vals[in->b]));
	break;
      case XI_OP_NE:
	setboolV(&vals[def], !xi_equal(&vals[in->a], &vals[in->b]));
	break;
      case XI_OP_LT: case XI_OP_LE: case XI_OP_GT: case XI_OP_GE: {
	lua_Number x = xi_tonum(&vals[in->a]);
	lua_Number y = xi_tonum(&vals[in->b]);
	int r;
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
  (void)nparams;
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
  uint32_t i;
  if (!xi)
    return xi_fallback(L, nargs);
  for (i = 0; i < xi->numparams; i++) {
    if ((int)i >= nargs || !tvisnumber(&L->base[i]))
      return xi_fallback(L, nargs);
  }
  xi_stats.executed++;
  return xi_exec(L, xi, nargs);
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
  lua_createtable(L, 0, 9);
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
