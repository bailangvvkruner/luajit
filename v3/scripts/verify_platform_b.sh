#!/usr/bin/env bash
# Independent adversarial verification harness for Platform Baseline Stage B.
#
# Candidate scope:
#   integrated baseline 06c69c17c2f93acb204656907dd631d4eec52b41
#   (Stage B a0032a3f + XI-SSA M4 7b0264f5/9ccbe1e3 + audit fix ce48013e;
#   final docs 06c69c17; integrated commit epoch 1798360141; historical Stage B candidate a0032a3f
#   epoch 1798356386 and original removal 760fba53 epoch 1798353162).
#   Follow-up v3/qemu-arm64-runtime (base 9990ca23, fix f6fbcfe1) adds
#   provisional ARM64 QEMU runtime validation; the documentation honesty
#   checks below were updated to require truthful ARM64 QEMU evidence and
#   retained RV64/arm64-crypto non-claims instead of stale "no ARM64/RV64
#   runtime validation" wording. The later v3/qemu-arm64-audit-fix branch
#   (on 267875c6) adds code/test fix 978b810b (XI dual-number constant
#   subtype) and docs/script updates.
#   Base dab1c711 on v3-integ. Historical candidate PASS (164 checks) is
#   preserved in v3/docs/PLATFORM_B_PROOF.md; this harness default expected
#   epoch 1798360141 targets the historical integrated 06c69c17 snapshot.
#   Later trees (including the ARM64/QEMU follow-ups) must pass the epoch
#   override explicitly, e.g. for source epoch 1798368240:
#     printf '%s\n' 1798368240 > .relver
#     SOURCE_DATE_EPOCH=1798368240 V3_VERIFY_EXPECT_EPOCH=1798368240 \
#       V3_JOBS=8 bash v3/scripts/verify_platform_b.sh
#   The override is also retained for historical a0032a3f/760fba53 trees.
#
# This harness is verifier-owned. It does not modify implementation-owned
# sources, manifest, policy scripts, docs or tests. It builds in the current
# tree for the native x64 build test (as required), and uses isolated temporary
# copies for negative make, schema, matrix, crossbuild and sanitizer checks.
# It prints PASS/FAIL per check and exits nonzero on any failed check.
#
# Typical remote use (exclusive workspace, numeric .relver materialized):
#   Historical integrated 06c69c17 snapshot (default epoch):
#   printf '%s\n' 1798360141 > .relver
#   SOURCE_DATE_EPOCH=1798360141 V3_JOBS=8 bash v3/scripts/verify_platform_b.sh
#   Current ARM64/QEMU follow-up tree (explicit epoch override):
#   printf '%s\n' 1798368240 > .relver
#   SOURCE_DATE_EPOCH=1798368240 V3_VERIFY_EXPECT_EPOCH=1798368240 V3_JOBS=8 \
#     bash v3/scripts/verify_platform_b.sh
#
# Optional env:
#   V3_JOBS=8                  make jobs (default 8)
#   V3_VERIFY_QUICK=1          debug mode: skip long build/test/matrix/cross/gate
#   V3_VERIFY_SKIP_GATE=1      skip the slow selfhost+v3 gate.sh run
#   V3_VERIFY_EXPECT_EPOCH=... expected candidate epoch (default 1798360141;
#                              override for historical a0032a3f/760fba53 trees)
#   V3_VERIFY_KEEP=1           keep temporary work directory on exit
set -u
export LC_ALL=C

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
POLICY="$ROOT/v3/scripts/platform_policy.sh"
MANIFEST="$ROOT/v3/platform_baseline.tsv"
CANDIDATE_TEST="$ROOT/v3/scripts/test_platform_policy.sh"
CROSSBUILD="$ROOT/v3/scripts/crossbuild.sh"
MATRIX="$ROOT/v3/scripts/matrix.sh"
GATE="$ROOT/v3/scripts/gate.sh"
DOC_CHECK="$ROOT/v3/scripts/doc_check.sh"
WORKFLOW="$ROOT/.github/workflows/v3.yml"
JOBS="${V3_JOBS:-${V3_VERIFY_JOBS:-8}}"
QUICK="${V3_VERIFY_QUICK:-0}"
SKIP_GATE="${V3_VERIFY_SKIP_GATE:-0}"
EXPECTED_EPOCH="${V3_VERIFY_EXPECT_EPOCH:-1798360141}"
EXPECTED_DEP_SHA="f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454"
EXPECTED_MAKEFILE_SHA="f436433c11e59e95d199d27a86f5f594074da11170a96f75894f1fe8395887ac"
EXPECTED_TEST_SCRIPTS=58
EXPECTED_XI_SCRIPTS=12
EXPECTED_ASAN_SELECTOR=59

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $*"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $*"; }
info() { echo "INFO $*"; }
section() { echo; echo "=== $* ==="; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/lj3verifyb.XXXXXX")" || { echo "FAIL mktemp"; exit 2; }
cleanup() {
  if [ "${V3_VERIFY_KEEP:-0}" = 1 ]; then
    echo "verify_platform_b: kept temp dir: $TMP"
  else
    rm -rf -- "$TMP" 2>/dev/null || true
  fi
}
trap cleanup EXIT

field_of() { # output key
  printf '%s\n' "$1" | grep -m1 "^$2=" | cut -d= -f2- || true
}
nonclaim_ok() { # capability/probe output
  local out="$1"
  printf '%s\n' "$out" | grep -qx 'status=planned/unimplemented' || return 1
  printf '%s\n' "$out" | grep -qx 'implemented=0' || return 1
  printf '%s\n' "$out" | grep -qx 'target_implemented=0' || return 1
  printf '%s\n' "$out" | grep -qx 'runtime_support=no' || return 1
  printf '%s\n' "$out" | grep -qx 'jit_support=no' || return 1
  printf '%s\n' "$out" | grep -qx 'backend_support=no' || return 1
  printf '%s\n' "$out" | grep -q '^support_claim=none' || return 1
  if printf '%s\n' "$out" | grep -Eq 'implemented=[1-9][0-9]*|runtime_support=yes|jit_support=yes|backend_support=yes'; then
    return 1
  fi
  return 0
}
sorted_join() { tr '\n' ' ' | sed 's/[[:space:]]*$//'; }

# Resolve numeric release epoch and require the candidate epoch to be materialized.
RELVER_FILE=""
if [ -f "$ROOT/.relver" ]; then
  RELVER_FILE="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
fi
case "$RELVER_FILE" in
  ''|*[!0-9]*)
    echo "FAIL .relver is not numeric (got '$RELVER_FILE'); materialize candidate epoch $EXPECTED_EPOCH first" >&2
    exit 2
    ;;
esac
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
  case "$SOURCE_DATE_EPOCH" in ''|*[!0-9]*) echo "FAIL invalid SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH" >&2; exit 2 ;; esac
  SOURCE_RELVER="$SOURCE_DATE_EPOCH"
elif command -v git >/dev/null 2>&1 && git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  SOURCE_RELVER="$(git -C "$ROOT" show -s --format=%ct 2>/dev/null || true)"
else
  SOURCE_RELVER="$RELVER_FILE"
fi
case "$SOURCE_RELVER" in ''|*[!0-9]*) echo "FAIL cannot determine numeric SOURCE_RELVER" >&2; exit 2 ;; esac

echo "verify_platform_b: root=$ROOT jobs=$JOBS quick=$QUICK skip_gate=$SKIP_GATE"
echo "verify_platform_b: source_relver=$SOURCE_RELVER relver_file=$RELVER_FILE expected_epoch=$EXPECTED_EPOCH"
if [ "$RELVER_FILE" = "$EXPECTED_EPOCH" ] && [ "$SOURCE_RELVER" = "$EXPECTED_EPOCH" ]; then
  pass ".relver materialized numeric candidate epoch $EXPECTED_EPOCH"
else
  fail "release epoch mismatch: .relver=$RELVER_FILE SOURCE_RELVER=$SOURCE_RELVER expected=$EXPECTED_EPOCH"
fi

# Snapshot pre-existing files so we can prove analysis/build did not mutate them.
(cd "$ROOT" && find . -path './.git' -prune -o -type f -print | sort) > "$TMP/pre_files.txt"
(cd "$ROOT" && while IFS= read -r f; do [ -n "$f" ] && sha256sum "$f"; done < "$TMP/pre_files.txt") > "$TMP/pre_hashes.txt"
if [ -d "$ROOT/.git" ] && command -v git >/dev/null 2>&1; then
  CAND_SHA="$(git -C "$ROOT" rev-parse 760fba53946489f50e942a986b14be64e6950a39^{commit} 2>/dev/null || true)"
  if [ -n "$CAND_SHA" ]; then
    info "candidate commit present: $CAND_SHA"
    PARENT="$(git -C "$ROOT" rev-parse 760fba53946489f50e942a986b14be64e6950a39^ 2>/dev/null || true)"
    if [ "$PARENT" = "dab1c711"* ] || [ "$(git -C "$ROOT" rev-parse --short 760fba53946489f50e942a986b14be64e6950a39^ 2>/dev/null || true)" = "dab1c711" ]; then
      pass "candidate parent commit is dab1c711"
    else
      info "candidate parent short=$(git -C "$ROOT" rev-parse --short 760fba53946489f50e942a986b14be64e6950a39^ 2>/dev/null || true)"
    fi
    DELETED_GIT="$(git -C "$ROOT" diff --diff-filter=D --name-only dab1c711 760fba53946489f50e942a986b14be64e6950a39 2>/dev/null | sort)"
    ADDED_GIT="$(git -C "$ROOT" diff --diff-filter=A --name-only dab1c711 760fba53946489f50e942a986b14be64e6950a39 2>/dev/null | sort)"
    MODIFIED_GIT="$(git -C "$ROOT" diff --diff-filter=M --name-only dab1c711 760fba53946489f50e942a986b14be64e6950a39 2>/dev/null | wc -l | tr -d ' ')"
    DELETED_GIT_COUNT="$(printf '%s\n' "$DELETED_GIT" | grep -c . || true)"
    ADDED_GIT_COUNT="$(printf '%s\n' "$ADDED_GIT" | grep -c . || true)"
    info "git candidate diff: deleted=$DELETED_GIT_COUNT modified=$MODIFIED_GIT added=$ADDED_GIT_COUNT"
    if [ "$DELETED_GIT_COUNT" = 31 ] && [ "$ADDED_GIT_COUNT" = 0 ] && [ "$MODIFIED_GIT" = 61 ]; then
      pass "candidate commit diff accounting: 31 deletions, 61 modifications, 0 additions"
    else
      fail "candidate commit diff accounting mismatch: deleted=$DELETED_GIT_COUNT modified=$MODIFIED_GIT added=$ADDED_GIT_COUNT"
    fi
  else
    info "candidate commit object unavailable in this checkout (sync excludes .git); direct tree audits used"
  fi
else
  info "git metadata unavailable (sync excludes .git); direct tree/deletion/digest audits used"
fi

# ===========================================================================
section "1. deletion, retention, digest and obsolete-reference audit"
# ===========================================================================
DELETED_FILES="dynasm/dasm_arm.h dynasm/dasm_arm.lua dynasm/dasm_mips.h dynasm/dasm_mips.lua dynasm/dasm_mips64.lua dynasm/dasm_ppc.h dynasm/dasm_ppc.lua
src/jit/dis_arm.lua src/jit/dis_mips.lua src/jit/dis_mips64.lua src/jit/dis_mips64el.lua src/jit/dis_mips64r6.lua src/jit/dis_mips64r6el.lua src/jit/dis_mipsel.lua src/jit/dis_ppc.lua
src/lj_asm_arm.h src/lj_asm_mips.h src/lj_asm_ppc.h
src/lj_emit_arm.h src/lj_emit_mips.h src/lj_emit_ppc.h
src/lj_target_arm.h src/lj_target_mips.h src/lj_target_ppc.h
src/psvitabuild.bat src/vm_arm.dasc src/vm_mips.dasc src/vm_mips64.dasc src/vm_ppc.dasc src/vm_x86.dasc src/xedkbuild.bat"
DEL_COUNT="$(printf '%s\n' "$DELETED_FILES" | wc -w | tr -d ' ')"
if [ "$DEL_COUNT" = 31 ]; then pass "independent deletion list contains 31 expected Stage B files"; else fail "internal deletion list count=$DEL_COUNT"; fi
STILL_PRESENT=""
for f in $DELETED_FILES; do
  [ ! -e "$ROOT/$f" ] || STILL_PRESENT="$STILL_PRESENT $f"
