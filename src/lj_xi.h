/*
** XI-SSA: per-function CFG-SSA IR for LuaJIT v3 (M2 subset).
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Sidecar immutable IR attached to a GCproto. The IR contains no GC
** pointers; string/table-template constants are referenced by integer
** index into the owning prototype's GC constant table. Runtime values
** live in GC-visible Lua stack TValue slots.
*/

#ifndef _LJ_XI_H
#define _LJ_XI_H

#include "lj_obj.h"

#define LXIR_MAGIC		0x58495231u	/* "XIR1" */
#define LXIR_VERSION_V4		4u
#define LXIR_VERSION_V5		5u
#define LXIR_VERSION_V6		6u
#define LXIR_VERSION_V7		7u
#define LXIR_VERSION		LXIR_VERSION_V4
#define XI_NO_EFFECT_PC		0xffffffffu

/* Explicit pre-effect reject tokens (never silent fallback/blacklist). */
enum {
  XI_CF_REJ_NONE = 0,
  XI_CF_REJ_PROTO_FLAGS,
  XI_CF_REJ_VARARG,
  XI_CF_REJ_FFI,
  XI_CF_REJ_CALLM,
  XI_CF_REJ_CALLT,
  XI_CF_REJ_TAILCALL,
  XI_CF_REJ_METAMETHOD,
  XI_CF_REJ_ALLOC,
  XI_CF_REJ_WEAK_GC,
  XI_CF_REJ_RECURSION,
  XI_CF_REJ_STACK_OVERFLOW,
  XI_CF_REJ_CLOSURE_SWAP,
  XI_CF_REJ_UPVALUEJOIN,
  XI_CF_REJ_NARGS_CHANGE,
  XI_CF_REJ_MULTI_CALL,
  XI_CF_REJ_SHAPE,
  XI_CF_REJ_NOT_LOOP,
  XI_CF_REJ_CALLEE_SIDECAR,
  XI_CF_REJ_CALLEE_UNVERIFIED
};

/* Conservative M0/M1/M2 limits. */
#define LXIR_MAX_BLOCKS		2048u
#define LXIR_MAX_INSNS		32768u
#define LXIR_MAX_DEFS		65536u
#define LXIR_MAX_PHIS		16384u
#define LXIR_MAX_CONSTS		32768u
#define LXIR_MAX_PHIARGS	131072u
#define LXIR_MAX_PREDS		8192u
#define LXIR_MAX_BCINS		32768u
#define LXIR_MAX_OPARGS		131072u
#define LXIR_MAX_LOOPS		4096u
#define LXIR_MAX_CALLSITES	8u

#define XI_NODEF		0xffffffffu
#define XI_NOSLOT		0xffffu

/* Constant tags embedded in constants. XI_C_STR references a GCstr by
** its integer index in the owning prototype's GC constant table (no GC
** pointers are stored in the IR).
*/
enum {
  XI_C_NIL = 0,
  XI_C_FALSE = 1,
  XI_C_TRUE = 2,
  XI_C_NUM = 3,
  XI_C_STR = 4
};

/* BC_TNEW D field: hbits << 11 | asize. asize 0x7ff encodes 0x801. */
#define XI_TNEW_ASIZE(d)	\
  ((((d) & 0x7ffu) == 0x7ffu) ? 0x801u : ((d) & 0x7ffu))
#define XI_TNEW_HBITS(d)	((d) >> 11)

/* Non-negative KGc index -> GC object rooted by the owning prototype. */
static LJ_AINLINE GCobj *xi_kgc(GCproto *pt, uint32_t idx)
{
  return proto_kgc(pt, ~(ptrdiff_t)idx);
}

