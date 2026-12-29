# M11-S2 baseline UBSan diagnostic record (not waived)

This verifier-owned record preserves the M11-S1 baseline diagnostic decision
and applies it independently to M11-S2. The official scoped memory gate is
AddressSanitizer-only (`remote_asan.sh`). A combined ASan+UBSan wide run
(`remote_asan_combined.sh`) is preserved evidence and is expected to FAIL on
pre-existing, unchanged baseline diagnostics; it is never claimed PASS and no
diagnostic is waived or suppressed.

## Baseline source pins

Base commit `bba5bb9d0ba3c6e0fd9a3caf4df414ef3013afa2`, tree
`5b27be1590ce49d69a6b881e62b8bc5f7605f3d0`, relver `1798576137`.
Historical pre-existing diagnostics originate in files unchanged from this
base through the M11-S2 candidate:

- `src/lj_parse.c`: `963ff8e35187224735ba0d424cfdeb08c01e51d8fd0a9279b2748ca56c61378d`
- `src/lj_func.c`: `5296cf5eae9fcb6ee5b78dbbb790bf6c43d26096cc6a7c75bd046d8de1ac31e9`

## Official scoped gate

`remote_asan.sh` builds clean uninstrumented host tools and instruments target
code with `-fsanitize=address -fno-omit-frame-pointer` only,
`ASAN_OPTIONS=detect_leaks=0:halt_on_error=1`, with zero AddressSanitizer
diagnostics allowed. It requires all 12 probes in candidate default and
genuine `-joff`, strict three-lane comparator `COMPARE_STATUS=PASS`, verifier
diff default/`-joff`/default parity, selftest, and key legacy smoke including
immutable `test/v3/xi_ssa_m11.lua` and `test/v3/xi_ssa_m11s2.lua`.

## Preserved combined ASan+UBSan wide run

`remote_asan_combined.sh` uses
`-fsanitize=address,undefined -fno-omit-frame-pointer -fno-sanitize=alignment`
with clean uninstrumented host tools and `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`.
It is recorded separately in `coord/x64/m11s2_verify_logs/` and is NOT the
official gate. Its actual M11-S2 result, diagnostics, and addresses are
recorded after the independent candidate run; if it fails on unchanged
baseline diagnostics the combined gate is honestly reported FAIL and never
waived.
