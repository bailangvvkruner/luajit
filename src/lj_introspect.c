/*
** VM introspection, assertion diagnostics and breakpoints.
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
*/

#define lj_introspect_c
#define LUA_CORE

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"
#include "luajit.h"

#include "lj_obj.h"
#include "lj_gc.h"
#include "lj_err.h"
#include "lj_debug.h"
#include "lj_state.h"
#include "lj_frame.h"
#include "lj_bc.h"
#include "lj_tab.h"
#include "lj_str.h"
#include "lj_lib.h"
#include "lj_arch.h"
#include "lj_dispatch.h"
#include "lj_trace.h"
#include "lj_vm.h"
#if LJ_HASJIT
#include "lj_jit.h"
#include "lj_ir.h"
#endif
#include "lj_introspect.h"

/* -- VM summary collection ----------------------------------------------- */

typedef struct VMSummary {
  const char *version;
  uint32_t version_num;
  const char *arch;
  const char *os;
  uint32_t build_flags;
  /* GC */
  uint32_t gc_state;
  uint32_t gc_pause, gc_stepmul;
  uint64_t gc_total, gc_threshold, gc_estimate, gc_debt;
  uint64_t gc_objects;
  uint32_t gc_tables, gc_functions, gc_strings, gc_protos;
  uint32_t gc_threads, gc_cdata, gc_udata, gc_upvalues, gc_traces;
  uint64_t strings_interned;
  /* Stack/thread */
  uint32_t frames, lua_frames, c_frames, depth, stack_size;
  uint32_t thread_status;
  int32_t current_line;
  char current_source[LUA_IDSIZE];
  char current_short_src[LUA_IDSIZE];
  char current_what[16];
  char current_name[128];
  char current_namewhat[32];
  int32_t current_linedefined, current_lastlinedefined;
  int32_t current_nups, current_nparams;
  int current_isvararg;
  int has_current;
  GCfunc *current_fn;
  /* VM state */
  int vmstate_id;
  int vmstate_trace;
  const char *vmstate_name;
  /* JIT */
  uint32_t jit_compiled;
  uint32_t jit_on, jit_flags, jit_state, jit_cur, jit_parent;
  uint64_t jit_trace_count, jit_ir_instructions, jit_ir_constants;
  uint64_t jit_mcode_bytes, jit_mcode_alloc, jit_abort_count;
  uint64_t jit_blacklist_count;
  uint32_t jit_penalty_active, jit_mcode_limit;
  uint32_t jit_trace_limit, jit_hotloop, jit_hotexit;
  uint32_t jit_maxrecord, jit_maxside, jit_maxmcode;
} VMSummary;

static const char *const gc_state_names[] = {
  "pause", "propagate", "atomic", "sweepstring", "sweep", "finalize"
};

static const char *const vmstate_names[] = {
  "interp", "c", "gc", "exit", "record", "opt", "asm"
};

#if LJ_HASJIT
static const char *jit_state_name(uint32_t state)
{
  switch (state) {
  case LJ_TRACE_IDLE: return "idle";
  case LJ_TRACE_ACTIVE: return "active";
  case LJ_TRACE_RECORD: return "record";
  case LJ_TRACE_RECORD_1ST: return "record_1st";
  case LJ_TRACE_START: return "start";
  case LJ_TRACE_END: return "end";
  case LJ_TRACE_ASM: return "asm";
  case LJ_TRACE_ERR: return "err";
  default: return "unknown";
  }
}
#else
static const char *jit_state_name(uint32_t state)
{
  UNUSED(state);
  return "disabled";
}
#endif

static const char *const thread_status_names[] = {
  "running", "suspended", "normal", "dead"
};

static void copybuf(char *dst, size_t sz, const char *src)
{
  size_t l;
  if (!src) src = "";
  if (sz) {
    l = strlen(src);
    if (l >= sz) l = sz-1;
    memcpy(dst, src, l);
    dst[l] = '\0';
  }
}

static uint32_t build_flags(void)
{
  uint32_t f = 0;
#if LJ_HASJIT
  f |= LUAJIT_VMSTATS_BUILD_JIT;
#endif
#if LJ_HASFFI
  f |= LUAJIT_VMSTATS_BUILD_FFI;
#endif
#if LJ_HASPROFILE
  f |= LUAJIT_VMSTATS_BUILD_PROFILE;
#endif
#if LJ_GC64
  f |= LUAJIT_VMSTATS_BUILD_GC64;
#endif
#if LJ_DUALNUM
  f |= LUAJIT_VMSTATS_BUILD_DUALNUM;
#endif
#if LJ_ARCH_HASFPU
  f |= LUAJIT_VMSTATS_BUILD_FPU;
#endif
#if LJ_HASBUFFER
  f |= LUAJIT_VMSTATS_BUILD_BUFFER;
#endif
  return f;
}

/* Collect a snapshot of VM state. */
static void collect_summary(lua_State *L, lua_State *L1, int count_objects,
			    VMSummary *s)
{
  global_State *g;
  const void *bot;
  cTValue *frame;
  memset(s, 0, sizeof(*s));
  if (!L1) L1 = L;
  g = G(L1);
  s->version = LUAJIT_VERSION;
  s->version_num = (uint32_t)LUAJIT_VERSION_NUM;
  s->arch = LJ_ARCH_NAME;
  s->os = LJ_OS_NAME;
  s->build_flags = build_flags();

  /* GC state. */
  s->gc_state = g->gc.state;
  s->gc_pause = (uint32_t)g->gc.pause;
  s->gc_stepmul = (uint32_t)g->gc.stepmul;
  s->gc_total = (uint64_t)g->gc.total;
  s->gc_threshold = (uint64_t)g->gc.threshold;
  s->gc_estimate = (uint64_t)g->gc.estimate;
  s->gc_debt = (uint64_t)g->gc.debt;
  s->strings_interned = (uint64_t)g->str.num;

  /* Count GC objects by walking the root list. */
  if (count_objects) {
    GCobj *o = gcref(g->gc.root);
    while (o) {
      s->gc_objects++;
      switch (o->gch.gct) {
      case ~LJ_TSTR: s->gc_strings++; break;
      case ~LJ_TFUNC: s->gc_functions++; break;
      case ~LJ_TTAB: s->gc_tables++; break;
      case ~LJ_TPROTO: s->gc_protos++; break;
      case ~LJ_TTHREAD: s->gc_threads++; break;
      case ~LJ_TCDATA: s->gc_cdata++; break;
      case ~LJ_TUDATA: s->gc_udata++; break;
      case ~LJ_TUPVAL: s->gc_upvalues++; break;
      case ~LJ_TTRACE: s->gc_traces++; break;
      default: break;
      }
      o = gcnext(o);
    }
    /* Strings are kept in the string interning table, not the root chain. */
    s->gc_strings = (uint32_t)g->str.num;
    s->gc_objects += s->gc_strings;
  }

  /* Stack frames. Mirror lj_debug_frame() traversal, avoiding O(n^2). */
  bot = tvref(L1->stack) + LJ_FR2;
  frame = L1->base-1;
  while (frame > (cTValue *)bot) {
    int dummy = (frame_gc(frame) == obj2gco(L1));
    int varg = !dummy && frame_isvarg(frame);
    if (!dummy && !varg) {
      s->frames++;
      if (frame_gc(frame)->gch.gct == ~LJ_TFUNC &&
	  isluafunc(frame_func(frame))) {
	s->lua_frames++;
      } else {
	s->c_frames++;
      }
    }
    if (frame_islua(frame)) {
      frame = frame_prevl(frame);
    } else {
      frame = frame_prevd(frame);
    }
  }
  {
    ptrdiff_t used = L1->top - tvref(L1->stack);
    s->depth = used > 0 ? (uint32_t)used : 0;
    s->stack_size = (uint32_t)L1->stacksize;
  }
  /* Thread status, similar to coroutine.status(). */
  if (L1 == L) {
    s->thread_status = 0;
  } else if (L1->status == LUA_YIELD) {
    s->thread_status = 1;
  } else if (L1->status != LUA_OK) {
    s->thread_status = 3;
  } else if (L1->base > tvref(L1->stack)+1+LJ_FR2) {
    s->thread_status = 2;
  } else if (L1->top == L1->base) {
    s->thread_status = 3;
  } else {
    s->thread_status = 1;
  }

  /* Current frame: prefer the nearest Lua frame, else the top frame.
  ** Use the public frame iterator to get the exact frame PC/size.
  */
  s->current_line = -1;
  copybuf(s->current_short_src, sizeof(s->current_short_src), "[C]");
  copybuf(s->current_what, sizeof(s->current_what), "C");
  {
    lj_Debug first, ar;
    int have_first = 0, have_ar = 0, level;
    memset(&first, 0, sizeof(first));
    memset(&ar, 0, sizeof(ar));
    for (level = 0; level < 64; level++) {
      lj_Debug a;
      memset(&a, 0, sizeof(a));
      if (!lua_getstack(L1, level, (lua_Debug *)&a)) break;
      if (!have_first) { first = a; have_first = 1; }
      if (!lj_debug_getinfo(L1, "Slnu", &a, 1)) break;
      if (strcmp(a.what, "C") != 0) { ar = a; have_ar = 1; break; }
      if (level == 0) { ar = a; have_ar = 1; }
    }
    if (!have_ar && have_first) {
      ar = first;
      if (!lj_debug_getinfo(L1, "Slnu", &ar, 1)) have_ar = 0;
    }
    if (have_ar) {
      s->has_current = 1;
      s->current_line = ar.currentline;
      copybuf(s->current_source, sizeof(s->current_source), ar.source);
      copybuf(s->current_short_src, sizeof(s->current_short_src),
	      ar.short_src);
      copybuf(s->current_what, sizeof(s->current_what), ar.what);
      copybuf(s->current_name, sizeof(s->current_name), ar.name);
      copybuf(s->current_namewhat, sizeof(s->current_namewhat),
	      ar.namewhat);
      s->current_linedefined = ar.linedefined;
      s->current_lastlinedefined = ar.lastlinedefined;
      s->current_nups = ar.nups;
      s->current_nparams = ar.nparams;
      s->current_isvararg = ar.isvararg;
      {
	uint32_t offset = (uint32_t)ar.i_ci & 0xffff;
	if (offset > LJ_FR2 && offset < L1->stacksize) {
	  cTValue *fr = tvref(L1->stack) + offset;
	  if (frame_gc(fr)->gch.gct == ~LJ_TFUNC)
	    s->current_fn = frame_func(fr);
	}
      }
    }
  }

  /* VM state. */
  {
    int32_t vs = g->vmstate;
    if (vs >= 0) {
      s->vmstate_id = -1;
      s->vmstate_trace = vs;
      s->vmstate_name = "trace";
    } else {
      int idx = ~vs;
      s->vmstate_id = idx;
      s->vmstate_trace = 0;
      s->vmstate_name = (idx >= 0 && idx < LJ_VMST__MAX) ?
	vmstate_names[idx] : "unknown";
    }
  }

  /* JIT state. */
#if LJ_HASJIT
  {
    jit_State *J = G2J(g);
    MSize i;
    s->jit_compiled = 1;
    s->jit_on = (J->flags & JIT_F_ON) ? 1 : 0;
    s->jit_flags = J->flags;
    s->jit_state = (uint32_t)J->state;
    s->jit_cur = (uint32_t)J->cur.traceno;
    s->jit_parent = (uint32_t)J->parent;
    s->jit_abort_count = J->abortcount;
    s->jit_blacklist_count = J->blacklistcount;
    s->jit_mcode_alloc = (uint64_t)J->szallmcarea;
    s->jit_mcode_limit = (uint32_t)J->param[JIT_P_maxmcode] * 1024u;
    s->jit_trace_limit = (uint32_t)J->param[JIT_P_maxtrace];
    s->jit_hotloop = (uint32_t)J->param[JIT_P_hotloop];
    s->jit_hotexit = (uint32_t)J->param[JIT_P_hotexit];
    s->jit_maxrecord = (uint32_t)J->param[JIT_P_maxrecord];
    s->jit_maxside = (uint32_t)J->param[JIT_P_maxside];
    s->jit_maxmcode = (uint32_t)J->param[JIT_P_maxmcode];
    for (i = 1; i < J->sizetrace; i++) {
      GCtrace *T = traceref(J, i);
      if (T) {
	s->jit_trace_count++;
	if (T->nins > REF_BIAS + 1)
	  s->jit_ir_instructions += T->nins - REF_BIAS - 1;
	if (REF_BIAS > T->nk)
	  s->jit_ir_constants += REF_BIAS - T->nk;
	s->jit_mcode_bytes += T->szmcode;
      }
    }
    for (i = 0; i < PENALTY_SLOTS; i++)
      if (mref(J->penalty[i].pc, const BCIns) != NULL)
	s->jit_penalty_active++;
  }
#else
  s->jit_compiled = 0;
  s->jit_state = 0;
#endif
  UNUSED(count_objects);
}

