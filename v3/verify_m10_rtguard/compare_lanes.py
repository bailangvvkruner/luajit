#!/usr/bin/env python3
"""Fail-closed three-lane (candidate default, candidate -joff, official oracle)
comparator for the CP5 #2 (M10) verifier probes.

It parses only verifier-owned CP5_* lines.  Missing, empty, malformed or
duplicated records, harness errors, non-zero probe exits, non-empty stderr,
criterion failures, missing P1..P13 coverage, oracle/candidate semantic
mismatches, and joff/default mismatches all fail closed.
"""

import argparse
import hashlib
import json
import os
import re
import sys

PROBES = [
    "probe_api",
    "probe_resume",
    "probe_gc",
    "probe_hooks",
    "probe_serial",
    "probe_reject",
    "probe_rtguard",
]

REQUIRED_P = ["P%d" % i for i in range(1, 14)]

# Candidate-only semantic families whose oracle is the fresh local interpreter
# oracle inside the probe rather than the official LuaJIT binary (which has no
# fork XI serialization API).
CANDIDATE_ONLY_SEM_PREFIXES = {
    "probe_serial": ("legacy_shape_", "legacy_v4_serial_sem"),
}

HEX_ENCODE_RE = re.compile(r"^[A-Za-z0-9._:,\-/*=+()#'\"\[\]{};!?<>@&%]*$")


def fail(reasons, msg):
    reasons.append(msg)
    return False


class LaneParse:
    def __init__(self):
        self.info = {}
        self.sem = {}
        self.hook = {}
        self.criteria = {}
        self.baseline = {}
        self.harness_errors = []
        self.done = []
        self.duplicates = []
        self.malformed = []
        self.encode_errors = []


def decode_field(value):
    if not HEX_ENCODE_RE.match(value):
        raise ValueError("invalid encoded field")
    out = bytearray()
    i = 0
    while i < len(value):
        c = value[i]
        if c == "%":
            if i + 2 >= len(value):
                raise ValueError("truncated percent escape")
            hx = value[i + 1:i + 3]
            if not re.match(r"^[0-9A-Fa-f]{2}$", hx):
                raise ValueError("bad percent escape")
            out.append(int(hx, 16))
            i += 3
        else:
            out.append(ord(c))
            i += 1
    try:
        return out.decode("utf-8")
    except UnicodeDecodeError:
        return out.decode("latin-1")


def parse_log(path):
    res = LaneParse()
    if not os.path.isfile(path):
        res.malformed.append("missing log: %s" % path)
        return res
    try:
        with open(path, "rb") as fh:
            raw = fh.read()
    except OSError as exc:
        res.malformed.append("unreadable log %s: %s" % (path, exc))
        return res
    if len(raw) == 0:
        res.malformed.append("empty log: %s" % path)
        return res
    if b"\x00" in raw:
        res.malformed.append("NUL byte in log: %s" % path)
        return res
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        text = raw.decode("latin-1")
    for lineno, line in enumerate(text.splitlines(), 1):
        if not line.startswith("CP5_"):
            if line.strip().startswith("CP5_"):
                res.malformed.append("%s:%d leading whitespace" % (path, lineno))
            continue
        parts = line.split("\t")
        kind = parts[0]
        try:
            if kind == "CP5_INFO":
                if len(parts) != 4:
                    raise ValueError("CP5_INFO needs 4 fields")
                _, probe, key, val = parts
                if (probe, key) in res.info:
                    res.duplicates.append("INFO %s/%s" % (probe, key))
                res.info[(probe, key)] = val
            elif kind == "CP5_SEM":
                if len(parts) != 4:
                    raise ValueError("CP5_SEM needs 4 fields")
                _, probe, name, enc = parts
                val = decode_field(enc)
                if (probe, name) in res.sem:
                    res.duplicates.append("SEM %s/%s" % (probe, name))
                res.sem[(probe, name)] = val
            elif kind == "CP5_HOOK":
                if len(parts) != 5:
                    raise ValueError("CP5_HOOK needs 5 fields")
                _, probe, name, key, enc = parts
                val = decode_field(enc)
                if (probe, name, key) in res.hook:
                    res.duplicates.append("HOOK %s/%s/%s" % (probe, name, key))
                res.hook[(probe, name, key)] = val
            elif kind == "CP5_BASELINE":
                if len(parts) != 4:
                    raise ValueError("CP5_BASELINE needs 4 fields")
                _, probe, name, enc = parts
                val = decode_field(enc)
                if (probe, name) in res.baseline:
                    res.duplicates.append("BASELINE %s/%s" % (probe, name))
                res.baseline[(probe, name)] = val
            elif kind == "CP5_CRITERION":
                if len(parts) != 6:
                    raise ValueError("CP5_CRITERION needs 6 fields")
                _, probe, ptag, name, status, reason = parts
                if ptag not in REQUIRED_P:
                    raise ValueError("unknown criterion phase %r" % ptag)
                if status not in ("PASS", "FAIL"):
                    raise ValueError("bad criterion status %r" % status)
                key = (probe, ptag, name)
                if key in res.criteria:
                    res.duplicates.append("CRITERION %s/%s/%s" % (probe, ptag, name))
                res.criteria[key] = (status, reason)
            elif kind == "CP5_HARNESS_ERROR":
                if len(parts) < 4:
                    raise ValueError("CP5_HARNESS_ERROR needs at least 4 fields")
                res.harness_errors.append("\t".join(parts[1:]))
            elif kind == "CP5_PROBE_DONE":
                if len(parts) != 5:
                    raise ValueError("CP5_PROBE_DONE needs 5 fields")
                if not parts[1]:
                    raise ValueError("CP5_PROBE_DONE missing probe")
                fields = {"probe": parts[1]}
                for item in parts[2:]:
                    if "=" not in item:
                        raise ValueError("bad CP5_PROBE_DONE field")
                    k, v = item.split("=", 1)
                    if k in fields:
                        raise ValueError("duplicate CP5_PROBE_DONE field %s" % k)
                    fields[k] = v
                for req in ("probe", "failures", "harness_errors", "lane"):
                    if req not in fields:
                        raise ValueError("CP5_PROBE_DONE missing %s" % req)
                res.done.append(fields)
            else:
                raise ValueError("unknown CP5 record kind %r" % kind)
        except ValueError as exc:
            res.malformed.append("%s:%d %s" % (path, lineno, exc))
    return res


