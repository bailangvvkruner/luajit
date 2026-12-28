#!/bin/bash
# Verifier-only source + documentation honesty audit for a frozen XI-SSA M9
# candidate. Read-only: does not build or modify any file. Run inside the
# remote verifier workspace after syncing the frozen candidate and verifier
# artifacts. Exact candidate hashes live in frozen_candidate.sha256 and fail
# closed on missing, malformed, pending, unexpected or mismatched entries.
#
# M9 source boundary (lead decision 8.2): only src/lj_xi_lower.c and
# src/lj_xi_jit.c may differ from base fc35335e. src/lj_xi.c and all other
# core/serializer/recorder/trace/snap/sink/optimizer/assembler/GC/VM files
# must remain byte-identical. The M8 eligibility rejection literal is retained
# unchanged; no M9 eligibility literal, format, version, flags, opcode or
# serializer change is allowed.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
HASHFILE="${M9_HASHFILE:-$ROOT/v3/verify_m9/frozen_candidate.sha256}"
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

# --- 1. Manifest fail-closed identity: 9 core + 7 candidate tests + 7 docs ---
REQUIRED_CORE="src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h src/Makefile.dep"
REQUIRED_CAND="test/v3/xi_ssa_m3.lua test/v3/xi_ssa_m4.lua test/v3/xi_ssa_m5.lua test/v3/xi_ssa_m6.lua test/v3/xi_ssa_m7.lua test/v3/xi_ssa_m8.lua test/v3/xi_ssa_m9.lua v3/docs/XI_SSA_M3.md v3/docs/XI_SSA_M4.md v3/docs/XI_SSA_M5.md v3/docs/XI_SSA_M6.md v3/docs/XI_SSA_M7.md v3/docs/XI_SSA_M8.md v3/docs/XI_SSA_M9.md"
OPTIONAL_CAND="test/v3/xi_ssa_m0.lua test/v3/xi_ssa_m1.lua test/v3/xi_ssa_m2.lua test/v3/xi_ssa_preload.lua"
if [ ! -f "$HASHFILE" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL: missing frozen hash manifest $HASHFILE"
else
  declare -A seen=()
  while IFS= read -r line || [ -n "$line" ]; do
    [ -z "$line" ] && continue
    case "$line" in \#*|' '*|$'\t'*) 
      case "$line" in \#*) continue ;; esac
      FAIL=$((FAIL + 1)); echo "FAIL: malformed manifest line: $line"; continue ;;
    esac
    case "$line" in
      *'<PENDING_FREEZE>'*)
        FAIL=$((FAIL + 1)); echo "FAIL: manifest hash still pending placeholder: $line"; continue ;;
    esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      FAIL=$((FAIL + 1)); echo "FAIL: malformed manifest line: $line"; continue
    fi
    hash="${BASH_REMATCH[1]}"; path="${BASH_REMATCH[2]}"
    case " $REQUIRED_CORE $REQUIRED_CAND $OPTIONAL_CAND " in
      *" $path "*) ;;
      *) FAIL=$((FAIL + 1)); echo "FAIL: unexpected/forbidden candidate manifest path $path"; continue ;;
    esac
    if [ -n "${seen[$path]:-}" ]; then
      FAIL=$((FAIL + 1)); echo "FAIL: duplicate manifest path $path"; continue
    fi
    seen["$path"]=1
    if [ ! -f "$path" ]; then
      FAIL=$((FAIL + 1)); echo "FAIL: missing manifest file $path"
    else
      hashis "$path" "$hash"
    fi
  done < "$HASHFILE"
  for req in $REQUIRED_CORE $REQUIRED_CAND; do
    CHECKS=$((CHECKS + 1))
    if [ -z "${seen[$req]:-}" ]; then
      FAIL=$((FAIL + 1)); echo "FAIL: manifest missing required path $req"
    fi
  done
  CHECKS=$((CHECKS + 1))
  if [ "${#seen[@]}" -ne 23 ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: manifest entry count got=${#seen[@]} want=23"
  fi
fi

# --- 2. Allowed source scope: only lj_xi_lower.c/lj_xi_jit.c may differ ---
# The aggregate covers every other tracked file under src (175 paths from base
# fc35335e, including src/lj_xi.c and src/lj_xi.h, serializer, recorder,
# trace, jit.h, snap/sink/opt/asm/meta/strscan/tab/gc/ir/vm/core files).
AG_BASE=e4dc6a530c6853385986d0dd5a0f48269b29537155916583a8970e9274dcc060
AG_LIST="$ROOT/v3/verify_m9/base_source_paths.txt"
AG_GOT=$(while IFS= read -r p; do
  if [ -f "$p" ]; then sha256sum "$p"; else echo "MISSING $p"; fi
done < "$AG_LIST" | sha256sum | awk '{print $1}')
ckeq "all non-allowed source files match base integration bytes" "$AG_GOT" "$AG_BASE"
hashis src/lj_xi.h 1a6ce40be51c695b64a2449ac97bfab9097ddecdb635396c70d89355f8488bfa
hashis src/lj_xi.c 5d7dbf9b585610f78ac5893544d83ba753c47eb256a69f4bea5c309dc32af646
hashis src/lj_xi_ser.c 72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a
hashis src/lj_record.c dedfd6900cee0f9d6c031665c31b594e7734252ace563bed1afe9aaf586db5e8
hashis src/lj_trace.c 6115ce9e1c686db6aa6d30024274200b4e3d54a3c7b4d719ac405d5b4eab5530
hashis src/lj_jit.h 9194b66b1c2ab3abaf1b851d96c033c76233778853212acde44b063568f18200
hashis src/Makefile.dep f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454
hashis v3/bench/table_alloc_loop.lua 11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e

ckgrep "LXIR_VERSION remains 4" src/lj_xi.h '#define LXIR_VERSION[[:space:]]+4'
ckgrep "XI_SER_FORMAT remains 2" src/lj_xi_ser.c '#define XI_SER_FORMAT[[:space:]]+2'
ckgrep "serializer keeps XIB1 format 2" src/lj_xi_ser.c 'XI_SER_MAGIC[[:space:]]+0x31424958u'
cknogrep "serializer has no M9 eligibility/TNEW logic" src/lj_xi_ser.c 'XI_F_JIT_ELIGIBLE|xi_compute_eligibility|M9|TNEW|allocation.*loop|table_alloc'
cknogrep "serializer does not reference transient flags" src/lj_xi_ser.c 'XI_F_M6_PARAM_STORE|XI_F_M7|XI_F_COERCE|XI_F_M8|XI_F_M9'
ckeq "only historical XI_LOOP flags in header" \
  "$(grep -c '^#define XI_LOOP_' src/lj_xi.h)" "2"
ckgrep "XI_LOOP_SIMPLE remains 1u" src/lj_xi.h '#define XI_LOOP_SIMPLE[[:space:]]+1u'
ckgrep "XI_LOOP_BODY_CFG remains 2u" src/lj_xi.h '#define XI_LOOP_BODY_CFG[[:space:]]+2u'
ckgrep "XI_F_JIT_ELIGIBLE still defined" src/lj_xi.h 'XI_F_JIT_ELIGIBLE'
ckgrep "transient XI_F_M6_PARAM_STORE defined as 2u" src/lj_xi.h '#define XI_F_M6_PARAM_STORE[[:space:]]+2u'
cknogrep "no new M9 serialized/transient flags in header" src/lj_xi.h 'XI_F_M9|XI_F_M8|XI_F_ALLOC'
cknogrep "no new M9 opcode/field names in header" src/lj_xi.h 'XI_OP_(M9|ALLOC|TNEW_LOOP)|XI_M9|XILoopM9'
ckgrep "M2 runtime rejects transient flags before execution" src/lj_xi.c 'flags[[:space:]]*&[[:space:]]*~XI_F_JIT_ELIGIBLE'
ckgrep "eligibility recomputed on preload" src/lj_xi_lower.c '!xi_compute_eligibility\(L, pt, xi\)'

# --- 3. Retained M8 literal, M9 official path, no custom bypass ---
ckgrep "exact retained M8 eligibility rejection literal in lj_xi_jit.c" src/lj_xi_jit.c 'XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT'
ckgrep "exact retained M8 proto rejection literal in lj_xi_jit.c" src/lj_xi_jit.c 'prototype has unsupported flags for M8 JIT'
ckgrep "exact retained M8 eligibility rejection literal in lj_xi.c" src/lj_xi.c 'XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT'
cknogrep "proposed M9 eligibility literal absent from lj_xi_jit.c" src/lj_xi_jit.c 'XI IR is not eligible for M9'
cknogrep "proposed M9 eligibility literal absent from lj_xi.c" src/lj_xi.c 'XI IR is not eligible for M9'
cknogrep "no stale M7 eligibility message in active source" src/lj_xi_jit.c 'XI IR is not eligible for M7 coercion/table-store loop JIT'
cknogrep "no stale M7 proto message in active source" src/lj_xi_jit.c 'prototype has unsupported flags for M7 JIT'
CHECKS=$((CHECKS + 1))
stale=$(grep -RIlE 'XI IR is not eligible for M[3-7]|prototype has unsupported flags for M[3-7] JIT' src 2>/dev/null | wc -l)
if [ "$stale" != "0" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL: stale old M3-M7 rejection strings found in $stale source files"
fi

ckgrep "lowerer recognizes body-local TNEW shape" src/lj_xi_lower.c 'XI_OP_TNEW'
ckgrep "lowerer uses TNEW asize/hbits encoding checks" src/lj_xi_lower.c 'XI_TNEW_ASIZE|XI_TNEW_HBITS'
ckgrep "lowerer recognizes fixed array raw accesses" src/lj_xi_lower.c 'XI_OP_(TSETB|TGETB|TSETV|TGETV)'
cknogrep "lowerer has no custom numeric/string parser" src/lj_xi_lower.c 'strtod|strtof|strtoul|strtol|atof|sscanf|lj_strscan_scan'
cknogrep "builder has no custom numeric parser" src/lj_xi_jit.c 'strtod|strtof|strtoul|strtol|atof|sscanf|lj_strscan_scan'
cknogrep "builder has no direct mcode/asm writes" src/lj_xi_jit.c 'J->cur\.mcode|T->mcode|asm_[A-Za-z]|lj_asm_'
cknogrep "builder has no direct bytecode patch" src/lj_xi_jit.c 'setbc_|BC_JLOOP.*tr =|patch.*BC_LOOP'
cknogrep "builder has no private malloc/realloc/calloc or lua_newtable" src/lj_xi_jit.c '[^A-Za-z_]malloc[[:space:]]*\(|[^A-Za-z_]calloc[[:space:]]*\(|[^A-Za-z_]realloc[[:space:]]*\(|lua_newtable'
# Base fc35335e already contains exactly two unchanged lua_createtable calls
# in the Lua binding API (xi_jit_stats_lua return table: L,0,4; lj_xi_jit_reg
# module table: L,0,3). Fail closed unless every lua_createtable in the file is
# one of those exact pre-existing binding calls in its exact function context;
# any M9 builder table creation is rejected.
CHECKS=$((CHECKS + 1))
creat_ok=$(awk '
  /^static int xi_jit_stats_lua\(lua_State \*L\)/ { fn="stats"; next }
  /^void lj_xi_jit_reg\(lua_State \*L\)/ { fn="reg"; next }
  /^(static|void|int|LUALIB_API)[[:space:]]/ { if (fn != "") fn="" }
  /lua_createtable/ {
    if (fn == "stats" && $0 ~ /^[ \t]*lua_createtable\(L, 0, 4\);/) ok++
    else if (fn == "reg" && $0 ~ /^[ \t]*lua_createtable\(L, 0, 3\);/) ok++
    else bad++
  }
  END { printf "%d:%d", ok+0, bad+0 }
' src/lj_xi_jit.c)
if [ "$creat_ok" != "2:0" ]; then
  FAIL=$((FAIL + 1))
  echo "FAIL: builder lua_createtable not exactly the two unchanged API calls (stats L,0,4; reg L,0,3) got=$creat_ok"
fi
ckgrep "builder emits official IR_TNEW" src/lj_xi_jit.c 'IR_TNEW'
ckgrep "builder emits official IRTG for allocation" src/lj_xi_jit.c 'IRTG\(IR_TNEW'
ckgrep "builder uses official table allocator for recording shadow" src/lj_xi_jit.c 'lj_tab_new\(|lj_tab_new1\(|lj_tab_dup\('
ckgrep "builder uses official recorder table indexing" src/lj_xi_jit.c 'lj_record_idx\('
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

# --- 4. Documentation honesty and verifier artifact presence ---
M9DOC=v3/docs/XI_SSA_M9.md
ckgrep "M9 implementation design doc exists" "$M9DOC" 'M9|table_alloc_loop|body-local|TNEW'
ckgrep "M9 doc fixed-array raw access shape" "$M9DOC" 'TSETB|TGETB|TSETV|TGETV|fixed|array|raw access'
ckgrep "M9 doc official IR_TNEW allocation" "$M9DOC" 'IR_TNEW|official.*alloc|官方.*分配'
ckgrep "M9 doc recording-only concrete table root/cleanup/no effect" "$M9DOC" 'recording-only|shadow|root|cleanup|observable effect|无.*effect|无.*副作用|weak|finalizer'
ckgrep "M9 doc mandatory pre-S2 probe" "$M9DOC" 'pre-S2|pre-S2 probe|probe'
ckgrep "M9 doc exact source-PC snapshots guard-before-effect/no replay" "$M9DOC" 'source[- ]PC|snapshot|guard-before-effect|no replay|不重放'
ckgrep "M9 doc unchanged LXIR version 4" "$M9DOC" 'LXIR_VERSION[= ]*4|LXIR v4'
ckgrep "M9 doc unchanged XIB1 format 2" "$M9DOC" 'XIB1.*format 2|format 2.*XIB1'
ckgrep "M9 doc retained M8 eligibility message" "$M9DOC" 'XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT'
ckgrep "M9 doc retained M8 proto message" "$M9DOC" 'prototype has unsupported flags for M8 JIT'
ckgrep "M9 doc W2 implementation/non-proof status" "$M9DOC" 'not a proof|W2 implementation document|non-proof|pre-S2'
ckgrep "M9 doc nonclaims call-frame/alloc/strings/default/full3" "$M9DOC" 'call[- ]frame|effectful|alloc|CAT|LEN|full LuaJIT 3\.0|not.*full|非.*完整'
ckgrep "M9 doc candidate scope is x64" "$M9DOC" 'coord/x64/|x64'
cknogrep "M9 doc makes no arm64/rv64 support claim" "$M9DOC" 'arm64[^.]*(supported|implemented|verified)|rv64[^.]*(supported|implemented|verified)|supported on (arm64|rv64)|validated on (arm64|rv64)'
cknogrep "M9 doc no quantitative speedup overclaim" "$M9DOC" '[0-9]+([.][0-9]+)?x speedup|speedup of [0-9]|performance gain of [0-9]|faster than [^.]*M[0-9]'
cknogrep "M9 doc no full 3.0 claim" "$M9DOC" 'full LuaJIT 3\.0 (support|compat|implementation) (is )?(complete|achieved|implemented)'
cknogrep "M9 doc no zero warmup/bytecode achieved claim" "$M9DOC" 'zero-warmup (is )?(achieved|implemented)|achieves zero-warmup|zero-bytecode (is )?(achieved|implemented)|achieves zero-bytecode'
ckgrep "M9 candidate test exists with gate values" test/v3/xi_ssa_m9.lua '1501500|299580|table_alloc_loop'
ckgrep "M9 candidate test covers TNEW/fixed/array/escape/guard/no-replay" test/v3/xi_ssa_m9.lua 'TNEW|TSETB|TGETB|escape|guard|replay|fallback'
ckgrep "M9 candidate test uses exact retained M8 eligibility literal" test/v3/xi_ssa_m9.lua 'XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT'
for f in test/v3/xi_ssa_m9_diff.lua \
         v3/verify_m9/trace_audit.lua v3/verify_m9/ir_metadata_audit.lua \
         v3/verify_m9/source_docs_audit.sh \
         v3/verify_m9/pre_s2_probe_audit.sh \
         v3/verify_m9/pre_s2_evidence.lua \
         v3/verify_m9/probe_trace.lua v3/verify_m9/probe_table_alloc.lua \
         v3/verify_m9/manifest_check.sh \
         v3/verify_m9/frozen_candidate.sha256 \
         v3/verify_m9/frozen_candidate_paths.txt \
         v3/verify_m9/base_source_paths.txt \
         v3/verify_m9/gate_values.txt \
         v3/verify_m9/checkhook_probe.lua v3/verify_m9/checkhook_gate.sh \
         v3/verify_m9/remote_build.sh v3/verify_m9/remote_candidate.sh \
         v3/verify_m9/remote_aux.sh v3/verify_m9/remote_probe.sh \
         v3/verify_m9/remote_verify_core.sh v3/verify_m9/remote_repeat.sh \
         v3/verify_m9/remote_determinism.sh v3/verify_m9/remote_stress.sh \
         v3/verify_m9/remote_checkhook.sh v3/verify_m9/remote_asan.sh \
         v3/docs/XI_SSA_M9_PROOF.md; do
  CHECKS=$((CHECKS + 1))
  if [ ! -f "$f" ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: missing verifier artifact $f"
  fi
done

if [ "$FAIL" -eq 0 ]; then
  echo "PASS xi_m9_source_docs_audit checks=$CHECKS failures=0"
  exit 0
else
  echo "FAIL xi_m9_source_docs_audit checks=$CHECKS failures=$FAIL"
  exit 1
fi