/* -- Lua table construction for vmstats -------------------------------- */

static void setfield_str(lua_State *L, int idx, const char *key,
			 const char *val)
{
  lua_pushstring(L, val ? val : "");
  lua_setfield(L, idx, key);
}

static void setfield_int(lua_State *L, int idx, const char *key, int32_t val)
{
  lua_pushinteger(L, (lua_Integer)val);
  lua_setfield(L, idx, key);
}

static void setfield_num(lua_State *L, int idx, const char *key, lua_Number val)
{
  lua_pushnumber(L, val);
  lua_setfield(L, idx, key);
}

static void setfield_bool(lua_State *L, int idx, const char *key, int val)
{
  lua_pushboolean(L, val);
  lua_setfield(L, idx, key);
}

static void setfield_mem(lua_State *L, int idx, const char *key,
			 const char *s, size_t l)
{
  lua_pushlstring(L, s, l);
  lua_setfield(L, idx, key);
}

void lj_introspect_pushstats(lua_State *L, lua_State *L1, int with_current,
			     int count_objects)
{
  VMSummary s;
  int idx;
  collect_summary(L, L1, count_objects, &s);
  lua_createtable(L, 0, 34);
  idx = lua_gettop(L);

  setfield_int(L, idx, "abi", 1);
  setfield_str(L, idx, "version", s.version);
  setfield_int(L, idx, "version_num", (int32_t)s.version_num);
  setfield_str(L, idx, "lua_version", LUA_VERSION);
  setfield_int(L, idx, "lua_version_num", LUA_VERSION_NUM);
  setfield_str(L, idx, "arch", s.arch);
  setfield_str(L, idx, "os", s.os);

  /* build table */
  lua_createtable(L, 0, 8);
  {
    int bidx = lua_gettop(L);
    setfield_bool(L, bidx, "jit", LJ_HASJIT);
    setfield_bool(L, bidx, "ffi", LJ_HASFFI);
    setfield_bool(L, bidx, "profile", LJ_HASPROFILE);
    setfield_bool(L, bidx, "gc64", LJ_GC64);
    setfield_bool(L, bidx, "dualnum", LJ_DUALNUM);
    setfield_bool(L, bidx, "fpu", LJ_ARCH_HASFPU);
    setfield_bool(L, bidx, "buffer", LJ_HASBUFFER);
    setfield_num(L, bidx, "flags", (lua_Number)s.build_flags);
    lua_setfield(L, idx, "build");
  }

  /* thread */
  setthreadV(L, L->top, L1);
  incr_top(L);
  lua_setfield(L, idx, "thread");
  setfield_str(L, idx, "thread_status",
	       thread_status_names[s.thread_status]);
  setfield_int(L, idx, "thread_status_id", (int32_t)s.thread_status);
  setfield_str(L, idx, "vmstate", s.vmstate_name);
  setfield_int(L, idx, "vmstate_id", (int32_t)s.vmstate_id);
  setfield_int(L, idx, "vmstate_trace", (int32_t)s.vmstate_trace);

  /* stack table */
  lua_createtable(L, 0, 8);
  {
    int tidx = lua_gettop(L);
    setfield_num(L, tidx, "frames", (lua_Number)s.frames);
    setfield_num(L, tidx, "lua_frames", (lua_Number)s.lua_frames);
    setfield_num(L, tidx, "c_frames", (lua_Number)s.c_frames);
    setfield_num(L, tidx, "depth", (lua_Number)s.depth);
    setfield_num(L, tidx, "slots", (lua_Number)s.depth);
    setfield_num(L, tidx, "size", (lua_Number)s.stack_size);
    lua_setfield(L, idx, "stack");
  }

  /* current frame table + convenience aliases */
  lua_createtable(L, 0, 16);
  {
    int cidx = lua_gettop(L);
    setfield_str(L, cidx, "source", s.current_source);
    setfield_str(L, cidx, "short_src", s.current_short_src);
    setfield_int(L, cidx, "line", s.current_line);
    setfield_int(L, cidx, "linedefined", s.current_linedefined);
    setfield_int(L, cidx, "lastlinedefined",
		 s.current_lastlinedefined);
    setfield_str(L, cidx, "what", s.current_what);
    setfield_str(L, cidx, "name", s.current_name);
    setfield_str(L, cidx, "namewhat", s.current_namewhat);
    setfield_int(L, cidx, "nups", s.current_nups);
    setfield_int(L, cidx, "nparams", s.current_nparams);
    setfield_bool(L, cidx, "isvararg", s.current_isvararg);
    if (s.current_fn) {
      setfuncV(L, L->top, s.current_fn);
      incr_top(L);
    } else {
      setnilV(L->top);
      incr_top(L);
    }
    lua_setfield(L, cidx, "func");
    lua_setfield(L, idx, "current");
  }
  setfield_int(L, idx, "current_line", s.current_line);
  setfield_str(L, idx, "current_source", s.current_short_src);
  setfield_str(L, idx, "current_rawsource", s.current_source);
  setfield_str(L, idx, "current_what", s.current_what);
  setfield_str(L, idx, "current_name", s.current_name);
  if (s.current_fn) {
    setfuncV(L, L->top, s.current_fn);
    incr_top(L);
  } else {
    setnilV(L->top);
    incr_top(L);
  }
  lua_setfield(L, idx, "current_func");

  /* gc table */
  lua_createtable(L, 0, 24);
  {
    int gidx = lua_gettop(L);
    const char *gcs = (s.gc_state <
      sizeof(gc_state_names)/sizeof(gc_state_names[0])) ?
      gc_state_names[s.gc_state] : "unknown";
    setfield_str(L, gidx, "state", gcs);
    setfield_int(L, gidx, "state_id", (int32_t)s.gc_state);
    setfield_num(L, gidx, "total", (lua_Number)s.gc_total);
    setfield_num(L, gidx, "threshold", (lua_Number)s.gc_threshold);
    setfield_num(L, gidx, "estimate", (lua_Number)s.gc_estimate);
    setfield_num(L, gidx, "debt", (lua_Number)s.gc_debt);
    setfield_num(L, gidx, "pause", (lua_Number)s.gc_pause);
    setfield_num(L, gidx, "stepmul", (lua_Number)s.gc_stepmul);
    setfield_num(L, gidx, "objects", (lua_Number)s.gc_objects);
    setfield_num(L, gidx, "tables", (lua_Number)s.gc_tables);
    setfield_num(L, gidx, "functions", (lua_Number)s.gc_functions);
    setfield_num(L, gidx, "strings", (lua_Number)s.gc_strings);
    setfield_num(L, gidx, "protos", (lua_Number)s.gc_protos);
    setfield_num(L, gidx, "threads", (lua_Number)s.gc_threads);
    setfield_num(L, gidx, "cdata", (lua_Number)s.gc_cdata);
    setfield_num(L, gidx, "udata", (lua_Number)s.gc_udata);
    setfield_num(L, gidx, "upvalues", (lua_Number)s.gc_upvalues);
    setfield_num(L, gidx, "traces", (lua_Number)s.gc_traces);
    setfield_num(L, gidx, "strings_interned",
		 (lua_Number)s.strings_interned);
    lua_setfield(L, idx, "gc");
  }

  /* jit table */
  lua_createtable(L, 0, 32);
  {
    int jidx = lua_gettop(L);
    setfield_bool(L, jidx, "compiled", (int)s.jit_compiled);
    setfield_bool(L, jidx, "on", (int)s.jit_on);
    setfield_num(L, jidx, "flags", (lua_Number)s.jit_flags);
    setfield_str(L, jidx, "state",
		 s.jit_compiled ? jit_state_name(s.jit_state) : "disabled");
    setfield_int(L, jidx, "state_id", (int32_t)s.jit_state);
    setfield_bool(L, jidx, "pending",
#if LJ_HASJIT
      s.jit_compiled && s.jit_state != LJ_TRACE_IDLE
#else
      0
#endif
    );
    setfield_int(L, jidx, "current_trace", (int32_t)s.jit_cur);
    setfield_int(L, jidx, "parent_trace", (int32_t)s.jit_parent);
    setfield_num(L, jidx, "trace_count", (lua_Number)s.jit_trace_count);
    setfield_num(L, jidx, "trace_limit", (lua_Number)s.jit_trace_limit);
    setfield_num(L, jidx, "ir_instructions",
		 (lua_Number)s.jit_ir_instructions);
    setfield_num(L, jidx, "ir_constants",
		 (lua_Number)s.jit_ir_constants);
    setfield_num(L, jidx, "mcode_bytes", (lua_Number)s.jit_mcode_bytes);
    setfield_num(L, jidx, "mcode_alloc", (lua_Number)s.jit_mcode_alloc);
    setfield_num(L, jidx, "mcode_limit", (lua_Number)s.jit_mcode_limit);
    setfield_num(L, jidx, "abort_count", (lua_Number)s.jit_abort_count);
    setfield_num(L, jidx, "blacklist_count",
		 (lua_Number)s.jit_blacklist_count);
    setfield_num(L, jidx, "penalty_active",
		 (lua_Number)s.jit_penalty_active);
    setfield_num(L, jidx, "hotloop", (lua_Number)s.jit_hotloop);
    setfield_num(L, jidx, "hotexit", (lua_Number)s.jit_hotexit);
    setfield_num(L, jidx, "maxrecord", (lua_Number)s.jit_maxrecord);
    setfield_num(L, jidx, "maxside", (lua_Number)s.jit_maxside);
    setfield_num(L, jidx, "maxmcode", (lua_Number)s.jit_maxmcode);
    lua_setfield(L, idx, "jit");
  }
  UNUSED(with_current);
}

