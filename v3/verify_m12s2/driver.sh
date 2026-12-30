#!/usr/bin/env bash
# Fail-closed M12-S2 verifier driver.
# Modes: --all | --manifest-only | --required-only | --checkhook-source-only |
#        --boundary-only | --status-only
# Optional env:
#   M12S2_ROOT (default: verifier worktree)
#   M12S2_MANIFEST, M12S2_CANDIDATE_MANIFEST_SHA256
#   M12S2_CANDIDATE_COMMIT, M12S2_CANDIDATE_TREE, M12S2_CANDIDATE_RELVER
#   M12S2_REQUIRE_CHECKHOOK=1 (fail if CHECKHOOK marker absent)
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_TOP="$(cd "$HERE/../.." && pwd)"
LANE="${M12S2_LANE:-candidate}"
MODE=""
ROOT="${M12S2_ROOT:-$REPO_TOP}"

BASE_COMMIT_PIN="488d3d75ad4269b62a004eb94e375c24d9a49725"
BASE_TREE_PIN="3eedf901c9aee80657584bf18eb82dfa314449c6"
BASE_RELVER_PIN="1798603470"

fail() { echo "FAIL m12s2_verifier $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
usage: M12S2_LANE=baseline|oracle|candidate v3/verify_m12s2/driver.sh <mode>
modes:
  --all                  manifest + required files + boundary/static audits
  --manifest-only        fail-closed manifest validation only
  --required-only        verifier-owned required file/executable checks
  --checkhook-source-only inspect source for optional CHECKHOOK marker
  --boundary-only        candidate exact-SHA boundary audit
  --status-only          inspect manifest status without claiming frozen/PASS
env:
  M12S2_ROOT, M12S2_MANIFEST, M12S2_CANDIDATE_MANIFEST_SHA256,
  M12S2_CANDIDATE_COMMIT, M12S2_CANDIDATE_TREE, M12S2_CANDIDATE_RELVER,
  M12S2_REQUIRE_CHECKHOOK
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
case "$LANE" in baseline|oracle|candidate) ;; *) fail "invalid M12S2_LANE: $LANE" ;; esac
[ -d "$ROOT" ] || fail "root does not exist: $ROOT"

