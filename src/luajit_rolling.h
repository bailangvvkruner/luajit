/*
** LuaJIT -- a Just-In-Time Compiler for Lua. https://luajit.org/
**
** Copyright (C) 2005-2026 Mike Pall. All rights reserved.
**
** Permission is hereby granted, free of charge, to any person obtaining
** a copy of this software and associated documentation files (the
** "Software"), to deal in the Software without restriction, including
** without limitation the rights to use, copy, modify, merge, publish,
** distribute, sublicense, and/or sell copies of the Software, and to
** permit persons to whom the Software is furnished to do so, subject to
** the following conditions:
**
** The above copyright notice and this permission notice shall be
** included in all copies or substantial portions of the Software.
**
** THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
** EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
** MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
** IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
** CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
** TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
** SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
**
** [ MIT license: https://www.opensource.org/licenses/mit-license.php ]
*/

#ifndef _LUAJIT_H
#define _LUAJIT_H

#include "lua.h"

#define LUAJIT_VERSION		"LuaJIT 2.1.ROLLING"
#define LUAJIT_VERSION_NUM	20199  /* Deprecated. */
#define LUAJIT_VERSION_SYM	luaJIT_version_2_1_ROLLING
#define LUAJIT_COPYRIGHT	"Copyright (C) 2005-2026 Mike Pall"
#define LUAJIT_URL		"https://luajit.org/"

/* Global+ modes for luaJIT_setglobalplus. */
#define LUAJIT_GLOBAL_PLUS_OFF		0
#define LUAJIT_GLOBAL_PLUS_ON		1
#define LUAJIT_GLOBAL_PLUS_STRICT	2

/* Modes for luaJIT_setmode. */
#define LUAJIT_MODE_MASK	0x00ff

enum {
  LUAJIT_MODE_ENGINE,		/* Set mode for whole JIT engine. */
  LUAJIT_MODE_DEBUG,		/* Set debug mode (idx = level). */

  LUAJIT_MODE_FUNC,		/* Change mode for a function. */
  LUAJIT_MODE_ALLFUNC,		/* Recurse into subroutine protos. */
  LUAJIT_MODE_ALLSUBFUNC,	/* Change only the subroutines. */

  LUAJIT_MODE_TRACE,		/* Flush a compiled trace. */

  LUAJIT_MODE_WRAPCFUNC = 0x10,	/* Set wrapper mode for C function calls. */

  LUAJIT_MODE_MAX
};

/* Flags or'ed in to the mode. */
#define LUAJIT_MODE_OFF		0x0000	/* Turn feature off. */
#define LUAJIT_MODE_ON		0x0100	/* Turn feature on. */
#define LUAJIT_MODE_FLUSH	0x0200	/* Flush JIT-compiled code. */

/* LuaJIT public C API. */

/* Control the JIT engine. */
LUA_API int luaJIT_setmode(lua_State *L, int idx, int mode);

/* Enable/disable Global+ load-time binding for subsequently loaded sources. */
LUA_API void luaJIT_setglobalplus(lua_State *L, int mode);

/* Low-overhead profiling API. */
typedef void (*luaJIT_profile_callback)(void *data, lua_State *L,
					int samples, int vmstate);
LUA_API void luaJIT_profile_start(lua_State *L, const char *mode,
				  luaJIT_profile_callback cb, void *data);
LUA_API void luaJIT_profile_stop(lua_State *L);
LUA_API const char *luaJIT_profile_dumpstack(lua_State *L, const char *fmt,
					     int depth, size_t *len);

/* Enforce (dynamic) linker error for version mismatches. Call from main. */
LUA_API void LUAJIT_VERSION_SYM(void);

/* Public VM introspection C API. */
#include <stdint.h>

#define LUAJIT_VMSTATS_ABI		1
#define LUAJIT_VMSTATS_BUILD_JIT	0x00000001u
#define LUAJIT_VMSTATS_BUILD_FFI	0x00000002u
#define LUAJIT_VMSTATS_BUILD_PROFILE	0x00000004u
#define LUAJIT_VMSTATS_BUILD_GC64	0x00000008u
#define LUAJIT_VMSTATS_BUILD_DUALNUM	0x00000010u
#define LUAJIT_VMSTATS_BUILD_FPU	0x00000020u
#define LUAJIT_VMSTATS_BUILD_BUFFER	0x00000040u

typedef struct luaJIT_vmstats {
  uint32_t size;		/* in: sizeof(luaJIT_vmstats), out: filled size */
  uint32_t abi;			/* LUAJIT_VMSTATS_ABI */
  uint32_t version_num;		/* LUAJIT_VERSION_NUM */
  uint32_t build_flags;		/* LUAJIT_VMSTATS_BUILD_* */
  const char *version;		/* static version string */
  const char *arch;		/* static architecture name */
  const char *os;		/* static OS name */
  uint32_t gc_state;		/* GCSpause..GCSfinalize */
  uint32_t gc_pause;		/* GC pause percentage */
  uint32_t gc_stepmul;		/* GC step multiplier percentage */
  uint64_t gc_total;		/* bytes allocated */
  uint64_t gc_threshold;		/* bytes */
  uint64_t gc_estimate;		/* bytes */
  uint64_t gc_debt;		/* bytes */
  uint64_t gc_objects;		/* objects in GC root list */
  uint32_t stack_frames;		/* total call frames */
  uint32_t stack_lua_frames;	/* Lua frames */
  uint32_t stack_c_frames;	/* C/continuation frames */
  uint32_t stack_depth;		/* used stack slots */
  uint32_t stack_size;		/* allocated stack slots */
  uint32_t thread_status;	/* 0 running, 1 suspended, 2 normal, 3 dead */
  uint32_t jit_compiled;		/* JIT compiled in? */
  uint32_t jit_on;		/* JIT engine enabled? */
  uint32_t jit_state;		/* trace compiler state id */
  uint32_t jit_current_trace;	/* current compiling trace number */
  uint32_t jit_parent_trace;	/* parent side trace number */
  uint64_t jit_trace_count;	/* live traces */
  uint64_t jit_ir_instructions;	/* live IR instructions */
  uint64_t jit_mcode_bytes;	/* live machine code bytes */
  uint64_t jit_mcode_alloc;	/* allocated mcode areas */
  uint64_t jit_abort_count;	/* trace aborts */
  uint64_t jit_blacklist_count;	/* blacklisted PCs */
  uint32_t jit_penalty_active;	/* active penalty slots */
  int32_t current_line;		/* nearest Lua frame line or -1 */
  char current_source[LUA_IDSIZE];	/* chunk source */
  char current_short_src[LUA_IDSIZE];	/* shortened source */
  char current_what[16];	/* "Lua", "main", "C", ... */
  lua_State *thread;		/* target thread */
} luaJIT_vmstats;

LUA_API int luaJIT_getvmstats(lua_State *L, luaJIT_vmstats *out);

#error "DO NOT USE luajit_rolling.h -- only include build-generated luajit.h"
#endif
