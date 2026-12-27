#!/usr/bin/env bash
# Read-only platform baseline policy helper for the experimental v3 tree.
# Reads v3/platform_baseline.tsv; performs no builds or mutations.
# Stage C capability probes only report compiler/CPU/prerequisite facts and
# always keep baseline capabilities planned/unimplemented (implemented=0);
# they never claim runtime, JIT or backend support.
#
# Usage:
#   platform_policy.sh list
#   platform_policy.sh describe ARCH
#   platform_policy.sh is-baseline ARCH
#   platform_policy.sh is-obsolete ARCH
#   platform_policy.sh capabilities
#   platform_policy.sh capability CAPABILITY_OR_TARGET
#   platform_policy.sh expect-unimplemented TARGET
#   platform_policy.sh probe TARGET
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
MANIFEST="$ROOT/v3/platform_baseline.tsv"

if [ ! -f "$MANIFEST" ]; then
  echo "platform_policy: missing manifest: $MANIFEST" >&2
  exit 2
fi

split_tab_fields() { # line -> SPLIT_FIELDS array (preserves empty fields)
  SPLIT_FIELDS=()
  local rest="$1" tab=$'\t' idx=0
  while :; do
    case "$rest" in
      *"$tab"*)
        SPLIT_FIELDS[$idx]="${rest%%"$tab"*}"
        rest="${rest#*"$tab"}"
        idx=$((idx + 1))
        ;;
      *)
        SPLIT_FIELDS[$idx]="$rest"
        break
        ;;
    esac
  done
}

validate_manifest() {
  local line trimmed id arch status impl cid cstatus cimpl probe lineno=0
  local header_found=0 data_rows=0 errors=0 ntabs no_tabs i
  local seen_id="|" seen_arch="|" seen_cid="|"
  local expected_header=$'#   id\tarch_token\tpolicy_status\timplemented\tbackend\trequired_features\tnotes\tcapability_id\tcapability_status\tcapability_implemented\tprobe'
  local -a v=()

  verr() {
    echo "platform_policy: invalid manifest line $lineno: $1" >&2
    errors=$((errors + 1))
  }

  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    trimmed="$(trim "$line")"
    case "$trimmed" in
      '') continue ;;
      '#'*)
        if [ "$line" = "$expected_header" ]; then header_found=1; fi
        continue
        ;;
    esac
    data_rows=$((data_rows + 1))
    no_tabs="${line//$'\t'/}"
    ntabs=$(( ${#line} - ${#no_tabs} ))
    if [ "$ntabs" -ne 10 ]; then
      verr "expected 11 tab-separated fields, got $((ntabs + 1))"
      continue
    fi
    split_tab_fields "$line"
    v=()
    for i in 0 1 2 3 4 5 6 7 8 9 10; do
      v[$i]="$(trim "${SPLIT_FIELDS[$i]:-}")"
    done
    id="${v[0]}"; arch="${v[1]}"; status="${v[2]}"; impl="${v[3]}"
    cid="${v[7]}"; cstatus="${v[8]}"; cimpl="${v[9]}"; probe="${v[10]}"

    [ -n "$id" ] || verr "empty id"
    [ -n "$arch" ] || verr "empty arch_token"
    case "$status" in
      baseline_planned|baseline_provisional|baseline_active|deprecated_by_policy) ;;
      *) verr "invalid policy_status \"$status\"" ;;
    esac
    case "$impl" in
      ''|*[!0-9]*) verr "invalid implemented value \"$impl\"" ;;
    esac
    case "$cimpl" in
      ''|*[!0-9]*) verr "invalid capability_implemented value \"$cimpl\"" ;;
    esac
    [ -n "$cid" ] || verr "empty capability_id"
    case "$cstatus" in
      planned_unimplemented|not_applicable|implemented) ;;
      *) verr "invalid capability_status \"$cstatus\"" ;;
    esac
    [ -n "$probe" ] || verr "empty probe"

    if [ -n "$id" ]; then
      case "$seen_id" in
        *"|$id|"*) verr "duplicate id \"$id\"" ;;
        *) seen_id="${seen_id}${id}|" ;;
      esac
    fi
    if [ -n "$arch" ]; then
      case "$seen_arch" in
        *"|$arch|"*) verr "duplicate arch_token \"$arch\"" ;;
        *) seen_arch="${seen_arch}${arch}|" ;;
      esac
    fi
    if [ -n "$cid" ] && [ "$cid" != "-" ]; then
      case "$seen_cid" in
        *"|$cid|"*) verr "duplicate capability_id \"$cid\"" ;;
        *) seen_cid="${seen_cid}${cid}|" ;;
      esac
    fi

    case "$status" in
      baseline_*)
        [ "$cid" != "-" ] || verr "baseline row must define capability_id"
        [ "$cstatus" != "not_applicable" ] || verr "baseline row cannot have capability_status=not_applicable"
        [ "$probe" != "none" ] || verr "baseline row must define probe"
        if [ "$status" = "baseline_planned" ] || [ "$status" = "baseline_provisional" ]; then
          [ "$impl" = "0" ] || verr "policy_status $status requires implemented=0, got $impl"
        fi
        ;;
      deprecated_by_policy)
        [ "$cid" = "-" ] || verr "obsolete row capability_id must be \"-\""
        [ "$cstatus" = "not_applicable" ] || verr "obsolete row capability_status must be not_applicable"
        [ "$cimpl" = "0" ] || verr "obsolete row capability_implemented must be 0"
        [ "$impl" = "0" ] || verr "obsolete row implemented must be 0"
        [ "$probe" = "none" ] || verr "obsolete row probe must be none"
        ;;
    esac
    if [ "$cstatus" = "planned_unimplemented" ]; then
      [ "$cid" != "-" ] || verr "planned_unimplemented row must define capability_id"
      [ "$impl" = "0" ] || verr "planned_unimplemented requires implemented=0, got $impl"
      [ "$cimpl" = "0" ] || verr "planned_unimplemented requires capability_implemented=0, got $cimpl"
    fi
    if [ "$cstatus" = "not_applicable" ]; then
      [ "$cid" = "-" ] || verr "capability_status=not_applicable requires capability_id \"-\""
      [ "$cimpl" = "0" ] || verr "capability_status=not_applicable requires capability_implemented=0"
    fi
    if [ "$cstatus" = "implemented" ]; then
      [ "$cid" != "-" ] || verr "capability_status=implemented requires capability_id"
      [ "$cimpl" != "0" ] || verr "capability_status=implemented requires capability_implemented!=0"
      [ "$impl" != "0" ] || verr "capability_status=implemented requires implemented!=0"
    fi
  done < "$MANIFEST"

  if [ "$header_found" -ne 1 ]; then
    echo "platform_policy: invalid manifest: missing or malformed 11-field header" >&2
    errors=$((errors + 1))
  fi
  if [ "$data_rows" -eq 0 ]; then
    echo "platform_policy: invalid manifest: no data rows" >&2
    errors=$((errors + 1))
  fi
  if [ "$errors" -gt 0 ]; then
    echo "platform_policy: manifest schema validation failed ($errors error(s)): $MANIFEST" >&2
    return 1
  fi
  return 0
}

