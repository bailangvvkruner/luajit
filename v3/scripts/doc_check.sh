#!/usr/bin/env bash
# Check LuaJIT v3 documentation for known stale claims and missing required docs.
#
# This is intentionally conservative: it fails on historical claims that are
# known to be outdated after the v3 integrations, while allowing current
# technical mentions (e.g. "PROTO_BITOP was removed"). It is wired into
# gate.sh (V3_CHECK_DOCS=1) and is expected to pass on the final
# integration tree after the v3/docs-final-sync + TCO docs sync.
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
fail=0
failures=0

# W3 M7 preparation: while the frozen candidate manifest still has explicit
# <PENDING_FREEZE> placeholder entries on non-comment lines (W2 candidate not
# yet merged/frozen), the shared count docs are pre-set for the planned full M7
# tree and candidate-owned M7 implementation test/doc may be absent. Comment
# lines (including the manifest header template) never keep pending true. Once
# the manifest entry lines are filled, this exemption disappears and the full
# tree is required fail-closed. Verifier-owned xi_ssa_m7_diff.lua is always
# required and is never compensated for by the pending count adjustment.
M7_MANIFEST="$ROOT/v3/verify_m7/frozen_candidate.sha256"
M7_PREP_PENDING=0
if [ -f "$M7_MANIFEST" ] &&    grep -v '^[[:space:]]*#' "$M7_MANIFEST" | grep -q '<PENDING_FREEZE>'; then
  M7_PREP_PENDING=1
fi
M7_MISSING_IMPL=0
if [ "$M7_PREP_PENDING" -eq 1 ] && [ ! -f "$ROOT/test/v3/xi_ssa_m7.lua" ]; then
  M7_MISSING_IMPL=$((M7_MISSING_IMPL + 1))
fi

fail_line() {
  echo "FAIL $*"
  fail=1
  failures=$((failures + 1))
}

section() { echo; echo "=== $* ==="; }


# Final M8 fail-closed manifest validation: the M8 candidate is frozen, so
# pending placeholders, missing/extra/malformed entries, forbidden verifier
# paths, or hash mismatches must fail doc_check. No pending exemption exists.
M8_MANIFEST="$ROOT/v3/verify_m8/frozen_candidate.sha256"
M9_MANIFEST="$ROOT/v3/verify_m9/frozen_candidate.sha256"
M8_EXPECTED_PATHS=(
  src/lj_xi.h
  src/lj_xi.c
  src/lj_xi_lower.c
  src/lj_xi_ser.c
  src/lj_xi_jit.c
  src/lj_record.c
  src/lj_trace.c
  src/lj_jit.h
  src/Makefile.dep
  test/v3/xi_ssa_m3.lua
  test/v3/xi_ssa_m4.lua
  test/v3/xi_ssa_m5.lua
  test/v3/xi_ssa_m6.lua
  test/v3/xi_ssa_m7.lua
  test/v3/xi_ssa_m8.lua
  v3/docs/XI_SSA_M3.md
  v3/docs/XI_SSA_M4.md
  v3/docs/XI_SSA_M5.md
  v3/docs/XI_SSA_M6.md
  v3/docs/XI_SSA_M7.md
  v3/docs/XI_SSA_M8.md
)
declare -A M8_ALLOWED=()
declare -A M8_SEEN=()
for rel in "${M8_EXPECTED_PATHS[@]}"; do
  M8_ALLOWED["$rel"]=1
done
if [ ! -f "$M8_MANIFEST" ]; then
  fail_line "missing M8 frozen candidate manifest: v3/verify_m8/frozen_candidate.sha256"
