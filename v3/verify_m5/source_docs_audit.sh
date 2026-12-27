#!/bin/bash
# Verifier-only source + documentation honesty audit for frozen XI-SSA M5
# candidate. Read-only: does not build or modify any file. Run inside the
# remote verifier workspace after syncing the frozen candidate and verifier
# artifacts. Exact candidate hashes live in frozen_candidate.sha256 and are
# filled by W3 when the lead freezes the W2 candidate SHA.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
HASHFILE="${M5_HASHFILE:-$ROOT/v3/verify_m5/frozen_candidate.sha256}"
fail=0
checks=0
ck() {
  checks=$((checks + 1))
  if ! "$@"; then
    fail=$((fail + 1))
    echo "FAIL: $*"
  fi
}
ckeq() { # ckeq label got want
  checks=$((checks + 1))
  if [ "$2" != "$3" ]; then
    fail=$((fail + 1))
    echo "FAIL: $1 got=$2 want=$3"
  fi
}
ckgrep() { # ckgrep label file pattern
  checks=$((checks + 1))
  if ! grep -Eq -- "$3" "$2"; then
    fail=$((fail + 1))
    echo "FAIL: $1 (pattern $3 not in $2)"
  fi
}
cknogrep() { # cknogrep label file pattern
  checks=$((checks + 1))
  if grep -Eq -- "$3" "$2"; then
    fail=$((fail + 1))
    echo "FAIL: $1 (forbidden pattern $3 in $2)"
  fi
}
hashis() { # hashis file expected
  checks=$((checks + 1))
  local got
  got=$(sha256sum "$1" | awk '{print $1}')
  if [ "$got" != "$2" ]; then
    fail=$((fail + 1))
    echo "FAIL: hash $1 got=$got want=$2"
  fi
}
expected_hash() {
  awk -v p="$1" '$2 == p { print $1; exit }' "$HASHFILE" 2>/dev/null
}

# --- 1. Exact frozen candidate identity (manifest filled at candidate freeze) ---
if [ ! -f "$HASHFILE" ]; then
  fail=$((fail + 1))
  echo "FAIL: missing frozen hash manifest $HASHFILE"
else
  for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c \
           src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h \
           src/Makefile.dep; do
    want=$(expected_hash "$f")
    if [ -z "$want" ]; then
      fail=$((fail + 1))
      echo "FAIL: missing manifest hash for $f"
    elif [ "$want" = "<PENDING_FREEZE>" ]; then
      fail=$((fail + 1))
      echo "FAIL: manifest hash for $f still PENDING_FREEZE"
    else
      hashis "$f" "$want"
    fi
  done
fi

# Unchanged core surface (M5 must keep v4/format 2 and official hooks).
hashis src/lj_xi.c 73db889a4d784c27532467dd54cdf50de7f3c067310b55333085d4c931d3cde6
hashis src/lj_xi_ser.c 72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a
hashis src/lj_record.c dedfd6900cee0f9d6c031665c31b594e7734252ace563bed1afe9aaf586db5e8
hashis src/lj_trace.c 6f63f9cb3ca6623df1df6eed558cfab880d0153337df1d41bc376659bbc9516f
hashis src/lj_jit.h 42c96ec298296ae0e71ccfa92ba06086629782122d95af4c98fa73d287c92881
hashis src/Makefile.dep cd8eec10ef6d5c67a3f85d383ef043f7585c6c6d1c326eb6fb06e5f34e6f98e3

ckgrep "LXIR_VERSION remains 4" src/lj_xi.h '#define LXIR_VERSION[[:space:]]+4'
ckgrep "XI_SER_FORMAT remains 2" src/lj_xi_ser.c '#define XI_SER_FORMAT[[:space:]]+2'
cknogrep "serializer has no eligibility flag logic" src/lj_xi_ser.c 'XI_F_JIT_ELIGIBLE|xi_compute_eligibility'
cknogrep "serializer does not serialize transient flags" src/lj_xi_ser.c 'flags.*XI_F_JIT_ELIGIBLE'

