/*
** XI-SSA canonical serialization/preload helpers (tooling slice).
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Canonical little-endian blob format for an immutable LXIR sidecar.
** The format is intentionally independent of host struct padding/endianness
** and includes a prototype fingerprint so a blob cannot be attached to a
** different Lua prototype with the same IR shape. Deserialized IR is always
** checked by lj_xi_verify() before it can be attached to a GCproto.
*/

#define lj_xi_ser_c
#define LUA_CORE

#include <string.h>

#include "lua.h"
#include "lj_obj.h"
#include "lj_gc.h"
#include "lj_jit.h"
#include "lj_dispatch.h"
#include "lj_xi.h"

#define XI_SER_MAGIC		0x31424958u	/* "XIB1" */
#define XI_SER_FORMAT_V4	2u
#define XI_SER_FORMAT_V5	3u
#define XI_SER_FORMAT_V6	4u
#define XI_SER_FORMAT_V7	5u
#define XI_SER_HEADER_SIZE	48u
#define XI_CALLSITE_SER_SIZE	68u

static void xserr(char *err, size_t errsz, const char *msg)
{
  if (err && errsz) {
    size_t n = strlen(msg);
    if (n >= errsz) n = errsz-1;
    memcpy(err, msg, n);
    err[n] = '\0';
  }
}

/* -- FNV-1a 64-bit fingerprint helpers ----------------------------------- */

typedef struct XIH {
  uint64_t h;
} XIH;

static void xih_bytes(XIH *h, const void *p, size_t n)
{
  const uint8_t *b = (const uint8_t *)p;
  size_t i;
  for (i = 0; i < n; i++) {
    h->h ^= (uint64_t)b[i];
    h->h *= U64x(100, 000001b3);
  }
}

static void xih_u32(XIH *h, uint32_t v)
{
  uint8_t b[4];
  b[0] = (uint8_t)(v & 0xffu);
  b[1] = (uint8_t)((v >> 8) & 0xffu);
  b[2] = (uint8_t)((v >> 16) & 0xffu);
  b[3] = (uint8_t)((v >> 24) & 0xffu);
  xih_bytes(h, b, 4);
}

static void xih_u64(XIH *h, uint64_t v)
{
  xih_u32(h, (uint32_t)(v & 0xffffffffu));
  xih_u32(h, (uint32_t)(v >> 32));
}

/* Canonical, layout-independent table-content hashing.
** Template tables are keyed by logical contents, not by asize/hmask/node
** order. Self-reference entries are LuaJIT's nil-value markers in table
** templates and therefore denote an absent/nil entry. Nested tables are
** memoized and cycle/depth bounded so shared/cyclic templates cannot cause
** exponential hashing or hangs.
*/
typedef struct XIHTableCtx {
  GCtab *stack[32];
  uint32_t depth;
  struct { GCtab *tab; uint64_t h; } memo[256];
  uint32_t nmemo;
} XIHTableCtx;

typedef struct XIHAcc {
  uint64_t sum, xr;
  uint32_t n;
} XIHAcc;

static uint64_t xih_mix64(uint64_t x)
{
  x ^= x >> 30;
  x *= U64x(bf58476d, 1ce4e5b9);
  x ^= x >> 27;
  x *= U64x(94d049bb, 133111eb);
  x ^= x >> 31;
  return x;
}

static uint64_t xih_bytes64(const void *p, size_t n)
{
  const uint8_t *b = (const uint8_t *)p;
  uint64_t h = U64x(cbf29ce4, 84222325);
  size_t i;
  for (i = 0; i < n; i++) {
    h ^= (uint64_t)b[i];
    h *= U64x(100, 000001b3);
  }
  return h;
}

static uint64_t xih_tag_hash(uint32_t tag, uint64_t payload)
{
  return xih_mix64(((uint64_t)tag << 32) ^ payload);
}

static uint64_t xih_int_key_hash(uint32_t v)
{
  return xih_tag_hash(3, (uint64_t)v);
}

static uint64_t xih_str_key_hash(GCstr *s)
{
  uint64_t h = xih_tag_hash(5, ((uint64_t)s->len << 32) ^
			       (xih_bytes64(strdata(s), s->len) & 0xffffffffu));
  return xih_mix64(h ^ xih_bytes64(strdata(s), s->len));
}

static void xih_acc_add(XIHAcc *a, uint64_t k, uint64_t v)
{
  uint64_t e = xih_mix64(k ^ xih_mix64(v + U64x(9e3779b9, 7f4a7c15)));
  a->sum += e;
  a->xr ^= xih_mix64(e + U64x(bf58476d, 1ce4e5b9));
  a->n++;
}

static uint64_t xih_acc_final(const XIHAcc *a, uint64_t meta)
{
  uint64_t h = xih_mix64(a->sum) ^ xih_mix64(a->xr + U64x(94d049bb, 133111eb));
  h ^= xih_mix64((uint64_t)a->n + U64x(9e3779b9, 7f4a7c15));
  h ^= xih_mix64(meta);
  return xih_mix64(h);
}

static uint64_t xih_value_canon(cTValue *o, XIHTableCtx *ctx, uint32_t depth);
static uint64_t xih_key_canon(cTValue *o, XIHTableCtx *ctx, uint32_t depth);
static uint64_t xih_table_canon(GCtab *t, XIHTableCtx *ctx, uint32_t depth);

static uint64_t xih_value_shallow(cTValue *o)
{
  if (tvisnil(o)) return xih_tag_hash(0, 0);
  if (tvisfalse(o)) return xih_tag_hash(1, 0);
  if (tvistrue(o)) return xih_tag_hash(2, 0);
  if (tvisint(o)) return xih_tag_hash(3, (uint64_t)(uint32_t)intV(o));
  if (tvisnum(o)) {
    uint64_t bits;
    lua_Number n = numV(o);
    memcpy(&bits, &n, sizeof(bits));
    return xih_tag_hash(4, bits);
  }
  if (tvisstr(o)) {
    GCstr *s = strV(o);
    return xih_str_key_hash(s);
  }
  if (tvistab(o)) return xih_tag_hash(6, U64x(0badc0de, 1));
  return xih_tag_hash(7, (uint64_t)(uint32_t)itype(o));
}

