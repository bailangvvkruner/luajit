#!/usr/bin/env bash
# Fail-closed verifier-owned M11-S1 manifest checker.
set -u

fail() { echo "FAIL m11_manifest_check $*" >&2; exit 1; }

BASE_COMMIT_PIN="293fd6999b246aa85f3e309ac99ffcb38d109565"
BASE_TREE_PIN="1e16fa8b9ec479f9ab1f95c01d3552f98fab0cef"
BASE_RELVER_PIN="1798555935"
ORACLE_COMMIT_PIN="b82d612fe6d4d9901e63cb9fb9d7ddd201b03180"
ORACLE_TREE_PIN="08b6b9343928584ba1e650c3b56d0187a258ed05"
ORACLE_RELVER_PIN="1795877850"

MODE=""
ROOT=""
MANIFEST=""
EXPECTED_SHA=""
ALLOW_PENDING=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    baseline|oracle|candidate)
      [ -z "$MODE" ] || fail "multiple modes"
      MODE="$1"; shift ;;
    --root)
      [ "$#" -ge 2 ] || fail "--root requires value"
      ROOT="$2"; shift 2 ;;
    --manifest)
      [ "$#" -ge 2 ] || fail "--manifest requires value"
      MANIFEST="$2"; shift 2 ;;
    --expected-sha256)
      [ "$#" -ge 2 ] || fail "--expected-sha256 requires value"
      EXPECTED_SHA="$2"; shift 2 ;;
    --allow-pending)
      ALLOW_PENDING=1; shift ;;
    -h|--help)
      echo "usage: $0 baseline|oracle|candidate --root DIR [--manifest FILE] [--expected-sha256 HEX] [--allow-pending]"
      exit 0 ;;
    *) fail "unknown argument: $1" ;;
  esac
done
[ -n "$MODE" ] || fail "missing lane mode"
[ -n "$ROOT" ] || fail "missing --root"
[ -d "$ROOT" ] || fail "missing root: $ROOT"

HERE="$(cd "$(dirname "$0")" && pwd)"
if [ -z "$MANIFEST" ]; then
  case "$MODE" in
    baseline) MANIFEST="$HERE/baseline_manifest.sha256" ;;
    oracle) MANIFEST="$HERE/oracle_manifest.sha256" ;;
    candidate)
      MANIFEST="$HERE/candidate_manifest.sha256"
      if [ -z "$EXPECTED_SHA" ]; then
        EXPECTED_SHA="${M11_CANDIDATE_MANIFEST_SHA256:-}"
      fi ;;
  esac
fi
case "$MANIFEST" in
  /*) ;;
  *) MANIFEST="$(pwd)/$MANIFEST" ;;
esac
[ -e "$MANIFEST" ] || fail "missing manifest: $MANIFEST"
[ -f "$MANIFEST" ] || fail "not a regular manifest: $MANIFEST"
[ -r "$MANIFEST" ] || fail "unreadable manifest: $MANIFEST"
[ -s "$MANIFEST" ] || fail "empty manifest: $MANIFEST"

actual_sha="$(sha256sum "$MANIFEST" | awk '{print $1}')" || fail "sha256sum failed: $MANIFEST"

RE_PENDING='^<PENDING_FREEZE>  (.+)$'
RE_HASH='^([0-9a-f]{64})  ([^[:space:]].*)$'
declare -A hdr=()
declare -a entry_hash=()
declare -a entry_path=()
declare -a pending_path=()
entries=0
invalid_lines=0
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    '') continue ;;
    '#'*)
      if [[ "$line" =~ ^#\ ([A-Za-z0-9_]+)=(.*)$ ]]; then
        k="${BASH_REMATCH[1]}"; v="${BASH_REMATCH[2]}"
        [ -z "${hdr[$k]+x}" ] || fail "malformed manifest: duplicate header key $k"
        hdr["$k"]="$v"
      elif [[ "$line" =~ ^#\ [^=]*$ ]]; then
        : # plain comment
      else
        fail "malformed manifest: bad header line"
      fi ;;
    '<PENDING_FREEZE>'*)
      if [[ "$line" =~ $RE_PENDING ]]; then
        p="${BASH_REMATCH[1]}"
        case "$p" in /*|../*|*/../*|*/..|..|''|*' '*|*$'\t'*) fail "malformed manifest: invalid path: $p" ;; esac
        pending_path+=("$p")
        entries=$((entries + 1))
      else
        invalid_lines=$((invalid_lines + 1))
      fi ;;
    *)
      if [[ "$line" =~ $RE_HASH ]]; then
        h="${BASH_REMATCH[1]}"; p="${BASH_REMATCH[2]}"
        case "$p" in /*|../*|*/../*|*/..|..|''|*' '*|*$'\t'*) fail "malformed manifest: invalid path: $p" ;; esac
        entry_hash+=("$h")
        entry_path+=("$p")
        entries=$((entries + 1))
      else
        invalid_lines=$((invalid_lines + 1))
      fi ;;
  esac