int lj_vmstats_lua(lua_State *L)
{
  lua_State *L1 = L;
  int nargs = (int)(L->top - L->base);
  int count_objects = 1;
  if (nargs >= 1 && !tvisnil(L->base)) {
    if (tvisthread(L->base)) {
      L1 = threadV(L->base);
    } else if (tvistab(L->base)) {
      cTValue *tv = lj_tab_getstr(tabV(L->base),
				  lj_str_newlit(L, "thread"));
      if (tv && tvisthread(tv)) L1 = threadV(tv);
      tv = lj_tab_getstr(tabV(L->base), lj_str_newlit(L, "objects"));
      if (tv && tvisbool(tv)) count_objects = boolV(tv);
    } else if (!tvistrue(L->base)) {
      lj_err_argt(L, 1, LUA_TTABLE);
    }
  }
  lj_introspect_pushstats(L, L1, 1, count_objects);
  return 1;
}

int lj_vmstate_lua(lua_State *L)
{
  lua_State *L1 = L;
  int nargs = (int)(L->top - L->base);
  if (nargs >= 1 && !tvisnil(L->base)) {
    if (tvisthread(L->base)) L1 = threadV(L->base);
    else lj_err_argt(L, 1, LUA_TTHREAD);
  }
  lj_introspect_pushstats(L, L1, 1, 1);
  return 1;
}

/* -- Public C API -------------------------------------------------------- */

LUA_API int luaJIT_getvmstats(lua_State *L, luaJIT_vmstats *out)
{
  VMSummary s;
  if (!L || !out ||
      (out->size != 0 && out->size < sizeof(luaJIT_vmstats)))
    return 0;
  collect_summary(L, L, 1, &s);
  memset(out, 0, sizeof(*out));
  out->size = (uint32_t)sizeof(luaJIT_vmstats);
  out->abi = LUAJIT_VMSTATS_ABI;
  out->version_num = s.version_num;
  out->build_flags = s.build_flags;
  out->version = s.version;
  out->arch = s.arch;
  out->os = s.os;
  out->gc_state = s.gc_state;
  out->gc_pause = s.gc_pause;
  out->gc_stepmul = s.gc_stepmul;
  out->gc_total = s.gc_total;
  out->gc_threshold = s.gc_threshold;
  out->gc_estimate = s.gc_estimate;
  out->gc_debt = s.gc_debt;
  out->gc_objects = s.gc_objects;
  out->stack_frames = s.frames;
  out->stack_lua_frames = s.lua_frames;
  out->stack_c_frames = s.c_frames;
  out->stack_depth = s.depth;
  out->stack_size = s.stack_size;
  out->thread_status = s.thread_status;
  out->jit_compiled = s.jit_compiled;
  out->jit_on = s.jit_on;
  out->jit_state = s.jit_state;
  out->jit_current_trace = s.jit_cur;
  out->jit_parent_trace = s.jit_parent;
  out->jit_trace_count = s.jit_trace_count;
  out->jit_ir_instructions = s.jit_ir_instructions;
  out->jit_mcode_bytes = s.jit_mcode_bytes;
  out->jit_mcode_alloc = s.jit_mcode_alloc;
  out->jit_abort_count = s.jit_abort_count;
  out->jit_blacklist_count = s.jit_blacklist_count;
  out->jit_penalty_active = s.jit_penalty_active;
  out->current_line = s.current_line;
  copybuf(out->current_source, sizeof(out->current_source),
	  s.current_source);
  copybuf(out->current_short_src, sizeof(out->current_short_src),
	  s.current_short_src);
  copybuf(out->current_what, sizeof(out->current_what), s.current_what);
  out->thread = L;
  return 1;
}

/* -- Assertion dump ------------------------------------------------------ */

#define KEY_ASSERTDUMP	(U64x(81000000,00000000)|'A')
#define KEY_BREAKPOINTS	(U64x(81000000,00000000)|'B')


static cTValue *reg_get_key(lua_State *L, uint64_t key)
{
  TValue kv;
  kv.u64 = key;
  return lj_tab_get(L, tabV(registry(L)), &kv);
}

static void reg_set_key(lua_State *L, uint64_t key, cTValue *val)
{
  GCtab *reg = tabV(registry(L));
  TValue kv, tmp;
  kv.u64 = key;
  if (val) copyTV(L, &tmp, val); else setnilV(&tmp);
  copyTV(L, lj_tab_set(L, reg, &kv), &tmp);
  lj_gc_anybarriert(L, reg);
}