done
if [ -z "$STILL_PRESENT" ]; then
  pass "all 31 obsolete backend/DynASM/emitter/assembler/target/disassembler/console files absent"
else
  fail "obsolete files still present:$STILL_PRESENT"
fi
if [ -d "$ROOT/.git" ] && [ -n "${DELETED_GIT+x}" ]; then
  if [ "$DELETED_GIT" = "$(printf '%s\n' "$DELETED_FILES" | tr ' ' '\n' | grep . | sort)" ]; then
    pass "git deleted-file set exactly matches independent 31-file list"
  else
    fail "git deleted-file set differs from independent 31-file list"
  fi
fi

# Allowed remaining backend-file families (no obsolete leftovers under other names).
for spec in \
  "src/vm_*.dasc|src/vm_arm64.dasc src/vm_x64.dasc" \
  "src/lj_target_*.h|src/lj_target_arm64.h src/lj_target_x86.h" \
  "src/lj_emit_*.h|src/lj_emit_arm64.h src/lj_emit_x86.h" \
  "src/lj_asm_*.h|src/lj_asm_arm64.h src/lj_asm_x86.h" \
  "dynasm/dasm_*.lua|dynasm/dasm_arm64.lua dynasm/dasm_x64.lua dynasm/dasm_x86.lua" \
  "dynasm/dasm_*.h|dynasm/dasm_arm64.h dynasm/dasm_proto.h dynasm/dasm_x86.h" \
  "src/jit/dis_*.lua|src/jit/dis_arm64.lua src/jit/dis_arm64be.lua src/jit/dis_x64.lua src/jit/dis_x86.lua" \
  "src/*.bat|src/msvcbuild.bat src/nxbuild.bat src/ps4build.bat src/ps5build.bat src/xb1build.bat"; do
  pat="${spec%%|*}"; expected="${spec#*|}"
  actual="$(cd "$ROOT" && for f in $pat; do [ -e "$f" ] && printf '%s\n' "$f"; done | sort | sorted_join)"
  if [ "$actual" = "$expected" ]; then
    pass "remaining family $pat is exactly: $expected"
  else
    fail "unexpected remaining/missing family $pat: got '$actual' expected '$expected'"
  fi
done

# Current integrated-tree test inventory (fail-closed exact counts; doc_check
# independently cross-checks documentation count consistency).
TEST_V3_SCRIPT_COUNT="$(find "$ROOT/test/v3" -maxdepth 1 -type f -name '*.lua' | wc -l | tr -d ' ')"
TEST_V3_XI_COUNT="$(find "$ROOT/test/v3" -maxdepth 1 -type f -name 'xi_ssa_*.lua' | wc -l | tr -d ' ')"
if [ "$TEST_V3_SCRIPT_COUNT" = "$EXPECTED_TEST_SCRIPTS" ] && [ "$TEST_V3_XI_COUNT" = "$EXPECTED_XI_SCRIPTS" ] && \
   [ -f "$ROOT/test/v3/xi_ssa_m4.lua" ] && [ -f "$ROOT/test/v3/xi_ssa_m4_diff.lua" ]; then
  pass "integrated test/v3 inventory exact: $EXPECTED_TEST_SCRIPTS scripts, xi $EXPECTED_XI_SCRIPTS (including M4)"
else
  fail "integrated test/v3 inventory mismatch: scripts=$TEST_V3_SCRIPT_COUNT xi=$TEST_V3_XI_COUNT expected=$EXPECTED_TEST_SCRIPTS/$EXPECTED_XI_SCRIPTS"
fi

RETAINED="src/vm_x64.dasc src/vm_arm64.dasc src/lj_target_x86.h src/lj_target_arm64.h
src/lj_emit_x86.h src/lj_emit_arm64.h src/lj_asm_x86.h src/lj_asm_arm64.h
dynasm/dasm_x86.lua dynasm/dasm_x86.h dynasm/dasm_x64.lua dynasm/dasm_arm64.lua dynasm/dasm_arm64.h
src/jit/dis_x86.lua src/jit/dis_x64.lua src/jit/dis_arm64.lua src/jit/dis_arm64be.lua src/lj_opt_split.c"
MISSING_RETAINED=""
for f in $RETAINED; do
  [ -s "$ROOT/$f" ] || MISSING_RETAINED="$MISSING_RETAINED $f"
done
if [ -z "$MISSING_RETAINED" ]; then
  pass "shared x64/x86 and ARM64 backend files retained and non-empty"
else
  fail "retained shared/ARM64 files missing/empty:$MISSING_RETAINED"
fi

DEP_SHA="$(sha256sum "$ROOT/src/Makefile.dep" | awk '{print $1}')"
if [ "$DEP_SHA" = "$EXPECTED_DEP_SHA" ]; then
  pass "src/Makefile.dep matches expected integrated audit-fixed hash ($DEP_SHA)"
else
  fail "src/Makefile.dep hash changed: $DEP_SHA expected $EXPECTED_DEP_SHA"
fi
LJ_XI_DEPS="$(awk '/^lj_xi\.o:/{f=1} f{printf "%s ",$0} f && !/\\$/{exit}' "$ROOT/src/Makefile.dep")"
LJAMALG_DEPS="$(awk '/^ljamalg\.o:/{f=1} f{printf "%s ",$0} f && !/\\$/{exit}' "$ROOT/src/Makefile.dep")"
DEPS_OK=1
for dep in lj_xi.c lj_xi.h lj_trace.h lj_jit.h lj_dispatch.h lj_traceerr.h; do
  case " $LJ_XI_DEPS " in *" $dep "*) ;; *) DEPS_OK=0 ;; esac
done
for dep in ljamalg.c lj_xi.h lj_xi_lower.c lj_xi_ser.c; do
  case " $LJAMALG_DEPS " in *" $dep "*) ;; *) DEPS_OK=0 ;; esac
done
if [ "$DEPS_OK" = 1 ] && grep -q '#include "lj_trace.h"' "$ROOT/src/lj_xi.c" && grep -q '#include "lj_xi_ser.c"' "$ROOT/src/ljamalg.c"; then
  pass "src/Makefile.dep includes audit-added lj_xi.o trace/jit/dispatch/traceerr and ljamalg.o lj_xi_ser.c dependencies"
else
  fail "src/Makefile.dep missing audit-added lj_xi.o/ljamalg.o dependencies (deps_ok=$DEPS_OK)"
fi
MF_SHA="$(sha256sum "$ROOT/src/Makefile" | awk '{print $1}')"
if [ "$MF_SHA" = "$EXPECTED_MAKEFILE_SHA" ]; then
  pass "src/Makefile matches expected Stage B candidate hash ($MF_SHA)"
else
  fail "src/Makefile hash unexpected: $MF_SHA expected $EXPECTED_MAKEFILE_SHA"
fi

# No generated build outputs pre-exist in the freshly synced candidate tree.
GENERATED_RESIDUE=""
for f in src/host/buildvm_arch.h src/host/buildvm src/host/minilua src/lj_vm.S \
         src/lj_bcdef.h src/lj_ffdef.h src/lj_libdef.h src/lj_recdef.h src/lj_folddef.h \
         src/jit/vmdef.lua src/luajit.h src/luajit_relver.txt src/luajit \
         src/libluajit.a src/libluajit.so; do
  [ ! -e "$ROOT/$f" ] || GENERATED_RESIDUE="$GENERATED_RESIDUE $f"
done
if [ -z "$GENERATED_RESIDUE" ] && [ -z "$(find "$ROOT/src" "$ROOT/src/host" -maxdepth 1 \( -name '*.o' -o -name '*.obj' -o -name '*.a' -o -name '*.so' \) -print -quit 2>/dev/null)" ]; then
  pass "no generated build artifacts pre-exist in freshly synced candidate tree"
else
  fail "generated build residue pre-exists:$GENERATED_RESIDUE"
fi

# Obsolete target macro/ID audit in C/headers/VM/DynASM/build files.
TOKEN_HITS="$(grep -RInE '\bLJ_TARGET_(X86|ARM|PPC|MIPS|MIPS32|MIPS64|MIPSR6|PS3|PSVITA|XBOX360)\b' "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" 2>/dev/null || true)"
if [ -z "$TOKEN_HITS" ]; then
  pass "no obsolete LJ_TARGET_* target/console macros in src/dynasm/Makefile"
else
  fail "obsolete LJ_TARGET_* hits remain:"; printf '%s\n' "$TOKEN_HITS" | head -20
fi
SOFTFP_HITS="$(grep -RInE '\b(LJ_SOFTFP|LJ_ABI_SOFTFP|LJ_NEED_FP64|SNAP_SOFTFPNUM)\b|softfp' "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" 2>/dev/null || true)"
if [ -z "$SOFTFP_HITS" ]; then
  pass "no SOFTFP/FP64 target-macro remnants in src/dynasm/Makefile"
else
  fail "SOFTFP/FP64 remnants remain:"; printf '%s\n' "$SOFTFP_HITS" | head -20
fi
ARCH_ID_HITS="$(grep -RInE '\bLUAJIT_ARCH_(X86|ARM|PPC|MIPS|MIPS32|MIPS64|RISCV64|RV64)\b' "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" 2>/dev/null || true)"
ARCH_ID_COUNT="$(printf '%s\n' "$ARCH_ID_HITS" | grep -c . || true)"
ARCH_ID_BAD="$(printf '%s\n' "$ARCH_ID_HITS" | grep -vE "^$ROOT/src/Makefile:[0-9]+:.*LUAJIT_TARGET=LUAJIT_ARCH_(X86|ARM|PPC|MIPS|MIPS64) " || true)"
if [ "$ARCH_ID_COUNT" = 5 ] && [ -z "$ARCH_ID_BAD" ]; then
  pass "LUAJIT_ARCH_* obsolete IDs occur only in the 5 Makefile policy rejection diagnostics"
else
  fail "obsolete LUAJIT_ARCH IDs unexpected (count=$ARCH_ID_COUNT):"; printf '%s\n' "$ARCH_ID_HITS" | head -20
fi
RV_ID_HITS="$(grep -RInE 'LUAJIT_ARCH_(RISCV64|RV64)|vm_rv64\.dasc|dasm_rv64' "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" 2>/dev/null || true)"
if [ -z "$RV_ID_HITS" ] && [ ! -e "$ROOT/src/vm_rv64.dasc" ] && [ ! -e "$ROOT/dynasm/dasm_rv64.lua" ]; then
  pass "no fake RV64 target ID/backend/DynASM in src/dynasm/Makefile"
else
  fail "unexpected RV64 target ID/backend placeholder found"
fi

# Deleted-filename references are only allowed in explicit Stage B diagnostics.
DEL_PAT='vm_(x86|arm|ppc|mips|mips64)\.dasc|lj_target_(arm|ppc|mips)\.h|lj_emit_(arm|ppc|mips)\.h|lj_asm_(arm|ppc|mips)\.h|dasm_(arm|ppc|mips|mips64)\.(h|lua)|dis_(arm|ppc|mips[a-z0-9]*)\.lua|xedkbuild\.bat|psvitabuild\.bat'
DEL_REF_ALL="$(grep -RInE "$DEL_PAT" "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" "$ROOT/.github/workflows/v3.yml" 2>/dev/null || true)"
DEL_REF_BAD="$(printf '%s\n' "$DEL_REF_ALL" | grep -vE "^$ROOT/(src/lj_arch\.h|src/Makefile):[0-9]+:.*(Stage B|obsolete)" || true)"
DEL_REF_COUNT="$(printf '%s\n' "$DEL_REF_ALL" | grep -c . || true)"
if [ "$DEL_REF_COUNT" = 4 ] && [ -z "$DEL_REF_BAD" ]; then
  pass "deleted backend filenames referenced only by 4 explicit Stage B diagnostic/comment lines"
