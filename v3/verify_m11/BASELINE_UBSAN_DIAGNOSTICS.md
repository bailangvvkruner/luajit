# M11-S1 baseline UBSan diagnostic record (not waived)

Authority: `/workspace/luajit3/coord/x64/m11_s1_logs/004_lead_decision_blocker1_fix_blocker2_scope.log`
(BLOCKER_2_DECISION=SCOPE_CLARIFICATION_NOT_WAIVER).

## Official scoped gate

The M11-S1 verifier ASan gate is **AddressSanitizer-only** (`remote_asan.sh`):
`-fsanitize=address -fno-omit-frame-pointer`, clean uninstrumented host tools,
`ASAN_OPTIONS=detect_leaks=0:halt_on_error=1`, no UBSan instrumentation and no
UBSan diagnostic pass/fail gate. It requires all 8 probes in default and
genuine `-joff`, strict three-lane comparator `COMPARE_STATUS=PASS`, verifier
diff default/`-joff`/default parity, selftest, and key legacy smoke to pass
with zero AddressSanitizer diagnostics, diff failures, or criteria failures.
Any AddressSanitizer diagnostic or non-baseline failure fails closed.

## Preserved combined ASan+UBSan wide run (FAILS; not claimed PASS)

The historical wide combined run on candidate
`e016b456a754d34b3bf9334c4ace240d82555672` is preserved unchanged at
`coord/x64/m11_verify_logs/040_remote_asan_gate.log`
(SHA-256 `86204f64eb24bbf179392f8668f9737d55eeb6582efdc60364904448a55c0a25`).
It used `-fsanitize=address,undefined -fno-sanitize=alignment`,
`UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`, clean uninstrumented host
tools, and failed closed on unchanged baseline-core UBSan diagnostics while
observing no AddressSanitizer diagnostic:

- `src/lj_parse.c:1493:12: runtime error: member access within null pointer of type 'union GCobj'`
  in default and `-joff` `probe_cfg`.
- `src/lj_func.c:153:46: runtime error: left shift of 49174 by 24 places cannot be represented in type 'int'`
  in default and `-joff` `xi_ssa_m2` legacy smoke.

It also observed the independent P9 same-blob preload contract failure on that
historical candidate, which is tracked separately and fixed in the candidate.

## Baseline source invariance verification

Verified from `/workspace/luajit3/wt_x64_m11` (read-only) against base commit
`293fd6999b246aa85f3e309ac99ffcb38d109565`: for historical candidate
`e016b456a754d34b3bf9334c4ace240d82555672` and replacement candidate
`dcf692a200fa3dd1f01c529fa09c912f03152a9a` (tree
`e00cf014a971d2074153f6ad27168f0dd4eac0e5`), `git diff --name-only 293fd699...
<commit> -- src/lj_parse.c src/lj_func.c` is empty. Both files are unchanged
between base and each candidate, and worktree hashes match all commits:

- `src/lj_parse.c`: `963ff8e35187224735ba0d424cfdeb08c01e51d8fd0a9279b2748ca56c61378d`
- `src/lj_func.c`: `5296cf5eae9fcb6ee5b78dbbb790bf6c43d26096cc6a7c75bd046d8de1ac31e9`

Recorded in `coord/x64/m11_verify_logs/043_old_history_and_baseline_source_verify.log`
and `coord/x64/m11_verify_logs/048_new_candidate_baseline_source_hashes.log`.
These files are outside M11 `ALLOWED_SOURCE_FILES`; verifier did not modify
them, did not suppress candidate/runtime diagnostics, and does not claim
combined ASan+UBSan PASS.

## Reproducibility

`remote_asan.sh` is the official ASan-only gate. The preserved combined wide
diagnostic script is `remote_asan_combined.sh`; if rerun on a candidate it is
expected to FAIL on the same unchanged baseline UBSan diagnostics and is
recorded in verifier logs separately from the ASan-only gate result.

## Rerun on replacement candidate dcf692a2

The preserved combined wide diagnostic script (`remote_asan_combined.sh`) was
independently rerun on replacement candidate
`dcf692a200fa3dd1f01c529fa09c912f03152a9a` (tree
`e00cf014a971d2074153f6ad27168f0dd4eac0e5`, relver `1798572682`) and recorded
in `coord/x64/m11_verify_logs/059_preserved_combined_asan_ubsan_wide_failure_dcf692a2.log`.
It built and ran with `ASAN_COMBINED_SCOPE=address+undefined`, clean
uninstrumented host tools, `-fno-sanitize=alignment`, target build rc0 with
`ASAN_BUILD_DIAGNOSTICS=0`, and selftest `true`; combined binary SHA-256
`896972a6693f817ca816f56cedecd611bd4cf30a38911ff4bb5d512d1e4c2b85`.
The wide combined run still FAILS closed (`OWBUILD_ASAN_COMBINED_RC=1`) on the
same unchanged baseline diagnostics and observed zero AddressSanitizer
diagnostics:

- `src/lj_parse.c:1493:12` null-pointer `union GCobj` member access in
  default and `-joff` `probe_cfg`;
- `src/lj_func.c:153:46` left shift of `49174` by 24 places in `int` in
  default and `-joff` `xi_ssa_m2` smoke.

The combined wide gate is therefore **NOT PASS** and is never claimed PASS.
The official M11-S1 scoped AddressSanitizer-only gate
(`coord/x64/m11_verify_logs/058_remote_asan_only_dcf692a2.log`) is separate and
passes: all 8 probes default/`-joff` (84/84 criteria each), strict comparator
PASS, verifier diff parity, selftest, and key legacy smoke m0/m1/m2/preload/m10
default/`-joff`, with zero AddressSanitizer diagnostics and zero non-baseline
failures.