static void reg_clear_key(lua_State *L, uint64_t key)
{
  GCtab *reg = tabV(registry(L));
  TValue kv;
  kv.u64 = key;
  copyTV(L, lj_tab_set(L, reg, &kv), niltv(L));
  lj_gc_anybarriert(L, reg);
}

#define ASSERT_OPT_DEFAULTS { 1, 1, 1, 1, 1, 16, 16, 16, 80 }
typedef struct AssertCfg {
  int enabled;
  int stream;		/* 0 none, 1 stderr, 2 stdout */
  int traceback;
  int locals;
  int upvalues;
  int maxframes;
  int maxlocals;
  int maxupvalues;
  int maxvalue;
} AssertCfg;

static int env_assertdump(int *stream)
{
  const char *e = getenv("LUAJIT_ASSERT_DUMP");
  *stream = 1;
  if (!e || !*e) return 0;
  if (!strcmp(e, "0") || !strcmp(e, "off") || !strcmp(e, "false") ||
      !strcmp(e, "no") || !strcmp(e, "none")) return 0;
  if (!strcmp(e, "stdout")) { *stream = 2; return 1; }
  return 1;
}

static int cfg_getstr(lua_State *L, int idx, const char *key,
		      char *buf, size_t sz)
{
  const char *s;
  size_t l;
  lua_getfield(L, idx, key);
  s = lua_tolstring(L, -1, &l);
  if (s && l < sz) {
    memcpy(buf, s, l);
    buf[l] = '\0';
    lua_pop(L, 1);
    return 1;
  }
  lua_pop(L, 1);
  return 0;
}

static int cfg_getint(lua_State *L, int idx, const char *key, int def,
		      int lo, int hi)
{
  int v = def;
  lua_getfield(L, idx, key);
  if (lua_isnumber(L, -1)) {
    lua_Integer n = lua_tointeger(L, -1);
    if (n >= lo && n <= hi) v = (int)n;
  }
  lua_pop(L, 1);
  return v;
}

static int cfg_getbool(lua_State *L, int idx, const char *key, int def)
{
  int v = def;
  lua_getfield(L, idx, key);
  if (!lua_isnil(L, -1)) v = lua_toboolean(L, -1);
  lua_pop(L, 1);
  return v;
}

/* Parse a sanitized config value at cfg_idx and/or env into cfg. */
static int parse_cfg(lua_State *L, int cfg_idx, AssertCfg *cfg, int *has_hook)
{
  AssertCfg c = ASSERT_OPT_DEFAULTS;
  int hook = 0;
  c.stream = 1;
  if (cfg_idx > 0) {
    int t = lua_type(L, cfg_idx);
    if (t == LUA_TBOOLEAN) {
      if (!lua_toboolean(L, cfg_idx)) return 0;
      c.stream = 1;
    } else if (t == LUA_TFUNCTION) {
      c.stream = 0;
      hook = 1;
    } else if (t == LUA_TTABLE) {
      char sbuf[16];
      if (!cfg_getbool(L, cfg_idx, "enabled", 1)) return 0;
      c.traceback = cfg_getbool(L, cfg_idx, "traceback", 1);
      c.locals = cfg_getbool(L, cfg_idx, "locals", 1);
      c.upvalues = cfg_getbool(L, cfg_idx, "upvalues", 1);
      c.maxframes = cfg_getint(L, cfg_idx, "maxframes", 16, 1, 64);
      c.maxlocals = cfg_getint(L, cfg_idx, "maxlocals", 16, 0, 64);
      c.maxupvalues = cfg_getint(L, cfg_idx, "maxupvalues", 16, 0, 64);
      c.maxvalue = cfg_getint(L, cfg_idx, "maxvalue", 80, 8, 512);
      lua_getfield(L, cfg_idx, "hook");
      if (lua_isfunction(L, -1)) hook = 1;
      lua_pop(L, 1);
      if (cfg_getstr(L, cfg_idx, "stream", sbuf, sizeof(sbuf))) {
	if (!strcmp(sbuf, "none")) c.stream = 0;
	else if (!strcmp(sbuf, "stdout")) c.stream = 2;
	else c.stream = 1;
      } else {
	c.stream = hook ? 0 : 1;
      }
    } else {
      return 0;
    }
  } else {
    int stream;
    if (!env_assertdump(&stream)) return 0;
    c.stream = stream;
  }
  *cfg = c;
  *has_hook = hook;
  return c.enabled;
}

/* Format a short safe representation of a stack value at val_idx. */
static void assertdump_set_entry(lua_State *L, int ent_idx, int val_idx,
				 int maxvalue)
{
  int t = lua_type(L, val_idx);
  const char *tn = lua_typename(L, t);
  char repr[1200];
  setfield_str(L, ent_idx, "type", tn);
  switch (t) {
  case LUA_TNIL:
    setfield_mem(L, ent_idx, "repr", "nil", 3);
    break;
  case LUA_TBOOLEAN: {
    int b = lua_toboolean(L, val_idx);
    setfield_mem(L, ent_idx, "repr", b ? "true" : "false", b ? 4 : 5);
    lua_pushboolean(L, b);
    lua_setfield(L, ent_idx, "value");
    break;
  }
  case LUA_TNUMBER: {
    size_t len;
    const char *s;
    lua_pushvalue(L, val_idx);
    s = lua_tolstring(L, -1, &len);
    if (s) setfield_mem(L, ent_idx, "repr", s, len);
    lua_pop(L, 1);
    lua_pushvalue(L, val_idx);
    lua_setfield(L, ent_idx, "value");
    break;
  }
  case LUA_TSTRING: {
    size_t len, i, out = 0;
    const char *s = lua_tolstring(L, val_idx, &len);
    int trunc = (int)len > maxvalue;
    size_t cap = trunc ? (size_t)maxvalue : len;
    repr[out++] = '"';
    for (i = 0; i < cap && out < sizeof(repr)-8; i++) {
      unsigned char c = (unsigned char)s[i];
      if (c == '"' || c == '\\') {
	repr[out++] = '\\'; repr[out++] = (char)c;
      } else if (c == '\n') {
	repr[out++] = '\\'; repr[out++] = 'n';
      } else if (c == '\r') {
	repr[out++] = '\\'; repr[out++] = 'r';
      } else if (c == '\t') {
	repr[out++] = '\\'; repr[out++] = 't';
      } else if (c < ' ' || c >= 0x7f) {
	out += (size_t)snprintf(repr+out, sizeof(repr)-out, "\\x%02x", c);
      } else {
	repr[out++] = (char)c;
      }
    }
    if (trunc && out < sizeof(repr)-4) {
      repr[out++] = '.'; repr[out++] = '.'; repr[out++] = '.';
    }
    repr[out++] = '"';
    setfield_mem(L, ent_idx, "repr", repr, out);
    lua_pushlstring(L, s, cap);
    lua_setfield(L, ent_idx, "value");
    setfield_bool(L, ent_idx, "truncated", trunc);
    break;
    }
  default: {
    snprintf(repr, sizeof(repr), "<%s>", tn);
    setfield_mem(L, ent_idx, "repr", repr, strlen(repr));
    lua_pushvalue(L, val_idx);
    lua_setfield(L, ent_idx, "value");
    break;
    }
  }
}

