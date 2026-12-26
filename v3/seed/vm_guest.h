/*
** LuaJIT v3 selfhost seed M0b -- serialized guest program schema.
**
** The build-time generator (v3/seed/ssa2c.lua) emits one immutable
** VmProgram in generated_guest.c containing flat tables for prototypes,
** blocks, instructions, PHIs, terminators, constants/strings and metadata.
** The generic VM engine (vm_engine.c) executes any program conforming to
** this schema; changing the guest changes only the generated data.
**
** All indices/offsets in the program are zero-based C array offsets unless
** noted otherwise.  SSA value ids are 1..nvalues exactly like the selfhost
** IR, with constant ids 1..nconst stored in the program constant pool and
** non-constant values in per-call frame slots.  VM_NO_INDEX marks an absent
** operand/slot.
*/
#ifndef LJ3_VM_GUEST_H
#define LJ3_VM_GUEST_H

#include <stddef.h>
#include <stdint.h>

#define VM_NO_INDEX 0xffffffffu
#define VM_PROGRAM_VERSION 1u

/* Opcode numbering mirrors v3/selfhost/opcodes.lua.  The generator rejects
** opcodes outside the documented M0b subset before emitting data; the
** engine dispatch only implements the supported subset. */
typedef enum VmOp {
  VM_OP_NONE = 0,
  VM_OP_ADD = 1,
  VM_OP_SUB = 2,
  VM_OP_MUL = 3,
  VM_OP_DIV = 4,
  VM_OP_MOD = 5,
  VM_OP_POW = 6,
  VM_OP_CONCAT = 7,
  VM_OP_EQ = 8,
  VM_OP_NE = 9,
  VM_OP_LT = 10,
  VM_OP_LE = 11,
  VM_OP_GT = 12,
  VM_OP_GE = 13,
  VM_OP_UNM = 14,
  VM_OP_NOT = 15,
  VM_OP_LEN = 16,
  VM_OP_TONUM = 17,
  VM_OP_FORCMP = 18,
  VM_OP_TUPLEGET = 19,
  VM_OP_VARARG1 = 20,
  VM_OP_VARARGM = 21,
  VM_OP_CELLNEW = 22,
  VM_OP_CELLGET = 23,
  VM_OP_CELLSET = 24,
  VM_OP_GETGLOBAL = 25,
  VM_OP_SETGLOBAL = 26,
  VM_OP_GETUPVAL = 27,
  VM_OP_SETUPVAL = 28,
  VM_OP_GETTABLE = 29,
  VM_OP_SETTABLE = 30,
  VM_OP_NEWTABLE = 31,
  VM_OP_SETLISTM = 32,
  VM_OP_CALL0 = 33,
  VM_OP_CALL1 = 34,
  VM_OP_CALLM = 35,
  VM_OP_CLOSURE = 36,
  VM_OP_JMP = 37,
  VM_OP_BR = 38,
  VM_OP_RETURN = 39,
  VM_OP_IDIV = 40,
  VM_OP_BAND = 41,
  VM_OP_BOR = 42,
  VM_OP_BXOR = 43,
  VM_OP_SHL = 44,
  VM_OP_SHR = 45,
  VM_OP_SAR = 46,
  VM_OP_BNOT = 47,
  VM_OP_VARGT = 48,
  VM_OP_TAILCALL = 49
} VmOp;

typedef enum VmConstKind {
  VM_CONST_NIL = 0,
  VM_CONST_FALSE = 1,
  VM_CONST_TRUE = 2,
  VM_CONST_NUM = 3,
  VM_CONST_STR = 4
} VmConstKind;

typedef struct VmConst {
  uint32_t kind;
  uint64_t num_bits;   /* IEEE-754 binary64 bits for VM_CONST_NUM */
  uint32_t str_off;    /* byte offset into VmProgram.strdata for VM_CONST_STR */
  uint32_t str_len;    /* explicit byte length (embedded NULs allowed) */
} VmConst;

typedef struct VmPhiArg {
  uint32_t pred;       /* predecessor block index (0-based) */
  uint32_t val;        /* SSA value id (1..nvalues, constants included) */
} VmPhiArg;

