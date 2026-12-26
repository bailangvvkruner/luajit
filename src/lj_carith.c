/*
** C data arithmetic.
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
*/

#include "lj_obj.h"

#if LJ_HASFFI

#include "lj_gc.h"
#include "lj_err.h"
#include "lj_tab.h"
#include "lj_meta.h"
#include "lj_ir.h"
#include "lj_ctype.h"
#include "lj_cconv.h"
#include "lj_cdata.h"
#include "lj_carith.h"
#include "lj_strscan.h"

/* -- C data arithmetic --------------------------------------------------- */

/* Binary operands of an operator converted to ctypes. */
typedef struct CDArith {
  uint8_t *p[2];
  CType *ct[2];
} CDArith;

/* Check arguments for arithmetic metamethods. */
static int carith_checkarg(lua_State *L, CTState *cts, CDArith *ca)
{
  TValue *o = L->base;
  int ok = 1;
  MSize i;
  if (o+1 >= L->top)
    lj_err_argt(L, 1, LUA_TCDATA);
  for (i = 0; i < 2; i++, o++) {
    if (tviscdata(o)) {
      GCcdata *cd = cdataV(o);
      CTypeID id = (CTypeID)cd->ctypeid;
      CType *ct = ctype_raw(cts, id);
      uint8_t *p = (uint8_t *)cdataptr(cd);
      if (ctype_isptr(ct->info)) {
	p = (uint8_t *)cdata_getptr(p, ct->size);
	if (ctype_isref(ct->info)) ct = ctype_rawchild(cts, ct);
      } else if (ctype_isfunc(ct->info)) {
	CTypeID id0 = i ? ctype_typeid(cts, ca->ct[0]) : 0;
	p = (uint8_t *)*(void **)p;
	ct = ctype_get(cts,
	  lj_ctype_intern(cts, CTINFO(CT_PTR, CTALIGN_PTR|id), CTSIZE_PTR));
	if (i) {  /* cts->tab may have been reallocated. */
	  ca->ct[0] = ctype_get(cts, id0);
	}
      }
      if (ctype_isenum(ct->info)) ct = ctype_child(cts, ct);
      ca->ct[i] = ct;
      ca->p[i] = p;
    } else if (tvisint(o)) {
      ca->ct[i] = ctype_get(cts, CTID_INT32);
      ca->p[i] = (uint8_t *)&o->i;
    } else if (tvisnum(o)) {
      ca->ct[i] = ctype_get(cts, CTID_DOUBLE);
      ca->p[i] = (uint8_t *)&o->n;
    } else if (tvisnil(o)) {
      ca->ct[i] = ctype_get(cts, CTID_P_VOID);
      ca->p[i] = (uint8_t *)0;
    } else if (tvisstr(o)) {
      TValue *o2 = i == 0 ? o+1 : o-1;
      CType *ct = ctype_raw(cts, cdataV(o2)->ctypeid);
      ca->ct[i] = NULL;
      ca->p[i] = (uint8_t *)strVdata(o);
      ok = 0;
      if (ctype_isenum(ct->info)) {
	CTSize ofs;
	CType *cct = lj_ctype_getfield(cts, ct, strV(o), &ofs);
	if (cct && ctype_isconstval(cct->info)) {
	  ca->ct[i] = ctype_child(cts, cct);
	  ca->p[i] = (uint8_t *)&cct->size;  /* Assumes ct does not grow. */
	  ok = 1;
	} else {
	  ca->ct[1-i] = ct;  /* Use enum to improve error message. */
	  ca->p[1-i] = NULL;
	  break;
	}
      }
    } else {
      ca->ct[i] = NULL;
      ca->p[i] = (void *)(intptr_t)1;  /* To make it unequal. */
      ok = 0;
    }
  }
  return ok;
}

