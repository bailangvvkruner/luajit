#!/usr/bin/env bash
# Verifier-owned M12-S1 harness mutation self-test (no LuaJIT build/test).
# Exercises fail-closed manifest/freeze/driver and comparator mutations.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
TMP="$(mktemp -d /tmp/lj3_m12s1_selftest.XXXXXX)" || {
  echo "FAIL m12s1_mutation_selftest mktemp failed" >&2; exit 2;
}
cleanup() { rm -rf -- "$TMP" 2>/dev/null || true; }
trap cleanup EXIT HUP INT TERM
mutations=0
harness_tests=0
fail() { echo "FAIL m12s1_mutation_selftest $*" >&2; exit 1; }

expect_fail() {
  local label="$1"; shift
  local out="$TMP/$label.out" err="$TMP/$label.err"
  if "$@" >"$out" 2>"$err"; then
    echo "FAIL m12s1_mutation_selftest expected failure but passed: $label" >&2
    cat "$out" >&2 || true; cat "$err" >&2 || true
    exit 1
  fi
  mutations=$((mutations + 1))
}
expect_pass() {
  local label="$1"; shift
  local out="$TMP/$label.out" err="$TMP/$label.err"
  if ! "$@" >"$out" 2>"$err"; then
    echo "FAIL m12s1_mutation_selftest expected pass but failed: $label" >&2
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
BASE_COMMIT=fb5143b59b29b5008f24ed35a982878af2b65294
BASE_TREE=40cb39e04b84f655115d042d2a21608e8d046c4e
CCOMMIT=1111111111111111111111111111111111111111
CTREE=2222222222222222222222222222222222222222
CRELVER=1798584786
write_manifest() {
  local path="$1" cstatus="${2:-FROZEN}" cextra="${3:-}"
  {
    echo "# M12-S1 verifier-owned manifest v1"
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
  echo "# M12-S1 verifier-owned manifest v1"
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
  echo "# M12-S1 verifier-owned manifest v1"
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
expect_fail manifest_env_commit_mismatch env M12S1_CANDIDATE_COMMIT="$BASE_COMMIT" \
  bash "$HERE/manifest_check.sh" candidate --root "$ROOT" --manifest "$mf" \
  --expected-sha256 "$msum"
# real baseline manifest tamper checks
cp "$HERE/baseline_manifest.sha256" "$TMP/base_bad_commit.sha256"
sed -i "s/^# COMMIT=fb5143b5/# COMMIT=00000000/" "$TMP/base_bad_commit.sha256"
BBSUM=$(sha256sum "$TMP/base_bad_commit.sha256" | awk '{print $1}')
expect_fail manifest_baseline_tampered bash "$HERE/manifest_check.sh" baseline \
  --root "$REPO" --manifest "$TMP/base_bad_commit.sha256" --expected-sha256 "$BBSUM"
echo "MUTATION_MANIFEST_OK mutations=$mutations harness_tests=$harness_tests"

# ---- comparator mutation self-test with synthetic valid logs ----
python3 - "$HERE/compare_lanes.py" "$TMP" <<'PY'
import os, shutil, subprocess, sys, tempfile

comp, tmp = sys.argv[1], sys.argv[2]
probes = ["probe_alloc", "probe_raw", "probe_gcbarrier",
          "probe_aftereffect", "probe_predecline", "probe_cfg",
          "probe_gcdeleg", "probe_hooks_meta", "probe_negative",
          "probe_api_compat", "probe_serial", "probe_legacy",
          "probe_stats", "probe_random"]
phase_map = {
    "probe_alloc": [("P01", "alloc_ok")],
    "probe_raw": [("P02", "raw_ok")],
    "probe_gcbarrier": [("P03", "barrier_ok")],
    "probe_aftereffect": [("P04", "aftereffect_ok")],
    "probe_predecline": [("P05", "predecline_ok")],
    "probe_cfg": [("P06", "cfg_ok")],
    "probe_gcdeleg": [("P07", "gcdeleg_ok")],
    "probe_hooks_meta": [("P08", "hook_ok")],
    "probe_negative": [("P09", "negative_ok")],
    "probe_api_compat": [("P10", "api_ok"), ("P11", "compat_ok"),
                         ("P12", "mode_ok")],
    "probe_serial": [("P09", "serial_blob_ok"), ("P10", "serial_preload_ok"),
                     ("P12", "serial_clear_ok")],
    "probe_legacy": [("P10", "legacy_modes_ok"), ("P11", "legacy_imut_ok")],
    "probe_stats": [("P12", "stats_ok")],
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
                "M12S1_INFO\t%s\tlane\t%s" % (p, label),
                "M12S1_INFO\t%s\tjit_enabled\t%s" % (p, "false" if is_joff else "true"),
                "M12S1_INFO\t%s\tis_joff\t%s" % (p, "true" if is_joff else "false"),
                "M12S1_INFO\t%s\tentry_api\t%s" %
                    (p, "UNAVAILABLE" if is_oracle else "xi.m12s1.optin"),
                "M12S1_INFO\t%s\tstats_source\t%s" %
                    (p, "UNAVAILABLE" if is_oracle else "xi.m12s1.stats"),
                "M12S1_INFO\t%s\tlegacy_api\t%s" %
                    (p, "UNAVAILABLE" if is_oracle else "xi.m11.optin"),
                "M12S1_INFO\t%s\ts2_api\t%s" %
                    (p, "UNAVAILABLE" if is_oracle else "xi.m11s2.optin"),
                "M12S1_SEM\t%s\tshared_%s\t%s" % (p, p, enc("val|%s" % p)),
            ]
            if p in ("probe_api_compat", "probe_cfg"):
                lines.append("M12S1_HOOK\t%s\thk\tshared_hook\t%s" % (p, enc("h")))
            if p in ("probe_serial", "probe_stats") and lane != "oracle":
                lines.append("M12S1_SEM\t%s\tcandonly_meta_%s\t%s" %
                             (p, p, enc("meta=ok")))
            for ptag, name in phase_map[p]:
                lines.append("M12S1_CRIT\t%s\t%s\t%s\tPASS\tok" % (p, ptag, name))
            lines.append("M12S1_PROBE_DONE\t%s\tfailures=0\tharness_errors=0\tlane=%s" % (p, label))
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
    p = os.path.join(d, "default", "probe_api_compat.log")
    edit(p, lambda s: "\n".join(l for l in s.splitlines() if not l.startswith("M12S1_PROBE_DONE")) + "\n")
mutate("missing_probe_done", remove_done)

def bad_rc(d):
    with open(os.path.join(d, "joff", "probe_cfg.rc"), "w") as f: f.write("1\n")
mutate("nonzero_rc", bad_rc)

def bad_stderr(d):
    with open(os.path.join(d, "default", "probe_negative.err"), "w") as f: f.write("boom\n")
mutate("nonempty_stderr", bad_stderr)

def crit_fail(d):
    p = os.path.join(d, "default", "probe_hooks_meta.log")
    edit(p, lambda s: s.replace("PASS\tok", "FAIL\tbroken", 1))
mutate("criterion_fail", crit_fail)

def sem_mismatch_oracle(d):
    p = os.path.join(d, "default", "probe_random.log")
    edit(p, lambda s: s.replace("M12S1_SEM\tprobe_random\tshared_probe_random\t", "M12S1_SEM\tprobe_random\tshared_probe_random\t" + enc("evil|")))
mutate("sem_oracle_mismatch", sem_mismatch_oracle)

def sem_mismatch_joff(d):
    p = os.path.join(d, "joff", "probe_raw.log")
    edit(p, lambda s: s.replace("M12S1_SEM\tprobe_raw\tshared_probe_raw\t", "M12S1_SEM\tprobe_raw\tshared_probe_raw\t" + enc("joffval|")))
mutate("sem_default_joff_mismatch", sem_mismatch_joff)

def missing_phase(d):
    # Remove P11 criteria from all default and joff logs (also oracle harmless).
    for lane in ("default", "joff"):
        for p in probes:
            fp = os.path.join(d, lane, p + ".log")
            edit(fp, lambda s: "\n".join(l for l in s.splitlines() if "\tP11\t" not in l) + "\n")
mutate("missing_required_phase", missing_phase)

def dup_info(d):
    p = os.path.join(d, "oracle", "probe_api_compat.log")
    edit(p, lambda s: s + "M12S1_INFO\tprobe_api_compat\tlane\toracle\n")
mutate("duplicate_info", dup_info)

def malformed_line(d):
    p = os.path.join(d, "default", "probe_serial.log")
    edit(p, lambda s: s + "M12S1_UNKNOWN\tprobe_serial\tx\n")
mutate("malformed_record", malformed_line)

def unallowlisted_sem(d):
    for lane in ("default", "joff"):
        p = os.path.join(d, lane, "probe_api_compat.log")
        edit(p, lambda s: s + "M12S1_SEM\tprobe_api_compat\tnotallowed_extra\t" + enc("x") + "\n")
mutate("unallowlisted_candidate_sem", unallowlisted_sem)

def missing_sem_joff(d):
    p = os.path.join(d, "joff", "probe_cfg.log")
    edit(p, lambda s: "\n".join(l for l in s.splitlines() if not l.startswith("M12S1_SEM\tprobe_cfg\tshared_probe_cfg")) + "\n")
mutate("missing_sem_joff", missing_sem_joff)

def bad_lane(d):
    p = os.path.join(d, "oracle", "probe_hooks_meta.log")
    edit(p, lambda s: s.replace("\tlane\toracle", "\tlane\twrong_lane", 1))
mutate("wrong_lane_label", bad_lane)

def harness_err(d):
    p = os.path.join(d, "default", "probe_api_compat.log")
    edit(p, lambda s: s + "M12S1_HARNESS_ERROR\tprobe_api_compat\tboom\t" + enc("x") + "\n")
mutate("harness_error_record", harness_err)

def bad_encoding(d):
    p = os.path.join(d, "joff", "probe_aftereffect.log")
    edit(p, lambda s: s.replace("\tshared_probe_aftereffect\t", "\tshared_probe_aftereffect\t%ZZ", 1))
mutate("malformed_percent_encoding", bad_encoding)

def missing_log(d):
    os.remove(os.path.join(d, "oracle", "probe_raw.log"))
mutate("missing_oracle_log", missing_log)

def noise_line(d):
    p = os.path.join(d, "default", "probe_api_compat.log")
    edit(p, lambda s: s + "unexpected noise\n")
mutate("unexpected_non_m12s1_stdout", noise_line)

def joff_only_hook(d):
    p = os.path.join(d, "joff", "probe_api_compat.log")
    edit(p, lambda s: s + "M12S1_HOOK\tprobe_api_compat\thk_joffonly\tkey\t" +
         enc("x") + "\n")
mutate("joff_only_hook_key", joff_only_hook)

print("MUTATION_COMPARATOR_OK mutations=%d harness_tests=%d" % (mutations, tests))
PY
comp_rc=$?
[ "$comp_rc" -eq 0 ] || fail "comparator mutation self-test failed"

# ---- driver fail-closed checks ----
expect_fail driver_candidate_missing_env env M12S1_LANE=candidate bash "$HERE/driver.sh" --manifest-only
expect_fail driver_candidate_pending env M12S1_LANE=candidate M12S1_MANIFEST="$TMP/pending.sha256" \
  bash "$HERE/driver.sh" --manifest-only
expect_pass driver_baseline_manifest env M12S1_LANE=baseline M12S1_ROOT="$REPO" \
  bash "$HERE/driver.sh" --manifest-only
expect_pass driver_oracle_manifest env M12S1_LANE=oracle M12S1_ROOT="/workspace/luajit3/base" \
  bash "$HERE/driver.sh" --manifest-only
echo "MUTATION_DRIVER_OK mutations=$mutations harness_tests=$harness_tests"
echo "MUTATION_SELFTEST_OK mutations=$mutations harness_tests=$harness_tests"