static uint64_t xih_key_shallow(cTValue *o)
{
  if (tvisnil(o)) return xih_tag_hash(0, 0);
  if (tvisfalse(o)) return xih_tag_hash(1, 0);
  if (tvistrue(o)) return xih_tag_hash(2, 0);
  if (tvisint(o)) return xih_int_key_hash((uint32_t)intV(o));
  if (tvisnum(o)) {
    lua_Number n = numV(o);
    if (n >= -2147483648.0 && n <= 2147483647.0) {
      int32_t iv = (int32_t)n;
      if ((lua_Number)iv == n) return xih_int_key_hash((uint32_t)iv);
    }
    {
      uint64_t bits;
      memcpy(&bits, &n, sizeof(bits));
      return xih_tag_hash(4, bits);
    }
  }
  if (tvisstr(o)) return xih_str_key_hash(strV(o));
  if (tvistab(o)) return xih_tag_hash(6, U64x(0badc0de, 2));
  return xih_tag_hash(7, (uint64_t)(uint32_t)itype(o));
}

/* Non-recursive fallback for extremely deep/shared template graphs. */
static uint64_t xih_table_shallow(GCtab *t)
{
  XIHAcc acc;
  uint32_t i;
  acc.sum = 0; acc.xr = 0; acc.n = 0;
  for (i = 0; i < t->asize; i++) {
    cTValue *val = &tvref(t->array)[i];
    if (tvisnil(val) || (tvistab(val) && tabV(val) == t)) continue;
    xih_acc_add(&acc, xih_int_key_hash(i+1), xih_value_shallow(val));
  }
  for (i = 0; i <= t->hmask; i++) {
    cTValue *key = &noderef(t->node)[i].key;
    cTValue *val = &noderef(t->node)[i].val;
    if (tvisnil(key) || tvisnil(val)) continue;
    if (tvistab(val) && tabV(val) == t) continue;
    xih_acc_add(&acc, xih_key_shallow(key), xih_value_shallow(val));
  }
  return xih_acc_final(&acc, tabref(t->metatable) != NULL ? 1u : 0u);
}

static uint64_t xih_value_canon(cTValue *o, XIHTableCtx *ctx, uint32_t depth)
{
  if (tvisnil(o)) return xih_tag_hash(0, 0);
  if (tvisfalse(o)) return xih_tag_hash(1, 0);
  if (tvistrue(o)) return xih_tag_hash(2, 0);
  if (tvisint(o)) return xih_tag_hash(3, (uint64_t)(uint32_t)intV(o));
  if (tvisnum(o)) {
    uint64_t bits;
    lua_Number n = numV(o);
    memcpy(&bits, &n, sizeof(bits));
    return xih_tag_hash(4, bits);
  }
  if (tvisstr(o)) {
    GCstr *s = strV(o);
    return xih_mix64(xih_tag_hash(5, (uint64_t)s->len) ^
		     xih_bytes64(strdata(s), s->len));
  }
  if (tvistab(o)) return xih_tag_hash(6, xih_table_canon(tabV(o), ctx, depth+1));
  return xih_tag_hash(7, (uint64_t)(uint32_t)itype(o));
}

static uint64_t xih_key_canon(cTValue *o, XIHTableCtx *ctx, uint32_t depth)
{
  if (tvisnil(o)) return xih_tag_hash(0, 0);
  if (tvisfalse(o)) return xih_tag_hash(1, 0);
  if (tvistrue(o)) return xih_tag_hash(2, 0);
  if (tvisint(o)) return xih_int_key_hash((uint32_t)intV(o));
  if (tvisnum(o)) {
    lua_Number n = numV(o);
    if (n >= -2147483648.0 && n <= 2147483647.0) {
      int32_t iv = (int32_t)n;
      if ((lua_Number)iv == n) return xih_int_key_hash((uint32_t)iv);
    }
    {
      uint64_t bits;
      memcpy(&bits, &n, sizeof(bits));
      return xih_tag_hash(4, bits);
    }
  }
  if (tvisstr(o)) return xih_str_key_hash(strV(o));
  if (tvistab(o)) return xih_tag_hash(6, xih_table_canon(tabV(o), ctx, depth+1));
  return xih_tag_hash(7, (uint64_t)(uint32_t)itype(o));
}

static uint64_t xih_table_canon(GCtab *t, XIHTableCtx *ctx, uint32_t depth)
{
  XIHAcc acc;
  uint32_t i;
  uint64_t h;
  if (!t) return 0;
  for (i = 0; i < ctx->nmemo; i++)
    if (ctx->memo[i].tab == t)
      return ctx->memo[i].h;
  if (depth >= 32 || ctx->nmemo >= 256)
    return xih_table_shallow(t);
  for (i = 0; i < ctx->depth; i++)
    if (ctx->stack[i] == t)
      return xih_tag_hash(6, U64x(0badc0de, 3));  /* cycle marker */
  ctx->stack[ctx->depth++] = t;
  acc.sum = 0; acc.xr = 0; acc.n = 0;
  for (i = 0; i < t->asize; i++) {
    cTValue *val = &tvref(t->array)[i];
    if (tvisnil(val)) continue;
    if (tvistab(val) && tabV(val) == t) continue;  /* template nil marker */
    xih_acc_add(&acc, xih_int_key_hash(i+1), xih_value_canon(val, ctx, depth+1));
  }
  for (i = 0; i <= t->hmask; i++) {
    cTValue *key = &noderef(t->node)[i].key;
    cTValue *val = &noderef(t->node)[i].val;
    if (tvisnil(key) || tvisnil(val)) continue;
    if (tvistab(val) && tabV(val) == t) continue;  /* template nil marker */
    xih_acc_add(&acc, xih_key_canon(key, ctx, depth+1),
		xih_value_canon(val, ctx, depth+1));
  }
  {
    GCtab *mt = tabref(t->metatable);
    uint64_t meta = mt ? (1u | (xih_table_canon(mt, ctx, depth+1) << 1)) : 0u;
    h = xih_acc_final(&acc, meta);
  }
  ctx->depth--;
  if (ctx->nmemo < 256) {
    ctx->memo[ctx->nmemo].tab = t;
    ctx->memo[ctx->nmemo].h = h;
    ctx->nmemo++;
  }
  return h;
}

