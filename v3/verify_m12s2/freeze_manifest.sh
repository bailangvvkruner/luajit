#!/usr/bin/env bash
# Verifier-owned M12-S2 frozen manifest generator.
# Hashes exact git commit tree blobs (never dirty worktree-only files).
# Only S2 verifier-owned paths are excluded from manifests; all historical
# M11-S2/M11-S1/M10/... paths remain included as committed baseline entries.
set -u

fail() { echo "FAIL m12s2_freeze_manifest $*" >&2; exit 1; }

BASE_COMMIT_PIN="488d3d75ad4269b62a004eb94e375c24d9a49725"
BASE_TREE_PIN="3eedf901c9aee80657584bf18eb82dfa314449c6"
BASE_RELVER_PIN="1798603470"
ORACLE_COMMIT_PIN="b82d612fe6d4d9901e63cb9fb9d7ddd201b03180"
ORACLE_TREE_PIN="08b6b9343928584ba1e650c3b56d0187a258ed05"
ORACLE_RELVER_PIN="1795877850"

usage() {
  echo "usage: $0 baseline <git-worktree> <out-manifest>" >&2
  echo "       $0 oracle <git-worktree> <out-manifest>" >&2
  echo "       $0 candidate-pending <out-manifest>" >&2
  echo "       $0 candidate-frozen <git-worktree> <base-commit> <commit> <tree> <relver> <out-manifest>" >&2
  exit 2
}

mode="${1:-}"
case "$mode" in
  baseline|oracle)
    [ "$#" -eq 3 ] || usage
    src="$2"; out="$3" ;;
  candidate-pending)
    [ "$#" -eq 2 ] || usage
    out="$2" ;;
  candidate-frozen)
    [ "$#" -eq 7 ] || usage
    src="$2"; base="$3"; commit="$4"; tree="$5"; relver="$6"; out="$7" ;;
  *) usage ;;
esac

case "$out" in
  /*) ;;
  *) out="$(pwd)/$out" ;;
esac

is_excluded() {
  local p="$1"
  case "$p" in
    .relver) return 0 ;;
    v3/verify_m12s2/*) return 0 ;;
    v3/docs/XI_SSA_M12S2_PROOF.md) return 0 ;;
    test/v3/xi_ssa_m12s2_diff.lua) return 0 ;;
  esac
  return 1
}

hash_commit_to_manifest_body() {
  local root="$1" commit="$2" body="$3"
  local tmp_paths="$body.paths"
  git -C "$root" ls-tree -r --name-only -z "$commit" > "$tmp_paths" ||
    fail "cannot list commit tree: $commit"
  local p sum
  : > "$body"
  while IFS= read -r -d '' p; do
    [ -n "$p" ] || continue
    if is_excluded "$p"; then continue; fi
    case "$p" in
      /*|../*|*/../*|*/..|..|.*' '*|*$'\t'*)
        fail "unsafe path in commit tree: $p" ;;
    esac
    sum="$(git -C "$root" cat-file blob "$commit:$p" | sha256sum | awk '{print $1}')" ||
      fail "cannot hash commit blob: $commit:$p"
    printf '%s  %s\n' "$sum" "$p" >> "$body"
  done < "$tmp_paths"
  rm -f "$tmp_paths"
}

write_frozen() {
  local root="$1" commit="$2" tree="$3" relver="$4" kind="$5" header_extra="$6" body="$7" out="$8"
  local tmp="$body.manifest"
  {
    echo "# M12-S2 verifier-owned manifest v1"
    echo "# KIND=$kind"
    echo "# COMMIT=$commit"
    echo "# TREE=$tree"
    echo "# RELVER=$relver"
    if [ -n "$header_extra" ]; then printf '%s\n' "$header_extra"; fi
    echo "# STATUS=FROZEN"
    cat "$body"
  } > "$tmp" || fail "cannot assemble manifest"
  [ -s "$tmp" ] || fail "manifest has no entries"
  mkdir -p "$(dirname "$out")" || fail "cannot create output directory"
  mv "$tmp" "$out" || fail "cannot write manifest: $out"
  local msum n
  msum="$(sha256sum "$out" | awk '{print $1}')" || fail "sha256sum manifest failed"
  printf '%s  %s\n' "$msum" "$(basename "$out")" > "$out.sha256" ||
    fail "cannot write manifest sidecar"
  n="$(grep -vc '^#' "$out" || true)"
  echo "MANIFEST_SHA256=$msum"
  echo "MANIFEST_WRITTEN=$out entries=$n kind=$kind commit=$commit tree=$tree relver=$relver status=FROZEN"
}

