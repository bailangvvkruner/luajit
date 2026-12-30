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

# W3 M7 preparation: while the frozen candidate manifest still has explicit
# <PENDING_FREEZE> placeholder entries on non-comment lines (W2 candidate not
# yet merged/frozen), the shared count docs are pre-set for the planned full M7
# tree and candidate-owned M7 implementation test/doc may be absent. Comment
# lines (including the manifest header template) never keep pending true. Once
# the manifest entry lines are filled, this exemption disappears and the full
# tree is required fail-closed. Verifier-owned xi_ssa_m7_diff.lua is always
# required and is never compensated for by the pending count adjustment.
M7_MANIFEST="$ROOT/v3/verify_m7/frozen_candidate.sha256"
M7_PREP_PENDING=0
if [ -f "$M7_MANIFEST" ] &&    grep -v '^[[:space:]]*#' "$M7_MANIFEST" | grep -q '<PENDING_FREEZE>'; then
  M7_PREP_PENDING=1
fi
M7_MISSING_IMPL=0
if [ "$M7_PREP_PENDING" -eq 1 ] && [ ! -f "$ROOT/test/v3/xi_ssa_m7.lua" ]; then
  M7_MISSING_IMPL=$((M7_MISSING_IMPL + 1))
fi

fail_line() {
  echo "FAIL $*"
  fail=1
  failures=$((failures + 1))
}

section() { echo; echo "=== $* ==="; }


# M13-S1 verifier-owned candidate file manifest identity / exact-supersession
# authority. This manifest is pinned by exact SHA-256 and lists the nine exact
# M13-S1 candidate paths (base c21ffb26/tree 5635ed1c; candidate dd33297a/tree
# c83ca846). Historical verifier manifests remain immutable; mismatches are
# fail-closed unless both this exact path list and exact newer-manifest hash
# match. The proof/report/harness artifacts are pinned separately; docs entries
# are not source authority and may change in later docs closeout.
M13S1_MANIFEST="$ROOT/v3/verify_m13s1/candidate_files.sha256"
M13S1_MANIFEST_SHA=123dc2652215a11f3fe13800303f6c075fee28c2a1996c328a990ef8199f4653
M13S1_FROZEN_VALID=0
declare -A M13S1_NEWHASH=()
if [ ! -f "$M13S1_MANIFEST" ]; then
  fail_line "missing M13-S1 verifier manifest: v3/verify_m13s1/candidate_files.sha256"
elif [ ! -s "$M13S1_MANIFEST" ]; then
  fail_line "empty M13-S1 verifier manifest: v3/verify_m13s1/candidate_files.sha256"
elif [ "$(sha256sum "$M13S1_MANIFEST" | awk '{print $1}')" != "$M13S1_MANIFEST_SHA" ]; then
  fail_line "M13-S1 verifier manifest SHA mismatch (must remain frozen)"
else
  m13s1_entries=0
  m13s1_bad=0
  declare -A M13S1_SEEN=()
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed pinned M13-S1 manifest line: $line"
      m13s1_bad=1
      continue
    fi
    hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
    if [ -n "${M13S1_SEEN[$rel]:-}" ]; then
      fail_line "duplicate pinned M13-S1 manifest path: $rel"
      m13s1_bad=1
    fi
    M13S1_SEEN["$rel"]=1
    M13S1_NEWHASH["$rel"]="$hash"
    m13s1_entries=$((m13s1_entries + 1))
    if [ ! -f "$ROOT/$rel" ]; then
      fail_line "missing M13-S1 manifest file: $rel"
      m13s1_bad=1
    else
      actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
      if [ "$actual" != "$hash" ]; then
        fail_line "M13-S1 manifest hash mismatch: $rel (got $actual want $hash)"
        m13s1_bad=1
      fi
    fi
  done < "$M13S1_MANIFEST"
  if [ "$m13s1_entries" -ne 9 ]; then
    fail_line "M13-S1 pinned manifest entry count=$m13s1_entries want=9"
    m13s1_bad=1
  fi
  if [ "$m13s1_bad" -eq 0 ]; then
    M13S1_FROZEN_VALID=1
    echo "PASS M13-S1 verifier manifest frozen identity (entries=$m13s1_entries, all 9 exact, SHA pinned)"
  fi
fi

m13s1_path_ok() {
  local rel="$1" actual="$2" h
  [ "$M13S1_FROZEN_VALID" -eq 1 ] || return 1
  h="${M13S1_NEWHASH[$rel]:-}"
  [ -n "$h" ] && [ "$h" = "$actual" ] || return 1
  case "$rel" in
    src/lj_record.c|src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/vm_x64.dasc|test/v3/xi_ssa_m13s1.lua|v3/docs/XI_SSA_M13S1.md) return 0 ;;
  esac
  return 1
}

# M12-S2 verifier-owned manifest identity / exact-supersession authority.
# This frozen verifier manifest is pinned by exact SHA-256 and is the latest
# authority for the files changed by the bounded M12-S2 LEN/CAT LXIR v6
# whole-function slice relative to M12-S1. Historical M12-S1/M11-S2/M11/
# rtguard/M10/M8/M9/post-M9 manifest bytes remain immutable; mismatches are
# fail-closed unless the explicit path list and exact newer-manifest hash both
# match. Documentation entries are not source/test authority and may change in
# later docs closeout.
M12S2_MANIFEST="$ROOT/v3/verify_m12s2/candidate_manifest.sha256"
M12S2_MANIFEST_SHA=e610ac1ebd003ad313569f02cb8cef8edac8bdae3c8f77e610462678d8b32c5f
M12S2_FROZEN_VALID=0
declare -A M12S2_NEWHASH=()
if [ ! -f "$M12S2_MANIFEST" ]; then
  fail_line "missing M12-S2 verifier manifest: v3/verify_m12s2/candidate_manifest.sha256"
elif [ ! -s "$M12S2_MANIFEST" ]; then
  fail_line "empty M12-S2 verifier manifest: v3/verify_m12s2/candidate_manifest.sha256"
elif [ "$(sha256sum "$M12S2_MANIFEST" | awk '{print $1}')" != "$M12S2_MANIFEST_SHA" ]; then
  fail_line "M12-S2 verifier manifest SHA mismatch (must remain frozen)"
elif ! grep -qx '# KIND=CANDIDATE' "$M12S2_MANIFEST" ||
     ! grep -qx '# STATUS=FROZEN' "$M12S2_MANIFEST" ||
     ! grep -qx '# COMMIT=d5020fb9823fd21492bcc95c5b9535da729ea8e8' "$M12S2_MANIFEST" ||
     ! grep -qx '# TREE=0e5e4932e94a6cd879a792225a2141a4b1b7f43b' "$M12S2_MANIFEST" ||
     ! grep -qx '# RELVER=1798603470' "$M12S2_MANIFEST" ||
     ! grep -qx '# BASE_COMMIT=488d3d75ad4269b62a004eb94e375c24d9a49725' "$M12S2_MANIFEST" ||
     ! grep -qx '# BASE_TREE=3eedf901c9aee80657584bf18eb82dfa314449c6' "$M12S2_MANIFEST" ||
     ! grep -qx '# BASE_PIN=488d3d75ad4269b62a004eb94e375c24d9a49725' "$M12S2_MANIFEST" ||
     ! grep -qx '# BASE_TREE_PIN=3eedf901c9aee80657584bf18eb82dfa314449c6' "$M12S2_MANIFEST"; then
  fail_line "M12-S2 verifier manifest header/pin mismatch"
