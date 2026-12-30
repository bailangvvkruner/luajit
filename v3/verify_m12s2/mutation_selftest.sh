#!/usr/bin/env bash
# Verifier-owned M12-S2 harness mutation self-test (no LuaJIT build/test).
# Exercises fail-closed manifest/freeze/driver and comparator mutations.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
TMP="$(mktemp -d /tmp/lj3_m12s2_selftest.XXXXXX)" || {
  echo "FAIL m12s2_mutation_selftest mktemp failed" >&2; exit 2;
}
cleanup() { rm -rf -- "$TMP" 2>/dev/null || true; }
trap cleanup EXIT HUP INT TERM
mutations=0
harness_tests=0
fail() { echo "FAIL m12s2_mutation_selftest $*" >&2; exit 1; }

expect_fail() {
  local label="$1"; shift
  local out="$TMP/$label.out" err="$TMP/$label.err"
  if "$@" >"$out" 2>"$err"; then
    echo "FAIL m12s2_mutation_selftest expected failure but passed: $label" >&2
    cat "$out" >&2 || true; cat "$err" >&2 || true
    exit 1
  fi
  mutations=$((mutations + 1))
}
expect_pass() {
  local label="$1"; shift
  local out="$TMP/$label.out" err="$TMP/$label.err"
  if ! "$@" >"$out" 2>"$err"; then
    echo "FAIL m12s2_mutation_selftest expected pass but failed: $label" >&2
    cat "$out" >&2 || true; cat "$err" >&2 || true
    exit 1
  fi
  harness_tests=$((harness_tests + 1))
}

# ---- synthetic candidate manifest/root fail-closed tests ----
ROOT="$TMP/root"
mkdir -p "$ROOT"
printf 'alpha\n' > "$ROOT/a.txt"
printf 'beta\n' > "$ROOT/b.txt"
HA=$(sha256sum "$ROOT/a.txt" | awk '{print $1}')
HB=$(sha256sum "$ROOT/b.txt" | awk '{print $1}')
BASE_COMMIT=488d3d75ad4269b62a004eb94e375c24d9a49725
BASE_TREE=3eedf901c9aee80657584bf18eb82dfa314449c6
CCOMMIT=1111111111111111111111111111111111111111
CTREE=2222222222222222222222222222222222222222
CRELVER=1798603470
write_manifest() {
  local path="$1" cstatus="${2:-FROZEN}" cextra="${3:-}"
  {
    echo "# M12-S2 verifier-owned manifest v1"
    echo "# KIND=CANDIDATE"
    echo "# COMMIT=$CCOMMIT"
    echo "# TREE=$CTREE"
    echo "# RELVER=$CRELVER"
    echo "# BASE_COMMIT=$BASE_COMMIT"
    echo "# BASE_TREE=$BASE_TREE"
    echo "# BASE_PIN=$BASE_COMMIT"
    echo "# BASE_TREE_PIN=$BASE_TREE"
    if [ -n "$cextra" ]; then echo "$cextra"; fi
    echo "# STATUS=$cstatus"
    printf '%s  a.txt\n' "$HA"
    printf '%s  b.txt\n' "$HB"
  } > "$path"
}
mf="$TMP/candidate_manifest.sha256"
write_manifest "$mf"
msum="$(sha256sum "$mf" | awk '{print $1}')"
expect_pass manifest_candidate_ok bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$mf" --expected-sha256 "$msum"
expect_fail manifest_bad_expected_sha bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$mf" --expected-sha256 "$(printf '0%.0s' $(seq 1 64))"
write_manifest "$TMP/missing_header.sha256" FROZEN "# COMMIT=$CCOMMIT"
# duplicate header
cp "$mf" "$TMP/dup_header.sha256"
printf '# COMMIT=%s\n' "$CCOMMIT" >> "$TMP/dup_header.sha256"
DSUM=$(sha256sum "$TMP/dup_header.sha256" | awk '{print $1}')
expect_fail manifest_dup_header bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/dup_header.sha256" --expected-sha256 "$DSUM"
# mixed pending + hash
cp "$mf" "$TMP/mixed_pending.sha256"
printf '<PENDING_FREEZE>  future-file\n' >> "$TMP/mixed_pending.sha256"
MIXSUM=$(sha256sum "$TMP/mixed_pending.sha256" | awk '{print $1}')
expect_fail manifest_mixed_pending bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/mixed_pending.sha256" --expected-sha256 "$MIXSUM"
# pending-only manifest strict rejects, --allow-pending parses as pending
{
  echo "# M12-S2 verifier-owned manifest v1"
  echo "# KIND=CANDIDATE"
  echo "# COMMIT=<PENDING_FREEZE>"
  echo "# TREE=<PENDING_FREEZE>"
  echo "# RELVER=<PENDING_FREEZE>"
  echo "# BASE_COMMIT=$BASE_COMMIT"
  echo "# BASE_TREE=$BASE_TREE"
  echo "# BASE_PIN=$BASE_COMMIT"
  echo "# BASE_TREE_PIN=$BASE_TREE"
  echo "# STATUS=PENDING_FREEZE"
  echo "<PENDING_FREEZE>  pending.txt"
} > "$TMP/pending.sha256"
expect_fail manifest_pending_strict bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/pending.sha256" --expected-sha256 x
expect_pass manifest_pending_allow bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/pending.sha256" --allow-pending
# hash mismatch after content change
mkdir -p "$TMP/root_mut"
printf 'alpha-mutated\n' > "$TMP/root_mut/a.txt"
printf 'beta\n' > "$TMP/root_mut/b.txt"
expect_fail manifest_hash_mismatch bash "$HERE/manifest_check.sh" candidate \
  --root "$TMP/root_mut" --manifest "$mf" --expected-sha256 "$msum"
