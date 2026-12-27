/*
** LuaJIT v3 selfhost seed M0c -- canonical external VmProgram loader.
**
** Untrusted program files are fully decoded and validated into freshly
** allocated read-only metadata before the engine sees them.  The loader uses
** libc malloc/calloc/free (not the kernel GC heap): VmProgram tables are
** immutable metadata, never KVal objects, and are owned solely by
** VmLoadedProgram until lj3_seed_vm_program_free().
*/
#include "vm_loader.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
  SEC_PROTOS = 0,
  SEC_CONSTS,
  SEC_BLOCKS,
  SEC_INSTRS,
  SEC_PHIS,
  SEC_PHIARGS,
  SEC_TERMS,
  SEC_PARAMS,
  SEC_CALLARGS,
  SEC_RETVALS,
  SEC_CLOSURESRCS,
  SEC_STRDATA,
  SEC_CHILDIDS
};

static const uint32_t k_elem_size[LJ3_VM_PROG_SECTION_COUNT] = {
  40u, /* VmProto: 10 * u32 */
  20u, /* VmConst wire: kind u32 + num_bits u64 + str_off u32 + str_len u32 */
  20u, /* VmBlock: 5 * u32 */
  44u, /* VmInstr: 11 * u32 */
  12u, /* VmPhi: 3 * u32 */
  8u,  /* VmPhiArg: 2 * u32 */
  32u, /* VmTerm: 8 * u32 */
  4u,  /* params: u32 */
  4u,  /* callargs: u32 */
  4u,  /* retvals: u32 */
  8u,  /* VmClosureSrc: 2 * u32 */
  1u,  /* strdata: bytes */
  4u   /* childids: u32 */
};

static const uint32_t k_max_count[LJ3_VM_PROG_SECTION_COUNT] = {
  LJ3_VM_PROG_MAX_PROTOS,
  LJ3_VM_PROG_MAX_CONSTS,
  LJ3_VM_PROG_MAX_BLOCKS,
  LJ3_VM_PROG_MAX_INSTRS,
  LJ3_VM_PROG_MAX_PHIS,
  LJ3_VM_PROG_MAX_PHIARGS,
  LJ3_VM_PROG_MAX_TERMS,
  LJ3_VM_PROG_MAX_PARAMS,
  LJ3_VM_PROG_MAX_CALLARGS,
  LJ3_VM_PROG_MAX_RETVALS,
  LJ3_VM_PROG_MAX_SRCS,
  LJ3_VM_PROG_MAX_STRDATA,
  LJ3_VM_PROG_MAX_CHILDIDS
};

static int failf(char *err, size_t err_cap, const char *fmt, ...)
{
  if (err != NULL && err_cap > 0u) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, err_cap, fmt, ap);
    va_end(ap);
  }
  return -1;
}