else
  fail "dangling deleted-file references in source/build/CI (count=$DEL_REF_COUNT):"; printf '%s\n' "$DEL_REF_BAD" | head -20
fi

# Shared build plumbing is trimmed to x64/arm64 and allowed disassemblers.
JITLIB_LINE="$(awk '/^FILES_JITLIB=/{f=1} f{printf "%s ",$0} f && !/\\$/{exit}' "$ROOT/Makefile")"
if printf '%s\n' "$JITLIB_LINE" | grep -q 'dis_x86.lua' && printf '%s\n' "$JITLIB_LINE" | grep -q 'dis_x64.lua' && printf '%s\n' "$JITLIB_LINE" | grep -q 'dis_arm64.lua' && printf '%s\n' "$JITLIB_LINE" | grep -q 'dis_arm64be.lua' && ! printf '%s\n' "$JITLIB_LINE" | grep -Eq 'dis_(arm\.lua|ppc|mips)'; then
  pass "root Makefile FILES_JITLIB retains only allowed x64/x86+ARM64 disassemblers"
else
  fail "root Makefile FILES_JITLIB stale/missing entries: $JITLIB_LINE"
fi
BC_MAP="$(grep -nE '^[[:space:]]+(x86|arm|ppc|mips|mips64|x64|arm64|arm64be)[[:space:]]*=' "$ROOT/src/jit/bcsave.lua" || true)"
BC_NAMES="$(printf '%s\n' "$BC_MAP" | awk -F'[[:space:]=]+' '{print $2}' | sort | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
if [ "$BC_NAMES" = "arm64 arm64be x64" ]; then
  pass "src/jit/bcsave.lua map_arch retains only x64/arm64/arm64be"
else
  fail "src/jit/bcsave.lua map_arch entries unexpected: '$BC_NAMES'"
fi
BUILDVM_INC="$(grep -nE '#include "\.\./dynasm/dasm_[a-z0-9]+\.h"' "$ROOT/src/host/buildvm.c" | sed 's/.*dynasm\///; s/".*//' | sort | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
if [ "$BUILDVM_INC" = "dasm_arm64.h dasm_proto.h dasm_x86.h" ]; then
  pass "host buildvm.c includes only dasm_proto.h + dasm_x86.h/dasm_arm64.h"
else
  fail "host buildvm.c dynasm includes unexpected: '$BUILDVM_INC'"
fi
if ! grep -RInE --include='*.c' --include='*.h' --include='*.dasc' --include='*.lua' \
     'x64-v3|arm64-crypto|rv64-rva23|x64_v3|arm64_crypto|rv64_rva23|LUAJIT_ARCH_(RISCV64|RV64)' \
     "$ROOT/src" "$ROOT/dynasm" >/dev/null 2>&1; then
  pass "no baseline capability/JIT arch identifiers leaked into C/H/DynASM/VM/JIT sources"
else
  fail "baseline capability identifiers leaked into C/H/DynASM/VM/JIT sources"
fi

# ===========================================================================
section "2. manifest schema, target policy fail-closed and negative make checks"
# ===========================================================================
if [ -f "$MANIFEST" ] && [ -x "$POLICY" ]; then
  pass "manifest and executable platform_policy.sh present"
else
  fail "manifest or platform_policy.sh missing/non-executable"
fi
HDR_LINE="$(grep -m1 '^#   id' "$MANIFEST" 2>/dev/null || true)"
EXPECTED_HDR=$'#   id\tarch_token\tpolicy_status\timplemented\tbackend\trequired_features\tnotes\tcapability_id\tcapability_status\tcapability_implemented\tprobe'
if [ "$HDR_LINE" = "$EXPECTED_HDR" ]; then
  pass "manifest header documents exact 11 tab-separated fields"
else
  fail "manifest 11-field header mismatch"
fi
BAD_NF="$(awk -F '\t' '$0 !~ /^#/ && NF>0 && NF != 11 { printf "%s:%d ", $1, NF }' "$MANIFEST" 2>/dev/null)"
ROW_COUNT="$(awk -F '\t' '$0 !~ /^#/ && NF>0 {n++} END{print n+0}' "$MANIFEST" 2>/dev/null)"
BASE_COUNT="$(awk -F '\t' '$0 !~ /^#/ && NF>0 && $3 ~ /^baseline_/ {n++} END{print n+0}' "$MANIFEST" 2>/dev/null)"
OBS_COUNT="$(awk -F '\t' '$0 !~ /^#/ && NF>0 && $3 == "deprecated_by_policy" {n++} END{print n+0}' "$MANIFEST" 2>/dev/null)"
if [ -z "$BAD_NF" ] && [ "$ROW_COUNT" = 8 ] && [ "$BASE_COUNT" = 3 ] && [ "$OBS_COUNT" = 5 ]; then
  pass "manifest has 8 rows / 11 fields: 3 baseline + 5 obsolete"
else
  fail "manifest shape mismatch: bad_nf='$BAD_NF' rows=$ROW_COUNT baseline=$BASE_COUNT obsolete=$OBS_COUNT"
fi
DUP_IDS="$(awk -F '\t' '$0 !~ /^#/ && NF>0 {print $1}' "$MANIFEST" | sort | uniq -d | tr '\n' ' ')"
DUP_ARCH="$(awk -F '\t' '$0 !~ /^#/ && NF>0 {print $2}' "$MANIFEST" | sort | uniq -d | tr '\n' ' ')"
DUP_CID="$(awk -F '\t' '$0 !~ /^#/ && NF>0 && $8 != "-" {print $8}' "$MANIFEST" | sort | uniq -d | tr '\n' ' ')"
if [ -z "$DUP_IDS$DUP_ARCH$DUP_CID" ]; then
  pass "manifest ids/arch tokens/capability ids unique"
else
  fail "manifest duplicate values: ids='$DUP_IDS' arch='$DUP_ARCH' cid='$DUP_CID'"
fi
MAN_IMPL_NONZERO="$(awk -F '\t' '$0 !~ /^#/ && NF>0 && ($4 != "0" || $10 != "0") {printf "%s ", $1}' "$MANIFEST")"
if [ -z "$MAN_IMPL_NONZERO" ]; then
  pass "every manifest row has implemented=0 and capability_implemented=0"
else
  fail "manifest row declares nonzero implementation: $MAN_IMPL_NONZERO"
fi
BASE_OK=1
for spec in "x64-v3 x64 x64_v3 x64_v3_prereq baseline_planned" "arm64-crypto arm64 arm64_crypto arm64_crypto_prereq baseline_provisional" "rv64-rva23 rv64 rv64_rva23 rv64_rva23_unimplemented baseline_planned"; do
  set -- $spec; id="$1" arch="$2" cid="$3" probe="$4" st="$5"
  row="$(awk -F '\t' -v id="$id" '$0 !~ /^#/ && $0 != "" && $1 == id {print; exit}' "$MANIFEST")"
  got="$(printf '%s\n' "$row" | awk -F '\t' -v a="$arch" -v c="$cid" -v p="$probe" -v s="$st" 'NF==11 && $2==a && $3==s && $4=="0" && $8==c && $9=="planned_unimplemented" && $10=="0" && $11==p && length($7)>0 {print "ok"}')"
  if [ "$got" != ok ]; then BASE_OK=0; fail "baseline row malformed: $id => $row"; fi
done
if [ "$BASE_OK" = 1 ]; then pass "3 baseline capability rows exact and all planned_unimplemented/implemented=0"; fi
OBS_OK=1
for o in x86 arm ppc mips mips64; do
  row="$(awk -F '\t' -v o="$o" '$0 !~ /^#/ && $0 != "" && $1 == o {print; exit}' "$MANIFEST")"
  got="$(printf '%s\n' "$row" | awk -F '\t' -v o="$o" -v be="vm_${o}.dasc" 'NF==11 && $2==o && $3=="deprecated_by_policy" && $4=="0" && $5==be && $6=="" && $7 ~ /^obsolete target; backend files removed in experimental v3 Stage B; rejected by default build$/ && $8=="-" && $9=="not_applicable" && $10=="0" && $11=="none" {print "ok"}')"
  if [ "$got" != ok ]; then OBS_OK=0; fail "obsolete row malformed/not post-removal wording: $o => $row"; fi
done
if [ "$OBS_OK" = 1 ]; then pass "5 obsolete rows explicit deprecated_by_policy with Stage B removal wording"; fi
if grep -q 'still present until Stage B\|still present' "$MANIFEST"; then fail "manifest still contains pre-Stage-B 'still present' wording"; else pass "manifest has no pre-Stage-B stale wording"; fi
if grep -q 'not #1092 consensus' "$MANIFEST" && grep -q 'Stage B' "$MANIFEST" && grep -q 'implemented=0' "$MANIFEST"; then
  pass "manifest states not #1092 consensus, Stage B, implemented=0 non-claims"
else
  fail "manifest missing consensus/Stage B/implemented non-claim wording"
fi

# Helper query semantics.
OUT="$("$POLICY" list 2>&1)"; RC=$?
LIST_OK=0
if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -qx $'id\tarch_token\tpolicy_status\timplemented\tbackend\trequired_features' && [ "$(printf '%s\n' "$OUT" | grep -c .)" -eq 9 ]; then
  LIST_OK=1
  for id in x64-v3 arm64-crypto rv64-rva23 x86 arm ppc mips mips64; do
    printf '%s\n' "$OUT" | grep -q "^$id"$'\t' || LIST_OK=0
  done
fi
if [ "$LIST_OK" = 1 ]; then pass "platform_policy list prints header + all 8 manifest rows"; else fail "list output/rc mismatch (rc=$RC)"; fi
DESC_OK=1
for pair in "x64 x64-v3" "arm64 arm64-crypto" "rv64 rv64-rva23" "x86 x86" "arm arm" "ppc ppc" "mips mips" "mips64 mips64"; do
  set -- $pair; arch="$1"; id="$2"
  OUT="$("$POLICY" describe "$arch" 2>&1)"; RC=$?
  ROW="$(awk -F '\t' -v id="$id" '$0 !~ /^#/ && $0 != "" && $1 == id {print; exit}' "$MANIFEST")"
  [ "$RC" -eq 0 ] && [ "$OUT" = "$ROW" ] || { DESC_OK=0; fail "describe $arch mismatch (rc=$RC)"; }
done
[ "$DESC_OK" = 1 ] && pass "describe returns exact manifest rows for all 8 arch tokens"
for c in is-baseline is-obsolete; do
  if "$POLICY" "$c" unknown >/dev/null 2>&1; then fail "$c unknown accepted"; else pass "$c unknown rejected"; fi
  if "$POLICY" "$c" >/dev/null 2>&1; then fail "$c missing arg accepted"; else pass "$c missing arg rejected"; fi
done
BAS_OK=1
for a in x64 arm64 rv64; do
  "$POLICY" is-baseline "$a" >/dev/null 2>&1 || BAS_OK=0
  if "$POLICY" is-obsolete "$a" >/dev/null 2>&1; then BAS_OK=0; fi
done
for o in x86 arm ppc mips mips64; do
  "$POLICY" is-obsolete "$o" >/dev/null 2>&1 || BAS_OK=0
  if "$POLICY" is-baseline "$o" >/dev/null 2>&1; then BAS_OK=0; fi
done
if [ "$BAS_OK" = 1 ]; then pass "is-baseline/is-obsolete classify x64/arm64/rv64 and all five obsolete targets"; else fail "is-baseline/is-obsolete classification mismatch"; fi