/* Collect frame/local/upvalue summaries. */
static void assertdump_collect_frames(lua_State *L, int info_idx,
				      const AssertCfg *cfg)
{
  int frames_idx, nframes = 0, got_current = 0;
  int level;
  lua_createtable(L, cfg->maxframes > 0 ? cfg->maxframes : 1, 0);
  frames_idx = lua_gettop(L);
  for (level = 1; nframes < cfg->maxframes; level++) {
    lj_Debug ar;
    int func_idx, fr_idx;
    GCfunc *fn;
    memset(&ar, 0, sizeof(ar));
    if (!lua_getstack(L, level, (lua_Debug *)&ar)) break;
    if (!lj_debug_getinfo(L, "Slnfu", &ar, 1)) break;
    func_idx = lua_gettop(L);
    fn = funcV(L->top - 1);
    lua_createtable(L, 0, 16);
    fr_idx = lua_gettop(L);
    setfield_int(L, fr_idx, "level", level);
    setfield_str(L, fr_idx, "source", ar.source);
    setfield_str(L, fr_idx, "short_src", ar.short_src);
    setfield_int(L, fr_idx, "line", ar.currentline);
    setfield_int(L, fr_idx, "linedefined", ar.linedefined);
    setfield_int(L, fr_idx, "lastlinedefined", ar.lastlinedefined);
    setfield_str(L, fr_idx, "what", ar.what);
    setfield_str(L, fr_idx, "name", ar.name);
    setfield_str(L, fr_idx, "namewhat", ar.namewhat);
    setfield_int(L, fr_idx, "nups", ar.nups);
    setfield_int(L, fr_idx, "nparams", ar.nparams);
    setfield_bool(L, fr_idx, "isvararg", ar.isvararg);
    lua_pushvalue(L, func_idx);
    lua_setfield(L, fr_idx, "func");

    if (isluafunc(fn) && (cfg->locals || cfg->upvalues)) {
      if (cfg->locals && cfg->maxlocals > 0) {
	int count = 0;
	int slot, maxslot = cfg->maxlocals*3 + 8;
	lua_createtable(L, cfg->maxlocals, 0);
	int locals_idx = lua_gettop(L);
	for (slot = 1; slot <= maxslot && count < cfg->maxlocals; slot++) {
	  const char *lname = lua_getlocal(L, (lua_Debug *)&ar, slot);
	  if (!lname) break;
	  {
	    int val_idx = lua_gettop(L);
	    if (strcmp(lname, "(*temporary)") != 0) {
	      int ent_idx;
	      count++;
	      lua_createtable(L, 0, 4);
	      ent_idx = lua_gettop(L);
	      setfield_str(L, ent_idx, "name", lname);
	      assertdump_set_entry(L, ent_idx, val_idx, cfg->maxvalue);
	      lua_rawseti(L, locals_idx, count);
	    }
	    lua_pop(L, 1);
	  }
	}
	lua_setfield(L, fr_idx, "locals");
      }
      if (cfg->upvalues && cfg->maxupvalues > 0) {
	int i, count = 0;
	lua_createtable(L, cfg->maxupvalues, 0);
	int uvs_idx = lua_gettop(L);
	for (i = 1; i <= cfg->maxupvalues; i++) {
	  const char *uname = lua_getupvalue(L, func_idx, i);
	  if (!uname) break;
	  {
	    int val_idx = lua_gettop(L);
	    int ent_idx;
	    count++;
	    lua_createtable(L, 0, 4);
	    ent_idx = lua_gettop(L);
	    setfield_str(L, ent_idx, "name",
			 uname[0] ? uname : "(upvalue)");
	    assertdump_set_entry(L, ent_idx, val_idx, cfg->maxvalue);
	    lua_rawseti(L, uvs_idx, count);
	    lua_pop(L, 1);
	  }
	}
	lua_setfield(L, fr_idx, "upvalues");
      }
    }
    if (!got_current && isluafunc(fn)) {
      static const char *const fields[] = {
	"source", "short_src", "line", "linedefined", "lastlinedefined",
	"what", "name", "namewhat", "func", "locals", "upvalues"
      };
      size_t fi;
      got_current = 1;
      for (fi = 0; fi < sizeof(fields)/sizeof(fields[0]); fi++) {
	lua_getfield(L, fr_idx, fields[fi]);
	lua_setfield(L, info_idx, fields[fi]);
      }
    }
    nframes++;
    lua_rawseti(L, frames_idx, nframes);
    lua_pop(L, 1);  /* Pop function pushed by getinfo. */
  }
  lua_setfield(L, info_idx, "frames");
  setfield_int(L, info_idx, "frame_count", nframes);
}

static void assertdump_build_traceback(lua_State *L, int info_idx)
{
  char tb[4096];
  size_t off = 0;
  int i, nframes = 0;
  lua_getfield(L, info_idx, "frames");
  if (lua_istable(L, -1)) {
    int fidx = lua_gettop(L);
    nframes = (int)lua_objlen(L, fidx);
    copybuf(tb, sizeof(tb), "stack traceback:");
    off = strlen(tb);
    for (i = 1; i <= nframes && off + 320 < sizeof(tb); i++) {
      char fsrc[128], fwhat[32], fname[128];
      int fline, lvl;
      lua_rawgeti(L, fidx, i);
      if (!lua_istable(L, -1)) { lua_pop(L, 1); continue; }
      {
	int fr_idx = lua_gettop(L);
	lua_getfield(L, fr_idx, "short_src");
	if (lua_isstring(L, -1)) copybuf(fsrc, sizeof(fsrc), lua_tostring(L, -1));
	else fsrc[0] = '\0';
	lua_pop(L, 1);
	lua_getfield(L, fr_idx, "what");
	if (lua_isstring(L, -1)) copybuf(fwhat, sizeof(fwhat), lua_tostring(L, -1));
	else fwhat[0] = '\0';
	lua_pop(L, 1);
	lua_getfield(L, fr_idx, "name");
	if (lua_isstring(L, -1)) copybuf(fname, sizeof(fname), lua_tostring(L, -1));
	else fname[0] = '\0';
	lua_pop(L, 1);
	lua_getfield(L, fr_idx, "line");
	fline = lua_isnumber(L, -1) ? (int)lua_tointeger(L, -1) : -1;
	lua_pop(L, 1);
	lua_getfield(L, fr_idx, "level");
	lvl = lua_isnumber(L, -1) ? (int)lua_tointeger(L, -1) : i;
	lua_pop(L, 1);
	{
	  size_t rem = sizeof(tb) - off;
	  int n = snprintf(tb + off, rem, "\n\t#%d %s:%d: in %s%s%s",
	    lvl, fsrc, fline, fwhat, fname[0] ? " " : "", fname);
	  if (n < 0) {
	    /* keep previous text */
	  } else if ((size_t)n >= rem) {
	    off = sizeof(tb) - 1;
	  } else {
	    off += (size_t)n;
	  }
	}
      }
      lua_pop(L, 1);
      if (off >= sizeof(tb) - 1) break;
    }
  }
  lua_pop(L, 1);
  if (off == 0) copybuf(tb, sizeof(tb), "stack traceback: (none)");
  off = strlen(tb);
  setfield_mem(L, info_idx, "traceback", tb, off);
}

static const char *info_getstr(lua_State *L, int idx, const char *key,
			       char *buf, size_t sz)
{
  const char *s;
  size_t l, n = 0;
  lua_getfield(L, idx, key);
  s = lua_tolstring(L, -1, &l);
  if (sz) {
    if (s) {
      n = l < sz ? l : sz-1;
      if (n) memcpy(buf, s, n);
      if (l >= sz && sz >= 4) {
	buf[sz-4] = '.'; buf[sz-3] = '.'; buf[sz-2] = '.';
	n = sz-1;
      }
    }
    buf[n] = '\0';
  }
  lua_pop(L, 1);
  return buf;
}

static int info_getint(lua_State *L, int idx, const char *key, int def)
{
  int v = def;
  lua_getfield(L, idx, key);
  if (lua_isnumber(L, -1)) v = (int)lua_tointeger(L, -1);
  lua_pop(L, 1);
  return v;
}

static lua_Number info_getnum(lua_State *L, int idx, const char *key)
{
  lua_Number v = 0;
  lua_getfield(L, idx, key);
  if (lua_isnumber(L, -1)) v = lua_tonumber(L, -1);
  lua_pop(L, 1);
  return v;
}

static int info_getbool(lua_State *L, int idx, const char *key, int def)
{
  int v = def;
  lua_getfield(L, idx, key);
  if (!lua_isnil(L, -1)) v = lua_toboolean(L, -1);
  lua_pop(L, 1);
  return v;
}

static void assertdump_print_value(lua_State *L, int ent_idx, FILE *out,
				   const char *indent)
{
  char name[256], type[64], repr[1200];
  info_getstr(L, ent_idx, "name", name, sizeof(name));
  info_getstr(L, ent_idx, "type", type, sizeof(type));
  info_getstr(L, ent_idx, "repr", repr, sizeof(repr));
  fprintf(out, "%s%s (%s) = %s\n", indent,
	  name[0] ? name : "?", type[0] ? type : "?", repr);
}