else
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*|' '*)
        case "$line" in
          ''|'#'*) continue ;;
        esac
        fail_line "malformed M8 manifest line (leading whitespace): $line"
        continue
        ;;
    esac
    case "$line" in
      *'<PENDING_FREEZE>'*)
        fail_line "pending M8 manifest entry: $line"
        continue
        ;;
    esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed M8 manifest line: $line"
      continue
    fi
    hash="${BASH_REMATCH[1]}"
    rel="${BASH_REMATCH[2]}"
    if [ -z "${M8_ALLOWED[$rel]:-}" ]; then
      fail_line "unexpected/forbidden M8 manifest path: $rel"
      continue
    fi
    if [ -n "${M8_SEEN[$rel]:-}" ]; then
      fail_line "duplicate M8 manifest path: $rel"
      continue
    fi
    M8_SEEN["$rel"]=1
    if [ ! -f "$ROOT/$rel" ]; then
      fail_line "missing M8 manifest file: $rel"
    else
      actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
      if [ "$actual" != "$hash" ]; then
        # W3 M9 fail-closed reconciliation: only the five paths intentionally
        # superseded by the frozen M9 candidate may differ from the historical
        # M8 manifest, and ONLY when the frozen M9 manifest contains exactly
        # that actual hash for the same path (no blanket presence exemption).
        superseded=0
        case "$rel" in
          src/lj_xi_lower.c|src/lj_xi_jit.c) superseded=1 ;;
          test/v3/xi_ssa_m6.lua|test/v3/xi_ssa_m7.lua|test/v3/xi_ssa_m8.lua) superseded=1 ;;
        esac
        m9_match=0
        if [ "$superseded" -eq 1 ] && [ -f "$M9_MANIFEST" ]; then
          m9_match=$(awk -v h="$actual" -v r="$rel" '$1==h && $2==r { c++ } END { print c+0 }' "$M9_MANIFEST" 2>/dev/null || echo 0)
        fi
        if [ "$superseded" -eq 1 ] && [ "$m9_match" -eq 1 ]; then
          echo "PASS M8 frozen path superseded by exact frozen M9 manifest hash: $rel"
        else
          fail_line "M8 manifest hash mismatch: $rel (got $actual want $hash)"
        fi
      fi
    fi
  done < "$M8_MANIFEST"
  for rel in "${M8_EXPECTED_PATHS[@]}"; do
    if [ -z "${M8_SEEN[$rel]:-}" ]; then
      fail_line "missing M8 manifest entry: $rel"
    fi
  done
  echo "doc_check: M8 frozen manifest entries=${#M8_SEEN[@]}/${#M8_EXPECTED_PATHS[@]} (fail-closed pending/missing/extra/malformed/mismatch)"
fi

# W3 M9 frozen fail-closed manifest validation: no <PENDING_FREEZE>
# exemption remains once the frozen candidate is merged. Missing/extra/
# malformed/mixed/pending/forbidden entries and hash mismatches all fail;
# verifier-owned xi_ssa_m9_diff.lua is always required and never compensated.
M9_MANIFEST="$ROOT/v3/verify_m9/frozen_candidate.sha256"
M9_PREP_PENDING=0
if [ -f "$M9_MANIFEST" ] &&
   grep -v '^[[:space:]]*#' "$M9_MANIFEST" | grep -q '<PENDING_FREEZE>'; then
  M9_PREP_PENDING=1
fi
M9_MISSING_IMPL=0
if [ -f "$ROOT/v3/verify_m9/manifest_check.sh" ]; then
  bash "$ROOT/v3/verify_m9/manifest_check.sh" >/dev/null 2>&1 || \
    fail_line "M9 frozen manifest check failed (v3/verify_m9/manifest_check.sh)"
else
  fail_line "missing M9 manifest parser: v3/verify_m9/manifest_check.sh"
fi
if [ -f "$M9_MANIFEST" ]; then
  echo "doc_check: M9 manifest_pending=$M9_PREP_PENDING missing_impl=$M9_MISSING_IMPL (fail-closed frozen parser)"
fi

echo "doc_check: root=$ROOT"

