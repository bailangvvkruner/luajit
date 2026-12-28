#!/usr/bin/env bash
# Static fail-closed check for the shared checkhook guard source pattern.
# Does not compile or run LuaJIT; checks definition and both call sites.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRCROOT="${CP3_SRC_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
REC="$SRCROOT/src/lj_record.c"
XI="$SRCROOT/src/lj_xi_jit.c"
fail() { echo "FAIL cp3_checkhook_source $*"; exit 1; }
[ -f "$REC" ] && [ -s "$REC" ] || fail "missing/empty src/lj_record.c: $REC"
[ -f "$XI" ] && [ -s "$XI" ] || fail "missing/empty src/lj_xi_jit.c: $XI"
grep -Fq 'void lj_record_emit_checkhook_guard(jit_State *J)' "$REC" ||
  fail "missing shared guard definition in src/lj_record.c"
grep -Fq 'IRXLOAD_VOLATILE' "$REC" ||
  fail "missing volatile XLOAD in guard definition"
grep -Fq 'J2G(J)->hookmask' "$REC" ||
  fail "missing hookmask operand in guard definition"
grep -Fq 'lj_record_emit_checkhook_guard(J);' "$REC" ||
  fail "missing ordinary recorder guard call"
grep -Fq 'lj_record_emit_checkhook_guard(J);' "$XI" ||
  fail "missing XI loop guard call"
echo "PASS cp3_checkhook_source root=$SRCROOT"
