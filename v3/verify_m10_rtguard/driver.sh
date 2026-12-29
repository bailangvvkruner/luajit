#!/usr/bin/env bash
# Fail-closed CP5 #2 (M10) verifier driver.
# Modes: --all | --manifest-only | --required-only | --checkhook-source-only |
#        --boundary-only | --status-only
# Optional env:
#   CP5_ROOT (default: verifier worktree)
#   CP5_MANIFEST, CP5_CANDIDATE_MANIFEST_SHA256
#   CP5_CANDIDATE_COMMIT, CP5_CANDIDATE_TREE, CP5_CANDIDATE_RELVER
#   CP5_REQUIRE_CHECKHOOK=1 (fail if CHECKHOOK marker absent)
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_TOP="$(cd "$HERE/../.." && pwd)"
LANE="${CP5_LANE:-candidate}"
MODE=""
ROOT="${CP5_ROOT:-$REPO_TOP}"

fail() { echo "FAIL cp5_verifier $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
usage: CP5_LANE=baseline|oracle|candidate v3/verify_m10_rtguard/driver.sh <mode>
modes:
  --all                  manifest + required files + boundary/static audits
  --manifest-only        fail-closed manifest validation only
  --required-only        verifier-owned required file/executable checks
  --checkhook-source-only inspect source for optional CHECKHOOK marker
  --boundary-only        candidate exact-SHA §2.1 boundary audit (requires --manifest-only-capable candidate)
  --status-only          inspect manifest status without claiming frozen/PASS
env:
  CP5_ROOT, CP5_MANIFEST, CP5_CANDIDATE_MANIFEST_SHA256,
  CP5_CANDIDATE_COMMIT, CP5_CANDIDATE_TREE, CP5_CANDIDATE_RELVER,
  CP5_REQUIRE_CHECKHOOK
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --all) [ -z "$MODE" ] || fail "multiple modes"; MODE="all"; shift ;;
    --manifest-only) [ -z "$MODE" ] || fail "multiple modes"; MODE="manifest-only"; shift ;;
    --required-only) [ -z "$MODE" ] || fail "multiple modes"; MODE="required-only"; shift ;;
    --checkhook-source-only) [ -z "$MODE" ] || fail "multiple modes"; MODE="checkhook-source-only"; shift ;;
    --boundary-only) [ -z "$MODE" ] || fail "multiple modes"; MODE="boundary-only"; shift ;;
    --status-only) [ -z "$MODE" ] || fail "multiple modes"; MODE="status-only"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown argument: $1" ;;
  esac
done
[ -n "$MODE" ] || { usage >&2; fail "missing mode"; }
case "$LANE" in baseline|oracle|candidate) ;; *) fail "invalid CP5_LANE: $LANE" ;; esac
[ -d "$ROOT" ] || fail "root does not exist: $ROOT"

manifest_path() {
  if [ -n "${CP5_MANIFEST:-}" ]; then
    echo "$CP5_MANIFEST"
  elif [ "$LANE" = "baseline" ]; then
    echo "$HERE/baseline_manifest.sha256"
  elif [ "$LANE" = "oracle" ]; then
    echo "$HERE/oracle_manifest.sha256"
  else
    echo "$HERE/candidate_manifest.sha256"
  fi
}

