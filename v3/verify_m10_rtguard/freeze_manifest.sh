#!/usr/bin/env bash
# Verifier-owned manifest freezer for CP5 #2 (M10) harness.
# Does NOT edit candidate source and never accepts worktree-only untracked
# production files. All manifests are derived from tracked paths only.
set -u

fail() { echo "FAIL cp5_freeze_manifest $*" >&2; exit 1; }

usage() {
  echo "usage: $0 baseline|oracle <git-worktree> <out-manifest>" >&2
  echo "       $0 candidate-pending <base-commit> <out-manifest>" >&2
  echo "       $0 candidate-frozen <git-worktree> <base-commit> <commit> <tree> <relver> <out-manifest>" >&2
  exit 2
}

mode="${1:-}"
case "$mode" in
  baseline|oracle)
    [ "$#" -eq 3 ] || usage
    src="$2"; out="$3"
    ;;
  candidate-pending)
    [ "$#" -eq 3 ] || usage
    src="$2"; out="$3"
    ;;
  candidate-frozen)
    [ "$#" -eq 7 ] || usage
    src="$2"; base="$3"; commit="$4"; tree="$5"; relver="$6"; out="$7"
    ;;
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
    v3/verify_m10/*) return 0 ;;
    v3/verify_m10_rtguard/*) return 0 ;;
    v3/docs/XI_SSA_M10_PROOF.md) return 0 ;;
    v3/docs/XI_SSA_M10_RTGUARD_PROOF.md) return 0 ;;
    test/v3/xi_ssa_m10_diff.lua) return 0 ;;
  esac
  return 1
}

case "$mode" in
  baseline)
    root="$src"
    [ -d "$root/.git" ] || [ -f "$root/.git" ] || fail "not a git worktree: $root"
    commit="$(git -C "$root" rev-parse HEAD)" || fail "cannot read HEAD"
    tree="$(git -C "$root" rev-parse HEAD^{tree})" || fail "cannot read tree"
    relver="$(git -C "$root" show -s --format=%ct "$commit")" || fail "cannot read commit epoch"
    kind="BASELINE_CONTROL"
    status="FROZEN"
    ;;
  oracle)
    root="$src"
    [ -d "$root/.git" ] || [ -f "$root/.git" ] || fail "not a git worktree: $root"
    commit="$(git -C "$root" rev-parse HEAD)" || fail "cannot read HEAD"
    tree="$(git -C "$root" rev-parse HEAD^{tree})" || fail "cannot read tree"
    relver="$(git -C "$root" show -s --format=%ct "$commit")" || fail "cannot read commit epoch"
    kind="OFFICIAL_ORACLE_SOURCE"
    status="FROZEN"
    ;;
  candidate-pending)
    script_top="$(cd "$(dirname "$0")/../.." && pwd)"
    root="$(git -C "$script_top" rev-parse --show-toplevel 2>/dev/null)" || fail "base repo not found: $script_top"
    commit="$(git -C "$root" rev-parse "$src^{commit}" 2>/dev/null)" || fail "cannot resolve base commit: $src"
    tree="$(git -C "$root" rev-parse "$commit^{tree}")" || fail "cannot read base tree"
    base_tree="$tree"
    relver="$(git -C "$root" show -s --format=%ct "$commit")" || fail "cannot read base epoch"
    kind="CANDIDATE"
    status="PENDING_FREEZE"
    ;;
  candidate-frozen)
    root="$src"
    [ -d "$root" ] || fail "missing candidate root: $root"
    [ -f "$root/src/lj_xi_jit.c" ] || fail "candidate root lacks src/lj_xi_jit.c: $root"
    base_tree="$(git -C "$root" rev-parse "$base^{tree}" 2>/dev/null)" || fail "cannot resolve base commit: $base"
    [ -n "$base_tree" ] || fail "empty base tree"
    [ "$base" = "a7dbb4cae7afc914797cf0b51b96f325f33d1493" ] || fail "base commit is not pinned a7dbb4ca: $base"
    [ "$base_tree" = "c080ad9cb3fbd5cd381919204eec5d463eff6435" ] || fail "base tree is not pinned c080ad9c: $base_tree"
    [ -d "$root/.git" ] || [ -f "$root/.git" ] || fail "candidate-frozen requires git worktree: $root"
    [ -z "$(git -C "$root" status --porcelain)" ] || fail "candidate worktree is dirty"
    [ "$(git -C "$root" rev-parse HEAD)" = "$commit" ] || fail "candidate HEAD does not match $commit"
    [ "$(git -C "$root" rev-parse HEAD^{tree})" = "$tree" ] || fail "candidate tree does not match $tree"
    [[ "$relver" =~ ^[0-9]+$ ]] || fail "relver must be numeric: $relver"
    kind="CANDIDATE"
    status="FROZEN"
    ;;
esac

tmp="$(mktemp "/tmp/lj3_cp5_manifest.XXXXXX")" || fail "mktemp failed"
trap 'rm -f "$tmp"' EXIT

{
  echo "# CP5-M10 verifier-owned manifest v1"
  echo "# KIND=$kind"
  echo "# COMMIT=$commit"
  echo "# TREE=$tree"
  echo "# RELVER=$relver"
  if [ "$mode" = "candidate-pending" ] || [ "$mode" = "candidate-frozen" ]; then
    if [ "$mode" = "candidate-frozen" ]; then
      echo "# BASE_COMMIT=$base"
    else
      echo "# BASE_COMMIT=$commit"
    fi
    echo "# BASE_TREE=$base_tree"
    if [ "$mode" = "candidate-frozen" ]; then
      echo "# BASE_PIN=a7dbb4cae7afc914797cf0b51b96f325f33d1493"
      echo "# BASE_TREE_PIN=c080ad9cb3fbd5cd381919204eec5d463eff6435"
    else
      echo "# BASE_PIN=a7dbb4cae7afc914797cf0b51b96f325f33d1493"
      echo "# BASE_TREE_PIN=c080ad9cb3fbd5cd381919204eec5d463eff6435"
    fi
  fi
  echo "# STATUS=$status"
} > "$tmp"

n=0
if [ "$mode" = "candidate-pending" ]; then
  git -C "$root" ls-tree -r --name-only "$commit" | LC_ALL=C sort > "$tmp.paths" ||
    fail "cannot list base paths"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if is_excluded "$p"; then continue; fi
    printf '<PENDING_FREEZE>  %s\n' "$p" >> "$tmp"
    n=$((n + 1))
  done < "$tmp.paths"
  rm -f "$tmp.paths"
else
  git -C "$root" ls-files -z | while IFS= read -r -d '' p; do
    if is_excluded "$p"; then continue; fi
    [ -f "$root/$p" ] || fail "tracked path missing in worktree: $p"
    sum="$(sha256sum "$root/$p" | awk '{print $1}')" || fail "sha256sum failed: $p"
    printf '%s  %s\n' "$sum" "$p"
  done | LC_ALL=C sort -k2 > "$tmp.body" || fail "manifest hashing failed"
  cat "$tmp.body" >> "$tmp"
  n="$(wc -l < "$tmp.body" | tr -d ' ')"
  rm -f "$tmp.body"
fi
[ "$n" -gt 0 ] || fail "manifest has no entries"

mkdir -p "$(dirname "$out")" || fail "cannot create output dir"
mv "$tmp" "$out" || fail "cannot write manifest: $out"
if [ "$status" = "FROZEN" ]; then
  msum="$(sha256sum "$out" | awk '{print $1}')" || fail "sha256sum manifest failed"
  printf '%s  %s\n' "$msum" "$(basename "$out")" > "$out.sha256" ||
    fail "cannot write manifest sidecar"
  echo "MANIFEST_SHA256=$msum"
fi
echo "MANIFEST_WRITTEN=$out entries=$n kind=$kind commit=$commit tree=$tree relver=$relver status=$status"
