/*
** XI-SSA: per-function CFG-SSA IR for LuaJIT v3 (M0 subset).
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Sidecar immutable IR attached to a GCproto. The IR contains no GC
** pointers; scalar constants only. Runtime values live in GC-visible Lua
** stack TValue slots.
*/

#ifndef _LJ_XI_H
#define _LJ_XI_H

#include "lj_obj.h"

#define LXIR_MAGIC		0x58495231u	/* "XIR1" */
#define LXIR_VERSION		1u

/* Conservative M0 limits. */
#define LXIR_MAX_BLOCKS		2048u
#define LXIR_MAX_INSNS		32768u
#define LXIR_MAX_DEFS		65536u
#define LXIR_MAX_PHIS		16384u
#define LXIR_MAX_CONSTS		32768u
#define LXIR_MAX_PHIARGS	131072u
#define LXIR_MAX_PREDS		8192u
#define LXIR_MAX_BCINS		32768u

#define XI_NODEF		0xffffffffu
#define XI_NOSLOT		0xffffu

/* Scalar value tags embedded in constants. No GC values are permitted. */
enum {
  XI_C_NIL = 0,
  XI_C_FALSE = 1,
  XI_C_TRUE = 2,
  XI_C_NUM = 3
};

/* SSA instruction opcodes. */
typedef enum {
  XI_OP_PARAM = 0,	/* entry parameter, imm = slot index */
  XI_OP_CONST,		/* scalar constant, imm = constant index */
  XI_OP_MOV,		/* a = src */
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
  XI_OP_BR,		/* unconditional branch (block succ[0]) */
  XI_OP_BRTRUE,		/* branch to succ[0] if a is truthy, else succ[1] */
  XI_OP_BRFALSE,	/* branch to succ[0] if a is falsey, else succ[1] */
  XI_OP_RET0,
  XI_OP_RET1,		/* return a */
  XI_OP__MAX
} XIOp;

typedef struct XIConst {
  uint8_t tag;
  uint8_t pad[7];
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
  uint32_t entry;	/* entry block (0) */
  uint32_t nblocks;
  uint32_t ninsns;
  uint32_t nphis;
  uint32_t nphiargs;
  uint32_t npreds;
  uint32_t nconsts;
  uint32_t ndefs;
  uint32_t off_blocks;
  uint32_t off_insns;
  uint32_t off_phis;
  uint32_t off_phiargs;
  uint32_t off_preds;
  uint32_t off_consts;
} LXIR;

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

#define proto_xi(pt)		mref((pt)->xi, LXIR)

LJ_FUNC void lj_xi_initproto(GCproto *pt);
LJ_FUNC void lj_xi_free(global_State *g, GCproto *pt);
LJ_FUNC int lj_xi_compile_proto(lua_State *L, GCproto *pt, LXIR **out,
				char *err, size_t errsz);
LJ_FUNC int lj_xi_verify(lua_State *L, const LXIR *xi,
			 char *err, size_t errsz);
LJ_FUNC int lj_xi_verify_selftest(lua_State *L, char *err, size_t errsz);
LJ_FUNC void lj_xi_reg(lua_State *L);
LUALIB_API int luaopen_jit_xi(lua_State *L);

#endif
