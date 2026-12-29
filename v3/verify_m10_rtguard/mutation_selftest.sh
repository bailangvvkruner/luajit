#!/usr/bin/env bash
# Verifier-owned CP5 #2 fail-closed mutation/self-tests.
# Runs only local static/synthetic checks; never compiles LuaJIT.
set -u

DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
TMP="$(mktemp -d /tmp/lj3_cp5_selftest.XXXXXX)" || {
  echo "FAIL cp5_mutation_selftest cannot create temp dir" >&2
  exit 1
}
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT HUP INT TERM
FAIL() { echo "FAIL cp5_mutation_selftest $*" >&2; exit 1; }

# Build a minimal synthetic PASS lane set for all six verifier probes.
make_fixture() {
  local base="$1"
  local lane dir
  local -a probes=(probe_api probe_resume probe_gc probe_hooks probe_serial probe_reject probe_rtguard)
  for lane in default joff oracle; do
    case "$lane" in
      default) dir="$base/default"; lanename=candidate_default ;;
      joff) dir="$base/joff"; lanename=candidate_joff ;;
      oracle) dir="$base/oracle"; lanename=oracle ;;
    esac
    mkdir -p "$dir"
    for probe in "${probes[@]}"; do
      {
        printf 'CP5_INFO\t%s\tlane\t%s\n' "$probe" "$lanename"
      } > "$dir/$probe.log"
      : > "$dir/$probe.err"
      printf '0\n' > "$dir/$probe.rc"
    done
  done
  # One semantic key per probe, present and equal in all three lanes.
  for lane in default joff oracle; do
    case "$lane" in
      default) dir="$base/default" ;;
      joff) dir="$base/joff" ;;
      oracle) dir="$base/oracle" ;;
    esac
    printf 'CP5_SEM\tprobe_api\tapi_sem\tsame\n' >> "$dir/probe_api.log"
    printf 'CP5_SEM\tprobe_resume\tresume_sem\tsame\n' >> "$dir/probe_resume.log"
    printf 'CP5_SEM\tprobe_gc\tgc_sem\tsame\n' >> "$dir/probe_gc.log"
    printf 'CP5_SEM\tprobe_hooks\thooks_sem\tsame\n' >> "$dir/probe_hooks.log"
    printf 'CP5_SEM\tprobe_reject\treject_sem\tsame\n' >> "$dir/probe_reject.log"
    printf 'CP5_SEM\tprobe_rtguard\tentry_guard_sem\tsame\n' >> "$dir/probe_rtguard.log"
    # Serialization official oracle has no fork API, so only candidate lanes
    # carry its allowlisted local-oracle semantic key.
    if [ "$lane" != oracle ]; then
      printf 'CP5_SEM\tprobe_serial\tlegacy_shape_eff_store_call_eff\tserial_local\n' >> "$dir/probe_serial.log"
    fi
  done
  # Criteria cover P1..P12 globally in candidate lanes; oracle may be empty.
  add_crit() {
    local lane="$1" probe="$2" ptag="$3" name="$4"
    local base="$5" dir
    case "$lane" in
      default) dir="$base/default" ;;
      joff) dir="$base/joff" ;;
      oracle) dir="$base/oracle" ;;
    esac
    printf 'CP5_CRITERION\t%s\t%s\t%s\tPASS\tfixture_ok\n' "$probe" "$ptag" "$name" >> "$dir/$probe.log"
  }
  local lane
  for lane in default joff; do
    add_crit "$lane" probe_api P1 fixture_p1 "$base"
    add_crit "$lane" probe_api P4 fixture_p4 "$base"
    add_crit "$lane" probe_resume P2 fixture_p2 "$base"
    add_crit "$lane" probe_resume P3 fixture_p3 "$base"
    add_crit "$lane" probe_resume P6 fixture_p6 "$base"
    add_crit "$lane" probe_gc P5 fixture_p5 "$base"
    add_crit "$lane" probe_gc P10 fixture_p10 "$base"
    add_crit "$lane" probe_gc P11 fixture_p11 "$base"
    add_crit "$lane" probe_hooks P7 fixture_p7 "$base"
    add_crit "$lane" probe_hooks P8 fixture_p8 "$base"
    add_crit "$lane" probe_serial P9 fixture_p9 "$base"
    add_crit "$lane" probe_reject P12 fixture_p12 "$base"
    add_crit "$lane" probe_rtguard P13 fixture_p13 "$base"
  done
  for lane in default joff oracle; do
    case "$lane" in
      default) dir="$base/default"; lanename=candidate_default ;;
      joff) dir="$base/joff"; lanename=candidate_joff ;;
      oracle) dir="$base/oracle"; lanename=oracle ;;
    esac
    for probe in "${probes[@]}"; do
      printf 'CP5_PROBE_DONE\t%s\tfailures=0\tharness_errors=0\tlane=%s\n' \
        "$probe" "$lanename" >> "$dir/$probe.log"
    done
  done
}