/* SSA instruction opcodes. */
typedef enum {
  XI_OP_PARAM = 0,	/* entry parameter, imm = slot index */
  XI_OP_CONST,		/* scalar/string constant, imm = constant index */
  XI_OP_MOV,		/* a = src */
  XI_OP_TNEW,		/* local table, imm = BC_TNEW D encoding */
  XI_OP_TDUP,		/* local table copy, imm = proto KGc table index */
  XI_OP_TGETV,		/* a = rawget(a, b) */
  XI_OP_TGETS,		/* a = rawget(a, string const imm) */
  XI_OP_TGETB,		/* a = rawget(a, byte key imm) */
  XI_OP_TSETV,		/* rawset(a, b, value imm); no def */
  XI_OP_TSETS,		/* rawset(a, string const imm, b); no def */
  XI_OP_TSETB,		/* rawset(a, byte key imm, b); no def */
  XI_OP_ADD,		/* a = a + b */
  XI_OP_SUB,
  XI_OP_MUL,
  XI_OP_DIV,
  XI_OP_MOD,
  XI_OP_UNM,		/* a = -a */
  XI_OP_EQ,		/* a = (a == b) */
  XI_OP_NE,
  XI_OP_LT,
  XI_OP_LE,
  XI_OP_GT,
  XI_OP_GE,
  XI_OP_NOT,		/* a = not a (boolean) */
  XI_OP_GETUPVAL,	/* def = upvalue[imm] (any TValue) */
  XI_OP_CALL,		/* optional def; callee a, args opargs[b..b+imm) */
  XI_OP_RETN,		/* return opargs[a..a+imm), imm = nresults >= 2 */
  XI_OP_BR,		/* unconditional branch (block succ[0]) */
  XI_OP_BRTRUE,		/* branch to succ[0] if a is truthy, else succ[1] */
  XI_OP_BRFALSE,	/* branch to succ[0] if a is falsey, else succ[1] */
  XI_OP_RET0,
  XI_OP_RET1,		/* return a */
  XI_OP_SETUPVAL,	/* upvalue[imm] = value a; no def */
  XI_OP_LEN,		/* M12-S2 v6: a=#b; def = result; b = source register D */
  XI_OP_CAT,		/* M12-S2 v6: a=opargs index; b=RB; imm=n; def = result */
  XI_OP_BOUNDARY,	/* M13-S1 v7: imm=exact BC opcode; block exit handoff */
  XI_OP__MAX
} XIOp;

typedef struct XIConst {
  uint8_t tag;
  uint8_t pad[3];
  uint32_t idx;		/* XI_C_STR: proto KGc index; else 0 */
  lua_Number num;
} XIConst;

typedef struct XIBlock {
  uint32_t first_insn;
  uint32_t ninsns;
  uint32_t first_phi;
  uint32_t nphis;
  uint32_t first_pred;
  uint32_t npreds;
  uint32_t succ[2];
  uint32_t succ_pred[2];
  uint32_t nsucc;
} XIBlock;

/* Definition -> bytecode slot mapping (v4). One entry per SSA def.
** Temp defs use slot=XI_NOSLOT and nslots=0. Destination defs use a
** contiguous slot range [slot, slot+nslots). KNIL/entry-nil spans are
** represented with nslots > 1.
*/
typedef struct XIDefSlot {
  uint32_t slot;
  uint32_t nslots;
} XIDefSlot;

/* Natural loop metadata (v4). One entry per natural loop, ordered by
** the block id of its latch/backedge source.
*/
typedef struct XILoop {
  uint32_t header;	/* natural loop header block id */
  uint32_t latch;	/* backedge source block id */
  uint32_t loop_pc;	/* bytecode PC of BC_LOOP */
  uint32_t entry_pc;	/* loop_pc + 1 (body/header entry PC) */
  uint32_t flags;	/* XI_LOOP_* flags */
} XILoop;

#define XI_LOOP_SIMPLE	1u	/* closed M3/M4 two-block header+latch loop */
#define XI_LOOP_BODY_CFG	2u	/* M5 single natural loop, acyclic interior CFG */

typedef struct XIPhi {
  uint32_t def;
  uint32_t arg_first;	/* index into phi args */
  uint32_t nargs;
  uint32_t slot;	/* bytecode slot (for diagnostics/verification) */
} XIPhi;

typedef struct XIInsn {
  uint32_t op;
  uint32_t def;		/* definition id or XI_NODEF */
  uint32_t a;
  uint32_t b;
  uint32_t imm;
  uint32_t srcpc;	/* bytecode PC (source map) */
  int32_t line;		/* source line (source map) */
} XIInsn;