/* Top-level scalar encoding kept byte-compatible with the original
** fingerprint stream for numeric constants (the independent verifier
** recomputes this FNV-1a stream for table-free prototypes).
*/
static void xih_tvalue_scalar(XIH *h, cTValue *o)
{
  if (tvisnil(o)) {
    xih_u32(h, 0);
  } else if (tvisfalse(o)) {
    xih_u32(h, 1);
  } else if (tvistrue(o)) {
    xih_u32(h, 2);
  } else if (tvisint(o)) {
    xih_u32(h, 3);
    xih_u32(h, (uint32_t)intV(o));
  } else if (tvisnum(o)) {
    uint64_t bits;
    lua_Number n = numV(o);
    memcpy(&bits, &n, sizeof(bits));
    xih_u32(h, 4);
    xih_u64(h, bits);
  } else if (tvisstr(o)) {
    GCstr *s = strV(o);
    xih_u32(h, 5);
    xih_u32(h, s->len);
    xih_bytes(h, strdata(s), s->len);
  } else if (tvistab(o)) {
    xih_u32(h, 6);
    xih_u32(h, 0xdeadbeefu);
  } else {
    xih_u32(h, 7);
    xih_u32(h, (uint32_t)itype(o));
  }
}

static BCIns xih_norm_bc(lua_State *L, GCproto *pt, BCPos i)
{
  return lj_xi_norm_bc(L, pt, i);
}

/* Deterministic prototype fingerprint: normalized bytecode, numeric
** constants, GC constants (strings and canonical template-table contents)
** and prototype layout metadata. It deliberately excludes transient flags
** such as PROTO_NOJIT and JIT-patched bytecode variants.
*/
static uint64_t xi_proto_hash(lua_State *L, GCproto *pt)
{
  XIH h;
  XIHTableCtx tctx;
  uint32_t i;
  h.h = U64x(cbf29ce4, 84222325);  /* FNV-1a 64 offset basis. */
  memset(&tctx, 0, sizeof(tctx));
  xih_u32(&h, pt->numparams);
  xih_u32(&h, pt->framesize);
  xih_u32(&h, (uint32_t)(pt->flags & PROTO_DUMP_MASK));
  xih_u32(&h, (uint32_t)pt->sizebc);
  xih_u32(&h, (uint32_t)pt->sizekn);
  xih_u32(&h, (uint32_t)pt->sizekgc);
  xih_u32(&h, (uint32_t)pt->sizeuv);
  for (i = 0; i < pt->sizebc; i++)
    xih_u32(&h, (uint32_t)xih_norm_bc(L, pt, i));
  for (i = 0; i < pt->sizekn; i++)
    xih_tvalue_scalar(&h, proto_knumtv(pt, i));
  for (i = 0; i < pt->sizekgc; i++) {
    GCobj *o = xi_kgc(pt, i);
    if (o->gch.gct == ~LJ_TSTR) {
      GCstr *s = &o->str;
      xih_u32(&h, 5);
      xih_u32(&h, s->len);
      xih_bytes(&h, strdata(s), s->len);
    } else if (o->gch.gct == ~LJ_TTAB) {
      xih_u32(&h, 6);
      xih_u64(&h, xih_table_canon(&o->tab, &tctx, 0));
    } else {
      xih_u32(&h, 7);
      xih_u32(&h, (uint32_t)o->gch.gct);
    }
  }
  return h.h;
}

static uint32_t xi_crc32(const uint8_t *p, size_t n)
{
  uint32_t crc = 0xffffffffu;
  size_t i;
  int k;
  for (i = 0; i < n; i++) {
    crc ^= (uint32_t)p[i];
    for (k = 0; k < 8; k++)
      crc = (crc >> 1) ^ (0xedb88320u & (0u - (crc & 1u)));
  }
  return ~crc;
}

/* -- Canonical byte writer/reader ---------------------------------------- */

typedef struct XIWr {
  uint8_t *p;
  size_t len;
  size_t pos;
  int ok;
} XIWr;

static void wr_u32(XIWr *w, uint32_t v)
{
  if (!w->ok || w->pos + 4 > w->len) {
    w->ok = 0;
    return;
  }
  w->p[w->pos++] = (uint8_t)(v & 0xffu);
  w->p[w->pos++] = (uint8_t)((v >> 8) & 0xffu);
  w->p[w->pos++] = (uint8_t)((v >> 16) & 0xffu);
  w->p[w->pos++] = (uint8_t)((v >> 24) & 0xffu);
}

static void wr_u64(XIWr *w, uint64_t v)
{
  wr_u32(w, (uint32_t)(v & 0xffffffffu));
  wr_u32(w, (uint32_t)(v >> 32));
}

typedef struct XIRd {
  const uint8_t *p;
  size_t len;
  size_t pos;
  int ok;
} XIRd;

static uint32_t rd_u32(XIRd *r)
{
  uint32_t v;
  if (!r->ok || r->pos + 4 > r->len) {
    r->ok = 0;
    return 0;
  }
  v = (uint32_t)r->p[r->pos] |
      ((uint32_t)r->p[r->pos+1] << 8) |
      ((uint32_t)r->p[r->pos+2] << 16) |
      ((uint32_t)r->p[r->pos+3] << 24);
  r->pos += 4;
  return v;
}

static uint64_t rd_u64(XIRd *r)
{
  uint64_t lo = (uint64_t)rd_u32(r);
  uint64_t hi = (uint64_t)rd_u32(r);
  return lo | (hi << 32);
}

static uint32_t xi_ser_payload_size(const LXIR *xi, uint64_t *out)
{
  uint64_t pos;
  if (!xi || (xi->version != LXIR_VERSION_V4 &&
	      xi->version != LXIR_VERSION_V5 &&
	      xi->version != LXIR_VERSION_V6 &&
      xi->version != LXIR_VERSION_V7))
    return 0;
  pos = (xi_is_callframe(xi) ? 12u : 11u) * 4u;
  pos += (uint64_t)xi->nblocks * 11u * 4u;
  pos += (uint64_t)xi->ninsns * 7u * 4u;
  pos += (uint64_t)xi->nphis * 4u * 4u;
  pos += (uint64_t)xi->nphiargs * 4u;
  pos += (uint64_t)xi->npreds * 4u;
  pos += (uint64_t)xi->nconsts * 16u;
  pos += (uint64_t)xi->nopargs * 4u;
  pos += (uint64_t)xi->numparams;
  pos += (uint64_t)xi->ndefslots * 8u;
  pos += (uint64_t)xi->nloops * 20u;
  if (xi_is_callframe(xi))
    pos += (uint64_t)xi->ncallsites * XI_CALLSITE_SER_SIZE;
  if (pos > (uint64_t)0xffffffffu || pos > (uint64_t)LJ_MAX_MEM)
    return 0;
  *out = pos;
  return 1;
}