static void assertdump_print(FILE *out, lua_State *L, int info_idx)
{
  char msg[512], etype[64], src[256], ssrc[256], what[32], name[256];
  char tb[4096], gcs[32], jst[32];
  int i, n, line;
  fprintf(out, "===== LuaJIT assertion dump =====\n");
  info_getstr(L, info_idx, "message", msg, sizeof(msg));
  info_getstr(L, info_idx, "error_type", etype, sizeof(etype));
  info_getstr(L, info_idx, "short_src", ssrc, sizeof(ssrc));
  info_getstr(L, info_idx, "what", what, sizeof(what));
  info_getstr(L, info_idx, "name", name, sizeof(name));
  line = info_getint(L, info_idx, "line", -1);
  fprintf(out, "message: %s\n", msg);
  fprintf(out, "error_type: %s\n", etype);
  fprintf(out, "location: %s:%d (%s%s%s)\n", ssrc, line, what,
	  name[0] ? " " : "", name);
  info_getstr(L, info_idx, "source", src, sizeof(src));
  if (strcmp(src, ssrc) != 0)
    fprintf(out, "source: %s\n", src);
  info_getstr(L, info_idx, "traceback", tb, sizeof(tb));
  if (tb[0])
    fprintf(out, "traceback:\n%s\n", tb);
  lua_getfield(L, info_idx, "frames");
  if (lua_istable(L, -1)) {
    int frames_idx = lua_gettop(L);
    n = (int)lua_objlen(L, frames_idx);
    fprintf(out, "frames: %d\n", n);
    for (i = 1; i <= n; i++) {
      lua_rawgeti(L, frames_idx, i);
      if (lua_istable(L, -1)) {
	int fr_idx = lua_gettop(L);
	char fsrc[256], fwhat[32], fname[256];
	int fline, lvl;
	info_getstr(L, fr_idx, "short_src", fsrc, sizeof(fsrc));
	info_getstr(L, fr_idx, "what", fwhat, sizeof(fwhat));
	info_getstr(L, fr_idx, "name", fname, sizeof(fname));
	fline = info_getint(L, fr_idx, "line", -1);
	lvl = info_getint(L, fr_idx, "level", -1);
	fprintf(out, "  #%d %s:%d (%s%s%s)\n", lvl, fsrc, fline, fwhat,
		fname[0] ? " " : "", fname);
	lua_getfield(L, fr_idx, "locals");
	if (lua_istable(L, -1)) {
	  int li, ln = (int)lua_objlen(L, -1);
	  int lidx = lua_gettop(L);
	  if (ln > 0) fprintf(out, "    locals:\n");
	  for (li = 1; li <= ln; li++) {
	    lua_rawgeti(L, lidx, li);
	    if (lua_istable(L, -1))
	      assertdump_print_value(L, lua_gettop(L), out, "      ");
	    lua_pop(L, 1);
	  }
	}
	lua_pop(L, 1);
	lua_getfield(L, fr_idx, "upvalues");
	if (lua_istable(L, -1)) {
	  int ui, un = (int)lua_objlen(L, -1);
	  int uidx = lua_gettop(L);
	  if (un > 0) fprintf(out, "    upvalues:\n");
	  for (ui = 1; ui <= un; ui++) {
	    lua_rawgeti(L, uidx, ui);
	    if (lua_istable(L, -1))
	      assertdump_print_value(L, lua_gettop(L), out, "      ");
	    lua_pop(L, 1);
	  }
	}
	lua_pop(L, 1);
      }
      lua_pop(L, 1);
    }
  }
  lua_pop(L, 1);
  lua_getfield(L, info_idx, "gc");
  if (lua_istable(L, -1)) {
    int gidx = lua_gettop(L);
    info_getstr(L, gidx, "state", gcs, sizeof(gcs));
    fprintf(out, "gc: state=%s objects=%.0f total=%.0f threshold=%.0f estimate=%.0f debt=%.0f pause=%d stepmul=%d\n",
	    gcs, (double)info_getnum(L, gidx, "objects"),
	    (double)info_getnum(L, gidx, "total"),
	    (double)info_getnum(L, gidx, "threshold"),
	    (double)info_getnum(L, gidx, "estimate"),
	    (double)info_getnum(L, gidx, "debt"),
	    info_getint(L, gidx, "pause", 0),
	    info_getint(L, gidx, "stepmul", 0));
  }
  lua_pop(L, 1);
  lua_getfield(L, info_idx, "jit");
  if (lua_istable(L, -1)) {
    int jidx = lua_gettop(L);
    info_getstr(L, jidx, "state", jst, sizeof(jst));
    fprintf(out, "jit: compiled=%s on=%s state=%s traces=%.0f ir=%.0f mcode=%.0f aborts=%.0f\n",
	    info_getbool(L, jidx, "compiled", 0) ? "true" : "false",
	    info_getbool(L, jidx, "on", 0) ? "true" : "false", jst,
	    (double)info_getnum(L, jidx, "trace_count"),
	    (double)info_getnum(L, jidx, "ir_instructions"),
	    (double)info_getnum(L, jidx, "mcode_bytes"),
	    (double)info_getnum(L, jidx, "abort_count"));
  }
  lua_pop(L, 1);
  fprintf(out, "===== end assertion dump =====\n");
  fflush(out);
}

typedef struct AssertDumpCtx {
  const char *msg;
  const char *objtype;
} AssertDumpCtx;

static TValue *assertdump_cp_run(lua_State *L, lua_CFunction dummy, void *ud)
{
  AssertDumpCtx *ctx = (AssertDumpCtx *)ud;
  AssertCfg cfg;
  int has_hook = 0;
  int cfg_idx = 0, hook_idx = 0, info_idx, top0;
  const char *msg;
  char localmsg[128];
  UNUSED(dummy);
  if (!lua_checkstack(L, 64)) return NULL;
  top0 = lua_gettop(L);
  {
    cTValue *tv = reg_get_key(L, KEY_ASSERTDUMP);
    if (tv && !tvisnil(tv)) {
      copyTV(L, L->top, tv);
      incr_top(L);
      cfg_idx = lua_gettop(L);
    }
  }
  if (!parse_cfg(L, cfg_idx, &cfg, &has_hook)) {
    lua_settop(L, top0);
    return NULL;
  }
  if (has_hook) {
    if (cfg_idx > 0) {
      if (lua_type(L, cfg_idx) == LUA_TFUNCTION) {
	hook_idx = cfg_idx;
      } else {
	lua_getfield(L, cfg_idx, "hook");
	hook_idx = lua_gettop(L);
      }
    }
  }
  if (ctx->msg) {
    msg = ctx->msg;
  } else {
    snprintf(localmsg, sizeof(localmsg), "(non-string error object: %s)",
	     ctx->objtype ? ctx->objtype : "unknown");
    msg = localmsg;
  }
  lua_createtable(L, 0, 32);
  info_idx = lua_gettop(L);
  setfield_str(L, info_idx, "event", "assert");
  setfield_str(L, info_idx, "message", msg);
  setfield_str(L, info_idx, "error_type",
	       ctx->msg ? "string" : (ctx->objtype ? ctx->objtype : "unknown"));
  setthreadV(L, L->top, L);
  incr_top(L);
  lua_setfield(L, info_idx, "thread");

  /* Fill current frame aliases from a summary snapshot. */
  {
    VMSummary s;
    collect_summary(L, L, 1, &s);
    setfield_int(L, info_idx, "stack_frames", (int32_t)s.frames);
    setfield_int(L, info_idx, "stack_lua_frames", (int32_t)s.lua_frames);
    setfield_int(L, info_idx, "stack_depth", (int32_t)s.depth);
    setfield_str(L, info_idx, "source", s.current_source);
    setfield_str(L, info_idx, "short_src", s.current_short_src);
    setfield_int(L, info_idx, "line", s.current_line);
    setfield_int(L, info_idx, "linedefined", s.current_linedefined);
    setfield_int(L, info_idx, "lastlinedefined", s.current_lastlinedefined);
    setfield_str(L, info_idx, "what", s.current_what);
    setfield_str(L, info_idx, "name", s.current_name);
    setfield_str(L, info_idx, "namewhat", s.current_namewhat);
    setfield_int(L, info_idx, "nups", s.current_nups);
    setfield_int(L, info_idx, "nparams", s.current_nparams);
    setfield_bool(L, info_idx, "isvararg", s.current_isvararg);
    if (s.current_fn) {
      setfuncV(L, L->top, s.current_fn);
      incr_top(L);
    } else {
      setnilV(L->top);
      incr_top(L);
    }
    lua_setfield(L, info_idx, "func");
  }
  /* Frames/locals/upvalues. */
  if (cfg.maxframes > 0) {
    assertdump_collect_frames(L, info_idx, &cfg);
    if (cfg.traceback)
      assertdump_build_traceback(L, info_idx);
  }
  /* Full VM stats. */
  lj_introspect_pushstats(L, L, 1, 1);
  {
    int st_idx = lua_gettop(L);
    lua_pushvalue(L, st_idx);
    lua_setfield(L, info_idx, "stats");
    lua_getfield(L, st_idx, "gc");
    lua_setfield(L, info_idx, "gc");
    lua_getfield(L, st_idx, "jit");
    lua_setfield(L, info_idx, "jit");
    lua_pop(L, 1);
  }
  /* Frame aliases may be refined from the nearest Lua frame. */
  if (cfg.maxframes > 0) {
    static const char *const cfields[] = {
      "source", "short_src", "line", "linedefined", "lastlinedefined",
      "what", "name", "namewhat", "func", "locals", "upvalues"
    };
    size_t fi;
    for (fi = 0; fi < sizeof(cfields)/sizeof(cfields[0]); fi++) {
      lua_getfield(L, info_idx, cfields[fi]);
      if (!lua_isnil(L, -1)) {
	lua_getfield(L, info_idx, "frames");
	if (lua_istable(L, -1)) {
	  lua_rawgeti(L, -1, 1);
	  if (lua_istable(L, -1)) {
	    lua_getfield(L, -1, cfields[fi]);
	    if (!lua_isnil(L, -1)) {
	      lua_pushvalue(L, -1);
	      lua_setfield(L, info_idx, cfields[fi]);
	    }
	    lua_pop(L, 1);
	  }
	  lua_pop(L, 1);
	}
	lua_pop(L, 1);
      }
      lua_pop(L, 1);
    }
  }
  /* Default output. */
  if (cfg.stream != 0) {
    FILE *out = cfg.stream == 2 ? stdout : stderr;
    assertdump_print(out, L, info_idx);
  }
  /* Hook call, protected so hook errors do not replace assert error.
  ** Suspend trace recording while executing Lua hook code: the hook is
  ** diagnostics, not part of the program trace, and must not be recorded.
  */
  if (has_hook && hook_idx > 0) {
#if LJ_HASJIT
    jit_State *J = G2J(G(L));
    uint32_t savedstate = J->state;
    TraceNo savedparent = J->parent;
    ExitNo savedexit = J->exitno;
    int savedexitcode = J->exitcode;
    J->state = LJ_TRACE_IDLE;
    J->diag_suspend = 1;
#endif
    lua_pushvalue(L, hook_idx);
    lua_pushvalue(L, info_idx);
    if (lua_pcall(L, 1, 0, 0) != 0)
      lua_pop(L, 1);
#if LJ_HASJIT
    J->diag_suspend = 0;
    J->state = savedstate;
    J->parent = savedparent;
    J->exitno = savedexit;
    J->exitcode = savedexitcode;
#endif
  }
  lua_settop(L, top0);
  return NULL;
}