typedef struct LXIR {
  uint32_t magic;
  uint16_t version;
  uint16_t flags;
  uint32_t size;	/* total allocation size in bytes */
  uint32_t numparams;
  uint32_t framesize;
  uint32_t proto_sizebc;
  uint32_t proto_sizekgc;	/* owning proto KGc count (for IR checks) */
  uint32_t entry;	/* entry block (0) */
  uint32_t nblocks;
  uint32_t ninsns;
  uint32_t nphis;
  uint32_t nphiargs;
  uint32_t npreds;
  uint32_t nconsts;
  uint32_t ndefs;
  uint32_t nopargs;
  uint32_t ndefslots;
  uint32_t nloops;
  uint32_t off_blocks;
  uint32_t off_insns;
  uint32_t off_phis;
  uint32_t off_phiargs;
  uint32_t off_preds;
  uint32_t off_consts;
  uint32_t off_opargs;	/* uint32_t[nopargs] CALL/RETN operand defs */
  uint32_t off_paramreq;	/* uint8_t[numparams] entry guard bits */
  uint32_t off_defslots;	/* XIDefSlot[ndefslots] def -> slot map */
  uint32_t off_loops;		/* XILoop[nloops] natural loop metadata */
  uint32_t ncallsites;		/* v5 XICallSite rows; 0 for v4/callee */
  uint32_t off_callsites;		/* XICallSite[ncallsites] (v5) */
} LXIR;

/* Entry parameter guard bits. */
#define XI_PREQ_NUM	1u	/* parameter must be a Lua number */
#define XI_PREQ_TAB	2u	/* parameter must be table with no metatable */

/* v5 call-site sidecar row. Only integer metadata and a prototype
** fingerprint are stored; no GC pointers or raw machine code are present.
** Fixed-result single-level Lua calls only in S1 (nresults=1, nargs>=1).
*/
typedef struct XICallSite {
  uint32_t call_srcpc;
  uint32_t ret_srcpc;
  uint32_t nresults;
  uint32_t nargs;
  uint32_t effect_class;
  uint32_t effect_commit_pc;
  uint32_t reject_token;
  uint32_t callee_version;
  uint32_t callee_flags;
  uint32_t callee_sizebc;
  uint32_t callee_sizekgc;
  uint32_t callee_numparams;
  uint32_t callee_framesize;
  uint64_t callee_fp;
  uint64_t caller_uv_hash;	/* opaque binding hash; no raw GC pointer */
} XICallSite;

#define XI_CF_FX_NONE		0u
#define XI_CF_FX_TABLE_STORE	1u

typedef struct XICallFrameReq {
  uint32_t has_callsite;
  uint32_t call_srcpc;
  uint32_t ret_srcpc;
  uint32_t nresults;
  uint32_t nargs;
  uint32_t effect_class;
  uint32_t effect_commit_pc;
  uint32_t reject_token;
  uint32_t callee_version;
  uint32_t callee_flags;
  uint32_t callee_sizebc;
  uint32_t callee_sizekgc;
  uint32_t callee_numparams;
  uint32_t callee_framesize;
  uint64_t callee_fp;
  uint64_t caller_uv_hash;
} XICallFrameReq;