/* Pointer arithmetic. */
static int carith_ptr(lua_State *L, CTState *cts, CDArith *ca, MMS mm)
{
  CType *ctp = ca->ct[0];
  uint8_t *pp = ca->p[0];
  ptrdiff_t idx;
  CTSize sz;
  CTypeID id;
  GCcdata *cd;
  if (ctype_isptr(ctp->info) || ctype_isrefarray(ctp->info)) {
    if ((mm == MM_sub || mm == MM_eq || mm == MM_lt || mm == MM_le) &&
	(ctype_isptr(ca->ct[1]->info) || ctype_isrefarray(ca->ct[1]->info))) {
      uint8_t *pp2 = ca->p[1];
      if (mm == MM_eq) {  /* Pointer equality. Incompatible pointers are ok. */
	setboolV(L->top-1, (pp == pp2));
	return 1;
      }
      if (!lj_cconv_compatptr(cts, ctp, ca->ct[1], CCF_IGNQUAL))
	return 0;
      if (mm == MM_sub) {  /* Pointer difference. */
	intptr_t diff;
	sz = lj_ctype_size(cts, ctype_cid(ctp->info));  /* Element size. */
	if (sz == 0 || sz == CTSIZE_INVALID)
	  return 0;
	diff = ((intptr_t)pp - (intptr_t)pp2) / (int32_t)sz;
	/* All valid pointer differences on x64 are in (-2^47, +2^47),
	** which fits into a double without loss of precision.
	*/
	setintptrV(L->top-1, diff);
	return 1;
      } else if (mm == MM_lt) {  /* Pointer comparison (unsigned). */
	setboolV(L->top-1, ((uintptr_t)pp < (uintptr_t)pp2));
	return 1;
      } else {
	lj_assertL(mm == MM_le, "bad metamethod %d", mm);
	setboolV(L->top-1, ((uintptr_t)pp <= (uintptr_t)pp2));
	return 1;
      }
    }
    if (!((mm == MM_add || mm == MM_sub) && ctype_isnum(ca->ct[1]->info)))
      return 0;
    lj_cconv_ct_ct(cts, ctype_get(cts, CTID_INT_PSZ), ca->ct[1],
		   (uint8_t *)&idx, ca->p[1], 0);
    if (mm == MM_sub) idx = (ptrdiff_t)(~(uintptr_t)idx+1u);
  } else if (mm == MM_add && ctype_isnum(ctp->info) &&
      (ctype_isptr(ca->ct[1]->info) || ctype_isrefarray(ca->ct[1]->info))) {
    /* Swap pointer and index. */
    ctp = ca->ct[1]; pp = ca->p[1];
    lj_cconv_ct_ct(cts, ctype_get(cts, CTID_INT_PSZ), ca->ct[0],
		   (uint8_t *)&idx, ca->p[0], 0);
  } else {
    return 0;
  }
  sz = lj_ctype_size(cts, ctype_cid(ctp->info));  /* Element size. */
  if (sz == CTSIZE_INVALID)
    return 0;
  pp += idx*(int32_t)sz;  /* Compute pointer + index. */
  id = lj_ctype_intern(cts, CTINFO(CT_PTR, CTALIGN_PTR|ctype_cid(ctp->info)),
		       CTSIZE_PTR);
  cd = lj_cdata_new(cts, id, CTSIZE_PTR);
  *(uint8_t **)cdataptr(cd) = pp;
  setcdataV(L, L->top-1, cd);
  lj_gc_check(L);
  return 1;
}