else
  m12s2_entries=0
  m12s2_bad=0
  declare -A M12S2_SEEN=()
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed pinned M12-S2 manifest line: $line"
      m12s2_bad=1
      continue
    fi
    hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
    if [ -n "${M12S2_SEEN[$rel]:-}" ]; then
      fail_line "duplicate pinned M12-S2 manifest path: $rel"
      m12s2_bad=1
    fi
    M12S2_SEEN["$rel"]=1
    M12S2_NEWHASH["$rel"]="$hash"
    m12s2_entries=$((m12s2_entries + 1))
    case "$rel" in
      src/*|test/v3/*)
        if [ ! -f "$ROOT/$rel" ]; then
          fail_line "missing M12-S2 manifest source/test file: $rel"
          m12s2_bad=1
        else
          actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
          if [ "$actual" != "$hash" ]; then
            if m13s1_path_ok "$rel" "$actual"; then
              echo "PASS M12-S2 manifest source/test superseded by exact M13-S1 manifest hash: $rel"
            else
              fail_line "M12-S2 manifest source/test hash mismatch: $rel (got $actual want $hash; explicit exact M13-S1 supersession required)"
              m12s2_bad=1
            fi
          fi
        fi
        ;;
    esac
  done < "$M12S2_MANIFEST"
  if [ "$m12s2_entries" -ne 810 ]; then
    fail_line "M12-S2 pinned manifest entry count=$m12s2_entries want=810"
    m12s2_bad=1
  fi
  if [ "$m12s2_bad" -eq 0 ]; then
    M12S2_FROZEN_VALID=1
    echo "PASS M12-S2 verifier manifest frozen identity (entries=$m12s2_entries, src/test exact, SHA pinned)"
  fi
fi

# M12-S1 verifier-owned manifest identity / exact-supersession authority.
# This frozen verifier manifest is pinned by exact SHA-256 and is the latest
# authority for the files changed by the bounded M12-S1 TNEW/TDUP/raw-store
# whole-function LXIR slice relative to M11-S2. Historical M11-S2/M11/rtguard/
# M10/M8/M9/post-M9 manifest bytes remain immutable; mismatches are fail-closed
# unless the explicit path list and exact newer-manifest hash both match.
# Documentation entries are not source/test authority and may change in later
# docs closeout.
M12S1_MANIFEST="$ROOT/v3/verify_m12s1/candidate_manifest.sha256"
M12S1_MANIFEST_SHA=ea02449cf8d16e7ba78ce7e0ae9f3357142054808e71b41d3a404dc0774acdf7
M12S1_FROZEN_VALID=0
declare -A M12S1_NEWHASH=()
if [ ! -f "$M12S1_MANIFEST" ]; then
  fail_line "missing M12-S1 verifier manifest: v3/verify_m12s1/candidate_manifest.sha256"
elif [ ! -s "$M12S1_MANIFEST" ]; then
  fail_line "empty M12-S1 verifier manifest: v3/verify_m12s1/candidate_manifest.sha256"
elif [ "$(sha256sum "$M12S1_MANIFEST" | awk '{print $1}')" != "$M12S1_MANIFEST_SHA" ]; then
  fail_line "M12-S1 verifier manifest SHA mismatch (must remain frozen)"
elif ! grep -qx '# KIND=CANDIDATE' "$M12S1_MANIFEST" ||
     ! grep -qx '# STATUS=FROZEN' "$M12S1_MANIFEST" ||
     ! grep -qx '# COMMIT=68c54a6c8b0a367a2c0edf7fdcf736c8dd2c07f6' "$M12S1_MANIFEST" ||
     ! grep -qx '# TREE=4d1c7258052b61e1c375e886db10d641c8840aa7' "$M12S1_MANIFEST" ||
     ! grep -qx '# RELVER=1798594139' "$M12S1_MANIFEST" ||
     ! grep -qx '# BASE_COMMIT=fb5143b59b29b5008f24ed35a982878af2b65294' "$M12S1_MANIFEST" ||
     ! grep -qx '# BASE_TREE=40cb39e04b84f655115d042d2a21608e8d046c4e' "$M12S1_MANIFEST" ||
     ! grep -qx '# BASE_PIN=fb5143b59b29b5008f24ed35a982878af2b65294' "$M12S1_MANIFEST" ||
     ! grep -qx '# BASE_TREE_PIN=40cb39e04b84f655115d042d2a21608e8d046c4e' "$M12S1_MANIFEST"; then
  fail_line "M12-S1 verifier manifest header/pin mismatch"
else
  m12s1_entries=0
  m12s1_bad=0
  declare -A M12S1_SEEN=()
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed pinned M12-S1 manifest line: $line"
      m12s1_bad=1
      continue
    fi
    hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
    if [ -n "${M12S1_SEEN[$rel]:-}" ]; then
      fail_line "duplicate pinned M12-S1 manifest path: $rel"
      m12s1_bad=1
    fi
    M12S1_SEEN["$rel"]=1
    M12S1_NEWHASH["$rel"]="$hash"
    m12s1_entries=$((m12s1_entries + 1))
    case "$rel" in
      src/*|test/v3/*)
        if [ ! -f "$ROOT/$rel" ]; then
          fail_line "missing M12-S1 manifest source/test file: $rel"
          m12s1_bad=1
        else
          actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
          if [ "$actual" != "$hash" ]; then
            m12s1_superseded=0
            case "$rel" in
              src/Makefile.dep|src/lj_record.c|src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/vm_x64.dasc) m12s1_superseded=1 ;;
            esac
            if m13s1_path_ok "$rel" "$actual"; then
              echo "PASS M12-S1 manifest source/test superseded by exact M13-S1 manifest hash: $rel"
            elif [ "$m12s1_superseded" -eq 1 ] && [ "$M12S2_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M12S2_NEWHASH[$rel]:-}" ] &&
               [ "${M12S2_NEWHASH[$rel]}" = "$actual" ]; then
              echo "PASS M12-S1 manifest source/test superseded by exact M12-S2 manifest hash: $rel"
            else
              fail_line "M12-S1 manifest source/test hash mismatch: $rel (got $actual want $hash; explicit exact M12-S2 or M13-S1 supersession required)"
              m12s1_bad=1
            fi
          fi
        fi
        ;;
    esac
  done < "$M12S1_MANIFEST"
  if [ "$m12s1_entries" -ne 771 ]; then
    fail_line "M12-S1 pinned manifest entry count=$m12s1_entries want=771"
    m12s1_bad=1
  fi
  if [ "$m12s1_bad" -eq 0 ]; then
    M12S1_FROZEN_VALID=1
    echo "PASS M12-S1 verifier manifest frozen identity (entries=$m12s1_entries, src/test exact, SHA pinned)"
  fi
fi

# M11-S2 verifier-owned manifest identity / exact-supersession authority.
# This frozen verifier manifest is pinned by exact SHA-256 and is the ONLY
# authority that may supersede the files changed by the bounded M11-S2
# string/table/read-only-upvalue LXIR slice relative to M11-S1. Historical
# M11-S1/rtguard/M10/M8/M9/post-M9 manifest bytes remain immutable; mismatches
# are fail-closed unless the explicit path list and exact new-manifest hash
# both match. Documentation entries are not source/test authority and may
# change in later docs closeout.
M11S2_MANIFEST="$ROOT/v3/verify_m11s2/candidate_manifest.sha256"
M11S2_MANIFEST_SHA=526357215fe57d1e013a3d9cfc1664b32b9b0b29546d11ed62d8f009fdec1fa6
M11S2_FROZEN_VALID=0
declare -A M11S2_NEWHASH=()
if [ ! -f "$M11S2_MANIFEST" ]; then
  fail_line "missing M11-S2 verifier manifest: v3/verify_m11s2/candidate_manifest.sha256"
elif [ ! -s "$M11S2_MANIFEST" ]; then
  fail_line "empty M11-S2 verifier manifest: v3/verify_m11s2/candidate_manifest.sha256"
elif [ "$(sha256sum "$M11S2_MANIFEST" | awk '{print $1}')" != "$M11S2_MANIFEST_SHA" ]; then
  fail_line "M11-S2 verifier manifest SHA mismatch (must remain frozen)"
elif ! grep -qx '# KIND=CANDIDATE' "$M11S2_MANIFEST" ||
     ! grep -qx '# STATUS=FROZEN' "$M11S2_MANIFEST" ||
     ! grep -qx '# COMMIT=2ac65243635370832242161da918b284b1915069' "$M11S2_MANIFEST" ||
     ! grep -qx '# TREE=0d84510d4dab55846ae8b9719b07a3146174b14e' "$M11S2_MANIFEST" ||
     ! grep -qx '# RELVER=1798582041' "$M11S2_MANIFEST" ||
     ! grep -qx '# BASE_COMMIT=bba5bb9d0ba3c6e0fd9a3caf4df414ef3013afa2' "$M11S2_MANIFEST" ||
     ! grep -qx '# BASE_TREE=5b27be1590ce49d69a6b881e62b8bc5f7605f3d0' "$M11S2_MANIFEST" ||
     ! grep -qx '# BASE_PIN=bba5bb9d0ba3c6e0fd9a3caf4df414ef3013afa2' "$M11S2_MANIFEST" ||
     ! grep -qx '# BASE_TREE_PIN=5b27be1590ce49d69a6b881e62b8bc5f7605f3d0' "$M11S2_MANIFEST"; then
  fail_line "M11-S2 verifier manifest header/pin mismatch"
else
  m11s2_entries=0
  m11s2_bad=0
  declare -A M11S2_SEEN=()
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed pinned M11-S2 manifest line: $line"
      m11s2_bad=1
      continue
    fi
    hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
    if [ -n "${M11S2_SEEN[$rel]:-}" ]; then
      fail_line "duplicate pinned M11-S2 manifest path: $rel"
      m11s2_bad=1
    fi
    M11S2_SEEN["$rel"]=1
    M11S2_NEWHASH["$rel"]="$hash"
    m11s2_entries=$((m11s2_entries + 1))
    case "$rel" in
      src/*|test/v3/*)
        if [ ! -f "$ROOT/$rel" ]; then
          fail_line "missing M11-S2 manifest source/test file: $rel"
          m11s2_bad=1
        else
          actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
          if [ "$actual" != "$hash" ]; then
            m11s2_superseded=0
            case "$rel" in
              src/Makefile.dep|src/lj_record.c|src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/vm_x64.dasc) m11s2_superseded=1 ;;
            esac
            m11s2_new_ok=0
            if [ "$M12S1_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M12S1_NEWHASH[$rel]:-}" ] &&
               [ "${M12S1_NEWHASH[$rel]}" = "$actual" ]; then m11s2_new_ok=1; fi
            if [ "$M12S2_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M12S2_NEWHASH[$rel]:-}" ] &&
               [ "${M12S2_NEWHASH[$rel]}" = "$actual" ]; then m11s2_new_ok=1; fi
            if m13s1_path_ok "$rel" "$actual"; then
              echo "PASS M11-S2 manifest source/test superseded by exact M13-S1 manifest hash: $rel"
            elif [ "$m11s2_superseded" -eq 1 ] && [ "$m11s2_new_ok" -eq 1 ]; then
              echo "PASS M11-S2 manifest source/test superseded by exact newer manifest hash: $rel"
            else
              fail_line "M11-S2 manifest source/test hash mismatch: $rel (got $actual want $hash; explicit exact M12-S1, M12-S2 or M13-S1 supersession required)"
              m11s2_bad=1
            fi
          fi
        fi
        ;;
    esac
  done < "$M11S2_MANIFEST"
  if [ "$m11s2_entries" -ne 734 ]; then
    fail_line "M11-S2 pinned manifest entry count=$m11s2_entries want=734"
    m11s2_bad=1
  fi
  if [ "$m11s2_bad" -eq 0 ]; then
    M11S2_FROZEN_VALID=1
    echo "PASS M11-S2 verifier manifest frozen identity (entries=$m11s2_entries, src/test exact, SHA pinned)"
  fi
fi

# M11-S1 verifier-owned manifest identity / exact-supersession authority.
# This frozen verifier manifest is pinned by exact SHA-256 and is the ONLY
# authority that may supersede the files changed by the single-frame M11-S1
# whole-function LXIR execution slice relative to rtguard/M10. Historical
# M10/rtguard/M8/M9/post-M9 manifest bytes remain immutable; mismatches are
# fail-closed unless the explicit path list and exact new-manifest hash both
# match. Documentation entries are not source/test authority and may change
# in later docs closeout.
M11_MANIFEST="$ROOT/v3/verify_m11/candidate_manifest.sha256"
M11_MANIFEST_SHA=1ed7effd3485495329fb58c71871e5a0c484e26c1a300cd1653812b8be8ca245
M11_FROZEN_VALID=0
declare -A M11_NEWHASH=()
if [ ! -f "$M11_MANIFEST" ]; then
  fail_line "missing M11 verifier manifest: v3/verify_m11/candidate_manifest.sha256"
elif [ ! -s "$M11_MANIFEST" ]; then
  fail_line "empty M11 verifier manifest: v3/verify_m11/candidate_manifest.sha256"
elif [ "$(sha256sum "$M11_MANIFEST" | awk '{print $1}')" != "$M11_MANIFEST_SHA" ]; then
  fail_line "M11 verifier manifest SHA mismatch (must remain frozen)"
elif ! grep -qx '# KIND=CANDIDATE' "$M11_MANIFEST" ||
     ! grep -qx '# STATUS=FROZEN' "$M11_MANIFEST" ||
     ! grep -qx '# COMMIT=dcf692a200fa3dd1f01c529fa09c912f03152a9a' "$M11_MANIFEST" ||
     ! grep -qx '# TREE=e00cf014a971d2074153f6ad27168f0dd4eac0e5' "$M11_MANIFEST" ||
     ! grep -qx '# RELVER=1798572682' "$M11_MANIFEST" ||
     ! grep -qx '# BASE_COMMIT=293fd6999b246aa85f3e309ac99ffcb38d109565' "$M11_MANIFEST" ||
     ! grep -qx '# BASE_TREE=1e16fa8b9ec479f9ab1f95c01d3552f98fab0cef' "$M11_MANIFEST" ||
     ! grep -qx '# BASE_PIN=293fd6999b246aa85f3e309ac99ffcb38d109565' "$M11_MANIFEST" ||
     ! grep -qx '# BASE_TREE_PIN=1e16fa8b9ec479f9ab1f95c01d3552f98fab0cef' "$M11_MANIFEST"; then
  fail_line "M11 verifier manifest header/pin mismatch"
else
  m11_entries=0
  m11_bad=0
  declare -A M11_SEEN=()
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed pinned M11 manifest line: $line"
      m11_bad=1
      continue
    fi
    hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
    if [ -n "${M11_SEEN[$rel]:-}" ]; then
      fail_line "duplicate pinned M11 manifest path: $rel"
      m11_bad=1
    fi
    M11_SEEN["$rel"]=1
    M11_NEWHASH["$rel"]="$hash"
    m11_entries=$((m11_entries + 1))
    case "$rel" in
      src/*|test/v3/*)
        if [ ! -f "$ROOT/$rel" ]; then
          fail_line "missing M11 manifest source/test file: $rel"
          m11_bad=1
        else
          actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
          if [ "$actual" != "$hash" ]; then
            m11_superseded=0
            case "$rel" in
              src/Makefile.dep|src/lj_record.c|src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/vm_x64.dasc) m11_superseded=1 ;;
            esac
            m11_new_ok=0
            if [ "$M11S2_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M11S2_NEWHASH[$rel]:-}" ] &&
               [ "${M11S2_NEWHASH[$rel]}" = "$actual" ]; then m11_new_ok=1; fi
            if [ "$M12S1_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M12S1_NEWHASH[$rel]:-}" ] &&
               [ "${M12S1_NEWHASH[$rel]}" = "$actual" ]; then m11_new_ok=1; fi
            if [ "$M12S2_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M12S2_NEWHASH[$rel]:-}" ] &&
               [ "${M12S2_NEWHASH[$rel]}" = "$actual" ]; then m11_new_ok=1; fi
            if m13s1_path_ok "$rel" "$actual"; then
              echo "PASS M11 manifest source/test superseded by exact M13-S1 manifest hash: $rel"
            elif [ "$m11_superseded" -eq 1 ] && [ "$m11_new_ok" -eq 1 ]; then
              echo "PASS M11 manifest source/test superseded by exact newer manifest hash: $rel"
            else
              fail_line "M11 manifest source/test hash mismatch: $rel (got $actual want $hash; explicit exact M11-S2, M12-S1, M12-S2 or M13-S1 supersession required)"
              m11_bad=1
            fi
          fi
        fi
        ;;
    esac
  done < "$M11_MANIFEST"
  if [ "$m11_entries" -ne 701 ]; then
    fail_line "M11 pinned manifest entry count=$m11_entries want=701"
    m11_bad=1
  fi
  if [ "$m11_bad" -eq 0 ]; then
    M11_FROZEN_VALID=1
    echo "PASS M11 verifier manifest frozen identity (entries=$m11_entries, src/test exact, SHA pinned)"
  fi
fi

# CP5 S1 runtime-target-guard follow-up manifest identity / supersession
# authority. This new frozen verifier manifest is pinned by exact SHA-256 and
# is the ONLY authority that may supersede the four files changed by the
# bounded entry-guard fix relative to M10 (`5d6701c3`). Historical M10/M8/M9/
# post-M9 manifest bytes remain immutable; mismatches are fail-closed unless
# the explicit path list and exact new-manifest hash both match.
RTGUARD_MANIFEST="$ROOT/v3/verify_m10_rtguard/candidate_manifest.sha256"
RTGUARD_MANIFEST_SHA=fe4caa80665b243cd1287d526d007e02aecf55f447c5fe061dade76271458251
RTGUARD_FROZEN_VALID=0
declare -A RT_NEWHASH=()
if [ ! -f "$RTGUARD_MANIFEST" ]; then
  fail_line "missing rtguard verifier manifest: v3/verify_m10_rtguard/candidate_manifest.sha256"
elif [ ! -s "$RTGUARD_MANIFEST" ]; then
  fail_line "empty rtguard verifier manifest: v3/verify_m10_rtguard/candidate_manifest.sha256"
elif [ "$(sha256sum "$RTGUARD_MANIFEST" | awk '{print $1}')" != "$RTGUARD_MANIFEST_SHA" ]; then
  fail_line "rtguard verifier manifest SHA mismatch (must remain frozen)"
elif ! grep -qx '# KIND=CANDIDATE' "$RTGUARD_MANIFEST" ||
     ! grep -qx '# STATUS=FROZEN' "$RTGUARD_MANIFEST" ||
     ! grep -qx '# COMMIT=f2e433f64534d1d32aca66c25096043310347f22' "$RTGUARD_MANIFEST" ||
     ! grep -qx '# TREE=2346012fb8ba473fc02f576aefd8159937dd13d9' "$RTGUARD_MANIFEST" ||
     ! grep -qx '# RELVER=1798554282' "$RTGUARD_MANIFEST" ||
     ! grep -qx '# BASE_COMMIT=a7dbb4cae7afc914797cf0b51b96f325f33d1493' "$RTGUARD_MANIFEST" ||
     ! grep -qx '# BASE_TREE=c080ad9cb3fbd5cd381919204eec5d463eff6435' "$RTGUARD_MANIFEST" ||
     ! grep -qx '# BASE_PIN=a7dbb4cae7afc914797cf0b51b96f325f33d1493' "$RTGUARD_MANIFEST" ||
     ! grep -qx '# BASE_TREE_PIN=c080ad9cb3fbd5cd381919204eec5d463eff6435' "$RTGUARD_MANIFEST"; then
  fail_line "rtguard verifier manifest header/pin mismatch"
else
  rt_entries=0
  rt_bad=0
  declare -A RT_SEEN=()
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed pinned rtguard manifest line: $line"
      rt_bad=1
      continue
    fi
    hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
    if [ -n "${RT_SEEN[$rel]:-}" ]; then
      fail_line "duplicate pinned rtguard manifest path: $rel"
      rt_bad=1
    fi
    RT_SEEN["$rel"]=1
    RT_NEWHASH["$rel"]="$hash"
    rt_entries=$((rt_entries + 1))
    if [ ! -f "$ROOT/$rel" ]; then
      fail_line "missing rtguard manifest file: $rel"
      rt_bad=1
    else
      case "$rel" in
        src/*|test/v3/*)
          actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
          if [ "$actual" != "$hash" ]; then
            rtg_superseded=0
            case "$rel" in
              src/lj_record.c|src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/Makefile.dep|src/vm_x64.dasc) rtg_superseded=1 ;;
            esac
            rtg_new_ok=0
            if [ "$M11_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M11_NEWHASH[$rel]:-}" ] &&
               [ "${M11_NEWHASH[$rel]}" = "$actual" ]; then rtg_new_ok=1; fi
            if [ "$M11S2_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M11S2_NEWHASH[$rel]:-}" ] &&
               [ "${M11S2_NEWHASH[$rel]}" = "$actual" ]; then rtg_new_ok=1; fi
            if [ "$M12S1_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M12S1_NEWHASH[$rel]:-}" ] &&
               [ "${M12S1_NEWHASH[$rel]}" = "$actual" ]; then rtg_new_ok=1; fi
            if [ "$M12S2_FROZEN_VALID" -eq 1 ] &&
               [ -n "${M12S2_NEWHASH[$rel]:-}" ] &&
               [ "${M12S2_NEWHASH[$rel]}" = "$actual" ]; then rtg_new_ok=1; fi
            if m13s1_path_ok "$rel" "$actual"; then
              echo "PASS rtguard manifest source/test superseded by exact M13-S1 manifest hash: $rel"
            elif [ "$rtg_superseded" -eq 1 ] && [ "$rtg_new_ok" -eq 1 ]; then
              echo "PASS rtguard manifest source/test superseded by exact M11/M11-S2/M12-S1/M12-S2 manifest hash: $rel"
            else
              fail_line "rtguard manifest source/test hash mismatch: $rel (got $actual want $hash; explicit exact M11, M11-S2, M12-S1, M12-S2 or M13-S1 supersession required)"
              rt_bad=1
            fi
          fi
          ;;
      esac
    fi
  done < "$RTGUARD_MANIFEST"
  if [ "$rt_entries" -ne 652 ]; then
    fail_line "rtguard pinned manifest entry count=$rt_entries want=652"
    rt_bad=1
  fi
  if [ "$rt_bad" -eq 0 ]; then
    RTGUARD_FROZEN_VALID=1
    echo "PASS rtguard verifier manifest frozen identity (entries=$rt_entries, src/test exact, SHA pinned)"
  fi
fi

# Final CP5 #2 M10 verifier manifest identity / exact-supersession authority.
# The verifier manifest is pinned by exact SHA-256 (immutable across lead docs
# closeout). Source and test entries must match the frozen candidate tree
# except ONLY for the four paths changed by the bounded rtguard follow-up or
# the explicit M11-S1-superseded paths, which require the corresponding
# RTGUARD_FROZEN_VALID/M11_FROZEN_VALID flag and the exact superseding
# manifest hash. Documentation entries may be updated by later docs closeout.
# Historical M8/M9/post-M9 manifest mismatches are allowed ONLY for explicitly
# listed paths and ONLY when the actual file exactly matches a valid frozen
# new manifest hash (M10, rtguard, or M11) for that path.
M10_MANIFEST="$ROOT/v3/verify_m10/candidate_manifest.sha256"
M10_MANIFEST_SHA=56f5c6e673557e036f30acfaad8e9514ed7c176658559fd0f46d54b0638e4a49
M10_FROZEN_VALID=0
declare -A M10_NEWHASH=()
if [ ! -f "$M10_MANIFEST" ]; then
  fail_line "missing M10 verifier manifest: v3/verify_m10/candidate_manifest.sha256"
elif [ ! -s "$M10_MANIFEST" ]; then
  fail_line "empty M10 verifier manifest: v3/verify_m10/candidate_manifest.sha256"
elif [ "$(sha256sum "$M10_MANIFEST" | awk '{print $1}')" != "$M10_MANIFEST_SHA" ]; then
  fail_line "M10 verifier manifest SHA mismatch (must remain frozen)"
elif ! grep -qx '# KIND=CANDIDATE' "$M10_MANIFEST" ||
     ! grep -qx '# STATUS=FROZEN' "$M10_MANIFEST" ||
     ! grep -qx '# COMMIT=5d6701c33ca38d6f28eff6f60314d27b717f1ed6' "$M10_MANIFEST" ||
     ! grep -qx '# TREE=bf838f5471fce5c4c1fffedf026f4ab080c5800f' "$M10_MANIFEST" ||
     ! grep -qx '# RELVER=1798541828' "$M10_MANIFEST" ||
     ! grep -qx '# BASE_PIN=a7dbb4cae7afc914797cf0b51b96f325f33d1493' "$M10_MANIFEST" ||
     ! grep -qx '# BASE_TREE_PIN=c080ad9cb3fbd5cd381919204eec5d463eff6435' "$M10_MANIFEST"; then
  fail_line "M10 verifier manifest header/pin mismatch"
else
  m10_entries=0
  m10_bad=0
  declare -A M10_SEEN=()
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed pinned M10 manifest line: $line"
      m10_bad=1
      continue
    fi
    hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
    if [ -n "${M10_SEEN[$rel]:-}" ]; then
      fail_line "duplicate pinned M10 manifest path: $rel"
      m10_bad=1
    fi
    M10_SEEN["$rel"]=1
    M10_NEWHASH["$rel"]="$hash"
    m10_entries=$((m10_entries + 1))
    case "$rel" in
      src/*|test/v3/*)
        if [ ! -f "$ROOT/$rel" ]; then
          fail_line "missing M10 manifest source/test file: $rel"
          m10_bad=1
        else
          actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
          if [ "$actual" != "$hash" ]; then
            m10_new_ok=0
            case "$rel" in
              src/lj_record.c|src/lj_xi.h|src/lj_xi_jit.c|src/vm_x64.dasc|test/v3/xi_ssa_m10.lua)
                if [ "$RTGUARD_FROZEN_VALID" -eq 1 ] &&
                   [ -n "${RT_NEWHASH[$rel]:-}" ] &&
                   [ "${RT_NEWHASH[$rel]}" = "$actual" ]; then m10_new_ok=1; fi ;;
            esac
            case "$rel" in
              src/Makefile.dep|src/lj_record.c|src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/vm_x64.dasc)
                if [ "$M11_FROZEN_VALID" -eq 1 ] &&
                   [ -n "${M11_NEWHASH[$rel]:-}" ] &&
                   [ "${M11_NEWHASH[$rel]}" = "$actual" ]; then m10_new_ok=1; fi
                if [ "$M11S2_FROZEN_VALID" -eq 1 ] &&
                   [ -n "${M11S2_NEWHASH[$rel]:-}" ] &&
                   [ "${M11S2_NEWHASH[$rel]}" = "$actual" ]; then m10_new_ok=1; fi
                if [ "$M12S1_FROZEN_VALID" -eq 1 ] &&
                   [ -n "${M12S1_NEWHASH[$rel]:-}" ] &&
                   [ "${M12S1_NEWHASH[$rel]}" = "$actual" ]; then m10_new_ok=1; fi
                if [ "$M12S2_FROZEN_VALID" -eq 1 ] &&
                   [ -n "${M12S2_NEWHASH[$rel]:-}" ] &&
                   [ "${M12S2_NEWHASH[$rel]}" = "$actual" ]; then m10_new_ok=1; fi ;;
            esac
            if m13s1_path_ok "$rel" "$actual"; then
              echo "PASS M10 frozen path superseded by exact M13-S1 manifest hash: $rel"
            elif [ "$m10_new_ok" -eq 1 ]; then
              echo "PASS M10 frozen path superseded by exact new manifest hash: $rel"
            else
              fail_line "M10 manifest source/test hash mismatch: $rel (got $actual want $hash; explicit exact rtguard/M11/M11-S2/M12-S1/M12-S2/M13-S1 supersession required)"
              m10_bad=1
            fi
          fi
        fi
        ;;
    esac
  done < "$M10_MANIFEST"
  if [ "$m10_entries" -ne 652 ]; then
    fail_line "M10 pinned manifest entry count=$m10_entries want=652"
    m10_bad=1
  fi
  if [ "$m10_bad" -eq 0 ]; then
    M10_FROZEN_VALID=1
    echo "PASS M10 verifier manifest frozen identity (entries=$m10_entries, src/test exact, SHA pinned)"
  fi
fi

# Final post-M9 fix candidate manifest validation FIRST (fail-closed new-manifest
# authority for historical M8/M9 supersession). Pending placeholders are
# accepted only when v3/verify_postm9_fix/manifest_check.sh --pending proves a
# complete all-pending 26-entry template with no frozen/mixed lines; shared
# count docs then use the planned candidate-cycle counts. Any missing/empty/
# malformed/duplicate/forbidden/pending/mismatch state fails closed. No hash is
# invented here. Verifier-owned diff/proof are never candidate manifest entries.
POSTM9_MANIFEST="$ROOT/v3/verify_postm9_fix/frozen_candidate.sha256"
POSTM9_EXPECTED_PATHS=(
  src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c
  src/lj_record.c src/lj_record.h src/lj_trace.c src/lj_jit.h src/Makefile.dep
  test/v3/xi_ssa_m3.lua test/v3/xi_ssa_m4.lua test/v3/xi_ssa_m5.lua
  test/v3/xi_ssa_m6.lua test/v3/xi_ssa_m7.lua test/v3/xi_ssa_m8.lua
  test/v3/xi_ssa_m9.lua test/v3/xi_ssa_postm9_fix.lua
  v3/docs/XI_SSA_M3.md v3/docs/XI_SSA_M4.md v3/docs/XI_SSA_M5.md
  v3/docs/XI_SSA_M6.md v3/docs/XI_SSA_M7.md v3/docs/XI_SSA_M8.md
  v3/docs/XI_SSA_M9.md v3/docs/XI_SSA_POSTM9_FIX.md
)
declare -A POSTM9_ALLOWED=()
declare -A POSTM9_SEEN=()
declare -A POSTM9_NEWHASH=()
for rel in "${POSTM9_EXPECTED_PATHS[@]}"; do POSTM9_ALLOWED["$rel"]=1; done
POSTM9_PREP_PENDING=0
POSTM9_FROZEN_VALID=0
POSTM9_MISSING_IMPL=0
if [ ! -f "$POSTM9_MANIFEST" ]; then
  fail_line "missing post-M9 fix candidate manifest: v3/verify_postm9_fix/frozen_candidate.sha256"
elif [ ! -s "$POSTM9_MANIFEST" ]; then
  fail_line "empty post-M9 fix candidate manifest: v3/verify_postm9_fix/frozen_candidate.sha256"
elif grep -v '^[[:space:]]*#' "$POSTM9_MANIFEST" | grep -q '<PENDING_FREEZE>'; then
  POSTM9_PREP_PENDING=1
  if ! bash "$ROOT/v3/verify_postm9_fix/manifest_check.sh" --pending >/dev/null 2>&1; then
    fail_line "invalid pending post-M9 fix manifest (must be all 26 <PENDING_FREEZE> entries, no mixed/frozen lines)"
  else
    echo "PENDING post-M9 fix manifest valid all-pending 26-entry prep template (frozen manifest pending)"
  fi
else
  if [ "$(sha256sum "$POSTM9_MANIFEST" | awk '{print $1}')" != "2678eeaf8302c18eb1950c5258cd1a80120bf41a78826cba446843e2fa4ad70b" ]; then
    fail_line "post-M9 fix frozen manifest SHA mismatch"
  else
    p9_entries=0
    p9_bad=0
    declare -A P9_SEEN=()
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in ''|'#'*) continue ;; esac
      if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
        fail_line "malformed pinned post-M9 fix manifest line: $line"
        p9_bad=1
        continue
      fi
      hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
      p9_entries=$((p9_entries + 1))
      if [ -z "${POSTM9_ALLOWED[$rel]:-}" ]; then
        fail_line "unexpected/forbidden pinned post-M9 fix manifest path: $rel"
        p9_bad=1
        continue
      fi
      if [ -n "${P9_SEEN[$rel]:-}" ]; then
        fail_line "duplicate pinned post-M9 fix manifest path: $rel"
        p9_bad=1
        continue
      fi
      P9_SEEN["$rel"]=1
      POSTM9_NEWHASH["$rel"]="$hash"
      if [ ! -f "$ROOT/$rel" ]; then
        fail_line "missing post-M9 fix manifest file: $rel"
        p9_bad=1
        continue
      fi
      actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
      if [ "$actual" != "$hash" ]; then
        postm9_superseded=0
        case "$rel" in
          src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/lj_record.c|src/lj_trace.c|src/lj_jit.h|src/Makefile.dep|src/vm_x64.dasc)
            postm9_superseded=1 ;;
        esac
        p9_new_ok=0
        if [ "$M10_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M10_NEWHASH[$rel]:-}" ] &&
           [ "${M10_NEWHASH[$rel]}" = "$actual" ]; then p9_new_ok=1; fi
        if [ "$RTGUARD_FROZEN_VALID" -eq 1 ] &&
           [ -n "${RT_NEWHASH[$rel]:-}" ] &&
           [ "${RT_NEWHASH[$rel]}" = "$actual" ]; then p9_new_ok=1; fi
        if [ "$M11_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M11_NEWHASH[$rel]:-}" ] &&
           [ "${M11_NEWHASH[$rel]}" = "$actual" ]; then p9_new_ok=1; fi
        if [ "$M11S2_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M11S2_NEWHASH[$rel]:-}" ] &&
           [ "${M11S2_NEWHASH[$rel]}" = "$actual" ]; then p9_new_ok=1; fi
        if [ "$M12S1_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M12S1_NEWHASH[$rel]:-}" ] &&
           [ "${M12S1_NEWHASH[$rel]}" = "$actual" ]; then p9_new_ok=1; fi
        if [ "$M12S2_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M12S2_NEWHASH[$rel]:-}" ] &&
           [ "${M12S2_NEWHASH[$rel]}" = "$actual" ]; then p9_new_ok=1; fi
        if m13s1_path_ok "$rel" "$actual"; then
          echo "PASS post-M9 fix path superseded by exact M13-S1 manifest hash: $rel"
        elif [ "$postm9_superseded" -eq 1 ] && [ "$p9_new_ok" -eq 1 ]; then
          echo "PASS post-M9 fix path superseded by exact new-manifest hash: $rel"
        else
          fail_line "post-M9 fix manifest hash mismatch: $rel (got $actual want $hash; explicit exact new-manifest or M13-S1 supersession required)"
          p9_bad=1
        fi
      fi
    done < "$POSTM9_MANIFEST"
    for rel in "${POSTM9_EXPECTED_PATHS[@]}"; do
      if [ -z "${P9_SEEN[$rel]:-}" ]; then
        fail_line "missing pinned post-M9 fix manifest path: $rel"
        p9_bad=1
      fi
    done
    if [ "$p9_entries" -ne 26 ]; then
      fail_line "post-M9 fix pinned manifest entry count=$p9_entries want=26"
      p9_bad=1
    fi
    if [ "$p9_bad" -eq 0 ]; then
      POSTM9_FROZEN_VALID=1
      echo "PASS post-M9 fix frozen manifest exact-supersession valid (26 entries, fail-closed)"
    fi
  fi
fi
if [ "$POSTM9_PREP_PENDING" -eq 1 ] && [ ! -f "$ROOT/test/v3/xi_ssa_postm9_fix.lua" ]; then
  POSTM9_MISSING_IMPL=1
fi

# Immutable historical M8/M9 proof/manifest/gate/doc/test pins. Exact SHA
# bytes are preserved; historical manifests remain untouched and are checked
# in exact-supersession mode below, never blanket-exempted.
pin_immutable_check() { # label file expected-sha
  local label="$1" file="$2" want="$3" got
  if [ ! -f "$file" ]; then
    fail_line "missing immutable historical file ($label): $file"
  else
    got=$(sha256sum "$file" | awk '{print $1}')
    if [ "$got" != "$want" ]; then
      fail_line "immutable historical SHA mismatch ($label): $file got=$got want=$want"
    else
      echo "PASS immutable historical SHA: $label"
    fi
  fi
}
M8_MANIFEST_SHA=aaaf2f736a5b2e3656dab98dbbaf3ea2c79bf9bf8474d9fd57379740e12e7da2
M8_PROOF_SHA=0142759b20b9bc88885d33280b67cf11b1b9ea1fcacb8ca818f0b2d3e9bd70aa
M9_MANIFEST_SHA=8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0
M9_PROOF_SHA=046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962
M9_GATE_SHA=59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51
M9_EVIDENCE_SHA=070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33
M9_DOC_SHA=a3a53feca1e3ee90076a697c0b109fdce49b1dd10c3641012f13ea51786a509d
M9_TEST_SHA=5b83d0598eb71c84a2e7fdae74c7edbd2267564616338fcf42e91b0155424027
M9_DIFF_SHA=2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208
pin_immutable_check "M8 frozen manifest" "$ROOT/v3/verify_m8/frozen_candidate.sha256" "$M8_MANIFEST_SHA"
pin_immutable_check "M8 proof" "$ROOT/v3/docs/XI_SSA_M8_PROOF.md" "$M8_PROOF_SHA"
pin_immutable_check "M9 frozen manifest" "$ROOT/v3/verify_m9/frozen_candidate.sha256" "$M9_MANIFEST_SHA"
pin_immutable_check "M9 proof" "$ROOT/v3/docs/XI_SSA_M9_PROOF.md" "$M9_PROOF_SHA"
pin_immutable_check "M9 gate_values" "$ROOT/v3/verify_m9/gate_values.txt" "$M9_GATE_SHA"
pin_immutable_check "M9 pre_s2_probe_evidence" "$ROOT/v3/verify_m9/pre_s2_probe_evidence.txt" "$M9_EVIDENCE_SHA"
pin_immutable_check "M9 doc" "$ROOT/v3/docs/XI_SSA_M9.md" "$M9_DOC_SHA"
pin_immutable_check "M9 test" "$ROOT/test/v3/xi_ssa_m9.lua" "$M9_TEST_SHA"
pin_immutable_check "M9 diff" "$ROOT/test/v3/xi_ssa_m9_diff.lua" "$M9_DIFF_SHA"

# Final M8 fail-closed manifest validation: the M8 candidate is frozen, so
# pending placeholders, missing/extra/malformed entries, forbidden verifier
# paths, or hash mismatches must fail doc_check. No pending exemption exists.
M8_MANIFEST="$ROOT/v3/verify_m8/frozen_candidate.sha256"
M9_MANIFEST="$ROOT/v3/verify_m9/frozen_candidate.sha256"
M8_EXPECTED_PATHS=(
  src/lj_xi.h
  src/lj_xi.c
  src/lj_xi_lower.c
  src/lj_xi_ser.c
  src/lj_xi_jit.c
  src/lj_record.c
  src/lj_trace.c
  src/lj_jit.h
  src/Makefile.dep
  test/v3/xi_ssa_m3.lua
  test/v3/xi_ssa_m4.lua
  test/v3/xi_ssa_m5.lua
  test/v3/xi_ssa_m6.lua
  test/v3/xi_ssa_m7.lua
  test/v3/xi_ssa_m8.lua
  v3/docs/XI_SSA_M3.md
  v3/docs/XI_SSA_M4.md
  v3/docs/XI_SSA_M5.md
  v3/docs/XI_SSA_M6.md
  v3/docs/XI_SSA_M7.md
  v3/docs/XI_SSA_M8.md
)
declare -A M8_ALLOWED=()
declare -A M8_SEEN=()
for rel in "${M8_EXPECTED_PATHS[@]}"; do
  M8_ALLOWED["$rel"]=1
done
if [ ! -f "$M8_MANIFEST" ]; then
  fail_line "missing M8 frozen candidate manifest: v3/verify_m8/frozen_candidate.sha256"
else
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*|' '*)
        case "$line" in
          ''|'#'*) continue ;;
        esac
        fail_line "malformed M8 manifest line (leading whitespace): $line"
        continue
        ;;
    esac
    case "$line" in
      *'<PENDING_FREEZE>'*)
        fail_line "pending M8 manifest entry: $line"
        continue
        ;;
    esac
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed M8 manifest line: $line"
      continue
    fi
    hash="${BASH_REMATCH[1]}"
    rel="${BASH_REMATCH[2]}"
    if [ -z "${M8_ALLOWED[$rel]:-}" ]; then
      fail_line "unexpected/forbidden M8 manifest path: $rel"
      continue
    fi
    if [ -n "${M8_SEEN[$rel]:-}" ]; then
      fail_line "duplicate M8 manifest path: $rel"
      continue
    fi
    M8_SEEN["$rel"]=1
    if [ ! -f "$ROOT/$rel" ]; then
      fail_line "missing M8 manifest file: $rel"
    else
      actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
      if [ "$actual" != "$hash" ]; then
        # Fail-closed exact supersession: historical M8 path may mismatch
        # ONLY when it is in the explicit approved supersession set, the
        # immutable M8 manifest bytes matched the pinned SHA above, a valid
        # frozen new post-M9 manifest exists, and that new manifest contains
        # exactly this actual hash for the same path. Pending/invalid new
        # manifest or any non-approved path fails closed (no presence-only
        # or blanket exemption).
        superseded=0
        case "$rel" in
          src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/lj_record.c|src/lj_trace.c|src/lj_jit.h|src/Makefile.dep|src/vm_x64.dasc) superseded=1 ;;
          test/v3/xi_ssa_m6.lua|test/v3/xi_ssa_m7.lua|test/v3/xi_ssa_m8.lua) superseded=1 ;;
        esac
        new_ok=0
        if [ "$POSTM9_FROZEN_VALID" -eq 1 ] &&
           [ -n "${POSTM9_NEWHASH[$rel]:-}" ] &&
           [ "${POSTM9_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
        if [ "$M10_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M10_NEWHASH[$rel]:-}" ] &&
           [ "${M10_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
        if [ "$RTGUARD_FROZEN_VALID" -eq 1 ] &&
           [ -n "${RT_NEWHASH[$rel]:-}" ] &&
           [ "${RT_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
        if [ "$M11_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M11_NEWHASH[$rel]:-}" ] &&
           [ "${M11_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
        if [ "$M11S2_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M11S2_NEWHASH[$rel]:-}" ] &&
           [ "${M11S2_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
        if [ "$M12S1_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M12S1_NEWHASH[$rel]:-}" ] &&
           [ "${M12S1_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
        if [ "$M12S2_FROZEN_VALID" -eq 1 ] &&
           [ -n "${M12S2_NEWHASH[$rel]:-}" ] &&
           [ "${M12S2_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
        if m13s1_path_ok "$rel" "$actual"; then
          echo "PASS M8 frozen path superseded by exact M13-S1 manifest hash: $rel"
        elif [ "$superseded" -eq 1 ] && [ "$new_ok" -eq 1 ]; then
          echo "PASS M8 frozen path superseded by exact valid new manifest hash: $rel"
        else
          fail_line "M8 manifest hash mismatch: $rel (got $actual want $hash; explicit exact new-manifest or M13-S1 supersession required)"
        fi
      fi
    fi
  done < "$M8_MANIFEST"
  for rel in "${M8_EXPECTED_PATHS[@]}"; do
    if [ -z "${M8_SEEN[$rel]:-}" ]; then
      fail_line "missing M8 manifest entry: $rel"
    fi
  done
  echo "doc_check: M8 frozen manifest entries=${#M8_SEEN[@]}/${#M8_EXPECTED_PATHS[@]} (fail-closed pending/missing/extra/malformed/mismatch)"
fi

# Historical M9 fail-closed exact-supersession validation: the immutable M9
# manifest bytes were pinned above; direct call to old manifest_check.sh is
# intentionally removed here (that parser remains untouched for exact M9
# historical checkouts). Current-tree mismatches are allowed ONLY for the
# explicitly enumerated paths updated by the post-M9 fix cycle, and ONLY when
# a valid frozen new post-M9 manifest contains exactly the actual hash for the
# same path. Non-approved paths, pending/missing/mismatched new manifests, or
# manifest pin drift fail closed.
M9_MANIFEST="$ROOT/v3/verify_m9/frozen_candidate.sha256"
M9_PREP_PENDING=0
M9_MISSING_IMPL=0
if [ ! -f "$M9_MANIFEST" ]; then
  fail_line "missing M9 frozen manifest: v3/verify_m9/frozen_candidate.sha256"
else
  m9_line_count=0
  declare -A M9_SEEN_PATHS=()
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    m9_line_count=$((m9_line_count + 1))
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      fail_line "malformed pinned M9 manifest line: $line"
      continue
    fi
    hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
    if [ -n "${M9_SEEN_PATHS[$rel]:-}" ]; then
      fail_line "duplicate pinned M9 manifest path: $rel"
    fi
    M9_SEEN_PATHS["$rel"]=1
    if [ ! -f "$ROOT/$rel" ]; then
      fail_line "missing M9 manifest historical file: $rel"
      continue
    fi
    actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
    if [ "$actual" = "$hash" ]; then
      continue
    fi
    m9_superseded=0
    case "$rel" in
      src/lj_xi.h|src/lj_xi.c|src/lj_xi_lower.c|src/lj_xi_ser.c|src/lj_xi_jit.c|src/lj_record.c|src/lj_trace.c|src/lj_jit.h|src/Makefile.dep|src/vm_x64.dasc) m9_superseded=1 ;;
    esac
    new_ok=0
    if [ "$POSTM9_FROZEN_VALID" -eq 1 ] &&
       [ -n "${POSTM9_NEWHASH[$rel]:-}" ] &&
       [ "${POSTM9_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
    if [ "$M10_FROZEN_VALID" -eq 1 ] &&
       [ -n "${M10_NEWHASH[$rel]:-}" ] &&
       [ "${M10_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
    if [ "$RTGUARD_FROZEN_VALID" -eq 1 ] &&
       [ -n "${RT_NEWHASH[$rel]:-}" ] &&
       [ "${RT_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
    if [ "$M11_FROZEN_VALID" -eq 1 ] &&
       [ -n "${M11_NEWHASH[$rel]:-}" ] &&
       [ "${M11_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
    if [ "$M11S2_FROZEN_VALID" -eq 1 ] &&
       [ -n "${M11S2_NEWHASH[$rel]:-}" ] &&
       [ "${M11S2_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
    if [ "$M12S1_FROZEN_VALID" -eq 1 ] &&
       [ -n "${M12S1_NEWHASH[$rel]:-}" ] &&
       [ "${M12S1_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
    if [ "$M12S2_FROZEN_VALID" -eq 1 ] &&
       [ -n "${M12S2_NEWHASH[$rel]:-}" ] &&
       [ "${M12S2_NEWHASH[$rel]}" = "$actual" ]; then new_ok=1; fi
    if m13s1_path_ok "$rel" "$actual"; then
      echo "PASS M9 historical path superseded by exact M13-S1 manifest hash: $rel"
    elif [ "$m9_superseded" -eq 1 ] && [ "$new_ok" -eq 1 ]; then
      echo "PASS M9 historical path superseded by exact valid new manifest hash: $rel"
    else
      fail_line "M9 manifest hash mismatch or unapproved supersession: $rel (got $actual want $hash)"
    fi
  done < "$M9_MANIFEST"
  if [ "$m9_line_count" -ne 23 ]; then
    fail_line "M9 pinned manifest entry count=$m9_line_count want=23"
  fi
  echo "doc_check: M9 manifest_pending=$M9_PREP_PENDING missing_impl=$M9_MISSING_IMPL (exact pinned supersession parser, 23 entries)"
fi

echo "doc_check: root=$ROOT"

section "required V3 documentation"
REQUIRED_DOCS="
v3/README.md
v3/docs/V3_STATUS.md
v3/docs/V3_DESIGN.md
v3/docs/CI_GATE.md
v3/docs/C2_VERIFICATION.md
v3/docs/X64_CONVERGENCE_SPEC.md
v3/docs/X64_BENCH_BASELINE.md
v3/docs/X64_METADATA_CONTRACT.md
v3/docs/C4_PREREGISTRATION.md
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
v3/docs/XI_SSA_PRELOAD_PROOF.md
v3/docs/XI_SSA_M3.md
v3/docs/XI_SSA_M3_PROOF.md
v3/docs/XI_SSA_M4.md
v3/docs/XI_SSA_M4_PROOF.md
v3/docs/XI_SSA_M5.md
v3/docs/XI_SSA_M5_PROOF.md
v3/docs/XI_SSA_M6.md
v3/docs/XI_SSA_M6_PROOF.md
v3/docs/XI_SSA_M7_PROOF.md
v3/docs/XI_SSA_M8.md
v3/docs/XI_SSA_M8_PROOF.md
v3/docs/XI_SSA_M9.md
v3/docs/XI_SSA_M9_PROOF.md
v3/docs/XI_SSA_POSTM9_FIX.md
v3/docs/XI_SSA_POSTM9_FIX_PROOF.md
v3/docs/XI_SSA_M10_PROOF.md
v3/docs/XI_SSA_M10_RTGUARD_PROOF.md
v3/docs/XI_SSA_M11.md
v3/docs/XI_SSA_M11_PROOF.md
v3/docs/XI_SSA_M11S2.md
v3/docs/XI_SSA_M11S2_PROOF.md
v3/docs/XI_SSA_M12S1.md
v3/docs/XI_SSA_M12S1_PROOF.md
v3/docs/XI_SSA_M12S2.md
v3/docs/XI_SSA_M12S2_PROOF.md
v3/docs/XI_SSA_M13S1.md
v3/docs/XI_SSA_M13S1_PROOF.md
v3/docs/ARM64_QEMU_VALIDATION.md
v3/docs/ROUTE_REVIEW.md
v3/docs/SELFHOST_SEED_M0.md
v3/docs/SELFHOST_SEED_M0_PROOF.md
v3/docs/SELFHOST_SEED_M0B.md
v3/docs/SELFHOST_SEED_M0B_PROOF.md
v3/docs/SELFHOST_SEED_M0C.md
v3/docs/SELFHOST_SEED_M0C_PROOF.md
v3/docs/PLATFORM_BASELINE.md
v3/docs/PLATFORM_B_PROOF.md
v3/docs/PLATFORM_C_PROOF.md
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
v3/seed/m0a_legacy/README.md
"
for rel in $REQUIRED_DOCS; do
  if [ -f "$ROOT/$rel" ]; then
    echo "PASS doc exists: $rel"
  elif [ "$rel" = "v3/docs/XI_SSA_POSTM9_FIX.md" ] && [ "$POSTM9_PREP_PENDING" -eq 1 ]; then
    echo "PENDING prep-only exemption: candidate-owned $rel (valid all-pending 26-entry manifest)"
  else
    fail_line "missing required V3 doc: $rel"
  fi
done

section "CP3 B1 metadata contract"
if xi_meta_out="$(bash "$ROOT/v3/scripts/xi_metadata_check.sh" "$ROOT/v3/metadata/x64_contract.tsv" 2>&1)"; then
  echo "PASS CP3 B1 metadata contract checker"
else
  fail_line "CP3 B1 metadata contract checker failed"
  printf '%s\n' "$xi_meta_out" | sed 's/^/  /'
fi
if xi_meta_test_out="$(bash "$ROOT/v3/scripts/test_xi_metadata_check.sh" 2>&1)"; then
  echo "PASS CP3 B1 metadata contract self-test"
else
  fail_line "CP3 B1 metadata contract self-test failed"
  printf '%s\n' "$xi_meta_test_out" | sed 's/^/  /'
fi

section "seed ignore and .relver hygiene"
SEED_IGNORE="$ROOT/v3/seed/.gitignore"
if [ -f "$SEED_IGNORE" ]; then
  echo "PASS seed ignore file exists: v3/seed/.gitignore"
  for pat in 'generated_guest*.c' 'generated_guest_meta.c' \
             'generated_guest*.vmprog' 'generated_seed*.c' \
             'lj3_seed' 'lj3_seed_asan' '*.o'; do
    if grep -Fxq -- "$pat" "$SEED_IGNORE"; then
      echo "PASS seed ignore rule: $pat"
    else
      fail_line "missing seed ignore rule in v3/seed/.gitignore: $pat"
    fi
  done
  if grep -v '^[[:space:]]*#' "$SEED_IGNORE" | \
       grep -Eq '(^|/)\.relver([[:space:]]|$)'; then
    fail_line "v3/seed/.gitignore must not ignore .relver (tracked archive template; only numeric .relver is forbidden)"
  else
    echo "PASS seed .relver not ignored (tracked git-archive template preserved; only numeric .relver forbidden)"
  fi
else
  fail_line "missing seed ignore file: v3/seed/.gitignore"
fi
for rel in v3/seed/generated_guest.c v3/seed/generated_guest.c.tmp \
           v3/seed/generated_guest_meta.c v3/seed/generated_guest_meta.c.tmp \
           v3/seed/generated_guest.vmprog v3/seed/generated_guest.vmprog.tmp \
           v3/seed/generated_seed.c v3/seed/generated_seed.c.tmp \
           v3/seed/lj3_seed v3/seed/lj3_seed_asan; do
  if grep -Fq -- "$rel" "$ROOT/v3/seed/verify_m0b/verify_m0b.sh" 2>/dev/null; then
    echo "PASS verify_m0b hygiene path coverage: $rel"
  else
    fail_line "verify_m0b hygiene check missing seed artifact path: $rel"
  fi
done
# Local/git checkouts must keep the tracked archive template.  Exported remote
# workspaces intentionally sync without .git and may materialize a numeric
# .relver (LuaJIT relver epoch); accept that only in non-git workspaces.
IS_GIT_WORKTREE=0
if [ -e "$ROOT/.git" ] && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  IS_GIT_WORKTREE=1
fi
RELVER_FILE="$ROOT/.relver"
if [ ! -f "$RELVER_FILE" ]; then
  fail_line "missing .relver (tracked git-archive template in git checkout, or materialized numeric file in remote workspace)"
else
  RELVER_CONTENT="$(cat "$RELVER_FILE" 2>/dev/null || true)"
  if [ "$IS_GIT_WORKTREE" -eq 1 ]; then
    if [ "$RELVER_CONTENT" = '$Format:%ct$' ]; then
      echo "PASS tracked .relver archive template intact: \$Format:%ct\$"
    else
      fail_line "tracked .relver must remain the git-archive template \$Format:%ct\$ (not numeric/materialized)"
    fi
  elif printf '%s\n' "$RELVER_CONTENT" | grep -Eq '^[0-9]+$'; then
    echo "NOTE non-git workspace has materialized numeric .relver; template check skipped"
    echo "PASS non-git workspace numeric .relver accepted: $RELVER_CONTENT"
  elif [ "$RELVER_CONTENT" = '$Format:%ct$' ]; then
    echo "NOTE non-git workspace keeps .relver archive template (accepted; materialization optional)"
    echo "PASS non-git workspace .relver archive template present: \$Format:%ct\$"
  else
    fail_line "non-git workspace .relver must be a materialized numeric relver or the archive template \$Format:%ct\$"
  fi
fi
if [ -f "$ROOT/.gitattributes" ]; then
  if grep -Fxq '/.relver export-subst' "$ROOT/.gitattributes" 2>/dev/null; then
    echo "PASS .gitattributes marks /.relver export-subst"
  else
    fail_line "missing /.relver export-subst rule in .gitattributes"
  fi
elif [ "$IS_GIT_WORKTREE" -eq 1 ]; then
  fail_line "missing .gitattributes with /.relver export-subst rule"
else
  echo "NOTE non-git workspace .gitattributes absent; export-subst rule check skipped"
fi
# Candidate-owned M7 implementation doc: required once frozen manifest is filled;
# narrowly exempt only on the prep branch while manifest placeholders remain.
if [ -f "$ROOT/v3/docs/XI_SSA_M7.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M7.md"
elif [ "$M7_PREP_PENDING" -eq 1 ]; then
  echo "PENDING prep-only exemption: candidate-owned v3/docs/XI_SSA_M7.md (manifest has non-comment pending entry)"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M7.md"
fi
# Candidate-owned M7 implementation test: required once the manifest entry lines
# are frozen; narrowly exempt only while the manifest genuinely has non-comment
# pending placeholder entries.
if [ -f "$ROOT/test/v3/xi_ssa_m7.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m7.lua"
elif [ "$M7_PREP_PENDING" -eq 1 ]; then
  echo "PENDING prep-only exemption: candidate-owned test/v3/xi_ssa_m7.lua (manifest has non-comment pending entry)"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m7.lua"
fi
# Verifier-owned M7 differential test: always required; never exempted or
# compensated by the pending-tree count adjustment.
if [ -f "$ROOT/test/v3/xi_ssa_m7_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m7_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m7_diff.lua"
fi
# Candidate-owned M8 implementation test: always required after freeze.
if [ -f "$ROOT/test/v3/xi_ssa_m8.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m8.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m8.lua"
fi
# Verifier-owned M8 differential test: always required; never exempted or
# compensated by any pending count adjustment.
if [ -f "$ROOT/test/v3/xi_ssa_m8_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m8_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m8_diff.lua"
fi
# Candidate-owned M9 implementation doc/test: always required under the
# frozen manifest; no pending exemption exists.
if [ -f "$ROOT/v3/docs/XI_SSA_M9.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M9.md"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M9.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m9.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m9.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m9.lua"
fi
# Verifier-owned M9 differential test: always required; never exempted or
# compensated by any pending count adjustment.
if [ -f "$ROOT/test/v3/xi_ssa_m9_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m9_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m9_diff.lua"
fi

# Post-M9 fix candidate doc/test: required once the new manifest is frozen;
# narrowly exempt only while valid all-pending 26-entry prep manifest remains.
# Verifier-owned diff and proof scaffold are always required and never
# compensated by any pending count adjustment.
if [ -f "$ROOT/v3/docs/XI_SSA_POSTM9_FIX.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_POSTM9_FIX.md"
elif [ "$POSTM9_PREP_PENDING" -eq 1 ]; then
  echo "PENDING prep-only exemption: candidate-owned v3/docs/XI_SSA_POSTM9_FIX.md (valid all-pending manifest)"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_POSTM9_FIX.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_postm9_fix.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_postm9_fix.lua"
elif [ "$POSTM9_PREP_PENDING" -eq 1 ]; then
  echo "PENDING prep-only exemption: candidate-owned test/v3/xi_ssa_postm9_fix.lua (valid all-pending manifest)"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_postm9_fix.lua"
fi
if [ -f "$ROOT/test/v3/xi_ssa_postm9_fix_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_postm9_fix_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_postm9_fix_diff.lua"
fi
if [ -f "$ROOT/v3/docs/XI_SSA_POSTM9_FIX_PROOF.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_POSTM9_FIX_PROOF.md"
  if grep -q '^STATUS=PASS[[:space:]]*$' "$ROOT/v3/docs/XI_SSA_POSTM9_FIX_PROOF.md"; then
    echo "PASS post-M9 fix proof records STATUS=PASS"
  else
    fail_line "post-M9 fix proof does not record STATUS=PASS"
  fi
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_POSTM9_FIX_PROOF.md"
fi

# CP5 #2 M10 verifier proof / candidate test / verifier harness presence.
# The proof is verifier-owned and pinned; source/test exactness is checked by
# the frozen M10 manifest validation above.
if [ -f "$ROOT/v3/docs/XI_SSA_M10_PROOF.md" ]; then
  m10_proof_sha=$(sha256sum "$ROOT/v3/docs/XI_SSA_M10_PROOF.md" | awk '{print $1}')
  if [ "$m10_proof_sha" = "1a45fd28f03c5f47acc8f98e7380c2a463c9332493f98db35f04df9737cf1eee" ]; then
    echo "PASS M10 proof immutable SHA: v3/docs/XI_SSA_M10_PROOF.md"
  else
    fail_line "M10 proof immutable SHA mismatch: got=$m10_proof_sha"
  fi
  if grep -q '^STATUS=PASS[[:space:]]*$' "$ROOT/v3/docs/XI_SSA_M10_PROOF.md"; then
    echo "PASS M10 proof records STATUS=PASS"
  else
    fail_line "M10 proof does not record STATUS=PASS"
  fi
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M10_PROOF.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m10.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m10.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m10.lua"
fi
if [ -f "$ROOT/v3/verify_m10/driver.sh" ] && [ -f "$ROOT/v3/verify_m10/manifest_check.sh" ]; then
  echo "PASS M10 verifier harness present: v3/verify_m10/driver.sh + manifest_check.sh"
else
  fail_line "missing M10 verifier harness files under v3/verify_m10/"
fi

# CP5 S1 runtime-target-guard follow-up proof / harness pins.
if [ -f "$ROOT/v3/docs/XI_SSA_M10_RTGUARD_PROOF.md" ]; then
  rtg_proof_sha=$(sha256sum "$ROOT/v3/docs/XI_SSA_M10_RTGUARD_PROOF.md" | awk '{print $1}')
  if [ "$rtg_proof_sha" = "cfaa4a4f8429e57948b08211926551fd346f26534e8f876c8f4ab595550a453e" ]; then
    echo "PASS rtguard proof immutable SHA: v3/docs/XI_SSA_M10_RTGUARD_PROOF.md"
  else
    fail_line "rtguard proof immutable SHA mismatch: got=$rtg_proof_sha"
  fi
  if grep -q '^STATUS=PASS[[:space:]]*$' "$ROOT/v3/docs/XI_SSA_M10_RTGUARD_PROOF.md"; then
    echo "PASS rtguard proof records STATUS=PASS"
  else
    fail_line "rtguard proof does not record STATUS=PASS"
  fi
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M10_RTGUARD_PROOF.md"
fi
if [ -f "$ROOT/v3/verify_m10_rtguard/driver.sh" ] &&
   [ -f "$ROOT/v3/verify_m10_rtguard/manifest_check.sh" ] &&
   [ -f "$ROOT/v3/verify_m10_rtguard/remote_probe.sh" ] &&
   [ -f "$ROOT/v3/verify_m10_rtguard/probe_rtguard.lua" ]; then
  echo "PASS rtguard verifier harness present: v3/verify_m10_rtguard/driver.sh + manifest_check.sh + remote_probe.sh + probe_rtguard.lua"
else
  fail_line "missing rtguard verifier harness files under v3/verify_m10_rtguard/"
fi

# M11-S1 proof / candidate test / verifier harness pins.
if [ -f "$ROOT/v3/docs/XI_SSA_M11_PROOF.md" ]; then
  m11_proof_sha=$(sha256sum "$ROOT/v3/docs/XI_SSA_M11_PROOF.md" | awk '{print $1}')
  if [ "$m11_proof_sha" = "1a1f82808a98dd741f0b6ca3628dd05c6b74793ec5b761c7eaa9bec84786882b" ]; then
    echo "PASS M11 proof immutable SHA: v3/docs/XI_SSA_M11_PROOF.md"
  else
    fail_line "M11 proof immutable SHA mismatch: got=$m11_proof_sha"
  fi
  if grep -q '^STATUS=PASS[[:space:]]*$' "$ROOT/v3/docs/XI_SSA_M11_PROOF.md"; then
    echo "PASS M11 proof records STATUS=PASS"
  else
    fail_line "M11 proof does not record STATUS=PASS"
  fi
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M11_PROOF.md"
fi
if [ -f "$ROOT/v3/docs/XI_SSA_M11.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M11.md"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M11.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m11.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m11.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m11.lua"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m11_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m11_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m11_diff.lua"
fi
m11_harness_ok=1
for m11_rel in driver.sh manifest_check.sh freeze_manifest.sh mutation_selftest.sh \
              compare_lanes.py remote_probe.sh remote_build.sh remote_legacy.sh \
              remote_checkhook.sh remote_asan.sh remote_cleanup.sh probe_lib.lua \
              probe_serial.lua probe_resume.lua probe_hooks.lua probe_mutation.lua \
              probe_random.lua probe_reject.lua; do
  if [ ! -f "$ROOT/v3/verify_m11/$m11_rel" ]; then
    fail_line "missing M11 verifier harness file: v3/verify_m11/$m11_rel"
    m11_harness_ok=0
  fi
done
if [ "$m11_harness_ok" -eq 1 ]; then
  echo "PASS M11 verifier harness present: v3/verify_m11/*"
fi

# M11-S2 proof / candidate test / verifier harness pins.
if [ -f "$ROOT/v3/docs/XI_SSA_M11S2_PROOF.md" ]; then
  m11s2_proof_sha=$(sha256sum "$ROOT/v3/docs/XI_SSA_M11S2_PROOF.md" | awk '{print $1}')
  if [ "$m11s2_proof_sha" = "1f6d1e05687dcf1c0eae9bad60f0d300f7631c081f196bf4b5b86357576e4143" ]; then
    echo "PASS M11-S2 proof immutable SHA: v3/docs/XI_SSA_M11S2_PROOF.md"
  else
    fail_line "M11-S2 proof immutable SHA mismatch: got=$m11s2_proof_sha"
  fi
  if grep -q '^STATUS=PASS[[:space:]]*$' "$ROOT/v3/docs/XI_SSA_M11S2_PROOF.md"; then
    echo "PASS M11-S2 proof records STATUS=PASS"
  else
    fail_line "M11-S2 proof does not record STATUS=PASS"
  fi
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M11S2_PROOF.md"
fi
if [ -f "$ROOT/v3/docs/XI_SSA_M11S2.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M11S2.md"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M11S2.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m11s2.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m11s2.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m11s2.lua"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m11s2_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m11s2_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m11s2_diff.lua"
fi
m11s2_harness_ok=1
for m11s2_rel in BASELINE_UBSAN_DIAGNOSTICS.md allowed_paths.txt \
                   baseline_manifest.sha256 baseline_manifest.sha256.sha256 \
                   candidate_manifest.sha256 candidate_manifest.sha256.sha256 \
                   compare_lanes.py driver.sh freeze_manifest.sh manifest_check.sh \
                   mutation_selftest.sh oracle_manifest.sha256 oracle_manifest.sha256.sha256 \
                   probe_api.lua probe_cfg.lua probe_hooks.lua probe_lib.lua \
                   probe_mutation.lua probe_noalloc.lua probe_random.lua probe_reject.lua \
                   probe_resume.lua probe_serial.lua probe_string.lua probe_table.lua \
                   probe_upval.lua remote_asan.sh remote_asan_combined.sh \
                   remote_build.sh remote_checkhook.sh remote_cleanup.sh \
                   remote_legacy.sh remote_probe.sh; do
  if [ ! -f "$ROOT/v3/verify_m11s2/$m11s2_rel" ]; then
    fail_line "missing M11-S2 verifier harness file: v3/verify_m11s2/$m11s2_rel"
    m11s2_harness_ok=0
  fi
done
if [ "$m11s2_harness_ok" -eq 1 ]; then
  echo "PASS M11-S2 verifier harness present: v3/verify_m11s2/*"
fi

# M12-S1 proof / candidate test / verifier harness pins.
if [ -f "$ROOT/v3/docs/XI_SSA_M12S1_PROOF.md" ]; then
  m12s1_proof_sha=$(sha256sum "$ROOT/v3/docs/XI_SSA_M12S1_PROOF.md" | awk '{print $1}')
  if [ "$m12s1_proof_sha" = "995cc74d33b9b61e2d66e599a24fd04209a3a8c7765e97d990abb886f42572cd" ]; then
    echo "PASS M12-S1 proof immutable SHA: v3/docs/XI_SSA_M12S1_PROOF.md"
  else
    fail_line "M12-S1 proof immutable SHA mismatch: got=$m12s1_proof_sha"
  fi
  if grep -q '^STATUS=PASS[[:space:]]*$' "$ROOT/v3/docs/XI_SSA_M12S1_PROOF.md"; then
    echo "PASS M12-S1 proof records STATUS=PASS"
  else
    fail_line "M12-S1 proof does not record STATUS=PASS"
  fi
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M12S1_PROOF.md"
fi
if [ -f "$ROOT/v3/docs/XI_SSA_M12S1.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M12S1.md"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M12S1.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m12s1.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m12s1.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m12s1.lua"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m12s1_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m12s1_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m12s1_diff.lua"
fi
m12s1_harness_ok=1
for m12s1_rel in allowed_paths.txt baseline_manifest.sha256                    baseline_manifest.sha256.sha256 candidate_manifest.sha256                    candidate_manifest.sha256.sha256 compare_lanes.py driver.sh                    freeze_manifest.sh manifest_check.sh mutation_selftest.sh                    oracle_manifest.sha256 oracle_manifest.sha256.sha256                    probe_aftereffect.lua probe_alloc.lua probe_api_compat.lua                    probe_cfg.lua probe_gcbarrier.lua probe_gcdeleg.lua                    probe_hooks_meta.lua probe_legacy.lua probe_lib.lua                    probe_negative.lua probe_predecline.lua probe_random.lua                    probe_raw.lua probe_serial.lua probe_stats.lua                    remote_asan.sh remote_asan_combined.sh remote_build.sh                    remote_checkhook.sh remote_cleanup.sh remote_legacy.sh                    remote_probe.sh verifier_diff.lua; do
  if [ ! -f "$ROOT/v3/verify_m12s1/$m12s1_rel" ]; then
    fail_line "missing M12-S1 verifier harness file: v3/verify_m12s1/$m12s1_rel"
    m12s1_harness_ok=0
  fi
done
if [ "$m12s1_harness_ok" -eq 1 ]; then
  echo "PASS M12-S1 verifier harness present: v3/verify_m12s1/*"
fi

# M12-S2 proof / candidate test / verifier harness pins.
if [ -f "$ROOT/v3/docs/XI_SSA_M12S2_PROOF.md" ]; then
  m12s2_proof_sha=$(sha256sum "$ROOT/v3/docs/XI_SSA_M12S2_PROOF.md" | awk '{print $1}')
  if [ "$m12s2_proof_sha" = "651c559a267e296c84d18beab9272da162e3a6cadffda06d84cd5b8c2d4eb747" ]; then
    echo "PASS M12-S2 proof immutable SHA: v3/docs/XI_SSA_M12S2_PROOF.md"
  else
    fail_line "M12-S2 proof immutable SHA mismatch: got=$m12s2_proof_sha"
  fi
  if grep -q '^STATUS=PASS[[:space:]]*$' "$ROOT/v3/docs/XI_SSA_M12S2_PROOF.md"; then
    echo "PASS M12-S2 proof records STATUS=PASS"
  else
    fail_line "M12-S2 proof does not record STATUS=PASS"
  fi
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M12S2_PROOF.md"
fi
if [ -f "$ROOT/v3/docs/XI_SSA_M12S2.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M12S2.md"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M12S2.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m12s2.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m12s2.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m12s2.lua"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m12s2_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m12s2_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m12s2_diff.lua"
fi
m12s2_harness_ok=1
for m12s2_rel in allowed_paths.txt baseline_manifest.sha256 baseline_manifest.sha256.sha256 \
                   candidate_manifest.sha256 candidate_manifest.sha256.sha256 \
                   cfg_smoke.lua compare_lanes.py driver.sh freeze_manifest.sh \
                   manifest_check.sh mutation_selftest.sh oracle_manifest.sha256 \
                   oracle_manifest.sha256.sha256 probe_api.lua probe_cat.lua \
                   probe_delegate.lua probe_gc.lua probe_guard.lua probe_legacy.lua \
                   probe_len.lua probe_lib.lua probe_modes.lua probe_random.lua \
                   probe_serial.lua remote_asan.sh remote_build.sh remote_cfg.sh \
                   remote_checkhook.sh remote_cleanup.sh remote_legacy.sh \
                   remote_probe.sh verifier_diff.lua; do
  if [ ! -f "$ROOT/v3/verify_m12s2/$m12s2_rel" ]; then
    fail_line "missing M12-S2 verifier harness file: v3/verify_m12s2/$m12s2_rel"
    m12s2_harness_ok=0
  fi
done
if [ "$m12s2_harness_ok" -eq 1 ]; then
  echo "PASS M12-S2 verifier harness present: v3/verify_m12s2/*"
fi

# M13-S1 proof / candidate test / verifier harness pins.
if [ -f "$ROOT/v3/docs/XI_SSA_M13S1_PROOF.md" ]; then
  m13s1_proof_sha=$(sha256sum "$ROOT/v3/docs/XI_SSA_M13S1_PROOF.md" | awk '{print $1}')
  if [ "$m13s1_proof_sha" = "1cc10a742f0e061997651ffde36f26bfcf2f265122b7d9139928bd7a4c3ca89c" ]; then
    echo "PASS M13-S1 proof immutable SHA: v3/docs/XI_SSA_M13S1_PROOF.md"
  else
    fail_line "M13-S1 proof immutable SHA mismatch: got=$m13s1_proof_sha"
  fi
  if grep -q '^STATUS=PASS[[:space:]]*$' "$ROOT/v3/docs/XI_SSA_M13S1_PROOF.md"; then
    echo "PASS M13-S1 proof records STATUS=PASS"
  else
    fail_line "M13-S1 proof does not record STATUS=PASS"
  fi
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M13S1_PROOF.md"
fi
if [ -f "$ROOT/v3/docs/XI_SSA_M13S1.md" ]; then
  echo "PASS doc exists: v3/docs/XI_SSA_M13S1.md"
else
  fail_line "missing required V3 doc: v3/docs/XI_SSA_M13S1.md"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m13s1.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m13s1.lua"
else
  fail_line "missing required V3 test: test/v3/xi_ssa_m13s1.lua"
fi
if [ -f "$ROOT/test/v3/xi_ssa_m13s1_diff.lua" ]; then
  echo "PASS test exists: test/v3/xi_ssa_m13s1_diff.lua"
else
  fail_line "missing required verifier-owned test: test/v3/xi_ssa_m13s1_diff.lua"
fi
m13s1_harness_ok=1
for m13s1_rel in allowed_paths.txt candidate_files.sha256 identity.env                    remote_asan.sh remote_build.sh remote_checkhook.sh                    remote_cleanup.sh remote_suite.sh; do
  if [ ! -f "$ROOT/v3/verify_m13s1/$m13s1_rel" ]; then
    fail_line "missing M13-S1 verifier harness file: v3/verify_m13s1/$m13s1_rel"
    m13s1_harness_ok=0
  fi
done
if [ "$m13s1_harness_ok" -eq 1 ]; then
  echo "PASS M13-S1 verifier harness present: v3/verify_m13s1/*"
fi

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
scan_regex "old selfhost test count 10" '10[[:space:]]*(tests|个[[:space:]]*(测试|guest))'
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

scan_regex "stale quick-mode 48 scripts" '48[[:space:]]+scripts|48[[:space:]]+non-benchmark'
scan_regex "stale 50-script breakdown" '50-script breakdown|all 50[[:space:]]+`test/v3`'
scan_regex "stale current xi/script count" 'xi 4\b|xi 7\b|：53 个脚本'
scan_regex "stale ASan selector count/claim" 'resolves to 54 files|normal/ASan selector|covered by the normal gate and the ASan selector'
stale_removed_backend="$(grep -RInE --include='*.md' --exclude='*_PROOF.md' -- \
  'ARM32 has a compile-time assertion|DISPATCH_GL\(strempty/tmpbuf/tmptv\)|ARM dispatch padding 静态断言|x86-32 多库运行期验证通过|已为 x86/ARM/ARM64/MIPS/MIPS64/PPC DynASM' "$ROOT/v3" 2>/dev/null || true)"
if [ -n "$stale_removed_backend" ]; then
  fail_line "stale claim (stale removed-backend claims):"
  printf '%s\n' "$stale_removed_backend" | sed "s|^$ROOT/||" | sed 's/^/  /'
else
  echo "PASS no stale claim: stale removed-backend claims (non-proof docs)"
fi
if grep -q 'x86-32 multilib 运行验证' "$ROOT/README.md" 2>/dev/null; then
  fail_line "stale removed-backend claim (root README x86-32 multilib runtime validation)"
else
  echo "PASS no stale claim: root README unqualified obsolete-backend runtime validation"
fi
stale_arm64_runtime="$(grep -RInE --include='*.md' --exclude='*_PROOF.md' -- \
  'no ARM64/RV64 runtime (or QEMU )?validation|无 ARM64/RV64 运行期验证' \
  "$ROOT/v3" "$ROOT/README.md" 2>/dev/null || true)"
if [ -n "$stale_arm64_runtime" ]; then
  stale_arm64_runtime="$(printf '%s\n' "$stale_arm64_runtime" | \
    grep -vE 'Stage B itself|its own|当时|后续|历史|historical|previously' || true)"
fi
if [ -n "$stale_arm64_runtime" ]; then
  fail_line "stale claim (unqualified no ARM64/RV64 runtime validation; non-proof docs):"
  printf '%s\n' "$stale_arm64_runtime" | sed "s|^$ROOT/||" | sed 's/^/  /'
else
  echo "PASS no stale claim: unqualified no ARM64/RV64 runtime validation (non-proof docs)"
fi
scan_regex "stale M3-only JIT rejection message" 'XI IR is not eligible for M3 numeric-loop JIT|prototype has unsupported flags for M3 JIT'
scan_regex "stale M3 independent-verification pending claim" 'M3 independent verification pending|independent verification pending at merge time|独立验证进行中|独立验证待完成|合并时独立验证待完成|独立验证进行中/完成后'
scan_regex "unqualified sidecar serialization claim" 'Sidecar IR is (still )?not serialized([;.]|$)'
scan_regex "unqualified sidecar serialization non-goal" 'or serialization of the sidecar IR\.|JIT/trace replacement and sidecar serialization\.|or any new bytecode dump/load serialization for XI IR\.|serialization (of the sidecar IR )?is a non-goal'
scan_regex "unqualified legacy GC64 fallback claim" '`LUAJIT_DISABLE_GC64` falls back to|`LUAJIT_DISABLE_GC64` uses the legacy x86 VM backend'

scan_paragraph_regex() { # label extended-regex over whitespace-collapsed paragraphs
  local label="$1" pattern="$2" matches
  if ! command -v awk >/dev/null 2>&1; then
    fail_line "awk required for paragraph stale-claim scan ($label)"
    return 0
  fi
  matches="$(find "$ROOT/v3" -type f -name '*.md' -exec awk -v pat="$pattern" '
    function flush() {
      if (buf != "") {
        gsub(/[ \t]+/, " ", buf)
        if (buf ~ pat) printf "%s:%d: %s\n", fname, start, first
      }
      buf = ""; first = ""; start = 0
    }
    FNR == 1 { flush(); fname = FILENAME }
    /^[ \t]*$/ { flush(); next }
    {
      if (buf == "") { start = FNR; first = $0; buf = $0 }
      else { buf = buf " " $0 }
    }
    END { flush() }
  ' {} + 2>/dev/null || true)"
  if [ -n "$matches" ]; then
    fail_line "stale claim ($label):"
    printf '%s\n' "$matches" | sed "s|^$ROOT/||" | sed 's/^/  /'
  else
    echo "PASS no stale claim: $label"
  fi
}

scan_paragraph_regex "ASan selector wrongly claims normal-only tests" 'ctfe_memory\.lua.*(covered by the normal gate and the ASan selector|normal/ASan selector)'

section "dynamic tree count consistency"

ACTUAL_TEST_V3_COUNT="$(find "$ROOT/test/v3" -maxdepth 1 -type f -name '*.lua' | wc -l | tr -d ' ')"
ACTUAL_XI_TEST_COUNT="$(find "$ROOT/test/v3" -maxdepth 1 -type f -name 'xi_ssa_*.lua' | wc -l | tr -d ' ')"
TEST_V3_COUNT=$((ACTUAL_TEST_V3_COUNT + M7_MISSING_IMPL + M9_MISSING_IMPL + POSTM9_MISSING_IMPL))
XI_TEST_COUNT=$((ACTUAL_XI_TEST_COUNT + M7_MISSING_IMPL + M9_MISSING_IMPL + POSTM9_MISSING_IMPL))
BENCH_COUNT=0
for bench in pattern_bench.lua global_plus_microbench.lua; do
  if [ -f "$ROOT/test/v3/$bench" ]; then
    BENCH_COUNT=$((BENCH_COUNT + 1))
  fi
done
QUICK_COUNT=$((TEST_V3_COUNT - BENCH_COUNT))
QUICK_INVOCATIONS=$((QUICK_COUNT * 2))
TOTAL_INVOCATIONS=$((TEST_V3_COUNT * 2))

echo "doc_check: tree test/v3 scripts=$TEST_V3_COUNT xi=$XI_TEST_COUNT quick=$QUICK_COUNT (actual=$ACTUAL_TEST_V3_COUNT/$ACTUAL_XI_TEST_COUNT; m7_missing_impl=$M7_MISSING_IMPL; manifest_pending=$M7_PREP_PENDING; m9_missing_impl=$M9_MISSING_IMPL; m9_manifest_pending=$M9_PREP_PENDING; postm9_missing_impl=$POSTM9_MISSING_IMPL; postm9_manifest_pending=$POSTM9_PREP_PENDING)"

check_regex_in_doc() { # label relative-path extended-regex
  local label="$1" rel="$2" pattern="$3"
  if [ ! -f "$ROOT/$rel" ]; then
    fail_line "count check missing file ($label): $rel"
  elif grep -qE -- "$pattern" "$ROOT/$rel"; then
    echo "PASS count consistency: $label"
  else
    fail_line "count inconsistency ($label): $rel does not match /$pattern/"
  fi
}

check_regex_in_doc "v3/README total scripts" "v3/README.md" "\*\*${TEST_V3_COUNT} scripts\*\*"
check_regex_in_doc "v3/README quick smoke" "v3/README.md" "test/v3 ${QUICK_COUNT} scripts x2 modes"
check_regex_in_doc "v3/README quick gate" "v3/README.md" "runs ${QUICK_COUNT} x2"
check_regex_in_doc "v3/README xi scripts" "v3/README.md" "xi ${XI_TEST_COUNT} \("
check_regex_in_doc "CI_GATE total scripts" "v3/docs/CI_GATE.md" "\*\*${TEST_V3_COUNT} scripts\*\*"
check_regex_in_doc "CI_GATE quick mode" "v3/docs/CI_GATE.md" "runs ${QUICK_COUNT} in both"
check_regex_in_doc "CI_GATE ci quick" "v3/docs/CI_GATE.md" "the ${QUICK_COUNT} non-benchmark"
check_regex_in_doc "CI_GATE xi scripts" "v3/docs/CI_GATE.md" "xi ${XI_TEST_COUNT}"
check_regex_in_doc "scripts README total scripts" "v3/scripts/README.md" "\*\*${TEST_V3_COUNT} scripts\*\*"
check_regex_in_doc "scripts README quick mode" "v3/scripts/README.md" "\(${QUICK_COUNT} x 2 = ${QUICK_INVOCATIONS}\)"
check_regex_in_doc "scripts README breakdown" "v3/scripts/README.md" "${TEST_V3_COUNT}-script breakdown"
check_regex_in_doc "scripts README xi scripts" "v3/scripts/README.md" "ctfe 2, xi ${XI_TEST_COUNT}"
check_regex_in_doc "scripts README limitations quick" "v3/scripts/README.md" "\(${QUICK_COUNT} scripts x 2 modes = ${QUICK_INVOCATIONS}\)"
check_regex_in_doc "V3_DESIGN total scripts" "v3/docs/V3_DESIGN.md" "\*\*${TEST_V3_COUNT}\*\* 个"
check_regex_in_doc "V3_DESIGN quick mode" "v3/docs/V3_DESIGN.md" "后 ${QUICK_COUNT}×2 = ${QUICK_INVOCATIONS}"
check_regex_in_doc "V3_DESIGN xi scripts" "v3/docs/V3_DESIGN.md" "含 ${XI_TEST_COUNT} 个 XI 测试"
check_regex_in_doc "V3_STATUS total scripts" "v3/docs/V3_STATUS.md" "：${TEST_V3_COUNT} 个脚本\*\*"
check_regex_in_doc "V3_STATUS quick mode" "v3/docs/V3_STATUS.md" "后 ${QUICK_COUNT}×2 = \*\*${QUICK_INVOCATIONS} 次调用\*\*"
check_regex_in_doc "V3_STATUS xi scripts" "v3/docs/V3_STATUS.md" "xi ${XI_TEST_COUNT}："
check_regex_in_doc "root README current tree invocations" "README.md" "当前树 \*\*${TEST_V3_COUNT}×2=${TOTAL_INVOCATIONS}/"

asan_selector_count() {
  local files=() f existing seen base
  add_glob() {
    for f in "$@"; do
      [ -f "$f" ] || continue
      base="$(basename -- "$f")"
      case "$base" in
        pattern_bench.lua|global_plus_microbench.lua) continue ;;
        global_plus_cli.lua|global_plus_linter.lua) continue ;;
      esac
      seen=0
      if [ "${#files[@]}" -gt 0 ]; then
        for existing in "${files[@]}"; do
          if [ "$existing" = "$f" ]; then seen=1; break; fi
        done
      fi
      if [ "$seen" -eq 0 ]; then files+=("$f"); fi
    done
  }
  add_glob "$ROOT"/test/v3/pattern_*.lua
  add_glob "$ROOT"/test/v3/fix_pattern_*.lua
  add_glob "$ROOT"/test/v3/gc_*.lua
  add_glob "$ROOT"/test/v3/fix_gc_*.lua
  add_glob "$ROOT"/test/v3/ffi_*.lua
  add_glob "$ROOT"/test/v3/fix_ffi_*.lua
  add_glob "$ROOT"/test/v3/global_plus_*.lua
  add_glob "$ROOT"/test/v3/fix_global_plus.lua
  add_glob "$ROOT"/test/v3/instr_*.lua
  add_glob "$ROOT"/test/v3/fix_instr_*.lua
  add_glob "$ROOT"/test/v3/serializer_*.lua
  add_glob "$ROOT"/test/v3/xi_ssa_*.lua
  for name in test_audit_subset.lua test_compound3.lua test_idiv_bitmm.lua \
              test_namedvararg.lua test_syntax_edges.lua ctfe_core.lua \
              run_gc_tests.lua; do
    [ -f "$ROOT/test/v3/$name" ] && files+=("$ROOT/test/v3/$name")
  done
  add_glob "$ROOT"/v3/tests/jit_*.lua
  printf '%s\n' "${#files[@]}"
}

ASAN_SELECTED_ACTUAL="$(asan_selector_count)"
ASAN_SELECTED=$((ASAN_SELECTED_ACTUAL + M7_MISSING_IMPL + M9_MISSING_IMPL + POSTM9_MISSING_IMPL))
ASAN_INVOCATIONS=$((ASAN_SELECTED * 2))
echo "doc_check: tree ASan selector files=$ASAN_SELECTED invocations=$ASAN_INVOCATIONS (actual=$ASAN_SELECTED_ACTUAL; m7_missing_impl=$M7_MISSING_IMPL; manifest_pending=$M7_PREP_PENDING; m9_missing_impl=$M9_MISSING_IMPL; m9_manifest_pending=$M9_PREP_PENDING; postm9_missing_impl=$POSTM9_MISSING_IMPL; postm9_manifest_pending=$POSTM9_PREP_PENDING)"
check_regex_in_doc "CI_GATE ASan selector count" "v3/docs/CI_GATE.md" "resolves to ${ASAN_SELECTED} files x 2 modes"
check_regex_in_doc "CI_GATE ASan invocations" "v3/docs/CI_GATE.md" "${ASAN_INVOCATIONS} invocations"
check_regex_in_doc "scripts README ASan selector count" "v3/scripts/README.md" "resolves to ${ASAN_SELECTED} files x 2 modes"
check_regex_in_doc "scripts README ASan invocations" "v3/scripts/README.md" "${ASAN_INVOCATIONS} invocations"
check_regex_in_doc "V3_STATUS ASan selector count" "v3/docs/V3_STATUS.md" "${ASAN_SELECTED} 文件×2"

section "summary"
echo "doc_check: failures=$failures"
if [ "$fail" -eq 0 ]; then
  echo "DOC CHECK PASSED"
else
  echo "DOC CHECK FAILED (stale/missing documentation listed above)"
fi
exit "$fail"