void lj_assert_dump(lua_State *L, const char *msg, const char *objtype)
{
  AssertDumpCtx ctx;
  cTValue *tv;
  int enabled;
  global_State *g = G(L);
  if (g->assertdump_active) return;
  tv = reg_get_key(L, KEY_ASSERTDUMP);
  if (tv && !tvisnil(tv)) {
    if (tvisbool(tv) && !boolV(tv)) return;
    enabled = 1;
  } else {
    int stream;
    enabled = env_assertdump(&stream);
  }
  if (!enabled) return;
  ctx.msg = msg;
  ctx.objtype = objtype;
  g->assertdump_active = 1;
  {
    ptrdiff_t baseofs = savestack(L, L->base);
    ptrdiff_t topofs = savestack(L, L->top);
    int status = lj_vm_cpcall(L, NULL, &ctx, assertdump_cp_run);
    if (status) {
      /* Error inside dump collection: ignore, preserve original assert. */
    }
    L->base = restorestack(L, baseofs);
    L->top = restorestack(L, topofs);
  }
  g->assertdump_active = 0;
}

/* Assert dump config API. */

static int set_assertdump_table(lua_State *L, int argidx)
{
  int idx, newidx;
  char sbuf[32];
  int hook, has_stream, enabled;
  lua_pushvalue(L, argidx);
  idx = lua_gettop(L);
  lua_getfield(L, idx, "hook");
  hook = lua_isfunction(L, -1);
  if (!lua_isnil(L, -1) && !lua_isfunction(L, -1) &&
      !(lua_isboolean(L, -1) && !lua_toboolean(L, -1))) {
    lua_pop(L, 1); lua_pop(L, 1);
    return -1;
  }
  lua_pop(L, 1);
  enabled = cfg_getbool(L, idx, "enabled", 1);
  has_stream = cfg_getstr(L, idx, "stream", sbuf, sizeof(sbuf));
  if (has_stream && strcmp(sbuf, "stderr") && strcmp(sbuf, "stdout") &&
      strcmp(sbuf, "none")) {
    lua_pop(L, 1);
    return -2;
  }
  lua_createtable(L, 0, 10);
  newidx = lua_gettop(L);
  setfield_bool(L, newidx, "enabled", enabled);
  lua_getfield(L, idx, "hook");
  lua_setfield(L, newidx, "hook");
  lua_pushstring(L, has_stream ? sbuf : (hook ? "none" : "stderr"));
  lua_setfield(L, newidx, "stream");
  setfield_bool(L, newidx, "traceback",
		cfg_getbool(L, idx, "traceback", 1));
  setfield_bool(L, newidx, "locals", cfg_getbool(L, idx, "locals", 1));
  setfield_bool(L, newidx, "upvalues",
		cfg_getbool(L, idx, "upvalues", 1));
  setfield_int(L, newidx, "maxframes",
	       (int32_t)cfg_getint(L, idx, "maxframes", 16, 1, 64));
  setfield_int(L, newidx, "maxlocals",
	       (int32_t)cfg_getint(L, idx, "maxlocals", 16, 0, 64));
  setfield_int(L, newidx, "maxupvalues",
	       (int32_t)cfg_getint(L, idx, "maxupvalues", 16, 0, 64));
  setfield_int(L, newidx, "maxvalue",
	       (int32_t)cfg_getint(L, idx, "maxvalue", 80, 8, 512));
  reg_set_key(L, KEY_ASSERTDUMP, L->top - 1);
  lua_pop(L, 2);
  return 1;
}

int lj_assert_setdump_lua(lua_State *L)
{
  int nargs = (int)(L->top - L->base);
  if (nargs < 1) {
    TValue f;
    setboolV(&f, 0);
    reg_set_key(L, KEY_ASSERTDUMP, &f);
    return 0;
  }
  {
    cTValue *o = L->base;
    if (tvisnil(o) || tvisfalse(o)) {
      TValue f;
      setboolV(&f, 0);
      reg_set_key(L, KEY_ASSERTDUMP, &f);
    } else if (tvistrue(o)) {
      TValue t;
      setboolV(&t, 1);
      reg_set_key(L, KEY_ASSERTDUMP, &t);
    } else if (tvisfunc(o)) {
      reg_set_key(L, KEY_ASSERTDUMP, o);
    } else if (tvisstr(o)) {
      const char *s = strdata(strV(o));
      if (!strcmp(s, "env") || !strcmp(s, "default")) {
	reg_clear_key(L, KEY_ASSERTDUMP);
      } else {
	lj_err_callermsg(L,
	  "assertdump option must be true, false, function, table, 'env' or 'default'");
      }
    } else if (tvistab(o)) {
      int r = set_assertdump_table(L, 1);
      if (r == -1)
	lj_err_callermsg(L,
	  "assertdump option 'hook' must be a function or false");
      if (r == -2)
	lj_err_callermsg(L,
	  "assertdump option 'stream' must be 'stderr', 'stdout' or 'none'");
    } else {
      lj_err_callermsg(L,
	"assertdump option must be true, false, function, table, 'env' or 'default'");
    }
  }
  return 0;
}

int lj_assert_getdump_lua(lua_State *L)
{
  cTValue *tv = reg_get_key(L, KEY_ASSERTDUMP);
  if (!tv || tvisnil(tv)) {
    int stream;
    if (env_assertdump(&stream)) {
      if (stream == 2) {
	lua_createtable(L, 0, 2);
	setfield_bool(L, lua_gettop(L), "enabled", 1);
	setfield_str(L, lua_gettop(L), "stream", "stdout");
      } else {
	lua_pushboolean(L, 1);
      }
    } else {
      lua_pushboolean(L, 0);
    }
    return 1;
  }
  copyTV(L, L->top, tv);
  incr_top(L);
  return 1;
}

/* -- Breakpoints --------------------------------------------------------- */

static GCtab *bp_get_root(lua_State *L)
{
  cTValue *tv = reg_get_key(L, KEY_BREAKPOINTS);
  return (tv && tvistab(tv)) ? tabV(tv) : NULL;
}

static GCtab *bp_ensure_root(lua_State *L)
{
  GCtab *root = bp_get_root(L);
  if (!root) {
    TValue tv;
    root = lj_tab_new(L, 0, 2);
    settabV(L, &tv, root);
    reg_set_key(L, KEY_BREAKPOINTS, &tv);
  }
  return root;
}

static GCtab *bp_get_inner(lua_State *L, GCtab *root, GCproto *pt)
{
  TValue pk;
  cTValue *tv;
  setgcVraw(&pk, obj2gco(pt), LJ_TPROTO);
  tv = lj_tab_get(L, root, &pk);
  return (tv && tvistab(tv)) ? tabV(tv) : NULL;
}

static GCtab *bp_ensure_inner(lua_State *L, GCtab *root, GCproto *pt,
			      int auto_disable)
{
  GCtab *inner = bp_get_inner(L, root, pt);
  if (!inner) {
    TValue pk, iv;
    inner = lj_tab_new(L, 0, 3);
    setintV(lj_tab_setint(L, inner, -1), 0);
    setintV(lj_tab_setint(L, inner, -2), auto_disable ? 1 : 0);
    setgcVraw(&pk, obj2gco(pt), LJ_TPROTO);
    settabV(L, &iv, inner);
    copyTV(L, lj_tab_set(L, root, &pk), &iv);
    lj_gc_anybarriert(L, root);
  }
  return inner;
}

static int bp_inner_auto(GCtab *inner)
{
  cTValue *tv;
  if (!inner) return 0;
  tv = lj_tab_getint(inner, -2);
  if (tv && tvisint(tv)) return intV(tv) != 0;
  if (tv && tvisnum(tv)) return numV(tv) != 0;
  return 0;
}

void lj_bp_set_auto(lua_State *L, GCproto *pt, int auto_disable)
{
  GCtab *root = bp_get_root(L);
  if (root) {
    GCtab *inner = bp_get_inner(L, root, pt);
    if (inner) {
      setintV(lj_tab_setint(L, inner, -2), auto_disable ? 1 : 0);
      lj_gc_anybarriert(L, inner);
    }
  }
}