field() { # line index(1-based)
  local line="$1" idx="$2"
  split_tab_fields "$line"
  printf '%s\n' "${SPLIT_FIELDS[$((idx - 1))]:-}"
}

manifest_skip_line() { # line
  local trimmed
  trimmed="$(trim "$1")"
  case "$trimmed" in ''|'#'*) return 0 ;; esac
  return 1
}

find_row() { # arch token
  local arch="$1" line token
  while IFS= read -r line; do
    if manifest_skip_line "$line"; then continue; fi
    token="$(trim "$(field "$line" 2)")"
    if [ "$token" = "$arch" ]; then
      printf '%s\n' "$line"
      return 0
    fi
  done < "$MANIFEST"
  return 1
}

find_capability_row() { # capability_id | target_id | arch_token
  local key="$1" line cid
  while IFS= read -r line; do
    if manifest_skip_line "$line"; then continue; fi
    cid="$(trim "$(field "$line" 8)")"
    case "$cid" in ''|-) continue ;; esac
    if [ "$cid" = "$key" ] || [ "$(trim "$(field "$line" 1)")" = "$key" ] || [ "$(trim "$(field "$line" 2)")" = "$key" ]; then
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
  trim "$(field "$row" 3)"
}

trim() {
  local s="${1:-}"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

manifest_list() { # baseline | implemented_baseline | obsolete | capability_implemented
  local kind="$1" line trimmed id status impl cid cimpl emit out="" seen="|"
  while IFS= read -r line || [ -n "$line" ]; do
    trimmed="$(trim "$line")"
    case "$trimmed" in ''|'#'*) continue ;; esac
    id="$(trim "$(field "$line" 1)")"
    status="$(trim "$(field "$line" 3)")"
    impl="$(trim "$(field "$line" 4)")"
    cid="$(trim "$(field "$line" 8)")"
    cimpl="$(trim "$(field "$line" 10)")"
    emit=0
    case "$kind" in
      baseline)
        [ -n "$id" ] || continue
        case "$status" in baseline_*) emit=1 ;; esac
        ;;
      implemented_baseline)
        [ -n "$id" ] && [ -n "$impl" ] && [ "$impl" != "0" ] || continue
        case "$status" in baseline_*) emit=1 ;; esac
        ;;
      obsolete)
        [ -n "$id" ] && [ "$status" = "deprecated_by_policy" ] && emit=1
        ;;
      capability_implemented)
        [ -n "$id" ] && [ -n "$cid" ] && [ "$cid" != "-" ] && [ -n "$cimpl" ] && [ "$cimpl" != "0" ] && emit=1
        ;;
    esac
    if [ "$emit" -eq 1 ]; then
      case "$seen" in
        *"|$id|"*) ;;
        *)
          seen="${seen}${id}|"
          if [ -n "$out" ]; then out="$out $id"; else out="$id"; fi
          ;;
      esac
    fi
  done < "$MANIFEST"
  printf '%s\n' "$out"
}