tmpdir="$(mktemp -d /tmp/lj3_m12s2_manifest.XXXXXX)" || fail "mktemp failed"
trap 'rm -rf "$tmpdir"' EXIT HUP INT TERM
body="$tmpdir/body"
case "$mode" in
  baseline)
    [ -d "$src" ] || fail "missing baseline root: $src"
    git -C "$src" cat-file -e "$BASE_COMMIT_PIN^{commit}" 2>/dev/null ||
      fail "baseline commit not present: $BASE_COMMIT_PIN"
    got_tree="$(git -C "$src" rev-parse "$BASE_COMMIT_PIN^{tree}")" ||
      fail "cannot resolve baseline tree"
    [ "$got_tree" = "$BASE_TREE_PIN" ] || fail "baseline tree mismatch: $got_tree"
    got_epoch="$(git -C "$src" show -s --format=%ct "$BASE_COMMIT_PIN")" ||
      fail "cannot read baseline epoch"
    [ "$got_epoch" = "$BASE_RELVER_PIN" ] || fail "baseline epoch mismatch: $got_epoch"
    hash_commit_to_manifest_body "$src" "$BASE_COMMIT_PIN" "$body" ||
      fail "baseline hash failed"
    write_frozen "$src" "$BASE_COMMIT_PIN" "$BASE_TREE_PIN" "$BASE_RELVER_PIN" \
      BASELINE_CONTROL "" "$body" "$out"
    ;;
  oracle)
    [ -d "$src" ] || fail "missing oracle root: $src"
    git -C "$src" cat-file -e "$ORACLE_COMMIT_PIN^{commit}" 2>/dev/null ||
      fail "oracle commit not present: $ORACLE_COMMIT_PIN"
    got_tree="$(git -C "$src" rev-parse "$ORACLE_COMMIT_PIN^{tree}")" ||
      fail "cannot resolve oracle tree"
    [ "$got_tree" = "$ORACLE_TREE_PIN" ] || fail "oracle tree mismatch: $got_tree"
    got_epoch="$(git -C "$src" show -s --format=%ct "$ORACLE_COMMIT_PIN")" ||
      fail "cannot read oracle epoch"
    [ "$got_epoch" = "$ORACLE_RELVER_PIN" ] || fail "oracle epoch mismatch: $got_epoch"
    hash_commit_to_manifest_body "$src" "$ORACLE_COMMIT_PIN" "$body" ||
      fail "oracle hash failed"
    write_frozen "$src" "$ORACLE_COMMIT_PIN" "$ORACLE_TREE_PIN" "$ORACLE_RELVER_PIN" \
      OFFICIAL_ORACLE_SOURCE "" "$body" "$out"
    ;;
  candidate-pending)
    # Pending scaffold only: never accepted by strict candidate manifest checks.
    tmp="$out.tmp"
    {
      echo "# M12-S2 verifier-owned manifest v1"
      echo "# KIND=CANDIDATE"
      echo "# COMMIT=<PENDING_FREEZE>"
      echo "# TREE=<PENDING_FREEZE>"
      echo "# RELVER=<PENDING_FREEZE>"
      echo "# BASE_COMMIT=$BASE_COMMIT_PIN"
      echo "# BASE_TREE=$BASE_TREE_PIN"
      echo "# BASE_PIN=$BASE_COMMIT_PIN"
      echo "# BASE_TREE_PIN=$BASE_TREE_PIN"
      echo "# STATUS=PENDING_FREEZE"
      echo "<PENDING_FREEZE>  candidate-manifest-not-frozen"
    } > "$tmp" || fail "cannot write pending manifest"
    mkdir -p "$(dirname "$out")" || fail "cannot create output directory"
    mv "$tmp" "$out" || fail "cannot write pending manifest: $out"
    echo "MANIFEST_WRITTEN=$out entries=1 kind=CANDIDATE status=PENDING_FREEZE"
    ;;
  candidate-frozen)
    [ -d "$src" ] || fail "missing candidate root: $src"
    [ -d "$src/.git" ] || [ -f "$src/.git" ] || fail "candidate-frozen requires git worktree: $src"
    [ "$base" = "$BASE_COMMIT_PIN" ] || fail "base commit not pinned $BASE_COMMIT_PIN: $base"
    got_base_tree="$(git -C "$src" rev-parse "$base^{tree}" 2>/dev/null)" ||
      fail "cannot resolve base commit: $base"
    [ "$got_base_tree" = "$BASE_TREE_PIN" ] || fail "base tree not pinned $BASE_TREE_PIN: $got_base_tree"
    [ -n "$commit" ] && [ -n "$tree" ] && [ -n "$relver" ] || fail "empty candidate pin"
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || fail "malformed candidate commit: $commit"
    [[ "$tree" =~ ^[0-9a-f]{40}$ ]] || fail "malformed candidate tree: $tree"
    [[ "$relver" =~ ^[0-9]+$ ]] || fail "relver must be numeric: $relver"
    [ -z "$(git -C "$src" status --porcelain)" ] || fail "candidate worktree is dirty"
    got_head="$(git -C "$src" rev-parse HEAD)" || fail "cannot read candidate HEAD"
    [ "$got_head" = "$commit" ] || fail "candidate HEAD mismatch: got=$got_head want=$commit"
    got_tree="$(git -C "$src" rev-parse "$commit^{tree}" 2>/dev/null)" ||
      fail "cannot resolve candidate commit tree"
    [ "$got_tree" = "$tree" ] || fail "candidate tree mismatch: got=$got_tree want=$tree"
    got_epoch="$(git -C "$src" show -s --format=%ct "$commit")" ||
      fail "cannot read candidate commit epoch"
    # Frozen M12-S2 candidate relver is the pinned base commit epoch
    # 1798603470 (materialized numeric .relver; candidate commit timestamp is
    # intentionally not substituted). Accept either the pinned base relver or
    # the candidate commit epoch, never an arbitrary value.
    if [ "$relver" != "$BASE_RELVER_PIN" ] && [ "$relver" != "$got_epoch" ]; then
      fail "candidate relver is neither pinned base relver $BASE_RELVER_PIN nor commit epoch $got_epoch: got=$relver"
    fi
    [ "$commit" != "$BASE_COMMIT_PIN" ] || fail "candidate commit equals pinned base"
    [ "$tree" != "$BASE_TREE_PIN" ] || fail "candidate tree equals pinned base tree"
    hash_commit_to_manifest_body "$src" "$commit" "$body" ||
      fail "candidate hash failed"
    extra="# BASE_COMMIT=$base
# BASE_TREE=$got_base_tree
# BASE_PIN=$BASE_COMMIT_PIN
# BASE_TREE_PIN=$BASE_TREE_PIN"
    write_frozen "$src" "$commit" "$tree" "$relver" CANDIDATE "$extra" "$body" "$out"
    ;;
esac
exit 0
