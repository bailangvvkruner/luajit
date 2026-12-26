/*
** LuaJIT v3 selfhost seed M0b -- generic guest IR/bytecode VM engine API.
**
** The engine is independent of any particular guest: it interprets a
** VmProgram data table over the owned kernel heap/GC/roots.  It supports
** multiple guest functions, explicit call frames, non-tail/recursive calls,
** 0/1/2+ return values, PHIs, tables/strings/numeric values, closures/cells
** and a fixed recursion depth limit.
*/
#ifndef LJ3_VM_ENGINE_H
#define LJ3_VM_ENGINE_H

#include <stdint.h>
#include <stdio.h>

#include "kabi.h"
#include "vm_guest.h"

#ifdef __cplusplus
extern "C" {
#endif

#ifndef LJ3_VM_MAX_FRAMES
#define LJ3_VM_MAX_FRAMES 256u
#endif

#define LJ3_VM_ERROR_MAX 256u

typedef struct VmError {
  char msg[LJ3_VM_ERROR_MAX];
} VmError;

typedef struct VmStats {
  uint64_t frames_pushed;   /* entry frame + nested guest call frames */
  uint64_t calls;           /* CALL0/CALL1/CALLM instructions executed */
  uint64_t returns;         /* RETURN terminators executed */
  uint64_t instrs;          /* non-terminator instructions executed */
  uint64_t blocks;          /* block entries executed */
  uint64_t phi_exec;        /* PHI nodes executed */
  uint64_t return_values;   /* total values returned across all returns */
  uint64_t zero_returns;    /* returns with 0 values */
  uint64_t multi_returns;   /* returns with >= 2 values */
  uint64_t max_return_values;
  uint64_t max_depth;       /* maximum active guest frame depth */
} VmStats;

/*
** Run program entry with args[0..nargs-1] and copy up to out_cap results
** into out (out_count receives the total number of returned values).  The
** entry prototype must have no upvalues (enforced by the generator); a
** closure object is created for it and called through the generic frame
** machinery.  The returned KVal objects are only guaranteed rooted while the
** call is active; callers that need objects across later GC must root them.
** Returns 0 on success, or -1 with err.msg set on an engine/runtime error
** (kernel panics still exit the process deterministically via k_panic).
** All frames, marshalling buffers and kernel root frames are cleaned up on
** both success and engine error.
*/
int lj3_seed_vm_run(KState *ks, const VmProgram *prog,
                    const KVal *args, uint32_t nargs,
                    KVal *out, uint32_t out_cap, uint32_t *out_count,
                    VmStats *stats, VmError *err);

/* Deterministic textual dump of the generic program data/metadata. */
void lj3_seed_vm_dump(FILE *out, const VmProgram *prog);

/* Opcode name helper used by the dumper/diagnostics. */
const char *lj3_seed_vm_op_name(uint32_t op);

#ifdef __cplusplus
}
#endif

#endif /* LJ3_VM_ENGINE_H */
