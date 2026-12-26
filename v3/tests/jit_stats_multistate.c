/*
** Embedded two-state (multi-lua_State) JIT statistics smoke test.
**
** Build from the repository root, e.g.:
**   cc -O0 -g -I src v3/tests/jit_stats_multistate.c src/libluajit.a \
**      -lm -ldl -o /tmp/jit_stats_multistate
**   /tmp/jit_stats_multistate
**
** Verifies that per-state JIT counters and reset/teardown are isolated across
** independently created lua_State instances, including JIT-off states and
** LUAJIT_JITSTATS teardown reporting.
*/
#include <stdio.h>
#include <stdlib.h>

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

static void fail(const char *msg)
{
  fprintf(stderr, "FAIL jit_stats_multistate: %s\n", msg);
  exit(1);
}

static void run_lua(lua_State *L, const char *code)
{
  int rc = luaL_dostring(L, code);
  if (rc != 0) {
    const char *err = lua_tostring(L, -1);
    fprintf(stderr, "FAIL jit_stats_multistate: Lua error: %s\n",
            err ? err : "(non-string error)");
    exit(1);
  }
}

static void init_util(lua_State *L)
{
  run_lua(L,
    "package.path = './src/?.lua;' .. package.path;"
    "_U = require('jit.util');"
    "assert(type(_U.stats) == 'function' and type(_U.statsreset) == 'function')");
}

static void stats_reset(lua_State *L)
{
  lua_getglobal(L, "_U");
  lua_getfield(L, -1, "statsreset");
  lua_call(L, 0, 0);
  lua_pop(L, 1);
}

static long long stats_num(lua_State *L, const char *field)
{
  long long v;
  lua_getglobal(L, "_U");
  lua_getfield(L, -1, "stats");
  lua_call(L, 0, 1);
  lua_getfield(L, -1, field);
  if (!lua_isnumber(L, -1))
    fail("stats field is not numeric");
  v = (long long)lua_tonumber(L, -1);
  lua_pop(L, 1);
  lua_pop(L, 1);
  lua_pop(L, 1);
  return v;
}

static long long stats_nyi(lua_State *L, const char *opcode)
{
  long long v;
  lua_getglobal(L, "_U");
  lua_getfield(L, -1, "stats");
  lua_call(L, 0, 1);
  lua_getfield(L, -1, "nyi_bytecode");
  if (!lua_istable(L, -1))
    fail("nyi_bytecode is not a table");
  lua_getfield(L, -1, opcode);
  v = lua_isnumber(L, -1) ? (long long)lua_tonumber(L, -1) : 0;
  lua_pop(L, 1);
  lua_pop(L, 1);
  lua_pop(L, 1);
  lua_pop(L, 1);
  return v;
}

static lua_State *new_state(void)
{
  lua_State *L = luaL_newstate();
  if (!L)
    fail("luaL_newstate failed");
  luaL_openlibs(L);
  init_util(L);
  return L;
}