/* 64 bit integer arithmetic. */
static int carith_int64(lua_State *L, CTState *cts, CDArith *ca, MMS mm)
{
  if (ctype_isnum(ca->ct[0]->info) && ca->ct[0]->size <= 8 &&
      ctype_isnum(ca->ct[1]->info) && ca->ct[1]->size <= 8) {
    CTypeID id = (((ca->ct[0]->info & CTF_UNSIGNED) && ca->ct[0]->size == 8) ||
		  ((ca->ct[1]->info & CTF_UNSIGNED) && ca->ct[1]->size == 8)) ?
		 CTID_UINT64 : CTID_INT64;
    CType *ct = ctype_get(cts, id);
    GCcdata *cd;
    uint64_t u0, u1, *up;
    lj_cconv_ct_ct(cts, ct, ca->ct[0], (uint8_t *)&u0, ca->p[0], 0);
    if (mm != MM_unm && mm != MM_bnot)
      lj_cconv_ct_ct(cts, ct, ca->ct[1], (uint8_t *)&u1, ca->p[1], 0);
    switch (mm) {
    case MM_eq:
      setboolV(L->top-1, (u0 == u1));
      return 1;
    case MM_lt:
      setboolV(L->top-1,
	       id == CTID_INT64 ? ((int64_t)u0 < (int64_t)u1) : (u0 < u1));
      return 1;
    case MM_le:
      setboolV(L->top-1,
	       id == CTID_INT64 ? ((int64_t)u0 <= (int64_t)u1) : (u0 <= u1));
      return 1;
    default: break;
    }
    cd = lj_cdata_new(cts, id, 8);
    up = (uint64_t *)cdataptr(cd);
    setcdataV(L, L->top-1, cd);
    switch (mm) {
    case MM_add: *up = u0 + u1; break;
    case MM_sub: *up = u0 - u1; break;
    case MM_mul: *up = u0 * u1; break;
    case MM_div:
      if (id == CTID_INT64)
	*up = (uint64_t)lj_carith_divi64((int64_t)u0, (int64_t)u1);
      else
	*up = lj_carith_divu64(u0, u1);
      break;
    case MM_mod:
      if (id == CTID_INT64)
	*up = (uint64_t)lj_carith_modi64((int64_t)u0, (int64_t)u1);
      else
	*up = lj_carith_modu64(u0, u1);
      break;
    case MM_pow:
      if (id == CTID_INT64)
	*up = (uint64_t)lj_carith_powi64((int64_t)u0, (int64_t)u1);
      else
	*up = lj_carith_powu64(u0, u1);
      break;
    case MM_unm: *up = ~u0+1u; break;
    case MM_idiv:
      if (id == CTID_INT64)
	*up = (uint64_t)lj_carith_idivi64((int64_t)u0, (int64_t)u1);
      else
	*up = lj_carith_idivu64(u0, u1);
      break;
    case MM_bnot: *up = ~u0; break;
    case MM_band: *up = u0 & u1; break;
    case MM_bor: *up = u0 | u1; break;
    case MM_bxor: *up = u0 ^ u1; break;
    case MM_shl: *up = lj_carith_shift64(u0, (int32_t)u1, 0); break;
    case MM_shr: *up = lj_carith_shift64(u0, (int32_t)u1, 1); break;
    case MM_sar: *up = lj_carith_shift64(u0, (int32_t)u1, 2); break;
    default:
      lj_assertL(0, "bad metamethod %d", mm);
      break;
    }
    lj_gc_check(L);
    return 1;
  }
  return 0;
}

/* -- 128 bit integer arithmetic ------------------------------------------ */

static void carith_load128(const uint8_t *p, uint64_t *lo, uint64_t *hi)
{
#if LJ_LE
  memcpy(lo, p, 8);
  memcpy(hi, p+8, 8);
#else
  memcpy(hi, p, 8);
  memcpy(lo, p+8, 8);
#endif
}

static void carith_store128(uint8_t *p, uint64_t lo, uint64_t hi)
{
#if LJ_LE
  memcpy(p, &lo, 8);
  memcpy(p+8, &hi, 8);
#else
  memcpy(p, &hi, 8);
  memcpy(p+8, &lo, 8);
#endif
}

static int carith_cmp128(uint64_t alo, uint64_t ahi,
			 uint64_t blo, uint64_t bhi, int isunsigned)
{
  if (!isunsigned) {
    int sa = (int)(ahi >> 63), sb = (int)(bhi >> 63);
    if (sa != sb) return sa ? -1 : 1;
  }
  if (ahi != bhi) return ahi < bhi ? -1 : 1;
  if (alo != blo) return alo < blo ? -1 : 1;
  return 0;
}

static void carith_mul128(uint64_t alo, uint64_t ahi,
			  uint64_t blo, uint64_t bhi,
			  uint64_t *rlo, uint64_t *rhi)
{
  uint32_t a[4], b[4], r[8];
  MSize i, j;
  a[0] = (uint32_t)alo; a[1] = (uint32_t)(alo >> 32);
  a[2] = (uint32_t)ahi; a[3] = (uint32_t)(ahi >> 32);
  b[0] = (uint32_t)blo; b[1] = (uint32_t)(blo >> 32);
  b[2] = (uint32_t)bhi; b[3] = (uint32_t)(bhi >> 32);
  memset(r, 0, sizeof(r));
  for (i = 0; i < 4; i++) {
    uint64_t carry = 0;
    for (j = 0; j < 4; j++) {
      uint64_t t = (uint64_t)r[i+j] + (uint64_t)a[i]*b[j] + carry;
      r[i+j] = (uint32_t)t;
      carry = t >> 32;
    }
    r[i+4] = (uint32_t)carry;
  }
  *rlo = (uint64_t)r[0] | ((uint64_t)r[1] << 32);
  *rhi = (uint64_t)r[2] | ((uint64_t)r[3] << 32);
}