FIX="$TMP/fixture"
make_fixture "$FIX"
python3 "$DIR/compare_lanes.py" \
  --dir-default "$FIX/default" --dir-joff "$FIX/joff" --dir-oracle "$FIX/oracle" \
  --out-dir "$TMP/out_base" > "$TMP/base.out" 2> "$TMP/base.err" ||
  FAIL "baseline synthetic compare failed: $(cat "$TMP/base.err")"
grep -q '^COMPARE_STATUS=PASS$' "$TMP/out_base/compare_report.txt" ||
  FAIL "baseline synthetic report is not PASS"
grep -q '^COMPARE_STATUS=PASS ' "$TMP/base.out" ||
  FAIL "baseline synthetic stdout missing PASS"

MUT_COUNT=0
run_mutation() {
  local name="$1"
  local mut="$TMP/mut_$name"
  cp -a "$FIX" "$mut" || FAIL "copy fixture failed"
  # Apply mutation through an allowlisted shell function selected by name.
  case "$name" in
    missing_oracle_sem)
      sed -i '/^CP5_SEM\tprobe_api\tapi_sem/d' "$mut/oracle/probe_api.log" ;;
    sem_value_mismatch)
      sed -i 's/^CP5_SEM\tprobe_api\tapi_sem\tsame$/CP5_SEM\tprobe_api\tapi_sem\tMUTATED/' \
        "$mut/oracle/probe_api.log" ;;
    criterion_fail_default)
      sed -i '0,/^CP5_CRITERION\tprobe_api\tP1\tfixture_p1\tPASS/s/\(fixture_p1\t\)PASS/\1FAIL/' \
        "$mut/default/probe_api.log" ;;
    criterion_missing_p12)
      sed -i '/^CP5_CRITERION\tprobe_reject\tP12/d' "$mut/default/probe_reject.log" ;;
    criterion_missing_p13)
      sed -i '/^CP5_CRITERION\tprobe_rtguard\tP13/d' "$mut/default/probe_rtguard.log" ;;
    duplicate_sem)
      printf 'CP5_SEM\tprobe_api\tapi_sem\tsame\n' >> "$mut/default/probe_api.log" ;;
    unknown_extra_sem)
      printf 'CP5_SEM\tprobe_api\textra_unoracled\t1\n' >> "$mut/default/probe_api.log"
      printf 'CP5_SEM\tprobe_api\textra_unoracled\t1\n' >> "$mut/joff/probe_api.log" ;;
    malformed_line)
      printf 'CP5_SEM\tprobe_api\tbroken\n' >> "$mut/default/probe_api.log" ;;
    harness_error_line)
      printf 'CP5_HARNESS_ERROR\tprobe_api\tx\tdetail\n' >> "$mut/default/probe_api.log" ;;
    rc_nonzero)
      printf '1\n' > "$mut/default/probe_api.rc" ;;
    stderr_nonempty)
      printf 'unexpected diagnostic\n' > "$mut/default/probe_api.err" ;;
    missing_log)
      rm -f "$mut/default/probe_api.log" ;;
    lane_mismatch)
      sed -i 's/^\(CP5_INFO\tprobe_api\tlane\t\)oracle$/\1candidate_joff/' "$mut/oracle/probe_api.log" ;;
    missing_probe_done)
      sed -i '/^CP5_PROBE_DONE\tprobe_api/d' "$mut/default/probe_api.log" ;;
    *)
      FAIL "unknown mutation $name" ;;
  esac
  local out="$TMP/out_$name"
  if python3 "$DIR/compare_lanes.py" \
      --dir-default "$mut/default" --dir-joff "$mut/joff" --dir-oracle "$mut/oracle" \
      --out-dir "$out" > "$TMP/${name}.stdout" 2> "$TMP/${name}.stderr"; then
    FAIL "mutation not rejected: $name"
  fi
  grep -q '^COMPARE_STATUS=FAIL$' "$out/compare_report.txt" 2>/dev/null ||
    FAIL "mutation report missing FAIL: $name"
  grep -q '^COMPARE_FAIL ' "$TMP/${name}.stderr" ||
    FAIL "mutation stderr missing COMPARE_FAIL: $name"
  MUT_COUNT=$((MUT_COUNT + 1))
}

