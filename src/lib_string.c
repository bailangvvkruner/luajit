/*
** String library.
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Major portions taken verbatim or adapted from the Lua interpreter.
** Copyright (C) 1994-2008 Lua.org, PUC-Rio. See Copyright Notice in lua.h
*/

#define lib_string_c
#define LUA_LIB

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#include "lj_obj.h"
#include "lj_gc.h"
#include "lj_err.h"
#include "lj_buf.h"
#include "lj_str.h"
#include "lj_tab.h"
#include "lj_meta.h"
#include "lj_state.h"
#include "lj_ff.h"
#include "lj_bcdump.h"
#include "lj_char.h"
#include "lj_strfmt.h"
#include "lj_lib.h"

/* ------------------------------------------------------------------------ */

#define LJLIB_MODULE_string

LJLIB_LUA(string_len) /*
  function(s)
    CHECK_str(s)
    return #s
  end
*/

LJLIB_ASM(string_byte)		LJLIB_REC(string_range 0)
{
  GCstr *s = lj_lib_checkstr(L, 1);
  int32_t len = (int32_t)s->len;
  int32_t start = lj_lib_optint(L, 2, 1);
  int32_t stop = lj_lib_optint(L, 3, start);
  int32_t n, i;
  const unsigned char *p;
  if (stop < 0) stop += len+1;
  if (start < 0) start += len+1;
  if (start <= 0) start = 1;
  if (stop > len) stop = len;
  if (start > stop) return FFH_RES(0);  /* Empty interval: return no results. */
  start--;
  n = stop - start;
  if ((uint32_t)n > LUAI_MAXCSTACK)
    lj_err_caller(L, LJ_ERR_STRSLC);
  lj_state_checkstack(L, (MSize)n);
  p = (const unsigned char *)strdata(s) + start;
  for (i = 0; i < n; i++)
    setintV(L->base + i-1-LJ_FR2, p[i]);
  return FFH_RES(n);
}

LJLIB_ASM(string_char)		LJLIB_REC(.)
{
  int i, nargs = (int)(L->top - L->base);
  char *buf = lj_buf_tmp(L, (MSize)nargs);
  for (i = 1; i <= nargs; i++) {
    int32_t k = lj_lib_checkint(L, i);
    if (!checku8(k))
      lj_err_arg(L, i, LJ_ERR_BADVAL);
    buf[i-1] = (char)k;
  }
  setstrV(L, L->base-1-LJ_FR2, lj_str_new(L, buf, (size_t)nargs));
  return FFH_RES(1);
}

LJLIB_ASM(string_sub)		LJLIB_REC(string_range 1)
{
  lj_lib_checkstr(L, 1);
  lj_lib_checkint(L, 2);
  setintV(L->base+2, lj_lib_optint(L, 3, -1));
  return FFH_RETRY;
}

LJLIB_CF(string_rep)		LJLIB_REC(.)
{
  GCstr *s = lj_lib_checkstr(L, 1);
  lua_Number rn = lj_lib_checknum(L, 2);
  int32_t rep;
  if (!(rn >= -2147483648.0 && rn <= 2147483647.0))
    lj_err_arg(L, 2, LJ_ERR_NUMRNG);
  rep = lj_num2int(rn);
  GCstr *sep = lj_lib_optstr(L, 3);
  SBuf *sb = lj_buf_tmp_(L);
  if (sep && rep > 1) {
    GCstr *s2 = lj_buf_cat2str(L, sep, s);
    lj_buf_reset(sb);
    lj_buf_putstr(sb, s);
    s = s2;
    rep--;
  }
  sb = lj_buf_putstr_rep(sb, s, rep);
  setstrV(L, L->top-1, lj_buf_str(L, sb));
  lj_gc_check(L);
  return 1;
}

LJLIB_ASM(string_reverse)  LJLIB_REC(string_op IRCALL_lj_buf_putstr_reverse)
{
  lj_lib_checkstr(L, 1);
  return FFH_RETRY;
}
LJLIB_ASM_(string_lower)  LJLIB_REC(string_op IRCALL_lj_buf_putstr_lower)
LJLIB_ASM_(string_upper)  LJLIB_REC(string_op IRCALL_lj_buf_putstr_upper)

/* ------------------------------------------------------------------------ */

static int writer_buf(lua_State *L, const void *p, size_t size, void *sb)
{
  lj_buf_putmem((SBuf *)sb, p, (MSize)size);
  UNUSED(L);
  return 0;
}

LJLIB_CF(string_dump)
{
  GCproto *pt = lj_lib_checkLproto(L, 1, 1);
  uint32_t flags = 0;
  SBuf *sb;
  TValue *o = L->base+1;
  if (o < L->top) {
    if (tvisstr(o)) {
      const char *mode = strVdata(o);
      char c;
      while ((c = *mode++)) {
	if (c == 's') flags |= BCDUMP_F_STRIP;
	if (c == 'd') flags |= BCDUMP_F_DETERMINISTIC;
      }
    } else if (tvistruecond(o)) {
      flags |= BCDUMP_F_STRIP;
    }
  }
  sb = lj_buf_tmp_(L);  /* Assumes lj_bcwrite() doesn't use tmpbuf. */
  L->top = L->base+1;
  if (!pt || lj_bcwrite(L, pt, writer_buf, sb, flags))
    lj_err_caller(L, LJ_ERR_STRDUMP);
  setstrV(L, L->top-1, lj_buf_str(L, sb));
  lj_gc_check(L);
  return 1;
}

/* ------------------------------------------------------------------------ */

/* macro to `unsign' a character */
#define uchar(c)	((unsigned char)(c))

/* ------------------------------------------------------------------------ */
/* Lua pattern compiler and matcher.
**
** Patterns compile to compact tokens with delayed error tokens. A fast
** recursive matcher mirrors the classic engine for the common case; an
** explicit-stack matcher with bounded failed-state memoization and
** runlen/DSU candidate skipping takes over when backtracking grows. This
** turns worst cases from exponential into polynomial for patterns without
** back-references. Back-references are bounded by a cumulative work budget.
** Common patterns use stack buffers; large/exotic patterns fall back to heap.
*/

#define L_ESC		'%'
#define CAP_UNFINISHED	(-1)
#define CAP_POSITION	(-2)

typedef struct PatCapture {
  const char *init;
  ptrdiff_t len;
} PatCapture;

typedef struct PatUndo {
  const char *init;
  ptrdiff_t len;
  uint16_t slot;
  uint16_t oldlevel;
} PatUndo;

typedef struct MatchState {
  const char *src_init;  /* init of source string */
  const char *src_end;  /* end (`\0') of source string */
  lua_State *L;
  int level;  /* total number of captures (finished or unfinished) */
  int depth;
  PatCapture capture[LUA_MAXCAPTURES];
  int nundo;
  PatUndo undo[2*LUA_MAXCAPTURES+8];
} MatchState;

/* ------------------------------------------------------------------------ */