static void carith_neg128(uint64_t *lop, uint64_t *hip)
{
  uint64_t lo = *lop, hi = *hip;
  *lop = 0 - lo;
  *hip = ~hi + (lo == 0 ? 1u : 0u);
}

static void carith_sub128(uint64_t *lop, uint64_t *hip,
			  uint64_t slo, uint64_t shi)
{
  uint64_t lo = *lop;
  *lop = lo - slo;
  *hip = *hip - shi - (lo < slo ? 1u : 0u);
}

static void carith_abs128(uint64_t lo, uint64_t hi,
			  uint64_t *alo, uint64_t *ahi, int *neg)
{
  int sign = (int)(hi >> 63);
  *alo = lo; *ahi = hi;
  if (sign) carith_neg128(alo, ahi);
  *neg = sign;
}

/* Portable unsigned 128 bit division by restoring long division. */
static void carith_divmod128(uint64_t alo, uint64_t ahi,
			     uint64_t blo, uint64_t bhi,
			     uint64_t *qlo, uint64_t *qhi,
			     uint64_t *rlo, uint64_t *rhi)
{
  uint64_t ql = 0, qh = 0, rl = 0, rh = 0;
  int i;
  lj_assertX((blo | bhi) != 0, "128 bit division by zero");
  for (i = 127; i >= 0; i--) {
    uint64_t bit = (i >= 64) ? ((ahi >> (i-64)) & 1u) : ((alo >> i) & 1u);
    uint64_t oldlo = rl;
    int carry = (int)(rh >> 63);
    rh = (rh << 1) | (oldlo >> 63);
    rl = (oldlo << 1) | bit;
    if (carry || carith_cmp128(rl, rh, blo, bhi, 1) >= 0) {
      carith_sub128(&rl, &rh, blo, bhi);
      if (i >= 64) qh |= ((uint64_t)1 << (i-64));
      else ql |= ((uint64_t)1 << i);
    }
  }
  *qlo = ql; *qhi = qh; *rlo = rl; *rhi = rh;
}

static void carith_shl128(uint64_t alo, uint64_t ahi, unsigned sh,
			  uint64_t *rlo, uint64_t *rhi)
{
  if (sh == 0) {
    *rlo = alo; *rhi = ahi;
  } else if (sh < 64) {
    *rlo = alo << sh;
    *rhi = (ahi << sh) | (alo >> (64-sh));
  } else {
    *rlo = 0;
    *rhi = alo << (sh-64);
  }
}

static void carith_shr128(uint64_t alo, uint64_t ahi, unsigned sh,
			  uint64_t *rlo, uint64_t *rhi)
{
  if (sh == 0) {
    *rlo = alo; *rhi = ahi;
  } else if (sh < 64) {
    *rlo = (alo >> sh) | (ahi << (64-sh));
    *rhi = ahi >> sh;
  } else {
    *rlo = ahi >> (sh-64);
    *rhi = 0;
  }
}

static void carith_sar128(uint64_t alo, uint64_t ahi, unsigned sh, int sign,
			  uint64_t *rlo, uint64_t *rhi)
{
  if (sh == 0) {
    *rlo = alo; *rhi = ahi;
  } else if (sh < 64) {
    uint64_t fill = sign ? (~(uint64_t)0 << (64-sh)) : 0;
    *rlo = (alo >> sh) | (ahi << (64-sh));
    *rhi = (ahi >> sh) | fill;
  } else {
    unsigned s = sh - 64;
    *rhi = sign ? ~(uint64_t)0 : 0;
    if (s == 0)
      *rlo = ahi;
    else
      *rlo = (ahi >> s) | (sign ? (~(uint64_t)0 << (64-s)) : 0);
  }
}

