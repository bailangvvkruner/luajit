#!/bin/bash
# Verifier-only source + documentation honesty audit for a frozen XI-SSA M8
# candidate. Read-only: does not build or modify any file. Run inside the
# remote verifier workspace after syncing the frozen candidate and verifier
# artifacts. Exact candidate hashes live in frozen_candidate.sha256 and fail
# closed on missing, malformed, pending, unexpected or mismatched entries.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
HASHFILE="${M8_HASHFILE:-$ROOT/v3/verify_m8/frozen_candidate.sha256}"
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

# --- 1. Manifest fail-closed identity: 9 core + 6 candidate tests + 6 docs ---
REQUIRED_CORE="src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h src/Makefile.dep"
REQUIRED_CAND="test/v3/xi_ssa_m3.lua test/v3/xi_ssa_m4.lua test/v3/xi_ssa_m5.lua test/v3/xi_ssa_m6.lua test/v3/xi_ssa_m7.lua test/v3/xi_ssa_m8.lua v3/docs/XI_SSA_M3.md v3/docs/XI_SSA_M4.md v3/docs/XI_SSA_M5.md v3/docs/XI_SSA_M6.md v3/docs/XI_SSA_M7.md v3/docs/XI_SSA_M8.md"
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
      FAIL=$((FAIL + 1)); echo "FAIL: manifest hash for $path still pending placeholder"
    elif ! printf '%s' "$hash" | grep -Eq '^[0-9a-f]{64}$'; then
      FAIL=$((FAIL + 1)); echo "FAIL: malformed manifest hash for $path: $hash"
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
# may differ from approved base c4134e23 by default. src/lj_xi.h is frozen
# unchanged unless lead explicitly approves a declaration-only header edit
# (which must be recorded in proof and updated here before final audit).
# The aggregate digest covers every other file under src (including lj_xi.h,
# ser/record/trace/jit.h/snap/opt/asm/meta/strscan/tab/gc/ir/vm/etc.).
AG_BASE=7fb026af49c9b65fe1ed41a954953cc794bad32fd20724892c97654a3b6b9be6
AG_LIST="$ROOT/v3/verify_m8/base_source_paths.txt"
AG_GOT=$(while IFS= read -r p; do
  if [ -f "$p" ]; then sha256sum "$p"; else echo "MISSING $p"; fi
done < "$AG_LIST" | sha256sum | awk '{print $1}')
ckeq "all non-allowed source files match base integration bytes" "$AG_GOT" "$AG_BASE"
hashis src/lj_xi.h 1a6ce40be51c695b64a2449ac97bfab9097ddecdb635396c70d89355f8488bfa
hashis src/lj_xi_ser.c 72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a
hashis src/lj_record.c dedfd6900cee0f9d6c031665c31b594e7734252ace563bed1afe9aaf586db5e8
hashis src/lj_trace.c 6115ce9e1c686db6aa6d30024274200b4e3d54a3c7b4d719ac405d5b4eab5530
hashis src/lj_jit.h 9194b66b1c2ab3abaf1b851d96c033c76233778853212acde44b063568f18200
hashis src/Makefile.dep f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454
hashis v3/bench/call_helper_loop.lua 5b76ca755c99db98b7b28359f940323f84e8886f21670a83dd62a45d9b794431

ckgrep "LXIR_VERSION remains 4" src/lj_xi.h '#define LXIR_VERSION[[:space:]]+4'
ckgrep "XI_SER_FORMAT remains 2" src/lj_xi_ser.c '#define XI_SER_FORMAT[[:space:]]+2'
ckgrep "serializer keeps XIB1 format 2" src/lj_xi_ser.c 'XI_SER_MAGIC[[:space:]]+0x31424958u'
cknogrep "serializer has no eligibility/helper logic" src/lj_xi_ser.c 'XI_F_JIT_ELIGIBLE|xi_compute_eligibility|pure_helper|helper_closure'
cknogrep "serializer does not reference transient flags" src/lj_xi_ser.c 'XI_F_M6_PARAM_STORE|XI_F_M7|XI_F_COERCE|XI_F_M8'
ckeq "only historical XI_LOOP flags in header" \
  "$(grep -c '^#define XI_LOOP_' src/lj_xi.h)" "2"