done < "$MANIFEST"
[ "$invalid_lines" -eq 0 ] || fail "malformed manifest: invalid entry lines=$invalid_lines"
[ "$entries" -gt 0 ] || fail "empty manifest entries: $MANIFEST"
if [ "${#pending_path[@]}" -gt 0 ] && [ "${hdr[STATUS]:-}" != "PENDING_FREEZE" ]; then
  fail "malformed manifest: pending entry in non-pending manifest (status=${hdr[STATUS]:-missing})"
fi
if [ "${#pending_path[@]}" -gt 0 ] && [ "${#entry_hash[@]}" -gt 0 ]; then
  fail "malformed manifest: mixed pending and hashed entries"
fi

need_hdr() {
  local k="$1"
  [ -n "${hdr[$k]+x}" ] && [ -n "${hdr[$k]}" ] || fail "malformed manifest: missing header $k"
}
for k in KIND COMMIT TREE RELVER STATUS; do need_hdr "$k"; done
if [ "${hdr[STATUS]}" = "PENDING_FREEZE" ]; then
  [ "${hdr[COMMIT]}" = "<PENDING_FREEZE>" ] || fail "malformed pending manifest: bad COMMIT placeholder"
  [ "${hdr[TREE]}" = "<PENDING_FREEZE>" ] || fail "malformed pending manifest: bad TREE placeholder"
  [ "${hdr[RELVER]}" = "<PENDING_FREEZE>" ] || fail "malformed pending manifest: bad RELVER placeholder"
else
  [[ "${hdr[COMMIT]}" =~ ^[0-9a-f]{40}$ ]] || fail "malformed manifest: bad COMMIT"
  [[ "${hdr[TREE]}" =~ ^[0-9a-f]{40}$ ]] || fail "malformed manifest: bad TREE"
  [[ "${hdr[RELVER]}" =~ ^[0-9]+$ ]] || fail "malformed manifest: bad RELVER"
fi

case "$MODE" in
  baseline)
    [ "${hdr[KIND]}" = "BASELINE_CONTROL" ] || fail "manifest kind mismatch: ${hdr[KIND]}"
    [ "${hdr[COMMIT]}" = "$BASE_COMMIT_PIN" ] || fail "baseline COMMIT mismatch"
    [ "${hdr[TREE]}" = "$BASE_TREE_PIN" ] || fail "baseline TREE mismatch"
    [ "${hdr[RELVER]}" = "$BASE_RELVER_PIN" ] || fail "baseline RELVER mismatch"
    [ "${hdr[STATUS]}" = "FROZEN" ] || fail "baseline manifest is not FROZEN: ${hdr[STATUS]}" ;;
  oracle)
    [ "${hdr[KIND]}" = "OFFICIAL_ORACLE_SOURCE" ] || fail "manifest kind mismatch: ${hdr[KIND]}"
    [ "${hdr[COMMIT]}" = "$ORACLE_COMMIT_PIN" ] || fail "oracle COMMIT mismatch"
    [ "${hdr[TREE]}" = "$ORACLE_TREE_PIN" ] || fail "oracle TREE mismatch"
    [ "${hdr[RELVER]}" = "$ORACLE_RELVER_PIN" ] || fail "oracle RELVER mismatch"
    [ "${hdr[STATUS]}" = "FROZEN" ] || fail "oracle manifest is not FROZEN: ${hdr[STATUS]}" ;;
  candidate)
    [ "${hdr[KIND]}" = "CANDIDATE" ] || fail "manifest kind mismatch: ${hdr[KIND]}"
    [ "${hdr[STATUS]}" = "FROZEN" ] || {
      if [ "$ALLOW_PENDING" -eq 1 ] && [ "${hdr[STATUS]}" = "PENDING_FREEZE" ]; then
        :
      else
        fail "candidate manifest is not FROZEN: ${hdr[STATUS]}"
      fi
    } ;;
esac

if [ "${hdr[STATUS]}" = "PENDING_FREEZE" ]; then
  [ "$ALLOW_PENDING" -eq 1 ] || fail "manifest is PENDING_FREEZE not frozen: $MANIFEST"
  [ "${#entry_hash[@]}" -eq 0 ] || fail "malformed manifest: mixed pending and hashed entries"
  [ "${#pending_path[@]}" -gt 0 ] || fail "empty manifest entries: $MANIFEST"
  declare -A seen_p=()
  for p in "${pending_path[@]}"; do
    [ -z "${seen_p[$p]+x}" ] || fail "malformed manifest: duplicate path: $p"
    seen_p["$p"]=1
  done
  echo "MANIFEST_STATUS=PENDING_FREEZE entries=$entries sha256=$actual_sha"
  echo "MANIFEST_CHECK=PENDING_NOT_FROZEN"
  exit 0
fi

