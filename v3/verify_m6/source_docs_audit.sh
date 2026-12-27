#!/bin/bash
# Verifier-only source + documentation honesty audit for frozen XI-SSA M6
# candidate (lead-frozen W2 commit 8d9f006a4365eedaa07d0b7314f9560e1e7aafd1).
# Read-only: does not build or modify any file. Run inside the remote verifier
# workspace after syncing the frozen candidate and verifier artifacts. Exact
# candidate hashes live in frozen_candidate.sha256 and fail closed on missing,
# malformed, pending, unexpected or mismatched entries.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
HASHFILE="${M6_HASHFILE:-$ROOT/v3/verify_m6/frozen_candidate.sha256}"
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
  if ! grep -Eq -- "$3" "$2" 2>/dev/null; then
    fail=$((fail + 1))
    echo "FAIL: $1 (pattern $3 not in $2)"
  fi
}
cknogrep() { # cknogrep label file pattern
  checks=$((checks + 1))
  if grep -Eq -- "$3" "$2" 2>/dev/null; then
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

# --- 1. Exact frozen candidate identity (manifest filled at candidate freeze) ---
if [ ! -f "$HASHFILE" ]; then
  fail=$((fail + 1))
  echo "FAIL: missing frozen hash manifest $HASHFILE"
else
  declare -A seen=()
  while read -r hash path extra; do
    [ -z "${hash:-}" ] && continue
    case "$hash" in \#*) continue ;; esac
    if [ -z "${path:-}" ] || [ -n "${extra:-}" ]; then
      fail=$((fail + 1))
      echo "FAIL: malformed manifest line: $hash $path $extra"
      continue
    fi
    case "$path" in
      src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/lj_record.c|src/lj_trace.c|src/lj_jit.h|src/Makefile.dep|test/v3/xi_ssa_m0.lua|test/v3/xi_ssa_m1.lua|test/v3/xi_ssa_m2.lua|test/v3/xi_ssa_preload.lua|test/v3/xi_ssa_m3.lua|test/v3/xi_ssa_m4.lua|test/v3/xi_ssa_m5.lua|test/v3/xi_ssa_m6.lua|v3/docs/XI_SSA_M3.md|v3/docs/XI_SSA_M4.md|v3/docs/XI_SSA_M5.md|v3/docs/XI_SSA_M6.md|v3/scripts/doc_check.sh|v3/README.md|v3/docs/CI_GATE.md|v3/scripts/README.md|v3/docs/V3_DESIGN.md|v3/docs/V3_STATUS.md|README.md)
        ;;
      *)
        fail=$((fail + 1))
        echo "FAIL: unexpected candidate manifest path $path"
        ;;
    esac
    if [ "$hash" = "<PENDING_FREEZE>" ]; then
      fail=$((fail + 1))
      echo "FAIL: manifest hash for $path still PENDING_FREEZE"
    elif [ ! -f "$path" ]; then
      fail=$((fail + 1))
      echo "FAIL: missing manifest file $path"
    else
      hashis "$path" "$hash"
    fi
    seen["$path"]=1
  done < "$HASHFILE"
  for req in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c \
             src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h \
             src/Makefile.dep test/v3/xi_ssa_m3.lua test/v3/xi_ssa_m4.lua \
             test/v3/xi_ssa_m5.lua test/v3/xi_ssa_m6.lua \
             v3/docs/XI_SSA_M3.md v3/docs/XI_SSA_M4.md v3/docs/XI_SSA_M5.md \
             v3/docs/XI_SSA_M6.md v3/scripts/doc_check.sh; do
    checks=$((checks + 1))
    if [ -z "${seen[$req]:-}" ]; then
      fail=$((fail + 1))
      echo "FAIL: manifest missing required path $req"
    fi
  done
fi

# Unchanged core surface: no M2/serializer/recorder/trace-core/layout edits.
hashis src/lj_xi.c 648a8184443e2e3dd1a7644ec832ed575b6dbe5c0efbeada0ed3417d503d892f
hashis src/lj_xi_ser.c 72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a
hashis src/lj_record.c dedfd6900cee0f9d6c031665c31b594e7734252ace563bed1afe9aaf586db5e8
hashis src/lj_trace.c 6115ce9e1c686db6aa6d30024274200b4e3d54a3c7b4d719ac405d5b4eab5530
hashis src/lj_jit.h 9194b66b1c2ab3abaf1b851d96c033c76233778853212acde44b063568f18200
hashis src/Makefile.dep f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454

