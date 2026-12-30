#!/usr/bin/env bash
# Verifier-owned M12-S2 scoped configuration lane (Lua52-compat, non-DUALNUM).
# Builds isolated static copies with targeted XCFLAGS. Each lane compares the
# candidate M12-S2 entry against same-build bytecode oracle via cfg_smoke.lua.
# Scoped targeted coverage only: not default/full legacy parity.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
JOBS="${M12S2_CFG_JOBS:-4}"
OUT_DIR="$ROOT/v3/verify_m12s2/logs_cfg"
mkdir -p "$OUT_DIR" || { echo "FAIL m12s2_cfg cannot create $OUT_DIR" >&2; exit 2; }
rm -f "$OUT_DIR"/* 2>/dev/null || true

fail2() { echo "FAIL m12s2_cfg $*" >&2; exit 2; }
fail1() { echo "FAIL m12s2_cfg $*" >&2; exit 1; }

CCOMMIT="${M12S2_CANDIDATE_COMMIT:-}"
CTREE="${M12S2_CANDIDATE_TREE:-}"
CANDIDATE_RELVER="${M12S2_CANDIDATE_RELVER:-}"
CANDIDATE_MANIFEST_SHA256="${M12S2_CANDIDATE_MANIFEST_SHA256:-}"
CANDIDATE_LUA_SHA256="${M12S2_CANDIDATE_LUA_SHA256:-}"
[ -n "$CCOMMIT" ] && [ -n "$CTREE" ] && [ -n "$CANDIDATE_RELVER" ] &&
  [ -n "$CANDIDATE_MANIFEST_SHA256" ] && [ -n "$CANDIDATE_LUA_SHA256" ] ||
  fail2 "explicit candidate commit/tree/relver/manifest_sha/lua_sha are required"
export M12S2_CANDIDATE_COMMIT="$CCOMMIT" M12S2_CANDIDATE_TREE="$CTREE" \
       M12S2_CANDIDATE_RELVER="$CANDIDATE_RELVER" \
       M12S2_CANDIDATE_MANIFEST_SHA256="$CANDIDATE_MANIFEST_SHA256"
MANIFEST="${M12S2_CANDIDATE_MANIFEST:-v3/verify_m12s2/candidate_manifest.sha256}"

check_candidate_manifest() {
  local phase="$1" rc=0
  local mf="$MANIFEST"
  case "$mf" in /*) ;; *) mf="$ROOT/$mf" ;; esac
  timeout 120 bash v3/verify_m12s2/manifest_check.sh candidate --root "$ROOT" \
    --manifest "$mf" --expected-sha256 "$CANDIDATE_MANIFEST_SHA256" \
    >"$OUT_DIR/check_candidate_${phase}.out" 2>"$OUT_DIR/check_candidate_${phase}.err" || rc=$?
  echo "MANIFEST_CANDIDATE_${phase}_RC=$rc"
  cat "$OUT_DIR/check_candidate_${phase}.out"
  [ -s "$OUT_DIR/check_candidate_${phase}.err" ] && cat "$OUT_DIR/check_candidate_${phase}.err" >&2
  return "$rc"
}

check_candidate_manifest pre || fail2 "candidate manifest check failed before cfg lane"
DEFAULT_BIN="$ROOT/src/luajit"
[ -x "$DEFAULT_BIN" ] || fail2 "default candidate binary missing: $DEFAULT_BIN"
[ "$(sha256sum "$DEFAULT_BIN" | awk '{print $1}')" = "$CANDIDATE_LUA_SHA256" ] ||
  fail2 "default candidate binary sha mismatch"
[ -f "$ROOT/v3/verify_m12s2/cfg_smoke.lua" ] || fail2 "cfg_smoke.lua missing"

cfg_fail=0
for spec in "lua52:-DLUAJIT_ENABLE_LUA52COMPAT" "nummode1:-DLUAJIT_NUMMODE=1"; do
  name="${spec%%:*}"
  flags="${spec#*:}"
  BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3_m12s2_cfg_${name}.XXXXXX")" || fail2 "mktemp failed"
  echo "CFG_BUILD_DIR_${name}=$BUILD_DIR"
  for item in Makefile src dynasm v3 test; do
    [ -e "$ROOT/$item" ] || { rm -rf "$BUILD_DIR"; fail1 "missing $ROOT/$item"; }
    cp -R "$ROOT/$item" "$BUILD_DIR/" || { rm -rf "$BUILD_DIR"; fail1 "copy $item failed"; }
  done
  rm -rf "$BUILD_DIR/v3/verify_m12s2/logs" "$BUILD_DIR/v3/verify_m12s2/logs_legacy" \
         "$BUILD_DIR/v3/verify_m12s2/logs_checkhook" "$BUILD_DIR/v3/verify_m12s2/logs_asan" \
         "$BUILD_DIR/v3/verify_m12s2/logs_cfg" "$BUILD_DIR/v3/verify_m12s2/oracle_src" 2>/dev/null || true
  printf '%s\n' "$CANDIDATE_RELVER" > "$BUILD_DIR/.relver" || { rm -rf "$BUILD_DIR"; fail1 "write .relver failed"; }
  (cd "$BUILD_DIR" && make -C src clean >/dev/null 2>&1) || true
  BLOG="$BUILD_DIR/build_${name}.log"
  timeout 1200 make -C "$BUILD_DIR" -j"$JOBS" BUILDMODE=static \
    XCFLAGS="$flags" >"$BLOG" 2>&1
  b_rc=$?
  b_warn=$(grep -Eic 'warning:' "$BLOG" || true)
  b_err=$(grep -Eic 'error:' "$BLOG" || true)
  b_roll=$(grep -Eic 'rolling back' "$BLOG" || true)
  echo "CFG_BUILD_${name}_RC=$b_rc WARN=$b_warn ERR=$b_err ROLLING=$b_roll"
  if [ "$b_rc" -ne 0 ] || [ "$b_err" -ne 0 ] || [ "$b_roll" -ne 0 ]; then
    tail -30 "$BLOG" >&2 || true
    rm -rf "$BUILD_DIR"
    cfg_fail=$((cfg_fail + 1))
    continue
  fi
  CBIN="$BUILD_DIR/src/luajit"
  [ -x "$CBIN" ] || { rm -rf "$BUILD_DIR"; cfg_fail=$((cfg_fail + 1)); continue; }
  echo "CFG_LUA_${name}_SHA256=$(sha256sum "$CBIN" | awk '{print $1}')"
  echo "CFG_LUA_${name}_VERSION=$("$CBIN" -v 2>&1 || true)"
  for lane in default joff; do
    mflag=""; [ "$lane" = "joff" ] && mflag="-joff"
    rc=0
    (cd "$BUILD_DIR" && timeout 300 env LUA_PATH= LUA_INIT= M12S2_CFG_MODE="$name" \
      M12S2_LANE="cfg_${name}_${lane}" \
      "$CBIN" $mflag v3/verify_m12s2/cfg_smoke.lua) \
      >"$OUT_DIR/${name}_${lane}.out" 2>"$OUT_DIR/${name}_${lane}.err" || rc=$?
    echo "CFG_SMOKE_${name}_${lane}_RC=$rc"
    cat "$OUT_DIR/${name}_${lane}.out" || true
    if [ -s "$OUT_DIR/${name}_${lane}.err" ]; then
      cat "$OUT_DIR/${name}_${lane}.err" >&2
    fi
    if [ "$rc" -ne 0 ] || [ -s "$OUT_DIR/${name}_${lane}.err" ] ||
       grep -q '^CFG_FAIL ' "$OUT_DIR/${name}_${lane}.out" ||
       ! grep -q '^CFG_SMOKE_PASS ' "$OUT_DIR/${name}_${lane}.out"; then
      cfg_fail=$((cfg_fail + 1))
    fi
  done
  sha_d=$(sha256sum "$OUT_DIR/${name}_default.out" | awk '{print $1}')
  sha_j=$(sha256sum "$OUT_DIR/${name}_joff.out" | awk '{print $1}')
  echo "CFG_STDOUT_SHA_${name} default=$sha_d joff=$sha_j"
  [ "$sha_d" = "$sha_j" ] || cfg_fail=$((cfg_fail + 1))
  rm -rf -- "$BUILD_DIR"
  [ ! -e "$BUILD_DIR" ] || cfg_fail=$((cfg_fail + 1))
  echo "CFG_TMP_${name}_REMOVED=$([ ! -e "$BUILD_DIR" ] && echo true || echo false)"
done

check_candidate_manifest post || fail2 "candidate manifest check failed after cfg lane"
check_candidate_manifest post_final || fail2 "candidate manifest check failed after cfg postcheck"
if [ "$cfg_fail" -ne 0 ]; then
  fail1 "scoped cfg lane failures=$cfg_fail"
fi
echo "M12S2_CFG_GATE=PASS (scoped lua52-compat + nummode1 only; same-build oracle)"
exit 0