/* LXIR flags (transient, recomputed on verify/deserialize; not serialized). */
#define XI_F_JIT_ELIGIBLE	1u	/* closed M6 table-store scalar loop JIT shape */
/* M6 parameter-table store shape: JIT-eligible and accepted only by the M6
** JIT verifier/lowering mode; the M2 runtime rejects this transient bit before
** any effect (safe original-bytecode fallback), and it is never serialized.
*/
#define XI_F_M6_PARAM_STORE	2u
#define XI_F_CALLFRAME		4u
/* M11 runtime-only whole-function entry opt-in marker. Never serialized and
** never trusted from a blob; only set in memory together with a live XIM11Meta
** registry entry. Legacy v4/v5 verifier/API behavior is unchanged when clear.
*/
#define XI_F_M11_ENTRY		8u
/* M11 verifier-only sidecar provenance allowance. Set in memory only after a
** successful M11 compile/opt-in, never serialized and never trusted from a
** blob. Successful preload clears XI_F_M11_ENTRY and its registry; this bit
** may remain solely so the existing in-memory sidecar remains verifiable for
** byte-identical re-dump. It never activates M11 entry execution.
*/
#define XI_F_M11_VERIFIED	16u
/* M11-S2 runtime-only whole-function entry opt-in marker. Distinct from the
** M11-S1 marker/registry mode; never serialized and never trusted from a
** blob; only set together with a live M11-S2 metadata registry entry.
*/
#define XI_F_M11S2_ENTRY	32u
/* M11-S2 verifier-only sidecar provenance allowance. Set in memory only after
** a successful S2 compile/opt-in, never serialized and never trusted from a
** blob. Successful preload clears XI_F_M11S2_ENTRY (and S1 entry if present)
** and its registry; this bit may remain solely so an in-memory S2 sidecar can
** still be re-dumped byte-identically. It never activates entry execution.
*/
#define XI_F_M11S2_VERIFIED	64u
/* M12-S1 runtime-only whole-function entry opt-in marker. Distinct from both
** M11 markers; never serialized and never trusted from a blob; only set
** together with a live M12 metadata registry entry.
*/
#define XI_F_M12S1_ENTRY	128u
/* M12-S1 verifier-only sidecar provenance allowance. Set in memory only after
** a successful M12-S1 compile/opt-in, never serialized and never trusted from
** a blob. Successful preload clears XI_F_M12S1_ENTRY (and all other runtime
** entry markers) and the M12 registry; this bit may remain solely so an
** in-memory M12 sidecar can still be re-dumped byte-identically. It never
** activates entry execution.
*/
#define XI_F_M12S1_VERIFIED	256u
/* M12-S2 runtime-only whole-function entry opt-in marker. Distinct from all
** M11/M12-S1 markers; never serialized and never trusted from a blob; only set
** together with a live M12-S2 metadata registry entry.
*/
#define XI_F_M12S2_ENTRY	512u
/* M12-S2 verifier-only sidecar provenance allowance. Set in memory only after
** a successful M12-S2 opt-in, never serialized and never trusted from a blob.
** Successful preload clears XI_F_M12S2_ENTRY and its registry; this bit may
** remain solely so an in-memory M12-S2 sidecar can still be re-dumped
** byte-identically. It never activates entry execution.
*/
#define XI_F_M12S2_VERIFIED	1024u

/* M13-S1 v7 runtime-only entry/provenance bits. Never serialized; VERIFIED is
** inert and cannot activate entry execution after preload clears ENTRY. */
#define XI_F_M13S1_ENTRY	2048u
#define XI_F_M13S1_VERIFIED	4096u

/* -- M11-S1 / M11-S2 verifier-derived per-frame metadata (runtime only). -- */
#define XI_M11_META_MAGIC	0x4d31314du	/* "M11M" */
#define XI_M11S2_META_MAGIC	0x4d53324du	/* "MS2M" */
#define XI_M11_MAX_DEFS		1024u
#define XI_M11_MAX_PHIS		256u

/* Conservative per-op pre-effect guard sets (derived/verified statically). */
#define XI_M11_G_NUM		0x0001u	/* operands must be numbers */
#define XI_M11_G_KEY		0x0002u	/* dynamic key primitive/non-NaN */
#define XI_M11_G_TAB		0x0004u	/* base must be a table */
#define XI_M11_G_META		0x0008u	/* table must have no metatable */
#define XI_M11_G_EXIST		0x0010u	/* store target slot must already exist */
#define XI_M11_G_PRIM		0x0020u	/* equality operands must be primitives */
#define XI_M11_G_STR		0x0040u	/* validated string constant/key index */
#define XI_M11_G_STRKEY		0x0080u	/* dynamic key guard admits strings */
#define XI_M11_G_STRCMP		0x0100u	/* ordered operands: both numbers or both strings */
#define XI_M11_G_SCALARVAL	0x0200u	/* table store value: numeric/boolean/nil scalar */
#define XI_M11_G_UPVAL		0x0400u	/* validated read-only upvalue index */

#define XI_M11_FX_NONE		0u
#define XI_M11_FX_TABLE_STORE	1u	/* existing-slot raw write */
#define XI_M11_FX_RETURN	2u		/* official bytecode RET resume */