static int32_t bp_inner_count(GCtab *inner)
{
  cTValue *tv;
  if (!inner) return 0;
  tv = lj_tab_getint(inner, -1);
  if (tv && tvisint(tv)) return intV(tv);
  if (tv && tvisnum(tv)) return lj_num2int(numV(tv));
  return 0;
}

static void bp_remove_inner(lua_State *L, GCtab *root, GCproto *pt)
{
  TValue pk;
  setgcVraw(&pk, obj2gco(pt), LJ_TPROTO);
  copyTV(L, lj_tab_set(L, root, &pk), niltv(L));
  lj_gc_anybarriert(L, root);
}

static void bp_remove_last(lua_State *L, GCtab *root, GCproto *pt,
			   GCtab *inner)
{
  int auto_disable = bp_inner_auto(inner);
  bp_remove_inner(L, root, pt);
  if (auto_disable) {
    pt->flags &= ~PROTO_NOJIT;
#if LJ_HASJIT
    lj_trace_reenableproto(pt);
#endif
  }
}

void lj_bp_dispatch_update(lua_State *L)
{
  global_State *g = G(L);
  g->bpactive = g->bpcount ? 1 : 0;
  g->hookmask = (uint8_t)((g->hookmask & ~HOOK_EVENTMASK) |
    (g->userhookmask & HOOK_EVENTMASK) |
    (g->bpactive ? LUA_MASKLINE : 0));
  lj_trace_abort(g);
  lj_dispatch_update(g, 0);
}

static GCproto *bp_check_proto(lua_State *L)
{
  TValue *o = L->base;
  if (o < L->top) {
    if (tvisproto(o))
      return protoV(o);
    if (tvisfunc(o) && isluafunc(funcV(o)))
      return funcproto(funcV(o));
  }
  lj_err_callermsg(L, "breakpoint target must be a Lua function");
  return NULL;
}

static int32_t bp_check_line(lua_State *L)
{
  int32_t line = lj_lib_checkint(L, 2);
  if (line <= 0)
    lj_err_callermsg(L, "breakpoint line must be a positive integer");
  return line;
}

int lj_bp_proto_has(lua_State *L, GCproto *pt)
{
  global_State *g = G(L);
  GCtab *root, *inner;
  if (!g->bpactive || !pt) return 0;
  root = bp_get_root(L);
  if (!root) return 0;
  inner = bp_get_inner(L, root, pt);
  return bp_inner_count(inner) > 0;
}

int lj_bp_set_lua(lua_State *L)
{
  GCproto *pt = bp_check_proto(L);
  int line = (int)bp_check_line(L);
  global_State *g = G(L);
  int nargs = (int)(L->top - L->base);
  TValue htv;
  int add = 0;
  GCtab *root, *inner;
  TValue oldv;
  if (nargs >= 3 && !tvisnil(L->base+2)) {
    (void)lj_lib_checkfunc(L, 3);
    copyTV(L, &htv, L->base+2);
    add = 1;
  } else {
    setnilV(&htv);
  }
  if (g->hookmask & HOOK_GC)
    lj_err_caller(L, LJ_ERR_NOGCMM);
  root = bp_ensure_root(L);
  inner = bp_get_inner(L, root, pt);
  if (inner) {
    cTValue *old = lj_tab_getint(inner, (int32_t)line);
    if (old && tvisfunc(old)) copyTV(L, &oldv, old);
    else setnilV(&oldv);
  } else {
    setnilV(&oldv);
  }
  if (add) {
    int was_old = tvisfunc(&oldv);
    if (!inner) {
      /* First breakpoint for this proto: disable JIT and flush traces. */
      int auto_disable = !(pt->flags & PROTO_NOJIT);
      pt->flags |= PROTO_NOJIT;
      lj_trace_abort(g);
      (void)lj_trace_flushall(L);
      inner = bp_ensure_inner(L, root, pt, auto_disable);
    }
    copyTV(L, lj_tab_setint(L, inner, (int32_t)line), &htv);
    lj_gc_anybarriert(L, inner);
    if (!was_old) {
      int32_t cnt = bp_inner_count(inner) + 1;
      setintV(lj_tab_setint(L, inner, -1), cnt);
      g->bpcount++;
    }
  } else {
    if (inner && tvisfunc(&oldv)) {
      int32_t cnt = bp_inner_count(inner) - 1;
      copyTV(L, lj_tab_setint(L, inner, (int32_t)line), niltv(L));
      lj_gc_anybarriert(L, inner);
      if (cnt <= 0) {
	bp_remove_last(L, root, pt, inner);
      } else {
	setintV(lj_tab_setint(L, inner, -1), cnt);
      }
      if (g->bpcount > 0) g->bpcount--;
      if (g->bpcount == 0)
	lj_bp_dispatch_update(L);
    }
  }
  if (g->bpcount && g->bpactive == 0)
    lj_bp_dispatch_update(L);
  copyTV(L, L->top, &oldv);
  incr_top(L);
  return 1;
}

int lj_bp_get_lua(lua_State *L)
{
  GCproto *pt = bp_check_proto(L);
  int line = (int)bp_check_line(L);
  GCtab *root, *inner;
  cTValue *tv = NULL;
  root = bp_get_root(L);
  if (root) {
    inner = bp_get_inner(L, root, pt);
    if (inner) tv = lj_tab_getint(inner, (int32_t)line);
  }
  if (tv && tvisfunc(tv)) {
    copyTV(L, L->top, tv);
    incr_top(L);
  } else {
    setnilV(L->top);
    incr_top(L);
  }
  return 1;
}

int lj_bp_getall_lua(lua_State *L)
{
  GCproto *pt = bp_check_proto(L);
  GCtab *root = bp_get_root(L);
  GCtab *inner = root ? bp_get_inner(L, root, pt) : NULL;
  int32_t cnt = bp_inner_count(inner);
  lua_createtable(L, 0, cnt > 0 ? cnt : 0);
  if (inner) {
    int out_idx = lua_gettop(L);
    int in_idx;
    settabV(L, L->top, inner);
    incr_top(L);
    in_idx = lua_gettop(L);
    lua_pushnil(L);
    while (lua_next(L, in_idx)) {
      int ktype = lua_type(L, -2);
      if (ktype == LUA_TNUMBER) {
	lua_Number n = lua_tonumber(L, -2);
	if (n > 0 && n == (lua_Number)(int32_t)n &&
	    lua_type(L, -1) == LUA_TFUNCTION) {
	  lua_pushnumber(L, n);
	  lua_pushvalue(L, -2);
	  lua_rawset(L, out_idx);
	}
      }
      lua_pop(L, 1);
    }
    lua_pop(L, 1);  /* Pop inner table. */
  }
  return 1;
}

int lj_bp_clear_lua(lua_State *L)
{
  GCproto *pt = bp_check_proto(L);
  global_State *g = G(L);
  GCtab *root = bp_get_root(L);
  GCtab *inner = root ? bp_get_inner(L, root, pt) : NULL;
  int32_t oldcnt = bp_inner_count(inner);
  if (oldcnt > 0) {
    bp_remove_last(L, root, pt, inner);
    if (g->bpcount >= (uint32_t)oldcnt) g->bpcount -= (uint32_t)oldcnt;
    else g->bpcount = 0;
    if (g->bpcount == 0)
      lj_bp_dispatch_update(L);
  }
  setintV(L->top, oldcnt);
  incr_top(L);
  return 1;
}

void lj_bp_check(lua_State *L, GCproto *pt, const BCIns *pc,
		 const BCIns *oldpc)
{
  global_State *g = G(L);
  GCtab *root, *inner;
  BCPos npc, opc;
  BCLine line;
  cTValue *tvh;
  if (!g->bpactive || !(g->hookmask & LUA_MASKLINE) ||
      !(pt->flags & PROTO_NOJIT) || hook_active(g))
    return;
  root = bp_get_root(L);
  if (!root) return;
  inner = bp_get_inner(L, root, pt);
  if (!inner) return;
  npc = proto_bcpos(pt, pc) - 1;
  opc = proto_bcpos(pt, oldpc) - 1;
  line = lj_debug_line(pt, npc);
  if (!(pc <= oldpc || opc >= pt->sizebc ||
	line != lj_debug_line(pt, opc)))
    return;
  tvh = lj_tab_getint(inner, (int32_t)line);
  if (!tvh || !tvisfunc(tvh)) return;
  lj_trace_abort(g);
#if LJ_HASPROFILE && !LJ_PROFILE_SIGPROF
  lj_profile_hook_enter(g);
#else
  hook_enter(g);
#endif
  lj_state_checkstack(L, 4+LUA_MINSTACK);
  copyTV(L, L->top, tvh);
  incr_top(L);
  setintV(L->top, (int32_t)line);
  incr_top(L);
  setfuncV(L, L->top, curr_func(L));
  incr_top(L);
  lua_call(L, 2, 0);
#if LJ_HASPROFILE && !LJ_PROFILE_SIGPROF
  lj_profile_hook_leave(g);
#else
  hook_leave(g);
#endif
}