ckgrep "XI_LOOP_SIMPLE remains 1u" src/lj_xi.h '#define XI_LOOP_SIMPLE[[:space:]]+1u'
ckgrep "XI_LOOP_BODY_CFG remains 2u" src/lj_xi.h '#define XI_LOOP_BODY_CFG[[:space:]]+2u'
ckgrep "XI_F_JIT_ELIGIBLE still defined" src/lj_xi.h 'XI_F_JIT_ELIGIBLE'
ckgrep "transient XI_F_M6_PARAM_STORE defined as 2u" src/lj_xi.h '#define XI_F_M6_PARAM_STORE[[:space:]]+2u'
ckgrep "M2 runtime rejects transient flags before execution" src/lj_xi.c 'flags[[:space:]]*&[[:space:]]*~XI_F_JIT_ELIGIBLE'
cknogrep "no new M8 serialized helper/guard opcode names" src/lj_xi.h 'XI_OP_(PURE|HELPER|M8|GUARD|DEOPT|FRAME)'
cknogrep "serializer does not reference helper/coercion/strscan" src/lj_xi_ser.c 'helper_closure|pure_helper|XI_F_M8|STRTO|coerc|strscan|lj_meta'
ckgrep "eligibility recomputed on preload" src/lj_xi_lower.c '!xi_compute_eligibility\(L, pt, xi\)'

# --- 3. M8 official reuse, pure-helper, dynamic guard, and no-bypass audit ---
ckgrep "M2 handles XI_OP_CALL explicitly" src/lj_xi.c 'XI_OP_CALL'
ckgrep "M2 keeps strict nested failure sentinel" src/lj_xi.c 'XI_EXEC_FALLBACK'
ckeq "lj_xi.c contains no added lua_call/VM re-entry (only original fallback)" \
  "$(grep -Ec 'lua_call[[:space:]]*\(' src/lj_xi.c)" "1"