def check_lane_file(path, rc_path, err_path, expected_lane, reasons, label):
    parsed = parse_log(path)
    for m in parsed.malformed:
        fail(reasons, "%s malformed: %s" % (label, m))
    for d in parsed.duplicates:
        fail(reasons, "%s duplicate record: %s" % (label, d))
    for h in parsed.harness_errors:
        fail(reasons, "%s harness error: %s" % (label, h))
    if os.path.isfile(rc_path):
        try:
            with open(rc_path, "r", encoding="utf-8", errors="replace") as fh:
                rc_text = fh.read().strip()
            if rc_text != "0":
                fail(reasons, "%s probe exit code is %r (want 0)" % (label, rc_text))
        except OSError as exc:
            fail(reasons, "%s unreadable rc file: %s" % (label, exc))
    else:
        fail(reasons, "%s missing rc file: %s" % (label, rc_path))
    if os.path.isfile(err_path):
        try:
            with open(err_path, "r", encoding="utf-8", errors="replace") as fh:
                err_text = fh.read()
            if err_text.strip() != "":
                fail(reasons, "%s non-empty stderr: %r" % (label, err_text[:200]))
        except OSError as exc:
            fail(reasons, "%s unreadable stderr file: %s" % (label, exc))
    else:
        fail(reasons, "%s missing stderr capture: %s" % (label, err_path))
    if len(parsed.done) != 1:
        fail(reasons, "%s expected exactly one CP5_PROBE_DONE, got %d" %
             (label, len(parsed.done)))
    else:
        d = parsed.done[0]
        if d.get("lane") != expected_lane:
            fail(reasons, "%s lane is %r want %r" %
                 (label, d.get("lane"), expected_lane))
        if d.get("harness_errors") != "0":
            fail(reasons, "%s CP5_PROBE_DONE harness_errors=%s" %
                 (label, d.get("harness_errors")))
        if d.get("failures") != "0":
            fail(reasons, "%s CP5_PROBE_DONE failures=%s" %
                 (label, d.get("failures")))
    for key, (status, reason) in sorted(parsed.criteria.items()):
        if status != "PASS":
            fail(reasons, "%s criterion FAIL: %s/%s/%s: %s" %
                 (label, key[0], key[1], key[2], reason))
    return parsed