list_or_none() { # whitespace-separated list
  if [ -n "$1" ]; then printf '%s\n' "$1"; else printf 'none\n'; fi
}

find_cc_command() { # candidate...
  local cand first
  for cand in "$@"; do
    first="${cand%% *}"
    if command -v "$first" >/dev/null 2>&1; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

probe_preprocess() { # cc_string flags...
  local cc_str="$1"; shift
  local -a cmd=()
  read -r -a cmd <<< "$cc_str" || return 1
  [ "${#cmd[@]}" -gt 0 ] || return 1
  command -v "${cmd[0]}" >/dev/null 2>&1 || return 1
  if command -v timeout >/dev/null 2>&1; then
    printf '' | timeout 10 "${cmd[@]}" "$@" -dM -E -x c - 2>/dev/null
  else
    printf '' | "${cmd[@]}" "$@" -dM -E -x c - 2>/dev/null
  fi
}

cpu_flags_line() {
  [ -r /proc/cpuinfo ] || return 1
  awk -F: '/^[[:space:]]*(flags|Features)[[:space:]]*:/ { sub(/^[ \t]+/, "", $2); print $2; exit }' /proc/cpuinfo 2>/dev/null
}

probe_header() { # row probe_kind
  local row="$1" kind="$2" cstatus status_disp
  cstatus="$(field "$row" 9)"
  case "$cstatus" in
    planned_unimplemented) status_disp="planned/unimplemented" ;;
    *) status_disp="$cstatus" ;;
  esac
  echo "capability_id=$(field "$row" 8)"
  echo "target_id=$(field "$row" 1)"
  echo "arch_token=$(field "$row" 2)"
  echo "capability_status=$cstatus"
  echo "status=$status_disp"
  echo "implemented=$(field "$row" 10)"
  echo "target_implemented=$(field "$row" 4)"
  echo "backend=$(field "$row" 5)"
  echo "required_features=$(field "$row" 6)"
  echo "probe_kind=$kind"
  echo "runtime_support=no"
  echo "jit_support=no"
  echo "backend_support=no"
  echo "support_claim=none (prerequisite report only; no runtime/JIT/backend support claimed)"
}

