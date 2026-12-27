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
#define LXIR_VERSION		4u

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
} LXIR;

/* Entry parameter guard bits. */
#define XI_PREQ_NUM	1u	/* parameter must be a Lua number */
#define XI_PREQ_TAB	2u	/* parameter must be table with no metatable */

/* LXIR flags (transient, recomputed on verify/deserialize; not serialized). */
#define XI_F_JIT_ELIGIBLE	1u	/* closed M6 table-store scalar loop JIT shape */
/* M6 parameter-table store shape: JIT-eligible and accepted only by the M6
** JIT verifier/lowering mode; the M2 runtime rejects this transient bit before
** any effect (safe original-bytecode fallback), and it is never serialized.
*/
#define XI_F_M6_PARAM_STORE	2u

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

#define proto_xi(pt)		mref((pt)->xi, LXIR)

LJ_FUNC void lj_xi_initproto(GCproto *pt);
LJ_FUNC void lj_xi_free(global_State *g, GCproto *pt);
LJ_FUNC int lj_xi_compile_proto(lua_State *L, GCproto *pt, LXIR **out,
				char *err, size_t errsz);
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
LUALIB_API int luaopen_jit_xi(lua_State *L);

#endif
