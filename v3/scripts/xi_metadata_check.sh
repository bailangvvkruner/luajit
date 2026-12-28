#!/usr/bin/env bash
# Fail-closed static checker for v3/metadata/x64_contract.tsv.
# Bash/awk only; no Lua runtime or build dependency.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TABLE="${1:-$ROOT/v3/metadata/x64_contract.tsv}"
HDR_FILE="$ROOT/src/lj_xi.h"
VERIFY_SRC="$ROOT/src/lj_xi_lower.c"
EXPECTED_HEADER='id	kind	operand_def_constraints	effect_class_commit_boundary	guard_class_order	snapshot_pc_rule	eligibility_predicate_flag	m2_disposition	jit_disposition	verifier_disposition	serializer_disposition	verifier_check_id	owner_slice	exception_owner_exit_blocker'

failures=0
fail() {
  echo "xi_metadata_check: FAIL: $*" >&2
  failures=$((failures + 1))
}
pass() { echo "PASS $*"; }

tmpdir="$(mktemp -d)" || { echo "xi_metadata_check: FAIL: mktemp" >&2; exit 1; }
cleanup() { rm -rf "$tmpdir"; }
trap cleanup EXIT HUP INT TERM

if [ ! -f "$TABLE" ]; then
  echo "xi_metadata_check: FAIL: missing table $TABLE" >&2
  exit 1
fi
if [ ! -s "$TABLE" ]; then
  echo "xi_metadata_check: FAIL: empty table $TABLE" >&2
  exit 1
fi
if [ ! -f "$HDR_FILE" ]; then
  echo "xi_metadata_check: FAIL: missing opcode header $HDR_FILE" >&2
  exit 1
fi
if [ ! -f "$VERIFY_SRC" ]; then
  echo "xi_metadata_check: FAIL: missing verifier source $VERIFY_SRC" >&2
  exit 1
fi

# 1. Exact header and column count.
first_line="$(sed -n '1p' "$TABLE")"
if [ "$first_line" != "$EXPECTED_HEADER" ]; then
  fail "header mismatch: expected exact 14-column header in required order"
else
  pass "header exact 14 columns in required order"
fi

# 2. Row shape, nonempty required fields, kind/disposition vocabularies,
#    duplicate ID detection, ID-to-kind prefix, and governed exceptions.
awk -F '\t' -v out="$tmpdir/awk_fail" '
  BEGIN {
    nfail = 0
    kinds["op"] = 1; kinds["guard"] = 1; kinds["snapshot"] = 1; kinds["eligibility"] = 1
    disp["supported"] = 1; disp["reject"] = 1; disp["not-serialized"] = 1
  }
  function bad(msg, line) {
    printf "%s: %s\n", line, msg > out
    nfail++
  }
  NR == 1 { next }
  {
    if (NF != 14) { bad("column count " NF " (want 14)", NR); next }
    for (i = 1; i <= 14; i++) {
      if ($i == "") bad("empty required field col " i, NR)
    }
    id = $1; kind = $2
    if (id in seen) bad("duplicate id " id, NR)
    seen[id] = 1
    if (!(kind in kinds)) bad("bad kind " kind, NR)
    if (kind == "op" && id !~ /^op:[A-Z0-9_]+$/) bad("op row id must be op:<NAME>", NR)
    if (kind == "guard" && id !~ /^guard:/) bad("guard row id must start guard:", NR)
    if (kind == "snapshot" && id !~ /^snapshot:/) bad("snapshot row id must start snapshot:", NR)
    if (kind == "eligibility" && id !~ /^elig:/) bad("eligibility row id must start elig:", NR)
    for (i = 8; i <= 11; i++) {
      if (!($i in disp)) bad("bad disposition token col " i "=" $i, NR)
    }
    exc = $14
    if (exc != "-" && exc !~ /^[A-Za-z0-9_/-]+: .+/) {
      bad("exception must be - or <owner>: <blocker>", NR)
    }
  }
  END {
    if (nfail == 0) exit 0
    exit 1
  }
' "$TABLE" || true
if [ -s "$tmpdir/awk_fail" ]; then
  while IFS= read -r msg; do fail "$msg"; done < "$tmpdir/awk_fail"
else
  pass "rows have 14 columns, nonempty fields, valid kinds/dispositions/exceptions, unique IDs"
fi

# 3. Extract current XI_OP_* enum names from src/lj_xi.h and compare 1:1.
awk '
  /XI_OP_PARAM = 0/ { in_enum = 1 }
  in_enum {
    line = $0
    while (match(line, /XI_OP_[A-Z0-9_]+/)) {
      tok = substr(line, RSTART, RLENGTH)
      line = substr(line, RSTART + RLENGTH)
      if (tok == "XI_OP__MAX") { in_enum = 0; break }
      name = tok; sub(/^XI_OP_/, "", name)
      if (name != "" && name != "_MAX") print name
    }
    if (!in_enum) exit
  }