int main(void)
{
  lua_State *L1, *L2, *L3, *L4;
  long long s1, c1, a1, nyi1;
  long long s2, c2, a2, nyi2;

  L1 = new_state();
  L2 = new_state();
  L3 = new_state();
  stats_reset(L1);
  stats_reset(L2);
  stats_reset(L3);

  /* Fresh states all start at zero. */
  if (stats_num(L1, "started") != 0 || stats_num(L2, "started") != 0 ||
      stats_num(L3, "started") != 0)
    fail("fresh states do not start at zero");

  /* L1: hot floor-division/compound loop compiles cleanly. */
  run_lua(L1,
    "_G.hot1 = function(n)\n"
    "  local s = 0\n"
    "  for i = 1, n do\n"
    "    local x = i\n"
    "    x //= 3; x += 2; x &= 15\n"
    "    s = s + x\n"
    "  end\n"
    "  return s\n"
    "end");
  run_lua(L1, "_G.r1 = _G.hot1(10000)");
  s1 = stats_num(L1, "started");
  c1 = stats_num(L1, "compiled");
  a1 = stats_num(L1, "aborted");
  if (!(s1 > 0 && c1 > 0 && a1 == 0))
    fail("L1 did not compile floor-division/compound loop");
  if (stats_num(L1, "started") != stats_num(L1, "compiled") +
      stats_num(L1, "aborted"))
    fail("L1 started != compiled + aborted");
  if (stats_nyi(L1, "COMPOUND") != 0)
    fail("L1 recorded a COMPOUND NYI abort");

  /* L2 has seen zero activity despite L1 having compiled traces. */
  if (stats_num(L2, "started") != 0 || stats_num(L2, "compiled") != 0 ||
      stats_num(L2, "aborted") != 0)
    fail("L1 activity leaked into L2 counters");

  /* Resetting L2 must not clear L1 counters. */
  stats_reset(L2);
  if (stats_num(L1, "started") != s1 || stats_num(L1, "compiled") != c1 ||
      stats_num(L1, "aborted") != a1)
    fail("L2 statsreset cleared L1 counters");

  /* L2: hot local-upvalue closure loop aborts with NYIBC/FNEW. */
  run_lua(L2,
    "_G.hot2 = function(n)\n"
    "  local s = 0\n"
    "  for i = 1, n do\n"
    "    local x = i\n"
    "    local g = function() return x end\n"
    "    s = s + g()\n"
    "  end\n"
    "  return s\n"
    "end");
  run_lua(L2, "_G.r2 = _G.hot2(500)");
  s2 = stats_num(L2, "started");
  c2 = stats_num(L2, "compiled");
  a2 = stats_num(L2, "aborted");
  nyi2 = stats_nyi(L2, "FNEW");
  if (!(s2 > 0 && a2 > 0 && nyi2 > 0))
    fail("L2 did not record NYIBC/FNEW abort");
  if (stats_num(L1, "started") != s1 || stats_num(L1, "compiled") != c1 ||
      stats_num(L1, "aborted") != a1 || stats_nyi(L1, "COMPOUND") != 0)
    fail("L2 abort counters leaked into L1");
  if (c2 + a2 != s2)
    fail("L2 started != compiled + aborted");

  /* L3: JIT disabled stays at zero while other states retain counters. */
  run_lua(L3,
    "require('jit').off();\n"
    "_G.hot3 = function(n)\n"
    "  local s = 0\n"
    "  for i = 1, n do s = s + (i // 2) end\n"
    "  return s\n"
    "end");
  run_lua(L3, "_G.r3 = _G.hot3(10000)");
  if (stats_num(L3, "started") != 0 || stats_num(L3, "compiled") != 0 ||
      stats_num(L3, "aborted") != 0)
    fail("JIT-off L3 counters are non-zero");

  /* Sequential teardown: closing L2 then L1 leaves L3 healthy. */
  setenv("LUAJIT_JITSTATS", "1", 1);
  lua_close(L2);

  if (stats_num(L1, "started") != s1 || stats_num(L1, "compiled") != c1 ||
      stats_num(L1, "aborted") != a1 || stats_num(L1, "started") != s1)
    fail("closing L2 affected L1 counters");
  if (stats_num(L3, "started") != 0 || stats_num(L3, "compiled") != 0 ||
      stats_num(L3, "aborted") != 0)
    fail("closing L2 affected L3 counters");

  lua_close(L1);

  if (stats_num(L3, "started") != 0 || stats_num(L3, "compiled") != 0 ||
      stats_num(L3, "aborted") != 0)
    fail("closing L1 affected L3 counters");
  lua_close(L3);

  /* A brand new state after teardown still has clean counters. */
  L4 = new_state();
  if (stats_num(L4, "started") != 0 || stats_num(L4, "compiled") != 0 ||
      stats_num(L4, "aborted") != 0)
    fail("new state after teardown has stale counters");
  run_lua(L4,
    "_G.hot4 = function(n)\n"
    "  local s = 0\n"
    "  for i = 1, n do s = s + (i * 7) // 3 end\n"
    "  return s\n"
    "end");
  run_lua(L4, "_G.r4 = _G.hot4(10000)");
  if (!(stats_num(L4, "started") > 0 && stats_num(L4, "compiled") > 0))
    fail("new state after teardown cannot compile");
  lua_close(L4);

  printf("OK jit_stats_multistate\n");
  return 0;
}