section "required V3 documentation"
REQUIRED_DOCS="
v3/README.md
v3/docs/V3_STATUS.md
v3/docs/V3_DESIGN.md
v3/docs/CI_GATE.md
v3/docs/C2_VERIFICATION.md
v3/docs/X64_CONVERGENCE_SPEC.md
v3/docs/X64_BENCH_BASELINE.md
v3/docs/JIT_FALLBACK.md
v3/docs/CTFE_PROTOTYPE.md
v3/docs/SERIALIZER_ENVELOPE.md
v3/docs/XI_SSA_M0.md
v3/docs/XI_SSA_PROOF.md
v3/docs/XI_SSA_M1.md
v3/docs/XI_SSA_M1_PROOF.md
v3/docs/XI_SSA_M2.md
v3/docs/XI_SSA_M2_PROOF.md
v3/docs/XI_SSA_PRELOAD.md
v3/docs/XI_SSA_PRELOAD_PROOF.md
v3/docs/XI_SSA_M3.md
v3/docs/XI_SSA_M3_PROOF.md
v3/docs/XI_SSA_M4.md
v3/docs/XI_SSA_M4_PROOF.md
v3/docs/XI_SSA_M5.md
v3/docs/XI_SSA_M5_PROOF.md
v3/docs/XI_SSA_M6.md
v3/docs/XI_SSA_M6_PROOF.md
v3/docs/XI_SSA_M7_PROOF.md
v3/docs/XI_SSA_M8.md
v3/docs/XI_SSA_M8_PROOF.md
v3/docs/XI_SSA_M9.md
v3/docs/XI_SSA_M9_PROOF.md
v3/docs/ARM64_QEMU_VALIDATION.md
v3/docs/ROUTE_REVIEW.md
v3/docs/SELFHOST_SEED_M0.md
v3/docs/SELFHOST_SEED_M0_PROOF.md
v3/docs/SELFHOST_SEED_M0B.md
v3/docs/SELFHOST_SEED_M0B_PROOF.md
v3/docs/SELFHOST_SEED_M0C.md
v3/docs/SELFHOST_SEED_M0C_PROOF.md
v3/docs/PLATFORM_BASELINE.md
v3/docs/PLATFORM_B_PROOF.md
v3/docs/PLATFORM_C_PROOF.md
v3/docs/PATTERN_REWRITE.md
v3/docs/FFI_V3.md
v3/docs/GLOBAL_PLUS.md
v3/docs/GC_API.md
v3/docs/VM_INTROSPECTION.md
v3/docs/selfhost-ssa-report.md
v3/selfhost/README.md
v3/scripts/README.md
v3/ctfe/README.md
v3/serializer/README.md
v3/seed/m0a_legacy/README.md
"
for rel in $REQUIRED_DOCS; do
  if [ -f "$ROOT/$rel" ]; then
    echo "PASS doc exists: $rel"
  else
    fail_line "missing required V3 doc: $rel"
  fi
done

section "seed ignore and .relver hygiene"
SEED_IGNORE="$ROOT/v3/seed/.gitignore"
if [ -f "$SEED_IGNORE" ]; then
  echo "PASS seed ignore file exists: v3/seed/.gitignore"
  for pat in 'generated_guest*.c' 'generated_guest_meta.c' \
             'generated_guest*.vmprog' 'generated_seed*.c' \
             'lj3_seed' 'lj3_seed_asan' '*.o'; do
    if grep -Fxq -- "$pat" "$SEED_IGNORE"; then
      echo "PASS seed ignore rule: $pat"
    else
      fail_line "missing seed ignore rule in v3/seed/.gitignore: $pat"
    fi
  done
  if grep -v '^[[:space:]]*#' "$SEED_IGNORE" | \
       grep -Eq '(^|/)\.relver([[:space:]]|$)'; then
    fail_line "v3/seed/.gitignore must not ignore .relver (tracked archive template; only numeric .relver is forbidden)"
  else
    echo "PASS seed .relver not ignored (tracked git-archive template preserved; only numeric .relver forbidden)"
  fi
else
  fail_line "missing seed ignore file: v3/seed/.gitignore"
fi
for rel in v3/seed/generated_guest.c v3/seed/generated_guest.c.tmp \
           v3/seed/generated_guest_meta.c v3/seed/generated_guest_meta.c.tmp \
           v3/seed/generated_guest.vmprog v3/seed/generated_guest.vmprog.tmp \
           v3/seed/generated_seed.c v3/seed/generated_seed.c.tmp \
           v3/seed/lj3_seed v3/seed/lj3_seed_asan; do
  if grep -Fq -- "$rel" "$ROOT/v3/seed/verify_m0b/verify_m0b.sh" 2>/dev/null; then
    echo "PASS verify_m0b hygiene path coverage: $rel"
  else
    fail_line "verify_m0b hygiene check missing seed artifact path: $rel"
  fi
