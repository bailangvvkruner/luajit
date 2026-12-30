#!/usr/bin/env bash
# Verifier-owned M12-S1 remote legacy/default-unchanged gate. Runs inside
# owbuild-builder:bookworm container, workspace luajit3_x64_m12s1_verify.
# Requires exact frozen candidate manifest/binary. Runs full v3 suite,
# explicit M0-M10 + pre/post-M9 legacy tests default and -joff, M10 repeat
# stability, legacy M0-M11/M11-S2 preload/diff suites, candidate M12 test,
# and verifier-owned M12 diff stdout parity. No candidate PASS
# claim if any legacy/default test fails.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
OUT_DIR="${M12S1_LEGACY_OUT_DIR:-v3/verify_m12s1/logs_legacy}"
case "$OUT_DIR" in
  /*) ;;
  *) OUT_DIR="$ROOT/$OUT_DIR" ;;
esac
case "$OUT_DIR" in
  ""|"/"|"$ROOT")
    echo "FAIL m12s1_remote_legacy invalid M12S1_LEGACY_OUT_DIR: $OUT_DIR" >&2; exit 2 ;;
esac
mkdir -p "$OUT_DIR" || { echo "FAIL m12s1_remote_legacy cannot create $OUT_DIR" >&2; exit 2; }
rm -f "$OUT_DIR"/*

fail2() { echo "FAIL m12s1_remote_legacy $*" >&2; exit 2; }
fail1() { echo "FAIL m12s1_remote_legacy $*" >&2; exit 1; }

CCOMMIT="${M12S1_CANDIDATE_COMMIT:-}"
CTREE="${M12S1_CANDIDATE_TREE:-}"
CANDIDATE_RELVER="${M12S1_CANDIDATE_RELVER:-}"
CANDIDATE_MANIFEST_SHA256="${M12S1_CANDIDATE_MANIFEST_SHA256:-}"
CANDIDATE_LUA_SHA256="${M12S1_CANDIDATE_LUA_SHA256:-}"
[ -n "$CCOMMIT" ] && [ -n "$CTREE" ] && [ -n "$CANDIDATE_RELVER" ] &&
  [ -n "$CANDIDATE_MANIFEST_SHA256" ] && [ -n "$CANDIDATE_LUA_SHA256" ] ||
  fail2 "explicit candidate commit/tree/relver/manifest_sha/lua_sha are required"
[[ "$CANDIDATE_MANIFEST_SHA256" =~ ^[0-9a-f]{64}$ ]] || fail2 "malformed manifest sha"
[[ "$CANDIDATE_LUA_SHA256" =~ ^[0-9a-f]{64}$ ]] || fail2 "malformed lua sha"
export M12S1_CANDIDATE_COMMIT="$CCOMMIT" M12S1_CANDIDATE_TREE="$CTREE" \
       M12S1_CANDIDATE_RELVER="$CANDIDATE_RELVER" \
       M12S1_CANDIDATE_MANIFEST_SHA256="$CANDIDATE_MANIFEST_SHA256"
MANIFEST="${M12S1_CANDIDATE_MANIFEST:-v3/verify_m12s1/candidate_manifest.sha256}"

check_manifest() {
  local phase="$1" rc=0
  local mf="$MANIFEST"
  case "$mf" in /*) ;; *) mf="$ROOT/$mf" ;; esac
  timeout 120 bash v3/verify_m12s1/manifest_check.sh candidate --root "$ROOT" \
    --manifest "$mf" --expected-sha256 "$CANDIDATE_MANIFEST_SHA256" \
    >"$OUT_DIR/check_candidate_${phase}.out" 2>"$OUT_DIR/check_candidate_${phase}.err" || rc=$?
  echo "MANIFEST_CANDIDATE_${phase}_RC=$rc"
  cat "$OUT_DIR/check_candidate_${phase}.out"
  [ -s "$OUT_DIR/check_candidate_${phase}.err" ] && cat "$OUT_DIR/check_candidate_${phase}.err" >&2
  return "$rc"
}

check_manifest pre || fail2 "candidate manifest check failed before legacy tests"
BIN="$ROOT/src/luajit"
[ -x "$BIN" ] || fail2 "candidate binary missing at $BIN"
GOT_SHA="$(sha256sum "$BIN" | awk '{print $1}')"
echo "CANDIDATE_LUA_SHA256=$GOT_SHA"
[ "$GOT_SHA" = "$CANDIDATE_LUA_SHA256" ] ||
  fail2 "candidate binary sha mismatch got=$GOT_SHA want=$CANDIDATE_LUA_SHA256"
BIN_VERSION="$("$BIN" -v 2>&1 || true)"
echo "CANDIDATE_LUA_VERSION=$BIN_VERSION"
case "$BIN_VERSION" in
  *"LuaJIT 2.1.$CANDIDATE_RELVER"*) ;;
  *) fail2 "candidate binary version/relver mismatch" ;;
esac

legacy_fail=0
run_one() {
  local label="$1" mode="$2" file="$3"
  local mflag=""
  [ "$mode" = "joff" ] && mflag="-joff"
  local log="$OUT_DIR/$(printf '%s_%s' "$label" "$mode" | tr -c 'A-Za-z0-9_.-' '_').log"
  local rc=0
  timeout 240 env LUA_PATH= LUA_INIT= V3_LUAJIT_BIN="$BIN" "$BIN" $mflag "$file" \
    >"$log" 2>&1 || rc=$?
  local bad=0
  if [ "$rc" -ne 0 ] || grep -q '^FAIL ' "$log"; then bad=1; legacy_fail=$((legacy_fail + 1)); fi
  echo "LEGACY_RUN label=$label mode=$mode file=$file rc=$rc bad=$bad tail=$(tail -1 "$log" 2>/dev/null | tr '\t' ' ' | cut -c1-160)"
  return "$bad"
}

echo "=== full test/v3/run.sh (default + -joff) ==="
timeout 1800 env V3_CHECK_INTERNAL_BENCH=1 LUA_PATH= LUA_INIT= sh test/v3/run.sh \
  >"$OUT_DIR/run_sh.log" 2>&1
RUNSH_RC=$?
echo "RUN_SH_RC=$RUNSH_RC"
tail -40 "$OUT_DIR/run_sh.log" || true
if [ "$RUNSH_RC" -ne 0 ] || grep -q '^FAIL ' "$OUT_DIR/run_sh.log"; then
  legacy_fail=$((legacy_fail + 1))
  echo "FAIL m12s1_remote_legacy full test/v3/run.sh failed rc=$RUNSH_RC" >&2
fi

echo "=== explicit historical M0-M10/preload/post-M9 tests (default + -joff) ==="
HISTORICAL="xi_ssa_m0.lua xi_ssa_m1.lua xi_ssa_m2.lua xi_ssa_m3.lua xi_ssa_m4.lua
xi_ssa_m5.lua xi_ssa_m6.lua xi_ssa_m7.lua xi_ssa_m8.lua xi_ssa_m9.lua
xi_ssa_m10.lua xi_ssa_m11.lua xi_ssa_m11s2.lua
xi_ssa_preload.lua xi_ssa_postm9_fix.lua
xi_ssa_diff.lua xi_ssa_m1_diff.lua xi_ssa_m2_diff.lua xi_ssa_m3_diff.lua
xi_ssa_m4_diff.lua xi_ssa_m5_diff.lua xi_ssa_m6_diff.lua xi_ssa_m7_diff.lua
xi_ssa_m8_diff.lua xi_ssa_m9_diff.lua xi_ssa_m11_diff.lua
xi_ssa_m11s2_diff.lua xi_ssa_preload_diff.lua xi_ssa_postm9_fix_diff.lua"
for f in $HISTORICAL; do
  if [ ! -f "test/v3/$f" ]; then
    echo "FAIL m12s1_remote_legacy missing historical test test/v3/$f" >&2
    legacy_fail=$((legacy_fail + 1))
    continue
  fi
  run_one "$f" default "test/v3/$f" || true
  run_one "$f" joff "test/v3/$f" || true
done

echo "=== immutable legacy M11-S1/M11-S2 tests (default + -joff) ==="
for legacy_f in xi_ssa_m11.lua xi_ssa_m11s2.lua; do
  if [ -f "test/v3/$legacy_f" ]; then
    run_one "$legacy_f" default "test/v3/$legacy_f" || true
    run_one "$legacy_f" joff "test/v3/$legacy_f" || true
  else
    echo "FAIL m12s1_remote_legacy missing immutable legacy test test/v3/$legacy_f" >&2
    legacy_fail=$((legacy_fail + 1))
  fi
done
echo "=== candidate M12-S1 test and verifier-owned diff ==="
if [ -f "test/v3/xi_ssa_m12s1.lua" ]; then
  run_one "xi_ssa_m12s1.lua" default "test/v3/xi_ssa_m12s1.lua" || true
  run_one "xi_ssa_m12s1.lua" joff "test/v3/xi_ssa_m12s1.lua" || true
else
  echo "FAIL m12s1_remote_legacy missing candidate test test/v3/xi_ssa_m12s1.lua" >&2
  legacy_fail=$((legacy_fail + 1))
fi
VERIFIER_DIFF="${M12S1_VERIFIER_DIFF:-v3/verify_m12s1/verifier_diff.lua}"
if [ ! -s "$VERIFIER_DIFF" ]; then
  echo "FAIL m12s1_remote_legacy missing verifier-owned diff test: $VERIFIER_DIFF" >&2
  legacy_fail=$((legacy_fail + 1))
else
  timeout 300 env LUA_PATH= LUA_INIT= "$BIN" "$VERIFIER_DIFF" \
    >"$OUT_DIR/m12s1_diff_default.out" 2>"$OUT_DIR/m12s1_diff_default.err"
  rc_d=$?
  timeout 300 env LUA_PATH= LUA_INIT= "$BIN" -joff "$VERIFIER_DIFF" \
    >"$OUT_DIR/m12s1_diff_joff.out" 2>"$OUT_DIR/m12s1_diff_joff.err"
  rc_j=$?
  sha_d=$(sha256sum "$OUT_DIR/m12s1_diff_default.out" | awk '{print $1}')
  sha_j=$(sha256sum "$OUT_DIR/m12s1_diff_joff.out" | awk '{print $1}')
  echo "M12S1_DIFF_DEFAULT_RC=$rc_d M12S1_DIFF_JOFF_RC=$rc_j"
  echo "M12S1_DIFF_STDOUT_SHA default=$sha_d joff=$sha_j"
  cat "$OUT_DIR/m12s1_diff_default.out" || true
  [ -s "$OUT_DIR/m12s1_diff_default.err" ] && cat "$OUT_DIR/m12s1_diff_default.err" >&2
  [ -s "$OUT_DIR/m12s1_diff_joff.err" ] && cat "$OUT_DIR/m12s1_diff_joff.err" >&2
  if [ "$rc_d" -ne 0 ] || [ "$rc_j" -ne 0 ] ||
     [ -s "$OUT_DIR/m12s1_diff_default.err" ] ||
     [ -s "$OUT_DIR/m12s1_diff_joff.err" ] ||
     grep -q '^FAIL ' "$OUT_DIR/m12s1_diff_default.out" ||
     grep -q '^FAIL ' "$OUT_DIR/m12s1_diff_joff.out"; then
    legacy_fail=$((legacy_fail + 1))
    echo "FAIL m12s1_remote_legacy verifier diff test failed" >&2
  elif [ "$sha_d" != "$sha_j" ]; then
    legacy_fail=$((legacy_fail + 1))
    echo "FAIL m12s1_remote_legacy verifier diff stdout differs default vs -joff" >&2
  else
    echo "PASS m12s1_remote_legacy verifier diff default/-joff stdout parity"
  fi
fi

echo "=== M10 repeat stability (default + -joff x10) ==="
m10_fail=0
for mode in default joff; do
  mflag=""
  [ "$mode" = "joff" ] && mflag="-joff"
  mode_fail=0
  for i in $(seq 1 10); do
    timeout 180 env LUA_PATH= LUA_INIT= "$BIN" $mflag test/v3/xi_ssa_m10.lua \
      >"$OUT_DIR/m10_${mode}_${i}.log" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ] || grep -q '^FAIL ' "$OUT_DIR/m10_${mode}_${i}.log"; then
      mode_fail=$((mode_fail + 1))
      m10_fail=$((m10_fail + 1))
      legacy_fail=$((legacy_fail + 1))
      echo "FAIL m10 repeat mode=$mode iter=$i rc=$rc" >&2
    fi
  done
  echo "M10_REPEAT mode=$mode total=10 fail=$mode_fail"
done

check_manifest post || fail2 "candidate manifest check failed after legacy tests"
if [ "$legacy_fail" -ne 0 ]; then
  echo "FAIL m12s1_remote_legacy legacy_fail=$legacy_fail"
  exit 1
fi
echo "M12S1_LEGACY_GATE=PASS"
exit 0