OUT="$("$POLICY" capabilities 2>&1)"; RC=$?
CAP_OK=1
[ "$RC" -eq 0 ] || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'policy: experimental_v3_platform_baseline' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'baseline_targets: x64-v3 arm64-crypto rv64-rva23' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'implemented_baseline_targets: none' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'capability_implemented_targets: none' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'buildable_bootstrap_targets: x64 arm64' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'obsolete_rejected_by_default: x86 arm ppc mips mips64' || CAP_OK=0
printf '%s\n' "$OUT" | grep -q '^obsolete_override_env: none' || CAP_OK=0
printf '%s\n' "$OUT" | grep -q '^note:.*removed in Stage B' || CAP_OK=0
[ "$(printf '%s\n' "$OUT" | grep -c '^capability: ')" -eq 3 ] || CAP_OK=0
for cid in x64_v3 arm64_crypto rv64_rva23; do
  printf '%s\n' "$OUT" | grep -q "^capability: $cid .*status=planned/unimplemented implemented=0 .*runtime_support=no jit_support=no$" || CAP_OK=0
done
! printf '%s\n' "$OUT" | grep -Eq 'implemented=[1-9]|runtime_support=yes|jit_support=yes' || CAP_OK=0
if [ "$CAP_OK" = 1 ]; then pass "capabilities lists 3 implemented=0 placeholders and no support/override claims"; else fail "capabilities summary mismatch (rc=$RC)"; fi

for trio in "x64_v3 x64-v3 x64 x64_v3_prereq" "arm64_crypto arm64-crypto arm64 arm64_crypto_prereq" "rv64_rva23 rv64-rva23 rv64 rv64_rva23_unimplemented"; do
  set -- $trio; cid="$1"; tid="$2"; arch="$3"; probe="$4"
  C_OK=1
  for alias in "$cid" "$tid" "$arch"; do
    OUT="$("$POLICY" capability "$alias" 2>&1)"; RC=$?
    [ "$RC" -eq 0 ] || C_OK=0
    [ "$(field_of "$OUT" capability_id)" = "$cid" ] || C_OK=0
    [ "$(field_of "$OUT" target_id)" = "$tid" ] || C_OK=0
    [ "$(field_of "$OUT" arch_token)" = "$arch" ] || C_OK=0
    [ "$(field_of "$OUT" capability_status)" = planned_unimplemented ] || C_OK=0
    [ "$(field_of "$OUT" probe)" = "$probe" ] || C_OK=0
    nonclaim_ok "$OUT" || C_OK=0
  done
  if [ "$C_OK" = 1 ]; then pass "capability aliases for $cid report planned/unimplemented implemented=0 without support claim"; else fail "capability $cid aliases misreported"; fi
done
for bad in unknown x86 mips64 ''; do
  if [ -z "$bad" ]; then
    if "$POLICY" capability >/dev/null 2>&1; then fail "capability missing arg accepted"; else pass "capability missing arg rejected"; fi
  elif "$POLICY" capability "$bad" >/dev/null 2>&1; then
    fail "capability $bad accepted"
  else
    pass "capability $bad rejected"
  fi
done

for key in rv64 rv64-rva23 rv64_rva23; do
  OUT="$("$POLICY" expect-unimplemented "$key" 2>&1)"; RC=$?
  if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q '^EXPECTED-UNIMPLEMENTED target=rv64-rva23 capability=rv64_rva23 arch=rv64 status=planned/unimplemented implemented=0 ' && ! printf '%s\n' "$OUT" | grep -Eq 'implemented=[1-9]|_support=yes|PASS'; then
    pass "expect-unimplemented $key honest negative check"
  else
    fail "expect-unimplemented $key mismatch (rc=$RC)"
  fi
done
for bad in unknown x64 x86 ''; do
  if [ -z "$bad" ]; then
    if "$POLICY" expect-unimplemented >/dev/null 2>&1; then fail "expect-unimplemented missing arg accepted"; else pass "expect-unimplemented missing arg rejected"; fi
  elif [ "$bad" = x64 ]; then
    # x64_v3 is also intentionally unimplemented (implemented=0), so the
    # negative check is truthful here; verify it does not claim support.
    OUT="$("$POLICY" expect-unimplemented x64 2>&1)"; RC=$?
    if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q '^EXPECTED-UNIMPLEMENTED .*capability=x64_v3 .*implemented=0'; then
      pass "expect-unimplemented x64 truthfully reports x64_v3 capability unimplemented=0"
    else
      fail "expect-unimplemented x64 unexpected (rc=$RC)"
    fi
  elif "$POLICY" expect-unimplemented "$bad" >/dev/null 2>&1; then
    fail "expect-unimplemented $bad accepted"
  else
    pass "expect-unimplemented $bad rejected"
  fi
done

for case in "x64 x64_v3 x64-v3 x64_v3_prerequisite" "arm64-crypto arm64_crypto arm64-crypto arm64_crypto_placeholder" "rv64 rv64_rva23 rv64-rva23 rv64_rva23_unimplemented"; do
  set -- $case; key="$1"; cid="$2"; tid="$3"; kind="$4"
  P_OK=1
  for alias in "$key" "$tid" "$cid"; do
    OUT="$("$POLICY" probe "$alias" 2>&1)"; RC=$?
    [ "$RC" -eq 0 ] || P_OK=0
    [ "$(field_of "$OUT" capability_id)" = "$cid" ] || P_OK=0
    [ "$(field_of "$OUT" target_id)" = "$tid" ] || P_OK=0
    [ "$(field_of "$OUT" probe_kind)" = "$kind" ] || P_OK=0
    for f in host_arch compiler_prereq cpu_prereq prereq_status missing; do
      [ -n "$(field_of "$OUT" "$f")" ] || P_OK=0
    done
    nonclaim_ok "$OUT" || P_OK=0
  done
  if [ "$P_OK" = 1 ]; then pass "probe aliases for $key report prerequisites with unimplemented/no-support header"; else fail "probe $key aliases malformed (rc=$RC)"; fi
done
for bad in unknown x86 arm64-crypto-bogus ''; do
  if [ -z "$bad" ]; then
    if "$POLICY" probe >/dev/null 2>&1; then fail "probe missing arg accepted"; else pass "probe missing arg rejected"; fi
  elif "$POLICY" probe "$bad" >/dev/null 2>&1; then
    fail "probe $bad accepted"
  else
    pass "probe $bad rejected"
  fi
done
OUT="$("$POLICY" probe arm64-crypto 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" crypto_feature_detection)" = absent ] && [ "$(field_of "$OUT" crypto_codegen)" = absent ] && [ "$(field_of "$OUT" backend_file)" = present ] && [ "$(field_of "$OUT" dynasm_arm64)" = present ]; then
  pass "real env probe arm64-crypto reports absent Crypto detection/codegen implemented=0"
else
  fail "real env probe arm64-crypto mismatch"
fi
OUT="$("$POLICY" probe rv64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" target_id_defined)" = absent ] && [ "$(field_of "$OUT" backend_file)" = absent ] && [ "$(field_of "$OUT" dynasm_rv64)" = absent ] && [ "$(field_of "$OUT" selection_result)" = EXPECTED-UNIMPLEMENTED ]; then
  pass "real env probe rv64 reports all absent/EXPECTED-UNIMPLEMENTED"
else
  fail "real env probe rv64 mismatch"
fi

# Independent fake-compiler probes still cannot claim implementation.
cat > "$TMP/fake-x64" <<'FAKE'
#!/bin/sh
printf '%s\n' '#define __x86_64__ 1' '#define __AVX__ 1' '#define __AVX2__ 1' \
 '#define __BMI__ 1' '#define __BMI2__ 1' '#define __F16C__ 1' \
 '#define __FMA__ 1' '#define __MOVBE__ 1' '#define __LZCNT__ 1'
FAKE
cat > "$TMP/fake-arm64" <<'FAKE'
#!/bin/sh
printf '%s\n' '#define __aarch64__ 1' '#define __ARM_FEATURE_CRYPTO 1' \
 '#define __ARM_FEATURE_AES 1' '#define __ARM_FEATURE_SHA1 1' \
 '#define __ARM_FEATURE_SHA2 1' '#define __ARM_FEATURE_PMULL 1'
FAKE
cat > "$TMP/fake-rv64" <<'FAKE'
#!/bin/sh
printf '%s\n' '#define __riscv 1' '#define __riscv_xlen 64'
FAKE
chmod +x "$TMP/fake-x64" "$TMP/fake-arm64" "$TMP/fake-rv64"
OUT="$(env V3_PROBE_CC="$TMP/fake-x64" "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = present ]; then
  pass "fake x64-v3-capable compiler present still implemented=0/no support"
else
  fail "fake x64 compiler probe wrong (rc=$RC)"
fi
OUT="$(env V3_PROBE_ARM64_CC="$TMP/fake-arm64" "$POLICY" probe arm64-crypto 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = present ] && [ "$(field_of "$OUT" crypto_feature_detection)" = absent ] && [ "$(field_of "$OUT" crypto_codegen)" = absent ]; then
  pass "fake ARM64 Crypto compiler present still detection/codegen absent implemented=0"
else
  fail "fake ARM64 compiler probe wrong (rc=$RC)"
fi
OUT="$(env V3_PROBE_RV64_CC="$TMP/fake-rv64" "$POLICY" probe rv64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = present ] && [ "$(field_of "$OUT" selection_result)" = EXPECTED-UNIMPLEMENTED ] && [ "$(field_of "$OUT" backend_file)" = absent ]; then
  pass "fake RV64 compiler present still all backend absent/EXPECTED-UNIMPLEMENTED"
else
  fail "fake RV64 compiler probe wrong (rc=$RC)"
fi
OUT="$(env V3_PROBE_CC=/nonexistent/compiler "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT"; then pass "missing compiler probe x64 degrades cleanly with nonclaim"; else fail "missing compiler probe x64 broke (rc=$RC)"; fi
OUT="$(env V3_PROBE_ARM64_CC=/nonexistent/compiler "$POLICY" probe arm64-crypto 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT"; then pass "missing compiler probe arm64-crypto degrades cleanly with nonclaim"; else fail "missing compiler probe arm64-crypto broke (rc=$RC)"; fi
OUT="$(env V3_PROBE_RV64_CC=/nonexistent/compiler "$POLICY" probe rv64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT"; then pass "missing compiler probe rv64 degrades cleanly with nonclaim"; else fail "missing compiler probe rv64 broke (rc=$RC)"; fi

