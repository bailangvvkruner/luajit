#!/usr/bin/env bash
# Read-only platform baseline policy helper for the experimental v3 tree.
# Reads v3/platform_baseline.tsv; performs no builds or mutations.
#
# Usage:
#   platform_policy.sh list
#   platform_policy.sh describe ARCH
#   platform_policy.sh is-baseline ARCH
#   platform_policy.sh is-obsolete ARCH
#   platform_policy.sh capabilities
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
MANIFEST="$ROOT/v3/platform_baseline.tsv"

if [ ! -f "$MANIFEST" ]; then
  echo "platform_policy: missing manifest: $MANIFEST" >&2
  exit 2
fi

field() { # line index(1-based)
  printf '%s\n' "$1" | cut -f"$2"
}

find_row() { # arch
  local arch="$1" line id token
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    token="$(field "$line" 2)"
    if [ "$token" = "$arch" ]; then
      printf '%s\n' "$line"
      return 0
    fi
  done < "$MANIFEST"
  return 1
}

status_of() { # arch
  local row
  row="$(find_row "$1" || true)"
  [ -n "$row" ] || return 1
  field "$row" 3
}

cmd="${1:-}"
case "$cmd" in
  list)
    if [ "$#" -ne 1 ]; then echo "usage: platform_policy.sh list" >&2; exit 2; fi
    echo "id	arch_token	policy_status	implemented	backend	required_features"
    while IFS= read -r line; do
      case "$line" in ''|'#'*) continue ;; esac
      printf '%s\n' "$line" | cut -f1-6
    done < "$MANIFEST"
    ;;
  describe)
    if [ "$#" -ne 2 ]; then echo "usage: platform_policy.sh describe ARCH" >&2; exit 2; fi
    row="$(find_row "$2" || true)"
    if [ -z "$row" ]; then
      echo "platform_policy: unknown target '$2'" >&2
      exit 1
    fi
    printf '%s\n' "$row"
    ;;
  is-baseline)
    if [ "$#" -ne 2 ]; then echo "usage: platform_policy.sh is-baseline ARCH" >&2; exit 2; fi
    st="$(status_of "$2" || true)"
    case "$st" in
      baseline_planned|baseline_provisional|baseline_active) exit 0 ;;
      '') echo "platform_policy: unknown target '$2'" >&2; exit 2 ;;
      *) exit 1 ;;
    esac
    ;;
  is-obsolete)
    if [ "$#" -ne 2 ]; then echo "usage: platform_policy.sh is-obsolete ARCH" >&2; exit 2; fi
    st="$(status_of "$2" || true)"
    case "$st" in
      deprecated_by_policy) exit 0 ;;
      '') echo "platform_policy: unknown target '$2'" >&2; exit 2 ;;
      *) exit 1 ;;
    esac
    ;;
  capabilities)
    if [ "$#" -ne 1 ]; then echo "usage: platform_policy.sh capabilities" >&2; exit 2; fi
    echo "policy: experimental_v3_platform_baseline"
    echo "baseline_targets: x64-v3 arm64-crypto rv64-rva23"
    echo "implemented_baseline_targets: none"
    echo "buildable_bootstrap_targets: x64 arm64"
    echo "obsolete_rejected_by_default: x86 arm ppc mips mips64"
    echo "obsolete_override_env: LUAJIT_ALLOW_OBSOLETE_TARGET=1"
    echo "note: obsolete backend files remain until a later removal stage"
    ;;
  -h|--help)
    sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
    ;;
  *)
    echo "usage: platform_policy.sh {list|describe ARCH|is-baseline ARCH|is-obsolete ARCH|capabilities}" >&2
    exit 2
    ;;
esac
