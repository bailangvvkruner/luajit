/*
** LuaJIT v3 selfhost seed M0c -- canonical external VmProgram loader.
**
** The runtime loader decodes the deterministic little-endian binary program
** format (magic "LJ3VM") emitted by the build-time generator ssa2c.lua into
** an owned, immutable VmProgram.  Program file bytes are untrusted input:
** all headers, section tables, counts, offsets, checksums and VmProgram
** invariants are validated before the engine can execute anything.  Loaded
** program metadata is allocated with libc malloc/calloc (the same ownership
** domain as vm_engine.c's frame/scratch/constant metadata, separate from the
** kernel GC heap) and released by lj3_seed_vm_program_free().
**
** Binary format v1 (all integers little-endian, no host padding):
**   Header (64 bytes):
**     0  magic[8] = "LJ3VM\0\0\0"
**     8  u32 format_version = 1
**    12  u32 program_version = VM_PROGRAM_VERSION (1)
**    16  u32 header_size = 64 + 13*16 = 272
**    20  u32 flags = 0
**    24  u64 total_size = exact file byte length (<= 16 MiB)
**    32  u32 crc32 over the whole file with bytes 32..35 treated as zero
**    36  u32 entry_proto
**    40  u32 max_phis (exact maximum PHIs in any block)
**    44  u32 section_count = 13
**    48  u32 reserved0 = 0
**    52  u32 reserved1 = 0
**    56  u64 reserved2 = 0
**   Section table at offset 64: 13 entries * 16 bytes in fixed order
**     (protos, consts, blocks, instrs, phis, phiargs, terms, params,
**      callargs, retvals, closuresrcs, strdata, childids):
**     u32 offset, u32 byte_length, u32 count, u32 reserved = 0
**   Sections are packed contiguously in that order starting at offset 272
**   with no padding/gaps/trailing bytes; byte_length == count * element_size.
**   VmConst wire record is 20 bytes: kind u32, num_bits u64 LE, str_off u32,
**   str_len u32 (C struct padding is never serialized).
*/
#ifndef LJ3_VM_LOADER_H
#define LJ3_VM_LOADER_H

#include <stddef.h>
#include <stdint.h>

#include "vm_guest.h"

#ifdef __cplusplus
extern "C" {
#endif

#define LJ3_VM_PROG_MAGIC_SIZE 8u
#define LJ3_VM_PROG_FORMAT_VERSION 1u
#define LJ3_VM_PROG_HEADER_BASE_SIZE 64u
#define LJ3_VM_PROG_SECTION_COUNT 13u
#define LJ3_VM_PROG_SECTION_ENTRY_SIZE 16u
#define LJ3_VM_PROG_HEADER_SIZE \
  (LJ3_VM_PROG_HEADER_BASE_SIZE + \
   LJ3_VM_PROG_SECTION_COUNT * LJ3_VM_PROG_SECTION_ENTRY_SIZE)
#define LJ3_VM_PROG_MAX_FILE_BYTES (16u * 1024u * 1024u)

/* Loader hard limits (checked before allocation/execution). */
#define LJ3_VM_PROG_MAX_PROTOS 4096u
#define LJ3_VM_PROG_MAX_CONSTS 1048576u
#define LJ3_VM_PROG_MAX_BLOCKS 1048576u
#define LJ3_VM_PROG_MAX_INSTRS 1048576u
#define LJ3_VM_PROG_MAX_PHIS 1048576u
#define LJ3_VM_PROG_MAX_PHIARGS 1048576u
#define LJ3_VM_PROG_MAX_TERMS 1048576u
#define LJ3_VM_PROG_MAX_PARAMS 1048576u
#define LJ3_VM_PROG_MAX_CALLARGS 1048576u
#define LJ3_VM_PROG_MAX_RETVALS 1048576u
#define LJ3_VM_PROG_MAX_SRCS 1048576u
#define LJ3_VM_PROG_MAX_STRDATA (8u * 1024u * 1024u)
#define LJ3_VM_PROG_MAX_CHILDIDS 1048576u
#define LJ3_VM_PROG_MAX_VALUES 1048576u
#define LJ3_VM_PROG_MAX_UPVALS 65536u

typedef struct VmLoadedProgram {
  VmProgram program;
  void *owned[LJ3_VM_PROG_SECTION_COUNT];
} VmLoadedProgram;

/*
** Parse/validate an in-memory program image.  Does not modify bytes; on
** success out owns freshly allocated decoded arrays and must be released
** with lj3_seed_vm_program_free().  On failure out is zeroed and err (when
** non-NULL) receives a deterministic diagnostic.  Returns 0 or -1.
*/
int lj3_seed_vm_program_parse(const unsigned char *bytes, size_t size,
                              VmLoadedProgram *out, char *err,
                              size_t err_cap);

/*
** Read, parse and validate a program file.  No program code is executed and
** no kernel state is created during loading.  Returns 0 or -1 with err set.
*/
int lj3_seed_vm_program_load(const char *path, VmLoadedProgram *out,
                             char *err, size_t err_cap);

/* Release all loader-owned program arrays and zero the descriptor. */
void lj3_seed_vm_program_free(VmLoadedProgram *loaded);

#ifdef __cplusplus
}
#endif

#endif /* LJ3_VM_LOADER_H */