# Manifest fail-closed tests in an isolated copy (never touch the real manifest).
mkdir -p "$TMP/schema/v3/scripts" "$TMP/schema/v3"
cp "$POLICY" "$TMP/schema/v3/scripts/platform_policy.sh"; chmod +x "$TMP/schema/v3/scripts/platform_policy.sh"
SCHEMA_POLICY="$TMP/schema/v3/scripts/platform_policy.sh"
SCHEMA_MAN="$TMP/schema/v3/platform_baseline.tsv"
REAL_MAN_SHA_BEFORE="$(sha256sum "$MANIFEST" | awk '{print $1}')"
schema_reject() { # label command...
  local label="$1"; shift
  local out="$TMP/schema/out" rc
  "$SCHEMA_POLICY" "$@" >"$out" 2>&1; rc=$?
  if [ "$rc" -ne 0 ] && grep -q 'invalid manifest' "$out" && ! grep -Eq 'implemented=1|target_implemented=1|runtime_support=yes|jit_support=yes' "$out"; then
    pass "schema rejection: $label (rc=$rc)"
  else
    fail "schema did not fail closed: $label (rc=$rc)"
    tail -5 "$out" | sed 's/^/  /'
  fi
}
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{print $1,$2,$3,$4,$5,$6,$7; next} {print}' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "truncated 7-field row rejected before capabilities" capabilities
"$SCHEMA_POLICY" probe x64 >"$TMP/schema/probe_out" 2>&1; RC=$?
if [ "$RC" -ne 0 ] && grep -q 'invalid manifest' "$TMP/schema/probe_out" && ! grep -q '^status=' "$TMP/schema/probe_out"; then pass "schema rejection: truncated manifest rejects probe x64 with no status output"; else fail "probe x64 did not fail closed on truncated manifest (rc=$RC)"; fi
printf '# comment only\n' > "$SCHEMA_MAN"
schema_reject "comment-only/headerless manifest rejected" capabilities
{ cat "$MANIFEST"; awk -F '\t' '/^arm64-crypto/{print}' "$MANIFEST"; } > "$SCHEMA_MAN"
schema_reject "duplicate manifest row rejected" capabilities
grep -v '^#   id' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "missing/malformed header rejected" list
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{print $0,"extra"; next} {print}' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "row with 12 fields rejected" capabilities
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$4=1} {print}' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "tampered baseline implemented=1 rejected" capabilities
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$10=1} {print}' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "tampered capability_implemented=1 rejected" capability x64_v3
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$4=1; $10=1} {print}' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "tampered both implemented/capability_implemented=1 rejected" capabilities
awk -F '\t' 'BEGIN{OFS="\t"} /^x86/{$4=1} {print}' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "tampered obsolete row implemented=1 rejected" capabilities
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$4="abc"} {print}' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "nonnumeric implemented field rejected" capabilities
awk -F '\t' 'BEGIN{OFS="\t"} /^arm64-crypto/{$9="implemented"} {print}' "$MANIFEST" > "$SCHEMA_MAN"
schema_reject "inconsistent capability_status=implemented rejected" capabilities
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$3="baseline_active"; $4=1; $9="implemented"; $10=1} {print}' "$MANIFEST" > "$SCHEMA_MAN"
OUT="$("$SCHEMA_POLICY" capabilities 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -qx 'implemented_baseline_targets: x64-v3' && printf '%s\n' "$OUT" | grep -qx 'capability_implemented_targets: x64-v3'; then
  pass "consistent temp manifest implemented=1 is manifest-derived in capabilities"
else
  fail "consistent temp manifest not derived correctly (rc=$RC)"
fi
if "$SCHEMA_POLICY" expect-unimplemented x64 >"$TMP/schema/exp_out" 2>&1; then
  fail "expect-unimplemented accepted consistently tampered implemented=1"
elif grep -q 'declares implemented=1' "$TMP/schema/exp_out"; then
  pass "expect-unimplemented x64 rejects consistently tampered implemented=1"
else
  fail "expect-unimplemented rejection missing implemented=1 diagnostic"
fi
mkdir -p "$TMP/no-manifest/v3/scripts"
cp "$POLICY" "$TMP/no-manifest/v3/scripts/platform_policy.sh"; chmod +x "$TMP/no-manifest/v3/scripts/platform_policy.sh"
if "$TMP/no-manifest/v3/scripts/platform_policy.sh" list >/dev/null 2>&1; then fail "missing-manifest temp copy accepted"; else pass "missing-manifest temp copy rejected nonzero"; fi
REAL_MAN_SHA_AFTER="$(sha256sum "$MANIFEST" | awk '{print $1}')"
if [ "$REAL_MAN_SHA_BEFORE" = "$REAL_MAN_SHA_AFTER" ]; then pass "schema negative tests did not mutate real manifest"; else fail "real manifest mutated by schema tests"; fi

# Candidate test suite reproduction (assert exact 72/0 claim).
LOG="$TMP/candidate_policy.log"
timeout 300 bash "$CANDIDATE_TEST" >"$LOG" 2>&1; RC=$?
CPASS="$(grep -c '^PASS ' "$LOG" 2>/dev/null || true)"
CFAIL="$(grep -c '^FAIL ' "$LOG" 2>/dev/null || true)"
if [ "$RC" -eq 0 ] && grep -qx 'platform policy tests: pass=72 fail=0' "$LOG" && grep -qx 'PLATFORM POLICY TESTS PASSED' "$LOG" && [ "$CPASS" = 72 ] && [ "$CFAIL" = 0 ]; then
  pass "candidate test_platform_policy.sh reproduces 72/72 PASS, fail=0"
else
  fail "candidate test_platform_policy.sh mismatch (rc=$RC pass=$CPASS fail=$CFAIL)"
  tail -10 "$LOG" | sed 's/^/  /'
fi
echo "--- candidate policy test output ---"; cat "$LOG"; echo "--- end candidate policy test output ---"

# Resolve a compiler for isolated make/preprocessor checks.
TEST_CC=""
for cand in "${CC:-}" gcc clang cc; do
  [ -n "$cand" ] || continue
  first="${cand%% *}"
  if command -v "$first" >/dev/null 2>&1; then TEST_CC="$cand"; break; fi
done
if [ -z "$TEST_CC" ]; then
  fail "no C compiler available for make/preprocessor policy checks"