' "$HDR_FILE" | sort -u > "$tmpdir/enum_ops"
awk -F '\t' 'NR>1 && $2=="op" { sub(/^op:/,"",$1); print $1 }' "$TABLE" > "$tmpdir/table_ops_raw"
sort "$tmpdir/table_ops_raw" > "$tmpdir/table_ops"
if [ ! -s "$tmpdir/enum_ops" ]; then
  fail "could not extract any XI_OP_* enum entries from $HDR_FILE"
elif [ "$(wc -l < "$tmpdir/enum_ops")" -ne "$(wc -l < "$tmpdir/table_ops")" ] || \
     [ "$(wc -l < "$tmpdir/table_ops")" -ne "$(wc -l < "$tmpdir/table_ops_raw")" ] || \
     ! diff -u "$tmpdir/enum_ops" "$tmpdir/table_ops" > "$tmpdir/op_diff"; then
  fail "kind=op rows must match XI_OP_* enum 1:1 with no missing/extra/duplicate op rows"
  sed -n '1,20p' "$tmpdir/op_diff" >&2 || true
else
  pass "XI_OP_* enum and kind=op rows match exactly 1:1 ($(wc -l < "$tmpdir/enum_ops") ops)"
fi

# 4. Rule rows nonempty and referenced IDs consistent.
rule_count="$(awk -F '\t' 'NR>1 && ($2=="guard"||$2=="snapshot"||$2=="eligibility") {n++} END{print n+0}' "$TABLE")"
if [ "$rule_count" -lt 1 ]; then
  fail "no guard/snapshot/eligibility rule rows"
else
  pass "rule rows present: guard/snapshot/eligibility=$rule_count"
fi
awk -F '\t' 'NR>1 {
  for (i = 1; i <= NF; i++) {
    s = $i
    while (match(s, /@[A-Za-z0-9_:-]+/)) {
      print substr(s, RSTART + 1, RLENGTH - 1)
      s = substr(s, RSTART + RLENGTH)
    }
  }
}' "$TABLE" | sort -u > "$tmpdir/refs"
awk -F '\t' 'NR>1 { print $1 }' "$TABLE" | sort -u > "$tmpdir/ids.txt"
if [ -s "$tmpdir/refs" ] && grep -Fxv -f "$tmpdir/ids.txt" "$tmpdir/refs" > "$tmpdir/bad_refs"; then
  fail "unresolved @row-id reference(s): $(tr '\n' ' ' < "$tmpdir/bad_refs")"
else
  pass "referenced @row IDs all resolve"
fi

# 5. Referenced XI_F_/XI_PREQ_/XI_LOOP_ flag tokens exist in src/lj_xi.h.
grep -oE 'XI_F_[A-Z0-9_]+|XI_PREQ_[A-Z0-9_]+|XI_LOOP_[A-Z0-9_]+' "$TABLE" | sort -u > "$tmpdir/flags_used"
if [ -s "$tmpdir/flags_used" ]; then
  : > "$tmpdir/flags_bad"
  while IFS= read -r tok; do
    if ! grep -Fq "$tok" "$HDR_FILE"; then
      echo "$tok" >> "$tmpdir/flags_bad"
    fi
  done < "$tmpdir/flags_used"
  if [ -s "$tmpdir/flags_bad" ]; then
    fail "unknown flag/predicate token(s): $(tr '\n' ' ' < "$tmpdir/flags_bad")"
  else
    pass "eligibility/flag references exist in header"
  fi
fi

# 6. Non-dash verifier_check_id must be an actual verifier error literal in source.
awk -F '\t' 'NR>1 && $12 != "-" { print $12 }' "$TABLE" | sort -u > "$tmpdir/vcids"
: > "$tmpdir/vcids_bad"
while IFS= read -r vcid; do
  [ -n "$vcid" ] || continue
  if ! grep -Fq "\"$vcid\"" "$VERIFY_SRC"; then
    echo "$vcid" >> "$tmpdir/vcids_bad"
  fi
done < "$tmpdir/vcids"
if [ -s "$tmpdir/vcids_bad" ]; then
  fail "verifier_check_id not found as quoted verifier error literal in src/lj_xi_lower.c: $(tr '\n' ' ' < "$tmpdir/vcids_bad")"
else
  pass "all non-dash verifier_check_id values match verifier error literals"
fi

echo "xi_metadata_check: failures=$failures rows=$(($(wc -l < "$TABLE") - 1))"
if [ "$failures" -eq 0 ]; then
  echo "XI METADATA CHECK PASSED"
  exit 0
fi
echo "XI METADATA CHECK FAILED"
exit 1