probe_x64_v3() { # row
  local row="$1"
  local host_arch host_ok cpu_status cpu_present cpu_missing flags f tok found
  local cc_str cc_missing macros m mmiss compiler_status
  local missing prereq_status

  host_arch="$(uname -m 2>/dev/null || echo unknown)"
  host_ok=no
  case "$host_arch" in x86_64|amd64) host_ok=yes ;; esac

  cpu_present=""; cpu_missing=""
  if [ "$host_ok" != yes ]; then
    cpu_status="unavailable_non_x86_64_host"
    cpu_missing="x86_64_host"
  else
    flags="$(cpu_flags_line || true)"
    if [ -n "$flags" ]; then
      for tok in avx avx2 bmi1 bmi2 f16c fma movbe lzcnt; do
        found=0
        for f in $flags; do
          if [ "$f" = "$tok" ] || { [ "$tok" = lzcnt ] && [ "$f" = abm ]; }; then
            found=1
            break
          fi
        done
        if [ "$found" = 1 ]; then
          cpu_present="$cpu_present $tok"
        else
          cpu_missing="$cpu_missing $tok"
        fi
      done
      if [ -z "$(trim "$cpu_missing")" ]; then
        cpu_status=present
      else
        cpu_status=missing
      fi
    else
      cpu_status=unknown
      cpu_missing="cpu_flags_unavailable"
    fi
  fi

  cc_str=""
  if [ -n "${V3_PROBE_CC:-}" ]; then
    cc_str="$V3_PROBE_CC"
  elif [ -n "${CC:-}" ] && command -v "${CC%% *}" >/dev/null 2>&1; then
    cc_str="$CC"
  else
    cc_str="$(find_cc_command gcc clang cc || true)"
  fi

  compiler_status=unavailable; cc_missing="compiler"
  if [ -n "$cc_str" ]; then
    macros="$(probe_preprocess "$cc_str" -march=x86-64-v3 || true)"
    if [ -n "$macros" ] && printf '%s\n' "$macros" | grep -q '^#define __x86_64__ 1$'; then
      mmiss=""
      for m in __AVX__ __AVX2__ __BMI__ __BMI2__ __F16C__ __FMA__ __MOVBE__ __LZCNT__; do
        printf '%s\n' "$macros" | grep -q "^#define $m 1$" || mmiss="$mmiss $m"
      done
      if [ -z "$(trim "$mmiss")" ]; then
        compiler_status=present; cc_missing=""
      else
        compiler_status=partial; cc_missing="compiler_macros:$mmiss"
      fi
    else
      compiler_status=missing; cc_missing="compiler_x86_64_v3_flag_or_target"
    fi
  fi

  missing=""
  if [ "$host_ok" != yes ]; then missing="$missing x86_64_host"; fi
  if [ "$cpu_status" != present ] && [ "$cpu_status" != unavailable_non_x86_64_host ]; then
    missing="$missing ${cpu_missing:-x64_cpu_prereq}"
  fi
  if [ "$compiler_status" != present ]; then missing="$missing ${cc_missing:-compiler}"; fi
  missing="$(trim "$missing")"
  [ -n "$missing" ] || missing=none
  if [ "$host_ok" = yes ] && [ "$cpu_status" = present ] && [ "$compiler_status" = present ]; then
    prereq_status=present
  else
    prereq_status=missing
  fi

  probe_header "$row" x64_v3_prerequisite
  echo "host_arch=$host_arch"
  echo "host_arch_ok=$host_ok"
  echo "compiler_command=$(trim "$cc_str")"
  echo "compiler_prereq=$compiler_status"
  echo "compiler_missing=$(trim "$cc_missing")"
  echo "cpu_prereq=$cpu_status"
  echo "cpu_features_present=$(trim "$cpu_present")"
  echo "cpu_features_missing=$(trim "$cpu_missing")"
  echo "prereq_status=$prereq_status"
  echo "missing=$missing"
  echo "note=prerequisite facts only; x64-v3 capability is planned/unimplemented (implemented=0); existing x64 bootstrap remains legacy x86-64"
}