int lj_xi_serialize(lua_State *L, GCproto *pt, const LXIR *xi,
		    char **out, size_t *outsz, char *err, size_t errsz)
{
  const XIBlock *blocks;
  const XIInsn *insns;
  const XIPhi *phis;
  const uint32_t *phiargs, *preds, *opargs;
  const XIConst *consts;
  const XIDefSlot *defslots;
  const XILoop *loops;
  const XICallSite *callsites;
  uint64_t payload64, total64;
  uint32_t payload_len, format, i, j;
  uint8_t *buf = NULL;
  XIWr w;
  uint32_t checksum;
  uint64_t proto_hash;
  if (out) *out = NULL;
  if (outsz) *outsz = 0;
  if (!pt || !xi) {
    xserr(err, errsz, "null XI serialize input");
    return 0;
  }
  if (!lj_xi_verify(L, pt, xi, err, errsz))
    return 0;
  if (xi->version == LXIR_VERSION_V4)
    format = XI_SER_FORMAT_V4;
  else if (xi->version == LXIR_VERSION_V5)
    format = XI_SER_FORMAT_V5;
  else if (xi->version == LXIR_VERSION_V6)
    format = XI_SER_FORMAT_V6;
  else if (xi->version == LXIR_VERSION_V7)
    format = XI_SER_FORMAT_V7;
  else {
    xserr(err, errsz, "unsupported XI LXIR version");
    return 0;
  }
  if (xi->numparams != (uint32_t)pt->numparams ||
      xi->framesize != (uint32_t)pt->framesize) {
    xserr(err, errsz, "prototype layout mismatch");
    return 0;
  }
  if (!xi_ser_payload_size(xi, &payload64)) {
    xserr(err, errsz, "XI serialized payload too large");
    return 0;
  }
  payload_len = (uint32_t)payload64;
  total64 = (uint64_t)XI_SER_HEADER_SIZE + payload64;
  if (total64 > (uint64_t)0xffffffffu || total64 > (uint64_t)LJ_MAX_MEM) {
    xserr(err, errsz, "XI serialized blob too large");
    return 0;
  }
  buf = (uint8_t *)lj_mem_new(L, (GCSize)total64);
  w.p = buf;
  w.len = (size_t)total64;
  w.pos = XI_SER_HEADER_SIZE;
  w.ok = 1;
  blocks = xi_blocks(xi);
  insns = xi_insns(xi);
  phis = xi_phis(xi);
  phiargs = xi_phiargs(xi);
  preds = xi_preds(xi);
  consts = xi_consts(xi);
  opargs = xi_opargs(xi);
  defslots = xi_defslots(xi);
  loops = xi_loops(xi);
  callsites = xi_is_callframe(xi) ? xi_callsites(xi) : NULL;
  /* Payload: counts, arrays, constants, param guards, v4 metadata. */
  wr_u32(&w, xi->entry);
  wr_u32(&w, xi->nblocks);
  wr_u32(&w, xi->ninsns);
  wr_u32(&w, xi->nphis);
  wr_u32(&w, xi->nphiargs);
  wr_u32(&w, xi->npreds);
  wr_u32(&w, xi->nconsts);
  wr_u32(&w, xi->ndefs);
  wr_u32(&w, xi->nopargs);
  wr_u32(&w, xi->ndefslots);
  wr_u32(&w, xi->nloops);
  if (xi_is_callframe(xi)) wr_u32(&w, xi->ncallsites);
  for (i = 0; i < xi->nblocks; i++) {
    const XIBlock *b = &blocks[i];
    wr_u32(&w, b->first_insn);
    wr_u32(&w, b->ninsns);
    wr_u32(&w, b->first_phi);
    wr_u32(&w, b->nphis);
    wr_u32(&w, b->first_pred);
    wr_u32(&w, b->npreds);
    wr_u32(&w, b->succ[0]);
    wr_u32(&w, b->succ[1]);
    wr_u32(&w, b->succ_pred[0]);
    wr_u32(&w, b->succ_pred[1]);
    wr_u32(&w, b->nsucc);
  }
  for (i = 0; i < xi->ninsns; i++) {
    const XIInsn *in = &insns[i];
    wr_u32(&w, in->op);
    wr_u32(&w, in->def);
    wr_u32(&w, in->a);
    wr_u32(&w, in->b);
    wr_u32(&w, in->imm);
    wr_u32(&w, in->srcpc);
    wr_u32(&w, (uint32_t)in->line);
  }
  for (i = 0; i < xi->nphis; i++) {
    const XIPhi *p = &phis[i];
    wr_u32(&w, p->def);
    wr_u32(&w, p->arg_first);
    wr_u32(&w, p->nargs);
    wr_u32(&w, p->slot);
  }
  for (i = 0; i < xi->nphiargs; i++) wr_u32(&w, phiargs[i]);
  for (i = 0; i < xi->npreds; i++) wr_u32(&w, preds[i]);
  for (i = 0; i < xi->nconsts; i++) {
    const XIConst *c = &consts[i];
    uint64_t bits;
    lua_Number n = c->num;
    memcpy(&bits, &n, sizeof(bits));
    wr_u32(&w, c->tag);
    wr_u32(&w, c->idx);
    wr_u64(&w, bits);
  }
  for (i = 0; i < xi->nopargs; i++) wr_u32(&w, opargs[i]);
  for (j = 0; j < xi->numparams; j++) {
    if (!w.ok || w.pos + 1 > w.len) { w.ok = 0; break; }
    w.p[w.pos++] = xi_paramreq(xi)[j];
  }
  for (i = 0; i < xi->ndefslots; i++) {
    wr_u32(&w, defslots[i].slot);
    wr_u32(&w, defslots[i].nslots);
  }
  for (i = 0; i < xi->nloops; i++) {
    const XILoop *lp = &loops[i];
    wr_u32(&w, lp->header);
    wr_u32(&w, lp->latch);
    wr_u32(&w, lp->loop_pc);
    wr_u32(&w, lp->entry_pc);
    wr_u32(&w, lp->flags);
  }
  if (xi_is_callframe(xi)) {
    for (i = 0; i < xi->ncallsites; i++) {
      const XICallSite *cs = &callsites[i];
      wr_u32(&w, cs->call_srcpc);
      wr_u32(&w, cs->ret_srcpc);
      wr_u32(&w, cs->nresults);
      wr_u32(&w, cs->nargs);
      wr_u32(&w, cs->effect_class);
      wr_u32(&w, cs->effect_commit_pc);
      wr_u32(&w, cs->reject_token);
      wr_u32(&w, cs->callee_version);
      wr_u32(&w, cs->callee_flags);
      wr_u32(&w, cs->callee_sizebc);
      wr_u32(&w, cs->callee_sizekgc);
      wr_u32(&w, cs->callee_numparams);
      wr_u32(&w, cs->callee_framesize);
      wr_u64(&w, cs->callee_fp);
      wr_u64(&w, cs->caller_uv_hash);
    }
  }
  if (!w.ok || w.pos != w.len) {
    lj_mem_free(G(L), buf, (size_t)total64);
    xserr(err, errsz, "XI serialization layout overflow");
    return 0;
  }
  checksum = xi_crc32(buf + XI_SER_HEADER_SIZE, payload_len);
  proto_hash = xi_proto_hash(L, pt);
  {
    XIWr hw;
    hw.p = buf;
    hw.len = XI_SER_HEADER_SIZE;
    hw.pos = 0;
    hw.ok = 1;
    wr_u32(&hw, XI_SER_MAGIC);
    wr_u32(&hw, format);
    wr_u32(&hw, xi->version);
    wr_u32(&hw, payload_len);
    wr_u32(&hw, checksum);
    wr_u32(&hw, xi->proto_sizebc);
    wr_u32(&hw, xi->proto_sizekgc);
    wr_u32(&hw, xi->numparams);
    wr_u32(&hw, xi->framesize);
    wr_u32(&hw, 0u);  /* LXIR flags are transient and never serialized. */
    wr_u64(&hw, proto_hash);
    if (!hw.ok || hw.pos != XI_SER_HEADER_SIZE) {
      lj_mem_free(G(L), buf, (size_t)total64);
      xserr(err, errsz, "XI serialization header overflow");
      return 0;
    }
  }
  *out = (char *)buf;
  *outsz = (size_t)total64;
  return 1;
}