typedef struct XIM11OpMeta {
  uint32_t srcpc;		/* exact source bytecode PC */
  uint32_t resume_pc;		/* legal exact-PC pre-effect resume */
  uint32_t commit_pc;		/* source PC after committed effect */
  uint16_t guard_mask;		/* XI_M11_G_* verified pre-effect guards */
  uint8_t effect_class;		/* XI_M11_FX_* */
  uint8_t op;			/* mirrored XI_OP_* for fail-closed check */
} XIM11OpMeta;

typedef struct XIM11Meta {
  uint32_t magic;		/* XI_M11_META_MAGIC */
  uint32_t total_size;		/* allocation size for lj_mem_free */
  uint32_t ninsns;		/* XIM11OpMeta[xi->ninsns] follows */
  uint32_t ndefs;		/* <= XI_M11_MAX_DEFS */
  uint32_t framesize;		/* <= 255 slot frame */
  uint32_t numparams;
  uint32_t nblocks;
  uint32_t neffects;		/* committed effect ledger count */
  uint32_t first_effect_commit_pc;
  uint64_t live_mask[4];	/* conservative verified live-slot set */
} XIM11Meta;

static LJ_AINLINE XIM11OpMeta *xi_m11_ops(XIM11Meta *m)
{
  return (XIM11OpMeta *)((char *)m + sizeof(XIM11Meta));
}

/* -- M12-S1 verifier-derived per-frame metadata (runtime only). --------- */
#define XI_M12_META_MAGIC	0x4d31324du	/* "M12M" */
#define XI_M12_MAX_DEFS		XI_M11_MAX_DEFS
#define XI_M12_MAX_PHIS		XI_M11_MAX_PHIS

/* Conservative per-op pre-effect guard sets (derived/verified statically). */
#define XI_M12_G_NUM		0x0001u	/* operands must be numbers */
#define XI_M12_G_KEY		0x0002u	/* dynamic key primitive/non-NaN */
#define XI_M12_G_TAB		0x0004u	/* base must be a table */
#define XI_M12_G_META	0x0008u	/* table must have no metatable/weak mode */
#define XI_M12_G_PRIM		0x0020u	/* equality operands must be primitives */
#define XI_M12_G_STR		0x0040u	/* validated string constant/key index */
#define XI_M12_G_STRKEY	0x0080u	/* dynamic key guard admits strings */
#define XI_M12_G_STRCMP	0x0100u	/* ordered operands: both numbers or both strings */
#define XI_M12_G_UPVAL	0x0400u	/* validated read-only upvalue index */
#define XI_M12_G_STOREVAL	0x0800u	/* store value nil/bool/number/string/table */
#define XI_M12_G_ALLOC_GATE	0x1000u	/* allocation GC/threshold/def guard */
#define XI_M12_G_STORE_GATE	0x2000u	/* store GC/barrier-state/key/value guard */

#define XI_M12_FX_NONE		0u
#define XI_M12_FX_TABLE_STORE	1u	/* raw table store (new/grow/rehash allowed) */
#define XI_M12_FX_RETURN		2u	/* official bytecode RET resume */
#define XI_M12_FX_ALLOC		3u	/* official TNEW/TDUP allocation */

typedef struct XIM12OpMeta {
  uint32_t srcpc;		/* exact source bytecode PC */
  uint32_t resume_pc;		/* legal exact-PC pre-effect resume */
  uint32_t commit_pc;		/* source PC after committed effect */
  uint16_t guard_mask;		/* XI_M12_G_* verified pre-effect guards */
  uint8_t effect_class;		/* XI_M12_FX_* */
  uint8_t op;			/* mirrored XI_OP_* for fail-closed check */
} XIM12OpMeta;

typedef struct XIM12Meta {
  uint32_t magic;		/* XI_M12_META_MAGIC */
  uint32_t total_size;		/* allocation size for lj_mem_free */
  uint32_t ninsns;		/* XIM12OpMeta[xi->ninsns] follows */
  uint32_t ndefs;		/* <= XI_M12_MAX_DEFS */
  uint32_t framesize;		/* <= 255 slot frame */
  uint32_t numparams;
  uint32_t nblocks;
  uint32_t neffects;		/* committed alloc/store ledger count */
  uint32_t first_effect_commit_pc;
  uint64_t live_mask[4];	/* conservative verified live-slot set */
} XIM12Meta;

