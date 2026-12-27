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

validate_manifest() {
  awk -F '\t' '
    function err(msg) {
      print "platform_policy: invalid manifest line " NR ": " msg > "/dev/stderr"
      errors++
    }
    BEGIN {
      expected_header = "#   id\tarch_token\tpolicy_status\timplemented\tbackend\trequired_features\tnotes\tcapability_id\tcapability_status\tcapability_implemented\tprobe"
      header_found = 0
      data_rows = 0
    }
    {
      raw = $0
      trimmed = raw
      sub(/^[ \t]+/, "", trimmed)
      if (trimmed == "") next
      if (trimmed ~ /^#/) {
        if (raw == expected_header) header_found = 1
        next
      }
      data_rows++
      if (NF != 11) {
        err("expected 11 tab-separated fields, got " NF)
        next
      }
      if ($1 == "") err("empty id")
      if ($2 == "") err("empty arch_token")
      if ($3 !~ /^(baseline_planned|baseline_provisional|baseline_active|deprecated_by_policy)$/)
        err("invalid policy_status \"" $3 "\"")
      if ($4 !~ /^[0-9]+$/) err("invalid implemented value \"" $4 "\"")
      if ($10 !~ /^[0-9]+$/) err("invalid capability_implemented value \"" $10 "\"")
      if ($8 == "") err("empty capability_id")
      if ($9 !~ /^(planned_unimplemented|not_applicable|implemented)$/)
        err("invalid capability_status \"" $9 "\"")
      if ($11 == "") err("empty probe")
      if ($1 != "") {
        if ($1 in seen_id) err("duplicate id \"" $1 "\"")
        else seen_id[$1] = 1
      }
      if ($2 != "") {
        if ($2 in seen_arch) err("duplicate arch_token \"" $2 "\"")
        else seen_arch[$2] = 1
      }
      if ($8 != "" && $8 != "-") {
        if ($8 in seen_cid) err("duplicate capability_id \"" $8 "\"")
        else seen_cid[$8] = 1
      }
      if ($3 ~ /^baseline_/) {
        if ($8 == "-") err("baseline row must define capability_id")
        if ($9 == "not_applicable") err("baseline row cannot have capability_status=not_applicable")
        if ($11 == "none") err("baseline row must define probe")
        if (($3 == "baseline_planned" || $3 == "baseline_provisional") && $4 != "0")
          err("policy_status " $3 " requires implemented=0, got " $4)
      }
      if ($3 == "deprecated_by_policy") {
        if ($8 != "-") err("obsolete row capability_id must be \"-\"")
        if ($9 != "not_applicable") err("obsolete row capability_status must be not_applicable")
        if ($10 != "0") err("obsolete row capability_implemented must be 0")
        if ($4 != "0") err("obsolete row implemented must be 0")
        if ($11 != "none") err("obsolete row probe must be none")
      }
      if ($9 == "planned_unimplemented") {
        if ($8 == "-") err("planned_unimplemented row must define capability_id")
        if ($4 != "0") err("planned_unimplemented requires implemented=0, got " $4)
        if ($10 != "0") err("planned_unimplemented requires capability_implemented=0, got " $10)
      }
      if ($9 == "not_applicable") {
        if ($8 != "-") err("capability_status=not_applicable requires capability_id \"-\"")
        if ($10 != "0") err("capability_status=not_applicable requires capability_implemented=0")
      }
      if ($9 == "implemented") {
        if ($8 == "-") err("capability_status=implemented requires capability_id")
        if ($10 == "0") err("capability_status=implemented requires capability_implemented!=0")
        if ($4 == "0") err("capability_status=implemented requires implemented!=0")
      }
    }
    END {
      if (!header_found) {
        print "platform_policy: invalid manifest: missing or malformed 11-field header" > "/dev/stderr"
        errors++
      }
      if (data_rows == 0) {
        print "platform_policy: invalid manifest: no data rows" > "/dev/stderr"
        errors++
      }
      if (errors > 0) {
        print "platform_policy: manifest schema validation failed (" errors " error(s)): " FILENAME > "/dev/stderr"
        exit 1
      }
    }
  ' "$MANIFEST" || {
    echo "platform_policy: refusing to use malformed manifest: $MANIFEST" >&2
    exit 2
  }
}

validate_manifest

field() { # line index(1-based)
  printf '%s\n' "$1" | cut -f"$2"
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
  printf '%s' "${1:-}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

manifest_list() { # baseline | implemented_baseline | obsolete | capability_implemented
  awk -F '\t' -v kind="$1" '
    function emit(x) {
      if (x != "" && !(x in seen)) {
        seen[x] = 1
        out = (out == "" ? x : out " " x)
      }
    }
    {
      line = $0
      sub(/^[ \t]+/, "", line)
      if (line == "" || line ~ /^#/) next
      for (i = 1; i <= 10; i++) gsub(/^[ \t]+|[ \t]+$/, "", $i)
      if (kind == "baseline") {
        if ($3 ~ /^baseline_/ && $1 != "") emit($1)
      } else if (kind == "implemented_baseline") {
        if ($3 ~ /^baseline_/ && $1 != "" && $4 != "" && $4 != "0") emit($1)
      } else if (kind == "obsolete") {
        if ($3 == "deprecated_by_policy" && $1 != "") emit($1)
      } else if (kind == "capability_implemented") {
        if ($8 != "" && $8 != "-" && $1 != "" && $10 != "" && $10 != "0") emit($1)
      }
    }
    END { print out }
  ' "$MANIFEST"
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

cmd="${1:-}"
case "$cmd" in
  list)
    if [ "$#" -ne 1 ]; then echo "usage: platform_policy.sh list" >&2; exit 2; fi
    echo "id	arch_token	policy_status	implemented	backend	required_features"
    while IFS= read -r line; do
      if manifest_skip_line "$line"; then continue; fi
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
    echo "obsolete_override_env: LUAJIT_ALLOW_OBSOLETE_TARGET=1"
    echo "note: obsolete backend files remain until a later removal stage; capability probes are read-only and do not claim runtime/JIT support"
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
