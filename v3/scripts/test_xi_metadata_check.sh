#!/usr/bin/env bash
# Negative self-test for xi_metadata_check.sh. Uses bash/awk/coreutils only.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CHECK="$ROOT/v3/scripts/xi_metadata_check.sh"
SRC="$ROOT/v3/metadata/x64_contract.tsv"
tmpdir="$(mktemp -d)" || { echo "test_xi_metadata_check: FAIL: mktemp" >&2; exit 1; }
cleanup() { rm -rf "$tmpdir"; }
trap cleanup EXIT HUP INT TERM

failures=0
fail() { echo "test_xi_metadata_check: FAIL: $*" >&2; failures=$((failures + 1)); }
ok() { echo "PASS $*"; }

if [ ! -f "$CHECK" ] || [ ! -f "$SRC" ]; then
  echo "test_xi_metadata_check: FAIL: missing checker or table" >&2
  exit 1
fi

# Current table must pass.
if bash "$CHECK" >"$tmpdir/base.log" 2>&1; then
  ok "current table passes xi_metadata_check.sh"
else
  fail "current table unexpectedly failed"
  sed -n '1,80p' "$tmpdir/base.log" >&2
fi

expect_fail() { # label file
  local label="$1" file="$2"
  if bash "$CHECK" "$file" >"$tmpdir/$label.log" 2>&1; then
    fail "defect not rejected: $label"
  else
    ok "rejected defect: $label"
  fi
}

# 1. Missing op row (delete op:TGETV).
awk -F '\t' 'BEGIN{OFS="\t"} $1 != "op:TGETV"' "$SRC" > "$tmpdir/missing_op.tsv"
expect_fail missing_op "$tmpdir/missing_op.tsv"

# 2. Duplicate row (append an existing row).
cp "$SRC" "$tmpdir/duplicate.tsv"
grep -m1 '^op:TGETS	' "$SRC" >> "$tmpdir/duplicate.tsv"
expect_fail duplicate "$tmpdir/duplicate.tsv"

# 3. Bad disposition token in m2_disposition column for one row.
awk -F '\t' 'BEGIN{OFS="\t"} NR==2{$8="maybe"} {print}' "$SRC" > "$tmpdir/bad_disp.tsv"
expect_fail bad_disposition "$tmpdir/bad_disp.tsv"

# 4. Empty exception field on one row (trailing empty field, still 14 cols).
awk -F '\t' 'BEGIN{OFS="\t"} NR==2{$14=""} {print}' "$SRC" > "$tmpdir/empty_exc.tsv"
expect_fail empty_exception "$tmpdir/empty_exc.tsv"

# 5. Malformed column count (remove last field from one row).
awk -F '\t' 'BEGIN{OFS="\t"} NR==2{NF=13} {print}' "$SRC" > "$tmpdir/bad_cols.tsv"
expect_fail malformed_columns "$tmpdir/bad_cols.tsv"

# 6. Ungoverned exception token (owner with no blocker).
awk -F '\t' 'BEGIN{OFS="\t"} NR==2{$14="owner-without-blocker:"} {print}' "$SRC" > "$tmpdir/bad_exc.tsv"
expect_fail ungoverned_exception "$tmpdir/bad_exc.tsv"

# 7. Unresolved referenced rule ID.
awk -F '\t' 'BEGIN{OFS="\t"} NR==2{$5="@guard:does_not_exist"} {print}' "$SRC" > "$tmpdir/bad_ref.tsv"
expect_fail unresolved_reference "$tmpdir/bad_ref.tsv"

echo "test_xi_metadata_check: failures=$failures"
if [ "$failures" -eq 0 ]; then
  echo "XI METADATA CHECK SELF-TEST PASSED"
  exit 0
fi
echo "XI METADATA CHECK SELF-TEST FAILED"
exit 1