else
  info "policy test compiler: $TEST_CC"
  NEG="$TMP/negcopy"
  mkdir -p "$NEG"
  cp -R "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" "$NEG/" || fail "cannot copy isolated negative-test tree"
  NEGSRC="$NEG/src"

  neg_obsolete_flag() { # label uppercase
    local label="$1" upper="$2" log rc
    log="$TMP/neg-$label.log"
    env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n "TARGET_CC=$TEST_CC -DLUAJIT_TARGET=LUAJIT_ARCH_${upper}" clean >"$log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ] && grep -q 'experimental v3 platform baseline policy' "$log" && grep -q "Obsolete target '$label' was removed" "$log" && grep -q 'Stage B' "$log" && ! grep -q 'WARNING: building obsolete' "$log" && ! grep -Eq 'dynasm\.lua|dnasm|host/buildvm|DYNASM|HOSTCC|BUILDVM' "$log"; then
      pass "isolated make -n rejects obsolete $label with Stage B policy and no build"
    else
      fail "isolated make -n obsolete $label wrong (rc=$rc)"
      tail -5 "$log" | sed 's/^/  /'
    fi
    log="$TMP/override-$label.log"
    env LUAJIT_ALLOW_OBSOLETE_TARGET=1 make -C "$NEGSRC" -n "TARGET_CC=$TEST_CC -DLUAJIT_TARGET=LUAJIT_ARCH_${upper}" clean >"$log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ] && grep -q 'experimental v3 platform baseline policy' "$log" && grep -q "Obsolete target '$label' was removed" "$log" && ! grep -q 'WARNING: building obsolete' "$log"; then
      pass "LUAJIT_ALLOW_OBSOLETE_TARGET=1 override does not resurrect $label"
    else
      fail "obsolete override path resurrected/misdiagnosed $label (rc=$rc)"
      tail -5 "$log" | sed 's/^/  /'
    fi
  }
  neg_obsolete_flag x86 X86
  neg_obsolete_flag arm ARM
  neg_obsolete_flag ppc PPC
  neg_obsolete_flag mips MIPS
  neg_obsolete_flag mips64 MIPS64

  for o in x86 arm ppc mips mips64; do
    log="$TMP/neg-ljarch-$o.log"
    env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n TARGET_LJARCH="$o" "TARGET_CC=$TEST_CC" clean >"$log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ] && grep -q "Obsolete target '$o' was removed" "$log" && grep -q 'Stage B' "$log"; then
      pass "isolated make -n rejects explicit TARGET_LJARCH=$o"
    else
      fail "explicit TARGET_LJARCH=$o not rejected (rc=$rc)"; tail -5 "$log" | sed 's/^/  /'
    fi
    log="$TMP/override-ljarch-$o.log"
    env LUAJIT_ALLOW_OBSOLETE_TARGET=1 make -C "$NEGSRC" -n TARGET_LJARCH="$o" "TARGET_CC=$TEST_CC" clean >"$log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ] && grep -q "Obsolete target '$o' was removed" "$log" && ! grep -q 'WARNING: building obsolete' "$log"; then
      pass "override does not bypass explicit TARGET_LJARCH=$o rejection"
    else
      fail "override bypassed explicit TARGET_LJARCH=$o (rc=$rc)"; tail -5 "$log" | sed 's/^/  /'
    fi
  done
  # Also verify make-variable form of the ignored override (not just env).
  if env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n "TARGET_CC=$TEST_CC -DLUAJIT_TARGET=LUAJIT_ARCH_X86" LUAJIT_ALLOW_OBSOLETE_TARGET=1 clean >"$TMP/override-var-x86.log" 2>&1; then
    fail "LUAJIT_ALLOW_OBSOLETE_TARGET=1 make variable resurrected x86"
  elif grep -q "Obsolete target 'x86' was removed" "$TMP/override-var-x86.log" && ! grep -q 'WARNING: building obsolete' "$TMP/override-var-x86.log"; then
    pass "LUAJIT_ALLOW_OBSOLETE_TARGET=1 make-variable form also ignored for x86"
  else
    fail "make-variable override x86 diagnostic wrong"
  fi

  # Legacy non-GC64 x64 via target CC / XCFLAGS / TARGET_CFLAGS and override.
  for method in "TARGET_CC=$TEST_CC -DLUAJIT_DISABLE_GC64" "XCFLAGS=-DLUAJIT_DISABLE_GC64" "TARGET_CFLAGS=-DLUAJIT_DISABLE_GC64"; do
    tag="$(printf '%s' "$method" | tr -c 'A-Za-z0-9' '_')"
    for ovr in 0 1; do
      log="$TMP/legacy-$tag-$ovr.log"
      if [ "$ovr" = 1 ]; then
        env LUAJIT_ALLOW_OBSOLETE_TARGET=1 make -C "$NEGSRC" -n "$method" clean >"$log" 2>&1; rc=$?
      else
        env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n "$method" clean >"$log" 2>&1; rc=$?
      fi
      if [ "$rc" -ne 0 ] && grep -q 'Legacy non-GC64 x64 target' "$log" && grep -q 'Stage B' "$log" && ! grep -q 'WARNING: building obsolete' "$log" && ! grep -Eq 'dynasm\.lua|DYNASM|HOSTCC|BUILDVM' "$log"; then
        if [ "$ovr" = 1 ]; then pass "override does not bypass legacy x64 rejection via $method"; else pass "isolated make -n rejects legacy non-GC64 x64 via $method"; fi
      else
        fail "legacy x64 method '$method' override=$ovr wrong (rc=$rc)"; tail -5 "$log" | sed 's/^/  /'
      fi
    done
  done

  # RV64 explicit selection and unknown targets.
  for spec in "rv64 rv64" "rv64-rva23 rv64-rva23"; do
    set -- $spec; lab="$1"; val="$2"
    log="$TMP/rv64-$lab.log"
    env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n TARGET_LJARCH="$val" "TARGET_CC=$TEST_CC" clean >"$log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ] && grep -q 'rv64-rva23 capability' "$log" && grep -q 'not implemented' "$log" && ! grep -q 'vm_rv64.dasc' "$log"; then
      pass "isolated make -n rejects TARGET_LJARCH=$val as unimplemented rv64-rva23 capability"
    else
      fail "TARGET_LJARCH=$val rejection wrong (rc=$rc)"; tail -5 "$log" | sed 's/^/  /'
    fi
    log="$TMP/rv64-override-$lab.log"
    env LUAJIT_ALLOW_OBSOLETE_TARGET=1 make -C "$NEGSRC" -n TARGET_LJARCH="$val" "TARGET_CC=$TEST_CC" clean >"$log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ] && grep -q 'rv64-rva23 capability' "$log"; then
      pass "override does not bypass TARGET_LJARCH=$val unimplemented rejection"
    else
      fail "override bypassed TARGET_LJARCH=$val (rc=$rc)"
    fi
  done
  for mac in LUAJIT_ARCH_RISCV64 LUAJIT_ARCH_RV64; do
    log="$TMP/macro-$mac.log"
    env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n "TARGET_CC=$TEST_CC -DLUAJIT_TARGET=$mac" clean >"$log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ] && grep -Eq 'No target architecture defined|Unsupported target architecture|Unsupported or removed target architecture' "$log" && ! grep -q 'vm_rv64.dasc' "$log"; then
      pass "$mac preprocessing selection fails honestly without fake backend"
    else
      fail "$mac selection rejection wrong (rc=$rc)"; tail -5 "$log" | sed 's/^/  /'
    fi
  done
  log="$TMP/unknown-ljarch.log"
  env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n TARGET_LJARCH=unknown "TARGET_CC=$TEST_CC" >"$log" 2>&1; rc=$?
  if [ "$rc" -ne 0 ] && grep -Eq 'No target architecture defined|Unsupported target architecture|Unsupported or removed target architecture|No rule to make target|missing separator' "$log"; then
    pass "unknown TARGET_LJARCH=unknown rejected nonzero (default make goal)"
  else
    fail "unknown TARGET_LJARCH=unknown selection accepted/misdiagnosed (rc=$rc)"; tail -8 "$log" | sed 's/^/  /'
  fi
  log="$TMP/unknown-macro.log"
  env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n "TARGET_CC=$TEST_CC -DLUAJIT_TARGET=99" clean >"$log" 2>&1; rc=$?
  if [ "$rc" -ne 0 ] && grep -Eq 'No target architecture defined|Unsupported target architecture|Unsupported or removed target architecture' "$log"; then
    pass "unknown LUAJIT_TARGET=99 preprocessing rejected nonzero"
  else
    fail "unknown LUAJIT_TARGET=99 selection accepted/misdiagnosed (rc=$rc)"; tail -8 "$log" | sed 's/^/  /'
  fi

  # Default x64 accepted, with/without inert override.
  for mode in no_override override; do
    log="$TMP/x64-accepted-$mode.log"
    if [ "$mode" = override ]; then
      env LUAJIT_ALLOW_OBSOLETE_TARGET=1 make -C "$NEGSRC" -n "TARGET_CC=$TEST_CC" clean >"$log" 2>&1; rc=$?
    else
      env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEGSRC" -n "TARGET_CC=$TEST_CC" clean >"$log" 2>&1; rc=$?
    fi
    if [ "$rc" -eq 0 ] && ! grep -q 'experimental v3 platform baseline policy' "$log"; then
      pass "default x64 accepted by make policy guard ($mode)"
    else
      fail "default x64 rejected/misdiagnosed ($mode rc=$rc)"; tail -5 "$log" | sed 's/^/  /'
    fi
  done

  # Direct lj_arch.h preprocessing guards (independent of Makefile findstring).
  cpp_run() { # out err args...
    local out="$1" err="$2"; shift 2
    "$TEST_CC" -I "$ROOT/src" "$@" -E -dM "$ROOT/src/lj_arch.h" >"$out" 2>"$err"
  }
  cpp_run "$TMP/cpp-native.out" "$TMP/cpp-native.err"; RC=$?
  if [ "$RC" -eq 0 ] && grep -qx '#define LJ_TARGET_X64 1' "$TMP/cpp-native.out" && grep -qx '#define LJ_TARGET_X86ORX64 1' "$TMP/cpp-native.out" && grep -qx '#define LJ_GC64 1' "$TMP/cpp-native.out" && grep -qx '#define LJ_FR2 1' "$TMP/cpp-native.out" && grep -qx '#define LJ_TARGET_GC64 1' "$TMP/cpp-native.out"; then
    pass "direct lj_arch.h preprocessing native x64 yields LJ_TARGET_X64/GC64=1/FR2=1"
  else
    fail "native x64 lj_arch.h preprocessing mismatch (rc=$RC)"
  fi
  for mac in X86 ARM PPC MIPS MIPS64 RISCV64; do
    cpp_run "$TMP/cpp-$mac.out" "$TMP/cpp-$mac.err" "-DLUAJIT_TARGET=LUAJIT_ARCH_$mac"; RC=$?
    if [ "$RC" -ne 0 ] && grep -q 'Unsupported target architecture' "$TMP/cpp-$mac.err" && ! grep -q 'LJ_TARGET_X64\|LJ_TARGET_ARM64' "$TMP/cpp-$mac.out"; then
      pass "direct lj_arch.h rejects removed/undefined LUAJIT_ARCH_$mac"
    else
      fail "LUAJIT_ARCH_$mac preprocessing not rejected correctly (rc=$RC)"; head -3 "$TMP/cpp-$mac.err" | sed 's/^/  /'
    fi
  done
  cpp_run "$TMP/cpp-legacy.out" "$TMP/cpp-legacy.err" -DLUAJIT_TARGET=LUAJIT_ARCH_X64 -DLUAJIT_DISABLE_GC64; RC=$?
  if [ "$RC" -ne 0 ] && grep -q 'Legacy non-GC64 x64 target was removed' "$TMP/cpp-legacy.err"; then
    pass "direct lj_arch.h rejects legacy non-GC64 x64 build"
  else
    fail "direct lj_arch.h legacy x64 rejection wrong (rc=$RC)"
  fi
  cpp_run "$TMP/cpp-unknown.out" "$TMP/cpp-unknown.err" -DLUAJIT_TARGET=99; RC=$?
  if [ "$RC" -ne 0 ] && grep -q 'Unsupported target architecture' "$TMP/cpp-unknown.err"; then
    pass "direct lj_arch.h rejects unknown numeric target"
  else
    fail "direct lj_arch.h unknown target rejection wrong (rc=$RC)"
  fi
  UNDEF_X64="-U__x86_64__ -U__x86_64 -U__amd64__ -U__amd64 -U__aarch64__ -U__arm__ -U__powerpc__ -U__mips__ -U__mips64__"
  # shellcheck disable=SC2086
  cpp_run "$TMP/cpp-arm64norm.out" "$TMP/cpp-arm64norm.err" $UNDEF_X64 -D__aarch64__; RC=$?
  if [ "$RC" -eq 0 ] && grep -qx '#define LJ_TARGET_ARM64 1' "$TMP/cpp-arm64norm.out" && grep -qx '#define LJ_GC64 1' "$TMP/cpp-arm64norm.out" && grep -qx '#define LJ_FR2 1' "$TMP/cpp-arm64norm.out" && ! grep -q 'LJ_TARGET_X64' "$TMP/cpp-arm64norm.out"; then
    pass "direct lj_arch.h accepts native-detected ARM64 with GC64=1/FR2=1"
  else
    fail "native ARM64 preprocessing mismatch (rc=$RC)"; head -3 "$TMP/cpp-arm64norm.err" | sed 's/^/  /'
  fi
  NAT_OK=1
  for spec in "x86 -D__i386__" "arm -D__arm__" "ppc -D__powerpc__" "mips -D__mips__" "mips64 -D__mips64__"; do
    set -- $spec; label="$1"; define="$2"
    # shellcheck disable=SC2086
    cpp_run "$TMP/cpp-native-$label.out" "$TMP/cpp-native-$label.err" $UNDEF_X64 "$define"; RC=$?
    if [ "$RC" -eq 0 ] || ! grep -q "Obsolete target '$label' was removed" "$TMP/cpp-native-$label.err"; then
      NAT_OK=0; fail "native-detected obsolete $label not rejected by lj_arch.h (rc=$RC)"
    fi
  done
  [ "$NAT_OK" = 1 ] && pass "direct lj_arch.h rejects native-detected obsolete x86/arm/ppc/mips/mips64 with Stage B diagnostics"

  # read-only proof for helper commands
  TREE_HASH_BEFORE="$(cd "$ROOT" && find v3 src dynasm -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | awk '{print $1}')"
  for args in "list" "describe x64" "is-baseline x64" "is-obsolete x86" "capabilities" "capability x64_v3" "expect-unimplemented rv64" "probe x64" "probe arm64-crypto" "probe rv64"; do
    # shellcheck disable=SC2086
    env V3_PROBE_CC="$TMP/fake-x64" V3_PROBE_ARM64_CC="$TMP/fake-arm64" V3_PROBE_RV64_CC="$TMP/fake-rv64" "$POLICY" $args >/dev/null 2>&1 || true
  done
  TREE_HASH_AFTER="$(cd "$ROOT" && find v3 src dynasm -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | awk '{print $1}')"
  if [ "$TREE_HASH_BEFORE" = "$TREE_HASH_AFTER" ]; then
    pass "policy helper/probe commands performed no source/manifest mutations"
  else
    fail "policy helper/probe commands mutated source/manifest files"
  fi
fi

# ===========================================================================
section "3. native x64 build, runtime, test/v3, matrix, crossbuild, doc_check, gate"
# ===========================================================================
if [ "$QUICK" = 1 ]; then
  info "V3_VERIFY_QUICK=1: skipping native build/test/matrix/crossbuild/gate stages"
else
  # Native x64 clean build in the candidate tree (required).
  LOG="$TMP/native_build.log"
  if ! make -C "$ROOT" clean >"$TMP/clean.log" 2>&1; then fail "root make clean failed"; fi
  timeout 600 make -C "$ROOT" -j"$JOBS" >"$LOG" 2>&1; RC=$?
  echo "--- native build log ---"; cat "$LOG"; echo "--- end native build log ---"
  WARN_COUNT="$(grep -ciE '(^|[^A-Za-z_])(warning|error):' "$LOG" || true)"
  if [ "$RC" -eq 0 ] && [ -x "$ROOT/src/luajit" ]; then
    pass "clean native x64 build (make clean && make -j$JOBS) succeeds (rc=0)"
  else
    fail "clean native x64 build failed (rc=$RC)"
  fi
  if [ "$RC" -eq 0 ] && [ "$WARN_COUNT" = 0 ] && ! grep -qiE 'warning:|error:|ROLLING|\$Format|Cannot determine rolling' "$LOG"; then
    pass "native build log has 0 warning/error lines and no ROLLING/version warning"
  else
    fail "native build log has warnings/errors/version warning (warn_error_lines=$WARN_COUNT)"
  fi
  if [ -x "$ROOT/src/luajit" ]; then
    VER_OUT="$(timeout 10 "$ROOT/src/luajit" -v 2>&1 || true)"
    echo "version_output=$VER_OUT"
    if printf '%s\n' "$VER_OUT" | grep -Fq "LuaJIT 2.1.$SOURCE_RELVER" && ! printf '%s\n' "$VER_OUT" | grep -q 'ROLLING'; then
      pass "native x64 binary version is LuaJIT 2.1.$SOURCE_RELVER (not ROLLING)"
    else
      fail "native binary version mismatch: $VER_OUT"
    fi
    BIN_SHA="$(sha256sum "$ROOT/src/luajit" | awk '{print $1}')"
    BIN_SIZE="$(stat -c '%s' "$ROOT/src/luajit" 2>/dev/null || echo unknown)"
    echo "native_binary_sha256=$BIN_SHA"
    echo "native_binary_size=$BIN_SIZE"
    if ! grep -aEq 'x64-v3|arm64-crypto|rv64-rva23|x64_v3|arm64_crypto|rv64_rva23|RISCV64' "$ROOT/src/luajit"; then
      pass "native binary contains no fake baseline capability identifiers"
    else
      fail "native binary contains baseline capability identifiers"
    fi
    cat > "$TMP/runtime_smoke.lua" <<LUA