static LJ_AINLINE XIM12OpMeta *xi_m12_ops(XIM12Meta *m)
{
  return (XIM12OpMeta *)((char *)m + sizeof(XIM12Meta));
}

/* -- M12-S2 verifier-derived per-frame metadata (runtime only). --------- */
#define XI_M12S2_META_MAGIC	0x4d53334du	/* "MS3M" */
#define XI_M12S2_MAX_DEFS	XI_M12_MAX_DEFS
#define XI_M12S2_MAX_PHIS	XI_M12_MAX_PHIS

/* Conservative per-op pre-effect guard sets (derived/verified statically). */
#define XI_M12S2_G_NUM		0x0001u	/* operands must be numbers */
#define XI_M12S2_G_KEY		0x0002u	/* dynamic key primitive/non-NaN */
#define XI_M12S2_G_TAB		0x0004u	/* base must be a table */
#define XI_M12S2_G_META		0x0008u	/* table must have no metatable */
#define XI_M12S2_G_PRIM		0x0020u	/* equality operands must be primitives */
#define XI_M12S2_G_STR		0x0040u	/* validated string constant/key index */
#define XI_M12S2_G_STRKEY	0x0080u	/* dynamic key guard admits strings */
#define XI_M12S2_G_STRCMP	0x0100u	/* ordered operands: both numbers or both strings */
#define XI_M12S2_G_UPVAL	0x0400u	/* validated read-only upvalue index */
#define XI_M12S2_G_LEN		0x4000u	/* LEN string/table-no-metatable guard */
#define XI_M12S2_G_CAT		0x8000u	/* CAT bounded official fast-path guards */

#define XI_M12S2_FX_NONE	0u
#define XI_M12S2_FX_RETURN	1u	/* official bytecode RET resume */
#define XI_M12S2_FX_CAT	2u	/* guarded official CAT fast-path commit */

typedef struct XIM12S2OpMeta {
  uint32_t srcpc;		/* exact source bytecode PC */
  uint32_t resume_pc;		/* legal exact-PC pre-effect resume */
  uint32_t commit_pc;		/* source PC after committed effect */
  uint16_t guard_mask;		/* XI_M12S2_G_* verified pre-effect guards */
  uint8_t effect_class;		/* XI_M12S2_FX_* */
  uint8_t op;			/* mirrored XI_OP_* for fail-closed check */
} XIM12S2OpMeta;

typedef struct XIM12S2Meta {
  uint32_t magic;		/* XI_M12S2_META_MAGIC */
  uint32_t total_size;		/* allocation size for lj_mem_free */
  uint32_t ninsns;		/* XIM12S2OpMeta[xi->ninsns] follows */
  uint32_t ndefs;		/* <= XI_M12S2_MAX_DEFS */
  uint32_t framesize;		/* <= 255 slot frame */
  uint32_t numparams;
  uint32_t nblocks;
  uint32_t neffects;		/* committed CAT effect ledger count (LEN pure) */
  uint32_t first_effect_commit_pc;
  uint64_t live_mask[4];	/* conservative verified live-slot set */
} XIM12S2Meta;

static LJ_AINLINE XIM12S2OpMeta *xi_m12s2_ops(XIM12S2Meta *m)
{
  return (XIM12S2OpMeta *)((char *)m + sizeof(XIM12S2Meta));
}

/* -- M13-S1 v7 exact-PC prefix boundary metadata (runtime only). --------- */
#define XI_M13S1_META_MAGIC	0x4d31334du	/* "M13M" */
#define XI_M13S1_MAX_DEFS	XI_M12_MAX_DEFS
#define XI_M13S1_MAX_PHIS	XI_M12_MAX_PHIS

#define XI_M13S1_BK_NONE	0u
#define XI_M13S1_BK_CALL	1u	/* CALL/CALLM/CALLT/CALLMT */
#define XI_M13S1_BK_VARARG	2u	/* VARG */
#define XI_M13S1_BK_UPWRITE	3u	/* USETV/USETS/USETN/USETP */
#define XI_M13S1_BK_RETURN	4u	/* RET/RET0/RET1/RETM */
#define XI_M13S1_BK_OTHER	5u	/* TNEW/TDUP/TSETV/TSETS/TSETB/CAT */
#define XI_M13S1_BK_TAILCALL	6u	/* CALLT/CALLMT tail-call exits */