probe_arm64_crypto() { # row
  local row="$1"
  local host_arch host_ok cpu_status cpu_present cpu_missing flags f tok found
  local cc_str cc_missing macros m mmiss compiler_status
  local backend_file dynasm_file missing prereq_status

  host_arch="$(uname -m 2>/dev/null || echo unknown)"
  host_ok=no
  case "$host_arch" in aarch64|arm64) host_ok=yes ;; esac

  cpu_present=""; cpu_missing=""
  if [ "$host_ok" != yes ]; then
    cpu_status="unavailable_non_aarch64_host"
    cpu_missing="aarch64_host"
  else
    flags="$(cpu_flags_line || true)"
    if [ -n "$flags" ]; then
      for tok in aes sha1 sha2 pmull; do
        found=0
        for f in $flags; do
          if [ "$f" = "$tok" ]; then
            found=1
            break
          fi
        done
        if [ "$found" = 1 ]; then
          cpu_present="$cpu_present $tok"
        else
          cpu_missing="$cpu_missing $tok"
        fi
      done
      if [ -z "$(trim "$cpu_missing")" ]; then
        cpu_status=present
      else
        cpu_status=missing
      fi
    else
      cpu_status=unknown
      cpu_missing="cpu_features_unavailable"
    fi
  fi

  cc_str=""
  if [ -n "${V3_PROBE_ARM64_CC:-}" ]; then
    cc_str="$V3_PROBE_ARM64_CC"
  else
    cc_str="$(find_cc_command aarch64-linux-gnu-gcc aarch64-linux-musl-gcc \
      "clang --target=aarch64-linux-gnu" || true)"
  fi

  compiler_status=unavailable; cc_missing="arm64_compiler"
  macros=""
  if [ -n "$cc_str" ]; then
    macros="$(probe_preprocess "$cc_str" -march=armv8-a+crypto || true)"
    if [ -n "$macros" ] && printf '%s\n' "$macros" | grep -q '^#define __aarch64__ 1$'; then
      mmiss=""
      for m in __ARM_FEATURE_CRYPTO __ARM_FEATURE_AES __ARM_FEATURE_SHA2 __ARM_FEATURE_PMULL; do
        printf '%s\n' "$macros" | grep -q "^#define $m 1$" || mmiss="$mmiss $m"
      done
      if printf '%s\n' "$macros" | grep -qE '^#define __ARM_FEATURE_(CRYPTO|AES) 1$'; then
        if [ -z "$(trim "$mmiss")" ]; then
          compiler_status=present; cc_missing=""
        else
          compiler_status=partial; cc_missing="compiler_macros:$mmiss"
        fi
      else
        compiler_status=missing; cc_missing="compiler_crypto_feature_macro"
      fi
    else
      compiler_status=missing; cc_missing="compiler_aarch64_crypto_flag_or_target"
    fi
  fi

  backend_file=absent
  [ -f "$ROOT/src/vm_arm64.dasc" ] && backend_file=present
  dynasm_file=absent
  [ -f "$ROOT/dynasm/dasm_arm64.lua" ] && dynasm_file=present

  missing=""
  if [ "$host_ok" != yes ]; then missing="$missing aarch64_host"; fi
  if [ "$cpu_status" != present ] && [ "$cpu_status" != unavailable_non_aarch64_host ]; then
    missing="$missing ${cpu_missing:-arm64_crypto_cpu_prereq}"
  fi
  if [ "$compiler_status" != present ]; then missing="$missing ${cc_missing:-arm64_compiler}"; fi
  missing="$missing arm64_crypto_feature_detection arm64_crypto_codegen"
  missing="$(trim "$missing")"
  if [ "$host_ok" = yes ] && [ "$cpu_status" = present ] && [ "$compiler_status" = present ]; then
    prereq_status=present
  else
    prereq_status=missing
  fi

  probe_header "$row" arm64_crypto_placeholder
  echo "host_arch=$host_arch"
  echo "host_arch_ok=$host_ok"
  echo "compiler_command=$(trim "$cc_str")"
  echo "compiler_prereq=$compiler_status"
  echo "compiler_crypto_macros=$(printf '%s\n' "$macros" | grep -E '^#define __ARM_FEATURE_(CRYPTO|AES|SHA1|SHA2|PMULL) 1$' | awk '{print $2}' | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
  echo "compiler_missing=$(trim "$cc_missing")"
  echo "cpu_prereq=$cpu_status"
  echo "cpu_features_present=$(trim "$cpu_present")"
  echo "cpu_features_missing=$(trim "$cpu_missing")"
  echo "backend_file=$backend_file"
  echo "dynasm_arm64=$dynasm_file"
  echo "crypto_feature_detection=absent"
  echo "crypto_codegen=absent"
  echo "prereq_status=$prereq_status"
  echo "missing=$missing"
  echo "note=placeholder probe only; ARM64 Crypto feature detection/codegen is planned/unimplemented (implemented=0); existing vm_arm64.dasc is provisional ARMv8 bootstrap without Crypto"
}