# --- 2. Official root/side hooks only, no fake trace/mcode path ---
ckgrep "root hook call in lj_record.c" src/lj_record.c 'lj_xi_jit_record_loop\(J\)'
ckeq "root hook calls in lj_record.c" "$(grep -c 'lj_xi_jit_record_loop(' src/lj_record.c)" "1"
ckgrep "root blocked hook in lj_trace.c" src/lj_trace.c 'lj_xi_jit_root_blocked\(J\)'
ckgrep "side blocked hook in lj_trace.c" src/lj_trace.c 'lj_xi_jit_side_blocked\(J\)'
ckeq "root blocked calls in lj_trace.c" "$(grep -c 'lj_xi_jit_root_blocked(' src/lj_trace.c)" "1"
ckeq "side blocked calls in lj_trace.c" "$(grep -c 'lj_xi_jit_side_blocked(' src/lj_trace.c)" "1"
ckgrep "builder uses official IR emitter/folder" src/lj_xi_jit.c 'lj_opt_fold|lj_ir_emit'
ckgrep "builder uses official snapshots" src/lj_xi_jit.c 'lj_snap_add\(J\)'
ckgrep "builder uses official loop stop" src/lj_xi_jit.c 'lj_record_stop\(J, LJ_TRLINK_LOOP'
cknogrep "builder has no direct mcode/asm writes" src/lj_xi_jit.c 'J->cur\.mcode|T->mcode|asm_[A-Za-z]|lj_asm_'
cknogrep "builder has no direct bytecode patch" src/lj_xi_jit.c 'setbc_|BC_JLOOP.*tr =|patch.*BC_LOOP'
ckgrep "eligibility flag set only by lowerer update" src/lj_xi_lower.c 'xi_compute_eligibility\(L'
ckgrep "eligibility bit transient comment/def" src/lj_xi.h 'XI_F_JIT_ELIGIBLE'
ckgrep "verifier recomputes eligibility on preload" src/lj_xi_lower.c '!xi_compute_eligibility\(L, pt, xi\)'
ckgrep "selftest has M5 negative metadata mutations" src/lj_xi_lower.c 'M5'
ckgrep "verifier checks CFG/PHI metadata" src/lj_xi_lower.c 'PHI arity mismatch|duplicate PHI slot|PHI slot out of range'
ckgrep "exact M5 eligibility rejection message" src/lj_xi_jit.c 'XI IR is not eligible for M5 branch/PHI loop JIT'
ckgrep "exact M5 proto rejection message" src/lj_xi_jit.c 'prototype has unsupported flags for M5 JIT'
cknogrep "no stale M4 eligibility message in source" src/lj_xi_jit.c 'XI IR is not eligible for M4 numeric/table loop JIT'
cknogrep "no stale M4 proto message in source" src/lj_xi_jit.c 'prototype has unsupported flags for M4 JIT'
cknogrep "no stale M3 eligibility message in source" src/lj_xi_jit.c 'XI IR is not eligible for M3 numeric-loop JIT'
cknogrep "no stale M3 proto message in source" src/lj_xi_jit.c 'prototype has unsupported flags for M3 JIT'