static uint32_t rd32le(const unsigned char *p)
{
  return ((uint32_t)p[0]) | ((uint32_t)p[1] << 8) |
         ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd64le(const unsigned char *p)
{
  return (uint64_t)rd32le(p) | ((uint64_t)rd32le(p + 4) << 32);
}

static uint32_t crc32_program(const unsigned char *data, size_t size)
{
  uint32_t crc = 0xffffffffu;
  size_t i;
  int b;
  for (i = 0; i < size; i++) {
    unsigned char byte = data[i];
    if (i >= 32u && i < 36u) byte = 0u; /* checksum field treated as zero */
    crc ^= (uint32_t)byte;
    for (b = 0; b < 8; b++) {
      uint32_t mask = 0u - (crc & 1u);
      crc = (crc >> 1) ^ (0xedb88320u & mask);
    }
  }
  return crc ^ 0xffffffffu;
}

static int is_read_id(uint32_t id, const VmProto *p)
{
  return id >= 1u && id <= p->nvalues;
}

static int is_write_id(uint32_t id, const VmProto *p)
{
  return id > p->nconst && id <= p->nvalues;
}

static int check_zero_instr_slices(const VmInstr *ins, uint32_t pid,
                                   uint32_t bid, char *err, size_t cap)
{
  if (ins->args_off != 0u || ins->nargs != 0u)
    return failf(err, cap,
                 "invalid instruction slice in proto %u block %u "
                 "(unexpected call args)", (unsigned)pid, (unsigned)bid);
  if (ins->srcs_off != 0u || ins->nsrcs != 0u)
    return failf(err, cap,
                 "invalid instruction slice in proto %u block %u "
                 "(unexpected closure sources)", (unsigned)pid, (unsigned)bid);
  return 0;
}

static int validate_instr(const VmProgram *prog, const VmProto *p,
                          uint32_t pid, uint32_t bid, const VmInstr *ins,
                          uint32_t *callargs_cursor, uint32_t *srcs_cursor,
                          char *err, size_t cap)
{
  uint32_t op = ins->op;
  if (ins->line > 0x7fffffffu)
    return failf(err, cap,
                 "invalid instruction line in proto %u block %u",
                 (unsigned)pid, (unsigned)bid);

#define IFAIL(msg) \
  return failf(err, cap, "invalid instruction in proto %u block %u: %s", \
               (unsigned)pid, (unsigned)bid, (msg))

  switch (op) {
  case VM_OP_ADD:
  case VM_OP_SUB:
  case VM_OP_MUL:
  case VM_OP_DIV:
  case VM_OP_MOD:
  case VM_OP_CONCAT:
  case VM_OP_EQ:
  case VM_OP_NE:
  case VM_OP_LT:
  case VM_OP_LE:
  case VM_OP_GT:
  case VM_OP_GE:
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (!is_read_id(ins->a, p) || !is_read_id(ins->b, p))
      IFAIL("bad operand value id");
    if (ins->c != VM_NO_INDEX || ins->multi != VM_NO_INDEX)
      IFAIL("unexpected c/multi operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_UNM:
  case VM_OP_NOT:
  case VM_OP_LEN:
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (!is_read_id(ins->a, p)) IFAIL("bad operand value id");
    if (ins->b != VM_NO_INDEX || ins->c != VM_NO_INDEX ||
        ins->multi != VM_NO_INDEX)
      IFAIL("unexpected b/c/multi operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_NEWTABLE:
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (ins->a != VM_NO_INDEX || ins->b != VM_NO_INDEX ||
        ins->c != VM_NO_INDEX || ins->multi != VM_NO_INDEX)
      IFAIL("unexpected operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_GETTABLE:
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (!is_read_id(ins->a, p) || !is_read_id(ins->b, p))
      IFAIL("bad operand value id");
    if (ins->c != VM_NO_INDEX || ins->multi != VM_NO_INDEX)
      IFAIL("unexpected c/multi operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_SETTABLE:
    if (ins->dst != VM_NO_INDEX) IFAIL("unexpected destination value id");
    if (!is_read_id(ins->a, p) || !is_read_id(ins->b, p) ||
        !is_read_id(ins->c, p))
      IFAIL("bad operand value id");
    if (ins->multi != VM_NO_INDEX) IFAIL("unexpected multi operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_CELLNEW:
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (!is_read_id(ins->a, p)) IFAIL("bad operand value id");
    if (ins->b != VM_NO_INDEX || ins->c != VM_NO_INDEX ||
        ins->multi != VM_NO_INDEX)
      IFAIL("unexpected operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_CELLGET:
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (!is_read_id(ins->a, p)) IFAIL("bad operand value id");
    if (ins->b != VM_NO_INDEX || ins->c != VM_NO_INDEX ||
        ins->multi != VM_NO_INDEX)
      IFAIL("unexpected operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_CELLSET:
    if (ins->dst != VM_NO_INDEX) IFAIL("unexpected destination value id");
    if (!is_read_id(ins->a, p) || !is_read_id(ins->b, p))
      IFAIL("bad operand value id");
    if (ins->c != VM_NO_INDEX || ins->multi != VM_NO_INDEX)
      IFAIL("unexpected c/multi operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_GETUPVAL:
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (ins->a == 0u || ins->a > p->nupvals)
      IFAIL("GETUPVAL index out of range");
    if (ins->b != VM_NO_INDEX || ins->c != VM_NO_INDEX ||
        ins->multi != VM_NO_INDEX)
      IFAIL("unexpected operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_SETUPVAL:
    if (ins->dst != VM_NO_INDEX) IFAIL("unexpected destination value id");
    if (ins->a == 0u || ins->a > p->nupvals)
      IFAIL("SETUPVAL index out of range");
    if (!is_read_id(ins->b, p)) IFAIL("bad operand value id");
    if (ins->c != VM_NO_INDEX || ins->multi != VM_NO_INDEX)
      IFAIL("unexpected c/multi operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  case VM_OP_CLOSURE: {
    const VmProto *child;
    uint32_t j;
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (ins->a >= prog->nprotos) IFAIL("CLOSURE child proto id out of range");
    child = &prog->protos[ins->a];
    if (ins->nsrcs != child->nupvals)
      IFAIL("CLOSURE source count does not match child upvals");
    if (ins->b != VM_NO_INDEX || ins->c != VM_NO_INDEX ||
        ins->multi != VM_NO_INDEX)
      IFAIL("unexpected operand");
    if (ins->args_off != 0u || ins->nargs != 0u)
      IFAIL("unexpected call args slice");
    if ((uint64_t)ins->srcs_off != (uint64_t)*srcs_cursor)
      IFAIL("non-canonical CLOSURE source slice");
    if ((uint64_t)*srcs_cursor + (uint64_t)ins->nsrcs > (uint64_t)prog->nsrcs)
      IFAIL("CLOSURE source slice out of range");
    for (j = 0; j < ins->nsrcs; j++) {
      const VmClosureSrc *src =
          &prog->closuresrcs[(size_t)ins->srcs_off + j];
      if (src->kind == 0u) {
        if (!is_read_id(src->val, p))
          IFAIL("CLOSURE local source value id out of range");
      } else if (src->kind == 1u) {
        if (src->val == 0u || src->val > p->nupvals)
          IFAIL("CLOSURE upvalue index out of range");
      } else {
        IFAIL("bad CLOSURE source kind");
      }
    }
    *srcs_cursor += ins->nsrcs;
    break;
  }
  case VM_OP_CALL0:
  case VM_OP_CALL1:
  case VM_OP_CALLM: {
    uint32_t j;
    if (op == VM_OP_CALL0) {
      if (ins->dst != VM_NO_INDEX) IFAIL("unexpected destination value id");
    } else {
      if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    }
    if (!is_read_id(ins->a, p)) IFAIL("bad callee value id");
    if (ins->b != VM_NO_INDEX || ins->c != VM_NO_INDEX)
      IFAIL("unexpected b/c operand");
    if (ins->srcs_off != 0u || ins->nsrcs != 0u)
      IFAIL("unexpected closure sources slice");
    if ((uint64_t)ins->args_off != (uint64_t)*callargs_cursor)
      IFAIL("non-canonical CALL args slice");
    if ((uint64_t)*callargs_cursor + (uint64_t)ins->nargs >
        (uint64_t)prog->ncallargs)
      IFAIL("CALL args slice out of range");
    for (j = 0; j < ins->nargs; j++) {
      uint32_t id = prog->callargs[(size_t)ins->args_off + j];
      if (!is_read_id(id, p)) IFAIL("CALL argument value id out of range");
    }
    *callargs_cursor += ins->nargs;
    if (ins->multi != VM_NO_INDEX && !is_read_id(ins->multi, p))
      IFAIL("CALL multi value id out of range");
    break;
  }
  case VM_OP_TUPLEGET:
    if (!is_write_id(ins->dst, p)) IFAIL("bad destination value id");
    if (!is_read_id(ins->a, p)) IFAIL("bad operand value id");
    if (ins->b > 0x7fffffffu) IFAIL("bad TUPLEGET element index");
    if (ins->c != VM_NO_INDEX || ins->multi != VM_NO_INDEX)
      IFAIL("unexpected c/multi operand");
    if (check_zero_instr_slices(ins, pid, bid, err, cap) != 0) return -1;
    break;
  default:
    return failf(err, cap,
                 "unsupported instruction opcode %u in proto %u block %u",
                 (unsigned)op, (unsigned)pid, (unsigned)bid);
  }
#undef IFAIL
  return 0;
}

static int validate_term(const VmProgram *prog, const VmProto *p,
                         uint32_t pid, uint32_t bid, const VmTerm *term,
                         uint32_t *retvals_cursor, char *err, size_t cap)
{
  uint32_t op = term->op;
  if (term->line > 0x7fffffffu)
    return failf(err, cap, "invalid terminator line in proto %u block %u",
                 (unsigned)pid, (unsigned)bid);
#define TFAIL(msg) \
  return failf(err, cap, "invalid terminator in proto %u block %u: %s", \
               (unsigned)pid, (unsigned)bid, (msg))
  switch (op) {
  case VM_OP_JMP:
    if (term->a >= p->nblocks) TFAIL("JMP target block out of range");
    if (term->b != VM_NO_INDEX || term->c != VM_NO_INDEX)
      TFAIL("unexpected b/c operand");
    if (term->vals_off != 0u || term->nvals != 0u)
      TFAIL("unexpected RETURN value slice");
    if (term->multi != VM_NO_INDEX) TFAIL("unexpected multi operand");
    break;
  case VM_OP_BR:
    if (!is_read_id(term->a, p)) TFAIL("bad condition value id");
    if (term->b >= p->nblocks || term->c >= p->nblocks)
      TFAIL("BR target block out of range");
    if (term->vals_off != 0u || term->nvals != 0u)
      TFAIL("unexpected RETURN value slice");
    if (term->multi != VM_NO_INDEX) TFAIL("unexpected multi operand");
    break;
  case VM_OP_RETURN: {
    uint32_t j;
    if (term->a != VM_NO_INDEX || term->b != VM_NO_INDEX ||
        term->c != VM_NO_INDEX)
      TFAIL("unexpected a/b/c operand");
    if ((uint64_t)term->vals_off != (uint64_t)*retvals_cursor)
      TFAIL("non-canonical RETURN value slice");
    if ((uint64_t)*retvals_cursor + (uint64_t)term->nvals >
        (uint64_t)prog->nretvals)
      TFAIL("RETURN value slice out of range");
    for (j = 0; j < term->nvals; j++) {
      uint32_t id = prog->retvals[(size_t)term->vals_off + j];
      if (!is_read_id(id, p)) TFAIL("RETURN value id out of range");
    }
    *retvals_cursor += term->nvals;
    if (term->multi != VM_NO_INDEX && !is_read_id(term->multi, p))
      TFAIL("RETURN multi value id out of range");
    break;
  }
  default:
    return failf(err, cap,
                 "unsupported terminator opcode %u in proto %u block %u",
                 (unsigned)op, (unsigned)pid, (unsigned)bid);
  }
#undef TFAIL
  return 0;
}

static int validate_program(const VmProgram *prog, char *err, size_t cap)
{
  uint64_t const_cursor = 0, params_cursor = 0, blocks_cursor = 0;
  uint64_t child_cursor = 0, phis_cursor = 0, instrs_cursor = 0;
  uint64_t phiargs_cursor = 0, terms_cursor = 0;
  uint64_t callargs_cursor = 0, retvals_cursor = 0, srcs_cursor = 0;
  uint32_t max_phis_seen = 0u;
  uint32_t i;
  const VmProto *entry;

  if (prog == NULL) return failf(err, cap, "missing program");
  if (prog->version != VM_PROGRAM_VERSION)
    return failf(err, cap, "unsupported guest program version %u",
                 (unsigned)prog->version);
  if (prog->nprotos == 0u || prog->nprotos > LJ3_VM_PROG_MAX_PROTOS)
    return failf(err, cap, "program proto count out of range");
  if (prog->protos == NULL)
    return failf(err, cap, "program proto table missing");
  if (prog->entry_proto >= prog->nprotos)
    return failf(err, cap, "guest entry proto out of range");
  if (prog->max_phis > LJ3_VM_PROG_MAX_PHIS)
    return failf(err, cap, "program PHI metadata out of range");

  if (prog->nconsts > LJ3_VM_PROG_MAX_CONSTS)
    return failf(err, cap, "program const count out of range");
  if (prog->nconsts > 0u && prog->consts == NULL)
    return failf(err, cap, "program const table missing");
  if (prog->nblocks > LJ3_VM_PROG_MAX_BLOCKS)
    return failf(err, cap, "program block count out of range");
  if (prog->nblocks > 0u && prog->blocks == NULL)
    return failf(err, cap, "program block table missing");
  if (prog->ninstrs > LJ3_VM_PROG_MAX_INSTRS)
    return failf(err, cap, "program instruction count out of range");
  if (prog->ninstrs > 0u && prog->instrs == NULL)
    return failf(err, cap, "program instruction table missing");
  if (prog->nphis > LJ3_VM_PROG_MAX_PHIS)
    return failf(err, cap, "program PHI count out of range");
  if (prog->nphis > 0u && prog->phis == NULL)
    return failf(err, cap, "program PHI table missing");
  if (prog->nphiargs > LJ3_VM_PROG_MAX_PHIARGS)
    return failf(err, cap, "program PHI argument count out of range");
  if (prog->nphiargs > 0u && prog->phiargs == NULL)
    return failf(err, cap, "program PHI argument table missing");
  if (prog->nterms > LJ3_VM_PROG_MAX_TERMS)
    return failf(err, cap, "program terminator count out of range");
  if (prog->nterms > 0u && prog->terms == NULL)
    return failf(err, cap, "program terminator table missing");
  if (prog->nparams > LJ3_VM_PROG_MAX_PARAMS)
    return failf(err, cap, "program parameter count out of range");
  if (prog->nparams > 0u && prog->params == NULL)
    return failf(err, cap, "program parameter table missing");
  if (prog->ncallargs > LJ3_VM_PROG_MAX_CALLARGS)
    return failf(err, cap, "program call argument count out of range");
  if (prog->ncallargs > 0u && prog->callargs == NULL)
    return failf(err, cap, "program call argument table missing");
  if (prog->nretvals > LJ3_VM_PROG_MAX_RETVALS)
    return failf(err, cap, "program return value count out of range");
  if (prog->nretvals > 0u && prog->retvals == NULL)
    return failf(err, cap, "program return value table missing");
  if (prog->nsrcs > LJ3_VM_PROG_MAX_SRCS)
    return failf(err, cap, "program closure source count out of range");
  if (prog->nsrcs > 0u && prog->closuresrcs == NULL)
    return failf(err, cap, "program closure source table missing");
  if (prog->nstrdata > LJ3_VM_PROG_MAX_STRDATA)
    return failf(err, cap, "program string data size out of range");
  if (prog->nstrdata > 0u && prog->strdata == NULL)
    return failf(err, cap, "program string data table missing");
  if (prog->nchildids > LJ3_VM_PROG_MAX_CHILDIDS)
    return failf(err, cap, "program child id count out of range");
  if (prog->nchildids > 0u && prog->childids == NULL)
    return failf(err, cap, "program child id table missing");

  entry = &prog->protos[prog->entry_proto];
  if (entry->nupvals != 0u)
    return failf(err, cap, "entry prototype must have no upvalues");
  if (entry->nparams != 1u)
    return failf(err, cap, "entry prototype must take exactly one parameter");

  for (i = 0; i < prog->nprotos; i++) {
    const VmProto *p = &prog->protos[i];
    uint32_t *seen = NULL;
    uint32_t stamp = 0u;
    uint32_t ci, bi;

    if (p->nparams > LJ3_VM_PROG_MAX_PARAMS ||
        p->nparams > p->nvalues)
      return failf(err, cap, "bad proto %u parameter metadata",
                   (unsigned)i);
    if (p->nconst > LJ3_VM_PROG_MAX_CONSTS ||
        p->nconst > p->nvalues)
      return failf(err, cap, "bad proto %u const metadata", (unsigned)i);
    if (p->nvalues > LJ3_VM_PROG_MAX_VALUES)
      return failf(err, cap, "proto %u nvalues out of range", (unsigned)i);
    if (p->nblocks == 0u || p->nblocks > LJ3_VM_PROG_MAX_BLOCKS)
      return failf(err, cap, "bad proto %u block count", (unsigned)i);
    if (p->nupvals > LJ3_VM_PROG_MAX_UPVALS)
      return failf(err, cap, "proto %u upvalue count out of range",
                   (unsigned)i);
    if (p->nchildren > LJ3_VM_PROG_MAX_CHILDIDS)
      return failf(err, cap, "proto %u child count out of range",
                   (unsigned)i);

    if ((uint64_t)p->const_off != const_cursor)
      return failf(err, cap, "non-canonical proto %u const slice",
                   (unsigned)i);
    if (const_cursor + (uint64_t)p->nconst > (uint64_t)prog->nconsts)
      return failf(err, cap, "proto %u const slice out of range",
                   (unsigned)i);
    const_cursor += p->nconst;

    if ((uint64_t)p->params_off != params_cursor)
      return failf(err, cap, "non-canonical proto %u parameter slice",
                   (unsigned)i);
    if (params_cursor + (uint64_t)p->nparams > (uint64_t)prog->nparams)
      return failf(err, cap, "proto %u parameter slice out of range",
                   (unsigned)i);
    params_cursor += p->nparams;

    if ((uint64_t)p->children_off != child_cursor)
      return failf(err, cap, "non-canonical proto %u child id slice",
                   (unsigned)i);
    if (child_cursor + (uint64_t)p->nchildren > (uint64_t)prog->nchildids)
      return failf(err, cap, "proto %u child id slice out of range",
                   (unsigned)i);
    child_cursor += p->nchildren;

    if ((uint64_t)p->blocks_off != blocks_cursor)
      return failf(err, cap, "non-canonical proto %u block slice",
                   (unsigned)i);
    if (blocks_cursor + (uint64_t)p->nblocks > (uint64_t)prog->nblocks)
      return failf(err, cap, "proto %u block slice out of range",
                   (unsigned)i);
    blocks_cursor += p->nblocks;

    for (ci = 0; ci < p->nconst; ci++) {
      const VmConst *c = &prog->consts[(size_t)p->const_off + ci];
      if (c->kind > VM_CONST_STR)
        return failf(err, cap, "bad constant kind %u in proto %u",
                     (unsigned)c->kind, (unsigned)i);
      if (c->kind == VM_CONST_NIL || c->kind == VM_CONST_FALSE ||
          c->kind == VM_CONST_TRUE) {
        if (c->num_bits != 0u || c->str_off != 0u || c->str_len != 0u)
          return failf(err, cap, "non-canonical scalar constant in proto %u",
                       (unsigned)i);
      } else if (c->kind == VM_CONST_NUM) {
        if (c->str_off != 0u || c->str_len != 0u)
          return failf(err, cap, "non-canonical number constant in proto %u",
                       (unsigned)i);
      } else {
        if (c->num_bits != 0u)
          return failf(err, cap, "non-canonical string constant in proto %u",
                       (unsigned)i);
        if ((uint64_t)c->str_off + (uint64_t)c->str_len >
            (uint64_t)prog->nstrdata)
          return failf(err, cap,
                       "string constant slice out of range in proto %u",
                       (unsigned)i);
        if (c->str_len > 0u && prog->strdata == NULL)
          return failf(err, cap, "string data table missing");
      }
    }

    for (ci = 0; ci < p->nparams; ci++) {
      uint32_t id = prog->params[(size_t)p->params_off + ci];
      if (!is_write_id(id, p))
        return failf(err, cap, "bad parameter SSA id %u in proto %u",
                     (unsigned)id, (unsigned)i);
    }

    for (ci = 0; ci < p->nchildren; ci++) {
      uint32_t cid = prog->childids[(size_t)p->children_off + ci];
      if (cid >= prog->nprotos)
        return failf(err, cap, "child proto id %u out of range in proto %u",
                     (unsigned)cid, (unsigned)i);
    }

    seen = (uint32_t *)calloc((size_t)p->nblocks, sizeof(uint32_t));
    if (seen == NULL)
      return failf(err, cap, "out of memory validating program");

    for (bi = 0; bi < p->nblocks; bi++) {
      const VmBlock *blk =
          &prog->blocks[(size_t)p->blocks_off + bi];
      uint32_t pi, ii;

      if (bi == 0u && blk->nphis != 0u) {
        free(seen);
        return failf(err, cap, "entry block has PHIs in proto %u",
                     (unsigned)i);
      }
      if (blk->nphis > LJ3_VM_PROG_MAX_PHIS) {
        free(seen);
        return failf(err, cap, "block PHI count out of range in proto %u",
                     (unsigned)i);
      }
      if (blk->nphis > max_phis_seen) max_phis_seen = blk->nphis;

      if ((uint64_t)blk->phis_off != phis_cursor) {
        free(seen);
        return failf(err, cap, "non-canonical PHI slice in proto %u block %u",
                     (unsigned)i, (unsigned)bi);
      }
      if (phis_cursor + (uint64_t)blk->nphis > (uint64_t)prog->nphis) {
        free(seen);
        return failf(err, cap, "PHI slice out of range in proto %u block %u",
                     (unsigned)i, (unsigned)bi);
      }
      phis_cursor += blk->nphis;

      if ((uint64_t)blk->instrs_off != instrs_cursor) {
        free(seen);
        return failf(err, cap,
                     "non-canonical instruction slice in proto %u block %u",
                     (unsigned)i, (unsigned)bi);
      }
      if (instrs_cursor + (uint64_t)blk->ninstrs >
          (uint64_t)prog->ninstrs) {
        free(seen);
        return failf(err, cap,
                     "instruction slice out of range in proto %u block %u",
                     (unsigned)i, (unsigned)bi);
      }
      instrs_cursor += blk->ninstrs;

      if ((uint64_t)blk->term != terms_cursor) {
        free(seen);
        return failf(err, cap,
                     "non-canonical terminator index in proto %u block %u",
                     (unsigned)i, (unsigned)bi);
      }
      if (terms_cursor >= (uint64_t)prog->nterms) {
        free(seen);
        return failf(err, cap,
                     "terminator index out of range in proto %u block %u",
                     (unsigned)i, (unsigned)bi);
      }

      for (pi = 0; pi < blk->nphis; pi++) {
        const VmPhi *phi =
            &prog->phis[(size_t)blk->phis_off + pi];
        uint32_t ai;
        if (!is_write_id(phi->dst, p)) {
          free(seen);
          return failf(err, cap,
                       "bad PHI destination value id in proto %u block %u",
                       (unsigned)i, (unsigned)bi);
        }
        if (phi->nargs == 0u || phi->nargs > p->nblocks) {
          free(seen);
          return failf(err, cap,
                       "bad PHI argument count in proto %u block %u",
                       (unsigned)i, (unsigned)bi);
        }
        if ((uint64_t)phi->args_off != phiargs_cursor) {
          free(seen);
          return failf(err, cap,
                       "non-canonical PHI argument slice in proto %u block %u",
                       (unsigned)i, (unsigned)bi);
        }
        if (phiargs_cursor + (uint64_t)phi->nargs >
            (uint64_t)prog->nphiargs) {
          free(seen);
          return failf(err, cap,
                       "PHI argument slice out of range in proto %u block %u",
                       (unsigned)i, (unsigned)bi);
        }
        stamp++;
        for (ai = 0; ai < phi->nargs; ai++) {
          const VmPhiArg *a =
              &prog->phiargs[(size_t)phi->args_off + ai];
          if (a->pred >= p->nblocks) {
            free(seen);
            return failf(err, cap,
                         "PHI predecessor out of range in proto %u block %u",
                         (unsigned)i, (unsigned)bi);
          }
          if (!is_read_id(a->val, p)) {
            free(seen);
            return failf(err, cap,
                         "PHI value id out of range in proto %u block %u",
                         (unsigned)i, (unsigned)bi);
          }
          if (seen[a->pred] == stamp) {
            free(seen);
            return failf(err, cap,
                         "duplicate PHI predecessor in proto %u block %u",
                         (unsigned)i, (unsigned)bi);
          }
          seen[a->pred] = stamp;
        }
        phiargs_cursor += phi->nargs;
      }

      for (ii = 0; ii < blk->ninstrs; ii++) {
        const VmInstr *ins =
            &prog->instrs[(size_t)blk->instrs_off + ii];
        uint32_t ca_cursor = (uint32_t)callargs_cursor;
        uint32_t cs_cursor = (uint32_t)srcs_cursor;
        if (validate_instr(prog, p, i, bi, ins, &ca_cursor, &cs_cursor,
                           err, cap) != 0) {
          free(seen);
          return -1;
        }
        callargs_cursor = ca_cursor;
        srcs_cursor = cs_cursor;
      }

      {
        const VmTerm *term = &prog->terms[(size_t)blk->term];
        uint32_t rv_cursor = (uint32_t)retvals_cursor;
        if (validate_term(prog, p, i, bi, term, &rv_cursor,
                          err, cap) != 0) {
          free(seen);
          return -1;
        }
        retvals_cursor = rv_cursor;
      }
      terms_cursor++;
    }
    free(seen);
  }

  if (const_cursor != (uint64_t)prog->nconsts)
    return failf(err, cap, "unreferenced/trailing const entries");
  if (params_cursor != (uint64_t)prog->nparams)
    return failf(err, cap, "unreferenced/trailing parameter entries");
  if (blocks_cursor != (uint64_t)prog->nblocks)
    return failf(err, cap, "unreferenced/trailing block entries");
  if (child_cursor != (uint64_t)prog->nchildids)
    return failf(err, cap, "unreferenced/trailing child id entries");
  if (phis_cursor != (uint64_t)prog->nphis)
    return failf(err, cap, "unreferenced/trailing PHI entries");
  if (instrs_cursor != (uint64_t)prog->ninstrs)
    return failf(err, cap, "unreferenced/trailing instruction entries");
  if (phiargs_cursor != (uint64_t)prog->nphiargs)
    return failf(err, cap, "unreferenced/trailing PHI argument entries");
  if (terms_cursor != (uint64_t)prog->nterms)
    return failf(err, cap, "unreferenced/trailing terminator entries");
  if (callargs_cursor != (uint64_t)prog->ncallargs)
    return failf(err, cap, "unreferenced/trailing call argument entries");
  if (retvals_cursor != (uint64_t)prog->nretvals)
    return failf(err, cap, "unreferenced/trailing return value entries");
  if (srcs_cursor != (uint64_t)prog->nsrcs)
    return failf(err, cap, "unreferenced/trailing closure source entries");
  if (max_phis_seen != prog->max_phis)
    return failf(err, cap, "program max_phis metadata mismatch");
  return 0;
}

int lj3_seed_vm_program_parse(const unsigned char *bytes, size_t size,
                              VmLoadedProgram *out, char *err,
                              size_t err_cap)
{
  static const unsigned char magic[LJ3_VM_PROG_MAGIC_SIZE] = {
    'L', 'J', '3', 'V', 'M', 0, 0, 0
  };
  uint32_t format_version, program_version, header_size, flags;
  uint64_t total_size;
  uint32_t stored_crc, entry_proto, max_phis, section_count;
  uint32_t sec_count[LJ3_VM_PROG_SECTION_COUNT];
  const unsigned char *sec_data[LJ3_VM_PROG_SECTION_COUNT];
  uint64_t cursor;
  uint32_t i;

  if (err != NULL && err_cap > 0u) err[0] = '\0';
  if (out == NULL)
    return failf(err, err_cap, "missing loader output descriptor");
  memset(out, 0, sizeof(*out));

  if (bytes == NULL || size < LJ3_VM_PROG_HEADER_SIZE) {
    failf(err, err_cap, "truncated program header");
    goto fail;
  }
  if (size > (size_t)LJ3_VM_PROG_MAX_FILE_BYTES) {
    failf(err, err_cap, "program file exceeds maximum size");
    goto fail;
  }
  if (memcmp(bytes, magic, sizeof(magic)) != 0) {
    failf(err, err_cap, "bad program magic");
    goto fail;
  }
  format_version = rd32le(bytes + 8);
  if (format_version != LJ3_VM_PROG_FORMAT_VERSION) {
    failf(err, err_cap, "unsupported program format version %u",
          (unsigned)format_version);
    goto fail;
  }
  program_version = rd32le(bytes + 12);
  if (program_version != VM_PROGRAM_VERSION) {
    failf(err, err_cap, "unsupported guest program version %u",
          (unsigned)program_version);
    goto fail;
  }
  header_size = rd32le(bytes + 16);
  if (header_size != LJ3_VM_PROG_HEADER_SIZE) {
    failf(err, err_cap, "bad program header size %u",
          (unsigned)header_size);
    goto fail;
  }
  flags = rd32le(bytes + 20);
  if (flags != 0u) {
    failf(err, err_cap, "unsupported program flags 0x%08x",
          (unsigned)flags);
    goto fail;
  }
  total_size = rd64le(bytes + 24);
  if (total_size != (uint64_t)size) {
    failf(err, err_cap,
          "program size mismatch (truncated or trailing data)");
    goto fail;
  }
  stored_crc = rd32le(bytes + 32);
  if (crc32_program(bytes, size) != stored_crc) {
    failf(err, err_cap, "program checksum mismatch");
    goto fail;
  }
  entry_proto = rd32le(bytes + 36);
  max_phis = rd32le(bytes + 40);
  section_count = rd32le(bytes + 44);
  if (section_count != LJ3_VM_PROG_SECTION_COUNT) {
    failf(err, err_cap, "unsupported program section count %u",
          (unsigned)section_count);
    goto fail;
  }
  if (rd32le(bytes + 48) != 0u || rd32le(bytes + 52) != 0u ||
      rd64le(bytes + 56) != 0u) {
    failf(err, err_cap, "nonzero reserved program header field");
    goto fail;
  }

  cursor = (uint64_t)LJ3_VM_PROG_HEADER_SIZE;
  for (i = 0; i < LJ3_VM_PROG_SECTION_COUNT; i++) {
    const unsigned char *ent =
        bytes + LJ3_VM_PROG_HEADER_BASE_SIZE + (size_t)i * 16u;
    uint32_t off = rd32le(ent);
    uint32_t len = rd32le(ent + 4);
    uint32_t count = rd32le(ent + 8);
    uint32_t reserved = rd32le(ent + 12);
    uint64_t expected_len;
    if (reserved != 0u) {
      failf(err, err_cap, "nonzero reserved section %u field",
            (unsigned)i);
      goto fail;
    }
    if (count > k_max_count[i]) {
      failf(err, err_cap, "section %u count out of range", (unsigned)i);
      goto fail;
    }
    expected_len = (uint64_t)count * (uint64_t)k_elem_size[i];
    if ((uint64_t)len != expected_len) {
      failf(err, err_cap, "section %u length/count mismatch", (unsigned)i);
      goto fail;
    }
    if ((uint64_t)off != cursor) {
      failf(err, err_cap, "non-canonical section %u layout", (unsigned)i);
      goto fail;
    }
    if (cursor + (uint64_t)len > total_size) {
      failf(err, err_cap, "section %u exceeds program size", (unsigned)i);
      goto fail;
    }
    sec_count[i] = count;
    sec_data[i] = bytes + off;
    cursor += (uint64_t)len;
  }
  if (cursor != total_size) {
    failf(err, err_cap, "trailing data after program sections");
    goto fail;
  }

  if (sec_count[SEC_PROTOS] > 0u) {
    out->owned[SEC_PROTOS] =
        calloc((size_t)sec_count[SEC_PROTOS], sizeof(VmProto));
    if (out->owned[SEC_PROTOS] == NULL) {
      failf(err, err_cap, "out of memory loading program protos");
      goto fail;
    }
  }
  if (sec_count[SEC_CONSTS] > 0u) {
    out->owned[SEC_CONSTS] =
        calloc((size_t)sec_count[SEC_CONSTS], sizeof(VmConst));
    if (out->owned[SEC_CONSTS] == NULL) {
      failf(err, err_cap, "out of memory loading program constants");
      goto fail;
    }
  }
  if (sec_count[SEC_BLOCKS] > 0u) {
    out->owned[SEC_BLOCKS] =
        calloc((size_t)sec_count[SEC_BLOCKS], sizeof(VmBlock));
    if (out->owned[SEC_BLOCKS] == NULL) {
      failf(err, err_cap, "out of memory loading program blocks");
      goto fail;
    }
  }
  if (sec_count[SEC_INSTRS] > 0u) {
    out->owned[SEC_INSTRS] =
        calloc((size_t)sec_count[SEC_INSTRS], sizeof(VmInstr));
    if (out->owned[SEC_INSTRS] == NULL) {
      failf(err, err_cap, "out of memory loading program instructions");
      goto fail;
    }
  }
  if (sec_count[SEC_PHIS] > 0u) {
    out->owned[SEC_PHIS] =
        calloc((size_t)sec_count[SEC_PHIS], sizeof(VmPhi));
    if (out->owned[SEC_PHIS] == NULL) {
      failf(err, err_cap, "out of memory loading program PHIs");
      goto fail;
    }
  }
  if (sec_count[SEC_PHIARGS] > 0u) {
    out->owned[SEC_PHIARGS] =
        calloc((size_t)sec_count[SEC_PHIARGS], sizeof(VmPhiArg));
    if (out->owned[SEC_PHIARGS] == NULL) {
      failf(err, err_cap, "out of memory loading program PHI arguments");
      goto fail;
    }
  }
  if (sec_count[SEC_TERMS] > 0u) {
    out->owned[SEC_TERMS] =
        calloc((size_t)sec_count[SEC_TERMS], sizeof(VmTerm));
    if (out->owned[SEC_TERMS] == NULL) {
      failf(err, err_cap, "out of memory loading program terminators");
      goto fail;
    }
  }
  if (sec_count[SEC_PARAMS] > 0u) {
    out->owned[SEC_PARAMS] =
        calloc((size_t)sec_count[SEC_PARAMS], sizeof(uint32_t));
    if (out->owned[SEC_PARAMS] == NULL) {
      failf(err, err_cap, "out of memory loading program parameters");
      goto fail;
    }
  }
  if (sec_count[SEC_CALLARGS] > 0u) {
    out->owned[SEC_CALLARGS] =
        calloc((size_t)sec_count[SEC_CALLARGS], sizeof(uint32_t));
    if (out->owned[SEC_CALLARGS] == NULL) {
      failf(err, err_cap, "out of memory loading program call arguments");
      goto fail;
    }
  }
  if (sec_count[SEC_RETVALS] > 0u) {
    out->owned[SEC_RETVALS] =
        calloc((size_t)sec_count[SEC_RETVALS], sizeof(uint32_t));
    if (out->owned[SEC_RETVALS] == NULL) {
      failf(err, err_cap, "out of memory loading program return values");
      goto fail;
    }
  }
  if (sec_count[SEC_CLOSURESRCS] > 0u) {
    out->owned[SEC_CLOSURESRCS] =
        calloc((size_t)sec_count[SEC_CLOSURESRCS], sizeof(VmClosureSrc));
    if (out->owned[SEC_CLOSURESRCS] == NULL) {
      failf(err, err_cap, "out of memory loading program closure sources");
      goto fail;
    }
  }
  if (sec_count[SEC_STRDATA] > 0u) {
    out->owned[SEC_STRDATA] =
        malloc((size_t)sec_count[SEC_STRDATA]);
    if (out->owned[SEC_STRDATA] == NULL) {
      failf(err, err_cap, "out of memory loading program string data");
      goto fail;
    }
    memcpy(out->owned[SEC_STRDATA], sec_data[SEC_STRDATA],
           (size_t)sec_count[SEC_STRDATA]);
  }
  if (sec_count[SEC_CHILDIDS] > 0u) {
    out->owned[SEC_CHILDIDS] =
        calloc((size_t)sec_count[SEC_CHILDIDS], sizeof(uint32_t));
    if (out->owned[SEC_CHILDIDS] == NULL) {
      failf(err, err_cap, "out of memory loading program child ids");
      goto fail;
    }
  }

  {
    VmProto *dst = (VmProto *)out->owned[SEC_PROTOS];
    const unsigned char *src = sec_data[SEC_PROTOS];
    for (i = 0; i < sec_count[SEC_PROTOS]; i++) {
      const unsigned char *r = src + (size_t)i * 40u;
      dst[i].nparams = rd32le(r + 0);
      dst[i].params_off = rd32le(r + 4);
      dst[i].nconst = rd32le(r + 8);
      dst[i].const_off = rd32le(r + 12);
      dst[i].nvalues = rd32le(r + 16);
      dst[i].nblocks = rd32le(r + 20);
      dst[i].blocks_off = rd32le(r + 24);
      dst[i].nupvals = rd32le(r + 28);
      dst[i].nchildren = rd32le(r + 32);
      dst[i].children_off = rd32le(r + 36);
    }
  }
  {
    VmConst *dst = (VmConst *)out->owned[SEC_CONSTS];
    const unsigned char *src = sec_data[SEC_CONSTS];
    for (i = 0; i < sec_count[SEC_CONSTS]; i++) {
      const unsigned char *r = src + (size_t)i * 20u;
      dst[i].kind = rd32le(r + 0);
      dst[i].num_bits = rd64le(r + 4);
      dst[i].str_off = rd32le(r + 12);
      dst[i].str_len = rd32le(r + 16);
    }
  }
  {
    VmBlock *dst = (VmBlock *)out->owned[SEC_BLOCKS];
    const unsigned char *src = sec_data[SEC_BLOCKS];
    for (i = 0; i < sec_count[SEC_BLOCKS]; i++) {
      const unsigned char *r = src + (size_t)i * 20u;
      dst[i].phis_off = rd32le(r + 0);
      dst[i].nphis = rd32le(r + 4);
      dst[i].instrs_off = rd32le(r + 8);
      dst[i].ninstrs = rd32le(r + 12);
      dst[i].term = rd32le(r + 16);
    }
  }
  {
    VmInstr *dst = (VmInstr *)out->owned[SEC_INSTRS];
    const unsigned char *src = sec_data[SEC_INSTRS];
    for (i = 0; i < sec_count[SEC_INSTRS]; i++) {
      const unsigned char *r = src + (size_t)i * 44u;
      dst[i].op = rd32le(r + 0);
      dst[i].line = rd32le(r + 4);
      dst[i].dst = rd32le(r + 8);
      dst[i].a = rd32le(r + 12);
      dst[i].b = rd32le(r + 16);
      dst[i].c = rd32le(r + 20);
      dst[i].args_off = rd32le(r + 24);
      dst[i].nargs = rd32le(r + 28);
      dst[i].multi = rd32le(r + 32);
      dst[i].srcs_off = rd32le(r + 36);
      dst[i].nsrcs = rd32le(r + 40);
    }
  }
  {
    VmPhi *dst = (VmPhi *)out->owned[SEC_PHIS];
    const unsigned char *src = sec_data[SEC_PHIS];
    for (i = 0; i < sec_count[SEC_PHIS]; i++) {
      const unsigned char *r = src + (size_t)i * 12u;
      dst[i].dst = rd32le(r + 0);
      dst[i].args_off = rd32le(r + 4);
      dst[i].nargs = rd32le(r + 8);
    }
  }
  {
    VmPhiArg *dst = (VmPhiArg *)out->owned[SEC_PHIARGS];
    const unsigned char *src = sec_data[SEC_PHIARGS];
    for (i = 0; i < sec_count[SEC_PHIARGS]; i++) {
      const unsigned char *r = src + (size_t)i * 8u;
      dst[i].pred = rd32le(r + 0);
      dst[i].val = rd32le(r + 4);
    }
  }
  {
    VmTerm *dst = (VmTerm *)out->owned[SEC_TERMS];
    const unsigned char *src = sec_data[SEC_TERMS];
    for (i = 0; i < sec_count[SEC_TERMS]; i++) {
      const unsigned char *r = src + (size_t)i * 32u;
      dst[i].op = rd32le(r + 0);
      dst[i].line = rd32le(r + 4);
      dst[i].a = rd32le(r + 8);
      dst[i].b = rd32le(r + 12);
      dst[i].c = rd32le(r + 16);
      dst[i].vals_off = rd32le(r + 20);
      dst[i].nvals = rd32le(r + 24);
      dst[i].multi = rd32le(r + 28);
    }
  }
  {
    uint32_t *dst = (uint32_t *)out->owned[SEC_PARAMS];
    const unsigned char *src = sec_data[SEC_PARAMS];
    for (i = 0; i < sec_count[SEC_PARAMS]; i++)
      dst[i] = rd32le(src + (size_t)i * 4u);
  }
  {
    uint32_t *dst = (uint32_t *)out->owned[SEC_CALLARGS];
    const unsigned char *src = sec_data[SEC_CALLARGS];
    for (i = 0; i < sec_count[SEC_CALLARGS]; i++)
      dst[i] = rd32le(src + (size_t)i * 4u);
  }
  {
    uint32_t *dst = (uint32_t *)out->owned[SEC_RETVALS];
    const unsigned char *src = sec_data[SEC_RETVALS];
    for (i = 0; i < sec_count[SEC_RETVALS]; i++)
      dst[i] = rd32le(src + (size_t)i * 4u);
  }
  {
    VmClosureSrc *dst = (VmClosureSrc *)out->owned[SEC_CLOSURESRCS];
    const unsigned char *src = sec_data[SEC_CLOSURESRCS];
    for (i = 0; i < sec_count[SEC_CLOSURESRCS]; i++) {
      const unsigned char *r = src + (size_t)i * 8u;
      dst[i].kind = rd32le(r + 0);
      dst[i].val = rd32le(r + 4);
    }
  }
  {
    uint32_t *dst = (uint32_t *)out->owned[SEC_CHILDIDS];
    const unsigned char *src = sec_data[SEC_CHILDIDS];
    for (i = 0; i < sec_count[SEC_CHILDIDS]; i++)
      dst[i] = rd32le(src + (size_t)i * 4u);
  }

  out->program.version = program_version;
  out->program.entry_proto = entry_proto;
  out->program.max_phis = max_phis;
  out->program.nprotos = sec_count[SEC_PROTOS];
  out->program.protos = (const VmProto *)out->owned[SEC_PROTOS];
  out->program.nconsts = sec_count[SEC_CONSTS];
  out->program.consts = (const VmConst *)out->owned[SEC_CONSTS];
  out->program.nblocks = sec_count[SEC_BLOCKS];
  out->program.blocks = (const VmBlock *)out->owned[SEC_BLOCKS];
  out->program.ninstrs = sec_count[SEC_INSTRS];
  out->program.instrs = (const VmInstr *)out->owned[SEC_INSTRS];
  out->program.nphis = sec_count[SEC_PHIS];
  out->program.phis = (const VmPhi *)out->owned[SEC_PHIS];
  out->program.nphiargs = sec_count[SEC_PHIARGS];
  out->program.phiargs = (const VmPhiArg *)out->owned[SEC_PHIARGS];
  out->program.nterms = sec_count[SEC_TERMS];
  out->program.terms = (const VmTerm *)out->owned[SEC_TERMS];
  out->program.nparams = sec_count[SEC_PARAMS];
  out->program.params = (const uint32_t *)out->owned[SEC_PARAMS];
  out->program.ncallargs = sec_count[SEC_CALLARGS];
  out->program.callargs = (const uint32_t *)out->owned[SEC_CALLARGS];
  out->program.nretvals = sec_count[SEC_RETVALS];
  out->program.retvals = (const uint32_t *)out->owned[SEC_RETVALS];
  out->program.nsrcs = sec_count[SEC_CLOSURESRCS];
  out->program.closuresrcs =
      (const VmClosureSrc *)out->owned[SEC_CLOSURESRCS];
  out->program.nstrdata = sec_count[SEC_STRDATA];
  out->program.strdata =
      (const unsigned char *)out->owned[SEC_STRDATA];
  out->program.nchildids = sec_count[SEC_CHILDIDS];
  out->program.childids = (const uint32_t *)out->owned[SEC_CHILDIDS];

  if (validate_program(&out->program, err, err_cap) != 0)
    goto fail;
  return 0;

fail:
  lj3_seed_vm_program_free(out);
  return -1;
}

void lj3_seed_vm_program_free(VmLoadedProgram *loaded)
{
  uint32_t i;
  if (loaded == NULL) return;
  for (i = 0; i < LJ3_VM_PROG_SECTION_COUNT; i++) {
    free(loaded->owned[i]);
    loaded->owned[i] = NULL;
  }
  memset(&loaded->program, 0, sizeof(loaded->program));
}

static int read_program_file(const char *path, unsigned char **out_data,
                             size_t *out_size, char *err, size_t err_cap)
{
  FILE *f;
  long sz;
  unsigned char *buf = NULL;
  size_t size;

  *out_data = NULL;
  *out_size = 0u;
  if (path == NULL || path[0] == '\0')
    return failf(err, err_cap, "missing program file path");
  f = fopen(path, "rb");
  if (f == NULL)
    return failf(err, err_cap, "cannot open program file");
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return failf(err, err_cap, "cannot seek program file");
  }
  sz = ftell(f);
  if (sz < 0) {
    fclose(f);
    return failf(err, err_cap, "cannot determine program file size");
  }
  if ((uint64_t)sz > (uint64_t)LJ3_VM_PROG_MAX_FILE_BYTES) {
    fclose(f);
    return failf(err, err_cap, "program file exceeds maximum size");
  }
  if (fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return failf(err, err_cap, "cannot rewind program file");
  }
  size = (size_t)sz;
  if (size > 0u) {
    buf = (unsigned char *)malloc(size);
    if (buf == NULL) {
      fclose(f);
      return failf(err, err_cap, "out of memory reading program file");
    }
    if (fread(buf, 1u, size, f) != size) {
      free(buf);
      fclose(f);
      return failf(err, err_cap, "cannot read program file");
    }
  }
  if (fgetc(f) != EOF) {
    free(buf);
    fclose(f);
    return failf(err, err_cap, "program file changed during read");
  }
  if (fclose(f) != 0) {
    free(buf);
    return failf(err, err_cap, "cannot close program file");
  }
  *out_data = buf;
  *out_size = size;
  return 0;
}

int lj3_seed_vm_program_load(const char *path, VmLoadedProgram *out,
                             char *err, size_t err_cap)
{
  unsigned char *data = NULL;
  size_t size = 0u;
  int rc;
  if (err != NULL && err_cap > 0u) err[0] = '\0';
  if (out == NULL)
    return failf(err, err_cap, "missing loader output descriptor");
  memset(out, 0, sizeof(*out));
  if (read_program_file(path, &data, &size, err, err_cap) != 0)
    return -1;
  rc = lj3_seed_vm_program_parse(data, size, out, err, err_cap);
  free(data);
  return rc;
}