probe_rv64_rva23() { # row
  local row="$1"
  local host_arch host_ok cpu_status cpu_missing
  local cc_str cc_missing macros compiler_status
  local target_id backend_file dynasm_file missing prereq_status

  host_arch="$(uname -m 2>/dev/null || echo unknown)"
  host_ok=no
  case "$host_arch" in riscv64) host_ok=yes ;; esac
  if [ "$host_ok" = yes ]; then
    cpu_status=not_evaluated_placeholder
    cpu_missing=""
  else
    cpu_status=unavailable_non_riscv64_host
    cpu_missing="riscv64_host"
  fi

  cc_str=""
  if [ -n "${V3_PROBE_RV64_CC:-}" ]; then
    cc_str="$V3_PROBE_RV64_CC"
  else
    cc_str="$(find_cc_command riscv64-linux-gnu-gcc riscv64-unknown-linux-gnu-gcc \
      "clang --target=riscv64-linux-gnu" || true)"
  fi

  compiler_status=unavailable; cc_missing="rv64_compiler"
  if [ -n "$cc_str" ]; then
    macros="$(probe_preprocess "$cc_str" -march=rv64gc || true)"
    if [ -n "$macros" ] &&
       printf '%s\n' "$macros" | grep -q '^#define __riscv 1$' &&
       printf '%s\n' "$macros" | grep -q '^#define __riscv_xlen 64$'; then
      compiler_status=present; cc_missing=""
    else
      compiler_status=missing; cc_missing="compiler_rv64gc_flag_or_target"
    fi
  fi

  target_id=absent
  if grep -qE 'LUAJIT_ARCH_(RISCV64|RV64)' "$ROOT/src/lj_arch.h" 2>/dev/null; then
    target_id=present
  fi
  backend_file=absent
  [ -f "$ROOT/src/vm_rv64.dasc" ] && backend_file=present
  dynasm_file=absent
  [ -f "$ROOT/dynasm/dasm_rv64.lua" ] && dynasm_file=present

  missing=""
  if [ "$host_ok" != yes ]; then missing="$missing riscv64_host"; fi
  if [ "$compiler_status" != present ]; then missing="$missing ${cc_missing:-rv64_compiler}"; fi
  missing="$missing rv64_target_id rv64_vm_backend rv64_dynasm rv64_emitter_assembler rv64_jit_feature_detection"
  missing="$(trim "$missing")"
  prereq_status=missing

  probe_header "$row" rv64_rva23_unimplemented
  echo "host_arch=$host_arch"
  echo "host_arch_ok=$host_ok"
  echo "compiler_command=$(trim "$cc_str")"
  echo "compiler_prereq=$compiler_status"
  echo "compiler_missing=$(trim "$cc_missing")"
  echo "compiler_rva23_profile_flags=not_verified"
  echo "cpu_prereq=$cpu_status"
  echo "cpu_features_missing=$(trim "$cpu_missing")"
  echo "target_id_defined=$target_id"
  echo "backend_file=$backend_file"
  echo "dynasm_rv64=$dynasm_file"
  echo "jit_feature_detection=absent"
  echo "prereq_status=$prereq_status"
  echo "missing=$missing"
  echo "selection_result=EXPECTED-UNIMPLEMENTED"
  echo "note=no target ID, VM backend, DynASM module, emitter/assembler or JIT feature detection; rv64-rva23 is planned/unimplemented (implemented=0) and must fail honestly if selected"
}

validate_manifest || {
  echo "platform_policy: refusing to use malformed manifest: $MANIFEST" >&2
  exit 2
}