/* Semantic equivalence of two verified LXIR sidecars. Debug line metadata
** (XIInsn.line) is intentionally excluded; all executable IR, source PCs,
** constants, guards and layout metadata must match.
*/
int lj_xi_ir_equal(const LXIR *a, const LXIR *b)
{
  const XIBlock *ab, *bb;
  const XIInsn *ai, *bi;
  const XIPhi *ap, *bp;
  const XIConst *ac, *bc;
  const uint32_t *au, *bu;
  uint32_t i;
  if (!a || !b) return 0;
  if (a->magic != b->magic || a->version != b->version ||
      a->flags != b->flags || a->numparams != b->numparams ||
      a->framesize != b->framesize || a->proto_sizebc != b->proto_sizebc ||
      a->proto_sizekgc != b->proto_sizekgc || a->entry != b->entry ||
      a->nblocks != b->nblocks || a->ninsns != b->ninsns ||
      a->nphis != b->nphis || a->nphiargs != b->nphiargs ||
      a->npreds != b->npreds || a->nconsts != b->nconsts ||
      a->ndefs != b->ndefs || a->nopargs != b->nopargs ||
      a->ndefslots != b->ndefslots || a->nloops != b->nloops ||
      a->ncallsites != b->ncallsites)
    return 0;
  ab = xi_blocks(a); bb = xi_blocks(b);
  for (i = 0; i < a->nblocks; i++) {
    const XIBlock *x = &ab[i], *y = &bb[i];
    if (x->first_insn != y->first_insn || x->ninsns != y->ninsns ||
	x->first_phi != y->first_phi || x->nphis != y->nphis ||
	x->first_pred != y->first_pred || x->npreds != y->npreds ||
	x->succ[0] != y->succ[0] || x->succ[1] != y->succ[1] ||
	x->succ_pred[0] != y->succ_pred[0] ||
	x->succ_pred[1] != y->succ_pred[1] || x->nsucc != y->nsucc)
      return 0;
  }
  ai = xi_insns(a); bi = xi_insns(b);
  for (i = 0; i < a->ninsns; i++) {
    const XIInsn *x = &ai[i], *y = &bi[i];
    if (x->op != y->op || x->def != y->def || x->a != y->a ||
	x->b != y->b || x->imm != y->imm || x->srcpc != y->srcpc)
      return 0;
  }
  ap = xi_phis(a); bp = xi_phis(b);
  for (i = 0; i < a->nphis; i++) {
    const XIPhi *x = &ap[i], *y = &bp[i];
    if (x->def != y->def || x->arg_first != y->arg_first ||
	x->nargs != y->nargs || x->slot != y->slot)
      return 0;
  }
  au = xi_phiargs(a); bu = xi_phiargs(b);
  if (a->nphiargs && memcmp(au, bu, (size_t)a->nphiargs * sizeof(uint32_t)) != 0)
    return 0;
  au = xi_preds(a); bu = xi_preds(b);
  if (a->npreds && memcmp(au, bu, (size_t)a->npreds * sizeof(uint32_t)) != 0)
    return 0;
  ac = xi_consts(a); bc = xi_consts(b);
  for (i = 0; i < a->nconsts; i++) {
    const XIConst *x = &ac[i], *y = &bc[i];
    uint64_t xb, yb;
    lua_Number xn = x->num, yn = y->num;
    memcpy(&xb, &xn, sizeof(xb));
    memcpy(&yb, &yn, sizeof(yb));
    if (x->tag != y->tag || x->idx != y->idx || xb != yb)
      return 0;
  }
  au = xi_opargs(a); bu = xi_opargs(b);
  if (a->nopargs && memcmp(au, bu, (size_t)a->nopargs * sizeof(uint32_t)) != 0)
    return 0;
  if (a->numparams &&
      memcmp(xi_paramreq(a), xi_paramreq(b), (size_t)a->numparams) != 0)
    return 0;
  {
    const XIDefSlot *ad = xi_defslots(a), *bd = xi_defslots(b);
    for (i = 0; i < a->ndefslots; i++) {
      if (ad[i].slot != bd[i].slot || ad[i].nslots != bd[i].nslots)
	return 0;
    }
  }
  {
    const XILoop *al = xi_loops(a), *bl = xi_loops(b);
    for (i = 0; i < a->nloops; i++) {
      if (al[i].header != bl[i].header || al[i].latch != bl[i].latch ||
	  al[i].loop_pc != bl[i].loop_pc ||
	  al[i].entry_pc != bl[i].entry_pc || al[i].flags != bl[i].flags)
	return 0;
    }
  }
  if (a->ncallsites) {
    const XICallSite *ac = xi_callsites(a), *bc2 = xi_callsites(b);
    for (i = 0; i < a->ncallsites; i++) {
      if (ac[i].call_srcpc != bc2[i].call_srcpc ||
	  ac[i].ret_srcpc != bc2[i].ret_srcpc ||
	  ac[i].nresults != bc2[i].nresults ||
	  ac[i].nargs != bc2[i].nargs ||
	  ac[i].effect_class != bc2[i].effect_class ||
	  ac[i].effect_commit_pc != bc2[i].effect_commit_pc ||
	  ac[i].reject_token != bc2[i].reject_token ||
	  ac[i].callee_version != bc2[i].callee_version ||
	  ac[i].callee_flags != bc2[i].callee_flags ||
	  ac[i].callee_sizebc != bc2[i].callee_sizebc ||
	  ac[i].callee_sizekgc != bc2[i].callee_sizekgc ||
	  ac[i].callee_numparams != bc2[i].callee_numparams ||
	  ac[i].callee_framesize != bc2[i].callee_framesize ||
	  ac[i].callee_fp != bc2[i].callee_fp ||
	  ac[i].caller_uv_hash != bc2[i].caller_uv_hash)
	return 0;
    }
  }
  return 1;
}