check_manifest() {
  local mf expected=""
  mf="$(manifest_path)"
  case "$mf" in /*) ;; *) mf="$(pwd)/$mf" ;; esac
  if [ "$LANE" = "baseline" ]; then
    [ -z "${CP5_MANIFEST:-}" ] || fail "baseline manifest override is not accepted"
    bash "$HERE/manifest_check.sh" baseline --root "$ROOT"
    return $?
  elif [ "$LANE" = "oracle" ]; then
    [ -z "${CP5_MANIFEST:-}" ] || fail "oracle manifest override is not accepted"
    bash "$HERE/manifest_check.sh" oracle --root "$ROOT"
    return $?
  fi
  # candidate lane: report pending explicitly; never treat pending as ready.
  if [ -z "${CP5_CANDIDATE_COMMIT:-}" ] || [ -z "${CP5_CANDIDATE_TREE:-}" ] || [ -z "${CP5_CANDIDATE_RELVER:-}" ]; then
    # First verify syntax so malformed/missing manifest cannot hide behind the pending message.
    bash "$HERE/manifest_check.sh" candidate --root "$ROOT" --manifest "$mf" --allow-pending >/tmp/lj3_cp5_driver_pending.out 2>/tmp/lj3_cp5_driver_pending.err
    prc=$?
    if [ "$prc" -ne 0 ]; then
      cat /tmp/lj3_cp5_driver_pending.err >&2
      rm -f /tmp/lj3_cp5_driver_pending.out /tmp/lj3_cp5_driver_pending.err
      fail "candidate manifest syntax/parse precheck failed (exit $prc)"
    fi
    if grep -q '^MANIFEST_STATUS=PENDING_FREEZE' /tmp/lj3_cp5_driver_pending.out; then
      cat /tmp/lj3_cp5_driver_pending.out
      rm -f /tmp/lj3_cp5_driver_pending.out /tmp/lj3_cp5_driver_pending.err
      fail "candidate manifest is PENDING_FREEZE; an exact frozen candidate commit/manifest/relver is required"
    fi
    rm -f /tmp/lj3_cp5_driver_pending.out /tmp/lj3_cp5_driver_pending.err
    fail "explicit CP5_CANDIDATE_COMMIT, CP5_CANDIDATE_TREE and CP5_CANDIDATE_RELVER are required"
  fi
  [[ "$CP5_CANDIDATE_COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "malformed CP5_CANDIDATE_COMMIT"
  [[ "$CP5_CANDIDATE_TREE" =~ ^[0-9a-f]{40}$ ]] || fail "malformed CP5_CANDIDATE_TREE"
  [[ "$CP5_CANDIDATE_RELVER" =~ ^[0-9]+$ ]] || fail "malformed CP5_CANDIDATE_RELVER"
  expected="${CP5_CANDIDATE_MANIFEST_SHA256:-}"
  [ -n "$expected" ] || fail "explicit CP5_CANDIDATE_MANIFEST_SHA256 is required for candidate verification"
  export CP5_CANDIDATE_COMMIT CP5_CANDIDATE_TREE CP5_CANDIDATE_RELVER
  bash "$HERE/manifest_check.sh" candidate --root "$ROOT" --manifest "$mf" --expected-sha256 "$expected"
}

check_required() {
  local files=(
    candidate_manifest.sha256 baseline_manifest.sha256 oracle_manifest.sha256
    freeze_manifest.sh manifest_check.sh driver.sh
    probe_lib.lua probe_api.lua probe_resume.lua probe_gc.lua probe_hooks.lua probe_serial.lua probe_reject.lua probe_rtguard.lua
    compare_lanes.py mutation_selftest.sh
    remote_build.sh remote_probe.sh remote_cleanup.sh
    allowed_paths.txt
  )
  local missing=0 f
  for f in "${files[@]}"; do
    if [ ! -s "$HERE/$f" ]; then
      echo "FAIL cp5_verifier missing required verifier file: v3/verify_m10_rtguard/$f" >&2
      missing=$((missing + 1))
    fi
  done
  [ "$missing" -eq 0 ] || fail "required verifier files missing=$missing"
  for f in freeze_manifest.sh manifest_check.sh driver.sh mutation_selftest.sh remote_build.sh remote_probe.sh remote_cleanup.sh; do
    [ -x "$HERE/$f" ] || fail "required verifier script not executable: v3/verify_m10_rtguard/$f"
  done
  echo "DRIVER_REQUIRED_OK count=${#files[@]}"
}

check_checkhook_source() {
  local hits
  hits="$(grep -RIn --binary-files=without-match -E 'CHECKHOOK|luaJIT_checkhook|LJ_CHECKHOOK' "$ROOT/src" 2>/dev/null | head -20 || true)"
  if [ -n "$hits" ]; then
    echo "$hits"
    echo "CHECKHOOK_SOURCE=PRESENT"
  else
    echo "CHECKHOOK_SOURCE=ABSENT"
    if [ "${CP5_REQUIRE_CHECKHOOK:-0}" = "1" ]; then
      fail "CP5_REQUIRE_CHECKHOOK=1 but no CHECKHOOK marker found in src"
    fi
  fi
}

parse_manifest_entries() {
  local mf="$1"
  awk '
    /^#/ { next }
    /^<PENDING_FREEZE>/ { print "PENDING\t" $2; next }
    length($1) == 64 && $1 ~ /^[0-9a-f]+$/ { print $1 "\t" $2; next }
  ' "$mf"
}

parse_allowed_extra() {
  local mf="$1"
  awk -F= '/^# ALLOWED_EXTRA=/ { print $2 }' "$mf" | tr ',' '\n' | sed '/^$/d'
}

audit_boundary_manifest() {
  local base_mf="$HERE/baseline_manifest.sha256"
  local cand_mf mf
  cand_mf="$(manifest_path)"
  case "$cand_mf" in /*) ;; *) cand_mf="$(pwd)/$cand_mf" ;; esac
  local tmpb tmpc tmpchg tmpextra
  tmpb="$(mktemp /tmp/lj3_cp5_boundary_base.XXXXXX)" || fail "mktemp failed"
  tmpc="$(mktemp /tmp/lj3_cp5_boundary_cand.XXXXXX)" || fail "mktemp failed"
  tmpchg="$(mktemp /tmp/lj3_cp5_boundary_chg.XXXXXX)" || fail "mktemp failed"
  tmpextra="$(mktemp /tmp/lj3_cp5_boundary_extra.XXXXXX)" || fail "mktemp failed"
  trap 'rm -f "$tmpb" "$tmpc" "$tmpchg" "$tmpextra"' RETURN
  parse_manifest_entries "$base_mf" | sort -k2 > "$tmpb"
  parse_manifest_entries "$cand_mf" | sort -k2 > "$tmpc"
  local pending_count
  pending_count="$(grep -c '^PENDING' "$tmpc" || true)"
  if [ "$pending_count" -gt 0 ]; then
    # Pending candidate manifest cannot be boundary-audited fail-closed.
    fail "candidate manifest is PENDING_FREEZE; boundary audit requires frozen manifest"
  fi
  local bp cp path deleted=0
  while IFS=$'\t' read -r bp path; do
    if ! grep -q $'\t'"${path}"$'\n' "$tmpc"; then
      echo "FAIL cp5_verifier candidate deleted baseline path: $path" >&2
      deleted=$((deleted + 1))
    fi
  done < "$tmpb"
  [ "$deleted" -eq 0 ] || fail "candidate deleted baseline paths=$deleted"

  join -t $'\t' -1 2 -2 2 "$tmpb" "$tmpc" | awk -F'\t' '$2 != $3 { print $1 }' > "$tmpchg" || fail "join boundary changed failed"
  join -t $'\t' -1 2 -2 2 -v 2 "$tmpb" "$tmpc" | cut -f1 > "$tmpextra" || fail "join boundary extra failed"

  parse_allowed_extra "$cand_mf" > "$tmpchg.allowed_extra" 2>/dev/null || true
  local bad=0 p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if ! grep -Fxq "$p" "$HERE/allowed_paths.txt" 2>/dev/null &&
       ! grep -Fxq "$p" "$tmpchg.allowed_extra"; then
      # live under §2.1: other existing src/lj_xi* only if explicitly listed in
      # verifier-frozen manifest ALLOWED_EXTRA; tests/docs/bench are W2-owned.
      case "$p" in
        test/v3/xi_ssa_m10*|v3/docs/XI_SSA_M10.md|v3/bench/xi_callframe*) ;;
        *) echo "FAIL cp5_verifier changed path outside §2.1 boundary: $p" >&2; bad=$((bad + 1)) ;;
      esac
    fi
  done < "$tmpchg"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if grep -Fxq "$p" "$HERE/allowed_paths.txt" 2>/dev/null; then
      :
    elif grep -Fxq "$p" "$tmpchg.allowed_extra"; then
      :
    else
      case "$p" in
        test/v3/xi_ssa_m10*|v3/docs/XI_SSA_M10.md|v3/bench/xi_callframe*) ;;
        *) echo "FAIL cp5_verifier added path outside §2.1 boundary: $p" >&2; bad=$((bad + 1)) ;;
      esac
    fi
  done < "$tmpextra"

  # Verifier-owned paths must never be modified/added by candidate commits.
  case "$cand_mf" in
    */v3/verify_m10_rtguard/*) ;;
  esac
  if [ -d "$ROOT/.git" ] || [ -f "$ROOT/.git" ]; then
    local bc cc
    bc="$(awk -F= '/^# BASE_COMMIT=/{print $2}' "$cand_mf" | head -1)"
    cc="$(awk -F= '/^# COMMIT=/{print $2}' "$cand_mf" | head -1)"
    if [ -n "$bc" ] && [ -n "$cc" ] && git -C "$ROOT" cat-file -e "$cc^{commit}" 2>/dev/null && git -C "$ROOT" cat-file -e "$bc^{commit}" 2>/dev/null; then
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        case "$p" in
          v3/verify_m10/*|v3/verify_m10_rtguard/*|v3/docs/XI_SSA_M10_PROOF.md|v3/docs/XI_SSA_M10_RTGUARD_PROOF.md|v3/verify_cp3/*|v3/verify_postm9_fix/*|v3/verify_m9/*|v3/verify_c2/*|v3/verify_cp3|v3/verify_postm9_fix|v3/verify_m9|v3/verify_c2)
            echo "FAIL cp5_verifier candidate touched verifier-owned path: $p" >&2; bad=$((bad + 1)) ;;
          v3/scripts/doc_check.sh|v3/verify_c2/frozen_tree.sha256)
            echo "FAIL cp5_verifier candidate touched protected verifier path: $p" >&2; bad=$((bad + 1)) ;;
        esac
      done < <(git -C "$ROOT" diff --name-only "$bc" "$cc" -- 2>/dev/null || true)
    else
      echo "FAIL cp5_verifier cannot verify git commit objects for boundary audit" >&2
      bad=$((bad + 1))
    fi
  else
    echo "FAIL cp5_verifier boundary audit requires candidate git worktree with base/candidate objects" >&2
    bad=$((bad + 1))
  fi
  rm -f "$tmpchg.allowed_extra"
  [ "$bad" -eq 0 ] || fail "boundary audit failures=$bad"
  echo "DRIVER_BOUNDARY_OK changed=$(wc -l < "$tmpchg" | tr -d ' ') added=$(wc -l < "$tmpextra" | tr -d ' ')"
}

status_only() {
  local mf
  mf="$(manifest_path)"
  case "$mf" in /*) ;; *) mf="$(pwd)/$mf" ;; esac
  [ -s "$mf" ] || fail "missing/empty manifest: $mf"
  local st kind commit tree relver
  st="$(awk -F= '/^# STATUS=/{print $2}' "$mf" | head -1)"
  kind="$(awk -F= '/^# KIND=/{print $2}' "$mf" | head -1)"
  commit="$(awk -F= '/^# COMMIT=/{print $2}' "$mf" | head -1)"
  tree="$(awk -F= '/^# TREE=/{print $2}' "$mf" | head -1)"
  relver="$(awk -F= '/^# RELVER=/{print $2}' "$mf" | head -1)"
  echo "DRIVER_STATUS lane=$LANE kind=$kind status=$st commit=$commit tree=$tree relver=$relver manifest=$mf sha256=$(sha256sum "$mf" | awk '{print $1}')"
  [ "$st" = "FROZEN" ] || fail "manifest status is $st (not FROZEN)"
}

case "$MODE" in
  manifest-only)
    check_manifest || exit $?
    echo "DRIVER_MANIFEST_OK lane=$LANE root=$ROOT manifest=$(manifest_path)"
    ;;
  required-only)
    check_required
    ;;
  checkhook-source-only)
    check_checkhook_source
    ;;
  boundary-only)
    [ "$LANE" = "candidate" ] || fail "boundary-only applies to candidate lane"
    check_manifest || exit $?
    audit_boundary_manifest
    echo "DRIVER_BOUNDARY_MANIFEST_OK"
    ;;
  status-only)
    status_only
    ;;
  all)
    check_manifest || exit $?
    check_required
    check_checkhook_source
    if [ "$LANE" = "candidate" ]; then
      audit_boundary_manifest
    fi
    echo "DRIVER_ALL_OK lane=$LANE root=$ROOT"
    ;;
esac