ckgrep "LXIR_VERSION remains 4" src/lj_xi.h '#define LXIR_VERSION[[:space:]]+4'
ckgrep "XI_SER_FORMAT remains 2" src/lj_xi_ser.c '#define XI_SER_FORMAT[[:space:]]+2'
cknogrep "serializer has no eligibility flag logic" src/lj_xi_ser.c 'XI_F_JIT_ELIGIBLE|xi_compute_eligibility'
cknogrep "serializer does not serialize transient flags" src/lj_xi_ser.c 'flags.*XI_F_JIT_ELIGIBLE'
ckeq "only historical XI_LOOP flags in header" \
  "$(grep -c '^#define XI_LOOP_' src/lj_xi.h)" "2"
ckgrep "XI_LOOP_SIMPLE remains 1u" src/lj_xi.h '#define XI_LOOP_SIMPLE[[:space:]]+1u'
ckgrep "XI_LOOP_BODY_CFG remains 2u" src/lj_xi.h '#define XI_LOOP_BODY_CFG[[:space:]]+2u'
ckgrep "XI_F_JIT_ELIGIBLE still defined" src/lj_xi.h 'XI_F_JIT_ELIGIBLE'
ckgrep "transient XI_F_M6_PARAM_STORE defined as 2u" src/lj_xi.h '#define XI_F_M6_PARAM_STORE[[:space:]]+2u'
cknogrep "serializer never references transient M6 param-store flag" src/lj_xi_ser.c 'XI_F_M6_PARAM_STORE'
ckgrep "M2 runtime rejects transient flags before execution" src/lj_xi.c 'flags[[:space:]]*&[[:space:]]*~XI_F_JIT_ELIGIBLE'
ckgrep "lowerer computes parameter-table store usage" src/lj_xi_lower.c 'xi_uses_param_store\('
ckgrep "lowerer sets transient param-store flag" src/lj_xi_lower.c 'flags[[:space:]]*\|=[[:space:]]*XI_F_M6_PARAM_STORE'
ckgrep "serializer keeps XIB1 format 2" src/lj_xi_ser.c 'XI_SER_MAGIC[[:space:]]+0x31424958u'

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
cknogrep "builder has no direct table mutation shortcut" src/lj_xi_jit.c 'lj_tab_(set|newkey)\('
cknogrep "builder has no direct alloc/call emitter" src/lj_xi_jit.c 'IRT\(IR_(TNEW|TDUP|FNEW|CALL|UREF|ULOAD|USTORE)'
ckgrep "official raw table recorder used by builder" src/lj_xi_jit.c 'lj_record_idx\(J, &ix\)'
ckgrep "raw table recorder idxchain disabled" src/lj_xi_jit.c 'ix\.idxchain = 0'
ckgrep "builder meta-null FLOAD guard" src/lj_xi_jit.c 'IR_FLOAD, IRT_TAB\), .*IRFL_TAB_META|IRFL_TAB_META'
ckgrep "builder meta-null EQ guard" src/lj_xi_jit.c 'IRTG\(IR_EQ, IRT_TAB\)'
ckgrep "builder tracks last completed store source PC" src/lj_xi_jit.c 'last_effect_pc'
ckgrep "builder enforces post-effect guard source PC ordering" src/lj_xi_jit.c 'xi_check_post_effect_guard_pc'
ckgrep "builder emits exact source-PC snapshot for stores" src/lj_xi_jit.c 'xi_snap_at\(J, sc, in->srcpc\)'
ckgrep "builder rejects table-bump build for M6 store ordering" src/lj_xi_lower.c '#ifdef LUAJIT_ENABLE_TABLE_BUMP'
ckgrep "builder handles TSETV/TSETS/TSETB" src/lj_xi_jit.c 'XI_OP_TSETV|XI_OP_TSETS|XI_OP_TSETB'
ckgrep "builder uses typed numeric/table SLOAD paths" src/lj_xi_jit.c 'IRCONV_NUM_INT|IR_CONV, IRT_NUM|IRT_NUM|IRT_TAB'
ckgrep "builder uses real source PC snapshots" src/lj_xi_jit.c 'J->pc = bc \+ src_pc|src_pc|lj_snap_add\(J\)'
ckgrep "eligibility flag set only by lowerer update" src/lj_xi_lower.c 'xi_compute_eligibility\(L'
ckgrep "eligibility bit transient comment/def" src/lj_xi.h 'XI_F_JIT_ELIGIBLE'
ckgrep "verifier recomputes eligibility on preload" src/lj_xi_lower.c '!xi_compute_eligibility\(L, pt, xi\)'
ckgrep "lowerer handles TSETV metadata" src/lj_xi_lower.c 'XI_OP_TSETV'
ckgrep "lowerer handles TSETS metadata" src/lj_xi_lower.c 'XI_OP_TSETS'
ckgrep "lowerer handles TSETB metadata" src/lj_xi_lower.c 'XI_OP_TSETB'
ckgrep "lowerer validates table store metadata" src/lj_xi_lower.c 'TSET|table store|store.*eligib|eligib.*store'
ckgrep "lowerer has table store selftest negatives" src/lj_xi_lower.c 'TSETS|TSETV|TSETB|table store'
ckgrep "verifier checks CFG/PHI metadata" src/lj_xi_lower.c 'PHI arity mismatch|duplicate PHI slot|PHI slot out of range'
ckgrep "exact M6 eligibility rejection message" src/lj_xi_jit.c 'XI IR is not eligible for M6 table-store loop JIT'
ckgrep "exact M6 proto rejection message" src/lj_xi_jit.c 'prototype has unsupported flags for M6 JIT'
cknogrep "no stale M5 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M5 branch/PHI loop JIT'
cknogrep "no stale M5 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M5 JIT'
cknogrep "no stale M4 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M4 numeric/table loop JIT'
cknogrep "no stale M4 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M4 JIT'
cknogrep "no stale M3 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M3 numeric-loop JIT'
cknogrep "no stale M3 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M3 JIT'
checks=$((checks + 1))
stale=$(grep -RIlE 'XI IR is not eligible for M[345]|prototype has unsupported flags for M[345] JIT' src 2>/dev/null | wc -l)
if [ "$stale" != "0" ]; then
  fail=$((fail + 1)); echo "FAIL: stale M3/M4/M5 rejection strings found in $stale source files"
