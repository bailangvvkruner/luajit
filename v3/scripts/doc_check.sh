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

fail_line() {
  echo "FAIL $*"
  fail=1
  failures=$((failures + 1))
}

section() { echo; echo "=== $* ==="; }

echo "doc_check: root=$ROOT"

section "required V3 documentation"
REQUIRED_DOCS="
v3/README.md
v3/docs/V3_STATUS.md
v3/docs/V3_DESIGN.md
v3/docs/CI_GATE.md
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
v3/docs/SELFHOST_SEED_M0.md
v3/docs/SELFHOST_SEED_M0_PROOF.md
v3/docs/SELFHOST_SEED_M0B.md
v3/docs/SELFHOST_SEED_M0B_PROOF.md
v3/docs/SELFHOST_SEED_M0C.md
v3/docs/PLATFORM_BASELINE.md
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
"
for rel in $REQUIRED_DOCS; do
  if [ -f "$ROOT/$rel" ]; then
    echo "PASS doc exists: $rel"
  else
    fail_line "missing required V3 doc: $rel"
  fi
done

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
scan_regex "old selfhost test count 10" '10[[:space:]]*(tests|个|测试)'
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

section "summary"
echo "doc_check: failures=$failures"
if [ "$fail" -eq 0 ]; then
  echo "DOC CHECK PASSED"
else
  echo "DOC CHECK FAILED (stale/missing documentation listed above)"
fi
exit "$fail"