#define XI_M13S1_FX_NONE	0u
#define XI_M13S1_FX_BOUNDARY	1u	/* official-VM boundary handoff only */

/* Explicit per-instruction effect/boundary ledger. Boundary entries are block
** exits; srcpc is the exact boundary instruction PC, continuation_pc is the
** official bytecode continuation PC (srcpc+1) for non-tail boundaries and 0
** for tail-call/return exits. Dynamic/opaque argument or result ranges use
** XI_NODEF sentinels and have no LXIR successor; boundary dominance is
** required before LXIR can execute any prefix. No LXIR successor exists at a
** boundary, so official VM owns all results and continuation semantics.
*/
typedef struct XIM13S1OpMeta {
  uint32_t srcpc;
  uint32_t resume_pc;
  uint32_t span;
  uint32_t arg_first;
  uint32_t arg_count;
  uint32_t result_first;
  uint32_t result_count;
  uint32_t continuation_pc;
  uint16_t guard_mask;
  uint8_t effect_class;
  uint8_t boundary_kind;
  uint8_t op;
  uint8_t pad[3];
} XIM13S1OpMeta;

typedef struct XIM13S1Meta {
  uint32_t magic;
  uint32_t total_size;
  uint32_t ninsns;
  uint32_t ndefs;
  uint32_t framesize;
  uint32_t numparams;
  uint32_t nblocks;
  uint32_t neffects;
  uint32_t first_effect_commit_pc;
  uint8_t vararg;
  uint8_t pad[3];
  uint64_t live_mask[4];
} XIM13S1Meta;

static LJ_AINLINE XIM13S1OpMeta *xi_m13s1_ops(XIM13S1Meta *m)
{
  return (XIM13S1OpMeta *)((char *)m + sizeof(XIM13S1Meta));
}

static LJ_AINLINE const XIBlock *xi_blocks(const LXIR *xi)
{
  return (const XIBlock *)((const char *)xi + xi->off_blocks);
}
static LJ_AINLINE const XIInsn *xi_insns(const LXIR *xi)
{
  return (const XIInsn *)((const char *)xi + xi->off_insns);
}
static LJ_AINLINE const XIPhi *xi_phis(const LXIR *xi)
{
  return (const XIPhi *)((const char *)xi + xi->off_phis);
}
static LJ_AINLINE const uint32_t *xi_phiargs(const LXIR *xi)
{
  return (const uint32_t *)((const char *)xi + xi->off_phiargs);
}
static LJ_AINLINE const uint32_t *xi_preds(const LXIR *xi)
{
  return (const uint32_t *)((const char *)xi + xi->off_preds);
}
static LJ_AINLINE const XIConst *xi_consts(const LXIR *xi)
{
  return (const XIConst *)((const char *)xi + xi->off_consts);
}
static LJ_AINLINE const uint32_t *xi_opargs(const LXIR *xi)
{
  return (const uint32_t *)((const char *)xi + xi->off_opargs);
}
static LJ_AINLINE const uint8_t *xi_paramreq(const LXIR *xi)
{
  return (const uint8_t *)((const char *)xi + xi->off_paramreq);
}
static LJ_AINLINE uint8_t *xi_paramreq_mut(LXIR *xi)
{
  return (uint8_t *)((char *)xi + xi->off_paramreq);
}
static LJ_AINLINE const XIDefSlot *xi_defslots(const LXIR *xi)
{
  return (const XIDefSlot *)((const char *)xi + xi->off_defslots);
}
static LJ_AINLINE const XILoop *xi_loops(const LXIR *xi)
{
  return (const XILoop *)((const char *)xi + xi->off_loops);
}
static LJ_AINLINE const XICallSite *xi_callsites(const LXIR *xi)
{
  return (const XICallSite *)((const char *)xi + xi->off_callsites);
}
static LJ_AINLINE int xi_is_callframe(const LXIR *xi)
{
  return xi && xi->version == LXIR_VERSION_V5;
}

#define proto_xi(pt)		mref((pt)->xi, LXIR)

LJ_FUNC void lj_xi_initproto(GCproto *pt);
LJ_FUNC void lj_xi_free(global_State *g, GCproto *pt);
LJ_FUNC int lj_xi_compile_proto(lua_State *L, GCproto *pt, LXIR **out,
				char *err, size_t errsz);