/* 128 bit integer arithmetic. */
static int carith_int128(lua_State *L, CTState *cts, CDArith *ca, MMS mm)
{
  CType *ct0 = ca->ct[0], *ct1 = ca->ct[1];
  CType *ct;
  CTypeID id;
  uint8_t a[16], b[16];
  uint64_t alo, ahi, blo, bhi, rlo, rhi;
  int isunsigned, cmp;
  if (!ctype_isnum(ct0->info) || !ctype_isnum(ct1->info))
    return 0;
  if (ct0->size != 16 && ct1->size != 16)
    return 0;
  if (ct0->size > 16 || ct1->size > 16)
    return 0;
  isunsigned = ((ct0->size == 16 && (ct0->info & CTF_UNSIGNED)) ||
		(ct1->size == 16 && (ct1->info & CTF_UNSIGNED))) != 0;
  id = isunsigned ? CTID_UINT128 : CTID_INT128;
  ct = ctype_get(cts, id);
  lj_cconv_ct_ct(cts, ct, ct0, a, ca->p[0], 0);
  if (mm != MM_unm && mm != MM_bnot) {
    ct = ctype_get(cts, id);
    lj_cconv_ct_ct(cts, ct, ct1, b, ca->p[1], 0);
    carith_load128(b, &blo, &bhi);
  } else {
    blo = bhi = 0;
  }
  carith_load128(a, &alo, &ahi);
  switch (mm) {
  case MM_eq:
    cmp = carith_cmp128(alo, ahi, blo, bhi, isunsigned);
    setboolV(L->top-1, cmp == 0);
    setboolV(&G(L)->tmptv2, cmp == 0);
    return 1;
  case MM_lt:
    cmp = carith_cmp128(alo, ahi, blo, bhi, isunsigned);
    setboolV(L->top-1, cmp < 0);
    setboolV(&G(L)->tmptv2, cmp < 0);
    return 1;
  case MM_le:
    cmp = carith_cmp128(alo, ahi, blo, bhi, isunsigned);
    setboolV(L->top-1, cmp <= 0);
    setboolV(&G(L)->tmptv2, cmp <= 0);
    return 1;
  case MM_add:
    rlo = alo + blo;
    rhi = ahi + bhi + (rlo < alo ? 1u : 0u);
    break;
  case MM_sub:
    rlo = alo - blo;
    rhi = ahi - bhi - (alo < blo ? 1u : 0u);
    break;
  case MM_mul:
    carith_mul128(alo, ahi, blo, bhi, &rlo, &rhi);
    break;
  case MM_unm:
    rlo = 0 - alo;
    rhi = ~ahi + (alo == 0 ? 1u : 0u);
    break;
  case MM_bnot:
    rlo = ~alo; rhi = ~ahi;
    break;
  case MM_band:
    rlo = alo & blo; rhi = ahi & bhi;
    break;
  case MM_bor:
    rlo = alo | blo; rhi = ahi | bhi;
    break;
  case MM_bxor:
    rlo = alo ^ blo; rhi = ahi ^ bhi;
    break;
  case MM_shl:
  case MM_shr:
  case MM_sar: {
    unsigned sh;
    if (bhi != 0 || blo >= 128)
      lj_err_caller(L, LJ_ERR_FFI_BADSHIFT);
    sh = (unsigned)blo;
    if (mm == MM_shl) {
      carith_shl128(alo, ahi, sh, &rlo, &rhi);
    } else if (mm == MM_shr || isunsigned) {
      carith_shr128(alo, ahi, sh, &rlo, &rhi);
    } else {
      carith_sar128(alo, ahi, sh, (int)(ahi >> 63), &rlo, &rhi);
    }
    break;
  }
  case MM_div:
  case MM_mod:
  case MM_idiv: {
    uint64_t qlo, qhi, mlo, mhi;
    if (blo == 0 && bhi == 0)
      lj_err_caller(L, LJ_ERR_FFI_DIVZERO);
    if (isunsigned) {
      carith_divmod128(alo, ahi, blo, bhi, &qlo, &qhi, &mlo, &mhi);
    } else {
      uint64_t al, ah, bl, bh;
      int aneg, bneg;
      carith_abs128(alo, ahi, &al, &ah, &aneg);
      carith_abs128(blo, bhi, &bl, &bh, &bneg);
      carith_divmod128(al, ah, bl, bh, &qlo, &qhi, &mlo, &mhi);
      if (aneg ^ bneg) carith_neg128(&qlo, &qhi);
      if (aneg) carith_neg128(&mlo, &mhi);
      if (mm == MM_idiv && (mlo != 0 || mhi != 0) && (aneg ^ bneg))
	carith_sub128(&qlo, &qhi, 1, 0);
    }
    if (mm == MM_mod) {
      rlo = mlo; rhi = mhi;
    } else {
      rlo = qlo; rhi = qhi;
    }
    break;
  }
  default:  /* NYI: pow for 128 bit integers. */
    return 0;
  }
  {
    CType *rct = ctype_get(cts, id);
    GCcdata *cd = lj_cdata_newx(cts, id, 16, rct->info);
    carith_store128(cdataptr(cd), rlo, rhi);
    setcdataV(L, L->top-1, cd);
    lj_gc_check(L);
  }
  return 1;
}