# missing STATUS header
{
  echo "# M12-S2 verifier-owned manifest v1"
  echo "# KIND=CANDIDATE"
  echo "# COMMIT=$CCOMMIT"
  echo "# TREE=$CTREE"
  echo "# RELVER=$CRELVER"
  echo "# BASE_COMMIT=$BASE_COMMIT"
  echo "# BASE_TREE=$BASE_TREE"
  echo "# BASE_PIN=$BASE_COMMIT"
  echo "# BASE_TREE_PIN=$BASE_TREE"
  printf '%s  a.txt\n' "$HA"
  printf '%s  b.txt\n' "$HB"
} > "$TMP/missing_status.sha256"
MSSUM=$(sha256sum "$TMP/missing_status.sha256" | awk '{print $1}')
expect_fail manifest_missing_header bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/missing_status.sha256" --expected-sha256 "$MSSUM"
# unexpected extra file
printf 'extra\n' > "$ROOT/c.txt"
expect_fail manifest_extra_file bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$mf" --expected-sha256 "$msum"
rm -f "$ROOT/c.txt"
# duplicate entry line
cp "$mf" "$TMP/dup_entry.sha256"
printf '%s  a.txt\n' "$HA" >> "$TMP/dup_entry.sha256"
DUPESUM=$(sha256sum "$TMP/dup_entry.sha256" | awk '{print $1}')
expect_fail manifest_dup_entry bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/dup_entry.sha256" --expected-sha256 "$DUPESUM"
# path traversal entry
cp "$mf" "$TMP/traversal.sha256"
printf '%s  ../escape.txt\n' "$HA" >> "$TMP/traversal.sha256"
TRAVSUM=$(sha256sum "$TMP/traversal.sha256" | awk '{print $1}')
expect_fail manifest_path_traversal bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/traversal.sha256" --expected-sha256 "$TRAVSUM"
# malformed line
cp "$mf" "$TMP/malformed.sha256"
printf 'not-a-hash  c.txt\n' >> "$TMP/malformed.sha256"
MALSUM=$(sha256sum "$TMP/malformed.sha256" | awk '{print $1}')
expect_fail manifest_malformed_line bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/malformed.sha256" --expected-sha256 "$MALSUM"
# candidate commit equals base pin
write_manifest "$TMP/eqbase.sha256" FROZEN
sed -i "s/^# COMMIT=$CCOMMIT/# COMMIT=$BASE_COMMIT/" "$TMP/eqbase.sha256"
EQSUM=$(sha256sum "$TMP/eqbase.sha256" | awk '{print $1}')
expect_fail manifest_commit_eq_base bash "$HERE/manifest_check.sh" candidate \
  --root "$ROOT" --manifest "$TMP/eqbase.sha256" --expected-sha256 "$EQSUM"