done
# Local/git checkouts must keep the tracked archive template.  Exported remote
# workspaces intentionally sync without .git and may materialize a numeric
# .relver (LuaJIT relver epoch); accept that only in non-git workspaces.
IS_GIT_WORKTREE=0
if [ -e "$ROOT/.git" ] && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  IS_GIT_WORKTREE=1
fi
RELVER_FILE="$ROOT/.relver"
if [ ! -f "$RELVER_FILE" ]; then
  fail_line "missing .relver (tracked git-archive template in git checkout, or materialized numeric file in remote workspace)"
else
  RELVER_CONTENT="$(cat "$RELVER_FILE" 2>/dev/null || true)"
  if [ "$IS_GIT_WORKTREE" -eq 1 ]; then
    if [ "$RELVER_CONTENT" = '$Format:%ct$' ]; then
      echo "PASS tracked .relver archive template intact: \$Format:%ct\$"
    else
      fail_line "tracked .relver must remain the git-archive template \$Format:%ct\$ (not numeric/materialized)"
    fi
  elif printf '%s\n' "$RELVER_CONTENT" | grep -Eq '^[0-9]+$'; then
    echo "NOTE non-git workspace has materialized numeric .relver; template check skipped"
    echo "PASS non-git workspace numeric .relver accepted: $RELVER_CONTENT"
  elif [ "$RELVER_CONTENT" = '$Format:%ct$' ]; then
    echo "NOTE non-git workspace keeps .relver archive template (accepted; materialization optional)"
    echo "PASS non-git workspace .relver archive template present: \$Format:%ct\$"
  else
    fail_line "non-git workspace .relver must be a materialized numeric relver or the archive template \$Format:%ct\$"
  fi
fi
if [ -f "$ROOT/.gitattributes" ]; then
  if grep -Fxq '/.relver export-subst' "$ROOT/.gitattributes" 2>/dev/null; then
    echo "PASS .gitattributes marks /.relver export-subst"
  else
    fail_line "missing /.relver export-subst rule in .gitattributes"
  fi
elif [ "$IS_GIT_WORKTREE" -eq 1 ]; then
  fail_line "missing .gitattributes with /.relver export-subst rule"
else
  echo "NOTE non-git workspace .gitattributes absent; export-subst rule check skipped"