# --- 3. Closed branch/table builder and guard details ---
ckgrep "metadata FLOAD guard" src/lj_xi_jit.c 'IR_FLOAD, IRT_TAB\), base, IRFL_TAB_META'
ckgrep "metatable null EQ guard" src/lj_xi_jit.c 'IRTG\(IR_EQ, IRT_TAB\), mt, lj_ir_knull\(J, IRT_TAB\)'
ckgrep "raw table read uses lj_record_idx" src/lj_xi_jit.c 'lj_record_idx\(J, &ix\)'
ckgrep "raw table idxchain disabled" src/lj_xi_jit.c 'ix\.idxchain = 0'
ckgrep "typed numeric result normalization" src/lj_xi_jit.c 'IRCONV_NUM_INT|IR_CONV, IRT_NUM'
ckgrep "typed NUM SLOAD path" src/lj_xi_jit.c 'IRT_NUM|t == IRT_NUM'
ckgrep "typed TAB SLOAD path" src/lj_xi_jit.c 'IRT_TAB|slottab'
ckgrep "typechecked SLOAD emission" src/lj_xi_jit.c 'IRTG\(IR_SLOAD, t\)|IR_SLOAD'
ckgrep "loaded value type validation/abort" src/lj_xi_jit.c 'LJ_TRERR_BADTYPE|not numeric'
ckgrep "table PC snapshot before read" src/lj_xi_jit.c 'J->pc = bc \+ src_pc|lj_snap_add\(J\)'
ckgrep "builder emits conditional branches" src/lj_xi_jit.c 'XI_OP_BRTRUE|XI_OP_BRFALSE|BRTRUE|BRFALSE'
ckgrep "builder resolves CFG/PHI metadata" src/lj_xi_jit.c 'XIPhi|phi|nphis'
ckgrep "builder uses loop metadata / BODY_CFG" src/lj_xi_jit.c 'XILoop|loop|loops\['
cknogrep "builder has no store ops" src/lj_xi_jit.c 'IR_TSET|IR_ASTORE|IR_HSTORE|IR_FSTORE|IR_XSTORE'
cknogrep "builder has no call/metamethod/alloc ops" src/lj_xi_jit.c 'IR_CALL|IR_UREF|IR_ULOAD|IR_TNEW|IR_TDUP'
checks=$((checks + 1))
stale=$(grep -RIlE 'XI IR is not eligible for M3 numeric-loop JIT|prototype has unsupported flags for M3 JIT' src 2>/dev/null | wc -l)
if [ "$stale" != "0" ]; then
  fail=$((fail + 1)); echo "FAIL: stale M3 rejection strings found in $stale source files"
fi

# --- 4. Documentation honesty and verifier artifact presence ---
M5DOC=v3/docs/XI_SSA_M5.md
ckgrep "M5 implementation design doc exists" "$M5DOC" 'M5|branch|PHI'
ckgrep "M5 doc unchanged LXIR version" "$M5DOC" 'LXIR_VERSION[= ]*4|LXIR v4'
ckgrep "M5 doc unchanged format 2" "$M5DOC" 'XIB1.*format 2|format 2.*XIB1'
ckgrep "M5 doc nonclaim stores/allocations/calls" "$M5DOC" 'stores|allocations|calls'
ckgrep "M5 doc nonclaim globals/varargs/side traces" "$M5DOC" 'globals|varargs|side traces'
ckgrep "M5 doc nonclaim full 3.0" "$M5DOC" 'not.*full|非.*完整|full LuaJIT 3\.0'
ckgrep "M5 doc remote x64 only" "$M5DOC" 'remote x64|x64.*remote|x64 Linux'
ckgrep "M5 doc arm64/rv64 unverified" "$M5DOC" 'arm64|rv64'
cknogrep "M5 doc no speedup overclaim" "$M5DOC" 'speedup|faster than|performance improvement|performance gain'
cknogrep "M5 doc no full 3.0 claim" "$M5DOC" 'full LuaJIT 3\.0 (support|compat|implementation is complete)'
cknogrep "M5 doc no zero warmup achieved" "$M5DOC" 'zero-warmup (is|achieved|implemented)'
cknogrep "M5 doc no zero bytecode achieved" "$M5DOC" 'zero-bytecode (is|achieved|implemented)'
cknogrep "M5 doc no old M3 message claims" "$M5DOC" 'M3 numeric-loop JIT|unsupported flags for M3 JIT'
for f in test/v3/xi_ssa_m5_diff.lua v3/verify_m5/trace_audit.lua \
         v3/verify_m5/ir_metadata_audit.lua v3/verify_m5/source_docs_audit.sh \
         v3/docs/XI_SSA_M5_PROOF.md; do
  checks=$((checks + 1))
  if [ ! -f "$f" ]; then
    fail=$((fail + 1)); echo "FAIL: missing verifier artifact $f"
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "PASS xi_m5_source_docs_audit checks=$checks failures=0"
  exit 0
else
  echo "FAIL xi_m5_source_docs_audit checks=$checks failures=$fail"
  exit 1
fi