for name in \
  missing_oracle_sem sem_value_mismatch criterion_fail_default \
  criterion_missing_p12 criterion_missing_p13 duplicate_sem unknown_extra_sem malformed_line \
  harness_error_line rc_nonzero stderr_nonempty missing_log lane_mismatch \
  missing_probe_done; do
  run_mutation "$name"
done

# Fail-closed manifest/driver self-tests using existing verifier manifests.
# Tampered expected SHA must fail even though the files themselves are clean.
if bash "$DIR/manifest_check.sh" baseline --root "$REPO" \
      --manifest "$DIR/baseline_manifest.sha256" \
      --expected-sha256 "0000000000000000000000000000000000000000000000000000000000000000" \
      > "$TMP/manifest_bad.out" 2> "$TMP/manifest_bad.err"; then
  FAIL "manifest_check accepted wrong expected sha"
fi
grep -q 'manifest hash mismatch' "$TMP/manifest_bad.err" ||
  FAIL "manifest_check wrong-sha diagnostic missing"

# Strict candidate mode must reject a PENDING_FREEZE manifest without an
# explicit pin (and even with one, PENDING_FREEZE is not frozen). Build a
# synthetic pending manifest so this check is independent of whether the live
# verifier manifest has already been frozen to an exact candidate SHA.
bash "$DIR/freeze_manifest.sh" candidate-pending \
  a7dbb4cae7afc914797cf0b51b96f325f33d1493 "$TMP/candidate_pending.sha256" \
  > "$TMP/pending_gen.out" 2> "$TMP/pending_gen.err" ||
  FAIL "pending manifest generation failed: $(cat "$TMP/pending_gen.err")"
if CP5_CANDIDATE_MANIFEST_SHA256=0000000000000000000000000000000000000000000000000000000000000000 \
    bash "$DIR/manifest_check.sh" candidate --root "$REPO" \
      --manifest "$TMP/candidate_pending.sha256" > "$TMP/cand_pending.out" 2> "$TMP/cand_pending.err"; then
  FAIL "manifest_check accepted pending candidate manifest in strict mode"
fi
grep -q 'PENDING_FREEZE' "$TMP/cand_pending.err" ||
  grep -q 'not FROZEN' "$TMP/cand_pending.err" ||
  FAIL "manifest_check pending diagnostic missing"

# Driver candidate lane must fail closed on a pending manifest even without
# CP5_CANDIDATE_* identity pins.
if CP5_LANE=candidate CP5_ROOT="$REPO" CP5_MANIFEST="$TMP/candidate_pending.sha256" \
    bash "$DIR/driver.sh" --manifest-only > "$TMP/driver_pending.out" 2> "$TMP/driver_pending.err"; then
  FAIL "driver candidate manifest-only accepted pending candidate"
fi
grep -q 'FAIL cp5_verifier' "$TMP/driver_pending.err" ||
  FAIL "driver pending failure diagnostic missing"

# Driver baseline manifest-only must pass with the pinned baseline manifest.
if ! CP5_LANE=baseline CP5_ROOT="$REPO" \
    bash "$DIR/driver.sh" --manifest-only > "$TMP/driver_base.out" 2> "$TMP/driver_base.err"; then
  FAIL "driver baseline manifest-only failed: $(cat "$TMP/driver_base.err")"
fi
grep -q '^DRIVER_MANIFEST_OK lane=baseline' "$TMP/driver_base.out" ||
  FAIL "driver baseline manifest-only output missing OK"

MANIFEST_TESTS=3
echo "MUTATION_SELFTEST_OK mutations=$MUT_COUNT manifest_driver_tests=$MANIFEST_TESTS"
exit 0