local util = require("jit.util")
local st = assert(util.vmstats())
assert(jit.arch == "x64", "jit.arch=" .. tostring(jit.arch))
assert(type(jit.version) == "string" and jit.version:match("^LuaJIT 2%.1%."), "version=" .. tostring(jit.version))
assert(st.build and st.build.gc64 == true, "gc64 flag")
assert(st.build and st.build.ffi == true, "ffi flag")
local ffi = require("ffi")
assert(ffi.abi("64bit") and ffi.abi("gc64"), "ffi abi")
local f = assert(loadstring("return function(x) return x*2+1 end"))()
local d = assert(string.dump(f))
local g = assert(loadstring(d))
assert(g(20) == 41, "dump roundtrip")
print("runtime_smoke_ok version=" .. jit.version .. " arch=" .. jit.arch .. " gc64=" .. tostring(st.build.gc64) .. " ffi_64bit=" .. tostring(ffi.abi("64bit")) .. " ffi_gc64=" .. tostring(ffi.abi("gc64")))
LUA
    RT_OUT="$(cd "$ROOT" && env LUA_PATH= LUA_INIT= timeout 10 "$ROOT/src/luajit" "$TMP/runtime_smoke.lua" 2>&1)"; RC=$?
    echo "runtime_output=$RT_OUT"
    if [ "$RC" -eq 0 ] && printf '%s\n' "$RT_OUT" | grep -q "runtime_smoke_ok version=LuaJIT 2.1.$SOURCE_RELVER arch=x64 gc64=true ffi_64bit=true ffi_gc64=true"; then
      pass "native runtime reports jit.arch=x64, version epoch, GC64/FFI, dump roundtrip"
    else
      fail "native runtime smoke failed (rc=$RC): $RT_OUT"
    fi
  else
    fail "native binary missing; runtime checks skipped"
  fi

  # Direct test/v3/run.sh default (expect integrated 58 x 2 = 116 calls, rc 0).
  SCRIPT_COUNT="$(find "$ROOT/test/v3" -maxdepth 1 -type f -name '*.lua' | wc -l | tr -d ' ')"
  XI_SCRIPT_COUNT="$(find "$ROOT/test/v3" -maxdepth 1 -type f -name 'xi_ssa_*.lua' | wc -l | tr -d ' ')"
  LOG="$TMP/run_tests.log"
  timeout 900 env LUA_PATH= LUA_INIT= sh "$ROOT/test/v3/run.sh" >"$LOG" 2>&1; RC=$?
  CALL_COUNT="$(grep -c '^== test/v3/' "$LOG" 2>/dev/null || true)"
  TEST_FAIL_COUNT="$(grep -c '^FAIL ' "$LOG" 2>/dev/null || true)"
  EXPECTED_CALLS=$((EXPECTED_TEST_SCRIPTS * 2))
  echo "--- test/v3/run.sh log ---"; cat "$LOG"; echo "--- end test/v3/run.sh log ---"
  if [ "$SCRIPT_COUNT" = "$EXPECTED_TEST_SCRIPTS" ] && [ "$XI_SCRIPT_COUNT" = "$EXPECTED_XI_SCRIPTS" ] && \
     [ "$CALL_COUNT" = "$EXPECTED_CALLS" ] && [ "$TEST_FAIL_COUNT" = 0 ] && [ "$RC" -eq 0 ]; then
    pass "sh test/v3/run.sh default: $EXPECTED_TEST_SCRIPTS scripts (xi $EXPECTED_XI_SCRIPTS) x2 = $EXPECTED_CALLS invocations, RC=0, no flakes"
  else
    fail "sh test/v3/run.sh mismatch: scripts=$SCRIPT_COUNT xi=$XI_SCRIPT_COUNT calls=$CALL_COUNT expected=$EXPECTED_TEST_SCRIPTS/$EXPECTED_XI_SCRIPTS/$EXPECTED_CALLS FAIL=$TEST_FAIL_COUNT rc=$RC"
  fi

  # matrix.sh default/noffi/gc64.
  LOG="$TMP/matrix.log"
  timeout 1200 env -u V3_TESTS_DIR LUAJIT_ARENA=/nonexistent/luajit-arena V3_JOBS="$JOBS" SOURCE_DATE_EPOCH="$SOURCE_RELVER" bash "$MATRIX" >"$LOG" 2>&1; RC=$?
  echo "--- matrix.sh log ---"; cat "$LOG"; echo "--- end matrix.sh log ---"
  MFAIL="$(grep -c '^FAIL ' "$LOG" 2>/dev/null || true)"
  if [ "$RC" -eq 0 ] && grep -qx 'matrix: pass=60 skip=3 fail=0' "$LOG" && grep -qx 'MATRIX CHECKS PASSED' "$LOG" && [ "$MFAIL" = 0 ] && \
     grep -q '^PASS build default ' "$LOG" && grep -q '^PASS build noffi ' "$LOG" && grep -q '^PASS build gc64 ' "$LOG" && \
     grep -q '^PASS runtime flags default ' "$LOG" && grep -q '^PASS runtime flags noffi ' "$LOG" && grep -q '^PASS runtime flags gc64 ' "$LOG"; then
    pass "matrix.sh variants default/noffi/gc64: pass=60 skip=3 fail=0"
  else
    fail "matrix.sh accounting/runtime mismatch (rc=$RC FAIL=$MFAIL)"
  fi

  # crossbuild.sh default x64+arm64 static accounting.
  LOG="$TMP/crossbuild_default.log"
  timeout 900 env -u LUAJIT_ALLOW_OBSOLETE_TARGET -u V3_CROSS_TARGETS -u V3_CROSS_MODE -u CROSS \
    V3_JOBS="$JOBS" SOURCE_DATE_EPOCH="$SOURCE_RELVER" bash "$CROSSBUILD" >"$LOG" 2>&1; RC=$?
  echo "--- crossbuild.sh default log ---"; cat "$LOG"; echo "--- end crossbuild.sh default log ---"
  if [ "$RC" -eq 0 ] && grep -qx 'CROSSBUILD CHECKS PASSED' "$LOG" && \
     grep -qx 'crossbuild: targets=x64 arm64' "$LOG" && \
     grep -qx 'crossbuild: pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0' "$LOG" && \
     grep -q '^PASS full native build x64$' "$LOG" && grep -q '^PASS run x64 smoke (native)$' "$LOG" && \
     grep -q '^SKIP full cross build arm64' "$LOG" && \
     grep -q '^PASS static dasc/dynasm arm64' "$LOG" && grep -q '^PASS static VM generation arm64' "$LOG" && \
     ! grep -Eq '^PASS (full cross build arm64|run arm64)' "$LOG"; then
    pass "crossbuild.sh default x64+arm64: pass=4 skip=1 fail=0; arm64 static only, no runtime claim"
  else
    fail "crossbuild.sh default accounting/log mismatch (rc=$RC)"
  fi

  # crossbuild.sh explicit obsolete+rv64 with build-tool hook path: no invocations.
  HOOK="$TMP/hookbin"; mkdir -p "$HOOK"
  for tool in make gcc cc clang zig dasc buildvm; do
    printf '#!/bin/sh\necho invoked > "%s/hook-%s"\nexit 97\n' "$HOOK" "$tool" > "$HOOK/$tool"
    chmod +x "$HOOK/$tool"
  done
  for ovr in 0 1; do
    rm -f "$HOOK"/hook-*
    LOG="$TMP/crossbuild_obsolete_$ovr.log"
    if [ "$ovr" = 1 ]; then
      timeout 60 env LUAJIT_ALLOW_OBSOLETE_TARGET=1 V3_CROSS_TARGETS='x86 arm ppc mips mips64 rv64' \
        SOURCE_DATE_EPOCH="$SOURCE_RELVER" PATH="$HOOK:/usr/bin:/bin" bash "$CROSSBUILD" >"$LOG" 2>&1; RC=$?
    else
      timeout 60 env -u LUAJIT_ALLOW_OBSOLETE_TARGET V3_CROSS_TARGETS='x86 arm ppc mips mips64 rv64' \
        SOURCE_DATE_EPOCH="$SOURCE_RELVER" PATH="$HOOK:/usr/bin:/bin" bash "$CROSSBUILD" >"$LOG" 2>&1; RC=$?
    fi
    HOOK_HITS="$(find "$HOOK" -name 'hook-*' -print | tr '\n' ' ')"
    OBS_ALL_OK=1
    for o in x86 arm ppc mips mips64; do
      grep -q "^EXPECTED-REMOVED obsolete target $o" "$LOG" || OBS_ALL_OK=0
    done
    grep -q '^EXPECTED-UNIMPLEMENTED policy-only target rv64' "$LOG" || OBS_ALL_OK=0
    grep -qx 'crossbuild: pass=0 skip=0 fail=0 expected_removed=5 expected_unimplemented=1' "$LOG" || OBS_ALL_OK=0
    ! grep -Eq '^(PASS|SKIP) ' "$LOG" || OBS_ALL_OK=0
    [ -z "$HOOK_HITS" ] || OBS_ALL_OK=0
    if [ "$RC" -eq 0 ] && [ "$OBS_ALL_OK" = 1 ]; then
      if [ "$ovr" = 1 ]; then pass "crossbuild explicit obsolete+rv64 with override=1: expected-removed/unimplemented accounting, no make/gcc/buildvm"; else pass "crossbuild explicit obsolete+rv64: expected_removed=5 expected_unimplemented=1, no make/gcc/buildvm/PASS/SKIP"; fi
    else
      fail "crossbuild explicit obsolete+rv64 accounting/hook failure (override=$ovr rc=$RC hooks='$HOOK_HITS')"
      tail -20 "$LOG" | sed 's/^/  /'
    fi
  done

  # doc_check.sh
  LOG="$TMP/doc_check.log"
  timeout 120 bash "$DOC_CHECK" >"$LOG" 2>&1; RC=$?
  echo "--- doc_check.sh log ---"; cat "$LOG"; echo "--- end doc_check.sh log ---"
  if [ "$RC" -eq 0 ] && grep -qx 'doc_check: failures=0' "$LOG" && grep -qx 'DOC CHECK PASSED' "$LOG" && ! grep -q '^FAIL ' "$LOG" && \
     grep -qx "doc_check: tree test/v3 scripts=$EXPECTED_TEST_SCRIPTS xi=$EXPECTED_XI_SCRIPTS quick=$((EXPECTED_TEST_SCRIPTS - 2))" "$LOG" && \
     grep -qx "doc_check: tree ASan selector files=$EXPECTED_ASAN_SELECTOR invocations=$((EXPECTED_ASAN_SELECTOR * 2))" "$LOG" && \
     grep -qx 'PASS no stale claim: stale removed-backend claims (non-proof docs)' "$LOG" && \
     grep -qx 'PASS no stale claim: root README unqualified obsolete-backend runtime validation' "$LOG" && \
     grep -qx 'PASS no stale claim: stale M3-only JIT rejection message' "$LOG"; then
    pass "doc_check.sh reports failures=0 / DOC CHECK PASSED; tree $EXPECTED_TEST_SCRIPTS/xi$EXPECTED_XI_SCRIPTS/quick$((EXPECTED_TEST_SCRIPTS - 2)), ASan $EXPECTED_ASAN_SELECTOR x2=$((EXPECTED_ASAN_SELECTOR * 2)), Stage B/M3 stale-doc guards pass"
  else
    fail "doc_check.sh failed or count/guard mismatch (rc=$RC)"
  fi

  # gate.sh reasonable env (selfhost + v3 JIT + test/v3 + docs).
  if [ "$SKIP_GATE" = 1 ]; then
    info "V3_VERIFY_SKIP_GATE=1: skipping gate.sh run"
  else
    LOG="$TMP/gate.log"
    timeout 1500 env V3_CHECK_LJ2=0 V3_CHECK_LJ3=0 V3_CHECK_51=0 V3_CHECK_BENCH=0 \
      V3_CHECK_SELFHOST=1 V3_CHECK_DOCS=1 \
      bash "$GATE" "$ROOT/src/luajit" >"$LOG" 2>&1; RC=$?
    echo "--- gate.sh log ---"; cat "$LOG"; echo "--- end gate.sh log ---"
    GFAIL="$(grep -c '^FAIL ' "$LOG" 2>/dev/null || true)"
    if [ "$RC" -eq 0 ] && grep -qx 'ALL GATE CHECKS PASSED' "$LOG" && [ "$GFAIL" = 0 ] && \
       grep -q '^PASS selfhost tests$' "$LOG" && grep -q 'PASS doc_check' "$LOG"; then
      pass "gate.sh selfhost+v3 JIT+test/v3+docs: ALL GATE CHECKS PASSED, failures=0"
    else
      fail "gate.sh failure (rc=$RC FAIL=$GFAIL)"
    fi
  fi