typedef struct VmPhi {
  uint32_t dst;        /* SSA destination value id (> nconst) */
  uint32_t args_off;   /* offset into VmProgram.phiargs */
  uint32_t nargs;      /* predecessor count */
} VmPhi;

/*
** Generic instruction record.  Unused fields are always VM_NO_INDEX or 0 so
** generated data is deterministic.  Operand meanings:
**   ADD..GE   dst,a,b            UNM/NOT/LEN dst,a
**   NEWTABLE  dst                GETTABLE dst,a=table,b=key
**   SETTABLE  a=table,b=key,c=val
**   CELLNEW   dst,a=init         CELLGET dst,a=cell
**   CELLSET   a=cell,b=val
**   GETUPVAL  dst,a=1-based upval index
**   SETUPVAL  a=1-based upval index,b=val
**   CLOSURE   dst,a=child proto id, srcs_off/nsrcs=closure sources
**   CALL0     a=callee, args_off/nargs=fixed args, multi=extra tuple val id
**   CALL1/M   dst,a=callee, args_off/nargs=fixed args, multi=extra tuple val
**   TUPLEGET  dst,a=tuple,b=zero-based element index
**   line is the original statement line (0 when absent) for debug metadata.
*/
typedef struct VmInstr {
  uint32_t op;
  uint32_t line;
  uint32_t dst;
  uint32_t a;
  uint32_t b;
  uint32_t c;
  uint32_t args_off;
  uint32_t nargs;
  uint32_t multi;
  uint32_t srcs_off;
  uint32_t nsrcs;
} VmInstr;

typedef struct VmClosureSrc {
  uint32_t kind;       /* 0: local cell value id in val; 1: upval index in val */
  uint32_t val;        /* kind 0 value id or kind 1 1-based upvalue index */
} VmClosureSrc;

/*
** Terminator record:
**   JMP     a=target block
**   BR      a=cond value id, b=true target block, c=false target block
**   RETURN  vals_off/nvals fixed values, multi=extra tuple value or NO_INDEX
*/
typedef struct VmTerm {
  uint32_t op;
  uint32_t line;
  uint32_t a;
  uint32_t b;
  uint32_t c;
  uint32_t vals_off;
  uint32_t nvals;
  uint32_t multi;
} VmTerm;

typedef struct VmBlock {
  uint32_t phis_off;
  uint32_t nphis;
  uint32_t instrs_off;
  uint32_t ninstrs;
  uint32_t term;       /* index into VmProgram.terms */
} VmBlock;

typedef struct VmProto {
  uint32_t nparams;
  uint32_t params_off;   /* offset into VmProgram.params (value ids) */
  uint32_t nconst;
  uint32_t const_off;    /* offset into VmProgram.consts */
  uint32_t nvalues;      /* includes nconst prefix; 1..nvalues are valid ids */
  uint32_t nblocks;
  uint32_t blocks_off;   /* offset into VmProgram.blocks */
  uint32_t nupvals;
  uint32_t nchildren;
  uint32_t children_off; /* offset into VmProgram.childids (metadata) */
} VmProto;

typedef struct VmProgram {
  uint32_t version;
  uint32_t entry_proto;
  uint32_t max_phis;
  uint32_t nprotos;
  const VmProto *protos;
  uint32_t nconsts;
  const VmConst *consts;
  uint32_t nblocks;
  const VmBlock *blocks;
  uint32_t ninstrs;
  const VmInstr *instrs;
  uint32_t nphis;
  const VmPhi *phis;
  uint32_t nphiargs;
  const VmPhiArg *phiargs;
  uint32_t nterms;
  const VmTerm *terms;
  uint32_t nparams;
  const uint32_t *params;
  uint32_t ncallargs;
  const uint32_t *callargs;
  uint32_t nretvals;
  const uint32_t *retvals;
  uint32_t nsrcs;
  const VmClosureSrc *closuresrcs;
  uint32_t nstrdata;
  const unsigned char *strdata;
  uint32_t nchildids;
  const uint32_t *childids;
} VmProgram;

#endif /* LJ3_VM_GUEST_H */
