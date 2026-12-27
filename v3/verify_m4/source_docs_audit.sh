#!/bin/bash
# Verifier-only source + documentation honesty audit for XI-SSA M4 candidate.
# Read-only: does not build or modify any file. Run inside remote workspace.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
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

# --- 1. Exact candidate identity and unchanged runtime/serializer surface ---
hashis src/lj_xi.h 80a6dcd6d7536457cb467f18c8fdb776279de98fcac193d56882d422d06e91f7
hashis src/lj_xi.c 73db889a4d784c27532467dd54cdf50de7f3c067310b55333085d4c931d3cde6
hashis src/lj_xi_lower.c 4fccef2dae3f707235ffd70afa84390efd07031afd4145e9cc2df23a23b7ab86
hashis src/lj_xi_ser.c 72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a
hashis src/lj_xi_jit.c ecdcd4211b47972c0d5758a3d43fd0f3c85c7a26f4f0d7344f7ffd20ca0e538b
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
ckgrep "selftest has M4 negative mutations" src/lj_xi_lower.c 'bad M4 TGETV key is load result'
ckgrep "selftest has M4 negative table base" src/lj_xi_lower.c 'bad M4 TGETB base is load result'
ckgrep "selftest has M4 negative string-key/byte" src/lj_xi_lower.c 'bad M4 TGETS key constant index'
ckgrep "exact M4 eligibility rejection message" src/lj_xi_jit.c 'XI IR is not eligible for M4 numeric/table loop JIT'
ckgrep "exact M4 proto rejection message" src/lj_xi_jit.c 'prototype has unsupported flags for M4 JIT'

# --- 3. Closed table-read builder and guard details ---
ckgrep "metadata FLOAD guard" src/lj_xi_jit.c 'IR_FLOAD, IRT_TAB\), base, IRFL_TAB_META'
ckgrep "metatable null EQ guard" src/lj_xi_jit.c 'IRTG\(IR_EQ, IRT_TAB\), mt, lj_ir_knull\(J, IRT_TAB\)'
ckgrep "raw table read uses lj_record_idx" src/lj_xi_jit.c 'lj_record_idx\(J, &ix\)'
ckgrep "raw table idxchain disabled" src/lj_xi_jit.c 'ix\.idxchain = 0'
ckgrep "typed numeric result normalization" src/lj_xi_jit.c 'IRCONV_NUM_INT|IR_CONV, IRT_NUM'
ckgrep "typed NUM SLOAD path" src/lj_xi_jit.c 't == IRT_NUM|xi_load_slot\(J, sc, [^)]*IRT_NUM\)'
ckgrep "typed TAB SLOAD path" src/lj_xi_jit.c 't == IRT_TAB|slottab'
ckgrep "typechecked SLOAD emission" src/lj_xi_jit.c 'IRTG\(IR_SLOAD, t\)'
ckgrep "loaded value type validation/abort" src/lj_xi_jit.c 'LJ_TRERR_BADTYPE|not numeric'
ckgrep "table PC snapshot before read" src/lj_xi_jit.c 'J->pc = bc \+ src_pc|snap_add.*table|lj_snap_add\(J\)'
cknogrep "builder has no store ops" src/lj_xi_jit.c 'IR_TSET|IR_ASTORE|IR_HSTORE|IR_FSTORE|IR_XSTORE'
cknogrep "builder has no call/metamethod ops" src/lj_xi_jit.c 'IR_CALL|IR_UREF|IR_ULOAD|IR_TNEW|IR_TDUP'
checks=$((checks + 1))
stale=$(grep -RIlE 'XI IR is not eligible for M3 numeric-loop JIT|prototype has unsupported flags for M3 JIT' src test/v3 v3/docs 2>/dev/null | wc -l)
if [ "$stale" != "0" ]; then
  fail=$((fail + 1)); echo "FAIL: stale M3 rejection strings found in $stale files"
fi

# --- 4. Documentation honesty and count drift ---
M4DOC=v3/docs/XI_SSA_M4.md
STATDOC=v3/docs/V3_STATUS.md
ckgrep "M4 doc unchanged LXIR version" "$M4DOC" 'does not\*\* change `LXIR_VERSION=4`'
ckgrep "M4 doc unchanged format 2" "$M4DOC" '`XIB1` format 2'
ckgrep "M4 doc nonclaims stores/allocs" "$M4DOC" '^enable stores, allocations'
ckgrep "M4 doc nonclaim full 3.0" "$M4DOC" 'not\*\* full[[:space:]]*$|not\*\* full LuaJIT 3\.0'
ckgrep "M4 doc nonclaim zero-warmup/bytecode" "$M4DOC" 'not zero-warmup/zero-bytecode execution'
ckgrep "M4 doc nonclaim performance" "$M4DOC" 'no performance claim'
ckgrep "M4 doc remote x64 only" "$M4DOC" 'remote x64 Linux only'
ckgrep "M4 doc arm64/rv64 unverified" "$M4DOC" 'arm64/rv64 runtime'
cknogrep "M4 doc no speedup overclaim" "$M4DOC" 'speedup|faster than|performance improvement|performance gain'
cknogrep "M4 doc no full 3.0 claim" "$M4DOC" 'full LuaJIT 3\.0 (support|compat|implementation is complete)'
cknogrep "M4 doc no zero warmup achieved" "$M4DOC" 'zero-warmup (is|achieved|implemented)'
cknogrep "M4 doc no zero bytecode achieved" "$M4DOC" 'zero-bytecode (is|achieved|implemented)'
cknogrep "M4 doc no old message claims" "$M4DOC" 'M3 numeric-loop JIT|unsupported flags for M3 JIT'

actual_lua=$(ls test/v3/*.lua 2>/dev/null | wc -l)
actual_xi=$(ls test/v3/xi_ssa_*.lua 2>/dev/null | wc -l)
ckeq "actual test/v3/*.lua count" "$actual_lua" "58"
ckeq "actual xi_ssa*.lua count" "$actual_xi" "12"
ckgrep "M4 doc documents 58 scripts" "$M4DOC" '58'
ckgrep "M4 doc documents 116 default invocations" "$M4DOC" '116'
ckgrep "M4 doc documents 118 ASan selector" "$M4DOC" '118'
ckgrep "V3_STATUS M4 count 58x2=116" "$STATDOC" '58×2=116'
ckgrep "V3_STATUS M4 ASan 59x2=118" "$STATDOC" '59 文件×2=118|ASan 59 文件'
ckgrep "V3_STATUS M4 xi 12" "$STATDOC" 'xi 12'
ckgrep "M4 doc documents closed rejections" "$M4DOC" 'stores.*TSET.*, allocations'
ckgrep "M4 doc documents M2 isolation" "$M4DOC" 'M2 isolation'
ckgrep "M4 doc documents metadata guards" "$M4DOC" 'TAB_META|metatable.*guard'

if [ "$fail" -eq 0 ]; then
  echo "PASS xi_m4_source_docs_audit checks=$checks failures=0"
  exit 0
else
  echo "FAIL xi_m4_source_docs_audit checks=$checks failures=$fail"
  exit 1
fi