fi
cknogrep "no M6 table bump dependency" src/lj_xi_jit.c 'LUAJIT_ENABLE_TABLE_BUMP.*defined|rec_idx_bump\('

# --- 3. Documentation honesty and verifier artifact presence ---
M6DOC=v3/docs/XI_SSA_M6.md
ckgrep "M6 implementation design doc exists" "$M6DOC" 'M6|table|store'
ckgrep "M6 doc table stores/effect safety" "$M6DOC" 'table.*store|store.*table|effect'
ckgrep "M6 doc unchanged LXIR version" "$M6DOC" 'LXIR_VERSION[= ]*4|LXIR v4'
ckgrep "M6 doc unchanged format 2" "$M6DOC" 'XIB1.*format 2|format 2.*XIB1'
ckgrep "M6 doc nonclaim calls/allocations/strings" "$M6DOC" 'calls|allocations|strings'
ckgrep "M6 doc nonclaim GC values/full VM" "$M6DOC" 'GC values|GCV|table values|function|full LuaJIT 3\.0|not.*full|非.*完整'
ckgrep "M6 doc remote x64 only" "$M6DOC" 'remote x64|x64.*remote|x64 Linux'
ckgrep "M6 doc arm64/rv64 unverified" "$M6DOC" 'arm64|rv64'
cknogrep "M6 doc no quantitative speedup overclaim" "$M6DOC" '[0-9]+([.][0-9]+)?x speedup|speedup of [0-9]|performance gain of [0-9]|faster than [^.]*M[0-9]'
cknogrep "M6 doc no full 3.0 claim" "$M6DOC" 'full LuaJIT 3\.0 (support|compat|implementation) (is )?(complete|achieved|implemented)'
cknogrep "M6 doc no zero warmup achieved" "$M6DOC" 'zero-warmup (is )?(achieved|implemented)|achieves zero-warmup'
cknogrep "M6 doc no zero bytecode achieved" "$M6DOC" 'zero-bytecode (is )?(achieved|implemented)|achieves zero-bytecode'
ckgrep "M6 doc active eligibility message" "$M6DOC" 'XI IR is not eligible for M6 table-store loop JIT'
ckgrep "M6 doc active proto message" "$M6DOC" 'prototype has unsupported flags for M6 JIT'
for f in test/v3/xi_ssa_m6_diff.lua v3/verify_m6/trace_audit.lua \
         v3/verify_m6/ir_metadata_audit.lua v3/verify_m6/source_docs_audit.sh \
         v3/verify_m6/frozen_candidate.sha256 \
         v3/verify_m6/remote_build.sh v3/verify_m6/remote_candidate.sh \
         v3/verify_m6/remote_aux.sh v3/verify_m6/remote_probe.sh \
         v3/verify_m6/remote_verify_core.sh v3/verify_m6/remote_repeat.sh \
         v3/verify_m6/remote_determinism.sh v3/verify_m6/remote_stress.sh \
         v3/docs/XI_SSA_M6_PROOF.md; do
  checks=$((checks + 1))
  if [ ! -f "$f" ]; then
    fail=$((fail + 1)); echo "FAIL: missing verifier artifact $f"
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "PASS xi_m6_source_docs_audit checks=$checks failures=0"
  exit 0
else
  echo "FAIL xi_m6_source_docs_audit checks=$checks failures=$fail"
  exit 1
fi
