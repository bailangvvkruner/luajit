#!/bin/bash
# Verifier-only source + documentation honesty audit for frozen XI-SSA M7
# candidate. Read-only: does not build or modify any file. Run inside the
# remote verifier workspace after syncing the frozen candidate and verifier
# artifacts. Exact candidate hashes live in frozen_candidate.sha256 and fail
# closed on missing, malformed, pending, unexpected or mismatched entries.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
HASHFILE="${M7_HASHFILE:-$ROOT/v3/verify_m7/frozen_candidate.sha256}"
CHECKS=0
FAIL=0
ck() {
  CHECKS=$((CHECKS + 1))
  if ! "$@"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: $*"
  fi
}
ckeq() {
  CHECKS=$((CHECKS + 1))
  if [ "$2" != "$3" ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: $1 got=$2 want=$3"
  fi
}
ckgrep() {
  CHECKS=$((CHECKS + 1))
  if ! grep -Eq -- "$3" "$2" 2>/dev/null; then
    FAIL=$((FAIL + 1)); echo "FAIL: $1 (pattern $3 not in $2)"
  fi
}
cknogrep() {
  CHECKS=$((CHECKS + 1))
  if grep -Eq -- "$3" "$2" 2>/dev/null; then
    FAIL=$((FAIL + 1)); echo "FAIL: $1 (forbidden pattern $3 in $2)"
  fi
}
hashis() {
  CHECKS=$((CHECKS + 1))
  local got
  got=$(sha256sum "$1" | awk '{print $1}')
  if [ "$got" != "$2" ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: hash $1 got=$got want=$2"
  fi
}

# --- 1. Manifest fail-closed identity: 9 core + 5 candidate tests + 5 docs ---
REQUIRED_CORE="src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h src/Makefile.dep"
REQUIRED_CAND="test/v3/xi_ssa_m3.lua test/v3/xi_ssa_m4.lua test/v3/xi_ssa_m5.lua test/v3/xi_ssa_m6.lua test/v3/xi_ssa_m7.lua v3/docs/XI_SSA_M3.md v3/docs/XI_SSA_M4.md v3/docs/XI_SSA_M5.md v3/docs/XI_SSA_M6.md v3/docs/XI_SSA_M7.md"
OPTIONAL_CAND="test/v3/xi_ssa_m0.lua test/v3/xi_ssa_m1.lua test/v3/xi_ssa_m2.lua test/v3/xi_ssa_preload.lua"
if [ ! -f "$HASHFILE" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL: missing frozen hash manifest $HASHFILE"
else
  declare -A seen=()
  while read -r hash path extra; do
    [ -z "${hash:-}" ] && continue
    case "$hash" in \#*) continue ;; esac
    if [ -z "${path:-}" ] || [ -n "${extra:-}" ]; then
      FAIL=$((FAIL + 1)); echo "FAIL: malformed manifest line: $hash $path $extra"
      continue
    fi
    case " $REQUIRED_CORE $REQUIRED_CAND $OPTIONAL_CAND " in
      *" $path "*) ;;
      *)
        FAIL=$((FAIL + 1))
        echo "FAIL: unexpected/forbidden candidate manifest path $path"
        ;;
    esac
    if [ "$hash" = "<PENDING_FREEZE>" ]; then
      FAIL=$((FAIL + 1)); echo "FAIL: manifest hash for $path still PENDING_FREEZE"
    elif [ ! -f "$path" ]; then
      FAIL=$((FAIL + 1)); echo "FAIL: missing manifest file $path"
    else
      hashis "$path" "$hash"
    fi
    seen["$path"]=1
  done < "$HASHFILE"
  for req in $REQUIRED_CORE $REQUIRED_CAND; do
    CHECKS=$((CHECKS + 1))
    if [ -z "${seen[$req]:-}" ]; then
      FAIL=$((FAIL + 1)); echo "FAIL: manifest missing required path $req"
    fi
  done
fi

# --- 2. Allowed source scope: only src/lj_xi.c, lj_xi_lower.c, lj_xi_jit.c
# and (if lead-approved, non-serialized) lj_xi.h may differ from base. The
# aggregate digest covers every other file under src/ from integration base
# 1f36f4b8 (record/trace/ser/snap/opt/asm/meta/strscan/tab/gc/ir/vm/etc.).
AG_BASE=7101e09b1913eb0e3bf4b039d2f18e1cd86fa10f2d2b5e73568101fdab2c9566
AG_LIST="$ROOT/v3/verify_m7/base_source_paths.txt"
AG_GOT=$(while IFS= read -r p; do
  if [ -f "$p" ]; then sha256sum "$p"; else echo "MISSING $p"; fi
done < "$AG_LIST" | sha256sum | awk '{print $1}')
ckeq "all non-lj_xi* source files match base integration bytes" "$AG_GOT" "$AG_BASE"
hashis src/lj_xi_ser.c 72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a
hashis src/lj_record.c dedfd6900cee0f9d6c031665c31b594e7734252ace563bed1afe9aaf586db5e8
hashis src/lj_trace.c 6115ce9e1c686db6aa6d30024274200b4e3d54a3c7b4d719ac405d5b4eab5530
hashis src/lj_jit.h 9194b66b1c2ab3abaf1b851d96c033c76233778853212acde44b063568f18200
hashis src/Makefile.dep f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454

ckgrep "LXIR_VERSION remains 4" src/lj_xi.h '#define LXIR_VERSION[[:space:]]+4'
ckgrep "XI_SER_FORMAT remains 2" src/lj_xi_ser.c '#define XI_SER_FORMAT[[:space:]]+2'
ckgrep "serializer keeps XIB1 format 2" src/lj_xi_ser.c 'XI_SER_MAGIC[[:space:]]+0x31424958u'
cknogrep "serializer has no eligibility flag logic" src/lj_xi_ser.c 'XI_F_JIT_ELIGIBLE|xi_compute_eligibility'
cknogrep "serializer does not reference transient flags" src/lj_xi_ser.c 'XI_F_M6_PARAM_STORE|XI_F_M7|XI_F_COERCE'
ckeq "only historical XI_LOOP flags in header" \
  "$(grep -c '^#define XI_LOOP_' src/lj_xi.h)" "2"
ckgrep "XI_LOOP_SIMPLE remains 1u" src/lj_xi.h '#define XI_LOOP_SIMPLE[[:space:]]+1u'
ckgrep "XI_LOOP_BODY_CFG remains 2u" src/lj_xi.h '#define XI_LOOP_BODY_CFG[[:space:]]+2u'
ckgrep "XI_F_JIT_ELIGIBLE still defined" src/lj_xi.h 'XI_F_JIT_ELIGIBLE'
ckgrep "transient XI_F_M6_PARAM_STORE defined as 2u" src/lj_xi.h '#define XI_F_M6_PARAM_STORE[[:space:]]+2u'
ckgrep "M2 runtime rejects transient flags before execution" src/lj_xi.c 'flags[[:space:]]*&[[:space:]]*~XI_F_JIT_ELIGIBLE'
cknogrep "no new M7 serialized opcode names" src/lj_xi.h 'XI_OP_(STRTO|COERCE|CONV|PARSE)'
cknogrep "serializer does not reference STRTO/coercion" src/lj_xi_ser.c 'STRTO|coerc|strscan|lj_meta'
ckgrep "eligibility recomputed on preload" src/lj_xi_lower.c '!xi_compute_eligibility\(L, pt, xi\)'

# --- 3. M7 official reuse and no-bypass source audit ---
ckgrep "M2 uses official lj_strscan parser" src/lj_xi.c 'lj_strscan_(num|number|numberobj|scan)'
ckgrep "M2 uses official arithmetic fold" src/lj_xi.c 'lj_vm_foldarith'
cknogrep "M2 has no custom string parser" src/lj_xi.c 'strtod|strtof|strtoul|strtol|atof|sscanf|str2num_custom|manual_str'
cknogrep "M2 has no custom metamethod/error dispatch" src/lj_xi.c 'lj_meta_(arith|comp|cat|len)|lj_meta_call'
ckgrep "builder uses official guarded IRTG(IR_STRTO, IRT_NUM)" src/lj_xi_jit.c 'IRTG\(IR_STRTO,[[:space:]]*IRT_NUM\)'
cknogrep "builder emits no raw unguarded IR_STRTO" src/lj_xi_jit.c 'IRTN?\(IR_STRTO'
cknogrep "lowerer/builder have no custom numeric parser" src/lj_xi_lower.c 'strtod|strtof|strtoul|strtol|atof|sscanf|lj_strscan_scan'
cknogrep "builder has no custom numeric parser" src/lj_xi_jit.c 'strtod|strtof|strtoul|strtol|atof|sscanf|lj_strscan_scan'
cknogrep "builder has no direct mcode/asm writes" src/lj_xi_jit.c 'J->cur\.mcode|T->mcode|asm_[A-Za-z]|lj_asm_'
cknogrep "builder has no direct bytecode patch" src/lj_xi_jit.c 'setbc_|BC_JLOOP.*tr =|patch.*BC_LOOP'
cknogrep "builder has no direct table mutation shortcut" src/lj_xi_jit.c 'lj_tab_(set|newkey)\('
cknogrep "builder has no direct alloc/call emitter" src/lj_xi_jit.c 'IRT\(IR_(TNEW|TDUP|FNEW|CALL|UREF|ULOAD|USTORE)'
cknogrep "builder has no custom metamethod call emitter" src/lj_xi_jit.c 'lj_meta_arith|lj_meta_call|lj_meta_cat|lj_meta_len'
ckgrep "builder uses official IR emitter/folder" src/lj_xi_jit.c 'lj_opt_fold|lj_ir_emit'
ckgrep "builder uses official snapshots" src/lj_xi_jit.c 'lj_snap_add\(J\)'
ckgrep "builder uses official loop stop" src/lj_xi_jit.c 'lj_record_stop\(J, LJ_TRLINK_LOOP'
ckgrep "builder uses official raw table recorder" src/lj_xi_jit.c 'lj_record_idx\(J, &ix\)'
ckgrep "raw table recorder idxchain disabled" src/lj_xi_jit.c 'ix\.idxchain = 0'
ckgrep "builder meta-null FLOAD guard" src/lj_xi_jit.c 'IRFL_TAB_META'
ckgrep "builder meta-null EQ guard" src/lj_xi_jit.c 'IRTG\(IR_EQ, IRT_TAB\)'
ckgrep "builder tracks last completed store source PC" src/lj_xi_jit.c 'last_effect_pc'
ckgrep "builder enforces post-effect guard source PC ordering" src/lj_xi_jit.c 'xi_check_post_effect_guard_pc'
ckgrep "builder emits exact source-PC snapshots" src/lj_xi_jit.c 'xi_snap_at\(J, sc, in->srcpc\)'
ckgrep "builder handles table load opcodes TGETV/TGETS/TGETB" src/lj_xi_jit.c 'XI_OP_TGETV|XI_OP_TGETS|XI_OP_TGETB'
for op in ADD SUB MUL DIV MOD; do
  ckgrep "builder handles XI_OP_$op" src/lj_xi_jit.c "XI_OP_$op"
  ckgrep "lowerer handles XI_OP_$op" src/lj_xi_lower.c "XI_OP_$op"
done
ckgrep "lowerer validates TGET/TSET metadata" src/lj_xi_lower.c 'XI_OP_TSETV'
ckgrep "lowerer validates TGET metadata" src/lj_xi_lower.c 'XI_OP_TGETV'
ckgrep "lowerer rejects table-bump store ordering" src/lj_xi_lower.c '#ifdef LUAJIT_ENABLE_TABLE_BUMP'
cknogrep "builder does not rely on table bump" src/lj_xi_jit.c 'LUAJIT_ENABLE_TABLE_BUMP.*defined|rec_idx_bump\('
ckgrep "official root hook call in lj_record.c" src/lj_record.c 'lj_xi_jit_record_loop\(J\)'
ckeq "root hook calls in lj_record.c" "$(grep -c 'lj_xi_jit_record_loop(' src/lj_record.c)" "1"
ckgrep "root blocked hook in lj_trace.c" src/lj_trace.c 'lj_xi_jit_root_blocked\(J\)'
ckgrep "side blocked hook in lj_trace.c" src/lj_trace.c 'lj_xi_jit_side_blocked\(J\)'
ckeq "root blocked calls in lj_trace.c" "$(grep -c 'lj_xi_jit_root_blocked(' src/lj_trace.c)" "1"
ckeq "side blocked calls in lj_trace.c" "$(grep -c 'lj_xi_jit_side_blocked(' src/lj_trace.c)" "1"
ckgrep "exact M7 eligibility rejection message" src/lj_xi_jit.c 'XI IR is not eligible for M7 coercion/table-store loop JIT'
ckgrep "exact M7 proto rejection message" src/lj_xi_jit.c 'prototype has unsupported flags for M7 JIT'
cknogrep "no stale M6 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M6 table-store loop JIT'
cknogrep "no stale M6 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M6 JIT'
cknogrep "no stale M5 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M5 branch/PHI loop JIT'
cknogrep "no stale M5 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M5 JIT'
cknogrep "no stale M4 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M4 numeric/table loop JIT'
cknogrep "no stale M4 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M4 JIT'
cknogrep "no stale M3 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M3 numeric-loop JIT'
cknogrep "no stale M3 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M3 JIT'
CHECKS=$((CHECKS + 1))
stale=$(grep -RIlE 'XI IR is not eligible for M[3456]|prototype has unsupported flags for M[3456] JIT' src 2>/dev/null | wc -l)
if [ "$stale" != "0" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL: stale old M3-M6 rejection strings found in $stale source files"
fi

# --- 4. Documentation honesty and verifier artifact presence ---
M7DOC=v3/docs/XI_SSA_M7.md
ckgrep "M7 implementation design doc exists" "$M7DOC" 'M7|coercion|fallback_coercion'
ckgrep "M7 doc official coercion path" "$M7DOC" 'IR_STRTO|lj_strscan_num|lj_vm_foldarith'
ckgrep "M7 doc guard/snapshot ordering" "$M7DOC" 'snapshot|source-PC|source PC'
ckgrep "M7 doc unchanged LXIR version 4" "$M7DOC" 'LXIR_VERSION[= ]*4|LXIR v4'
ckgrep "M7 doc unchanged XIB1 format 2" "$M7DOC" 'XIB1.*format 2|format 2.*XIB1'
ckgrep "M7 doc nonclaim helper calls" "$M7DOC" 'call_helper_loop|helper call|helpers'
ckgrep "M7 doc nonclaim allocations/string ops" "$M7DOC" 'alloc|CAT|LEN'
ckgrep "M7 doc nonclaim GC values/full VM" "$M7DOC" 'GC values|GCV|full LuaJIT 3\.0|not.*full|非.*完整'
ckgrep "M7 doc identifies W2 implementation/non-proof status" "$M7DOC" 'not a proof|W2 implementation document'
ckgrep "M7 doc candidate scope is x64" "$M7DOC" 'coord/x64/|x64'
cknogrep "M7 doc makes no arm64/rv64 support claim" "$M7DOC" 'arm64[^.]*(supported|implemented|verified)|rv64[^.]*(supported|implemented|verified)|supported on (arm64|rv64)|validated on (arm64|rv64)'
cknogrep "M7 doc no quantitative speedup overclaim" "$M7DOC" '[0-9]+([.][0-9]+)?x speedup|speedup of [0-9]|performance gain of [0-9]|faster than [^.]*M[0-9]'
cknogrep "M7 doc no full 3.0 claim" "$M7DOC" 'full LuaJIT 3\.0 (support|compat|implementation) (is )?(complete|achieved|implemented)'
cknogrep "M7 doc no zero warmup achieved" "$M7DOC" 'zero-warmup (is )?(achieved|implemented)|achieves zero-warmup'
cknogrep "M7 doc no zero bytecode achieved" "$M7DOC" 'zero-bytecode (is )?(achieved|implemented)|achieves zero-bytecode'
ckgrep "M7 doc active eligibility message" "$M7DOC" 'XI IR is not eligible for M7 coercion/table-store loop JIT'
ckgrep "M7 doc active proto message" "$M7DOC" 'prototype has unsupported flags for M7 JIT'
ckgrep "M7 candidate test exists with gate values" test/v3/xi_ssa_m7.lua '500500|249125|fallback_coercion'
for f in test/v3/xi_ssa_m7_diff.lua \
         v3/verify_m7/trace_audit.lua v3/verify_m7/ir_metadata_audit.lua \
         v3/verify_m7/source_docs_audit.sh \
         v3/verify_m7/frozen_candidate.sha256 \
         v3/verify_m7/frozen_candidate_paths.txt \
         v3/verify_m7/base_source_paths.txt \
         v3/verify_m7/probe_trace.lua \
         v3/verify_m7/checkhook_probe.lua v3/verify_m7/checkhook_gate.sh \
         v3/verify_m7/remote_build.sh v3/verify_m7/remote_candidate.sh \
         v3/verify_m7/remote_aux.sh v3/verify_m7/remote_probe.sh \
         v3/verify_m7/remote_verify_core.sh v3/verify_m7/remote_repeat.sh \
         v3/verify_m7/remote_determinism.sh v3/verify_m7/remote_stress.sh \
         v3/verify_m7/remote_checkhook.sh v3/verify_m7/remote_asan.sh \
         v3/docs/XI_SSA_M7_PROOF.md; do
  CHECKS=$((CHECKS + 1))
  if [ ! -f "$f" ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: missing verifier artifact $f"
  fi
done

if [ "$FAIL" -eq 0 ]; then
  echo "PASS xi_m7_source_docs_audit checks=$CHECKS failures=0"
  exit 0
else
  echo "FAIL xi_m7_source_docs_audit checks=$CHECKS failures=$FAIL"
  exit 1
fi