fi
# Candidate-owned M7 implementation doc: required once frozen manifest is filled;
# narrowly exempt only on the prep branch while manifest placeholders remain.
if [ -f "$ROOT/v3/docs/XI_SSA_M7.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M7.md"
elif [ "$M7_PREP_PENDING" -eq 1 ]; then
  echo "PENDING prep-only exemption: candidate-owned v3/docs/XI_SSA_M7.md (manifest has non-comment pending entry)"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M7.md"
fi
# Candidate-owned M7 implementation test: required once the manifest entry lines
# are frozen; narrowly exempt only while the manifest genuinely has non-comment
# pending placeholder entries.
if [ -f "$ROOT/test/v3/xi_ssa_m7.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m7.lua"
elif [ "$M7_PREP_PENDING" -eq 1 ]; then
  echo "PENDING prep-only exemption: candidate-owned test/v3/xi_ssa_m7.lua (manifest has non-comment pending entry)"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m7.lua"
fi
# Verifier-owned M7 differential test: always required; never exempted or
# compensated by the pending-tree count adjustment.
if [ -f "$ROOT/test/v3/xi_ssa_m7_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m7_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m7_diff.lua"
fi
# Candidate-owned M8 implementation test: always required after freeze.
if [ -f "$ROOT/test/v3/xi_ssa_m8.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m8.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m8.lua"
fi
# Verifier-owned M8 differential test: always required; never exempted or
# compensated by any pending count adjustment.
if [ -f "$ROOT/test/v3/xi_ssa_m8_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m8_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m8_diff.lua"
fi
# Candidate-owned M9 implementation doc/test: always required under the
# frozen manifest; no pending exemption exists.
if [ -f "$ROOT/v3/docs/XI_SSA_M9.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M9.md"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M9.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m9.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m9.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m9.lua"
fi
# Verifier-owned M9 differential test: always required; never exempted or
# compensated by any pending count adjustment.
if [ -f "$ROOT/test/v3/xi_ssa_m9_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m9_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m9_diff.lua"
fi

section "stale claims in V3 markdown docs"

scan_regex() { # label extended-regex
  local label="$1" pattern="$2" matches
  matches="$(grep -RInE --include='*.md' -- "$pattern" "$ROOT/v3" 2>/dev/null || true)"
  if [ -n "$matches" ]; then
    fail_line "stale claim ($label):"
    printf '%s\n' "$matches" | sed "s|^$ROOT/||" | sed 's/^/  /'
  else
    echo "PASS no stale claim: $label"
  fi
}

scan_regex "old base commit 626c3ea" '626c3ea'
scan_regex "unpushed/no-push claim" '未[[:space:]]*push|不[[:space:]]*push|no push was made|not pushed to'
scan_regex "old selfhost dump size 253,443" '253,443|253443'
scan_regex "old selfhost test count 10" '10[[:space:]]*(tests|个[[:space:]]*(测试|guest))'
scan_regex "old selfhost output line count 112" '112[[:space:]]*行'
scan_regex "old unmerged/before-merge claim" '未合并|before merging|not yet merged|尚未合并'
scan_regex "old missing chunk:line prefix claim" '不模拟[^。]*chunk:line|无[^。]*chunk:line[^。]*前缀'
scan_regex "nonexistent audit_core.md reference" 'audit_core\.md'

# Old PROTO_NOJIT / PROTO_BITOP claims: allow modern removal/fallback wording
# but reject claims that appended opcodes remain forced through the interpreter
# or that PROTO_BITOP is still part of GCproto.flags.
stale_nojit="$(grep -RInE --include='*.md' -- \
  '暂以[^。]*PROTO_NOJIT|PROTO_NOJIT[^。]*走 x64 解释器' "$ROOT/v3" 2>/dev/null || true)"
if [ -n "$stale_nojit" ]; then
  fail_line "stale claim (old PROTO_NOJIT interpreter fallback):"
  printf '%s\n' "$stale_nojit" | sed "s|^$ROOT/||" | sed 's/^/  /'
else
  echo "PASS no stale claim: old PROTO_NOJIT interpreter fallback"
fi
proto_bitop="$(grep -RInE --include='*.md' -- 'PROTO_BITOP' "$ROOT/v3" 2>/dev/null || true)"
if [ -n "$proto_bitop" ]; then
  stale_bitop="$(printf '%s\n' "$proto_bitop" | \
    grep -vE 'removed|已移除|不再|not serialized' || true)"
  if [ -n "$stale_bitop" ]; then
    fail_line "stale claim (old PROTO_BITOP presence):"
    printf '%s\n' "$stale_bitop" | sed "s|^$ROOT/||" | sed 's/^/  /'
  else
    echo "PASS no stale claim: old PROTO_BITOP presence (only historical removal notes)"
  fi
else
  echo "PASS no stale claim: old PROTO_BITOP presence"
fi

scan_regex "stale quick-mode 48 scripts" '48[[:space:]]+scripts|48[[:space:]]+non-benchmark'
scan_regex "stale 50-script breakdown" '50-script breakdown|all 50[[:space:]]+`test/v3`'
scan_regex "stale current xi/script count" 'xi 4\b|xi 7\b|：53 个脚本'
scan_regex "stale ASan selector count/claim" 'resolves to 54 files|normal/ASan selector|covered by the normal gate and the ASan selector'
stale_removed_backend="$(grep -RInE --include='*.md' --exclude='*_PROOF.md' -- \
  'ARM32 has a compile-time assertion|DISPATCH_GL\(strempty/tmpbuf/tmptv\)|ARM dispatch padding 静态断言|x86-32 多库运行期验证通过|已为 x86/ARM/ARM64/MIPS/MIPS64/PPC DynASM' "$ROOT/v3" 2>/dev/null || true)"
if [ -n "$stale_removed_backend" ]; then
  fail_line "stale claim (stale removed-backend claims):"
  printf '%s\n' "$stale_removed_backend" | sed "s|^$ROOT/||" | sed 's/^/  /'
else
  echo "PASS no stale claim: stale removed-backend claims (non-proof docs)"
fi
if grep -q 'x86-32 multilib 运行验证' "$ROOT/README.md" 2>/dev/null; then
  fail_line "stale removed-backend claim (root README x86-32 multilib runtime validation)"
else
  echo "PASS no stale claim: root README unqualified obsolete-backend runtime validation"
fi
stale_arm64_runtime="$(grep -RInE --include='*.md' --exclude='*_PROOF.md' -- \
  'no ARM64/RV64 runtime (or QEMU )?validation|无 ARM64/RV64 运行期验证' \
  "$ROOT/v3" "$ROOT/README.md" 2>/dev/null || true)"
if [ -n "$stale_arm64_runtime" ]; then
  stale_arm64_runtime="$(printf '%s\n' "$stale_arm64_runtime" | \
    grep -vE 'Stage B itself|its own|当时|后续|历史|historical|previously' || true)"
fi
if [ -n "$stale_arm64_runtime" ]; then
  fail_line "stale claim (unqualified no ARM64/RV64 runtime validation; non-proof docs):"
  printf '%s\n' "$stale_arm64_runtime" | sed "s|^$ROOT/||" | sed 's/^/  /'
else
  echo "PASS no stale claim: unqualified no ARM64/RV64 runtime validation (non-proof docs)"
fi
scan_regex "stale M3-only JIT rejection message" 'XI IR is not eligible for M3 numeric-loop JIT|prototype has unsupported flags for M3 JIT'
scan_regex "stale M3 independent-verification pending claim" 'M3 independent verification pending|independent verification pending at merge time|独立验证进行中|独立验证待完成|合并时独立验证待完成|独立验证进行中/完成后'
scan_regex "unqualified sidecar serialization claim" 'Sidecar IR is (still )?not serialized([;.]|$)'
scan_regex "unqualified sidecar serialization non-goal" 'or serialization of the sidecar IR\.|JIT/trace replacement and sidecar serialization\.|or any new bytecode dump/load serialization for XI IR\.|serialization (of the sidecar IR )?is a non-goal'
scan_regex "unqualified legacy GC64 fallback claim" '`LUAJIT_DISABLE_GC64` falls back to|`LUAJIT_DISABLE_GC64` uses the legacy x86 VM backend'

scan_paragraph_regex() { # label extended-regex over whitespace-collapsed paragraphs
  local label="$1" pattern="$2" matches
  if ! command -v awk >/dev/null 2>&1; then
    fail_line "awk required for paragraph stale-claim scan ($label)"
    return 0
  fi
  matches="$(find "$ROOT/v3" -type f -name '*.md' -exec awk -v pat="$pattern" '
    function flush() {
      if (buf != "") {
        gsub(/[ \t]+/, " ", buf)
        if (buf ~ pat) printf "%s:%d: %s\n", fname, start, first
      }
      buf = ""; first = ""; start = 0
    }
    FNR == 1 { flush(); fname = FILENAME }
    /^[ \t]*$/ { flush(); next }
    {
      if (buf == "") { start = FNR; first = $0; buf = $0 }
      else { buf = buf " " $0 }
    }
    END { flush() }
  ' {} + 2>/dev/null || true)"
  if [ -n "$matches" ]; then
    fail_line "stale claim ($label):"
    printf '%s\n' "$matches" | sed "s|^$ROOT/||" | sed 's/^/  /'
  else
    echo "PASS no stale claim: $label"
  fi
}

scan_paragraph_regex "ASan selector wrongly claims normal-only tests" 'ctfe_memory\.lua.*(covered by the normal gate and the ASan selector|normal/ASan selector)'

section "dynamic tree count consistency"

ACTUAL_TEST_V3_COUNT="$(find "$ROOT/test/v3" -maxdepth 1 -type f -name '*.lua' | wc -l | tr -d ' ')"
ACTUAL_XI_TEST_COUNT="$(find "$ROOT/test/v3" -maxdepth 1 -type f -name 'xi_ssa_*.lua' | wc -l | tr -d ' ')"
TEST_V3_COUNT=$((ACTUAL_TEST_V3_COUNT + M7_MISSING_IMPL + M9_MISSING_IMPL))
XI_TEST_COUNT=$((ACTUAL_XI_TEST_COUNT + M7_MISSING_IMPL + M9_MISSING_IMPL))
BENCH_COUNT=0
for bench in pattern_bench.lua global_plus_microbench.lua; do
  if [ -f "$ROOT/test/v3/$bench" ]; then
    BENCH_COUNT=$((BENCH_COUNT + 1))
  fi
done
QUICK_COUNT=$((TEST_V3_COUNT - BENCH_COUNT))
QUICK_INVOCATIONS=$((QUICK_COUNT * 2))
TOTAL_INVOCATIONS=$((TEST_V3_COUNT * 2))

echo "doc_check: tree test/v3 scripts=$TEST_V3_COUNT xi=$XI_TEST_COUNT quick=$QUICK_COUNT (actual=$ACTUAL_TEST_V3_COUNT/$ACTUAL_XI_TEST_COUNT; m7_missing_impl=$M7_MISSING_IMPL; manifest_pending=$M7_PREP_PENDING; m9_missing_impl=$M9_MISSING_IMPL; m9_manifest_pending=$M9_PREP_PENDING)"

check_regex_in_doc() { # label relative-path extended-regex
  local label="$1" rel="$2" pattern="$3"
  if [ ! -f "$ROOT/$rel" ]; then
    fail_line "count check missing file ($label): $rel"
  elif grep -qE -- "$pattern" "$ROOT/$rel"; then
    echo "PASS count consistency: $label"
  else
    fail_line "count inconsistency ($label): $rel does not match /$pattern/"
  fi
}

check_regex_in_doc "v3/README total scripts" "v3/README.md" "\*\*${TEST_V3_COUNT} scripts\*\*"
check_regex_in_doc "v3/README quick smoke" "v3/README.md" "test/v3 ${QUICK_COUNT} scripts x2 modes"
check_regex_in_doc "v3/README quick gate" "v3/README.md" "runs ${QUICK_COUNT} x2"
check_regex_in_doc "v3/README xi scripts" "v3/README.md" "xi ${XI_TEST_COUNT} \("
check_regex_in_doc "CI_GATE total scripts" "v3/docs/CI_GATE.md" "\*\*${TEST_V3_COUNT} scripts\*\*"
check_regex_in_doc "CI_GATE quick mode" "v3/docs/CI_GATE.md" "runs ${QUICK_COUNT} in both"
check_regex_in_doc "CI_GATE ci quick" "v3/docs/CI_GATE.md" "the ${QUICK_COUNT} non-benchmark"
check_regex_in_doc "CI_GATE xi scripts" "v3/docs/CI_GATE.md" "xi ${XI_TEST_COUNT}"
check_regex_in_doc "scripts README total scripts" "v3/scripts/README.md" "\*\*${TEST_V3_COUNT} scripts\*\*"
check_regex_in_doc "scripts README quick mode" "v3/scripts/README.md" "\(${QUICK_COUNT} x 2 = ${QUICK_INVOCATIONS}\)"
check_regex_in_doc "scripts README breakdown" "v3/scripts/README.md" "${TEST_V3_COUNT}-script breakdown"
check_regex_in_doc "scripts README xi scripts" "v3/scripts/README.md" "ctfe 2, xi ${XI_TEST_COUNT}"
check_regex_in_doc "scripts README limitations quick" "v3/scripts/README.md" "\(${QUICK_COUNT} scripts x 2 modes = ${QUICK_INVOCATIONS}\)"
check_regex_in_doc "V3_DESIGN total scripts" "v3/docs/V3_DESIGN.md" "\*\*${TEST_V3_COUNT}\*\* 个"
check_regex_in_doc "V3_DESIGN quick mode" "v3/docs/V3_DESIGN.md" "后 ${QUICK_COUNT}×2 = ${QUICK_INVOCATIONS}"
check_regex_in_doc "V3_DESIGN xi scripts" "v3/docs/V3_DESIGN.md" "含 ${XI_TEST_COUNT} 个 XI 测试"
check_regex_in_doc "V3_STATUS total scripts" "v3/docs/V3_STATUS.md" "：${TEST_V3_COUNT} 个脚本\*\*"
check_regex_in_doc "V3_STATUS quick mode" "v3/docs/V3_STATUS.md" "后 ${QUICK_COUNT}×2 = \*\*${QUICK_INVOCATIONS} 次调用\*\*"
check_regex_in_doc "V3_STATUS xi scripts" "v3/docs/V3_STATUS.md" "xi ${XI_TEST_COUNT}："
check_regex_in_doc "root README current tree invocations" "README.md" "当前树 \*\*${TEST_V3_COUNT}×2=${TOTAL_INVOCATIONS}/"

asan_selector_count() {
  local files=() f existing seen base
  add_glob() {
    for f in "$@"; do
      [ -f "$f" ] || continue
      base="$(basename -- "$f")"
      case "$base" in
        pattern_bench.lua|global_plus_microbench.lua) continue ;;
        global_plus_cli.lua|global_plus_linter.lua) continue ;;
      esac
      seen=0
      if [ "${#files[@]}" -gt 0 ]; then
        for existing in "${files[@]}"; do
          if [ "$existing" = "$f" ]; then seen=1; break; fi
        done
      fi
      if [ "$seen" -eq 0 ]; then files+=("$f"); fi
    done
  }
  add_glob "$ROOT"/test/v3/pattern_*.lua
  add_glob "$ROOT"/test/v3/fix_pattern_*.lua
  add_glob "$ROOT"/test/v3/gc_*.lua
  add_glob "$ROOT"/test/v3/fix_gc_*.lua
  add_glob "$ROOT"/test/v3/ffi_*.lua
  add_glob "$ROOT"/test/v3/fix_ffi_*.lua
  add_glob "$ROOT"/test/v3/global_plus_*.lua
  add_glob "$ROOT"/test/v3/fix_global_plus.lua
  add_glob "$ROOT"/test/v3/instr_*.lua
  add_glob "$ROOT"/test/v3/fix_instr_*.lua
  add_glob "$ROOT"/test/v3/serializer_*.lua
  add_glob "$ROOT"/test/v3/xi_ssa_*.lua
  for name in test_audit_subset.lua test_compound3.lua test_idiv_bitmm.lua \
              test_namedvararg.lua test_syntax_edges.lua ctfe_core.lua \
              run_gc_tests.lua; do
    [ -f "$ROOT/test/v3/$name" ] && files+=("$ROOT/test/v3/$name")
  done
  add_glob "$ROOT"/v3/tests/jit_*.lua
  printf '%s\n' "${#files[@]}"
}

ASAN_SELECTED_ACTUAL="$(asan_selector_count)"
ASAN_SELECTED=$((ASAN_SELECTED_ACTUAL + M7_MISSING_IMPL + M9_MISSING_IMPL))
ASAN_INVOCATIONS=$((ASAN_SELECTED * 2))
echo "doc_check: tree ASan selector files=$ASAN_SELECTED invocations=$ASAN_INVOCATIONS (actual=$ASAN_SELECTED_ACTUAL; m7_missing_impl=$M7_MISSING_IMPL; manifest_pending=$M7_PREP_PENDING; m9_missing_impl=$M9_MISSING_IMPL; m9_manifest_pending=$M9_PREP_PENDING)"
check_regex_in_doc "CI_GATE ASan selector count" "v3/docs/CI_GATE.md" "resolves to ${ASAN_SELECTED} files x 2 modes"
check_regex_in_doc "CI_GATE ASan invocations" "v3/docs/CI_GATE.md" "${ASAN_INVOCATIONS} invocations"
check_regex_in_doc "scripts README ASan selector count" "v3/scripts/README.md" "resolves to ${ASAN_SELECTED} files x 2 modes"
check_regex_in_doc "scripts README ASan invocations" "v3/scripts/README.md" "${ASAN_INVOCATIONS} invocations"
check_regex_in_doc "V3_STATUS ASan selector count" "v3/docs/V3_STATUS.md" "${ASAN_SELECTED} 文件×2"

section "summary"
echo "doc_check: failures=$failures"
if [ "$fail" -eq 0 ]; then
  echo "DOC CHECK PASSED"
else
  echo "DOC CHECK FAILED (stale/missing documentation listed above)"
fi
exit "$fail"