cknogrep "M2 has no custom metamethod/error dispatch" src/lj_xi.c 'lj_meta_(arith|comp|cat|len)|lj_meta_call'
cknogrep "M2 has no custom string parser" src/lj_xi.c 'strtod|strtof|strtoul|strtol|atof|sscanf|str2num_custom|manual_str'
ckgrep "lowerer recognizes GETUPVAL/CALL outer shape" src/lj_xi_lower.c 'XI_OP_GETUPVAL'
ckgrep "lowerer recognizes CALL lowerer shape" src/lj_xi_lower.c 'XI_OP_CALL'
cknogrep "lowerer/builder have no custom numeric parser" src/lj_xi_lower.c 'strtod|strtof|strtoul|strtol|atof|sscanf|lj_strscan_scan'
cknogrep "builder has no custom numeric parser" src/lj_xi_jit.c 'strtod|strtof|strtoul|strtol|atof|sscanf|lj_strscan_scan'
cknogrep "builder has no direct mcode/asm writes" src/lj_xi_jit.c 'J->cur\.mcode|T->mcode|asm_[A-Za-z]|lj_asm_'
cknogrep "builder has no direct bytecode patch" src/lj_xi_jit.c 'setbc_|BC_JLOOP.*tr =|patch.*BC_LOOP'
cknogrep "builder has no direct table/GC helper shortcut" src/lj_xi_jit.c 'lj_tab_(set|newkey)\(|lj_gc_barrier'
cknogrep "builder emits no call/frame/return IR for accepted M8 shape" src/lj_xi_jit.c 'IRT?\(IR_(CALLN|CALLA|CALLL|CALLS|CALLXS|CARG|RETF|ABC)'
cknogrep "builder does not constify upvalues/helper closure" src/lj_xi_jit.c 'rec_upvalue_constify|IR_UREFO|lj_ir_kfunc.*immutable'
ckgrep "builder emits official guarded UREFC" src/lj_xi_jit.c 'IR_UREFC'
ckgrep "builder emits official guarded ULOAD" src/lj_xi_jit.c 'IR_ULOAD'
ckgrep "builder emits exact helper closure EQ guard" src/lj_xi_jit.c 'IR_EQ'
ckgrep "builder emits runtime function SLOAD (typed FUNC or generic guarded)" src/lj_xi_jit.c 'IR_SLOAD'
ckgrep "builder uses official kfunc constant for helper guard" src/lj_xi_jit.c 'lj_ir_kfunc'
ckgrep "builder uses official IR emitter/folder" src/lj_xi_jit.c 'lj_opt_fold'
ckgrep "builder uses official snapshots" src/lj_xi_jit.c 'lj_snap_add\(J\)'
ckgrep "builder uses official loop stop" src/lj_xi_jit.c 'lj_record_stop\(J, LJ_TRLINK_LOOP'
ckgrep "builder enforces post-effect guard source PC ordering" src/lj_xi_jit.c 'xi_check_post_effect_guard_pc'
ckgrep "builder emits exact source-PC snapshots" src/lj_xi_jit.c 'xi_snap_at\(J, sc, in->srcpc\)'
ckgrep "official root hook call in lj_record.c" src/lj_record.c 'lj_xi_jit_record_loop\(J\)'
ckeq "root hook calls in lj_record.c" "$(grep -c 'lj_xi_jit_record_loop(' src/lj_record.c)" "1"
ckgrep "root blocked hook in lj_trace.c" src/lj_trace.c 'lj_xi_jit_root_blocked\(J\)'
ckgrep "side blocked hook in lj_trace.c" src/lj_trace.c 'lj_xi_jit_side_blocked\(J\)'
ckeq "root blocked calls in lj_trace.c" "$(grep -c 'lj_xi_jit_root_blocked(' src/lj_trace.c)" "1"
ckeq "side blocked calls in lj_trace.c" "$(grep -c 'lj_xi_jit_side_blocked(' src/lj_trace.c)" "1"
ckgrep "exact M8 eligibility rejection message" src/lj_xi_jit.c 'XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT'
ckgrep "exact M8 proto rejection message" src/lj_xi_jit.c 'prototype has unsupported flags for M8 JIT'
cknogrep "no stale M7 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M7 coercion/table-store loop JIT'
cknogrep "no stale M7 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M7 JIT'
CHECKS=$((CHECKS + 1))
stale=$(grep -RIlE 'XI IR is not eligible for M[3-7]|prototype has unsupported flags for M[3-7] JIT' src 2>/dev/null | wc -l)
if [ "$stale" != "0" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL: stale old M3-M7 rejection strings found in $stale source files"
fi

# --- 4. Documentation honesty and verifier artifact presence ---
M8DOC=v3/docs/XI_SSA_M8.md
ckgrep "M8 implementation design doc exists" "$M8DOC" 'M8|call_helper_loop|pure helper'
ckgrep "M8 doc pure-helper predicate/effect-free scope" "$M8DOC" 'pure|纯|effect-free|无副作用|不改变.*状态|no observable effect'
ckgrep "M8 doc runtime dynamic guard/no constification" "$M8DOC" 'UREFC|ULOAD|dynamic|动态|constif|static cell'
ckgrep "M8 doc exact GETUPVAL snapshot ordering" "$M8DOC" 'GETUPVAL|snapshot|快照|source PC|source-PC'
ckgrep "M8 doc helper sidecar/preload/no dump payload" "$M8DOC" 'xi\.dump|preload|proto->xi|sidecar|payload'
ckgrep "M8 doc unchanged LXIR version 4" "$M8DOC" 'LXIR_VERSION[= ]*4|LXIR v4'
ckgrep "M8 doc unchanged XIB1 format 2" "$M8DOC" 'XIB1.*format 2|format 2.*XIB1'
ckgrep "M8 doc active eligibility message" "$M8DOC" 'XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT'
ckgrep "M8 doc active proto message" "$M8DOC" 'prototype has unsupported flags for M8 JIT'
ckgrep "M8 doc identifies W2 implementation/non-proof status and pre-S2 probe" "$M8DOC" 'not a proof|W2 implementation document|pre-S2|动态 guard|dynamic guard'
ckgrep "M8 doc nonclaims general frames/effects/allocations/strings/default/full3" "$M8DOC" 'call frame|call-frame|effectful|alloc|CAT|LEN|full LuaJIT 3\.0|not.*full|非.*完整'
ckgrep "M8 doc candidate scope is x64" "$M8DOC" 'coord/x64/|x64'
cknogrep "M8 doc makes no arm64/rv64 support claim" "$M8DOC" 'arm64[^.]*(supported|implemented|verified)|rv64[^.]*(supported|implemented|verified)|supported on (arm64|rv64)|validated on (arm64|rv64)'
cknogrep "M8 doc no quantitative speedup overclaim" "$M8DOC" '[0-9]+([.][0-9]+)?x speedup|speedup of [0-9]|performance gain of [0-9]|faster than [^.]*M[0-9]'
cknogrep "M8 doc no full 3.0 claim" "$M8DOC" 'full LuaJIT 3\.0 (support|compat|implementation) (is )?(complete|achieved|implemented)'
cknogrep "M8 doc no zero warmup/bytecode achieved claim" "$M8DOC" 'zero-warmup (is )?(achieved|implemented)|achieves zero-warmup|zero-bytecode (is )?(achieved|implemented)|achieves zero-bytecode'
ckgrep "M8 candidate test exists with gate values" test/v3/xi_ssa_m8.lua '46686|23316951|call_helper_loop'
ckgrep "M8 candidate test covers pure/effect/guard/no-replay" test/v3/xi_ssa_m8.lua 'pure|effect|UREFC|setupvalue|replay|fallback'
for f in test/v3/xi_ssa_m8_diff.lua \
         v3/verify_m8/trace_audit.lua v3/verify_m8/ir_metadata_audit.lua \
         v3/verify_m8/source_docs_audit.sh \
         v3/verify_m8/pre_s2_probe_audit.sh \
         v3/verify_m8/frozen_candidate.sha256 \
         v3/verify_m8/frozen_candidate_paths.txt \
         v3/verify_m8/base_source_paths.txt \
         v3/verify_m8/probe_trace.lua \
         v3/verify_m8/checkhook_probe.lua v3/verify_m8/checkhook_gate.sh \
         v3/verify_m8/remote_build.sh v3/verify_m8/remote_candidate.sh \
         v3/verify_m8/remote_aux.sh v3/verify_m8/remote_probe.sh \
         v3/verify_m8/remote_verify_core.sh v3/verify_m8/remote_repeat.sh \
         v3/verify_m8/remote_determinism.sh v3/verify_m8/remote_stress.sh \
         v3/verify_m8/remote_checkhook.sh v3/verify_m8/remote_asan.sh \
         v3/docs/XI_SSA_M8_PROOF.md; do
  CHECKS=$((CHECKS + 1))
  if [ ! -f "$f" ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: missing verifier artifact $f"
  fi
done

if [ "$FAIL" -eq 0 ]; then
  echo "PASS xi_m8_source_docs_audit checks=$CHECKS failures=0"
  exit 0
else
  echo "FAIL xi_m8_source_docs_audit checks=$CHECKS failures=$FAIL"
  exit 1
fi
