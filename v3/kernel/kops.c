/*
** LuaJIT v3 selfhost seed M0a/M0b -- raw numeric/string/table operations.
**
** Semantics intentionally cover the documented seed subset only:
**  - IEEE-754 double arithmetic + - * / (no pow, no bitwise ops),
**  - floor modulo for finite integer-valued operands in +/-2^53,
**  - numeric-only ordered comparisons, raw equality for all value kinds,
**  - byte-string length/concat, dense-array/string-key table length.
** Unsupported operand kinds or operations fail deterministically via k_panic.
*/
#include "kinternal.h"

#include <string.h>

static double num_arg(KState *ks, KVal v)
{
  if (v.tag != K_TAG_NUM)
    k_panic(ks, "numeric operand required");
  return v.u.num;
}

KVal k_num_bits(uint64_t bits)
{
  double d;
  KVal v;
  memcpy(&d, &bits, sizeof(d));
  v.tag = K_TAG_NUM;
  v.u.num = d;
  return v;
}

KVal k_add(KState *ks, KVal a, KVal b)
{
  return k_num(num_arg(ks, a) + num_arg(ks, b));
}

KVal k_sub(KState *ks, KVal a, KVal b)
{
  return k_num(num_arg(ks, a) - num_arg(ks, b));
}

KVal k_mul(KState *ks, KVal a, KVal b)
{
  return k_num(num_arg(ks, a) * num_arg(ks, b));
}

KVal k_div(KState *ks, KVal a, KVal b)
{
  return k_num(num_arg(ks, a) / num_arg(ks, b));
}

static int to_int64_exact(double d, long long *out)
{
  long long i;
  /* NaN fails the ordered range check; infinities and >2^53 are rejected. */
  if (!(d >= -9007199254740992.0 && d <= 9007199254740992.0))
    return 0;
  i = (long long)d;
  if ((double)i != d) return 0;
  *out = i;
  return 1;
}

KVal k_mod(KState *ks, KVal a, KVal b)
{
  double da = num_arg(ks, a);
  double db = num_arg(ks, b);
  long long ia = 0, ib = 0, r = 0;
  if (!to_int64_exact(da, &ia) || !to_int64_exact(db, &ib))
    k_panic(ks, "modulo requires finite integer operands");
  if (ib == 0)
    k_panic(ks, "modulo by zero");
  r = ia % ib;
  if (r != 0 && ((r < 0) != (ib < 0)))
    r += ib;
  return k_num((double)r);
}

KVal k_unm(KState *ks, KVal a)
{
  return k_num(-num_arg(ks, a));
}

KVal k_not(KState *ks, KVal a)
{
  (void)ks;
  return k_bool(!k_truthy(a));
}

KVal k_len(KState *ks, KVal a)
{
  if (a.tag == K_TAG_STR) {
    size_t len = a.u.str->len;
    if ((uint64_t)len > 9007199254740992ull)
      k_panic(ks, "string too long for number");
    return k_num((double)len);
  }
  if (a.tag == K_TAG_TAB) {
    KTab *tab = a.u.tab;
    uint32_t n = 0;
    while (n < tab->acap && tab->array[n].tag != K_TAG_NIL)
      n++;
    return k_num((double)n);
  }
  k_panic(ks, "length requires string or table");
  return k_nil();
}

KVal k_concat(KState *ks, KVal a, KVal b)
{
  size_t mark;
  KVal r;
  if (a.tag != K_TAG_STR || b.tag != K_TAG_STR)
    k_panic(ks, "concat requires string operands");
  mark = k_roots_mark(ks);
  k_roots_push(ks, a);
  k_roots_push(ks, b);
  r = k_str_concat_parts(ks, a.u.str, b.u.str);
  k_roots_set(ks, mark, r);
  k_roots_pop(ks, mark);
  return r;
}

KVal k_eq(KState *ks, KVal a, KVal b)
{
  (void)ks;
  if (a.tag != b.tag) return k_bool(0);
  switch (a.tag) {
  case K_TAG_NIL:
  case K_TAG_FALSE:
  case K_TAG_TRUE:
    return k_bool(1);
  case K_TAG_NUM:
    return k_bool(a.u.num == b.u.num);
  case K_TAG_STR:
    return k_bool(k_str_equal(a.u.str, b.u.str));
  case K_TAG_TAB:
    return k_bool(a.u.tab == b.u.tab);
  case K_TAG_FUNC:
    return k_bool(a.u.func == b.u.func);
  case K_TAG_CELL:
    return k_bool(a.u.cell == b.u.cell);
  case K_TAG_TUPLE:
    return k_bool(a.u.tuple == b.u.tuple);
  }
  return k_bool(0);
}

KVal k_ne(KState *ks, KVal a, KVal b)
{
  KVal eq = k_eq(ks, a, b);
  return k_bool(eq.tag != K_TAG_TRUE);
}

KVal k_lt(KState *ks, KVal a, KVal b)
{
  double x = num_arg(ks, a);
  double y = num_arg(ks, b);
  return k_bool(x < y);
}

KVal k_le(KState *ks, KVal a, KVal b)
{
  double x = num_arg(ks, a);
  double y = num_arg(ks, b);
  return k_bool(x <= y);
}

KVal k_gt(KState *ks, KVal a, KVal b)
{
  double x = num_arg(ks, a);
  double y = num_arg(ks, b);
  return k_bool(x > y);
}

KVal k_ge(KState *ks, KVal a, KVal b)
{
  double x = num_arg(ks, a);
  double y = num_arg(ks, b);
  return k_bool(x >= y);
}