/* Handle ctype arithmetic metamethods. */
static int lj_carith_meta(lua_State *L, CTState *cts, CDArith *ca, MMS mm)
{
  cTValue *tv = NULL;
  if (tviscdata(L->base)) {
    CTypeID id = cdataV(L->base)->ctypeid;
    CType *ct = ctype_raw(cts, id);
    if (ctype_isptr(ct->info)) id = ctype_cid(ct->info);
    tv = lj_ctype_meta(cts, id, mm);
  }
  if (!tv && L->base+1 < L->top && tviscdata(L->base+1)) {
    CTypeID id = cdataV(L->base+1)->ctypeid;
    CType *ct = ctype_raw(cts, id);
    if (ctype_isptr(ct->info)) id = ctype_cid(ct->info);
    tv = lj_ctype_meta(cts, id, mm);
  }
  if (!tv) {
    const char *repr[2];
    int i, isenum = -1, isstr = -1;
    if (mm == MM_eq) {  /* Equality checks never raise an error. */
      int eq = ca->p[0] == ca->p[1];
      setboolV(L->top-1, eq);
      setboolV(&G(L)->tmptv2, eq);  /* Remember for trace recorder. */
      return 1;
    }
    for (i = 0; i < 2; i++) {
      if (ca->ct[i] && tviscdata(L->base+i)) {
	if (ctype_isenum(ca->ct[i]->info)) isenum = i;
	repr[i] = strdata(lj_ctype_repr(L, ctype_typeid(cts, ca->ct[i]), NULL));
      } else {
	if (tvisstr(&L->base[i])) isstr = i;
	repr[i] = lj_typename(&L->base[i]);
      }
    }
    if ((isenum ^ isstr) == 1)
      lj_err_callerv(L, LJ_ERR_FFI_BADCONV, repr[isstr], repr[isenum]);
    lj_err_callerv(L, mm == MM_len ? LJ_ERR_FFI_BADLEN :
		      mm == MM_concat ? LJ_ERR_FFI_BADCONCAT :
		      mm < MM_add ? LJ_ERR_FFI_BADCOMP : LJ_ERR_FFI_BADARITH,
		   repr[0], repr[1]);
  }
  return lj_meta_tailcall(L, tv);
}

/* Arithmetic operators for cdata. */
int lj_carith_op(lua_State *L, MMS mm)
{
  CTState *cts = ctype_cts(L);
  CDArith ca;
  if (carith_checkarg(L, cts, &ca) && mm != MM_len && mm != MM_concat) {
    if (carith_int64(L, cts, &ca, mm) ||
	carith_int128(L, cts, &ca, mm) ||
	carith_ptr(L, cts, &ca, mm)) {
      copyTV(L, &G(L)->tmptv2, L->top-1);  /* Remember for trace recorder. */
      return 1;
    }
  }
  return lj_carith_meta(L, cts, &ca, mm);
}

/* -- 64 bit bit operations helpers --------------------------------------- */

#if LJ_64
#define B64DEF(name) \
  static LJ_AINLINE uint64_t lj_carith_##name(uint64_t x, int32_t sh)
#else
/* Not inlined on 32 bit archs, since some of these are quite lengthy. */
#define B64DEF(name) \
  uint64_t LJ_NOINLINE lj_carith_##name(uint64_t x, int32_t sh)
#endif

B64DEF(shl64) { return x << (sh&63); }
B64DEF(shr64) { return x >> (sh&63); }
B64DEF(sar64) { return (uint64_t)((int64_t)x >> (sh&63)); }
B64DEF(rol64) { return lj_rol(x, (sh&63)); }
B64DEF(ror64) { return lj_ror(x, (sh&63)); }