# bad env pin mismatch
expect_fail manifest_env_commit_mismatch env M12S2_CANDIDATE_COMMIT="$BASE_COMMIT" \
  bash "$HERE/manifest_check.sh" candidate --root "$ROOT" --manifest "$mf" \
  --expected-sha256 "$msum"
# real baseline manifest tamper checks
cp "$HERE/baseline_manifest.sha256" "$TMP/base_bad_commit.sha256"
sed -i "s/^# COMMIT=488d3d75/# COMMIT=00000000/" "$TMP/base_bad_commit.sha256"
BBSUM=$(sha256sum "$TMP/base_bad_commit.sha256" | awk '{print $1}')
expect_fail manifest_baseline_tampered bash "$HERE/manifest_check.sh" baseline \
  --root "$REPO" --manifest "$TMP/base_bad_commit.sha256" --expected-sha256 "$BBSUM"
echo "MUTATION_MANIFEST_OK mutations=$mutations harness_tests=$harness_tests"

# ---- comparator mutation self-test with synthetic valid logs ----
python3 - "$HERE/compare_lanes.py" "$TMP" <<'PY'
import os, shutil, subprocess, sys, tempfile

comp, tmp = sys.argv[1], sys.argv[2]
probes = ["probe_api", "probe_len", "probe_cat", "probe_guard",
          "probe_gc", "probe_delegate", "probe_serial", "probe_modes",
          "probe_legacy", "probe_random"]
phase_map = {
    "probe_api": [("P01", "api_ns_ok"), ("P03", "api_counters_ok"),
                  ("P12", "api_reset_ok")],
    "probe_len": [("P04", "len_ok")],
    "probe_cat": [("P05", "cat_ok")],
    "probe_guard": [("P06", "guard_ok")],
    "probe_gc": [("P07", "gc_ok")],
    "probe_delegate": [("P08", "delegate_ok")],
    "probe_serial": [("P09", "serial_ok")],
    "probe_modes": [("P10", "modes_ok"), ("P12", "modes_preload_ok")],
    "probe_legacy": [("P02", "legacy_api_ok"), ("P11", "legacy_imut_ok")],
    "probe_random": [("P13", "random_ok")],
}
lanes = {"default": "candidate_default", "joff": "candidate_joff", "oracle": "oracle"}

def enc(s):
    out = []
    for b in s.encode():
        c = chr(b)
        if c.isalnum() or c in "._:-=+,/*#":
            out.append(c)
        else:
            out.append("%%%02X" % b)
    return "".join(out)