fi

# ===========================================================================
section "4. documentation honesty, future #1092 boundaries, workflow audit"
# ===========================================================================
CORE_DOCS="README.md v3/README.md v3/docs/PLATFORM_BASELINE.md v3/docs/CI_GATE.md v3/docs/V3_STATUS.md v3/docs/V3_DESIGN.md v3/scripts/README.md doc/install.html"
MISSING_DOC=""
for f in $CORE_DOCS; do [ -s "$ROOT/$f" ] || MISSING_DOC="$MISSING_DOC $f"; done
if [ -z "$MISSING_DOC" ]; then pass "all Stage B/C docs and install page present"; else fail "missing docs:$MISSING_DOC"; fi
if grep -q 'not #1092 consensus' "$ROOT/v3/docs/PLATFORM_BASELINE.md" && \
   grep -q 'experimental v3 tree cleanup, not an' "$ROOT/v3/docs/PLATFORM_BASELINE.md" && \
   grep -q 'upstream LuaJIT removal' "$ROOT/v3/docs/PLATFORM_BASELINE.md" && \
   grep -q 'ARM64_QEMU_VALIDATION.md' "$ROOT/v3/docs/PLATFORM_BASELINE.md" && \
   grep -Eq 'RV64 remains unbuilt/unvalidated|RV64.*unvalidated' "$ROOT/v3/docs/PLATFORM_BASELINE.md" && \
   grep -q 'implemented=0' "$ROOT/v3/docs/PLATFORM_BASELINE.md"; then
  pass "PLATFORM_BASELINE declares experimental/not #1092/not upstream/implemented=0/ARM64 QEMU validation + RV64 unvalidated"
else
  fail "PLATFORM_BASELINE missing consensus/upstream/nonclaim/QEMU/runtime honesty wording"
fi
if grep -q '非 #1092 共识' "$ROOT/v3/docs/V3_STATUS.md" && grep -q '不是上游 LuaJIT 删除' "$ROOT/v3/docs/V3_STATUS.md" && grep -q 'ARM64 QEMU 运行期验证' "$ROOT/v3/docs/V3_STATUS.md" && grep -q 'RV64 仍未验证' "$ROOT/v3/docs/V3_STATUS.md" && grep -q 'implemented=0' "$ROOT/v3/docs/V3_STATUS.md"; then
  pass "V3_STATUS declares experimental/not #1092/not upstream/implemented=0/ARM64 QEMU validation + RV64 unvalidated"
else
  fail "V3_STATUS missing consensus/upstream/nonclaim/QEMU/runtime honesty wording"
fi
if grep -q '非 #1092 共识' "$ROOT/README.md" && grep -Eq '非上游 #1092 共识|不是上游 #1092 共识' "$ROOT/README.md" && \
   grep -q 'ARM64_QEMU_VALIDATION.md' "$ROOT/v3/README.md" && grep -q 'RV64 remains untested\|RV64 仍未验证' "$ROOT/v3/README.md"; then
  pass "root/v3 README carry not #1092/not upstream/ARM64 QEMU validation/RV64 non-claims"
else
  fail "root/v3 README non-claim/QEMU honesty wording missing"
fi
if grep -q 'implemented=0' "$ROOT/v3/docs/CI_GATE.md" && grep -q 'not #1092 consensus' "$ROOT/v3/docs/CI_GATE.md" && \
   grep -q 'implemented=0' "$ROOT/v3/docs/V3_DESIGN.md" && grep -q '非 #1092' "$ROOT/v3/docs/V3_DESIGN.md" && \
   grep -q 'implemented=0' "$ROOT/v3/scripts/README.md"; then
  pass "CI_GATE/V3_DESIGN/scripts README document implemented=0/no support; CI_GATE+V3_DESIGN state not #1092"
else
  fail "CI_GATE/V3_DESIGN/scripts README non-claim wording incomplete"
fi
if grep -q 'removed in Stage B' "$ROOT/doc/install.html" && grep -q 'only x64 and arm64' "$ROOT/doc/install.html" && grep -q 'vm_x86.dasc' "$ROOT/doc/install.html"; then
  pass "doc/install.html states obsolete PS3/PS Vita/Xbox360 paths removed and x64/arm64 only"
else
  fail "doc/install.html Stage B wording incomplete"
fi

# Stale old-support/current-state claims identified by independent inspection.
STALE=0
if grep -q 'ARM32 has a compile-time assertion in `src/lj_dispatch.h`' "$ROOT/v3/docs/CI_GATE.md"; then
  fail "CI_GATE.md still claims an ARM32 compile-time assertion exists in src/lj_dispatch.h (removed in Stage B)"
  STALE=1
fi
if grep -q 'DISPATCH_GL(strempty/tmpbuf/tmptv)' "$ROOT/v3/docs/CI_GATE.md"; then
  fail "CI_GATE.md still documents obsolete ARM32 rotated-immediate assertion offsets"
  STALE=1
fi
if grep -q 'ARM dispatch padding 静态断言' "$ROOT/v3/docs/V3_DESIGN.md"; then
  fail "V3_DESIGN.md still lists ARM dispatch padding static assertion as current tooling"
  STALE=1
fi
if grep -q 'x86-32 multilib 运行验证' "$ROOT/README.md"; then
  fail "root README still carries unqualified x86-32 multilib runtime validation claim"
  STALE=1
fi
if grep -q 'x86-32 多库运行期验证通过' "$ROOT/v3/docs/V3_STATUS.md"; then
  fail "V3_STATUS still carries unqualified x86-32 multilib runtime validation claim"
  STALE=1
fi
if grep -q '已为 x86/ARM/ARM64/MIPS/MIPS64/PPC DynASM' "$ROOT/v3/docs/V3_STATUS.md"; then
  fail "V3_STATUS still claims removed x86/ARM/MIPS/PPC DynASM backends implement opcodes without historical qualifier"
  STALE=1
fi
if [ "$STALE" = 0 ]; then
  pass "no stale ARM32 assertion / x86-32 multilib / removed-backend support claims found"
fi

# Workflow audit.
WF_JOBS="$(awk 'BEGIN{j=0} /^jobs:/{j=1;next} j && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ {line=$0; sub(/^  /,"",line); sub(/:[[:space:]]*$/,"",line); print line}' "$WORKFLOW" | sort | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
if [ "$WF_JOBS" = "arena-bench build-matrix cross-arch platform-policy sanitizer x86_64-gate" ]; then
  pass "workflow has exactly 6 jobs including platform-policy and sanitizer"
else
  fail "workflow jobs mismatch: '$WF_JOBS'"
fi
awk '/^  platform-policy:/{f=1} f && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ && !/^  platform-policy:/{exit} f{print}' "$WORKFLOW" > "$TMP/wf_policy.txt"
if grep -q 'Stage B' "$TMP/wf_policy.txt" && grep -q 'Stage C' "$TMP/wf_policy.txt" && grep -q 'test_platform_policy.sh' "$TMP/wf_policy.txt"; then
  pass "workflow platform-policy job labels Stage B/C and runs test_platform_policy.sh"
else
  fail "workflow platform-policy job content/label mismatch"
fi
awk '/^  cross-arch:/{f=1} f && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ && !/^  cross-arch:/{exit} f{print}' "$WORKFLOW" > "$TMP/wf_cross.txt"
WF_TARGETS="$(grep -E '^[[:space:]]*- target:' "$TMP/wf_cross.txt" | awk '{print $3}' | sort | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
if [ "$WF_TARGETS" = "arm64 x64" ] && ! grep -Eq 'target: *(x86|arm|ppc|mips|mips64|rv64)([[:space:]]|$)' "$TMP/wf_cross.txt" && \
   grep -q 'gcc-aarch64-linux-gnu' "$TMP/wf_cross.txt" && grep -q 'qemu-user-static' "$TMP/wf_cross.txt" && \
   ! grep -Eq 'gcc-multilib|gcc-arm-linux|gcc-powerpc|gcc-mips' "$TMP/wf_cross.txt"; then
  pass "workflow cross-arch matrix only x64/arm64 with matching toolchains, no obsolete package installs"
else
  fail "workflow cross-arch matrix mismatch: targets='$WF_TARGETS'"
fi
if ! grep -q 'rv64' "$WORKFLOW"; then pass "workflow has no fake rv64 build/job"; else fail "workflow mentions rv64"; fi
for script in gate.sh ci.sh asan.sh crossbuild.sh matrix.sh doc_check.sh platform_policy.sh test_platform_policy.sh; do
  grep -q "v3/scripts/$script" "$WORKFLOW" || fail "workflow shell syntax list missing $script"
done
if grep -q 'v3/scripts/test_platform_policy.sh' "$WORKFLOW"; then pass "workflow shell-syntax coverage includes policy scripts"; else fail "workflow shell syntax coverage missing policy scripts"; fi
if bash -n "$ROOT/v3/scripts/verify_platform_b.sh"; then pass "verify_platform_b.sh passes bash -n syntax check"; else fail "verify_platform_b.sh syntax check failed"; fi
if command -v sh >/dev/null 2>&1 && sh -n "$ROOT/test/v3/run.sh"; then pass "test/v3/run.sh passes sh -n syntax check"; else fail "test/v3/run.sh syntax check failed"; fi

# Audit fix fail-closed doc_check guards remain present.
DOC_GUARD_OK=1
grep -q 'if ! command -v awk' "$ROOT/v3/scripts/doc_check.sh" || DOC_GUARD_OK=0
grep -q 'stale_removed_backend=' "$ROOT/v3/scripts/doc_check.sh" || DOC_GUARD_OK=0
grep -q 'x86-32 multilib 运行验证' "$ROOT/v3/scripts/doc_check.sh" || DOC_GUARD_OK=0
grep -q 'stale M3-only JIT rejection message' "$ROOT/v3/scripts/doc_check.sh" || DOC_GUARD_OK=0
if [ "$DOC_GUARD_OK" = 1 ]; then
  pass "doc_check.sh retains fail-closed awk guard and Stage B/M3 stale-doc guards"
else
  fail "doc_check.sh missing fail-closed awk guard or Stage B/M3 stale-doc guards"
fi

# Stage C verifier-owned harness/proof freshness after Stage B.
# Historical Stage C FAIL->fix PASS record must remain preserved.
if grep -q 'Stage B post-removal historical annotation' "$ROOT/v3/docs/PLATFORM_C_PROOF.md" 2>/dev/null && \
   grep -q 'verify_platform_c: historical Stage C harness' "$ROOT/v3/scripts/verify_platform_c.sh" && \
   grep -q 'RESOLVED' "$ROOT/v3/docs/PLATFORM_C_PROOF.md" && \
   grep -q '4b8eaab' "$ROOT/v3/docs/PLATFORM_C_PROOF.md"; then
  pass "Stage C harness/proof marked historical Stage B-aware while preserving FAIL->fix PASS record"
else
  fail "Stage C harness/proof not clearly marked historical/Stage B-aware or historical record lost"
fi

# ===========================================================================
section "5. source integrity and summary"
# ===========================================================================
INTEGRITY_OK=1
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if [ ! -f "$ROOT/$f" ]; then
    INTEGRITY_OK=0; fail "pre-existing source file disappeared: $f"
  else
    now="$(cd "$ROOT" && sha256sum "$f" | awk '{print $1}')"
    old="$(awk -v p="$f" '$2==p {print $1; exit}' "$TMP/pre_hashes.txt")"
    if [ "$old" != "$now" ]; then INTEGRITY_OK=0; fail "pre-existing source file modified: $f"; fi
  fi
done < "$TMP/pre_files.txt"
if [ "$INTEGRITY_OK" = 1 ]; then pass "all pre-existing candidate files unchanged by verification harness"; fi

echo
echo "verify_platform_b: pass=$PASS fail=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "PLATFORM B VERIFICATION PASSED"
  exit 0
fi
echo "PLATFORM B VERIFICATION FAILED"
exit 1