#undef B64DEF

uint64_t lj_carith_shift64(uint64_t x, int32_t sh, int op)
{
  switch (op) {
  case IR_BSHL-IR_BSHL: x = lj_carith_shl64(x, sh); break;
  case IR_BSHR-IR_BSHL: x = lj_carith_shr64(x, sh); break;
  case IR_BSAR-IR_BSHL: x = lj_carith_sar64(x, sh); break;
  case IR_BROL-IR_BSHL: x = lj_carith_rol64(x, sh); break;
  case IR_BROR-IR_BSHL: x = lj_carith_ror64(x, sh); break;
  default:
    lj_assertX(0, "bad shift op %d", op);
    break;
  }
  return x;
}

/* Equivalent to lj_lib_checkbit(), but handles cdata. */
uint64_t lj_carith_check64(lua_State *L, int narg, CTypeID *id)
{
  TValue *o = L->base + narg-1;
  if (o >= L->top) {
  err:
    lj_err_argt(L, narg, LUA_TNUMBER);
  } else if (LJ_LIKELY(tvisnumber(o))) {
    /* Handled below. */
  } else if (tviscdata(o)) {
    CTState *cts = ctype_cts(L);
    uint8_t *sp = (uint8_t *)cdataptr(cdataV(o));
    CTypeID sid = cdataV(o)->ctypeid;
    CType *s = ctype_get(cts, sid);
    uint64_t x;
    if (ctype_isref(s->info)) {
      sp = *(void **)sp;
      sid = ctype_cid(s->info);
    }
    s = ctype_raw(cts, sid);
    if (ctype_isenum(s->info)) s = ctype_child(cts, s);
    if (ctype_isinteger(s->info) && s->size > 8)
      lj_err_callerv(L, LJ_ERR_FFI_BADCONV,
		     strdata(lj_ctype_repr(L, ctype_typeid(cts, s), NULL)),
		     "64 bit integer");
    if ((s->info & (CTMASK_NUM|CTF_BOOL|CTF_FP|CTF_UNSIGNED)) ==
	CTINFO(CT_NUM, CTF_UNSIGNED) && s->size == 8)
      *id = CTID_UINT64;  /* Use uint64_t, since it has the highest rank. */
    else if (!*id)
      *id = CTID_INT64;  /* Use int64_t, unless already set. */
    lj_cconv_ct_ct(cts, ctype_get(cts, *id), s,
		   (uint8_t *)&x, sp, CCF_ARG(narg));
    return x;
  } else if (!(tvisstr(o) && lj_strscan_number(strV(o), o))) {
    goto err;
  }
  if (LJ_LIKELY(tvisint(o))) {
    return (uint32_t)intV(o);
  } else {
    return (uint32_t)lj_num2bit(numV(o));
  }
}

/* Check bit operator arguments. No coercion from strings. */
uint64_t lj_carith_checkbit64(lua_State *L, cTValue *o, CTypeID *id)
{
  if (tviscdata(o)) {
    CTState *cts = ctype_cts(L);
    uint8_t *sp = (uint8_t *)cdataptr(cdataV(o));
    CTypeID sid = cdataV(o)->ctypeid;
    CType *s = ctype_get(cts, sid);
    uint64_t x;
    if (ctype_isref(s->info)) {
      sp = *(void **)sp;
      sid = ctype_cid(s->info);
    }
    s = ctype_raw(cts, sid);
    if (ctype_isenum(s->info)) s = ctype_child(cts, s);
    if (ctype_isinteger(s->info) && s->size > 8)
      lj_err_callerv(L, LJ_ERR_FFI_BADCONV,
		     strdata(lj_ctype_repr(L, ctype_typeid(cts, s), NULL)),
		     "64 bit integer");
    if ((s->info & (CTMASK_NUM|CTF_BOOL|CTF_FP|CTF_UNSIGNED)) ==
	CTINFO(CT_NUM, CTF_UNSIGNED) && s->size == 8)
      *id = CTID_UINT64;  /* Use uint64_t, since it has the highest rank. */
    else if (!*id)
      *id = CTID_INT64;  /* Use int64_t, unless already set. */
    lj_cconv_ct_ct(cts, ctype_get(cts, *id), s,
		   (uint8_t *)&x, sp, 0);
    return x;
  } else if (LJ_LIKELY(tvisint(o))) {
    return (uint64_t)intV(o);  /* Sign-extended. */
  } else {
    if (!tvisnum(o)) lj_err_optype(L, o, LJ_ERR_OPARITH);
    return (uint64_t)lj_num2bit(numV(o));  /* Sign-extended. */
  }
}