if [ "$MODE" = "candidate" ]; then
  for k in BASE_COMMIT BASE_TREE BASE_PIN BASE_TREE_PIN; do need_hdr "$k"; done
  [ "${hdr[BASE_PIN]}" = "$BASE_COMMIT_PIN" ] || fail "BASE_PIN mismatch"
  [ "${hdr[BASE_TREE_PIN]}" = "$BASE_TREE_PIN" ] || fail "BASE_TREE_PIN mismatch"
  [ "${hdr[BASE_COMMIT]}" = "${hdr[BASE_PIN]}" ] || fail "BASE_COMMIT mismatch"
  [ "${hdr[BASE_TREE]}" = "${hdr[BASE_TREE_PIN]}" ] || fail "BASE_TREE mismatch"
  [ "${hdr[COMMIT]}" != "${hdr[BASE_PIN]}" ] || fail "candidate COMMIT equals pinned base (no candidate commit)"
  [ "${hdr[TREE]}" != "${hdr[BASE_TREE_PIN]}" ] || fail "candidate TREE equals pinned base tree"
  [ -z "${M11_CANDIDATE_COMMIT:-}" ] || [ "${hdr[COMMIT]}" = "$M11_CANDIDATE_COMMIT" ] ||
    fail "candidate COMMIT mismatch expected=$M11_CANDIDATE_COMMIT got=${hdr[COMMIT]}"
  [ -z "${M11_CANDIDATE_TREE:-}" ] || [ "${hdr[TREE]}" = "$M11_CANDIDATE_TREE" ] ||
    fail "candidate TREE mismatch expected=$M11_CANDIDATE_TREE got=${hdr[TREE]}"
  [ -z "${M11_CANDIDATE_RELVER:-}" ] || [ "${hdr[RELVER]}" = "$M11_CANDIDATE_RELVER" ] ||
    fail "candidate RELVER mismatch expected=$M11_CANDIDATE_RELVER got=${hdr[RELVER]}"
  [ -n "$EXPECTED_SHA" ] || fail "missing frozen candidate manifest sha256 pin"
fi

if [ "$MODE" != "candidate" ] && [ -n "$EXPECTED_SHA" ]; then
  [[ "$EXPECTED_SHA" =~ ^[0-9a-f]{64}$ ]] || fail "malformed expected sha256: $EXPECTED_SHA"
  [ "$actual_sha" = "$EXPECTED_SHA" ] ||
    fail "manifest hash mismatch: $MANIFEST got=$actual_sha want=$EXPECTED_SHA"
elif [ "$MODE" = "candidate" ]; then
  [[ "$EXPECTED_SHA" =~ ^[0-9a-f]{64}$ ]] || fail "malformed expected sha256: $EXPECTED_SHA"
  [ "$actual_sha" = "$EXPECTED_SHA" ] ||
    fail "manifest hash mismatch: $MANIFEST got=$actual_sha want=$EXPECTED_SHA"
fi

[ "${#entry_path[@]}" -gt 0 ] || fail "empty manifest entries: $MANIFEST"
declare -A seen=()
for i in "${!entry_path[@]}"; do
  p="${entry_path[$i]}"
  [ -z "${seen[$p]+x}" ] || fail "malformed manifest: duplicate path: $p"
  seen["$p"]=1
  if [ -f "$ROOT/$p" ]; then :; elif [ -e "$ROOT/$p" ]; then fail "not a regular file: $p"; else fail "missing manifest path: $p"; fi
  got="$(sha256sum "$ROOT/$p" | awk '{print $1}')" || fail "sha256sum failed: $p"
  want="${entry_hash[$i]}"
  [ "$got" = "$want" ] || fail "hash mismatch: $p got=$got want=$want"
done

# Fail closed on unexpected extra files. Verifier-owned harness/proof paths
# and known build outputs are excluded; candidate W3 files are allowed only
# in their verifier-owned namespace and are deliberately absent from the
# candidate manifest.
extra_fail=0
while IFS= read -r -d '' rel; do
  rel="${rel#./}"
  [ -n "$rel" ] || continue
  [ -f "$ROOT/$rel" ] || continue
  case "$rel" in
    .git|.git/*|.relver|.probes_tmp|.probes_tmp/*)
      continue ;;
    v3/verify_m11/*|v3/docs/XI_SSA_M11_PROOF.md|test/v3/xi_ssa_m11_diff.lua)
      continue ;;
    src/luajit|src/luajit.h|src/luajit_relver.txt|src/lj_vm.S|src/jit/vmdef.lua| \
    src/lj_bcdef.h|src/lj_ffdef.h|src/lj_libdef.h|src/lj_recdef.h|src/lj_folddef.h| \
    src/host/buildvm|src/host/minilua|src/host/buildvm_arch.h| \
    src/*.o|src/*_dyn.o|src/*.a|src/*.so|src/*.d|src/host/*.o)
      continue ;;
  esac
  if [ -n "${seen[$rel]+x}" ]; then continue; fi
  echo "FAIL m11_manifest_check unexpected extra file not in manifest: $rel" >&2
  extra_fail=1
done < <(cd "$ROOT" && find . -print0)
[ "$extra_fail" -eq 0 ] || fail "unexpected extra files in root (see above)"

echo "MANIFEST_STATUS=FROZEN"
echo "MANIFEST_CHECK=PASS entries=$entries sha256=$actual_sha commit=${hdr[COMMIT]} tree=${hdr[TREE]} relver=${hdr[RELVER]}"
exit 0
