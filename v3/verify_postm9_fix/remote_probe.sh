#!/bin/bash
# Verifier-only post-M9 probe: manifest/gate fail-closed guard, new diff
# default/-joff stdout parity, table_alloc/table_store/call_helper/
# fallback_coercion workload smoke regressions. Aggregates all rc/checks.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed before probe"; exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_postm9_fix/gate_values.txt |
   grep -q '<PENDING_FREEZE>'; then
  echo "FAIL post-M9 gate_values.txt still has pending placeholders before probe"; exit 2
fi
grep -q '^status=FROZEN$' v3/verify_postm9_fix/gate_values.txt || {
  echo "FAIL post-M9 gate_values.txt status is not FROZEN"; exit 2
}
fail=0
run_checked() {
  local rc_label="$1" expected="$2"; shift 2
  local out rc
  out="$(mktemp "${TMPDIR:-/tmp}/lj3_postm9_probe.XXXXXX")" || {
    echo "FAIL cannot create probe output temp file"; fail=1; return 1
  }
  "$@" >"$out" 2>&1
  rc=$?
  cat "$out"
  echo "$rc_label=$rc"
  if [ "$rc" -ne 0 ]; then echo "FAIL $rc_label rc=$rc"; fail=1; fi
  if [ -n "$expected" ] && ! grep -Eq -- "$expected" "$out"; then
    echo "FAIL $rc_label expected output missing: $expected"; fail=1
  fi
  rm -f "$out"
  return 0
}
echo "=== post-M9 diff default/-joff parity smoke ==="
out_d=$(mktemp "${TMPDIR:-/tmp}/lj3_postm9_probe_diff.XXXXXX") || exit 1
out_j=$(mktemp "${TMPDIR:-/tmp}/lj3_postm9_probe_diff.XXXXXX") || exit 1
timeout 600 ./src/luajit test/v3/xi_ssa_postm9_fix_diff.lua >"$out_d" 2>&1
rd=$?
timeout 600 ./src/luajit -joff test/v3/xi_ssa_postm9_fix_diff.lua >"$out_j" 2>&1
rj=$?
cat "$out_d"; echo "POSTM9_DIFF_DEFAULT_RC=$rd"
cat "$out_j"; echo "POSTM9_DIFF_JOFF_RC=$rj"
sd=$(sha256sum "$out_d" | awk '{print $1}'); sj=$(sha256sum "$out_j" | awk '{print $1}')
echo "POSTM9_DIFF_STDOUT_SHA default=$sd joff=$sj"
if [ "$rd" -ne 0 ] || [ "$rj" -ne 0 ] || [ "$sd" != "$sj" ]; then
  echo "FAIL post-M9 diff default/-joff parity rd=$rd rj=$rj"; fail=1
fi
rm -f "$out_d" "$out_j"
echo "=== table_alloc_loop direct smoke ==="
run_checked BENCH_TABLE_ALLOC_SMOKE_RC '^PASS table_alloc_loop n=1000 checksum=1501500$' \
  timeout 180 ./src/luajit v3/bench/table_alloc_loop.lua 1000
echo "=== table_alloc_loop -joff direct smoke ==="
run_checked BENCH_TABLE_ALLOC_JOFF_RC '^PASS table_alloc_loop n=1000 checksum=1501500$' \
  timeout 180 ./src/luajit -joff v3/bench/table_alloc_loop.lua 1000
echo "=== call_helper_loop M8 regression smoke ==="
run_checked BENCH_CALL_SMOKE_RC '^PASS call_helper_loop n=1000 checksum=46686$' \
  timeout 180 ./src/luajit v3/bench/call_helper_loop.lua 1000
echo "=== fallback_coercion M7 regression smoke ==="
run_checked BENCH_FALLBACK_SMOKE_RC '^PASS fallback_coercion n=1000 checksum=500500$' \
  timeout 180 ./src/luajit v3/bench/fallback_coercion.lua 1000
echo "=== table_store_loop M6 regression smoke ==="
run_checked BENCH_TABLE_STORE_RC '^PASS table_store_loop n=1000 checksum=49906$' \
  timeout 180 ./src/luajit v3/bench/table_store_loop.lua 1000
if [ "$fail" -eq 0 ]; then echo "PASS xi_postm9_fix_remote_probe failures=0"; exit 0
else echo "FAIL xi_postm9_fix_remote_probe failures=$fail"; exit 1; fi