/* Character class bitmaps for bracket sets and %f frontier checks. */
static const uint8_t pat_class_bits[128][32] = {
  { 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01, 0x00, 0x00, 0xf8, 0x01, 0x00, 0x00, 0xf8, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00, 0xfc, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xff, 0xff, 0xff, 0xff, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01, 0x00, 0x00, 0xf8, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xff, 0xff, 0xff, 0xff, 0x01, 0x00, 0xff, 0x03, 0xfe, 0xff, 0xff, 0x07, 0xfe, 0xff, 0xff, 0x87, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xff, 0xc1, 0xff, 0xff, 0xfe, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01, 0x00, 0x00, 0xf8, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00, 0xfc, 0x01, 0x00, 0x00, 0xf8, 0x01, 0x00, 0x00, 0xf8, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00, 0xfc, 0x81, 0xff, 0xff, 0xff, 0x81, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xfe, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xfe, 0xff, 0xff, 0x07, 0xfe, 0xff, 0xff, 0x07, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0xfe, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xfe, 0xff, 0xff, 0x07, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0xfe, 0xff, 0x00, 0xfc, 0x01, 0x00, 0x00, 0xf8, 0x01, 0x00, 0x00, 0x78, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x3e, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xfe, 0xff, 0xff, 0x07, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0x03, 0xfe, 0xff, 0xff, 0x07, 0xfe, 0xff, 0xff, 0x07, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0x03, 0x7e, 0x00, 0x00, 0x00, 0x7e, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
  { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }
};

static void pat_set_bit(uint8_t *bits, int c)
{
  bits[c >> 3] |= (uint8_t)(1u << (c & 7));
}

static LJ_AINLINE int pat_get_bit(const uint8_t *bits, int c)
{
  return (bits[c >> 3] >> (c & 7)) & 1;
}

/* Build the exact match bitmap of a bracket class p..ec (ec points at ']'). */
static void pat_build_set(uint8_t *bits, const char *p, const char *ec)
{
  int sig = 1;
  memset(bits, 0, 32);
  if (*(p+1) == '^') {
    sig = 0;
    p++;  /* skip the '^' */
  }
  while (++p < ec) {
    if (*p == L_ESC) {
      int cl;
      p++;
      cl = uchar(*p);
      if (cl < 128) {
	const uint8_t *cb = pat_class_bits[cl];
	int i;
	for (i = 0; i < 32; i++) bits[i] |= cb[i];
      } else {
	pat_set_bit(bits, cl);
      }
    } else if ((*(p+1) == '-') && (p+2 < ec)) {
      int lo, hi, c;
      p += 2;
      lo = uchar(*(p-2));
      hi = uchar(*p);
      for (c = lo; c <= hi; c++) pat_set_bit(bits, c);
    } else {
      pat_set_bit(bits, uchar(*p));
    }
  }
  if (!sig) {
    int i;
    for (i = 0; i < 32; i++) bits[i] = (uint8_t)(~bits[i]);
  }
}

/* ------------------------------------------------------------------------ */

enum {
  PAT_END = 0,
  PAT_CHAR,
  PAT_ANY,
  PAT_SET,
  PAT_ESC,
  PAT_OPEN,
  PAT_CLOSE,
  PAT_BACKREF,
  PAT_BALANCE,
  PAT_FRONTIER,
  PAT_DOLLAR,
  PAT_ERR
};

typedef struct PatToken {
  uint8_t op;
  uint8_t q;   /* quantifier: 0, '?', '*', '+', '-' */
  uint8_t a;
  uint8_t b;
  uint32_t x;  /* set index or error code */
} PatToken;

typedef struct PatCompileOut {
  uint32_t ntokens;
  uint32_t nsets;
  uint32_t maxrec;
  uint8_t has_quant;
  uint8_t has_backref;
  int16_t mustchar;
} PatCompileOut;

/* classend without raising: returns NULL and sets *err on malformed input. */
static const char *pat_classend(const char *p, int *err)
{
  *err = 0;
  switch (*p++) {
  case L_ESC:
    if (*p == '\0') {
      *err = LJ_ERR_STRPATE;
      return NULL;
    }
    return p+1;
  case '[':
    if (*p == '^') p++;
    do {  /* look for a ']' */
      if (*p == '\0') {
	*err = LJ_ERR_STRPATM;
	return NULL;
      }
      if (*(p++) == L_ESC && *p != '\0')
	p++;  /* skip escapes (e.g. '%]') */
    } while (*p != ']');
    return p+1;
  default:
    return p;
  }
}

/* Compile the effective (NUL terminated) pattern. Malformed suffixes become
** PAT_ERR tokens, preserving the lazy error behaviour of the old matcher. */
static void pat_compile(const char *p, PatToken *tok, uint32_t tokcap,
			uint8_t *sets, uint32_t setcap, PatCompileOut *out)
{
  uint32_t nt = 0;
  uint32_t ns = 0;
  uint32_t maxrec = 0;
  uint8_t has_quant = 0, has_backref = 0;
  int mustchar = -1;
  int preblock = 0;
  uint8_t capstate[LUA_MAXCAPTURES];
  int cap_count = 0;
  memset(capstate, 0, sizeof(capstate));
  memset(out, 0, sizeof(*out));
  for (;;) {
    uint8_t op = PAT_END;
    uint8_t a = 0, b = 0, q = 0;
    uint32_t x = 0;
    if (*p == '\0') {
      if (nt < tokcap) {
	PatToken *t = &tok[nt++];
	t->op = PAT_END; t->q = 0; t->a = 0; t->b = 0; t->x = 0;
      }
      goto done;
    }
    if (*p == '(') {
      if (p[1] == ')') {
	op = PAT_OPEN; a = 1; p += 2;
      } else {
	op = PAT_OPEN; a = 0; p += 1;
      }
      maxrec++;
      if (cap_count >= LUA_MAXCAPTURES) {
	if (mustchar < 0) preblock = 1;
      } else {
	capstate[cap_count] = a ? 2 : 1;
	cap_count++;
      }
    } else if (*p == ')') {
      int ci;
      op = PAT_CLOSE; p += 1; maxrec++;
      for (ci = cap_count-1; ci >= 0; ci--)
	if (capstate[ci] == 1) break;
      if (ci < 0) {
	if (mustchar < 0) preblock = 1;
      } else {
	capstate[ci] = 2;
      }
    } else if (*p == L_ESC && p[1] == 'b') {
      if (p[2] == '\0' || p[3] == '\0') {
	op = PAT_ERR; x = (uint32_t)LJ_ERR_STRPATU; p += 2;
	goto emit_err;
      }
      op = PAT_BALANCE; a = uchar(p[2]); b = uchar(p[3]); p += 4;
    } else if (*p == L_ESC && p[1] == 'f') {
      const char *ep;
      int err = 0;
      p += 2;
      if (*p != '[') {
	op = PAT_ERR; x = (uint32_t)LJ_ERR_STRPATB;
	goto emit_err;
      }
      ep = pat_classend(p, &err);
      if (err) {
	op = PAT_ERR; x = (uint32_t)err;
	goto emit_err;
      }
      if (ns >= setcap) {
	op = PAT_ERR; x = (uint32_t)LJ_ERR_STRPATM;
	goto emit_err;
      }
      pat_build_set(sets + (size_t)ns*32, p, ep-1);
      op = PAT_FRONTIER; x = ns; ns++;
      p = ep;
    } else if (*p == L_ESC &&
	       lj_char_isdigit(uchar(p[1]))) {
      op = PAT_BACKREF; a = uchar(p[1]); p += 2;
      has_backref = 1;
      {
	int slot = (int)a - '1';
	if (slot < 0 || slot >= cap_count || capstate[slot] != 2) {
	  if (mustchar < 0) preblock = 1;
	}
      }
    } else if (*p == L_ESC && p[1] == '\0') {
      op = PAT_ERR; x = (uint32_t)LJ_ERR_STRPATE; p += 1;
      goto emit_err;
    } else if (*p == '$' && p[1] == '\0') {
      op = PAT_DOLLAR; p += 1;
    } else {
      const char *ep;
      int err = 0;
      ep = pat_classend(p, &err);
      if (err) {
	op = PAT_ERR; x = (uint32_t)err;
	goto emit_err;
      }
      if (*p == '.') {
	op = PAT_ANY;
      } else if (*p == '[') {
	if (ns >= setcap) {
	  op = PAT_ERR; x = (uint32_t)LJ_ERR_STRPATM;
	  goto emit_err;
	}
	pat_build_set(sets + (size_t)ns*32, p, ep-1);
	op = PAT_SET; x = ns; ns++;
      } else if (*p == L_ESC) {
	op = PAT_ESC; a = uchar(p[1]);
      } else {
	op = PAT_CHAR; a = uchar(*p);
      }
      if (*ep == '?' || *ep == '*' || *ep == '+' || *ep == '-') {
	q = uchar(*ep);
	p = ep+1;
      } else {
	p = ep;
      }
      if (q) { has_quant = 1; maxrec++; }
      if (op == PAT_CHAR && (q == 0 || q == '+') && mustchar < 0)
	mustchar = a;
    }
    if (nt < tokcap) {
      PatToken *t = &tok[nt++];
      t->op = op; t->q = q; t->a = a; t->b = b; t->x = x;
    }
    continue;
  emit_err:
    if (nt < tokcap) {
      PatToken *t = &tok[nt++];
      t->op = PAT_ERR; t->q = 0; t->a = 0; t->b = 0; t->x = x;
    }
    goto done;
  }
done:
  out->ntokens = nt;
  out->nsets = ns;
  out->maxrec = maxrec;
  out->has_quant = has_quant;
  out->has_backref = has_backref;
  if (preblock || maxrec > 180)
    mustchar = -1;
  out->mustchar = mustchar;
}

/* ------------------------------------------------------------------------ */

#define PAT_TOKMAX	192
#define PAT_SETMAX	16
#define PAT_KEYMAX	192
#define PAT_CACHE_ENTRIES	16

typedef struct PatProg {
  const PatToken *tok;
  const uint8_t *sets;
  uint32_t ntokens;
  uint32_t nsets;
  uint32_t maxrec;
  uint8_t has_quant;
  uint8_t has_backref;
  uint8_t memo_ok;
  int16_t mustchar;
} PatProg;

typedef struct PatProgBuf {
  PatProg p;
  PatToken toks[PAT_TOKMAX];
  uint8_t sets[PAT_SETMAX*32];
  PatToken *htoks;
  uint8_t *hsets;
  size_t htoks_bytes;
  size_t hsets_bytes;
  uint8_t owned;
} PatProgBuf;

typedef struct PatCacheEntry {
  PatProg prog;
  uint32_t hash;
  uint16_t keylen;
  uint8_t valid;
  uint8_t pad;
  uint8_t key[PAT_KEYMAX];
  PatToken tok[PAT_TOKMAX];
  uint8_t sets[PAT_SETMAX*32];
} PatCacheEntry;

#if defined(_MSC_VER)
#define PAT_THREAD_LOCAL __declspec(thread)
#define PAT_TLS_SUPPORTED 1
#elif defined(__GNUC__) || defined(__clang__)
#define PAT_THREAD_LOCAL __thread
#define PAT_TLS_SUPPORTED 1
#elif defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define PAT_THREAD_LOCAL _Thread_local
#define PAT_TLS_SUPPORTED 1
#else
#define PAT_THREAD_LOCAL
#define PAT_TLS_SUPPORTED 0
#endif

#if PAT_TLS_SUPPORTED
static PAT_THREAD_LOCAL PatCacheEntry pat_cache[PAT_CACHE_ENTRIES];
#else
/* Without TLS the bounded cache is disabled rather than shared unsafely. */
#endif

static size_t pat_efflen(const char *p, size_t maxlen)
{
  size_t i = 0;
  while (i < maxlen && p[i] != '\0') i++;
  return i;
}

static void pat_fill_prog(PatProg *pr, const PatToken *tok, const uint8_t *sets,
			  PatCompileOut *co)
{
  pr->tok = tok;
  pr->sets = sets;
  pr->ntokens = co->ntokens;
  pr->nsets = co->nsets;
  pr->maxrec = co->maxrec;
  pr->has_quant = co->has_quant;
  pr->has_backref = co->has_backref;
  pr->memo_ok = (uint8_t)(co->has_quant && co->ntokens <= 2048 &&
			  !co->has_backref && co->maxrec <= 180);
  pr->mustchar = co->mustchar;
}

static LJ_AINLINE int pat_must_absent(const PatProg *prog, const char *s,
				      const char *e)
{
  int mc = prog->mustchar;
  if (mc < 0) return 0;
  if (e <= s) return 1;  /* no mandatory char in empty/invalid range */
  return memchr(s, mc, (size_t)(e - s)) == NULL;
}

static LJ_AINLINE int pat_keyeq(const char *a, const char *b, size_t len)
{
  if (len <= 4) {
    if (len == 0) return 1;
    if (a[0] != b[0]) return 0;
    if (len == 1) return 1;
    if (a[1] != b[1]) return 0;
    if (len == 2) return 1;
    if (a[2] != b[2]) return 0;
    if (len == 3) return 1;
    return a[3] == b[3];
  }
  if (len <= 32) {
    size_t i;
    for (i = 0; i < len; i++)
      if (a[i] != b[i]) return 0;
    return 1;
  }
  return memcmp(a, b, len) == 0;
}

static LJ_AINLINE uint32_t pat_cache_index(uint32_t h)
{
  return (h * 2654435761u) >> 28;
}

static LJ_AINLINE PatCacheEntry *pat_cache_find(const char *pstr,
					       size_t plen, uint32_t h)
{
#if !PAT_TLS_SUPPORTED
  (void)pstr; (void)plen; (void)h;
  return NULL;
#else
  PatCacheEntry *e;
  if (plen >= PAT_KEYMAX) return NULL;
  e = &pat_cache[pat_cache_index(h)];
  if (e->valid && e->hash == h && e->keylen == (uint16_t)plen &&
      pat_keyeq((const char *)e->key, pstr, plen))
    return e;
  return NULL;
#endif
}

static PatProg *pat_cache_compile(const char *pstr, size_t plen, uint32_t h)
{
#if !PAT_TLS_SUPPORTED
  (void)pstr; (void)plen; (void)h;
  return NULL;
#else
  PatCacheEntry *e;
  int nbracket = 0;
  size_t j;
  PatCompileOut co;
  if (plen >= PAT_KEYMAX) return NULL;
  for (j = 0; j < plen; j++)
    if (pstr[j] == '[') nbracket++;
  if (nbracket > PAT_SETMAX) return NULL;
  e = &pat_cache[pat_cache_index(h)];
  e->valid = 0;
  pat_compile(pstr, e->tok, PAT_TOKMAX, e->sets, PAT_SETMAX, &co);
  memcpy(e->key, pstr, plen);
  e->keylen = (uint16_t)plen;
  e->hash = h;
  pat_fill_prog(&e->prog, e->tok, e->sets, &co);
  e->valid = 1;
  return &e->prog;
#endif
}

/* Pattern heap allocations go through LuaJIT's external allocation
** accounting path. They are visible to collectgarbage("count"/"allocated"/
** "meminfo"), allocator limits and emergency GC, but failure returns NULL so
** the pattern code can release all live buffers before raising a Lua error.
*/
static void *pat_mem_alloc(lua_State *L, size_t sz)
{
  global_State *g = G(L);
  void *p;
  if (LJ_UNLIKELY(sz == 0 || sz > (size_t)LJ_MAX_ALLOC))
    return NULL;
  if (!lj_gc_mem_try(L, (GCSize)sz))
    return NULL;
  p = g->allocf(g->allocd, NULL, 0, (size_t)sz);
  if (LJ_UNLIKELY(p == NULL))
    return NULL;
  lj_gc_mem_account(g, (GCSize)sz);
  return p;
}

static void pat_mem_free(lua_State *L, void *p, size_t sz)
{
  if (p != NULL)
    lj_mem_free(G(L), p, sz);
}

static int pat_build_local(lua_State *L, const char *pstr, size_t plen,
			   PatProgBuf *b)
{
  size_t nbracket = 0;
  size_t j;
  PatToken *tok;
  uint8_t *sets;
  uint32_t tokcap, setcap;
  PatCompileOut co;
  for (j = 0; j < plen; j++)
    if (pstr[j] == '[') nbracket++;
  b->owned = 0;
  b->htoks = NULL;
  b->hsets = NULL;
  b->htoks_bytes = 0;
  b->hsets_bytes = 0;
  if (plen < PAT_TOKMAX && nbracket <= PAT_SETMAX) {
    tok = b->toks;
    tokcap = PAT_TOKMAX;
    sets = b->sets;
    setcap = PAT_SETMAX;
  } else {
    size_t nt = plen + 2;
    size_t tokbytes, setbytes = 0;
    if (plen > (size_t)-1 - 2 ||
	nt > (size_t)0xffffffffu ||
	nt > (size_t)-1 / sizeof(PatToken) ||
	nbracket > (size_t)0xffffffffu ||
	nbracket > (size_t)-1 / 32)
      return 0;
    tokbytes = nt * sizeof(PatToken);
    tok = (PatToken *)pat_mem_alloc(L, tokbytes);
    if (!tok) return 0;
    b->htoks = tok;
    b->htoks_bytes = tokbytes;
    tokcap = (uint32_t)nt;
    if (nbracket > 0) {
      setbytes = nbracket * 32;
      sets = (uint8_t *)pat_mem_alloc(L, setbytes);
      if (!sets) {
	pat_mem_free(L, tok, tokbytes);
	b->htoks = NULL;
	b->htoks_bytes = 0;
	return 0;
      }
      b->hsets = sets;
      b->hsets_bytes = setbytes;
      setcap = (uint32_t)nbracket;
    } else {
      sets = b->sets;
      setcap = 0;
    }
    b->owned = 1;
  }
  pat_compile(pstr, tok, tokcap, sets, setcap, &co);
  pat_fill_prog(&b->p, tok, sets, &co);
  return 1;
}

static void pat_free_buf(lua_State *L, PatProgBuf *b)
{
  if (b->owned) {
    pat_mem_free(L, b->htoks, b->htoks_bytes);
    pat_mem_free(L, b->hsets, b->hsets_bytes);
    b->htoks = NULL;
    b->hsets = NULL;
    b->htoks_bytes = 0;
    b->hsets_bytes = 0;
    b->owned = 0;
  }
}

/* ------------------------------------------------------------------------ */

/* Memoization and matcher state. */
#define PAT_FRAMES_INLINE	64
#define PAT_MEMO_TRIGGER	4096
#define PAT_BT_TRIGGER	256
#define PAT_WORK_LIMIT		(uint64_t)16777216
#define PAT_FAST_WORK_LIMIT	((uint64_t)64<<20)
#define PAT_CUMULATIVE_WORK_LIMIT ((uint64_t)32<<20)
#define PAT_MEMO_WORK_LIMIT	(uint64_t)134217728
#define PAT_MEMO_MAXBITS	((size_t)1<<27)
#define PAT_AUX_MAX		((size_t)8<<20)
#define PAT_BACKREF_WORK_LIMIT ((uint64_t)8000000)
#define PAT_ABORT ((const char *)1)
#define PAT_WORK_FLAG ((uint64_t)1 << 63)
#define PAT_BT_INC ((uint64_t)1 << 32)

enum {
  PF_READY = 0,
  PF_WAIT,
  PF_QGREEDY,
  PF_QLAZY,
  PF_QOPT
};

typedef struct PatFrame {
  const char *s;
  const char *cand;
  const char *limit;
  uint32_t pc;
  uint16_t depth;
  uint16_t undo;
  uint8_t kind;
  uint8_t pad;
} PatFrame;

typedef struct PatOp {
  PatProg *prog;
  PatProgBuf *pbuf;
  PatFrame *frames;
  uint64_t work;
  uint64_t brwork;  /* Actual backref bytes compared. */
  uint64_t carried;  /* Work carried over per-candidate resets (gmatch). */
  uint64_t cumwork;  /* Cumulative work across gsub attempts. */
  uint32_t frames_cap;
  uint8_t memo_active;
  uint8_t memo_disabled;
  uint8_t backtrack_seen;
  uint8_t force_iter;
  const char *match_end;
  uint8_t *memobits;
  size_t memo_stride;
  size_t aux_bytes;
  size_t memobits_bytes;
  size_t runbytes;
  size_t dsubytes;
  uint32_t memo_n;
  uint32_t **runlen;
  int32_t **dsu;
  uint8_t *runbuilt;
  uint8_t *dsubuilt;
  MatchState ms;
  PatFrame frames_inline[PAT_FRAMES_INLINE];
} PatOp;

static void pat_release_memo(PatOp *op)
{
  lua_State *L = op->ms.L;
  uint32_t i;
  if (op->runlen) {
    for (i = 0; i < op->memo_n; i++)
      if (op->runlen[i])
	pat_mem_free(L, op->runlen[i], op->runbytes);
    pat_mem_free(L, op->runlen, (size_t)op->memo_n * sizeof(uint32_t *));
    op->runlen = NULL;
  }
  if (op->dsu) {
    for (i = 0; i < op->memo_n; i++)
      if (op->dsu[i])
	pat_mem_free(L, op->dsu[i], op->dsubytes);
    pat_mem_free(L, op->dsu, (size_t)op->memo_n * sizeof(int32_t *));
    op->dsu = NULL;
  }
  if (op->runbuilt) {
    pat_mem_free(L, op->runbuilt, (size_t)op->memo_n);
    op->runbuilt = NULL;
  }
  if (op->dsubuilt) {
    pat_mem_free(L, op->dsubuilt, (size_t)op->memo_n);
    op->dsubuilt = NULL;
  }
  if (op->memobits) {
    pat_mem_free(L, op->memobits, op->memobits_bytes);
    op->memobits = NULL;
  }
  op->memo_n = 0;
  op->runbytes = 0;
  op->dsubytes = 0;
  op->memobits_bytes = 0;
  op->memo_stride = 0;
  op->memo_active = 0;
  op->aux_bytes = 0;
}

static void pat_release_frames_heap(PatOp *op)
{
  if (op->frames && op->frames != op->frames_inline) {
    pat_mem_free(op->ms.L, op->frames,
		 (size_t)op->frames_cap * sizeof(PatFrame));
    op->frames = NULL;
    op->frames_cap = 0;
  }
}

static void pat_release_all(PatOp *op, int free_prog)
{
  pat_release_memo(op);
  pat_release_frames_heap(op);
  if (free_prog && op->pbuf) pat_free_buf(op->ms.L, op->pbuf);
}

static void pat_raise(PatOp *op, int err)
{
  lua_State *L = op->ms.L;
  pat_release_all(op, 1);
  lj_err_caller(L, err);
}

static LJ_AINLINE void pat_init_op(PatOp *op, lua_State *L, PatProg *prog,
			PatProgBuf *pbuf, const char *src_init,
			const char *src_end)
{
  op->ms.L = L;
  op->ms.src_init = src_init;
  op->ms.src_end = src_end;
  op->prog = prog;
  op->pbuf = pbuf;
  op->frames = NULL;
  op->frames_cap = 0;
  op->work = 0;
  op->brwork = 0;
  op->carried = 0;
  op->cumwork = 0;
  op->memo_active = 0;
  op->memo_disabled = 0;
  op->backtrack_seen = 0;
  op->force_iter = 0;
  op->match_end = NULL;
  op->memobits = NULL;
  op->memo_stride = 0;
  op->aux_bytes = 0;
  op->memobits_bytes = 0;
  op->runbytes = 0;
  op->dsubytes = 0;
  op->memo_n = 0;
  op->runlen = NULL;
  op->dsu = NULL;
  op->runbuilt = NULL;
  op->dsubuilt = NULL;
  op->ms.level = 0;
  op->ms.depth = 0;
  op->ms.nundo = 0;
}

/* Total per-attempt work (unpack the fast matcher scan/backtrack counter)
** plus actual backref comparison bytes. */
static LJ_AINLINE uint64_t pat_raw_work(const PatOp *op)
{
  uint64_t w = op->work;
  if (w & PAT_WORK_FLAG)
    w = (uint64_t)(uint32_t)w + (uint64_t)((w >> 32) & 0x7fffffffu);
  return w;
}

static LJ_AINLINE uint64_t pat_work_cost(const PatOp *op)
{
  return pat_raw_work(op) + op->brwork + op->carried;
}

static void pat_charge_gsub(PatOp *op)
{
  uint64_t add = pat_work_cost(op);
  if (add > PAT_CUMULATIVE_WORK_LIMIT ||
      op->cumwork > PAT_CUMULATIVE_WORK_LIMIT - add)
    pat_raise(op, LJ_ERR_STRPATX);
  op->cumwork += add;
}

static void pat_charge_gmatch(PatOp *op, TValue *tvpos)
{
  uint64_t cum = (uint64_t)tvpos->u32.hi;
  uint64_t add = pat_work_cost(op);
  if (add > PAT_CUMULATIVE_WORK_LIMIT ||
      cum > PAT_CUMULATIVE_WORK_LIMIT - add) {
    tvpos->u32.hi = 0xffffffffu;  /* Keep budget exhausted across pcall. */
    pat_raise(op, LJ_ERR_STRPATX);
  }
  tvpos->u32.hi = (uint32_t)(cum + add);
}

static void pat_ensure_frames(PatOp *op)
{
  uint32_t cap;
  size_t nf, bytes;
  PatFrame *fp;
  lua_State *L = op->ms.L;
  if (!op->frames) {
    op->frames = op->frames_inline;
    op->frames_cap = PAT_FRAMES_INLINE;
  }
  if (op->prog->ntokens < 0xffffffffu &&
      (size_t)op->prog->ntokens + 1 <= op->frames_cap) return;
  pat_release_frames_heap(op);
  nf = (size_t)op->prog->ntokens + 1;
  if (op->prog->ntokens >= 0xffffffffu || nf > (size_t)0xffffffffu ||
      nf > (size_t)-1 / sizeof(PatFrame)) {
    pat_release_all(op, 1);
    lj_err_mem(L);
  }
  bytes = nf * sizeof(PatFrame);
  cap = (uint32_t)nf;
  fp = (PatFrame *)pat_mem_alloc(L, bytes);
  if (!fp) {
    pat_release_all(op, 1);
    lj_err_mem(L);
  }
  op->frames = fp;
  op->frames_cap = cap;
}

static LJ_AINLINE int pat_item_match(const PatProg *prog,
				    const PatToken *t, int c)
{
  switch (t->op) {
  case PAT_CHAR: return c == t->a;
  case PAT_ANY: return 1;
  case PAT_SET: {
    const uint8_t *bits = prog->sets + (size_t)t->x*32;
    return pat_get_bit(bits, c);
  }
  case PAT_ESC: {
    int cl = t->a;
    if (cl < 128) {
      const uint8_t *bits = pat_class_bits[cl];
      return pat_get_bit(bits, c);
    }
    return c == cl;
  }
  default: return 0;
  }
}

static void pat_restore_undo(MatchState *ms, uint16_t target)
{
  while (ms->nundo > (int)target) {
    PatUndo *u = &ms->undo[--ms->nundo];
    ms->capture[u->slot].init = u->init;
    ms->capture[u->slot].len = u->len;
    ms->level = (int)u->oldlevel;
  }
}

static int pat_memo_failed(PatOp *op, uint32_t pc, const char *s, uint16_t depth)
{
  size_t off, idx;
  (void)depth;
  if (!op->memo_active) return 0;
  off = (size_t)(s - op->ms.src_init);
  idx = (size_t)pc * op->memo_stride + off;
  return (op->memobits[idx >> 3] >> (idx & 7)) & 1;
}

static void pat_memo_mark_dense(PatOp *op, uint32_t pc, const char *s)
{
  size_t off = (size_t)(s - op->ms.src_init);
  size_t idx = (size_t)pc * op->memo_stride + off;
  op->memobits[idx >> 3] |= (uint8_t)(1u << (idx & 7));
}

static int pat_memo_failed_all(PatOp *op, uint32_t pc, const char *s,
			       uint16_t depth)
{
  (void)depth;
  if (!op->memo_active) return 0;
  return pat_memo_failed(op, pc, s, depth);
}

static void pat_memo_mark_all(PatOp *op, uint32_t pc, const char *s,
			      uint16_t depth)
{
  (void)depth;
  if (op->memo_active) pat_memo_mark_dense(op, pc, s);
}

static int pat_enable_memo(PatOp *op)
{
  PatProg *prog = op->prog;
  lua_State *L = op->ms.L;
  size_t len = (size_t)(op->ms.src_end - op->ms.src_init);
  uint32_t n = prog->ntokens;
  size_t states, bytes, ptrbytes, iptrbytes;
  if (op->memo_active) return 1;
  if (op->memo_disabled || !prog->memo_ok) {
    op->memo_disabled = 1;
    return 0;
  }
  if (n == 0 ||
      (size_t)n > (size_t)-1 / sizeof(uint32_t *) ||
      (size_t)n > (size_t)-1 / sizeof(int32_t *) ||
      len > PAT_MEMO_MAXBITS ||
      len + 1 > PAT_MEMO_MAXBITS / (size_t)n)
    goto fail;
  states = (size_t)n * (len + 1);
  bytes = (states + 7) >> 3;
  ptrbytes = (size_t)n * sizeof(uint32_t *);
  iptrbytes = (size_t)n * sizeof(int32_t *);
  op->memo_n = n;
  op->runbytes = (len + 1) * sizeof(uint32_t);
  op->dsubytes = (len + 2) * sizeof(int32_t);
  op->memobits = NULL;
  op->memobits_bytes = 0;
  op->memo_stride = 0;
  op->aux_bytes = 0;
  op->runlen = NULL;
  op->dsu = NULL;
  op->runbuilt = NULL;
  op->dsubuilt = NULL;
  op->runlen = (uint32_t **)pat_mem_alloc(L, ptrbytes);
  if (!op->runlen) goto oom;
  memset(op->runlen, 0, ptrbytes);
  op->runbuilt = (uint8_t *)pat_mem_alloc(L, (size_t)n);
  if (!op->runbuilt) goto oom;
  memset(op->runbuilt, 0, (size_t)n);
  op->dsu = (int32_t **)pat_mem_alloc(L, iptrbytes);
  if (!op->dsu) goto oom;
  memset(op->dsu, 0, iptrbytes);
  op->dsubuilt = (uint8_t *)pat_mem_alloc(L, (size_t)n);
  if (!op->dsubuilt) goto oom;
  memset(op->dsubuilt, 0, (size_t)n);
  op->memobits = (uint8_t *)pat_mem_alloc(L, bytes);
  if (!op->memobits) goto oom;
  memset(op->memobits, 0, bytes);
  op->memobits_bytes = bytes;
  op->memo_stride = len + 1;
  op->memo_active = 1;
  op->backtrack_seen = 0;
  return 1;
oom:
  pat_release_all(op, 1);
  lj_err_mem(L);
fail:
  pat_release_memo(op);
  op->memo_disabled = 1;
  return 0;
}

static uint32_t *pat_get_runlen(PatOp *op, uint32_t pc)
{
  const PatToken *t = &op->prog->tok[pc];
  MatchState *ms = &op->ms;
  uint32_t *arr;
  size_t len, i;
  if (!op->memo_active) return NULL;
  if (op->runbuilt[pc] == 2) return NULL;
  if (op->runbuilt[pc] == 1) return op->runlen[pc];
  len = (size_t)(ms->src_end - ms->src_init);
  if (len + 1 > (PAT_AUX_MAX - op->aux_bytes) / sizeof(uint32_t)) {
    op->runbuilt[pc] = 2;
    return NULL;
  }
  arr = (uint32_t *)pat_mem_alloc(op->ms.L, op->runbytes);
  if (!arr) {
    pat_release_all(op, 1);
    lj_err_mem(op->ms.L);
  }
  op->aux_bytes += op->runbytes;
  arr[len] = 0;
  for (i = len; i-- > 0;) {
    int c = uchar(ms->src_init[i]);
    arr[i] = pat_item_match(op->prog, t, c) ? arr[i+1] + 1 : 0;
  }
  op->runlen[pc] = arr;
  op->runbuilt[pc] = 1;
  return arr;
}

static int32_t *pat_get_dsu(PatOp *op, uint32_t pc)
{
  int32_t *d;
  size_t len = (size_t)(op->ms.src_end - op->ms.src_init);
  size_t i;
  if (!op->memo_active || !op->dsu) return NULL;
  if (op->dsubuilt[pc] == 2) return NULL;
  if (op->dsubuilt[pc] == 1) return op->dsu[pc];
  if (len + 2 > (PAT_AUX_MAX - op->aux_bytes) / sizeof(int32_t)) {
    op->dsubuilt[pc] = 2;
    return NULL;
  }
  d = (int32_t *)pat_mem_alloc(op->ms.L, op->dsubytes);
  if (!d) {
    pat_release_all(op, 1);
    lj_err_mem(op->ms.L);
  }
  op->aux_bytes += op->dsubytes;
  for (i = 0; i < len + 2; i++) d[i] = (int32_t)i;
  op->dsu[pc] = d;
  op->dsubuilt[pc] = 1;
  return d;
}

static int32_t pat_dsu_find_prev(int32_t *d, int32_t i)
{
  int32_t r = i;
  if (r < 0) return -1;
  while (r >= 0 && d[r] != r) r = d[r];
  while (i >= 0 && d[i] != i) {
    int32_t n = d[i];
    d[i] = r;
    i = n;
  }
  return r;
}

static int32_t pat_dsu_find_next(int32_t *d, int32_t i, int32_t sentinel)
{
  int32_t r = i;
  if (r >= sentinel) return sentinel;
  while (r < sentinel && d[r] != r) r = d[r];
  while (i < sentinel && d[i] != i) {
    int32_t n = d[i];
    d[i] = r;
    i = n;
  }
  return r;
}

/* Pick the first/next candidate position not already known to fail. */
static int pat_quant_pick(PatOp *op, uint32_t pc, const char *start,
			  const char *limit, int descending, const char **out)
{
  MatchState *ms = &op->ms;
  const char *src = ms->src_init;
  int32_t so = (int32_t)(start - src);
  int32_t lo;
  int32_t *d = NULL;
  if (descending) {
    lo = (int32_t)(limit - src);
    if (so < lo) return 0;
    if (op->memo_active) d = pat_get_dsu(op, pc);
    for (;;) {
      int32_t off;
      if (d) {
	int32_t r = pat_dsu_find_prev(d, so);
	off = r;
      } else {
	off = so;
      }
      if (off < lo) return 0;
      if (op->memo_active &&
	  pat_memo_failed(op, pc+1, src + off, 0)) {
	if (d) {
	  int32_t nr = pat_dsu_find_prev(d, off - 1);
	  d[off] = nr;
	  so = nr;
	  continue;
	}
	so = off - 1;
	continue;
      }
      *out = src + off;
      return 1;
    }
  } else {
    int32_t hi = (int32_t)(limit - src);
    int32_t sentinel = (int32_t)(ms->src_end - src) + 1;
    if (so > hi) return 0;
    if (op->memo_active) d = pat_get_dsu(op, pc);
    for (;;) {
      int32_t off;
      if (d) {
	int32_t r = pat_dsu_find_next(d, so, sentinel);
	off = r;
      } else {
	off = so;
      }
      if (off > hi) return 0;
      if (op->memo_active &&
	  pat_memo_failed(op, pc+1, src + off, 0)) {
	if (d) {
	  int32_t nr = pat_dsu_find_next(d, off + 1, sentinel);
	  d[off] = nr;
	  so = nr;
	  continue;
	}
	so = off + 1;
	continue;
      }
      *out = src + off;
      return 1;
    }
  }
}

/* ------------------------------------------------------------------------ */

static int pat_match_iter(PatOp *op, const char *start)
{
  MatchState *ms = &op->ms;
  PatProg *prog = op->prog;
  PatFrame *frames;
  int sp = 0;
  pat_ensure_frames(op);
  frames = op->frames;
  op->match_end = NULL;
  ms->level = 0;
  ms->nundo = 0;
  frames[0].s = start;
  frames[0].cand = NULL;
  frames[0].limit = NULL;
  frames[0].pc = 0;
  frames[0].depth = 1;
  frames[0].undo = 0;
  frames[0].kind = PF_READY;
  for (;;) {
    PatFrame *f;
    const PatToken *t;
    uint32_t pc;
    const char *s;
    uint16_t depth;
execute_state:
    f = &frames[sp];
    pc = f->pc;
    s = f->s;
    depth = f->depth;
    if (depth > LJ_MAX_XLEVEL)
      pat_raise(op, LJ_ERR_STRPATX);
    op->work++;
    if (op->backtrack_seen) {
      if (op->memo_active) {
	if (op->work > PAT_MEMO_WORK_LIMIT)
	  pat_raise(op, LJ_ERR_STRPATX);
      } else if (prog->has_quant) {
	if (!op->memo_disabled && prog->memo_ok &&
	    op->work > PAT_MEMO_TRIGGER)
	  return 2;  /* restart with memoization */
	if (op->work > (prog->has_backref ? PAT_FAST_WORK_LIMIT :
			PAT_WORK_LIMIT))
	  pat_raise(op, LJ_ERR_STRPATX);
      }
    }
    if (op->memo_active && pat_memo_failed_all(op, pc, s, depth))
      goto state_failed;
    t = &prog->tok[pc];
    switch (t->op) {
    case PAT_END:
      op->match_end = s;
      return 1;
    case PAT_ERR:
      pat_raise(op, (int)t->x);
      goto state_failed;
    case PAT_CHAR:
    case PAT_ANY:
    case PAT_SET:
    case PAT_ESC: {
      if (t->q != 0) {
	uint8_t q = t->q;
	if (q == '?') {
	  int m = s < ms->src_end &&
		  pat_item_match(prog, t, uchar(*s));
	  if (m) {
	    if ((uint32_t)depth + 1 > LJ_MAX_XLEVEL)
	      pat_raise(op, LJ_ERR_STRPATX);
	    f->kind = PF_QOPT;
	    sp++;
	    frames[sp].pc = pc+1;
	    frames[sp].s = s+1;
	    frames[sp].depth = (uint16_t)(depth+1);
	    frames[sp].undo = (uint16_t)ms->nundo;
	    frames[sp].kind = PF_READY;
	    frames[sp].cand = frames[sp].limit = NULL;
	    goto execute_state;
	  } else {
	    f->kind = PF_WAIT;
	    sp++;
	    frames[sp].pc = pc+1;
	    frames[sp].s = s;
	    frames[sp].depth = depth;
	    frames[sp].undo = (uint16_t)ms->nundo;
	    frames[sp].kind = PF_READY;
	    frames[sp].cand = frames[sp].limit = NULL;
	    goto execute_state;
	  }
	} else {
	  uint32_t run = 0;
	  const char *maxpos, *minpos, *first;
	  uint32_t *rl = NULL;
	  if (op->memo_active)
	    rl = pat_get_runlen(op, pc);
	  if (rl) {
	    run = rl[(size_t)(s - ms->src_init)];
	  } else {
	    const char *qpos = s;
	    while (qpos < ms->src_end &&
		   pat_item_match(prog, t, uchar(*qpos))) {
	      qpos++;
	      run++;
	    }
	    op->work += run;
	  }
	  if (q == '+') {
	    if (run == 0)
	      goto state_failed;
	    minpos = s+1;
	    maxpos = s + run;
	  } else if (q == '*') {
	    minpos = s;
	    maxpos = s + run;
	  } else {  /* '-' */
	    minpos = s;
	    maxpos = s + run;
	  }
	  if ((uint32_t)depth + 1 > LJ_MAX_XLEVEL)
	    pat_raise(op, LJ_ERR_STRPATX);
	  if (q == '-') {
	    f->kind = PF_QLAZY;
	    f->limit = maxpos;
	    first = s;
	    if (!pat_quant_pick(op, pc, first, f->limit, 0, &f->cand))
	      goto state_failed;
	  } else {
	    f->kind = PF_QGREEDY;
	    f->limit = minpos;
	    if (!pat_quant_pick(op, pc, maxpos, f->limit, 1, &f->cand))
	      goto state_failed;
	  }
	  sp++;
	  frames[sp].pc = pc+1;
	  frames[sp].s = f->cand;
	  frames[sp].depth = (uint16_t)(depth+1);
	  frames[sp].undo = (uint16_t)ms->nundo;
	  frames[sp].kind = PF_READY;
	  frames[sp].cand = frames[sp].limit = NULL;
	  goto execute_state;
	}
      } else {
	int m = s < ms->src_end &&
		pat_item_match(prog, t, uchar(*s));
	if (!m)
	  goto state_failed;
	f->kind = PF_WAIT;
	sp++;
	frames[sp].pc = pc+1;
	frames[sp].s = s+1;
	frames[sp].depth = depth;
	frames[sp].undo = (uint16_t)ms->nundo;
	frames[sp].kind = PF_READY;
	frames[sp].cand = frames[sp].limit = NULL;
	goto execute_state;
      }
    }
    case PAT_OPEN: {
      int slot;
      PatUndo *u;
      if (ms->level >= LUA_MAXCAPTURES)
	pat_raise(op, LJ_ERR_STRCAPN);
      if (ms->nundo >= (int)(sizeof(ms->undo)/sizeof(ms->undo[0])))
	pat_raise(op, LJ_ERR_STRPATX);
      slot = ms->level;
      u = &ms->undo[ms->nundo++];
      u->init = NULL;
      u->len = CAP_UNFINISHED;  /* slot is inactive; never read below level */
      u->slot = (uint16_t)slot;
      u->oldlevel = (uint16_t)slot;
      ms->capture[slot].init = s;
      ms->capture[slot].len = t->a ? CAP_POSITION : CAP_UNFINISHED;
      ms->level = slot+1;
      if ((uint32_t)depth + 1 > LJ_MAX_XLEVEL)
	pat_raise(op, LJ_ERR_STRPATX);
      f->kind = PF_WAIT;
      sp++;
      frames[sp].pc = pc+1;
      frames[sp].s = s;
      frames[sp].depth = (uint16_t)(depth+1);
      frames[sp].undo = (uint16_t)ms->nundo;
      frames[sp].kind = PF_READY;
      frames[sp].cand = frames[sp].limit = NULL;
      goto execute_state;
    }
    case PAT_CLOSE: {
      int l, i;
      PatUndo *u;
      for (i = ms->level-1; i >= 0; i--)
	if (ms->capture[i].len == CAP_UNFINISHED) break;
      if (i < 0) pat_raise(op, LJ_ERR_STRPATC);
      if (ms->nundo >= (int)(sizeof(ms->undo)/sizeof(ms->undo[0])))
	pat_raise(op, LJ_ERR_STRPATX);
      l = i;
      u = &ms->undo[ms->nundo++];
      u->init = ms->capture[l].init;
      u->len = ms->capture[l].len;
      u->slot = (uint16_t)l;
      u->oldlevel = (uint16_t)ms->level;
      ms->capture[l].len = s - ms->capture[l].init;
      if ((uint32_t)depth + 1 > LJ_MAX_XLEVEL)
	pat_raise(op, LJ_ERR_STRPATX);
      f->kind = PF_WAIT;
      sp++;
      frames[sp].pc = pc+1;
      frames[sp].s = s;
      frames[sp].depth = (uint16_t)(depth+1);
      frames[sp].undo = (uint16_t)ms->nundo;
      frames[sp].kind = PF_READY;
      frames[sp].cand = frames[sp].limit = NULL;
      goto execute_state;
    }
    case PAT_BACKREF: {
      int l = (int)t->a - '1';
      size_t len;
      if (l < 0 || l >= ms->level ||
	  ms->capture[l].len == CAP_UNFINISHED)
	pat_raise(op, LJ_ERR_STRCAPI);
      len = (size_t)ms->capture[l].len;
      if ((size_t)(ms->src_end - s) < len || len > (size_t)(ms->src_end - s))
	goto state_failed;
      if (len > 0) {
	op->brwork += len;
	if (op->brwork > PAT_BACKREF_WORK_LIMIT)
	  pat_raise(op, LJ_ERR_STRPATX);
	if (memcmp(ms->capture[l].init, s, len) != 0)
	  goto state_failed;
      }
      f->kind = PF_WAIT;
      sp++;
      frames[sp].pc = pc+1;
      frames[sp].s = s + len;
      frames[sp].depth = depth;
      frames[sp].undo = (uint16_t)ms->nundo;
      frames[sp].kind = PF_READY;
      frames[sp].cand = frames[sp].limit = NULL;
      goto execute_state;
    }
    case PAT_BALANCE: {
      int a = t->a, b = t->b;
      const char *qpos;
      int cont = 1;
      if ((s < ms->src_end ? uchar(*s) : 0) != a)
	goto state_failed;
      qpos = s + 1;
      while (qpos < ms->src_end) {
	int c = uchar(*qpos);
	op->work++;
	if (c == b) {
	  if (--cont == 0) {
	    f->kind = PF_WAIT;
	    sp++;
	    frames[sp].pc = pc+1;
	    frames[sp].s = qpos + 1;
	    frames[sp].depth = depth;
	    frames[sp].undo = (uint16_t)ms->nundo;
	    frames[sp].kind = PF_READY;
	    frames[sp].cand = frames[sp].limit = NULL;
	    goto execute_state;
	  }
	} else if (c == a) {
	  cont++;
	}
	qpos++;
      }
      goto state_failed;
    }
    case PAT_FRONTIER: {
      const uint8_t *bits = prog->sets + (size_t)t->x*32;
      int prev = (s == ms->src_init) ? 0 : uchar(s[-1]);
      int cur = (s < ms->src_end) ? uchar(*s) : 0;
      if (pat_get_bit(bits, prev) || !pat_get_bit(bits, cur))
	goto state_failed;
      f->kind = PF_WAIT;
      sp++;
      frames[sp].pc = pc+1;
      frames[sp].s = s;
      frames[sp].depth = depth;
      frames[sp].undo = (uint16_t)ms->nundo;
      frames[sp].kind = PF_READY;
      frames[sp].cand = frames[sp].limit = NULL;
      goto execute_state;
    }
    case PAT_DOLLAR: {
      if (s != ms->src_end)
	goto state_failed;
      f->kind = PF_WAIT;
      sp++;
      frames[sp].pc = pc+1;
      frames[sp].s = s;
      frames[sp].depth = depth;
      frames[sp].undo = (uint16_t)ms->nundo;
      frames[sp].kind = PF_READY;
      frames[sp].cand = frames[sp].limit = NULL;
      goto execute_state;
    }
    default:
      goto state_failed;
    }

state_failed:
    f = &frames[sp];
    pat_restore_undo(ms, f->undo);
    if (op->memo_active)
      pat_memo_mark_all(op, f->pc, f->s, f->depth);
    op->backtrack_seen = 1;
    sp--;
    if (sp < 0)
      return 0;
    f = &frames[sp];
    if (f->kind == PF_WAIT) {
      goto state_failed;
    } else if (f->kind == PF_QOPT) {
      pat_restore_undo(ms, f->undo);
      f->kind = PF_WAIT;
      sp++;
      frames[sp].pc = f->pc+1;
      frames[sp].s = f->s;
      frames[sp].depth = f->depth;
      frames[sp].undo = (uint16_t)ms->nundo;
      frames[sp].kind = PF_READY;
      frames[sp].cand = frames[sp].limit = NULL;
      goto execute_state;
    } else {
      int descending = (f->kind == PF_QGREEDY);
      const char *nextcand;
      int found = 0;
      pat_restore_undo(ms, f->undo);
      if (descending) {
	if (f->cand > ms->src_init)
	  found = pat_quant_pick(op, f->pc, f->cand-1, f->limit, 1,
				 &nextcand);
      } else {
	if (f->cand < ms->src_end)
	  found = pat_quant_pick(op, f->pc, f->cand+1, f->limit, 0,
				 &nextcand);
      }
      if (found) {
	f->cand = nextcand;
	sp++;
	frames[sp].pc = f->pc+1;
	frames[sp].s = nextcand;
	frames[sp].depth = (uint16_t)(f->depth+1);
	frames[sp].undo = (uint16_t)ms->nundo;
	frames[sp].kind = PF_READY;
	frames[sp].cand = frames[sp].limit = NULL;
	goto execute_state;
      }
      goto state_failed;
    }
  }
}

static const char *pat_fast_backtrack(PatOp *op)
{
  PatProg *prog = op->prog;
  uint64_t work;
  uint32_t scan, bt;
  if (prog->has_backref) {
    /* Charge ordinary scan/backtracking work separately from the actual
    ** backref byte comparisons (op->brwork). This avoids false "too complex"
    ** errors for legal patterns that never reach %1 on long scans, while
    ** still bounding exponential backtracking before a backref.
    */
    op->work++;
    if (op->work > PAT_FAST_WORK_LIMIT)
      pat_raise(op, LJ_ERR_STRPATX);
    return NULL;
  }
  op->work = (op->work + 1 + PAT_BT_INC) | PAT_WORK_FLAG;
  work = op->work;
  scan = (uint32_t)work;
  bt = (uint32_t)((work >> 32) & 0x7fffffffu);
  if (prog->memo_ok) {
    if (!op->memo_disabled &&
	(scan > PAT_MEMO_TRIGGER || bt > PAT_BT_TRIGGER))
      return PAT_ABORT;
  } else if (prog->has_quant &&
	     (scan > PAT_WORK_LIMIT || bt > PAT_BT_TRIGGER)) {
    pat_raise(op, LJ_ERR_STRPATX);
  }
  return NULL;
}

/* Fast recursive matcher for the common case. It mirrors the original
** matcher's call structure exactly (including depth and error behaviour)
** and aborts to the memoized iterative engine if backtracking exceeds the
** work threshold.
*/
static const char *pat_fast_match(PatOp *op, const char *s,
				  uint32_t pc, uint16_t depth)
{
  PatProg *prog = op->prog;
  MatchState *ms = &op->ms;
  if (depth > LJ_MAX_XLEVEL)
    pat_raise(op, LJ_ERR_STRPATX);
  for (;;) {
    const PatToken *t;
    t = &prog->tok[pc];
    switch (t->op) {
    case PAT_END:
      return s;
    case PAT_ERR:
      pat_raise(op, (int)t->x);
      return NULL;
    case PAT_CHAR:
    case PAT_ANY:
    case PAT_SET:
    case PAT_ESC: {
      uint8_t q = t->q;
      if (q == 0) {
	if (s < ms->src_end && pat_item_match(prog, t, uchar(*s))) {
	  s++; pc++;
	  if (prog->tok[pc].op == PAT_END) return s;
	  continue;
	}
	return NULL;
      }
      {
	int last = (prog->tok[pc+1].op == PAT_END);
	if (q == '?') {
	  if (s < ms->src_end && pat_item_match(prog, t, uchar(*s))) {
	    const char *res;
	    if ((uint32_t)depth + 1 > LJ_MAX_XLEVEL)
	      pat_raise(op, LJ_ERR_STRPATX);
	    if (last) return s+1;
	    res = pat_fast_match(op, s+1, pc+1, (uint16_t)(depth+1));
	    if (res) return res;
	    res = pat_fast_backtrack(op);
	    if (res) return res;
	  }
	  if (last) return s;
	  pc++;
	  continue;
	}
	if (q == '+') {
	  const char *end, *cand;
	  if (!(s < ms->src_end && pat_item_match(prog, t, uchar(*s))))
	    return NULL;
	  end = s+1;
	  while (end < ms->src_end && pat_item_match(prog, t, uchar(*end)))
	    end++;
	  op->work += (uint64_t)(end - (s+1));
	  if ((uint32_t)depth + 1 > LJ_MAX_XLEVEL)
	    pat_raise(op, LJ_ERR_STRPATX);
	  if (last) return end;
	  cand = end;
	  for (;;) {
	    const char *res = pat_fast_match(op, cand, pc+1, (uint16_t)(depth+1));
	    if (res) return res;
	    if (cand == s+1) break;
	    cand--;
	    res = pat_fast_backtrack(op);
	    if (res) return res;
	  }
	  return NULL;
	}
	if (q == '*') {
	  const char *end = s, *cand;
	  while (end < ms->src_end && pat_item_match(prog, t, uchar(*end)))
	    end++;
	  op->work += (uint64_t)(end - s);
	  if ((uint32_t)depth + 1 > LJ_MAX_XLEVEL)
	    pat_raise(op, LJ_ERR_STRPATX);
	  if (last) return end;
	  cand = end;
	  for (;;) {
	    const char *res = pat_fast_match(op, cand, pc+1, (uint16_t)(depth+1));
	    if (res) return res;
	    if (cand == s) break;
	    cand--;
	    res = pat_fast_backtrack(op);
	    if (res) return res;
	  }
	  return NULL;
	}
	/* q == '-' */
	{
	  const char *cand = s;
	  for (;;) {
	    const char *res;
	    if ((uint32_t)depth + 1 > LJ_MAX_XLEVEL)
	      pat_raise(op, LJ_ERR_STRPATX);
	    if (last) return s;
	    res = pat_fast_match(op, cand, pc+1, (uint16_t)(depth+1));
	    if (res) return res;
	    if (cand < ms->src_end && pat_item_match(prog, t, uchar(*cand))) {
	      cand++;
	      res = pat_fast_backtrack(op);
	      if (res) return res;
	      continue;
	    }
	    return NULL;
	  }
	}
      }
    }
    case PAT_OPEN: {
      int level;
      const char *res;
      if (ms->level >= LUA_MAXCAPTURES)
	pat_raise(op, LJ_ERR_STRCAPN);
      level = ms->level;
      ms->capture[level].init = s;
      ms->capture[level].len = t->a ? CAP_POSITION : CAP_UNFINISHED;
      ms->level = level+1;
      res = pat_fast_match(op, s, pc+1, (uint16_t)(depth+1));
      if (res == PAT_ABORT) return res;
      if (!res) ms->level = level;
      return res;
    }
    case PAT_CLOSE: {
      int l, i;
      const char *res;
      for (i = ms->level-1; i >= 0; i--)
	if (ms->capture[i].len == CAP_UNFINISHED) break;
      if (i < 0) pat_raise(op, LJ_ERR_STRPATC);
      l = i;
      ms->capture[l].len = s - ms->capture[l].init;
      res = pat_fast_match(op, s, pc+1, (uint16_t)(depth+1));
      if (res == PAT_ABORT) return res;
      if (!res) ms->capture[l].len = CAP_UNFINISHED;
      return res;
    }
    case PAT_BACKREF: {
      int l = (int)t->a - '1';
      size_t len;
      if (l < 0 || l >= ms->level ||
	  ms->capture[l].len == CAP_UNFINISHED)
	pat_raise(op, LJ_ERR_STRCAPI);
      len = (size_t)ms->capture[l].len;
      if ((size_t)(ms->src_end - s) < len)
	return NULL;
      if (len > 0) {
	op->brwork += len;
	if (op->brwork > PAT_BACKREF_WORK_LIMIT)
	  pat_raise(op, LJ_ERR_STRPATX);
	if (memcmp(ms->capture[l].init, s, len) != 0)
	  return NULL;
      }
      s += len; pc++;
      if (prog->tok[pc].op == PAT_END) return s;
      continue;
    }
    case PAT_BALANCE: {
      int a = t->a, b = t->b;
      const char *qpos;
      int cont = 1;
      if ((s < ms->src_end ? uchar(*s) : 0) != a)
	return NULL;
      qpos = s + 1;
      while (qpos < ms->src_end) {
	int c = uchar(*qpos);
	if (c == b) {
	  if (--cont == 0) {
	    s = qpos + 1; pc++;
	    if (prog->tok[pc].op == PAT_END) return s;
	    goto fast_advance;
	  }
	} else if (c == a) {
	  cont++;
	}
	qpos++;
      }
      return NULL;
    }
    case PAT_FRONTIER: {
      const uint8_t *bits = prog->sets + (size_t)t->x*32;
      int prev = (s == ms->src_init) ? 0 : uchar(s[-1]);
      int cur = (s < ms->src_end) ? uchar(*s) : 0;
      if (pat_get_bit(bits, prev) || !pat_get_bit(bits, cur))
	return NULL;
      pc++;
      if (prog->tok[pc].op == PAT_END) return s;
      continue;
    }
    case PAT_DOLLAR:
      if (s != ms->src_end)
	return NULL;
      pc++;
      if (prog->tok[pc].op == PAT_END) return s;
      continue;
    default:
      return NULL;
    }
  fast_advance:
    ;
  }
}

/* Run one match, transparently restarting with memoization if requested. */
static int pat_match_run(PatOp *op, const char *start)
{
  for (;;) {
    if (!op->memo_active && !op->force_iter) {
      const char *res;
      op->work = 0;
      op->ms.level = 0;
      res = pat_fast_match(op, start, 0, 1);
      if (res == NULL) return 0;
      if (res != PAT_ABORT) {
	op->match_end = res;
	return 1;
      }
      if (pat_enable_memo(op)) continue;
      op->force_iter = 1;
      continue;
    }
    {
      int r;
      op->work = 0;
      op->backtrack_seen = 0;
      r = pat_match_iter(op, start);
      if (r == 2) {
	op->carried += pat_raw_work(op);
	if (!pat_enable_memo(op)) op->force_iter = 1;
	op->work = 0;
	op->backtrack_seen = 0;
	r = pat_match_iter(op, start);
      }
      return r;
    }
  }
}

/* Search a pattern over [sstr, src_end]. Returns 1 on match, 0 if not found. */
static int pat_search(PatOp *op, const char *sstr, int anchor,
		      const char **mstart, const char **mend)
{
  const char *src_end = op->ms.src_end;
  for (;;) {
    if (!op->memo_active && !op->force_iter) {
      const char *cur = sstr;
      int restart = 0;
      op->ms.level = 0;
      do {
	const char *res;
	op->work = 0;
	res = pat_fast_match(op, cur, 0, 1);
	if (res == PAT_ABORT) {
	  op->carried += pat_raw_work(op);
	  op->work = 0;
	  restart = 1;
	  break;
	}
	if (res != NULL) {
	  *mstart = cur;
	  *mend = res;
	  return 1;
	}
	op->carried += pat_raw_work(op);
	op->work = 0;
	op->ms.level = 0;
      } while (cur++ < src_end && !anchor);
      if (!restart) return 0;
      if (pat_enable_memo(op)) continue;
      op->force_iter = 1;
      continue;
    }
    {
      const char *cur = sstr;
      do {
	int r;
	op->work = 0;
	op->backtrack_seen = 0;
	r = pat_match_iter(op, cur);
	if (r == 2) {
	  op->carried += pat_raw_work(op);
	  if (!pat_enable_memo(op)) op->force_iter = 1;
	  op->work = 0;
	  op->backtrack_seen = 0;
	  r = pat_match_iter(op, cur);
	}
	if (r == 1) {
	  *mstart = cur;
	  *mend = op->match_end;
	  return 1;
	}
	op->carried += pat_raw_work(op);
	op->work = 0;
      } while (cur++ < src_end && !anchor);
      return 0;
    }
  }
}

/* ------------------------------------------------------------------------ */

static void push_onecapture(MatchState *ms, int i, const char *s, const char *e)
{
  if (i >= ms->level) {
    if (i == 0)  /* ms->level == 0, too */
      lua_pushlstring(ms->L, s, (size_t)(e - s));  /* add whole match */
    else
      lj_err_caller(ms->L, LJ_ERR_STRCAPI);
  } else {
    ptrdiff_t l = ms->capture[i].len;
    if (l == CAP_UNFINISHED) lj_err_caller(ms->L, LJ_ERR_STRCAPU);
    if (l == CAP_POSITION)
      lua_pushinteger(ms->L, ms->capture[i].init - ms->src_init + 1);
    else
      lua_pushlstring(ms->L, ms->capture[i].init, (size_t)l);
  }
}

static int push_captures(MatchState *ms, const char *s, const char *e)
{
  int i;
  int nlevels = (ms->level == 0 && s) ? 1 : ms->level;
  luaL_checkstack(ms->L, nlevels, "too many captures");
  for (i = 0; i < nlevels; i++)
    push_onecapture(ms, i, s, e);
  return nlevels;  /* number of strings pushed */
}

static int str_find_aux(lua_State *L, int find)
{
  GCstr *s = lj_lib_checkstr(L, 1);
  GCstr *p = lj_lib_checkstr(L, 2);
  int32_t start = lj_lib_optint(L, 3, 1);
  MSize st;
  if (start < 0) start += (int32_t)s->len; else start--;
  if (start < 0) start = 0;
  st = (MSize)start;
  if (st > s->len) {
#if LJ_52
    setnilV(L->top-1);
    return 1;
#else
    st = s->len;
#endif
  }
  if (find && ((L->base+3 < L->top && tvistruecond(L->base+3)) ||
	       !lj_str_haspattern(p))) {  /* Search for fixed string. */
    const char *q = lj_str_find(strdata(s)+st, strdata(p), s->len-st, p->len);
    if (q) {
      setintV(L->top-2, (int32_t)(q-strdata(s)) + 1);
      setintV(L->top-1, (int32_t)(q-strdata(s)) + (int32_t)p->len);
      return 2;
    }
  } else if (!find && !lj_str_haspattern(p) &&
	     memchr(strdata(p), ')', p->len) == NULL) {
    /* Literal pattern for string.match(): same result as a fixed-string
    ** search of the effective (NUL-terminated) pattern prefix. */
    const char *pstr = strdata(p);
    size_t elen = pat_efflen(pstr, p->len);
    const char *q = lj_str_find(strdata(s)+st, pstr, s->len-st, elen);
    if (q) {
      lua_pushlstring(L, q, elen);
      return 1;
    }
    setnilV(L->top-1);
    return 1;
  } else {  /* Search for pattern. */
    PatOp op;
    PatProgBuf pbuf;
    PatProg *prog;
    const char *pstr = strdata(p);
    const char *sstr = strdata(s) + st;
    const char *mstart = NULL, *mend = NULL;
    size_t plen, plenraw;
    uint32_t ph;
    int anchor = 0;
    int found;
    int skip_search = 0;
    if (*pstr == '^') { pstr++; anchor = 1; }
    plenraw = (size_t)p->len - (size_t)(pstr - strdata(p));
    ph = p->hash ^ (uint32_t)anchor;
    {
      PatCacheEntry *ce = pat_cache_find(pstr, plenraw, ph);
      if (ce) {
	prog = &ce->prog;
	pbuf.owned = 0;
      } else {
	prog = pat_cache_compile(pstr, plenraw, ph);
	if (!prog) {
	  plen = pat_efflen(pstr, plenraw);
	  if (!pat_build_local(L, pstr, plen, &pbuf))
	    lj_err_mem(L);
	  prog = &pbuf.p;
	} else {
	  pbuf.owned = 0;
	}
      }
    }
    pat_init_op(&op, L, prog, prog == &pbuf.p ? &pbuf : NULL,
		strdata(s), strdata(s) + s->len);
    found = 0;
    if (prog->has_backref &&
	pat_must_absent(prog, sstr, strdata(s) + s->len))
      skip_search = 1;
    if (!skip_search && !op.memo_active && !op.force_iter) {
      const char *cur = sstr;
      const char *src_end = strdata(s) + s->len;
      int restart = 0;
      op.ms.level = 0;
      do {
	const char *res = pat_fast_match(&op, cur, 0, 1);
	if (res == PAT_ABORT) { restart = 1; break; }
	if (res != NULL) {
	  mstart = cur; mend = res; found = 1;
	  break;
	}
	op.work = 0;
	op.ms.level = 0;
      } while (cur++ < src_end && !anchor);
      if (restart) {
	if (pat_must_absent(prog, sstr, src_end)) {
	  skip_search = 1;
	} else if (!pat_enable_memo(&op)) {
	  op.force_iter = 1;
	}
      }
    }
    if (!found && !skip_search && (op.memo_active || op.force_iter))
      found = pat_search(&op, sstr, anchor, &mstart, &mend);
    if (found) {
      if (op.memo_active || op.frames || pbuf.owned)
	pat_release_all(&op, 1);
      if (find) {
	setintV(L->top++, (int32_t)(mstart - (strdata(s)-1)));
	setintV(L->top++, (int32_t)(mend - strdata(s)));
	return push_captures(&op.ms, NULL, NULL) + 2;
      } else {
	return push_captures(&op.ms, mstart, mend);
      }
    }
    if (op.memo_active || op.frames || pbuf.owned)
      pat_release_all(&op, 1);
  }
  setnilV(L->top-1);  /* Not found. */
  return 1;
}

LJLIB_CF(string_find)		LJLIB_REC(.)
{
  return str_find_aux(L, 1);
}

LJLIB_CF(string_match)
{
  return str_find_aux(L, 0);
}

LJLIB_NOREG LJLIB_CF(string_gmatch_aux)
{
  GCstr *patstr = strV(lj_lib_upvalue(L, 2));
  const char *p = strdata(patstr);
  GCstr *str = strV(lj_lib_upvalue(L, 1));
  const char *s = strdata(str);
  TValue *tvpos = lj_lib_upvalue(L, 3);
  const char *src = s + tvpos->u32.lo;
  const char *mstart = NULL, *mend = NULL;
  PatOp op;
  PatProgBuf pbuf;
  PatProg *prog;
  int skip_search = 0;
  uint32_t ph = patstr->hash ^ (uint32_t)patstr->len;
  size_t plen;
  int found = 0;
  if (*p == '\0') {
    uint32_t pos = tvpos->u32.lo;
    if (pos <= (uint32_t)str->len) {
      tvpos->u32.lo = pos + 1;
      lua_pushlstring(L, "", 0);
      return 1;
    }
    return 0;
  }
  {
    PatCacheEntry *ce = pat_cache_find(p, patstr->len, ph);
    if (ce) {
      prog = &ce->prog;
      pbuf.owned = 0;
    } else {
      prog = pat_cache_compile(p, patstr->len, ph);
      if (!prog) {
	plen = pat_efflen(p, patstr->len);
	if (!pat_build_local(L, p, plen, &pbuf))
	  lj_err_mem(L);
	prog = &pbuf.p;
      } else {
	pbuf.owned = 0;
      }
    }
  }
  pat_init_op(&op, L, prog, prog == &pbuf.p ? &pbuf : NULL,
	      s, s + str->len);
  if (prog->has_backref &&
      pat_must_absent(prog, src, s + str->len))
    skip_search = 1;
  if (src <= s + str->len && !skip_search) {
    if (!op.memo_active && !op.force_iter) {
      const char *cur = src;
      const char *src_end = s + str->len;
      int restart = 0;
      op.ms.level = 0;
      do {
	const char *res = pat_fast_match(&op, cur, 0, 1);
	if (res == PAT_ABORT) {
	  op.carried += pat_raw_work(&op);
	  op.work = 0;
	  restart = 1;
	  break;
	}
	if (res != NULL) {
	  mstart = cur; mend = res; found = 1;
	  break;
	}
	op.carried += pat_raw_work(&op);
	op.work = 0;
	op.ms.level = 0;
      } while (cur++ < src_end);
      if (restart) {
	if (pat_must_absent(prog, src, src_end)) {
	  skip_search = 1;
	} else if (!pat_enable_memo(&op)) {
	  op.force_iter = 1;
	}
      }
    }
    if (!found && !skip_search && (op.memo_active || op.force_iter)) {
      found = pat_search(&op, src, 0, &mstart, &mend);
    }
  }
  pat_charge_gmatch(&op, tvpos);
  if (found) {
    int32_t pos = (int32_t)(mend - s);
    if (mend == mstart) pos++;  /* Ensure progress for empty match. */
    tvpos->u32.lo = (uint32_t)pos;
    if (op.memo_active || op.frames || (op.pbuf && op.pbuf->owned))
      pat_release_all(&op, 1);
    return push_captures(&op.ms, mstart, mend);
  }
  if (op.memo_active || op.frames || (op.pbuf && op.pbuf->owned))
    pat_release_all(&op, 1);
  return 0;  /* not found */
}

LJLIB_CF(string_gmatch)
{
  lj_lib_checkstr(L, 1);
  lj_lib_checkstr(L, 2);
  L->top = L->base+3;
  (L->top-1)->u64 = 0;
  lj_lib_pushcc(L, lj_cf_string_gmatch_aux, FF_string_gmatch_aux, 3);
  return 1;
}

static void add_s(MatchState *ms, luaL_Buffer *b, const char *s, const char *e)
{
  size_t l, i;
  const char *news = lua_tolstring(ms->L, 3, &l);
  for (i = 0; i < l; i++) {
    if (news[i] != L_ESC) {
      luaL_addchar(b, news[i]);
    } else {
      i++;  /* skip ESC */
      if (!lj_char_isdigit(uchar(news[i]))) {
	luaL_addchar(b, news[i]);
      } else if (news[i] == '0') {
	luaL_addlstring(b, s, (size_t)(e - s));
      } else {
	push_onecapture(ms, news[i] - '1', s, e);
	luaL_addvalue(b);  /* add capture to accumulated result */
      }
    }
  }
}

static void add_value(MatchState *ms, luaL_Buffer *b,
		      const char *s, const char *e)
{
  lua_State *L = ms->L;
  switch (lua_type(L, 3)) {
    case LUA_TNUMBER:
    case LUA_TSTRING: {
      add_s(ms, b, s, e);
      return;
    }
    case LUA_TFUNCTION: {
      int n;
      lua_pushvalue(L, 3);
      n = push_captures(ms, s, e);
      lua_call(L, n, 1);
      break;
    }
    case LUA_TTABLE: {
      push_onecapture(ms, 0, s, e);
      lua_gettable(L, 3);
      break;
    }
  }
  if (!lua_toboolean(L, -1)) {  /* nil or false? */
    lua_pop(L, 1);
    lua_pushlstring(L, s, (size_t)(e - s));  /* keep original text */
  } else if (!lua_isstring(L, -1)) {
    lj_err_callerv(L, LJ_ERR_STRGSRV, luaL_typename(L, -1));
  }
  luaL_addvalue(b);  /* add result to accumulator */
}

LJLIB_CF(string_gsub)
{
  size_t srcl, plenraw;
  const char *src = luaL_checklstring(L, 1, &srcl);
  const char *src_end = src + srcl;
  const char *p = luaL_checklstring(L, 2, &plenraw);
  int  tr = lua_type(L, 3);
  int max_s = luaL_optint(L, 4, (int)(srcl+1));
  int anchor = (*p == '^') ? (p++, plenraw--, 1) : 0;
  int n = 0;
  luaL_Buffer b;
  PatOp op;
  PatProgBuf pbuf;
  size_t plen;
  int inline_prog = 0;
  int prog_started = 0;
  int no_future = 0;
  const char *pending = src;
  if (!(tr == LUA_TNUMBER || tr == LUA_TSTRING ||
	tr == LUA_TFUNCTION || tr == LUA_TTABLE))
    lj_err_arg(L, 3, LJ_ERR_NOSFT);
  memset(&op, 0, sizeof(op));
  luaL_buffinit(L, &b);
  plen = pat_efflen(p, plenraw);
  {
    size_t nb = 0, j;
    for (j = 0; j < plen; j++) if (p[j] == '[') nb++;
    if (plen < PAT_TOKMAX && nb <= PAT_SETMAX) {
      if (!pat_build_local(L, p, plen, &pbuf))
	lj_err_mem(L);
      pat_init_op(&op, L, &pbuf.p, &pbuf, src, src_end);
      inline_prog = 1;
      prog_started = 1;
    }
  }
  while (n < max_s) {
    const char *e = NULL;
    int r;
    if (!prog_started) {
      if (!pat_build_local(L, p, plen, &pbuf)) {
	pat_release_all(&op, 1);
	lj_err_mem(L);
      }
      pat_init_op(&op, L, &pbuf.p, &pbuf, src, src_end);
      prog_started = 1;
      if (op.prog->has_backref &&
	  pat_must_absent(op.prog, src, src_end))
	no_future = 1;
    } else if (!inline_prog) {
      /* Rebuild the heap program for this attempt; memo state is kept. */
      if (!pat_build_local(L, p, plen, &pbuf)) {
	pat_release_all(&op, 1);
	lj_err_mem(L);
      }
      op.prog = &pbuf.p;
    }
    if (no_future) break;
    op.work = 0;
    op.brwork = 0;
    op.carried = 0;
    op.backtrack_seen = 0;
    if (!op.memo_active && !op.force_iter) {
      const char *fr;
      op.ms.level = 0;
      fr = pat_fast_match(&op, src, 0, 1);
      if (fr == NULL) {
	r = 0;
      } else if (fr != PAT_ABORT) {
	op.match_end = fr;
	r = 1;
      } else {
	if (pat_must_absent(op.prog, src, src_end)) {
	  r = 0;
	  no_future = 1;
	} else {
	  op.carried += pat_raw_work(&op);
	  if (!pat_enable_memo(&op)) op.force_iter = 1;
	  r = pat_match_run(&op, src);
	}
      }
    } else {
      r = pat_match_run(&op, src);
    }
    if (r == 1) e = op.match_end;
    if (op.frames) pat_release_frames_heap(&op);
    pat_charge_gsub(&op);
    if (e) {
      n++;
      /* Drop all manual heap state before add_value/callbacks may raise or
      ** reenter the pattern engine. Memoization can be re-enabled if a later
      ** attempt needs it; do not permanently disable it here. */
      pat_release_all(&op, 1);
      if (src > pending)
	luaL_addlstring(&b, pending, (size_t)(src - pending));
      pending = src;
      add_value(&op.ms, &b, src, e);
    } else {
      if (!inline_prog) {
	pat_free_buf(L, &pbuf);
      }
    }
    if (no_future) break;
    if (e && e > src) {  /* non empty match? */
      src = e;  /* skip it */
      pending = src;
    } else if (src < src_end) {
      if (e) {  /* empty match: keep the matched source character */
	luaL_addchar(&b, *src++);
	pending = src;
      } else {
	src++;  /* defer unmatched source characters until a match/end */
      }
    } else {
      break;
    }
    if (anchor)
      break;
  }
  /* Release any residual pattern heap state before buffer/output operations
  ** which may raise or reenter. */
  pat_release_all(&op, 1);
  if (src > pending)
    luaL_addlstring(&b, pending, (size_t)(src - pending));
  luaL_addlstring(&b, src, (size_t)(src_end - src));
  luaL_pushresult(&b);
  lua_pushinteger(L, n);  /* number of substitutions */
  return 2;
}
/* ------------------------------------------------------------------------ */

LJLIB_CF(string_format)		LJLIB_REC(.)
{
  int retry = 0;
  SBuf *sb;
  do {
    sb = lj_buf_tmp_(L);
    retry = lj_strfmt_putarg(L, sb, 1, -retry);
  } while (retry > 0);
  setstrV(L, L->top-1, lj_buf_str(L, sb));
  lj_gc_check(L);
  return 1;
}

/* ------------------------------------------------------------------------ */

#include "lj_libdef.h"

LUALIB_API int luaopen_string(lua_State *L)
{
  GCtab *mt;
  global_State *g;
  LJ_LIB_REG(L, LUA_STRLIBNAME, string);
  mt = lj_tab_new(L, 0, 1);
  /* NOBARRIER: basemt is a GC root. */
  g = G(L);
  setgcref(basemt_it(g, LJ_TSTR), obj2gco(mt));
  settabV(L, lj_tab_setstr(L, mt, mmname_str(g, MM_index)), tabV(L->top-1));
  mt->nomm = (uint8_t)(~(1u<<MM_index));
#if LJ_HASBUFFER
  lj_lib_prereg(L, LUA_STRLIBNAME ".buffer", luaopen_string_buffer, tabV(L->top-1));
#endif
  return 1;
}