cmd="${1:-}"
case "$cmd" in
  list)
    if [ "$#" -ne 1 ]; then echo "usage: platform_policy.sh list" >&2; exit 2; fi
    echo "id	arch_token	policy_status	implemented	backend	required_features"
    while IFS= read -r line; do
      if manifest_skip_line "$line"; then continue; fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$(field "$line" 1)" "$(field "$line" 2)" "$(field "$line" 3)" \
        "$(field "$line" 4)" "$(field "$line" 5)" "$(field "$line" 6)"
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
    baseline_list="$(manifest_list baseline)"
    implemented_baseline_list="$(manifest_list implemented_baseline)"
    capability_implemented_list="$(manifest_list capability_implemented)"
    obsolete_list="$(manifest_list obsolete)"
    echo "policy: experimental_v3_platform_baseline"
    printf 'baseline_targets: %s\n' "$(list_or_none "$baseline_list")"
    printf 'implemented_baseline_targets: %s\n' "$(list_or_none "$implemented_baseline_list")"
    printf 'capability_implemented_targets: %s\n' "$(list_or_none "$capability_implemented_list")"
    while IFS= read -r line; do
      if manifest_skip_line "$line"; then continue; fi
      cid="$(trim "$(field "$line" 8)")"
      case "$cid" in ''|-) continue ;; esac
      cstatus="$(trim "$(field "$line" 9)")"
      case "$cstatus" in planned_unimplemented) status_disp="planned/unimplemented" ;; *) status_disp="$cstatus" ;; esac
      impl="$(trim "$(field "$line" 10)")"
      [ -n "$impl" ] || impl=unknown
      probe="$(trim "$(field "$line" 11)")"
      [ -n "$probe" ] || probe=none
      echo "capability: $cid target=$(trim "$(field "$line" 1)") arch=$(trim "$(field "$line" 2)") status=$status_disp implemented=$impl probe=$probe runtime_support=no jit_support=no"
    done < "$MANIFEST"
    echo "buildable_bootstrap_targets: x64 arm64"
    printf 'obsolete_rejected_by_default: %s\n' "$(list_or_none "$obsolete_list")"
    echo "obsolete_override_env: none (LUAJIT_ALLOW_OBSOLETE_TARGET is ignored; obsolete backends were removed in Stage B)"
    echo "note: obsolete VM/DynASM/emitter/disassembler files were removed in Stage B; capability probes are read-only and do not claim runtime/JIT support"
    ;;
  capability)
    if [ "$#" -ne 2 ]; then echo "usage: platform_policy.sh capability CAPABILITY_OR_TARGET" >&2; exit 2; fi
    row="$(find_capability_row "$2" || true)"
    if [ -z "$row" ]; then
      echo "platform_policy: unknown capability/target '$2'" >&2
      exit 1
    fi
    cstatus="$(field "$row" 9)"
    case "$cstatus" in planned_unimplemented) status_disp="planned/unimplemented" ;; *) status_disp="$cstatus" ;; esac
    echo "capability_id=$(field "$row" 8)"
    echo "target_id=$(field "$row" 1)"
    echo "arch_token=$(field "$row" 2)"
    echo "capability_status=$cstatus"
    echo "status=$status_disp"
    echo "implemented=$(field "$row" 10)"
    echo "target_implemented=$(field "$row" 4)"
    echo "backend=$(field "$row" 5)"
    echo "required_features=$(field "$row" 6)"
    echo "probe=$(field "$row" 11)"
    echo "runtime_support=no"
    echo "jit_support=no"
    echo "backend_support=no"
    echo "support_claim=none (capability placeholder; no runtime/JIT/backend support claimed)"
    ;;
  expect-unimplemented)
    if [ "$#" -ne 2 ]; then echo "usage: platform_policy.sh expect-unimplemented TARGET" >&2; exit 2; fi
    row="$(find_capability_row "$2" || true)"
    if [ -z "$row" ]; then
      echo "platform_policy: unknown or non-baseline target '$2'" >&2
      exit 2
    fi
    impl="$(field "$row" 10)"
    target_impl="$(field "$row" 4)"
    cstatus="$(field "$row" 9)"
    if [ "$impl" = "0" ] && [ "$target_impl" = "0" ]; then
      case "$cstatus" in planned_unimplemented) status_disp="planned/unimplemented" ;; *) status_disp="$cstatus" ;; esac
      echo "EXPECTED-UNIMPLEMENTED target=$(field "$row" 1) capability=$(field "$row" 8) arch=$(field "$row" 2) status=$status_disp implemented=0 (no runtime/JIT/backend support claimed)"
      exit 0
    fi
    echo "FAIL target '$(field "$row" 1)' capability '$(field "$row" 8)' declares implemented=$impl target_implemented=$target_impl; expected unimplemented (implemented=0)" >&2
    exit 1
    ;;
  probe)
    if [ "$#" -ne 2 ]; then echo "usage: platform_policy.sh probe TARGET" >&2; exit 2; fi
    row="$(find_capability_row "$2" || true)"
    if [ -z "$row" ]; then
      echo "platform_policy: unknown capability/target '$2'" >&2
      exit 1
    fi
    cid="$(field "$row" 8)"
    case "$cid" in
      x64_v3) probe_x64_v3 "$row" ;;
      arm64_crypto) probe_arm64_crypto "$row" ;;
      rv64_rva23) probe_rv64_rva23 "$row" ;;
      *)
        echo "platform_policy: no probe implemented for capability '$cid'" >&2
        exit 1
        ;;
    esac
    ;;
  -h|--help)
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
    ;;
  *)
    echo "usage: platform_policy.sh {list|describe ARCH|is-baseline ARCH|is-obsolete ARCH|capabilities|capability CAPABILITY_OR_TARGET|expect-unimplemented TARGET|probe TARGET}" >&2
    exit 2
    ;;
esac
