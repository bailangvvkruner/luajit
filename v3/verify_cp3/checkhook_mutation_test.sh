#!/usr/bin/env bash
# CP3 runtime negative mutation sensitivity check for the consolidated
# checkhook gate. Copies gate and probe into a temporary directory, flips only
# the probe fault anchor in the temporary probe, and runs the temporary gate
# copy against the real candidate root. The repository tree is never mutated;
# the original manifest/source guards remain intact. The mutated gate must
# fail at runtime on the faulted probe.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="${TMPDIR:-/tmp}/lj3_cp3_ch_mut.$$"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT HUP INT TERM
command -v timeout >/dev/null 2>&1 || {
  echo "FAIL cp3_checkhook_mutation timeout missing"; exit 2
}
mkdir -p "$TMP" || exit 2
ORIG_PROBE="$ROOT/v3/verify_cp3/checkhook_probe.lua"
ORIG_GATE="$ROOT/v3/verify_cp3/checkhook_gate.sh"
[ -f "$ORIG_PROBE" ] || { echo "FAIL cp3_checkhook_mutation missing probe"; exit 2; }
[ -f "$ORIG_GATE" ] || { echo "FAIL cp3_checkhook_mutation missing gate"; exit 2; }
orig_hash=$(sha256sum "$ORIG_PROBE" | awk '{print $1}')

cp "$ORIG_PROBE" "$TMP/mutated_probe.lua" || exit 2
sed 's/local HARNESS_FAULT_MARKER = false -- CP3_CHECKHOOK_MUTATION_ANCHOR/local HARNESS_FAULT_MARKER = true -- CP3_CHECKHOOK_MUTATION_ANCHOR/' \
  "$ORIG_PROBE" > "$TMP/mutated_probe.lua" || exit 2
if ! grep -q 'HARNESS_FAULT_MARKER = true -- CP3_CHECKHOOK_MUTATION_ANCHOR' \
     "$TMP/mutated_probe.lua"; then
  echo "FAIL cp3_checkhook_mutation could not flip probe anchor"; exit 1
fi

sed -e "s|^ROOT=.*|ROOT=\"$ROOT\"|" \
    -e "s|^PROBE_REL=.*|PROBE_REL=\"$TMP/mutated_probe.lua\"|" \
    "$ORIG_GATE" > "$TMP/checkhook_gate_mut.sh" || exit 2
if ! grep -q "^PROBE_REL=\"$TMP/mutated_probe.lua\"" "$TMP/checkhook_gate_mut.sh" ||
   ! grep -q "^ROOT=\"$ROOT\"" "$TMP/checkhook_gate_mut.sh"; then
  echo "FAIL cp3_checkhook_mutation could not prepare temporary gate copy"; exit 1
fi
if ! bash -n "$TMP/checkhook_gate_mut.sh"; then
  echo "FAIL cp3_checkhook_mutation temporary gate syntax"; exit 1
fi

timeout 3600 env CP3_RELVER="${CP3_RELVER:-}" bash "$TMP/checkhook_gate_mut.sh" \
  > "$TMP/mut_gate.log" 2>&1
mut_rc=$?
cat "$TMP/mut_gate.log"
echo "CP3_CHECKHOOK_MUTATED_GATE_RC=$mut_rc"
if [ "$mut_rc" -eq 0 ]; then
  echo "FAIL cp3_checkhook_mutation mutated gate unexpectedly exited 0"; exit 1
fi
if grep -q '^FAIL CP3 driver precheck' "$TMP/mut_gate.log" ||
   grep -q '^FAIL post-M9 frozen manifest' "$TMP/mut_gate.log"; then
  echo "FAIL cp3_checkhook_mutation failed at precheck instead of runtime probe"
  exit 1
fi
if ! grep -q '^FAIL cp3_checkhook_probe .*CP3_CHECKHOOK_MUTATION_ANCHOR active' \
     "$TMP/mut_gate.log"; then
  echo "FAIL cp3_checkhook_mutation missing runtime anchor failure line"
  tail -30 "$TMP/mut_gate.log"; exit 1
fi
if ! grep -q '^FAIL CP3 checkhook probe rc=' "$TMP/mut_gate.log"; then
  echo "FAIL cp3_checkhook_mutation missing probe failure aggregate"
  tail -30 "$TMP/mut_gate.log"; exit 1
fi
if ! grep -q '^FAIL xi_cp3_checkhook_gate' "$TMP/mut_gate.log"; then
  echo "FAIL cp3_checkhook_mutation missing gate summary failure"
  tail -30 "$TMP/mut_gate.log"; exit 1
fi
after_hash=$(sha256sum "$ORIG_PROBE" | awk '{print $1}')
if [ "$orig_hash" != "$after_hash" ]; then
  echo "FAIL cp3_checkhook_mutation repository probe changed unexpectedly"; exit 1
fi
grep -q 'local HARNESS_FAULT_MARKER = false -- CP3_CHECKHOOK_MUTATION_ANCHOR' \
  "$ORIG_PROBE" || {
  echo "FAIL cp3_checkhook_mutation repository anchor unexpectedly changed"; exit 1; }
echo "PASS cp3_checkhook_mutation mutated_gate_rc=$mut_rc probe_sha_unchanged=yes"
exit 0