uint64_t lj_xi_proto_fingerprint(lua_State *L, GCproto *pt)
{
  return xi_proto_hash(L, pt);
}

int lj_xi_deserialize(lua_State *L, GCproto *pt, const char *data, size_t size,
		      LXIR **out, char *err, size_t errsz)
{
  const uint8_t *p = (const uint8_t *)data;
  XIRd r;
  uint32_t magic, format, version, payload_len, checksum;
  uint32_t proto_sizebc, proto_sizekgc, numparams, framesize, lxflags;
  uint64_t proto_hash, stored_hash, expected64, total64;
  uint32_t entry, nblocks, ninsns, nphis, nphiargs, npreds;
  uint32_t nconsts, ndefs, nopargs, ndefslots, nloops, ncallsites = 0, i;
  size_t pos;
  uint32_t off_blocks, off_insns, off_phis, off_phiargs, off_preds;
  uint32_t off_consts, off_opargs, off_paramreq, off_defslots, off_loops;
  uint32_t off_callsites = 0;
  LXIR *xi = NULL;
  XIBlock *xb;
  XIInsn *xins;
  XIPhi *xph;
  uint32_t *xpa, *xpr, *xoa;
  XIConst *xco;
  XIDefSlot *xds;
  XILoop *xlp;
  XICallSite *xcs = NULL;
  if (out) *out = NULL;
  if (!pt || !data || size < XI_SER_HEADER_SIZE) {
    xserr(err, errsz, "truncated XI serialized blob");
    return 0;
  }
  r.p = p; r.len = XI_SER_HEADER_SIZE; r.pos = 0; r.ok = 1;
  magic = rd_u32(&r);
  format = rd_u32(&r);
  version = rd_u32(&r);
  payload_len = rd_u32(&r);
  checksum = rd_u32(&r);
  proto_sizebc = rd_u32(&r);
  proto_sizekgc = rd_u32(&r);
  numparams = rd_u32(&r);
  framesize = rd_u32(&r);
  lxflags = rd_u32(&r);
  stored_hash = rd_u64(&r);
  if (!r.ok) {
    xserr(err, errsz, "truncated XI serialized header");
    return 0;
  }
  if (magic != XI_SER_MAGIC) {
    xserr(err, errsz, "bad XI blob magic");
    return 0;
  }
  if (format != XI_SER_FORMAT_V4 && format != XI_SER_FORMAT_V5 &&
      format != XI_SER_FORMAT_V6 && format != XI_SER_FORMAT_V7) {
    xserr(err, errsz, "unsupported XI blob format");
    return 0;
  }
  if ((format == XI_SER_FORMAT_V4 && version != LXIR_VERSION_V4) ||
      (format == XI_SER_FORMAT_V5 && version != LXIR_VERSION_V5) ||
      (format == XI_SER_FORMAT_V6 && version != LXIR_VERSION_V6) ||
      (format == XI_SER_FORMAT_V7 && version != LXIR_VERSION_V7)) {
    /* Preserve the historical M5/libjit diagnostics while accepting the
    ** new format-3/version-5 pair.  A format-3 blob still carrying the old
    ** version-4 value is the legacy M5 format-field mutation case (format 3
    ** was unsupported before v5); format-5 mutations also keep the historical
    ** unsupported-format diagnostic.  Legacy format-2/version-mismatch keeps
    ** the old LXIR version diagnostic.  Other cross-pairs report the combined
    ** format/version mismatch.
    */
    if ((format == XI_SER_FORMAT_V5 && version == LXIR_VERSION_V4) ||
        format == XI_SER_FORMAT_V7)
      xserr(err, errsz, "unsupported XI blob format");
    else if (format == XI_SER_FORMAT_V4)
      xserr(err, errsz, "XI blob LXIR version mismatch");
    else
      xserr(err, errsz, "XI blob format/version mismatch");
    return 0;
  }
  if (lxflags != 0) {
    xserr(err, errsz, "bad XI blob flags");
    return 0;
  }
  if ((uint64_t)payload_len != (uint64_t)size - XI_SER_HEADER_SIZE) {
    xserr(err, errsz, "XI blob payload length mismatch");
    return 0;
  }
  if (payload_len < (format == XI_SER_FORMAT_V5 ? 12u : 11u) * 4u) {
    xserr(err, errsz, "truncated XI blob payload");
    return 0;
  }
  if (xi_crc32(p + XI_SER_HEADER_SIZE, payload_len) != checksum) {
    xserr(err, errsz, "XI blob checksum mismatch");
    return 0;
  }
  if (proto_sizebc != (uint32_t)pt->sizebc ||
      proto_sizekgc != (uint32_t)pt->sizekgc ||
      numparams != (uint32_t)pt->numparams ||
      framesize != (uint32_t)pt->framesize) {
    xserr(err, errsz, "XI blob prototype metadata mismatch");
    return 0;
  }
  proto_hash = xi_proto_hash(L, pt);
  if (stored_hash != proto_hash) {
    xserr(err, errsz, "XI blob prototype fingerprint mismatch");
    return 0;
  }
  r.p = p + XI_SER_HEADER_SIZE;
  r.len = payload_len;
  r.pos = 0;
  r.ok = 1;
  entry = rd_u32(&r);
  nblocks = rd_u32(&r);
  ninsns = rd_u32(&r);
  nphis = rd_u32(&r);
  nphiargs = rd_u32(&r);
  npreds = rd_u32(&r);
  nconsts = rd_u32(&r);
  ndefs = rd_u32(&r);
  nopargs = rd_u32(&r);
  ndefslots = rd_u32(&r);
  nloops = rd_u32(&r);
  if (format == XI_SER_FORMAT_V5) ncallsites = rd_u32(&r);
  if (!r.ok ||
      nblocks < 1 || nblocks > LXIR_MAX_BLOCKS ||
      ninsns > LXIR_MAX_INSNS || nphis > LXIR_MAX_PHIS ||
      nphiargs > LXIR_MAX_PHIARGS || npreds > LXIR_MAX_PREDS ||
      nconsts > LXIR_MAX_CONSTS || ndefs > LXIR_MAX_DEFS ||
      nopargs > LXIR_MAX_OPARGS ||
      ndefslots != ndefs ||
      nloops > LXIR_MAX_LOOPS || nloops > nblocks * 2u ||
      ((version == LXIR_VERSION_V4 || version == LXIR_VERSION_V6 ||
	version == LXIR_VERSION_V7) && ncallsites != 0u) ||
      ncallsites > LXIR_MAX_CALLSITES ||
      npreds > nblocks * 2u ||
      framesize > 255u || numparams > framesize) {
    xserr(err, errsz, "XI blob count/layout out of limits");
    return 0;
  }
  expected64 = (format == XI_SER_FORMAT_V5 ? 12u : 11u) * 4u;
  expected64 += (uint64_t)nblocks * 11u * 4u;
  expected64 += (uint64_t)ninsns * 7u * 4u;
  expected64 += (uint64_t)nphis * 4u * 4u;
  expected64 += (uint64_t)nphiargs * 4u;
  expected64 += (uint64_t)npreds * 4u;
  expected64 += (uint64_t)nconsts * 16u;
  expected64 += (uint64_t)nopargs * 4u;
  expected64 += (uint64_t)numparams;
  expected64 += (uint64_t)ndefslots * 8u;
  expected64 += (uint64_t)nloops * 20u;
  if (version == LXIR_VERSION_V5)
    expected64 += (uint64_t)ncallsites * XI_CALLSITE_SER_SIZE;
  if (expected64 != (uint64_t)payload_len) {
    xserr(err, errsz, "XI blob payload layout mismatch");
    return 0;
  }
  pos = sizeof(LXIR);
  pos = (pos + 7u) & ~(size_t)7u;
  off_blocks = (uint32_t)pos;
  pos += (size_t)nblocks * sizeof(XIBlock);
  pos = (pos + 7u) & ~(size_t)7u;
  off_insns = (uint32_t)pos;
  pos += (size_t)ninsns * sizeof(XIInsn);
  pos = (pos + 7u) & ~(size_t)7u;
  off_phis = (uint32_t)pos;
  pos += (size_t)nphis * sizeof(XIPhi);
  pos = (pos + 7u) & ~(size_t)7u;
  off_phiargs = (uint32_t)pos;
  pos += (size_t)nphiargs * sizeof(uint32_t);
  pos = (pos + 7u) & ~(size_t)7u;
  off_preds = (uint32_t)pos;
  pos += (size_t)npreds * sizeof(uint32_t);
  pos = (pos + 7u) & ~(size_t)7u;
  off_consts = (uint32_t)pos;
  pos += (size_t)nconsts * sizeof(XIConst);
  pos = (pos + 7u) & ~(size_t)7u;
  off_opargs = (uint32_t)pos;
  pos += (size_t)nopargs * sizeof(uint32_t);
  pos = (pos + 7u) & ~(size_t)7u;
  off_paramreq = (uint32_t)pos;
  pos += (size_t)numparams;
  pos = (pos + 7u) & ~(size_t)7u;
  off_defslots = (uint32_t)pos;
  pos += (size_t)ndefslots * sizeof(XIDefSlot);
  pos = (pos + 7u) & ~(size_t)7u;
  off_loops = (uint32_t)pos;
  pos += (size_t)nloops * sizeof(XILoop);
  if (version == LXIR_VERSION_V5) {
    pos = (pos + 7u) & ~(size_t)7u;
    off_callsites = (uint32_t)pos;
    pos += (size_t)ncallsites * sizeof(XICallSite);
  }
  if (pos > (size_t)0xffffffffu || pos > (size_t)LJ_MAX_MEM) {
    xserr(err, errsz, "XI blob allocation too large");
    return 0;
  }
  total64 = (uint64_t)pos;
  xi = (LXIR *)lj_mem_new(L, (GCSize)total64);
  memset(xi, 0, (size_t)total64);
  xi->magic = LXIR_MAGIC;
  xi->version = version;
  xi->flags = 0;
  xi->size = (uint32_t)total64;
  xi->numparams = numparams;
  xi->framesize = framesize;
  xi->proto_sizebc = proto_sizebc;
  xi->proto_sizekgc = proto_sizekgc;
  xi->entry = entry;
  xi->nblocks = nblocks;
  xi->ninsns = ninsns;
  xi->nphis = nphis;
  xi->nphiargs = nphiargs;
  xi->npreds = npreds;
  xi->nconsts = nconsts;
  xi->ndefs = ndefs;
  xi->nopargs = nopargs;
  xi->ndefslots = ndefslots;
  xi->nloops = nloops;
  xi->ncallsites = ncallsites;
  xi->off_callsites = off_callsites;
  xi->off_blocks = off_blocks;
  xi->off_insns = off_insns;
  xi->off_phis = off_phis;
  xi->off_phiargs = off_phiargs;
  xi->off_preds = off_preds;
  xi->off_consts = off_consts;
  xi->off_opargs = off_opargs;
  xi->off_paramreq = off_paramreq;
  xi->off_defslots = off_defslots;
  xi->off_loops = off_loops;
  xb = (XIBlock *)((char *)xi + off_blocks);
  xins = (XIInsn *)((char *)xi + off_insns);
  xph = (XIPhi *)((char *)xi + off_phis);
  xpa = (uint32_t *)((char *)xi + off_phiargs);
  xpr = (uint32_t *)((char *)xi + off_preds);
  xco = (XIConst *)((char *)xi + off_consts);
  xoa = (uint32_t *)((char *)xi + off_opargs);
  xds = (XIDefSlot *)((char *)xi + off_defslots);
  xlp = (XILoop *)((char *)xi + off_loops);
  xcs = (XICallSite *)((char *)xi + off_callsites);
  for (i = 0; i < nblocks; i++) {
    XIBlock *b = &xb[i];
    b->first_insn = rd_u32(&r);
    b->ninsns = rd_u32(&r);
    b->first_phi = rd_u32(&r);
    b->nphis = rd_u32(&r);
    b->first_pred = rd_u32(&r);
    b->npreds = rd_u32(&r);
    b->succ[0] = rd_u32(&r);
    b->succ[1] = rd_u32(&r);
    b->succ_pred[0] = rd_u32(&r);
    b->succ_pred[1] = rd_u32(&r);
    b->nsucc = rd_u32(&r);
  }
  for (i = 0; i < ninsns; i++) {
    XIInsn *in = &xins[i];
    in->op = rd_u32(&r);
    in->def = rd_u32(&r);
    in->a = rd_u32(&r);
    in->b = rd_u32(&r);
    in->imm = rd_u32(&r);
    in->srcpc = rd_u32(&r);
    in->line = (int32_t)rd_u32(&r);
  }
  for (i = 0; i < nphis; i++) {
    XIPhi *ph = &xph[i];
    ph->def = rd_u32(&r);
    ph->arg_first = rd_u32(&r);
    ph->nargs = rd_u32(&r);
    ph->slot = rd_u32(&r);
  }
  for (i = 0; i < nphiargs; i++) xpa[i] = rd_u32(&r);
  for (i = 0; i < npreds; i++) xpr[i] = rd_u32(&r);
  for (i = 0; i < nconsts; i++) {
    XIConst *c = &xco[i];
    uint32_t tag = rd_u32(&r);
    uint32_t idx = rd_u32(&r);
    uint64_t bits = rd_u64(&r);
    if (!r.ok || tag > (uint32_t)XI_C_STR) {
      lj_mem_free(G(L), xi, (size_t)total64);
      xserr(err, errsz, "bad XI blob constant");
      return 0;
    }
    c->tag = (uint8_t)tag;
    c->idx = idx;
    memcpy(&c->num, &bits, sizeof(bits));
  }
  for (i = 0; i < nopargs; i++) xoa[i] = rd_u32(&r);
  if (!r.ok) {
    lj_mem_free(G(L), xi, (size_t)total64);
    xserr(err, errsz, "truncated XI blob arrays");
    return 0;
  }
  for (i = 0; i < numparams; i++) {
    if (r.pos >= r.len) {
      lj_mem_free(G(L), xi, (size_t)total64);
      xserr(err, errsz, "truncated XI blob parameter guards");
      return 0;
    }
    xi_paramreq_mut(xi)[i] = r.p[r.pos++];
  }
  for (i = 0; i < ndefslots; i++) {
    xds[i].slot = rd_u32(&r);
    xds[i].nslots = rd_u32(&r);
  }
  for (i = 0; i < nloops; i++) {
    XILoop *lp = &xlp[i];
    lp->header = rd_u32(&r);
    lp->latch = rd_u32(&r);
    lp->loop_pc = rd_u32(&r);
    lp->entry_pc = rd_u32(&r);
    lp->flags = rd_u32(&r);
  }
  for (i = 0; i < ncallsites; i++) {
    XICallSite *cs = &xcs[i];
    cs->call_srcpc = rd_u32(&r);
    cs->ret_srcpc = rd_u32(&r);
    cs->nresults = rd_u32(&r);
    cs->nargs = rd_u32(&r);
    cs->effect_class = rd_u32(&r);
    cs->effect_commit_pc = rd_u32(&r);
    cs->reject_token = rd_u32(&r);
    cs->callee_version = rd_u32(&r);
    cs->callee_flags = rd_u32(&r);
    cs->callee_sizebc = rd_u32(&r);
    cs->callee_sizekgc = rd_u32(&r);
    cs->callee_numparams = rd_u32(&r);
    cs->callee_framesize = rd_u32(&r);
    cs->callee_fp = rd_u64(&r);
    cs->caller_uv_hash = rd_u64(&r);
  }
  if (!r.ok) {
    lj_mem_free(G(L), xi, (size_t)total64);
    xserr(err, errsz, "truncated XI blob metadata");
    return 0;
  }
  if (r.pos != payload_len) {
    lj_mem_free(G(L), xi, (size_t)total64);
    xserr(err, errsz, "XI blob trailing payload bytes");
    return 0;
  }
  if (!lj_xi_verify(L, pt, xi, err, errsz)) {
    lj_mem_free(G(L), xi, (size_t)total64);
    return 0;
  }
  lj_xi_update_flags(L, pt, xi);
  *out = xi;
  return 1;
}
