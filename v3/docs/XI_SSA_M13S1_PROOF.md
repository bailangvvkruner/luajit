# M13-S1 independent W3 verification proof (A2 PASS)

AUTH_ID=X64-M13S1-001
AMENDMENT=X64-M13S1-001-A2
BASE_COMMIT=c21ffb26b9f1f0164beb9187241bede7b72b6eed
CANDIDATE_COMMIT=dd33297ad9f3a259b778596feccd45cc73c2f1fe
CANDIDATE_TREE=c83ca84650007e6b254b3f30279fd5065afe5eac
CANDIDATE_RELVER=1798652216
WORKTREE=/workspace/luajit3/wt_x64_m13s1_verify
BRANCH=v3/x64-m13s1-verify
REMOTE_WORKSPACE=luajit3_x64_m13s1_verify

Independent W3 verification reproduced the exact A2 candidate from a clean
remote build (no W2 binary reuse):
- Candidate files (9) matched pinned SHA256 before/after every gate:
  lj_record.c 2e56d379...; lj_xi.h edfde5fa...; lj_xi.c 276937d6...;
  lj_xi_lower.c 04c1e228...; lj_xi_ser.c 3d0ff5eb...; lj_xi_jit.c 50cf4fd5...;
  vm_x64.dasc 7d1a4a0c...; test/v3/xi_ssa_m13s1.lua 7ff7a15f...;
  v3/docs/XI_SSA_M13S1.md 67e7770e...
  Full pinned hashes: v3/verify_m13s1/candidate_files.sha256.
- W2 report SHA256 matched 4d1d270c3ef07941db760a2c0cf5db7e0faeb0890dfe54ffeffdfe5a9d632aee.
- Clean build: CLEAN_RC=0 BUILD_RC=0 WARN_LINES=0 ERR_LINES=0 ROLLING_LINES=0.
- Independently built binary SHA256 matched W2:
  edd4cf884a384ac54bb39c9d8a0b1c323dff6da65604cceb0daee6908e4bd3b4.
- Candidate main test default and -joff: RC=0,
  `M13S1_OK checks=22677 compiled=0 executed=0 keys=13` both lanes.
- Main test x30 both lanes: 30/30, unique stdout sha
  73dbe3ad2985b8d8452809b5510fb0e76d7b9c5c69b4ac2329faffd0992462eb.
- Independent verifier differential test `test/v3/xi_ssa_m13s1_diff.lua`:
  checks=116 failures=0 both lanes; stdout identical default/-joff and x30
  both lanes 30/30 unique; sha
  3e3464d7f6716db6d1e1a35fecf7b0addc46c90816dc24bacefad5c7f1c5869d.
  Covers C1-C4/H2/H4, legacy v4/v5/v6/default parity, exact-PC/no-replay,
  serialization boundary/fail-closed, and A2 direct active-V7 tailcall guard
  (`h2_a2_direct_tailcall_active_v7_no_bypass`: 500/500 entered M13,
  caller/callee trace=0, replays=0).
- Full `test/v3/run.sh` both lanes: RC=0, headers=162 (81 scripts x2),
  FAIL lines=0, candidate and diff each 2 headers.
- CHECKHOOK scoped isolated static build: RC=0, warnings/errors/rolling=0,
  selftest true, candidate/diff/legacy smoke both lanes pass, diff stdout
  parity matches main, failures=0 (`M13S1_CHECKHOOK_GATE=PASS`).
- ASan-only scoped isolated static build: RC=0, selftest true,
  candidate/diff/legacy smoke pass, diff stdout parity matches main,
  failures=0 (`M13S1_ASAN_ONLY_GATE=PASS (scope=address-only)`).
  Combined ASan+UBSan was not built/run/claimed.
- Raw probe-only failures from earlier W3 logs (missing `end`, traceback
  internal wrapper line normalization, debug caller invocation-name field,
  hook fixture expected arithmetic, legacy v5 BC_LOOP+BC_CALL fixture, A2
  tailcall expected sum arithmetic) were fixed only in verifier probe/harness;
  candidate source/test/doc were never modified. Raw logs preserved in
  `/workspace/luajit3/coord/x64/m13s1_verify_logs/`.
- Raw ASan log 020 exposed a verifier-harness env defect, not candidate
  divergence: remote_asan.sh used `LUA_PATH=` so legacy `xi_ssa_m12s1.lua`
  could not `require("jit")` / load `src/jit.lua`; raw 020 preserved unchanged.
  Fixed only remote_asan.sh to W2-compatible
  `LUA_PATH="./src/?.lua;./src/?/init.lua;;"` (LUA_INIT= kept) and reran
  ASan-only in log 022: same binary SHA
  217983b7bd8c4c8701513c8a04d485625d77b515f0fb343a8db3425e7a71c4c4,
  diagnostics 0, failures 0, gate PASS.
- Remote workspace cleanup proof recorded in W3 report log 023.

STATUS=PASS
GATE_VERDICT=PASS