manifest_path() {
  if [ -n "${M12S2_MANIFEST:-}" ]; then
    echo "$M12S2_MANIFEST"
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
    [ -z "${M12S2_MANIFEST:-}" ] || fail "baseline manifest override is not accepted"
    bash "$HERE/manifest_check.sh" baseline --root "$ROOT"
    return $?
  elif [ "$LANE" = "oracle" ]; then
    [ -z "${M12S2_MANIFEST:-}" ] || fail "oracle manifest override is not accepted"
    bash "$HERE/manifest_check.sh" oracle --root "$ROOT"
    return $?
  fi
  if [ -z "${M12S2_CANDIDATE_COMMIT:-}" ] || [ -z "${M12S2_CANDIDATE_TREE:-}" ] || [ -z "${M12S2_CANDIDATE_RELVER:-}" ]; then
    if [ -e "$mf" ]; then
      bash "$HERE/manifest_check.sh" candidate --root "$ROOT" --manifest "$mf" --allow-pending \
        >/tmp/lj3_m12s2_driver_pending.out 2>/tmp/lj3_m12s2_driver_pending.err
      prc=$?
      if [ "$prc" -ne 0 ]; then
        cat /tmp/lj3_m12s2_driver_pending.err >&2
        rm -f /tmp/lj3_m12s2_driver_pending.out /tmp/lj3_m12s2_driver_pending.err
        fail "candidate manifest syntax/parse precheck failed (exit $prc)"
      fi
      if grep -q '^MANIFEST_STATUS=PENDING_FREEZE' /tmp/lj3_m12s2_driver_pending.out; then
        cat /tmp/lj3_m12s2_driver_pending.out
        rm -f /tmp/lj3_m12s2_driver_pending.out /tmp/lj3_m12s2_driver_pending.err
        fail "candidate manifest is PENDING_FREEZE; exact frozen candidate commit/manifest/relver required"
      fi
      rm -f /tmp/lj3_m12s2_driver_pending.out /tmp/lj3_m12s2_driver_pending.err
    else
      fail "candidate manifest missing: $mf (freeze only after committed clean candidate)"
    fi
    fail "explicit M12S2_CANDIDATE_COMMIT, M12S2_CANDIDATE_TREE and M12S2_CANDIDATE_RELVER are required"
  fi
  [[ "$M12S2_CANDIDATE_COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "malformed M12S2_CANDIDATE_COMMIT"
  [[ "$M12S2_CANDIDATE_TREE" =~ ^[0-9a-f]{40}$ ]] || fail "malformed M12S2_CANDIDATE_TREE"
  [[ "$M12S2_CANDIDATE_RELVER" =~ ^[0-9]+$ ]] || fail "malformed M12S2_CANDIDATE_RELVER"
  expected="${M12S2_CANDIDATE_MANIFEST_SHA256:-}"
  [ -n "$expected" ] || fail "explicit M12S2_CANDIDATE_MANIFEST_SHA256 is required for candidate verification"
  export M12S2_CANDIDATE_COMMIT M12S2_CANDIDATE_TREE M12S2_CANDIDATE_RELVER
  bash "$HERE/manifest_check.sh" candidate --root "$ROOT" --manifest "$mf" --expected-sha256 "$expected"
}

check_required() {
  local files=(
    baseline_manifest.sha256 oracle_manifest.sha256
    freeze_manifest.sh manifest_check.sh driver.sh
    probe_lib.lua probe_api.lua probe_len.lua probe_cat.lua probe_guard.lua \
    probe_gc.lua probe_delegate.lua probe_serial.lua probe_modes.lua \
    probe_legacy.lua probe_random.lua verifier_diff.lua
    compare_lanes.py mutation_selftest.sh
    remote_build.sh remote_probe.sh remote_legacy.sh remote_cleanup.sh
    remote_checkhook.sh remote_asan.sh remote_cfg.sh cfg_smoke.lua allowed_paths.txt
  )
  local missing=0 f
  for f in "${files[@]}"; do
    if [ ! -s "$HERE/$f" ]; then
      echo "FAIL m12s2_verifier missing required verifier file: v3/verify_m12s2/$f" >&2
      missing=$((missing + 1))
    fi
  done
  [ "$missing" -eq 0 ] || fail "required verifier files missing=$missing"
  for f in freeze_manifest.sh manifest_check.sh driver.sh mutation_selftest.sh remote_build.sh remote_probe.sh remote_legacy.sh remote_cleanup.sh remote_checkhook.sh remote_asan.sh remote_cfg.sh; do
    [ -x "$HERE/$f" ] || fail "required verifier script not executable: v3/verify_m12s2/$f"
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
    if [ "${M12S2_REQUIRE_CHECKHOOK:-0}" = "1" ]; then
      fail "M12S2_REQUIRE_CHECKHOOK=1 but no CHECKHOOK marker found in src"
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

audit_boundary_manifest() {
  local base_mf="$HERE/baseline_manifest.sha256"
  local cand_mf mf
  cand_mf="$(manifest_path)"
  case "$cand_mf" in /*) ;; *) cand_mf="$(pwd)/$cand_mf" ;; esac
  local tmpb tmpc tmpchg tmpextra
  tmpb="$(mktemp /tmp/lj3_m12s2_boundary_base.XXXXXX)" || fail "mktemp failed"
  tmpc="$(mktemp /tmp/lj3_m12s2_boundary_cand.XXXXXX)" || fail "mktemp failed"
  tmpchg="$(mktemp /tmp/lj3_m12s2_boundary_chg.XXXXXX)" || fail "mktemp failed"
  tmpextra="$(mktemp /tmp/lj3_m12s2_boundary_extra.XXXXXX)" || fail "mktemp failed"
  trap 'rm -f "$tmpb" "$tmpc" "$tmpchg" "$tmpextra"' RETURN
  parse_manifest_entries "$base_mf" | sort -k2 > "$tmpb"
  parse_manifest_entries "$cand_mf" | sort -k2 > "$tmpc"
  local pending_count
  pending_count="$(grep -c '^PENDING' "$tmpc" || true)"
  [ "$pending_count" -eq 0 ] || fail "candidate manifest is PENDING_FREEZE; boundary audit requires frozen manifest"
  local bp cp path deleted=0
  while IFS=$'\t' read -r bp path; do
    if ! grep -q $'\t'"${path}"$'\n' "$tmpc"; then
      echo "FAIL m12s2_verifier candidate deleted baseline path: $path" >&2
      deleted=$((deleted + 1))
    fi
  done < "$tmpb"
  [ "$deleted" -eq 0 ] || fail "candidate deleted baseline paths=$deleted"

  join -t $'\t' -1 2 -2 2 "$tmpb" "$tmpc" | awk -F'\t' '$2 != $3 { print $1 }' > "$tmpchg" || fail "join boundary changed failed"
  join -t $'\t' -1 2 -2 2 -v 2 "$tmpb" "$tmpc" | cut -f1 > "$tmpextra" || fail "join boundary extra failed"

  local bad=0 p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if grep -Fxq "$p" "$HERE/allowed_paths.txt" 2>/dev/null; then continue; fi
    echo "FAIL m12s2_verifier changed path outside M12-S2 boundary: $p" >&2
    bad=$((bad + 1))
  done < "$tmpchg"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if grep -Fxq "$p" "$HERE/allowed_paths.txt" 2>/dev/null; then continue; fi
    echo "FAIL m12s2_verifier added path outside M12-S2 boundary: $p" >&2
    bad=$((bad + 1))
  done < "$tmpextra"

  # Explicit forbidden-path guard: even if the allowlist were edited later,
  # candidate commits must never touch these verifier/legacy surfaces.
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in
      v3/verify_m10/*|v3/verify_m10_rtguard/*|v3/verify_c2/*|v3/verify_postm9_fix/*| \
      v3/verify_m11/*|v3/verify_m11s2/*|v3/verify_m12s1/*|v3/verify_m12s2/*| \
      v3/docs/XI_SSA_M11_PROOF.md|v3/docs/XI_SSA_M11S2_PROOF.md|v3/docs/XI_SSA_M12S1_PROOF.md|v3/docs/XI_SSA_M12S2_PROOF.md| \
      test/v3/xi_ssa_m11_diff.lua|test/v3/xi_ssa_m11s2_diff.lua|test/v3/xi_ssa_m12s1_diff.lua|test/v3/xi_ssa_m12s2_diff.lua| \
      v3/scripts/doc_check.sh|v3/metadata/x64_contract.tsv| \
      src/lj_xi_jit.c|src/lj_record.c|src/lj_record.h|src/lj_snap.c|src/lj_snap.h| \
      src/lj_opt_*.c|src/lj_asm*.c|src/lj_gc.c|src/lj_err.c|src/lj_obj.h| \
      src/lj_meta.c|src/lj_parse.c|src/lj_tab.c|src/lib_table.c|src/lj_api.c| \
      src/lj_dispatch.c|src/lj_bc*.c|src/lj_bc*.h|src/vm_x64.dasc)
        echo "FAIL m12s2_verifier candidate touched protected path: $p" >&2
        bad=$((bad + 1)) ;;
    esac
  done < <(cat "$tmpchg" "$tmpextra")

  # Commit-level audit when git objects are available; remote snapshots use
  # host preflight and manifest-only boundary proof.
  if [ -d "$ROOT/.git" ] || [ -f "$ROOT/.git" ]; then
    local bc cc
    bc="$(awk -F= '/^# BASE_COMMIT=/{print $2}' "$cand_mf" | head -1)"
    cc="$(awk -F= '/^# COMMIT=/{print $2}' "$cand_mf" | head -1)"
    [ "$bc" = "$BASE_COMMIT_PIN" ] || { echo "FAIL m12s2_verifier base commit not pinned in manifest" >&2; bad=$((bad + 1)); }
    if [ -n "$bc" ] && [ -n "$cc" ] && git -C "$ROOT" cat-file -e "$cc^{commit}" 2>/dev/null && git -C "$ROOT" cat-file -e "$bc^{commit}" 2>/dev/null; then
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        if ! grep -Fxq "$p" "$HERE/allowed_paths.txt" 2>/dev/null; then
          echo "FAIL m12s2_verifier git diff path outside allowed_paths: $p" >&2
          bad=$((bad + 1))
        fi
      done < <(git -C "$ROOT" diff --name-only "$bc" "$cc" -- 2>/dev/null || true)
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        case "$p" in
          v3/verify_m11/*|v3/verify_m11s2/*|v3/verify_m12s1/*|v3/verify_m12s2/*| \
          v3/docs/XI_SSA_M11_PROOF.md|v3/docs/XI_SSA_M11S2_PROOF.md|v3/docs/XI_SSA_M12S1_PROOF.md|v3/docs/XI_SSA_M12S2_PROOF.md| \
          test/v3/xi_ssa_m11_diff.lua|test/v3/xi_ssa_m11s2_diff.lua|test/v3/xi_ssa_m12s1_diff.lua|test/v3/xi_ssa_m12s2_diff.lua| \
          v3/verify_m10/*|v3/verify_m10_rtguard/*|v3/verify_c2/*|v3/verify_postm9_fix/*| \
          v3/scripts/doc_check.sh|v3/metadata/x64_contract.tsv|src/vm_x64.dasc|src/lj_xi_jit.c)
            echo "FAIL m12s2_verifier candidate touched verifier-owned/historical path: $p" >&2
            bad=$((bad + 1)) ;;
        esac
      done < <(git -C "$ROOT" diff --name-only "$bc" "$cc" -- 2>/dev/null || true)
    else
      echo "FAIL m12s2_verifier cannot verify git commit objects for boundary audit" >&2
      bad=$((bad + 1))
    fi
  fi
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
    echo "DRIVER_MANIFEST_OK lane=$LANE root=$ROOT manifest=$(manifest_path)" ;;
  required-only)
    check_required ;;
  checkhook-source-only)
    check_checkhook_source ;;
  boundary-only)
    [ "$LANE" = "candidate" ] || fail "boundary-only applies to candidate lane"
    check_manifest || exit $?
    audit_boundary_manifest
    echo "DRIVER_BOUNDARY_MANIFEST_OK" ;;
  status-only)
    status_only ;;
  all)
    check_manifest || exit $?
    check_required
    check_checkhook_source
    if [ "$LANE" = "candidate" ]; then
      audit_boundary_manifest
    fi
    echo "DRIVER_ALL_OK lane=$LANE root=$ROOT" ;;
esac