def file_sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def compare_probe(probe, dirs, lanenames, reasons):
    paths = {}
    parsed = {}
    for lane in ("default", "joff", "oracle"):
        ldir = dirs[lane]
        base = os.path.join(ldir, probe + ".log")
        paths[lane] = {
            "log": base,
            "err": os.path.join(ldir, probe + ".err"),
            "rc": os.path.join(ldir, probe + ".rc"),
        }
        parsed[lane] = check_lane_file(base, paths[lane]["rc"], paths[lane]["err"],
                                       lanenames[lane], reasons,
                                       "%s/%s" % (lane, probe))
        # Probe-specific identity must be consistent across every CP5 record.
        probe_names = set()
        for key in parsed[lane].info:
            probe_names.add(key[0])
        for key in parsed[lane].sem:
            probe_names.add(key[0])
        for key in parsed[lane].hook:
            probe_names.add(key[0])
        for key in parsed[lane].criteria:
            probe_names.add(key[0])
        for d in parsed[lane].done:
            probe_names.add(d.get("probe"))
        for pn in sorted(probe_names):
            if pn != probe:
                fail(reasons, "%s/%s emits record for wrong probe name %r" %
                     (lane, probe, pn))
        if len(parsed[lane].info) == 0:
            fail(reasons, "%s/%s has no CP5_INFO header" % (lane, probe))
        if (probe, "lane") not in parsed[lane].info:
            fail(reasons, "%s/%s missing CP5_INFO lane" % (lane, probe))
        elif parsed[lane].info[(probe, "lane")] != lanenames[lane]:
            fail(reasons, "%s/%s CP5_INFO lane mismatch got=%r want=%r" %
                 (lane, probe, parsed[lane].info[(probe, "lane")], lanenames[lane]))

    pd = parsed["default"]
    pj = parsed["joff"]
    po = parsed["oracle"]

    # Candidate lanes must each have at least one criterion.
    for lane, p in (("default", pd), ("joff", pj)):
        if len(p.criteria) == 0:
            fail(reasons, "%s/%s has no criteria" % (lane, probe))

    # Criterion key sets and phase coverage must match between default/joff.
    if set(pd.criteria) != set(pj.criteria):
        only_d = sorted(set(pd.criteria) - set(pj.criteria))
        only_j = sorted(set(pj.criteria) - set(pd.criteria))
        fail(reasons, "%s criterion key mismatch default-only=%s joff-only=%s" %
             (probe, [("/".join(k[:2])) for k in only_d[:5]],
              [("/".join(k[:2])) for k in only_j[:5]]))

    # Oracle criteria, if emitted, must pass too (already checked in check_lane_file).
    # P1..P12 coverage is checked globally across all probes below.

    # Semantic comparison: every oracle sem key must exist and be equal in both
    # candidate lanes. Every candidate sem key in default must exist equal in
    # joff. Candidate sem keys absent from oracle must be explicitly allowlisted
    # for this probe's local-oracle-only semantic family.
    allow_prefixes = CANDIDATE_ONLY_SEM_PREFIXES.get(probe, ())
    oracle_keys = set(po.sem)
    default_keys = set(pd.sem)
    joff_keys = set(pj.sem)

    for key in sorted(oracle_keys):
        if key[0] != probe:
            continue
        for lane, p in (("default", pd), ("joff", pj)):
            if key not in p.sem:
                fail(reasons, "%s/%s missing oracle sem key %s/%s" %
                     (probe, lane, key[0], key[1]))
            elif p.sem[key] != po.sem[key]:
                fail(reasons, "%s/%s sem mismatch %s/%s oracle=%r got=%r" %
                     (probe, lane, key[0], key[1], po.sem[key], p.sem[key]))

    for key in sorted(default_keys | joff_keys):
        if key[0] != probe:
            continue
        if key not in oracle_keys:
            if not any(key[1].startswith(pref) for pref in allow_prefixes):
                fail(reasons, "%s candidate sem key absent from oracle and not allowlisted: %s/%s" %
                     (probe, key[0], key[1]))
        if key not in pd.sem:
            fail(reasons, "%s default missing sem key %s/%s" %
                 (probe, key[0], key[1]))
        elif key not in pj.sem:
            fail(reasons, "%s joff missing sem key %s/%s" %
                 (probe, key[0], key[1]))
        elif pd.sem[key] != pj.sem[key]:
            fail(reasons, "%s default/joff sem mismatch %s/%s default=%r joff=%r" %
                 (probe, key[0], key[1], pd.sem[key], pj.sem[key]))

    # Hook key/value parity between default and joff is informational except
    # hooks that encode deterministic dispositions from identical sources.
    # We require identical hook key sets and equal values for duelane evidence;
    # lane-specific trace counts are intentionally keys with _trace suffix and
    # may differ, so compare all hook keys except *_trace and *_disposition?
    # Dispositions are candidate behavior and should match in candidate lanes
    # unless the lane compile policy intentionally differs; require equality
    # for all hook keys whose name does not end in _trace or _m2delta/_stats.
    for key in sorted(set(pd.hook) | set(pj.hook)):
        if key[0] != probe:
            continue
        name = key[1]
        if name.endswith("_trace") or name.endswith("_m2delta") or name.endswith("_stats"):
            continue
        if key not in pj.hook:
            fail(reasons, "%s joff missing hook key %s/%s/%s" %
                 (probe, key[0], key[1], key[2]))
        elif key in pd.hook and pd.hook[key] != pj.hook[key]:
            fail(reasons, "%s default/joff hook mismatch %s/%s/%s default=%r joff=%r" %
                 (probe, key[0], key[1], key[2], pd.hook[key], pj.hook[key]))

    # Record per-lane log checksums in report.
    checksums = {}
    for lane in ("default", "joff", "oracle"):
        for suff in ("log", "err", "rc"):
            p = paths[lane][suff]
            if os.path.isfile(p):
                checksums["%s/%s.%s" % (lane, probe, suff)] = file_sha256(p)
            else:
                checksums["%s/%s.%s" % (lane, probe, suff)] = "MISSING"

    counts = {
        "default": {
            "info": len(pd.info), "sem": len(pd.sem), "hook": len(pd.hook),
            "criteria": len(pd.criteria),
        },
        "joff": {
            "info": len(pj.info), "sem": len(pj.sem), "hook": len(pj.hook),
            "criteria": len(pj.criteria),
        },
        "oracle": {
            "info": len(po.info), "sem": len(po.sem), "hook": len(po.hook),
            "criteria": len(po.criteria),
        },
    }
    return checksums, counts


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir-default", required=True)
    ap.add_argument("--dir-joff", required=True)
    ap.add_argument("--dir-oracle", required=True)
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--probes", default=",".join(PROBES))
    ap.add_argument("--lane-default", default="candidate_default")
    ap.add_argument("--lane-joff", default="candidate_joff")
    ap.add_argument("--lane-oracle", default="oracle")
    args = ap.parse_args(argv)

    reasons = []
    probes = [p.strip() for p in args.probes.split(",") if p.strip()]
    if not probes:
        fail(reasons, "empty probe list")
        probes = []
    dirs = {
        "default": args.dir_default,
        "joff": args.dir_joff,
        "oracle": args.dir_oracle,
    }
    for lane, d in dirs.items():
        if not os.path.isdir(d):
            fail(reasons, "missing lane directory %s: %s" % (lane, d))
    lanenames = {
        "default": args.lane_default,
        "joff": args.lane_joff,
        "oracle": args.lane_oracle,
    }
    all_checksums = {}
    all_counts = {}
    all_phases = set()
    if not reasons:
        for probe in probes:
            cs, counts = compare_probe(probe, dirs, lanenames, reasons)
            all_checksums.update(cs)
            all_counts[probe] = counts

    # Global P1..P12 coverage across all probes in both candidate lanes.
    per_lane_phases = {"default": set(), "joff": set()}
    for probe in probes:
        for lane in ("default", "joff"):
            path = os.path.join(dirs[lane], probe + ".log")
            if os.path.isfile(path):
                p = parse_log(path)
                for key in p.criteria:
                    per_lane_phases[lane].add(key[1])
    if not reasons:
        for lane in ("default", "joff"):
            missing = [ph for ph in REQUIRED_P if ph not in per_lane_phases[lane]]
            if missing:
                fail(reasons, "%s lane lacks global P coverage: %s" %
                     (lane, ",".join(missing)))

    status = "PASS" if not reasons else "FAIL"
    report = {
        "status": status,
        "probes": probes,
        "lanes": lanenames,
        "reasons": reasons,
        "checksums_sha256": dict(sorted(all_checksums.items())),
        "counts": all_counts,
        "phases_default": sorted(per_lane_phases["default"]),
        "phases_joff": sorted(per_lane_phases["joff"]),
    }
    try:
        os.makedirs(args.out_dir, exist_ok=True)
        with open(os.path.join(args.out_dir, "compare_report.json"), "w",
                  encoding="utf-8") as fh:
            json.dump(report, fh, indent=2, sort_keys=True)
            fh.write("\n")
        with open(os.path.join(args.out_dir, "compare_report.txt"), "w",
                  encoding="utf-8") as fh:
            fh.write("COMPARE_STATUS=%s\n" % status)
            fh.write("PROBES=%s\n" % ",".join(probes))
            fh.write("PHASES_DEFAULT=%s\n" % ",".join(sorted(per_lane_phases["default"])))
            fh.write("PHASES_JOFF=%s\n" % ",".join(sorted(per_lane_phases["joff"])))
            for k, v in sorted(all_checksums.items()):
                fh.write("SHA256\t%s\t%s\n" % (v, k))
            for reason in reasons:
                fh.write("FAIL_REASON\t%s\n" % reason)
    except OSError as exc:
        sys.stderr.write("COMPARE_FAIL cannot write report: %s\n" % exc)
        return 2

    if reasons:
        sys.stderr.write("COMPARE_STATUS=FAIL reasons=%d\n" % len(reasons))
        for r in reasons[:100]:
            sys.stderr.write("COMPARE_FAIL %s\n" % r.replace("\n", " "))
        return 1
    print("COMPARE_STATUS=PASS probes=%d phases=%d" %
          (len(probes), len(REQUIRED_P)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