LJ_FUNC int lj_xi_compile_callframe(lua_State *L, GCproto *pt,
				    const XICallFrameReq *req, LXIR **out,
				    char *err, size_t errsz);
LJ_FUNC int lj_xi_compile_m11_proto(lua_State *L, GCproto *pt, LXIR **out,
				    char *err, size_t errsz);
LJ_FUNC int lj_xi_compile_m11s2_proto(lua_State *L, GCproto *pt, LXIR **out,
				     char *err, size_t errsz);
LJ_FUNC int lj_xi_compile_m12s1_proto(lua_State *L, GCproto *pt, LXIR **out,
				      char *err, size_t errsz);
LJ_FUNC int lj_xi_compile_m12s2_proto(lua_State *L, GCproto *pt, LXIR **out,
				      char *err, size_t errsz);
LJ_FUNC int lj_xi_compile_m13s1_proto(lua_State *L, GCproto *pt, LXIR **out,
				      char *err, size_t errsz);
LJ_FUNC int lj_xi_m11_derive(lua_State *L, GCproto *pt, const LXIR *xi,
			     XIM11Meta *meta, char *err, size_t errsz);
LJ_FUNC int lj_xi_m11s2_derive(lua_State *L, GCproto *pt, const LXIR *xi,
			      XIM11Meta *meta, char *err, size_t errsz);
LJ_FUNC int lj_xi_m12s1_derive(lua_State *L, GCproto *pt, const LXIR *xi,
			       XIM12Meta *meta, char *err, size_t errsz);
LJ_FUNC int lj_xi_m12s2_derive(lua_State *L, GCproto *pt, const LXIR *xi,
			       XIM12S2Meta *meta, char *err, size_t errsz);
LJ_FUNC int lj_xi_m13s1_derive(lua_State *L, GCproto *pt, const LXIR *xi,
			       XIM13S1Meta *meta, char *err, size_t errsz);
LJ_FUNC uint64_t lj_xi_proto_fingerprint(lua_State *L, GCproto *pt);
LJ_FUNC int lj_xi_verify(lua_State *L, GCproto *pt, const LXIR *xi,
			 char *err, size_t errsz);
LJ_FUNC void lj_xi_update_flags(lua_State *L, GCproto *pt, LXIR *xi);
LJ_FUNC int lj_xi_verify_selftest(lua_State *L, char *err, size_t errsz);
LJ_FUNC int lj_xi_serialize(lua_State *L, GCproto *pt, const LXIR *xi,
			    char **out, size_t *outsz,
			    char *err, size_t errsz);
LJ_FUNC int lj_xi_deserialize(lua_State *L, GCproto *pt,
			      const char *data, size_t size,
			      LXIR **out, char *err, size_t errsz);
LJ_FUNC int lj_xi_ir_equal(const LXIR *a, const LXIR *b);
LJ_FUNC BCIns lj_xi_norm_bc(lua_State *L, GCproto *pt, BCPos i);
LJ_FUNC void lj_xi_reg(lua_State *L);
LJ_FUNC void lj_xi_jit_reg(lua_State *L);
LJ_FUNC int lj_xi_call_original(lua_State *L, int nargs);
struct jit_State;
LJ_FUNC int lj_xi_jit_record_loop(struct jit_State *J);
LJ_FUNC int lj_xi_jit_side_blocked(struct jit_State *J);
LJ_FUNC int lj_xi_jit_root_blocked(struct jit_State *J);
LJ_FUNC void lj_xi_jit_trace_stopped(struct jit_State *J);
LJ_FUNC void lj_xi_jit_trace_aborted(struct jit_State *J);
LJ_FUNC void lj_xi_callframe_before_call(struct jit_State *J,
					 uint32_t func, int32_t nargs);
LJ_FUNC void lj_xi_m13s1_tailcall_guard(struct jit_State *J, uint32_t func);
LJ_FUNC void lj_xi_callframe_entry_guard(lua_State *L, TValue *base);
LJ_FUNC int lj_xi_m11_entry(lua_State *L, TValue *base);
LUALIB_API int luaopen_jit_xi(lua_State *L);

#endif