/* Check whether an operand is usable for built-in 64 bit bitops. */
int lj_carith_canbit64(lua_State *L, cTValue *o)
{
  if (tvisnumber(o)) return 1;
  if (tviscdata(o)) {
    CTState *cts = ctype_cts(L);
    GCcdata *cd = cdataV(o);
    CTypeID sid = cd->ctypeid;
    CType *s = ctype_get(cts, sid);
    if (ctype_isref(s->info)) {
      sid = ctype_cid(s->info);
      s = ctype_get(cts, sid);
    }
    s = ctype_raw(cts, sid);
    if (ctype_isenum(s->info)) s = ctype_child(cts, s);
    /* Only types actually representable by the 64 bit fast path. 128 bit
    ** integers must go through lj_carith_op/metamethod dispatch so they
    ** never silently truncate or corrupt the VM stack on error.
    */
    return (ctype_isnum(s->info) || ctype_isbool(s->info)) &&
	   !(ctype_isinteger(s->info) && s->size > 8);
  }
  return 0;
}

/* -- 64 bit integer arithmetic helpers ----------------------------------- */

#if LJ_32 && LJ_HASJIT
/* Signed/unsigned 64 bit multiplication. */
int64_t lj_carith_mul64(int64_t a, int64_t b)
{
  return a * b;
}
#endif

/* Unsigned 64 bit division. */
uint64_t lj_carith_divu64(uint64_t a, uint64_t b)
{
  if (b == 0) return U64x(80000000,00000000);
  return a / b;
}

/* Signed 64 bit division. */
int64_t lj_carith_divi64(int64_t a, int64_t b)
{
  if (b == 0 || (a == (int64_t)U64x(80000000,00000000) && b == -1))
    return U64x(80000000,00000000);
  return a / b;
}

/* Unsigned 64 bit floor division. */
uint64_t lj_carith_idivu64(uint64_t a, uint64_t b)
{
  if (b == 0) return U64x(80000000,00000000);
  return a / b;
}

/* Signed 64 bit floor division. */
int64_t lj_carith_idivi64(int64_t a, int64_t b)
{
  int64_t q, r;
  if (b == 0 || (a == (int64_t)U64x(80000000,00000000) && b == -1))
    return (int64_t)U64x(80000000,00000000);
  q = a / b;
  r = a % b;
  if (r != 0 && ((a ^ b) < 0)) q--;
  return q;
}

/* Unsigned 64 bit modulo. */
uint64_t lj_carith_modu64(uint64_t a, uint64_t b)
{
  if (b == 0) return U64x(80000000,00000000);
  return a % b;
}

/* Signed 64 bit modulo. */
int64_t lj_carith_modi64(int64_t a, int64_t b)
{
  if (b == 0) return U64x(80000000,00000000);
  if (a == (int64_t)U64x(80000000,00000000) && b == -1) return 0;
  return a % b;
}

/* Unsigned 64 bit x^k. */
uint64_t lj_carith_powu64(uint64_t x, uint64_t k)
{
  uint64_t y;
  if (k == 0)
    return 1;
  for (; (k & 1) == 0; k >>= 1) x *= x;
  y = x;
  if ((k >>= 1) != 0) {
    for (;;) {
      x *= x;
      if (k == 1) break;
      if (k & 1) y *= x;
      k >>= 1;
    }
    y *= x;
  }
  return y;
}

/* Signed 64 bit x^k. */
int64_t lj_carith_powi64(int64_t x, int64_t k)
{
  if (k == 0)
    return 1;
  if (k < 0) {
    if (x == 0)
      return U64x(7fffffff,ffffffff);
    else if (x == 1)
      return 1;
    else if (x == -1)
      return (k & 1) ? -1 : 1;
    else
      return 0;
  }
  return (int64_t)lj_carith_powu64((uint64_t)x, (uint64_t)k);
}

#endif