def gen(base):
    for lane, label in lanes.items():
        d = os.path.join(base, lane)
        os.makedirs(d, exist_ok=True)
        is_joff = label == "joff" or label.endswith("_joff")
        is_oracle = label == "oracle"
        for p in probes:
            lines = [
                "M12S2_INFO\t%s\tlane\t%s" % (p, label),
                "M12S2_INFO\t%s\tjit_enabled\t%s" % (p, "false" if is_joff else "true"),
                "M12S2_INFO\t%s\tis_joff\t%s" % (p, "true" if is_joff else "false"),
                "M12S2_INFO\t%s\tentry_api\t%s" %
                    (p, "UNAVAILABLE" if is_oracle else "xi.m12s2.optin"),
                "M12S2_INFO\t%s\tstats_source\t%s" %
                    (p, "UNAVAILABLE" if is_oracle else "xi.m12s2.stats"),
                "M12S2_INFO\t%s\tlegacy_api\t%s" %
                    (p, "UNAVAILABLE" if is_oracle else "xi.m11.optin"),
                "M12S2_INFO\t%s\ts2_api\t%s" %
                    (p, "UNAVAILABLE" if is_oracle else "xi.m11s2.optin"),
                "M12S2_SEM\t%s\tshared_%s\t%s" % (p, p, enc("val|%s" % p)),
            ]
            if p in ("probe_api", "probe_guard"):
                lines.append("M12S2_HOOK\t%s\thk\tshared_hook\t%s" % (p, enc("h")))
            if p in ("probe_serial", "probe_modes") and lane != "oracle":
                lines.append("M12S2_SEM\t%s\tcandonly_meta_%s\t%s" %
                             (p, p, enc("meta=ok")))
            for ptag, name in phase_map[p]:
                lines.append("M12S2_CRIT\t%s\t%s\t%s\tPASS\tok" % (p, ptag, name))
            lines.append("M12S2_PROBE_DONE\t%s\tfailures=0\tharness_errors=0\tlane=%s" % (p, label))
            with open(os.path.join(d, p + ".log"), "w", encoding="utf-8") as f:
                f.write("\n".join(lines) + "\n")
            with open(os.path.join(d, p + ".rc"), "w") as f:
                f.write("0\n")
            with open(os.path.join(d, p + ".err"), "w") as f:
                f.write("")

def run(base, out):
    return subprocess.run([sys.executable, comp,
        "--dir-default", os.path.join(base, "default"),
        "--dir-joff", os.path.join(base, "joff"),
        "--dir-oracle", os.path.join(base, "oracle"),
        "--out-dir", out], capture_output=True, text=True)

base = os.path.join(tmp, "cmp_base")
gen(base)
r = run(base, os.path.join(tmp, "out_base"))
if r.returncode != 0 or "COMPARE_STATUS=PASS" not in r.stdout:
    print("COMPARATOR_BASE_FAILED", r.returncode, r.stdout, r.stderr)
    sys.exit(1)
mutations = 0
tests = 1

def mutate(name, fn):
    global mutations, tests
    d = os.path.join(tmp, "mut_" + name)
    shutil.copytree(base, d)
    fn(d)
    r = run(d, os.path.join(tmp, "out_" + name))
    if r.returncode == 0:
        print("COMPARATOR_MUTATION_UNEXPECTED_PASS", name)
        sys.exit(1)
    mutations += 1
    tests += 1

def edit(path, f):
    with open(path, "r", encoding="utf-8") as fh:
        s = fh.read()
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(f(s))

def remove_done(d):
    p = os.path.join(d, "default", "probe_api.log")
    edit(p, lambda s: "\n".join(l for l in s.splitlines() if not l.startswith("M12S2_PROBE_DONE")) + "\n")
mutate("missing_probe_done", remove_done)

def bad_rc(d):
    with open(os.path.join(d, "joff", "probe_guard.rc"), "w") as f: f.write("1\n")
mutate("nonzero_rc", bad_rc)

def bad_stderr(d):
    with open(os.path.join(d, "default", "probe_delegate.err"), "w") as f: f.write("boom\n")
mutate("nonempty_stderr", bad_stderr)

def crit_fail(d):
    p = os.path.join(d, "default", "probe_cat.log")
    edit(p, lambda s: s.replace("PASS\tok", "FAIL\tbroken", 1))
mutate("criterion_fail", crit_fail)

def sem_mismatch_oracle(d):
    p = os.path.join(d, "default", "probe_random.log")
    edit(p, lambda s: s.replace("M12S2_SEM\tprobe_random\tshared_probe_random\t", "M12S2_SEM\tprobe_random\tshared_probe_random\t" + enc("evil|")))
mutate("sem_oracle_mismatch", sem_mismatch_oracle)

def sem_mismatch_joff(d):
    p = os.path.join(d, "joff", "probe_len.log")
    edit(p, lambda s: s.replace("M12S2_SEM\tprobe_len\tshared_probe_len\t", "M12S2_SEM\tprobe_len\tshared_probe_len\t" + enc("joffval|")))
mutate("sem_default_joff_mismatch", sem_mismatch_joff)

def missing_phase(d):
    # Remove P11 criteria from all default and joff logs (also oracle harmless).
    for lane in ("default", "joff"):
        for p in probes:
            fp = os.path.join(d, lane, p + ".log")
            edit(fp, lambda s: "\n".join(l for l in s.splitlines() if "\tP11\t" not in l) + "\n")
mutate("missing_required_phase", missing_phase)

def dup_info(d):
    p = os.path.join(d, "oracle", "probe_api.log")
    edit(p, lambda s: s + "M12S2_INFO\tprobe_api\tlane\toracle\n")
mutate("duplicate_info", dup_info)

def malformed_line(d):
    p = os.path.join(d, "default", "probe_serial.log")
    edit(p, lambda s: s + "M12S2_UNKNOWN\tprobe_serial\tx\n")
mutate("malformed_record", malformed_line)

def unallowlisted_sem(d):
    for lane in ("default", "joff"):
        p = os.path.join(d, lane, "probe_api.log")
        edit(p, lambda s: s + "M12S2_SEM\tprobe_api\tnotallowed_extra\t" + enc("x") + "\n")
mutate("unallowlisted_candidate_sem", unallowlisted_sem)

def missing_sem_joff(d):
    p = os.path.join(d, "joff", "probe_guard.log")
    edit(p, lambda s: "\n".join(l for l in s.splitlines() if not l.startswith("M12S2_SEM\tprobe_guard\tshared_probe_guard")) + "\n")
mutate("missing_sem_joff", missing_sem_joff)

def bad_lane(d):
    p = os.path.join(d, "oracle", "probe_cat.log")
    edit(p, lambda s: s.replace("\tlane\toracle", "\tlane\twrong_lane", 1))
mutate("wrong_lane_label", bad_lane)

def harness_err(d):
    p = os.path.join(d, "default", "probe_api.log")
    edit(p, lambda s: s + "M12S2_HARNESS_ERROR\tprobe_api\tboom\t" + enc("x") + "\n")
mutate("harness_error_record", harness_err)

def bad_encoding(d):
    p = os.path.join(d, "joff", "probe_gc.log")
    edit(p, lambda s: s.replace("\tshared_probe_gc\t", "\tshared_probe_gc\t%ZZ", 1))
mutate("malformed_percent_encoding", bad_encoding)

def missing_log(d):
    os.remove(os.path.join(d, "oracle", "probe_len.log"))
mutate("missing_oracle_log", missing_log)

def noise_line(d):
    p = os.path.join(d, "default", "probe_api.log")
    edit(p, lambda s: s + "unexpected noise\n")
mutate("unexpected_non_m12s2_stdout", noise_line)

def joff_only_hook(d):
    p = os.path.join(d, "joff", "probe_api.log")
    edit(p, lambda s: s + "M12S2_HOOK\tprobe_api\thk_joffonly\tkey\t" +
         enc("x") + "\n")
mutate("joff_only_hook_key", joff_only_hook)

print("MUTATION_COMPARATOR_OK mutations=%d harness_tests=%d" % (mutations, tests))
PY
comp_rc=$?
[ "$comp_rc" -eq 0 ] || fail "comparator mutation self-test failed"

# ---- driver fail-closed checks ----
expect_fail driver_candidate_missing_env env M12S2_LANE=candidate bash "$HERE/driver.sh" --manifest-only
expect_fail driver_candidate_pending env M12S2_LANE=candidate M12S2_MANIFEST="$TMP/pending.sha256" \
  bash "$HERE/driver.sh" --manifest-only
expect_pass driver_baseline_manifest env M12S2_LANE=baseline M12S2_ROOT="$REPO" \
  bash "$HERE/driver.sh" --manifest-only
expect_pass driver_oracle_manifest env M12S2_LANE=oracle M12S2_ROOT="/workspace/luajit3/base" \
  bash "$HERE/driver.sh" --manifest-only
echo "MUTATION_DRIVER_OK mutations=$mutations harness_tests=$harness_tests"
echo "MUTATION_SELFTEST_OK mutations=$mutations harness_tests=$harness_tests"
