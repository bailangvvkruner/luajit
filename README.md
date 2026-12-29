# LuaJIT v3 Experimental（#1092 方向实验 + XI-SSA M0/M1/M2/Preload/M3/M4/M5/M6/M7/M8/M9 与 Selfhost Seed M0a/M0b/M0c 核心切片）

本仓库基于官方 **LuaJIT 2.1 HEAD（`b82d612`）** 的 C + DynASM + Lua 代码库，
按 Mike Pall 的 LuaJIT 3.0（#1092）方向做了多分支实验、审查、修复与集成。
没有使用 Rust，也没有修改上游官方仓库；**不声称是已发布的官方 “LuaJIT 3.0”**，
不伪造版本号，所有新增语法/语义/API 均按实验分支、可选开关或原型提供，默认行为
保持官方 LuaJIT 2.1 兼容。

当前默认分支：**`v3-integ`**（本 README 位于仓库根目录；完整细节见
[`v3/README.md`](v3/README.md) 与 [`v3/docs/V3_STATUS.md`](v3/docs/V3_STATUS.md)）。

## 当前状态

- 集成分支：`v3-integ`
- 当前集成状态：`v3-integ` 当前 x64-first 阶段，当前代码/合并头 **`b64647e55149bba0c5c29e4371261854b45a9f43`**（tree `85deabf33e878c66ac4b4ed0b6a4e01f32adc0a3`；lead 接受 W3 CP5 #2 M10 exact-SHA PASS（`v3/x64-cp5-verify` final `a4ca5cbf41877656b3ba25af793d422c2ba873fb`，proof `v3/docs/XI_SSA_M10_PROOF.md` `STATUS=PASS`）后将 `v3/x64-cp5-impl` candidate `5d6701c33ca38d6f28eff6f60314d27b717f1ed6`（tree `bf838f5471fce5c4c1fffedf026f4ab080c5800f`）与 verifier branch `--no-ff` 合入，candidate/verifier blobs 逐字节保留（W3 exact-SHA P1–P12 PASS；tracker 同 SHA 独立对抗门禁仍 `NOT PASS`，p30/p33-case1/p34 runtime-target overwrite/re-entry 残余 blocker 未关闭；非 S2）；base `a7dbb4cae7afc914797cf0b51b96f325f33d1493`（tree `c080ad9cb3fbd5cd381919204eec5d463eff6435`）；docs closeout 在此之上；组织仓库状态以 `coord/lsremote_org.txt` 为准；历史 Post-M9 correctness fix 合并头 `dc189f47d7340bf5aa8f89f91df15afed0b82e92`（tree `d5c1ba4a577fc8dbcedbccf73a8dcdf7b505c1ee`；W2 `75deb7cc` + W3 PASS `25aad098` + lead merge `dc189f47`）保留为历史），历史 audit2/lead docs 合并头 **`7e19cc44`**（tree `be2caf4d`）与历史 M9 代码/合并头 **`a2b7c0db`**（M9 合并 `a2b7c0db`；W2 冻结候选 `bddb91d5`，W3 独立验证 PASS `d1ffb97d`；post-M9 W0 文档收尾 merge `69b7b62c`、G2e W1 bench/docs merge `8a00ebcd` 与 lead 最终 docs closeout；历史 M8 merge `17008d55` + W3 cleanup correction `2b186c5e` + lead docs `1693ccd5` + G2d merge `9c0b8763` + G4 docs cleanup merge `74d3e9a4` 保留为历史集成基线）。已合并 Stage B（`v3/platform-baseline-remove`，`a0032a3f`）、XI-SSA M4（`7b0264f5` + verifier `9ccbe1e3`，merge `e536eae3`）、XI-SSA M5（冻结候选 `0768bdbf` + 独立 verifier PASS `a66eb404`）、W1b C1 证据（`82174ad3`）、C2 验证加固（`156dde12`，merge `cab71ab1`）、XI-SSA M6（冻结候选 `8d9f006a` + 独立 verifier PASS `8c7693c0`，merge `17a87fff`）、M6 后 G2b 时序证据（`87b51ecf`，merge `823c5357`/`1f36f4b8`）、XI-SSA M7（冻结候选 `defa2d93` + 独立 verifier PASS `86a39224`，merge `aaff9a1c`）、M7 后 G2c 时序证据（`66e07259`，merge `dc9a4966`）、XI-SSA M8（冻结候选 `b9129a08` + 独立 verifier PASS `5414d086`，merge `17008d55`；历史 revision-1 `05562798` FAIL 保留）、M8 后 G2d 时序证据（`58c4d6a1`，merge `9c0b8763`）、G4 收敛文档清理（`219cd088`，merge `74d3e9a4`）与 XI-SSA M9（冻结 W2 候选 `bddb91d5` tree `e605ab9b`，W3 独立验证 PASS `d1ffb97d` tree `911e5f9e`，merge `a2b7c0db` tree `911e5f9e`；lead 远程集成验证 PASS）；实验方向，不是上游 #1092 共识，也不声称完整 LuaJIT 3.0。
- **Audit2 审查+首批修复（2026-12-28，merge `7e19cc44`，tree `be2caf4dcc7d085fd04f3e1f1b78b7aaf5e703f5`）**：四路只读审查 CORE/VERIFY/BUILD/ROUTE 共 40 findings（P0=2 战略缺口、P1=14、P2=14、P3=10；详见 `coord/x64/audit2_summary.md` 与 `audit2_{core,verify,build,route}.md`）。已合并 `v3/x64-fix-verify`（C2 manifest fail-closed/当前 snapshot + 负向测试、M9 probe rc/输出 fail-closed、pre-S2 exact binary SHA/version 绑定、M5–M8 历史 audit/M7/M8 checkhook 缺失即 FAIL、checkhook probe hits>0）、`v3/x64-fix-tests`（恢复 `v3/tests/jit_*` default/`-joff` 输出比较（仅 `jit_syntax_record.lua`/`jit_telemetry.lua` allowlist）、`jit_hotpaths.lua` 真实断言、gate 环境隔离）与 `v3/x64-fix-hygiene`（seed 产物 ignore/`$WORK` 默认清理、补齐 `REQUIRED_DOCS`、`.relver` 模板/非 git workspace doc_check、状态指针与 CI_GATE 文档）。CORE-01 checkhook XI trace 缺 hookmask guard 由远程 Docker 动态确认，后由 post-M9 correctness fix candidate 修复并合并（见下条；audit2 当时未改冻结 M9 源码）；CORE-02 间接表 base 被 verifier 拒绝，重放怀疑未复现。Lead 远程 Docker 已有镜像 `owbuild-builder:bookworm`（无本地编译）验证 clean build 同 M9 binary `LuaJIT 2.1.1798374001` SHA `c767cb3a...bc79`、lead quick gate（selfhost+docs）`ALL GATE CHECKS PASSED`、`remote_verify_core` rc=0、M9 `remote_probe` rc=0、checkhook 36 runs/0+probe 8/8、远程 doc_check rc=0、cleanup PASS；未修项按 `audit2_summary.md` 排期（CORE-01/CORE-03/CORE-08/BLD-02 已由 post-M9 fix candidate 修复合并；#2 general call-frame/whole-call fallback-deopt 的 pre-S2 probe FAIL 后按 lead 决定暂缓实现；模板/外围扩展冻结；C4/C5=0）。
- **CP5 #2 M10 S1 call-frame/whole-call fallback-deopt prototype（W3 exact-SHA P1–P12 PASS 后合并 `b64647e5`，tree `85deabf3`；tracker 同 SHA 独立对抗门禁仍 `NOT PASS`，残余 blocker 未关闭；先前 `35b660b6`/`62412d0e` 首轮 PASS 由 `5d6701c3` 修复 legacy m5 exact-diagnostic 回归后重验）**：W2 candidate `5d6701c33ca38d6f28eff6f60314d27b717f1ed6`（tree `bf838f5471fce5c4c1fffedf026f4ab080c5800f`，relver `1798541828`，base `a7dbb4ca`）经 W3 exact-SHA 独立验证 `STATUS=PASS`（`v3/x64-cp5-verify` final `a4ca5cbf41877656b3ba25af793d422c2ba873fb`，proof `v3/docs/XI_SSA_M10_PROOF.md` SHA-256 `1a45fd28f03c5f47acc8f98e7380c2a463c9332493f98db35f04df9737cf1eee`，manifest `v3/verify_m10/candidate_manifest.sha256` 652 entries SHA-256 `56f5c6e673557e036f30acfaad8e9514ed7c176658559fd0f46d54b0638e4a49`），lead 接受后 `--no-ff` 合入 `v3-integ` 得 `b64647e5`（tree `85deabf3`）。范围：LXIR v5 + XIB1 format 3 `XICallSite` sidecar；opt-in `xi.jit.compile_callframe(f)` 返回原函数 identity；on-demand preload；legacy API 拒绝 v5 callframe sidecar（legacy v4/f2 字节保持）；official-recorder bridge 支持 verified fixed-result `BC_CALL`、effect commit-once/resume、hook line/count parity、M2 pre-effect reject map、USET `XI_OP_SETUPVAL` primitive accept 与 closure/upvalue swap guard-exit；source boundary 8 core files（`src/lj_jit.h`、`src/lj_record.c`、`src/lj_trace.c`、`src/lj_xi.c`、`src/lj_xi.h`、`src/lj_xi_jit.c`、`src/lj_xi_lower.c`、`src/lj_xi_ser.c`）+ 新 `test/v3/xi_ssa_m10.lua` + verifier `v3/verify_m10/*` + `v3/docs/XI_SSA_M10_PROOF.md`；metadata `v3/metadata/x64_contract.tsv` 新增 `op:SETUPVAL`（33 op / 64 rows，CP3 checker 通过）。验证证据：remote clean build `LuaJIT 2.1.1798541828` binary SHA-256 `1c1ae89b708adb4358d0bd437456e0f54831256b7071f9a8515ca706ce12ba53`（0 warnings/errors/rolling；W3 logs `coord/x64/cp5_verify_logs/025..034`），candidate default 73/73、`-joff` 73/73、three-lane oracle compare `COMPARE_STATUS=PASS probes=6 phases=12`、`CP5_PROBE_GATE=PASS`；lead 独立 candidate 验证（workspace `luajit3_x64_cp5_impl`，logs `coord/x64/cp5_impl_logs/077..079`）binary SHA `1c1ae89b...ba53`、m10 default/`-joff` PASS、`xi_ssa_m5_diff checks=1928 failures=0` both modes、完整 `test/v3/run.sh` 71×2=142 PASS（`RUNSH_RC=0`，0 FAIL）；lead 对合并头 `b64647e5` 远程复验 checkhook binary `e4f82a5a...` PASS（m10 both modes + m5_diff）、ASan binary `534f6a2d...` PASS（m10 both modes，1 warning，leak detection off；logs `coord/x64/cp5_integ_logs/005/007`）；tracker 独立 5d6701c3 build 同 binary、m10 default/`-joff` x30 30/30、legacy PASS，但对抗 gate 仍 `GATE_VERDICT=NOT PASS / FINDINGS_BLOCK_S1_PLAN_GATE`；cleanup PASS。诚实残余 gap（tracker 5d6701c3 独立对抗门禁维持 `GATE_VERDICT=NOT PASS / FINDINGS_BLOCK_S1_PLAN_GATE`）：runtime upvalue target mutation overwrite/re-entry（`p30`/`p33` case1/`p34`）仍可 compile/复用 trace token 0 且 parity/clean true（未关闭 residual blocker，不向 S2/default 或更广 runtime-target 声明豁免）；fixed-result `CALL` nresults=0 或 >1 reject token 16；string `BC_USETS` token 13；non-primitive `USETV` token 13；upvalue index >=64 token 13；每 proto 第二 sidecar token 18；v5 effect-row 只记录 caller table-store class、未含 USET metadata；`J->xi_effect_epoch/proto/pc` 写入未读；UBSan 未通过（既有 `src/lib_jit.c:792:7` misaligned load）；更广泛 CP3-style checkhook gate/全量 ASan gate 未跑；无 S2/default promotion/performance/C4/C5/unified IR/完整 LuaJIT 3.0 声明。
- **历史 Post-M9 correctness fix（已验证合并 `dc189f47`，tree `d5c1ba4a`）**：W2 candidate `75deb7cc`（tree `930f9a3a`，branch `v3/x64-postm9-fix`，base `4b43a13d`）经 W3 exact-SHA 独立验证 `STATUS=PASS`（proof `v3/docs/XI_SSA_POSTM9_FIX_PROOF.md` SHA-256 `fade0e97940feacabf46b2e8123b4c33d9783b8495736e374ec648137380cd4a`；manifest `v3/verify_postm9_fix/frozen_candidate.sha256` SHA `2678eeaf8302c18eb1950c5258cd1a80120bf41a78826cba446843e2fa4ad70b` 26/26 checks 62/0；gate_values SHA `bb09e900ce8d2b694cbaf7ffd65c7df1a31e7b33f103c1644f6b6c5321c54c56`；verifier diff `test/v3/xi_ssa_postm9_fix_diff.lua` SHA `a4a1ed30a57a6655384ea05a70c331d9691ce148c98c86f6d6cc4537380fb9ec` checks 168 digest `d2959585` stdout SHA `3bc4e4650f7b0cb04cb00ea67179edbb3d5fabb8aa063a7e1672bee6262aa3d5`；source/docs audit SHA `417eaa32...` checks 173/0；C2 当前 snapshot SHA `9cd505d2...` 39 OK + manifest test 5/0）。范围：CORE-01 共享 `lj_record_emit_checkhook_guard`（`LUAJIT_ENABLE_CHECKHOOK` 下在 snapshot #0 之后、PHI/body 之前调用；默认构建编译掉/不变）；CORE-03 `xi_cmp_known` 用 `lj_ir_numcmp` 保证 NaN GT/GE unordered；CORE-08 仅删 `lj_xi_jit.c:1125-1126` 冗余条件；BLD-02 手工补 `Makefile.dep` 直接依赖 `lj_strscan.h`/`lj_state.h`/`lj_tab.h`；4 个 core 文件 + 新 `test/v3/xi_ssa_postm9_fix.lua` + 新 `v3/docs/XI_SSA_POSTM9_FIX.md`；verifier namespace `v3/verify_postm9_fix/*` 与 verifier diff；M9 历史 proof/manifest/verifier 不可变。验证：remote default clean build `LuaJIT 2.1.1798471361` binary SHA `09fc3c7326db59ec648b68df7e9513809ac74a74abb916f9ad409f3e36a0e84e`（0 warnings/errors/rolling，与 lead 集成 build 一致）、checkhook binary SHA `1a4305a0d89b17adb2e879ed7d91b64376465a70de5e523754aa1f88715588`；M0–M9/新候选 tests 与 diffs default/`-joff` PASS；M9 历史审计 trace 271/0、IR 249/0、pre-S2 runtime 261/0 audit 67/0、M8/M7/M6/M5 153/138,208/470,1739/429,904/163；checkhook gate 18/0、IR audit 35/0（ordinary nins35/nk15/nexit5 与 XI nins38/nk16/nexit10 均含两条 volatile hookmask guard chains `XLOAD/BAND+12/EQ0` rows 1-3/19-21，guard 在首 effect 前，snapshot #0 pos6 nslots8）；hook probe 10/0 exact line/count parity `4004/12005`（plain_joff=plain_jit=xi_jit），store no-replay `210/21` table_c=20 hits 84/166，hook-off resume OK；strict UBSan XI scope runs 54 ub0、all-probe runs 133 ub0、recover tolerated non-XI 1161/2428 lines `RECOVER_XI_SOURCE_UB_LOCATIONS=0`；deferred optional ASan/repeat/determinism/stress/full `run.sh` 未运行。Lead 远程集成（已有 `owbuild-builder:bookworm`，workspace `luajit3_x64_postm9_fix_integ`，logs `coord/x64/postm9_fix_integ_logs/001..007`）：doc_check rc0、manifest 62/0、source 173/0、m9_history 38 local/36 remote、C2 39 OK+5/0、quick gate（selfhost+docs）`ALL GATE CHECKS PASSED`（2 internal benchmarks skipped）、remote_probe checksums table_alloc `1501500`（default/`-joff`）、call_helper `46686`、fallback `500500`、table_store `49906`、checkhook 18/0+probe 10/0、cleanup `REMOTE_CLEANUP_PROOF=PASS`/`LOCAL_CLEANUP_PROOF=PASS`（self-match corrected note；历史 `/tmp/integ_*` Dec27 未动）。**M10 pre-S2 probe FAIL 与 lead 决定**：对 general #2 call-frame/whole-call fallback-deopt 的 probe 在 baseline `4b43a13d` FAIL（`coord/x64/m10_pre_s2_probe.md`；baseline binary `646f4ccd...`；无 general call frame、whole-call entry/mid fallback restart、error traceback extra wrapper frame、hooks parity fail、无 positive GC/root 证据）；lead `DEFER_RTE02_IMPLEMENTATION`（`coord/x64/m10_plan_logs/002_probe_decision.log`）：不启动 RTE-02 S1/S2（`lj_xi*`-only 边界），不替换窄模板，M8/M9 保持冻结；未来 #2 需新的 plan-only 明确 core boundary 或单独审查的 Option A virtual-frame 设计 + 更强 probe；下一步 CP1 已完成，继续 CP3 verifier consolidation/B1 metadata contract/C4 pre-registration（模板未填，`coord/x64/c4_preregistration_template.md`）。历史 post-M9 fix 计数 **70 test scripts / xi 24 / quick 68 ×2=136 / default 70×2=140 / ASan 71 files ×2=142**；当前 CP5 #2 M10 S1 计数见上条 **71 scripts / xi 25 / quick 69 ×2=138 / default 71×2=142 / ASan 72 files ×2=144**；历史 M9 `a2b7c0db` 68/22/66/136/69×2=138 保留历史；C4/C5=0，无 default/speedup/unified/full-3.0/hook-aware XI mcode/strict-zero-UB 声明。
- **XI-SSA M9（已验证并由 lead 合并；`v3/x64-m9-verify` HEAD `d1ffb97d72ff9538197c6b265ab117b26a5a3bc5` tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`，merge `a2b7c0dbba48ceab6b6445d8817bd5484d700b33`）**：冻结 W2 候选 `bddb91d5a8564d6f7a1a071219d33ab090d0a456`（tree `e605ab9b9c1df94f765ccb109b88d6fd1d80e501`，branch `v3/x64-m9`，base `fc35335e1737dede025a9a77ef3993459f2ebd27`）经 W3 exact-SHA 独立验证 `STATUS=PASS`（proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`；track `coord/x64/m9_verify_track.md` SHA-256 `7a729a7ba3505c889b473fceb51b353fd1ce70a69a016d4a5faf6f58f6e671d1`），并在 `v3/x64-m9-verify` 上以 merge `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` 保留候选 blob；lead 接受 PASS 后 `--no-ff` 合入 `v3-integ`，当前代码/合并头即 `a2b7c0db`（tree `911e5f9e...`，candidate blobs preserved，integ clean）。批准范围仅 #4 bounded body-local fresh `TNEW` plain fixed array（`hbits==0`，fixed in-capacity keys，straight-line numeric loop，preceding-store forwarding；no escape/TDUP/dynamic keys/hash growth/calls/branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/varargs/child/nojit/ILOOP）；`table_alloc_loop.lua` 未改（SHA-256 `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`），源边界 `fc35335e..a2b7c0db` 仅 `src/lj_xi_jit.c`（+169/-11）与 `src/lj_xi_lower.c`（+325/-28），`src/lj_xi.c`/header/serializer/recorder/trace/optimizer/assembler/GC/VM/parser/core/Makefile 未改，`LXIR_VERSION=4`/`XIB1` format 2/flags/serializer 与精确 M8 拒绝字面量不变。W3 远程验证：clean build `LuaJIT 2.1.1798374001` binary SHA-256 `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`（0 warnings/errors/rolling，9 core hashes match）；gate points `0/1/2/100/101/102/1000/200000 -> 0/3/9/15150/15453/15759/1501500/299580`；M2 双模式 zero fallback/mid/deopt `executed=1` `xi_insns=19016/3800016`；XI JIT 单 loop-linked root trace `compile_attempts=1 rejections=0 trace_built=1 trace_aborts=0`；`nins=32 nk=12 nexit=10 nsnap=10 mcode_bytes=410`；patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`；no snapshot at PC5/side trace/abort/blacklist/penalty；official TNEW/FLOAD/AREF/ASTORE/PHI rows；audits pre-S2 67/0、runtime 261/0、trace 271/0、IR metadata/preload/mutation 249/0、source/docs 148/0、manifest 47/0，M8/M7/M6/M5 audits 153/138、208/470、1739/429、904/163；M0–M9/preload diffs PASS default+`-joff` identical stdout SHA（`xi_ssa_diff 13410`, M1 8442, M2 5262, preload 1131, M3 926, M4 2045, M5 1928, M6 1359, M7 1439 lifted `ACCEPT table_alloc_loop M9_BODY_LOCAL_TNEW_RAW_LOOP`, M8 425; independent M9 diff PASS default stdout SHA `3b7f2cedb9ba57a63ce73807231613c3d8865d29a0635bc46694a21fa7ddd01f`, identical `-joff`）；M8 rev1 `410/1,1,1,1,1` 与 rev2 helper calls 5 exact；stress 1020 runs/0 failures；repeat/determinism 300+50 impl runs + five full `run.sh` passes（headers=136 faillines=0）failures=0；combined counts 68 scripts / xi 22 / quick 66 / default 136 / ASan 69 files x2=138；full `run.sh` 68x2=136 PASS；doc_check 0；platform PASS；seed PASS；checkhook binary SHA `f90e85341ad6474397569217681e462c0c08bd7d3f1cf06a9af4960a57ab8557` runs=36 failures=0 probe 8/8；ASan/UBSan 69x2=138 PASS（0 ASan/LSan，2555 recoverable UBSan lines tolerated，`ASAN_DETECT_LEAKS=0`，selfhost skipped `V3_ASAN_SKIP_SELFHOST=1`）；cleanup proof `coord/x64/m9_verify_logs/35_remote_cleanup_proof.log` `REMOTE_CLEANUP_PROOF=PASS`；verifier-only non-weakening reconciliations recorded in proof，intermediate verifier-side failures `07/14/15/21` preserved。Lead 接受 W3 PASS 并在 workspace `luajit3_m9_integ` 独立远程复核：clean build 同 binary `LuaJIT 2.1.1798374001` SHA `c767cb3a...bc79`（0 warnings/errors/rolling，9 core hashes match）；core `PASS xi_m9_verify_core failures=0`（M0–M9 diffs PASS identical cross-mode stdout；M9 diff SHA `3b7f2ced...`；audits trace 271/0、IR 249/0、source/docs 148/0、pre-S2 runtime 261/0、pre-S2 audit 67/0；M8/M7/M6/M5 audits PASS）；aux full `test/v3/run.sh` 68 scripts x2=136 PASS（`RUNSH_RC=0`）、doc_check 0（`DOC_CHECK_RC=0`）、platform PASS、seed PASS；gate with selfhost+docs `ALL GATE CHECKS PASSED`；cleanup `coord/x64/lead_logs/m9_cleanup.log` `REMOTE_CLEANUP_PROOF=PASS` + `LOCAL_CLEANUP_PROOF=PASS`（`RUNNING_CONTAINERS=0`、`BAD_MOUNT_COUNT=0`、`NO_RUNNING_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`NO_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`REMOTE_MATCH_PROC_COUNT=0`、`PROC_MOUNTINFO_LUAJIT3_COUNT=0`、`REMOTE_TMP_COUNT=0`、`REMOTE_WS_TMP_COUNT=0`、`LOCAL_MATCH_PROC_COUNT=0`）；earlier self-match diagnostic logs `m9_cleanup_selfmatch_diag.log`/`m9_cleanup_selfmatch_diag2.log` preserved historically and corrected by self-safe shell-loop/python scan；unrelated exited containers untouched。日志见 `coord/x64/lead_logs/m9_{sync,build,core,aux,gate,cleanup}.log` 与 `m9_integ_merge_review.log`。Non-claims：仅 bounded #4 TNEW fixed-array slice；无通用 #2 general call-frame/whole-call fallback-deopt、无 #5 `CAT`/`LEN`、无 escaping/GC-barrier/general allocation/TDUP/dynamic/hash/string keys、无 default promotion、无 C4/C5、无 speedup/performance、无 unified IR/VM 或完整 LuaJIT 3.0、x64 GC64 remote Linux only、无 ARM64/RV64、无 hook-aware XI mcode、无 selfhost ASan、无 strict-zero-UB claim；W2/W3 logs/proofs preserve historical failure/reconciliation records。当前集成树计数为 **68 scripts / xi 22 / quick 66 / default 136 / ASan 69 files x2 = 138**；历史 M8 合并树 66/20/64/132/67x2=134 与 W2 候选单独历史 67/21/65/134/68x2=136 保留。
- **G2e post-M9 W1 benchmark/timing follow-up（DONE；W1 self-run evidence，lead 审阅合并；W3 verification 不适用于 bench/docs-only follow-up）**：W1 branch `v3/x64-bench-m9` artifacts commit `b0252858`、docs commit `d849ce53`（base code head `a2b7c0db`，merge `8a00ebcd`），未改 workload/driver/schema/source/tests；clean candidate build `LuaJIT 2.1.1798374001` SHA-256 `c767cb3a...bc79`、official ref `LuaJIT 2.1.1795877850` SHA `36aa6b39...1998`；QUICK+ref `108 ok=64 skip=44 fail=0 RESULT=PASS`，timing `REPEAT=3+ref 324 ok=192 skip=132 fail=0 RESULT=PASS`（所有 OK `verify=ok`）；相对 G2d 增量恰为 accepted `table_alloc_loop` 的 `cur.xi_jit.jit/.joff`（quick +2/-2、timing +6/-6）；`table_alloc_loop` checksums `1501500`/`299580`，M2 双模式 zero fallback/mid/deopt `executed=1`、`xi_insns=19016`/`3800016`，XI JIT 单 loop-linked root trace `attempts=1/rejections=0/trace_built=1/aborts=0/links_loop=1/trace_count=1/ir=32/nk=12/mcode=410/nexit=10/nsnap=10`、patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`、无 snapshot PC5/side trace/abort/blacklist/penalty、`-joff` accepted no trace；M8 `call_helper_loop` `46686`/`23316951`、M7 `fallback_coercion` `500500`/`249125`、M6 `table_store_loop` `49906`/`9999864` 与 numeric/table_read/branch_phi 回归精确；#5 `string_ops_loop` `4893`/`688895` 与 `mixed_workload` `10072`/`5252381`（实际 metadata/oracle checksum；workload 未改）保持 honest reject；host load precheck `0.01/0.26/0.32`、timing before `0.50/0.37/0.35` → after `0.43/0.37/0.35`（低负载共享主机指示性，no speedup/C4/default-promotion/full-3.0/unified-IR claim）；artifacts `v3/bench/results/x64_m9_*`，raw logs `coord/x64/bench_logs/m9_*`，report `coord/x64/bench.md` `STATUS=BENCH_READY`；cleanup `coord/x64/bench_logs/m9_cleanup.log` mount/process 扫描（`NO_CONTAINERS_REMOVED`/`NO_RUNNING_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`/`NO_ALL_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`/`NO_MATCHING_PROCESSES`/`REMOTE_TMP_FILES=0`/`CLEANUP_DONE`）。
- **XI-SSA M8（已验证并合并；`v3/x64-m8` `b9129a08`，基于 M7 合并树 `c4134e23`；W3 PASS `5414d086`，merge `17008d55`）**：按批准计划 Option A 的 P0 pure-helper predicate/sidecar/M2 strict execution + S1/S2 guarded JIT helper inline，仅针对 `call_helper_loop` 的 effect-free 外层 numeric helper call；运行时 frame `SLOAD` + guarded `UREFC`/`ULOAD`/`EQ` 校验动态 helper 闭包，helper 算术通过官方 IR 内联，不改 `LXIR_VERSION=4`/XIB1 format 2/flags/serializer/默认 JIT/核心 recorder-asm。M2 对合格 shape 零 fallback/deopt（`executed=1`，`xi_insns=26015`），XI JIT 单 loop-linked root trace（`trace_built=1`/`trace_aborts=0`/`links_loop=1`/`ir=41`/`mcode=368`），`-joff` 接受无 trace；gate `call_helper_loop` 校验和 `46686`/`23316951` 不变，非eligible/effectful call+store wrapper 在任何 XI 指令/effect 前 entry fallback（不重放已完成副作用，含 M6/M7 路径）；`mixed_workload`/`table_alloc_loop`/`string_ops_loop` 仍诚实拒绝。W3 exact-SHA PASS：M8 diff `425/0` 双模式同 stdout SHA `76eba05b…ce0e`、trace 153/0、IR 138/0、source/docs 139/0、pre-S2 46/0、full `run.sh` 66×2=132 PASS、stress 930/0、ASan 67×2=134（0 ASan/LSan，recover-mode UBSan 容忍）、checkhook 32/0、gate ALL PASS；W3 cleanup 名称过滤漏掉的随机命名孤儿容器已由 lead 记录/清除（`m8_cleanup.log`，无容器挂载或进程残留，见 `XI_SSA_M8_PROOF.md` 更正节）。lead 远程复核 clean build 同 binary `LuaJIT 2.1.1798373001` sha `f954e87e…d283`、core/probe/aux/gate PASS。G2d W1 后续证据（`v3/x64-bench-m8` `58c4d6a1`，merge `9c0b8763`；W3 verification 不适用于 bench/docs-only follow-up）：official ref `LuaJIT 2.1.1795877850` sha `36aa6b39…1998`；QUICK+ref `108 ok=62 skip=46 fail=0`、timing `REPEAT=3+ref 324 ok=186 skip=138 fail=0` 全部 `verify=ok`；host load precheck `0.04/0.19/0.75`、timing before `0.45/0.29/0.73` → after `0.46/0.31/0.73`（低负载共享主机指示性，no speedup/C4 claim）；`call_helper_loop` checksums `46686`/`23316951`、M2 双模式 zero fallback/deopt `executed=1`/`xi_insns=26015`/`13000015`、XI JIT 单 loop trace `links_loop=1`/`trace_count=1`/`ir=41`/`mcode=368`、`-joff` accepted no trace；M6/M7/numeric/table_read/branch_phi 回归精确；#4 table_alloc_loop、#5 string_ops_loop/mixed_workload 保持 honest reject；cleanup `DOCKER_MATCHING=NONE`/`PS_MATCHING=NONE`、无容器/进程残留。无通用 call-frame/whole-call deopt、#4/#5/default-promotion/性能声明；历史 revision-1 `05562798` 的 W3 FAIL（effect replay）保留在证明与日志中。
- 核心代码集成提交：`c8dc75d`（M3 合并后的集成修复）→ Stage B `a0032a3f`（删除 obsolete x86/arm/ppc/mips/mips64 VM/DynASM/emitter/disassembler 后端，x64 GC64 + provisional arm64）→ M4 `7b0264f5`（closed numeric-loop read-only table-load JIT）→ M5 `0768bdbf`（closed acyclic branch/PHI scalar loop JIT，verifier `a66eb404`）→ M6 `8d9f006a`（effect-safe raw table-store loop JIT，verifier `8c7693c0`）→ M7 `defa2d93`（bounded numeric-string arithmetic coercion loop JIT，verifier `86a39224`）→ M8 `b9129a08`（guarded pure-helper call JIT，verifier `5414d086`，merge `17008d55`）→ G2d `58c4d6a1`（M8 timing/artifacts，merge `9c0b8763`）→ G4 docs `219cd088`（merge `74d3e9a4`）→ M9 `bddb91d5`（bounded #4 body-local TNEW fixed-array loop JIT，W3 PASS `d1ffb97d`，merge `a2b7c0db`）→ G2e W1 `b0252858`/`d849ce53`（merge `8a00ebcd`）与 W0 M9 docs `db0df669`（merge `69b7b62c`）→ audit2 fixes/W0 docs `7e19cc44`/`4b43a13d` → post-M9 correctness fix `75deb7cc`（W3 PASS `25aad098`，lead merge `dc189f47`）（含 XI-SSA M0–M9、preload format 2、selfhost standalone seed M0a/M0b/M0c、platform policy Stage A+C、C2 fuzz/strict-UB/checkhook）。
- 方向审计与 x64-first 目标：`v3/docs/ROUTE_REVIEW.md` 是历史路线审计（基线 `9990ca23`、M0–M4 范围），给出方向/缺口的定性判断与参考索引，但不含百分比；三项旧审计估算——方向对齐 **约 75–85%**、直接核心工作占比 **约 10–18%**、#1092 核心完成度 **约 5–10%**——来自 `coord/x64/GOALS.md` 与 `coord/x64/g4_convergence_ledger.md` 的 **prior audit estimates（历史审计估算）**，不是 `ROUTE_REVIEW.md` 中的数字、不是本轮新测量，且三项必须分开解读；M5 是前置验证切片；M6 已把 C1 #1 isolated blocker（`table_store_loop` 从 M5 reject 到 M6 accepted/loop trace、exact checksum）实际降低，M7 已把 C1 #3 isolated coercion blocker（`fallback_coercion` 从 M6 trace abort/M2 whole-call fallback 到 M7 XI trace built、M2 zero fallback/deopt、exact checksums）实际降低，G2c 低负载共享主机指示性时序进一步确认 M7 XI JIT trace 接受且不改变状态计数（no speedup/C4 claim），M8 降低了 #2 的 isolated pure-helper effect-free shape（`call_helper_loop` M2 zero fallback/deopt、XI trace accepted），M9 降低了 #4 的 isolated `table_alloc_loop` bounded body-local fresh `TNEW` fixed-array shape（M2 zero fallback/deopt、XI single loop trace、exact checksums），G2d/G2e 低负载共享主机 timing 仅作为指示性 follow-up（no speedup/C4 claim），通用 #2 call-frame/whole-call fallback/deopt、#4 通用 alloc/GC-escape 与 #5 string CAT/LEN 仍未解决；不声称完整统一 IR/VM/C4；x64-first 收敛约束与 C0–C5 门禁见 `v3/docs/X64_CONVERGENCE_SPEC.md`，9-workload C1 排名、M6/M7/M8 timing follow-up、G2e post-M9 timing/artifacts 见 `v3/docs/X64_BENCH_BASELINE.md`（M9 仅 bounded #4 slice 已验证合并；C4/C5=0，未达 C4 阈值不默认推广）。
- 组织仓库 refs 状态以 `coord/lsremote_org.txt` 为准；本轮 docs closeout 不记录 push 计数/状态；上游仓库未改动
- 最终门禁、构建矩阵、交叉构建与 ASan 验证均在 Docker 构建器中严格串行执行
- **历史/冻结记录（非当前 x64 核心能力）**：ARM64 QEMU 运行期验证分支 `v3/qemu-arm64-runtime`（基于 `9990ca23`，仅为保留的 provisional arm64 后端历史证据）：修复 ARM64
  dispatch 扩展 opcode 范围、`vm_arm64.dasc` trace-exit hook 静态分派、dual-number
  FFI bitop、XI dual-number 整数语义与 dual-number 测试期望；clean ARM64 跨编译构建
  0 warnings/errors，QEMU 下 `test/v3/run.sh` **58×2=116 RC=0**，M0–M4/preload 差分全
  PASS；同树 x64 回归 **116/116 RC=0**。详见
  [`v3/docs/ARM64_QEMU_VALIDATION.md`](v3/docs/ARM64_QEMU_VALIDATION.md)

## 本轮合并的新分支

- `v3/enhance-selfhost-syntax` — selfhost v3 语法切片（`//`、位运算、复合赋值、命名 vararg、短 lambda）
- `v3/fix-critical2` — 非 x64 位运算元方法修复；bcread 畸形 dump 校验 + compat 矩阵
- `v3/enhance-ffi128-ops` — 可移植 128 位位运算/移位/除模/floor-div
- `v3/enhance-selfbuild-fixedpoint` — 确定性行号 dump、版本化 IR codec v1、全模块固定点、stage3 C2/VM2
- `v3/enhance-tooling-repro` — 构建复现、依赖/ARM 断言、matrix/asan/crossbuild/doc_check 门禁
- `v3/enhance-jit-frontier` — `..=`、`table.remove`、非十进制 `tonumber(s,base)` 录制与 fallback budget
- `v3/enhance-selfhost-phi` — PHI 剪枝/转发、VM PHI plan 缓存、frame 常量共享
- `v3/enhance-pattern-ctfe-accounting` — pattern 堆缓冲 GC 记账、CTFE 确定性内存/大小预算
- `v3/enhance-gc-matrix` — finalizer/vmevent 捕获 OOM 后 GC flags 恢复 + GC matrix 测试
- `v3/enhance-serializer-envelope` — serializer 版本化信封 v1、C decoder 加固、确定性 fuzz 矩阵
- `v3/enhance-selfhost-tco` — selfhost `TAILCALL` 帧复用、全局 `host_depth`/`max_reentry=256`、内部路径过滤
- `v3/docs-final-sync` — 新增/同步 v3 文档、过期声明修正、`doc_check.sh` 0 failures
- `v3/core-xi-ssa` — **核心 XI-SSA M0**：字节码→CFG-SSA/PHI/verifier + 无字节码 C 解释器、`require("jit.xi").compile` 标量数值/布尔子集、独立 12207 检查差分 harness
- `v3/core-xi-m1` — **核心 XI-SSA M1**：真实 Lua `TValue`、字符串常量、局部表 `TNEW/TDUP`、原始表读写、入口/运行时 guard、安全延迟回退、GC 写屏障；独立 8273 检查 M1 差分 + 13285 检查 M0 扩展差分，H11–H18 全 PASS
- `v3/core-seed-m0` — **核心 Selfhost Seed M0a**：独立 ELF（仅 libc，不链接宿主 LuaJIT）执行由构建期 `ssa2c.lua` 从 guest 源码/SSA 生成的 C 程序；自有 kernel 堆/字符串/表/mark-sweep GC/显式 roots；独立 H-S1–H-S8 全 PASS（144 checks），含链接/干净环境/差分/GC stress/ASan-UBSan
- `v3/core-seed-m0b` — **核心 Selfhost Seed M0b**：通用独立 C VM 引擎（编译一次）+ 确定性 guest IR 数据（多函数/调用帧/PHI/0/1/2+ 返回/闭包与可变 upvalue/递归 cap 256、表/字符串/GC roots）；9 个独立 custom guests 共用同一 normalized 引擎代码；独立 H-T1–H-T8 全 PASS（366 checks），ELF 65,536 B SHA-256 `b45403e3…6275182f`，ASan/UBSan/LSan 干净
- `v3/platform-baseline-policy` — **平台基线政策 Stage A（历史分支）**：`v3/platform_baseline.tsv` + 只读 `platform_policy.sh`；默认拒绝 obsolete `x86/arm/ppc/mips/mips64` 与 legacy non-GC64 x64（`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 仅兼容覆盖）；`crossbuild.sh` 默认 `x64 arm64`，obsolete=`EXPECTED-REMOVED`、`rv64`=`EXPECTED-UNIMPLEMENTED`；CI 矩阵裁到 x64/arm64 + policy job；36 checks PASS（历史 Stage A 记录；未删后端、未实现新 baseline 后端）
- `v3/platform-baseline-probe-fix` — **平台基线政策 Stage C 修复（历史分支，已合并）**：manifest 11 字段 schema 校验（畸形/截断/空/重复/篡改 `implemented=1` 均 fail closed）、`capabilities` 从 manifest 派生、`x64-v3`/`arm64-crypto`/`rv64-rva23` 只读前置探测与 `implemented=0` non-claim、`expect-unimplemented rv64` 负向检查；当时 policy tests **70 checks PASS**（Stage C 初始候选 55 checks；独立 verifier harness 更新计数期望后 **156/156 PASS**，为 Stage B 删除前历史记录）
- `v3/platform-baseline-remove` — **平台基线政策 Stage B（实验分支，非 #1092 共识）**：删除 obsolete `x86/arm/ppc/mips/mips64` 的 VM/DynASM/emitter/assembler/target/disassembler 后端文件与 console build 脚本，裁剪 host `buildvm`/核心条件编译为 x64+arm64；仅保留 x64 GC64 与 provisional arm64；`src/Makefile`/`lj_arch.h` 对 obsolete 目标与 legacy non-GC64 x64 给出 Stage B 政策拒绝诊断，`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 不再恢复已删除后端；crossbuild/policy tests/docs 更新到删除后的真实状态；policy tests **72/72 PASS**（Stage B 实测）；新 baseline x64-v3/ARM64 Crypto/RV64 RVA23 仍未实现（`implemented=0`）；Stage B 当时仅 x64 运行验证，后续 provisional arm64 的 QEMU 运行期验证见 `v3/docs/ARM64_QEMU_VALIDATION.md`，RV64 仍未验证
- `v3/core-xi-m2` — **核心 XI-SSA M2**：只读 upvalue 活值读取、严格 XI↔XI 嵌套调用（固定参数、0/1 结果；非 wrapper/guard/深度超限安全 abort 回退原调用者）、固定多返回 `RET0/RET1/RETN`；`LXIR_VERSION=3`；独立 H19–H27 全 PASS（M2 5262 checks、改编 M0/M1 13410/8442），全 `test/v3` 52×2=104 RC=0
- `v3/core-xi-m3` — **核心 XI-SSA M3 窄 JIT 消费切片（已合并）**：`LXIR_VERSION=4`/`XIB1` format 2 def→slot 与 natural-loop 元数据、独立 verifier/selftest 负例；opt-in `xi.jit.compile(fn)`/`xi.jit.stats()`（独立计数）；`src/lj_xi_jit.c` 在标准 trace 状态机内直接消费已验证 XI IR 构建 closed numeric-loop root trace（真实 IR/LOOP/PHI/快照/deopt、侧 trace 禁用、`-joff` 保留）；集成修复 JIT-patched bytecode 归一化、CFG 边界检查与 v4 metadata provenance；不是完整 LuaJIT 3.0/新 VM/性能声明
- `v3/core-seed-m0c` — **核心 Selfhost Seed M0c（可选外部 loader）**：确定性 `LJ3VM` 小端二进制格式（CRC-32/固定 section/边界/不变量校验）与 `vm_loader.{h,c}`；`ssa2c.lua --prog` 生成 `.vmprog`/`.lj3vm`，`seed_main --program` 加载；默认 M0b 编译内置路线与生成 C 不变；独立验证 244 checks PASS；仍非官方字节码 VM/自举固定点/`dasc` 淘汰
- `v3/core-xi-m4` + `v3/core-xi-m4-verify` — **核心 XI-SSA M4 只读表加载 JIT 切片（实现 `7b0264f5` + 独立 verifier `9ccbe1e3`，均已合并，merge `e536eae3`）**：复用已验证 `LXIR_VERSION=4`/`XIB1` format 2 sidecar；在 closed numeric-loop root trace 中支持 loop 外 TAB base（scalar slot、无 metatable）的只读 raw `TGETS`（string const）/`TGETB`（0..255）/numeric-key `TGETV`；typed `IRT_TAB`/`IRT_NUM` SLOAD、metatable-null `FLOAD` guard、table 指令 PC snapshots、官方 raw `lj_record_idx`（`idxchain=0`）、numeric load 归一化与 clean BADTYPE abort；不修改 serializer/M2 runtime/recorder/trace 核心，仍拒绝 stores/allocations/calls/upvalues/globals/metamethod trace ops/table PHI/动态 key/布尔 PHI/body branches/nested loops/side traces；新增 `test/v3/xi_ssa_m4.lua`；独立 verifier 接管 `test/v3/xi_ssa_m4_diff.lua`（2046 checks 双模式同 stdout SHA-256 `0c76a3c7…41c0fc`）、更新 M3 diff（918 checks）、新增 `v3/verify_m4/`（trace audit 1343 checks + source/docs audit 69 checks）与 `XI_SSA_M4_PROOF.md`；消息更新为 `prototype has unsupported flags for M4 JIT` / `XI IR is not eligible for M4 numeric/table loop JIT`；候选 `7b0264f5` 独立验证 PASS；集成树 `ce48013e` 独立复验 PASS（verifier commit `e706203e`，M4 2046/M3 918/trace audit 1343/source 69、full `run.sh` 116、doc_check 0）
- `v3/core-xi-preload` — **XI-SSA canonical preload/serialization 工具切片**：`xi.dump(fn)` 生成确定性 `XIB1` blob（LE 布局 + CRC-32 + 64-bit 原型指纹），`xi.preload(fn, blob)` 严格校验/`lj_xi_verify`/re-lowering provenance 后附着 sidecar；不改 M2 stats、不改 `string.dump` 输出；M3 集成后升级为 format 2 / `LXIR_VERSION=4`，保留 canonical 模板表/字节码指纹与 JIT-patch 归一化；不是自动持久化

另有早期 19 个基础/修复/特性分支（`v3/selfhost`、`v3/jit`、`v3/ffi`、`v3/gc`、
`v3/syntax`、`v3/pattern`、`v3/global`、`v3/instr`、`v3-base` 等）保留在同一
分支历史中；完整提交表见 [`v3/docs/V3_STATUS.md`](v3/docs/V3_STATUS.md) §1。

## 关键新增能力

### 核心：XI-SSA 可执行统一 IR（M0 标量 → M1 真值/表/字符串 → M2 upvalue/调用/多返回 → Preload → M3 窄 numeric-loop JIT → M4 只读表加载 → M5 branch/PHI → M6 table-store → M7 numeric-string coercion → M8 pure-helper call → M9 body-local TNEW fixed-array）
- **M0（`v3/core-xi-ssa`）**：官方 C 代码库加入 `src/lj_xi.h` / `lj_xi_lower.c` / `lj_xi.c`；
  字节码白名单→CFG/支配树/dominance-frontier PHI→不可变 packed SSA IR；无字节码 C 解释器
  直接在 Lua 栈 `TValue` 槽上执行；`require("jit.xi").compile(fn)` 返回 C wrapper；
  `xi.stats()`/`statsreset()`；dump 不变、sidecar 不序列化；数值/布尔/nil 标量子集。
- **M1（`v3/core-xi-m1`）**：扩展到真实 Lua `TValue` 与 GC 对象：字符串常量（proto KGc
  索引，IR 无 GC 指针）、局部表 `TNEW`/`TDUP`（模板表只存索引、`lj_tab_dup` 复制，
  含常量表字面量）、原始 `TGETS/TGETB/TGETV/TSETS/TSETB/TSETV`；输入/加载表只读、禁止写，
  写操作仅允许写本函数 `TNEW/TDUP` 产生的局部表（跨 MOV/PHI 传播的局部性分析）；
  入口 guard（数值必需/无 metatable 表读参数）与运行时 guard（算术/有序比较非数值、
  非原始 equality、非法键/metatable 等回到原函数重新开始）；因接受子集对外无副作用，
  mid-run 回退是安全的；所有表写入走 `lj_gc_barriert` 写屏障且新表/中间值通过 Lua 栈生根。
- **M2（`v3/core-xi-m2`）**：`LXIR_VERSION=3`；只读 `BC_UGET`→`XI_OP_GETUPVAL`（读原闭包 open/closed
  活 upvalue cell，IR 不存 GC 指针，写 upvalue/子闭包仍拒绝）；严格 XI-to-XI 嵌套 `BC_CALL`
  （`B=1/2` 即 0/1 结果、固定参数 `C-1` 个；`CALLM/CALLT/TAILCALL/多结果 CALL` 拒绝）；
  目标必须是本 runtime 的 XI wrapper，普通 Lua/C/可调用表/非 wrapper 或任何严格 guard 失败
  立即 abort 外层 XI 并仅执行原调用者一次（不重复原 callee 副作用）；局部递归深度 cap 64；
  固定多返回 `RET0/RET1/RETN`（`RETN` 精确结果数/nil/截断）；stats 保持一次外层
  fallback/midfallback/deopt 记账；`GETUPVAL`/`CALL` 结果静态非局部 `ANY`，禁止写其返回表。
- **Preload 工具切片（`v3/core-xi-preload`）**：`xi.dump(fn)` → 确定性 canonical
  `XIB1` blob（LE、CRC-32、原型指纹覆盖归一化 bytecode/数值常量/字符串/模板表
  canonical 内容）；`xi.preload(fn, blob)` 严格校验 + re-lowering provenance 后
  附着 sidecar，不改变 M2 stats；同 blob 幂等，不同 blob 拒绝；失败不附着；
  `string.dump` 仍不携带 sidecar。M3 集成后为 format 2 / `LXIR_VERSION=4`
  （附加 defslots/loops 元数据），独立 harness 适配后 **1131 checks / 0 fail**
  （D1/D2、provenance、JIT-patched dump/preload 仍覆盖）。
- **M3 窄 JIT 消费切片（`v3/core-xi-m3`，已合并）**：`xi.jit.compile(fn)` 返回
  wrapper 或 `nil,err`，`xi.jit.stats()` 独立计数；`src/lj_xi_jit.c` 仅在已验证
  eligible v4 proto 的 root `BC_LOOP` 处直接消费 XI IR，经官方 emitter 生成
  closed numeric-loop root trace，复用标准 optimizer/snapshots/deopt/assembler/
  bytecode patch；marked proto 禁用侧 trace；`-joff`/拒绝/abort 保持原字节码。
  只支持封闭数值循环形状（无表/字符串/upvalue/调用/分配/boolean PHI/短条件多块/
  嵌套循环/侧 trace），不是零字节码/无 warmup/性能声明；初始验证为 x64 远程验证，
  后续 ARM64 QEMU 下 M3 差分 918 checks 双模式 PASS（见 `v3/docs/ARM64_QEMU_VALIDATION.md`）。
  独立验证与诚实限制见 `XI_SSA_M3_PROOF.md`（原候选独立 FAIL 2 项已修复；集成树 `a616018` 独立 PASS：差分 909 checks + trace audit 674 checks；proof 保留当时 x64 范围）。
- **M4 只读表加载 JIT 切片（`v3/core-xi-m4` + `v3/core-xi-m4-verify`，已合并）**：
  `xi_compute_eligibility`/独立 verifier 保持 closed single header+latch
  numeric loop，新增 loop 外 `PREQ_TAB` param/`MOV` alias table base（单
  scalar slot、无 metatable），允许 `TGETS` string const、`TGETB` 0..255、
  numeric-key `TGETV`（numeric const/outside scalar/header PHI）；load 结果
  （含 MOV 临时）只允许被 numeric arithmetic/ordered compare/header numeric
  data 消费，禁止作为 base/PHI/loop-carried/store/call arg/outside def。
  `src/lj_xi_jit.c` 使用 per-def kind scratch、typed `IRT_TAB`/`IRT_NUM`
  SLOAD（`IRSLOAD_TYPECHECK` + 运行时 TValue 校验）、一次性 metatable-null
  `FLOAD TAB_META` + `IRTG(IR_EQ, IRT_TAB, null)` guard、在 table 指令
  `srcpc` 加 snapshot 后调用官方 raw `lj_record_idx`（`idxchain=0`）、
  `IR_CONV NUM_INT` 归一化并保留原始 load TRef 供 snapshots；非数字 load/key
  或非 null metatable 在 build 期 clean abort/拒绝，不扩展 M2 语义。消息改为
  M4 truth wording；保留 `lj_record_stop(LJ_TRLINK_LOOP)`、side/non-loop root
  blocking、stats 隔离、wrapper、`-joff`、M2 stats/bytecode/dump 不变。
  独立 verifier `9ccbe1e3` 已合并并接管 `test/v3/xi_ssa_m4_diff.lua`
  （**2046 checks** 双模式同 stdout SHA-256 `0c76a3c7…41c0fc`）、更新
  `test/v3/xi_ssa_m3_diff.lua`（**918 checks**）、新增
  `v3/verify_m4/trace_audit.lua`（**1343 checks**）、source/docs audit
  （69 checks）与 `XI_SSA_M4_PROOF.md`；候选 `7b0264f5` 独立验证 PASS
  （`LuaJIT 2.1.1798349186`，SHA-256 `e9804829…39efd5`）。M4 当时真实计数
  `test/v3` 58×2=116（xi 12；quick 56×2=112；ASan selector 59 文件×2=118）。
  集成树（Stage B + M4 + verifier + audit 修复 `ce48013e`）lead 远程验证：
  clean build 0 warnings/errors（`LuaJIT 2.1.1798359117`，binary SHA-256
  `77b9f53e3fc8074dff78aa89316a14f30cfd5141840a38e20f4b67b4214b10b3`）；
  `test/v3/run.sh` **58×2=116 RC=0**；M0–M4/preload 差分
  13410/8442/5262/918/2046/1131 全 PASS；trace audit 1343/0；`matrix`
  60/3/0；`crossbuild` 4/1/0；platform policy 72/0；seed/M0c PASS；
  gate（selfhost+docs）ALL PASS；doc_check failures=0；ASan/UBSan
  59×2=118 PASS（0 ASan/LSan，2151 recover-mode UBSan 容忍，
  `V3_ASAN_SKIP_SELFHOST=1`）。日志 `coord/xi_m4_*`，报告
  `coord/xi_m4_impl.md`/`coord/xi_m4_track.md`；文档 `v3/docs/XI_SSA_M4.md`、
  `v3/docs/XI_SSA_M4_PROOF.md`。仍不是完整 LuaJIT 3.0/新 VM/性能/零 warmup
  声明；M4 候选/集成 proof 为 x64 远程验证，后续 ARM64 QEMU 下 M4 差分 2046 checks
  双模式 PASS（见 `v3/docs/ARM64_QEMU_VALIDATION.md`），RV64 仍未验证。
- **M5 branch/PHI 前置切片（`v3/core-xi-m5` + verify，已合并）**：单 natural loop 内 acyclic CFG、boolean/numeric PHI、短条件 guard、read-only table loads in arms，仍用 v4/format 2；冻结候选 `0768bdbf` 独立 verifier PASS `a66eb404`，只是前置验证切片而非实测 fallback 收益证明。
- **M6 effect-safe raw table-store loop JIT（已合并 `17a87fff`）**：冻结候选 `8d9f006a`、独立 verifier PASS `8c7693c0`；outside-loop raw table base 的 `TSETV`/`TSETS`/`TSETB` body-only stores 经官方 `lj_record_idx`/`IR_ASTORE`/`IR_HSTORE`/`IR_NEWREF`/`IR_TBAR`，guard-before-effect 与 exact post-store snapshots；`table_store_loop` checksum `9999864` accepted trace，`-joff` accepted no trace；proof `XI_SSA_M6_PROOF.md`。
- **M7 bounded #3 numeric-string coercion loop JIT（已合并 `aaff9a1c`）**：冻结候选 `defa2d93`、独立 verifier PASS `86a39224`；官方 `lj_strscan_num`/`lj_vm_foldarith` 与 guarded `IR_STRTO` (`IRT_NUM`)，exact arithmetic-PC snapshot；`fallback_coercion` checksums `500500`/`249125`，M2 zero fallback/deopt、XI 单 loop trace；proof `XI_SSA_M7_PROOF.md`。
- **M9 bounded #4 body-local fresh TNEW fixed-array slice（W3 PASS，已验证合并 `a2b7c0db`）**：冻结 W2 候选 `bddb91d5`（tree `e605ab9b`，branch `v3/x64-m9`，base `fc35335e`）经 W3 exact-SHA 独立验证 `STATUS=PASS`（`v3/x64-m9-verify` HEAD `d1ffb97d` tree `911e5f9e`；W3 merge candidate `82036f62` 保留候选 blob；proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`），lead 接受并 `--no-ff` 合入 `v3-integ` 为 `a2b7c0db`（tree `911e5f9e`，integ clean）。范围仅 #4 bounded body-local fresh `TNEW` plain fixed array（`hbits==0`、fixed in-capacity keys、straight-line numeric loop、preceding-store forwarding；no escape/TDUP/dynamic keys/hash growth/calls/branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/varargs/child/nojit/ILOOP）；source boundary `fc35335e..a2b7c0db` 仅 `src/lj_xi_jit.c`（+169/-11）与 `src/lj_xi_lower.c`（+325/-28），`LXIR_VERSION=4`/`XIB1` format 2/flags/serializer 与精确 M8 拒绝字面量不变，`table_alloc_loop.lua` 未改（SHA-256 `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`）。W3 结果：clean build `LuaJIT 2.1.1798374001` binary SHA `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`；gate points `0/1/2/100/101/102/1000/200000 -> 0/3/9/15150/15453/15759/1501500/299580`；M2 zero fallback/mid/deopt `executed=1`/`xi_insns=19016/3800016`；XI JIT single loop trace `compile_attempts=1/rejections=0/trace_built=1/trace_aborts=0`；`nins=32/nk=12/nexit=10/nsnap=10/mcode_bytes=410`，patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`；audits pre-S2 67/0、runtime 261/0、trace 271/0、IR 249/0、source/docs 148/0、manifest 47/0；M9 diff PASS default/`-joff` 同 stdout SHA `3b7f2cedb9ba57a63ce73807231613c3d8865d29a0635bc46694a21fa7ddd01f`；stress 1020/0、determinism 300+50 impl runs + five full `run.sh`（headers=136 faillines=0）0 failures；full `run.sh` 68x2=136 PASS、doc_check 0、platform PASS、seed PASS；checkhook binary SHA `f90e85341ad6474397569217681e462c0c08bd7d3f1cf06a9af4960a57ab8557` runs=36 failures=0 probe 8/8；ASan/UBSan 69x2=138 PASS（0 ASan/LSan，2555 recoverable UBSan lines tolerated，`ASAN_DETECT_LEAKS=0`，selfhost skipped `V3_ASAN_SKIP_SELFHOST=1`）；cleanup `REMOTE_CLEANUP_PROOF=PASS`。Lead remote integration validation（workspace `luajit3_m9_integ`）：clean build 同 binary SHA `c767cb3a...bc79`（0 warnings/errors/rolling，9 core hashes match）；core `PASS xi_m9_verify_core failures=0`；aux full `run.sh` 68x2=136 PASS `RUNSH_RC=0`、doc_check 0 `DOC_CHECK_RC=0`、platform/seed PASS；gate selfhost+docs `ALL GATE CHECKS PASSED`；cleanup `REMOTE_CLEANUP_PROOF=PASS` + `LOCAL_CLEANUP_PROOF=PASS`（`RUNNING_CONTAINERS=0`、`BAD_MOUNT_COUNT=0`、`REMOTE_MATCH_PROC_COUNT=0`、`PROC_MOUNTINFO_LUAJIT3_COUNT=0`、`REMOTE_TMP_COUNT=0`、`REMOTE_WS_TMP_COUNT=0`、`LOCAL_MATCH_PROC_COUNT=0`）；logs `coord/x64/lead_logs/m9_{sync,build,core,aux,gate,cleanup}.log`、`m9_integ_merge_review.log`；proof/track 保留 W2/W3 历史失败/审计 reconciliation；无通用 #2/#4-general/#5/default-promotion/C4/C5/speedup/unified-IR/3.0 claim。
- **M8 bounded #2 pure-helper call slice（已验证合并 `17008d55`）**：冻结候选 `b9129a08`、独立 verifier PASS `5414d086`；P0 pure-helper predicate/sidecar/M2 strict execution + S2 guarded JIT helper inline，运行时 frame `SLOAD`/guarded `UREFC`/`ULOAD`/`EQ` 校验动态 helper closure，helper arithmetic 经官方 IR；仅接受 effect-free outer + pure numeric helper，`call_helper_loop` checksums `46686`/`23316951`、M2 zero fallback/deopt、XI 单 loop trace，非eligible effectful/call wrapper entry fallback 不重放副作用；proof `XI_SSA_M8_PROOF.md`（保留 revision-1 `05562798` FAIL 与 cleanup correction）。
- **验证**：verifier 校验布局/CFG/支配/SSA/类型/字符串与模板常量索引/局部表来源/入口
  guard 元数据/M2 upvalue 界/CALL 参数结果跨度/RETN 跨度；`_verify_selftest` 覆盖
  M0/M1/M2 畸形模板。独立差分：改编 M0 `xi_ssa_diff.lua` **13410 checks**、M1
  `xi_ssa_m1_diff.lua` **8442 checks**、M2 `xi_ssa_m2_diff.lua` **5262 checks**，
  default/`-joff` 全通过；`xi_ssa_m0/m1/m2.lua` 两模式通过；H19–H27 独立审查全 PASS
  （D1 为原 prompt BC_CALL 操作数标签互换的契约修订，以真实 `B=nresults+1,C=nargs+1`
  为准，多参数固定调用为接受扩展）。
- **诚实范围**：**不是完整 #1092 XI-SSA/JIT/VM 替换**。M3–M9 都是 opt-in、x64 验证的 closed loop root-trace 切片：M5 是前置 CFG/PHI 覆盖而非收益证明，M6 仅 raw table stores，M7 仅 numeric-string arithmetic coercion，M8 仅 effect-free 外层 + 无 upvalue/无分配/无副作用 pure numeric helper call，M9 仅 bounded #4 body-local fresh `TNEW` plain fixed-array raw-access loop（fixed in-capacity keys/straight-line numeric loop；no escape/TDUP/dynamic/hash/string keys/general allocation/GC escape）；仍无通用 #2 call-frame/whole-call fallback-deopt、#4 通用 alloc/GC-escape、#5 string CAT/LEN、globals/varargs/闭包/upvalue 写/多结果 CALL/CALLM/尾调用/RETM/metamethod 执行/FFI/coroutine/`^`/`//`/位运算/数值与泛型 for/输入表写、string JIT、侧 trace、自动持久化/JIT 统一/VM 替换；递归超过 64 层回退原字节码；M0 性能探测在当前循环上 XI 解释器约比 `-joff` 字节码慢 3.7x、比 trace JIT 慢 28x（非性能竞争实现）。Preload 仅提供显式 canonical blob 工具，不是自动持久化；M8 仅降低 #2 的 pure-helper isolated shape，M9 仅降低 #4 的 isolated `table_alloc_loop` bounded body-local TNEW fixed-array shape，不表示通用 helper call/whole-call fallback/deopt 或通用 alloc/GC-escape 已解决；C4/C5=0，无默认推广/性能/speedup/统一 IR/VM/完整 LuaJIT 3.0 声明。
  详见 `v3/docs/XI_SSA_M0.md`、`XI_SSA_PROOF.md`、`XI_SSA_M1.md`、
  `XI_SSA_M1_PROOF.md`、`XI_SSA_M2.md`、`XI_SSA_M2_PROOF.md`、`XI_SSA_PRELOAD.md`、
  `XI_SSA_PRELOAD_PROOF.md`、`XI_SSA_M3.md`、`XI_SSA_M3_PROOF.md`、`XI_SSA_M4.md`、
  `XI_SSA_M5.md`、`XI_SSA_M5_PROOF.md`、`XI_SSA_M6.md`、`XI_SSA_M6_PROOF.md`、
  `XI_SSA_M7.md`、`XI_SSA_M7_PROOF.md`、`XI_SSA_M8.md`、`XI_SSA_M8_PROOF.md`、
  `XI_SSA_M9.md`、`XI_SSA_M9_PROOF.md`。

### 平台基线政策 Stage B + Stage C（实验方向，非 #1092 共识）
- `v3/platform_baseline.tsv` 列出三个 baseline 目标（`x64-v3`/`arm64-crypto`/`rv64-rva23`，均 `implemented=0`、`capability_implemented=0`、`planned_unimplemented`）和五个 `deprecated_by_policy` 旧目标（`x86/arm/ppc/mips/mips64`，其 VM/DynASM/emitter/disassembler 等后端文件已在 Stage B 删除）；Stage C 追加 `capability_id`/`capability_status`/`capability_implemented`/`probe` 字段。
- `platform_policy.sh` 在每条命令前严格校验 11 字段 manifest schema：缺头/空/注释-only、字段数错误、非法状态、重复 id/arch/capability id、`planned_unimplemented` 行 `implemented!=0`/`capability_implemented!=0` 或 capability 字段矛盾均非零失败并给出诊断；`capabilities` 的 baseline/implemented/obsolete/capability-implemented 列表从 manifest 派生，obsolete override 报告为 `none`。
- Stage B 行为：删除 obsolete x86/arm/ppc/mips/mips64 VM/DynASM/emitter/assembler/target/disassembler 文件、`xedkbuild.bat`/`psvitabuild.bat`，host `buildvm` 与核心条件编译只保留 x64+arm64（保留共享 x64/x86 文件与 ARM64 文件）；`src/Makefile`/`lj_arch.h` 对 obsolete 目标与 legacy non-GC64 x64 给出明确政策拒绝诊断；`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 被忽略、不能恢复已删除后端；`crossbuild.sh` 默认 `x64 arm64`，显式 obsolete 输出 `EXPECTED-REMOVED`（不调用 make/dasc/buildvm、不计 PASS/SKIP），`rv64` 输出 `EXPECTED-UNIMPLEMENTED`；`.github/workflows/v3.yml` 保持 `platform-policy` job 与 x64/arm64 矩阵。
- Stage C 只读探测：`probe x64|arm64-crypto|rv64` 仅报告编译器/CPU/缺失前置条件与 `implemented=0` non-claim，不新增 fake 后端、`jit.arch` 或 VM/JIT codegen；`expect-unimplemented rv64` 仅在该 capability 未实现时成功。
- **验证**：Stage B 候选 `a0032a3f` 独立 verifier `verify_platform_b.sh` **164 checks / 0 fail PASS**（`PLATFORM_B_PROOF.md`；原 `760fba53` 因 6 处 stale docs FAIL 后修复）；最终集成树（Stage B + M4 + audit 修复 `ce48013e`）由 lead 远程验证 `test_platform_policy.sh` **72/72 PASS**、默认 `crossbuild.sh` **pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0**、`sh test/v3/run.sh` **58×2=116 RC=0**、`matrix.sh` **pass=60 skip=3 fail=0**、`gate.sh`（selfhost+docs）**ALL GATE CHECKS PASSED**、clean x64 build 0 warnings/errors（`LuaJIT 2.1.1798359117`，sha `77b9f53e…10b3`）、`doc_check.sh` 0 failures、ASan/UBSan selector **59 文件×2=118 PASS**（0 ASan/LSan，2151 recover-mode UBSan 容忍，skip selfhost）。Stage B 独立 harness 已适配最终集成树并在 `06c69c17` 独立复验 **PASS 167/0**（verifier commit `9424ecf2`，`PLATFORM_B_PROOF.md`：clean build 0 warnings/errors `LuaJIT 2.1.1798360141` sha `5495a9675e73dc22198210f6e52cb9810c55e0bca981a0316e0ce0dfb28b038d`、run.sh 58×2=116 RC=0、policy 72/0、matrix 60/3/0、crossbuild 4/1/0、gate ALL PASS、source integrity PASS、doc_check 0；保留历史候选 `a0032a3f` 164/0 记录）；历史 `xi_ssa_m3` trace-built 计数 flake 已通过 M4 测试 helper `jit.off` + 局部断言消除并实测稳定。Stage B 实现日志 `/workspace/luajit3/coord/platform_b_impl.md`、验证日志 `coord/platform_b_verify_logs/`；Stage A/C 历史记录见 `v3/docs/PLATFORM_BASELINE.md`。**未实现 x64-v3/ARM64+Crypto/RV64 RVA23 特性；provisional arm64 已有 QEMU 运行期验证（见 `ARM64_QEMU_VALIDATION.md`），RV64 仍未验证；arm64-crypto 新 baseline 后端仍未实现**。

### Selfhost standalone seed M0a → M0b → M0c（真实独立 ELF 垂直切片）
- `v3/kernel/`：自有最小 kernel ABI、堆分配/记账、mark-sweep GC（显式 `KFrame` roots + 临时 root scope）、字符串、原始表，以及 M0b 的 `FUNC`/`CELL`/`TUPLE` 对象/GC/根；不包含或链接宿主 LuaJIT 头/GC/对象/运行时。
- **M0a（历史，`v3/core-seed-m0`）**：guest-specialized 生成 goto CFG C；独立 ELF 31,264 B，H-S1–H-S8 144 checks PASS；M0a 源码/验证器现已归档于 `v3/seed/m0a_legacy/` 与 `v3/seed/verify/`（旧 `verify_seed.sh` 只针对 base `e6e9477` 的 M0a 快照）。
- **M0b（当前默认，`v3/core-seed-m0b`）**：`v3/seed/vm_engine.c` 为**编译一次的通用 VM**（数据驱动 `VmProgram`，无 per-guest goto/函数体）；`ssa2c.lua` 在构建期由宿主 LuaJIT+`v3/selfhost` 编译 guest IR 并只生成确定性数据表 `generated_guest.c`（单函数入口仍受约：账面无顶层副作用/多顶层 proto，但 guest 可含多函数、调用帧、PHI、0/1/2+ 返回、闭包/可变 upvalue、递归 cap 256、表/字符串、GC roots）；`lj3_seed` 只链接 libc。M0b 含 9 个独立 custom guests + 默认/alternate guest 共 10 组不同数据但同一 normalized 引擎代码。
- **M0c（可选外部 loader，`v3/core-seed-m0c`）**：`ssa2c.lua --prog` 生成确定性 `LJ3VM` 小端二进制（magic/version/CRC-32/固定 13 section 表/规范紧凑布局/边界与不变量）；`v3/seed/vm_loader.{h,c}` 在创建 kernel/执行前完整校验并拥有 libc 元数据；`seed_main --program/--load-program`/`SEED_PROG`/Makefile `PROG` 支持加载；默认 M0b 编译内置路线与生成 C 不变。
- **验证**：M0a **144 checks / 0 fail（H-S1–H-S8）**；M0b **366 checks / 0 fail（H-T1–H-T8）**，主代理合并头 `ab73b35` 重跑 `verify_m0b.sh` 亦 **checks=366 failures=0**；M0b ELF **65,536 B** SHA-256 `b45403e3…6275182f`；M0c 独立验证 **244 checks / 0 fail**（独立 parser/reserializer、6,366 malformed mutations 拒绝、3 valid mutations 接受、93 差分向量、ASan/UBSan/LSan、GC live=0、libc-only、确定性重建、`SEED_REGEN=0` C-only、256-frame 边界），默认 ELF 78,560 B SHA-256 `b52745c0…c15a95e`，默认生成 C 不变 SHA-256 `6c301830…aec2f5`；`ldd`/`readelf -d` 仅 `libc.so.6`，无宿主 LuaJIT 符号/字符串，空目录 `env -i PATH=/nonexistent` 可运行；35 默认向量 + 121 custom 向量与 stock `-joff`/JIT 精确匹配；GC stress `live_objects=0/live_bytes=0/root_frames=0`；ASan/UBSan/LSan 干净；确定性重建字节一致。
- **诚实范围**：仍是**垂直切片**而非完整 selfhost VM：不是官方 LuaJIT 字节码 VM/固定点 seed，构建期仍依赖宿主 LuaJIT generator/IR verifier/oracle；M0b 子集拒绝 TAILCALL/numeric for/TONUM/POW/IDIV/bitwise/varargs/globals/SETLISTM，CONCAT 仅字符串，kernel 类型/OOM 错误进程级 exit 2，递归固定 cap 256（与 stock 深层递归不同）；x86-64 Linux only、stop-the-world GC（无 incremental/write barrier/weak/finalizer）；M0c 只是可选外部 `VmProgram` loader（CRC-32 为完整性非认证），仍非官方字节码 VM/自举固定点，构建期仍需宿主 LuaJIT generator/verifier/oracle；尚未淘汰 `dasc`。详见 `v3/docs/SELFHOST_SEED_M0B.md`、`SELFHOST_SEED_M0B_PROOF.md`、`SELFHOST_SEED_M0C.md`、`SELFHOST_SEED_M0C_PROOF.md`（M0a 历史见 `SELFHOST_SEED_M0*`）。

### Selfhost SSA / TCO 原型
- 纯 Lua 编译器、SSA IR、verifier、确定性逐指令/终结符行号 dump；
- 版本化确定性二进制 IR codec v1；
- stage0–3 自举与 **opcodes/ir/lib/vm/compiler 全模块 C0/C1/C2 固定点**；
- stage3 使用 guest C2 编译 `lib.lua`/`vm.lua`，构造嵌套 VM2 并运行 guest codec smoke；
- PHI 剪枝/转发、VM 惰性 PHI 前驱计划缓存、frame 常量共享；
- v3 语法切片：`//`、`& | ~ << >> ~>>`、复合赋值、命名 vararg `...name`、短 lambda；
- **TCO**：`TAILCALL` 帧复用，支持 50k/100k 尾递归、互尾递归、多返回、vararg、
  方法调用、`__call`；括号截断 `return (f())` 保持非尾；
- 全局 `host_depth`/`max_reentry=256` 重入预算与 pcall 错误恢复；内部
  `vm.lua`/`lib.lua` 路径过滤，错误后 VM 可继续使用；
- 测试 `19_stack_tco.lua`、`14_verifier_bad_ir.lua`（64 checks）、
  `17_ir_codec.lua`（49 checks）。

### JIT frontier
- 录制 `..=`、`table.remove`（1/2 参 fast function）、非十进制 `tonumber(s, base)`；
- 每 `GG_State` 的 `jit.util.stats/statsreset`、`LUAJIT_JITSTATS`；
- `v3/tests/jit_fallback_budget.lua` 断言热循环零意外 fallback 与边界计数。

### 跨架构 / FFI
- 历史增强（Stage B 删除 obsolete 后端前）：修复非 x64 后端 `vmeta_bitop` 忽略元方法返回值的问题，并曾做 x86-32 multilib 运行期验证（相关 obsolete 后端文件已在实验分支 Stage B 删除，当前不再构建/支持 x86/arm/ppc/mips/mips64）；
- 可移植 128 位 `& | ~ << >> ~>> / % //`（无 `__int128`，半字实现；shift 0..127、
  除零/符号/129-bit carry 边界；`LJLIB_REC` 标注与错误帧）；
- bcread malformed dump 加固（帧/寄存器/子 op/NOJIT/VARGT 校验）与 `dump_compat` 矩阵。

### GC / Pattern / CTFE / Serializer
- finalizer/vmevent 捕获 OOM 后恢复 `gc_busy/limit_busy/no_shrink/no_finalize/limit_bypass`；
  `gc_matrix.lua` 覆盖 weak/finalizer/复活/allocator limits/emergency GC/meminfo/options；
- pattern 堆缓冲全部走 GC allocator 记账与 `lj_mem_free`，无裸 malloc/free；
- CTFE 确定性内存/大小预算（`ctfe_memory.lua` 112 checks）；
- serializer Lua 层版本化信封 v1（`LJ3S` magic/version/schema/长度/ADLER-32），
  C 解码器边界加固，确定性 fuzz 矩阵（envelope/JSON/buffer/CTFE）。

### 工具链 / 文档
- `v3/scripts/{gate,ci,matrix,crossbuild,asan,doc_check,platform_policy,test_platform_policy}.sh`；
- `matrix.sh` 覆盖 default/no-FFI/GC64；`gate.sh` 串行、超时、输出校验；
- `.github/workflows/v3.yml`、构建版本 `.relver` 真实 commit epoch（仓库根跟踪 `.relver` 是 git-archive 模板 `$Format:%ct$`，只有数值化/物化 `.relver` 被禁止提交；构建/隔离副本按真实 commit epoch 或数值 `.relver` 派生）、Makefile 依赖屏障；
- 新增 `v3/README.md`，同步 `V3_STATUS.md`/`V3_DESIGN.md`/`CI_GATE.md`/各专题文档，
  `doc_check.sh` 0 failures。

## 验证结果（当前 M9+G2e 集成树指针 + M8/G2d/G4 历史快照）

当前 `v3-integ` 代码/合并头为 **`b64647e55149bba0c5c29e4371261854b45a9f43`**（tree `85deabf33e878c66ac4b4ed0b6a4e01f32adc0a3`；lead 接受 W3 CP5 #2 M10 exact-SHA PASS（`v3/x64-cp5-verify` final `a4ca5cbf41877656b3ba25af793d422c2ba873fb`）后将 `v3/x64-cp5-impl` candidate `5d6701c33ca38d6f28eff6f60314d27b717f1ed6`（tree `bf838f5471fce5c4c1fffedf026f4ab080c5800f`）与 verifier branch `--no-ff` 合入，candidate/verifier blobs 逐字节保留（W3 exact-SHA P1–P12 PASS；tracker 同 SHA 独立对抗门禁仍 `NOT PASS`，p30/p33-case1/p34 runtime-target overwrite/re-entry 残余 blocker 未关闭；非 S2）；base `a7dbb4cae7afc914797cf0b51b96f325f33d1493`（tree `c080ad9cb3fbd5cd381919204eec5d463eff6435`）；docs closeout 在其上；组织仓库 refs 见 `coord/lsremote_org.txt`；历史 post-M9 fix 合并头 `dc189f47`/`25aad098`（tree `d5c1ba4a`，base `4b43a13d`）保留；post-M9 fix 验证见顶部条目与 `coord/x64/postm9_fix_verify.md`），历史 audit2/lead docs 合并头 `7e19cc44`（tree `be2caf4d`）与历史 M9 代码/合并头为 **`a2b7c0db`**（后续 W0 M9 docs merge `69b7b62c`、G2e bench/docs merge `8a00ebcd` 与 lead 最终 docs closeout 已纳入集成）（`a2b7c0dbba48ceab6b6445d8817bd5484d700b33`，tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`），由 lead 接受 W3 PASS 后将 `v3/x64-m9-verify`（HEAD `d1ffb97d72ff9538197c6b265ab117b26a5a3bc5`，tree `911e5f9e...`）`--no-ff` 合入产生（candidate blobs preserved，integ clean）；W2 冻结候选 `bddb91d5a8564d6f7a1a071219d33ab090d0a456`（tree `e605ab9b9c1df94f765ccb109b88d6fd1d80e501`，branch `v3/x64-m9`，base `fc35335e1737dede025a9a77ef3993459f2ebd27`）经 W3 exact-SHA 验证 `STATUS=PASS`（W3 merge candidate `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` 保留候选 blob；proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`；frozen manifest `v3/verify_m9/frozen_candidate.sha256` SHA `8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0` entries 23/23；gate_values SHA `59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51`；pre-S2 evidence SHA `070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33`；`test/v3/xi_ssa_m9_diff.lua` SHA `2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208`；track SHA `7a729a7ba3505c889b473fceb51b353fd1ce70a69a016d4a5faf6f58f6e671d1`）。批准范围仅 #4 bounded body-local fresh `TNEW` plain fixed array（`hbits==0`、fixed in-capacity keys、straight-line numeric loop、preceding-store forwarding；no escape/TDUP/dynamic keys/hash growth/calls/branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/varargs/child/nojit/ILOOP）；source boundary `fc35335e..a2b7c0db` 仅 `src/lj_xi_jit.c`（+169/-11）与 `src/lj_xi_lower.c`（+325/-28），`src/lj_xi.c`/header/serializer/recorder/trace/optimizer/assembler/GC/VM/parser/core/Makefile 未改，`LXIR_VERSION=4`/`XIB1` format 2/flags/serializer 与精确 M8 拒绝字面量不变。W3 独立结果：clean build `LuaJIT 2.1.1798374001` binary SHA `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`（0 warnings/errors/rolling，9 core hashes matched）；M9 gate points `0/1/2/100/101/102/1000/200000 -> 0/3/9/15150/15453/15759/1501500/299580`；M2 both modes zero fallback/mid/deopt `executed=1` `xi_insns=19016/3800016`；XI JIT single loop-linked root trace `compile_attempts=1 rejections=0 trace_built=1 trace_aborts=0`；`nins=32 nk=12 nexit=10 nsnap=10 mcode_bytes=410`；patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`；no snapshot at PC5/side trace/abort/blacklist/penalty；official TNEW/FLOAD/AREF/ASTORE/PHI rows；audits pre-S2 67/0、runtime 261/0、trace 271/0、IR metadata/preload/mutation 249/0、source/docs 148/0、manifest 47/0；M8/M7/M6/M5 audits 153/138、208/470、1739/429、904/163；M0–M9/preload diffs PASS default/`-joff` identical stdout SHA（13410/8442/5262/1131/926/2045/1928/1359/1439 lifted `ACCEPT table_alloc_loop M9_BODY_LOCAL_TNEW_RAW_LOOP`/425；M9 independent diff default stdout SHA `3b7f2cedb9ba57a63ce73807231613c3d8865d29a0635bc46694a21fa7ddd01f` identical `-joff`）；M8 rev1 `410/1,1,1,1,1` 与 rev2 helper calls 5 exact；stress 1020/0；repeat/determinism 300+50 impl runs + five full `run.sh`（headers=136 faillines=0）0 failures；full `run.sh` 68x2=136 PASS；doc_check 0；platform PASS；seed PASS；checkhook binary SHA `f90e85341ad6474397569217681e462c0c08bd7d3f1cf06a9af4960a57ab8557` runs=36 failures=0 probe 8/8；ASan/UBSan 69x2=138 PASS（0 ASan/LSan，2555 recoverable UBSan lines tolerated，`ASAN_DETECT_LEAKS=0`，selfhost skipped `V3_ASAN_SKIP_SELFHOST=1`）；cleanup proof `REMOTE_CLEANUP_PROOF=PASS`；verifier-only non-weakening reconciliations recorded in proof，intermediate failures `07/14/15/21` preserved。Lead remote integration validation（workspace `luajit3_m9_integ`）：clean build 同 binary `LuaJIT 2.1.1798374001` SHA `c767cb3a...bc79`（0 warnings/errors/rolling，9 core hashes match）；core `PASS xi_m9_verify_core failures=0`（M0–M9 diffs PASS identical cross-mode stdout；M9 diff SHA `3b7f2ced...`；audits trace 271/0、IR 249/0、source/docs 148/0、pre-S2 runtime 261/0、pre-S2 audit 67/0；M8/M7/M6/M5 audits PASS）；aux full `test/v3/run.sh` 68 scripts x2=136 PASS `RUNSH_RC=0`、doc_check 0 `DOC_CHECK_RC=0`、platform PASS、seed PASS；gate selfhost+docs `ALL GATE CHECKS PASSED`；cleanup `coord/x64/lead_logs/m9_cleanup.log` `REMOTE_CLEANUP_PROOF=PASS` + `LOCAL_CLEANUP_PROOF=PASS`（`RUNNING_CONTAINERS=0`、`BAD_MOUNT_COUNT=0`、`NO_RUNNING_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`NO_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`REMOTE_MATCH_PROC_COUNT=0`、`PROC_MOUNTINFO_LUAJIT3_COUNT=0`、`REMOTE_TMP_COUNT=0`、`REMOTE_WS_TMP_COUNT=0`、`LOCAL_MATCH_PROC_COUNT=0`）；earlier self-match diagnostic logs `m9_cleanup_selfmatch_diag.log`/`m9_cleanup_selfmatch_diag2.log` preserved historically and corrected by self-safe shell-loop/python scan；unrelated exited containers untouched；logs `coord/x64/lead_logs/m9_{sync,build,core,aux,gate,cleanup}.log`、`m9_integ_merge_review.log`。当前 CP5 #2 M10 S1 集成树计数为 **71 scripts / xi 25 / quick 69（69×2=138 次调用） / default 142（71×2）/ ASan 72×2=144**；历史 post-M9 fix 计数为 70/24/68/136/140/71×2=142；历史 M9 合并树 `a2b7c0db` 计数 68 scripts / xi 22 / quick 66 / default 136 / ASan 69×2=138；历史 M8/G2d/G4 集成树 `74d3e9a4`（M8 merge `17008d55` + W3 cleanup correction `2b186c5e` + lead docs `1693ccd5` + G2d merge `9c0b8763` + G4 docs cleanup merge `74d3e9a4` + lead docs）计数 66/20/64/132/67×2=134；W2 候选单独历史计数 67/21/65/134/68×2=136。M9 证据见顶部 M9 条目、`v3/docs/XI_SSA_M9_PROOF.md`、`coord/x64/m9_verify_track.md`、`coord/x64/m9_verify_logs/`、`coord/x64/lead_logs/m9_*.log`；M8 证据见 `v3/docs/XI_SSA_M8_PROOF.md` 与 `coord/x64/lead_logs/m8_*.log`；G2d evidence 见 `v3/bench/results/x64_m8_*`、`coord/x64/bench_logs/m8_*` 与 `v3/docs/X64_BENCH_BASELINE.md`（W1 self-run evidence，lead 审阅合并，W3 verification 不适用 bench/docs-only follow-up）；G4 收敛台账见 `coord/x64/g4_convergence_ledger.md`。

- **G2e post-M9 W1 benchmark/timing follow-up（DONE；W1 self-run evidence，lead 审阅合并；W3 verification 不适用于 bench/docs-only follow-up）**：W1 branch `v3/x64-bench-m9` artifacts commit `b0252858`、docs commit `d849ce53`（base code head `a2b7c0db`，merge `8a00ebcd`），未改 workload/driver/schema/source/tests；clean candidate build `LuaJIT 2.1.1798374001` SHA-256 `c767cb3a...bc79`、official ref `LuaJIT 2.1.1795877850` SHA `36aa6b39...1998`；QUICK+ref `108 ok=64 skip=44 fail=0 RESULT=PASS`，timing `REPEAT=3+ref 324 ok=192 skip=132 fail=0 RESULT=PASS`（所有 OK `verify=ok`）；相对 G2d 增量恰为 accepted `table_alloc_loop` 的 `cur.xi_jit.jit/.joff`（quick +2/-2、timing +6/-6）；`table_alloc_loop` checksums `1501500`/`299580`，M2 双模式 zero fallback/mid/deopt `executed=1`、`xi_insns=19016`/`3800016`，XI JIT 单 loop-linked root trace `attempts=1/rejections=0/trace_built=1/aborts=0/links_loop=1/trace_count=1/ir=32/nk=12/mcode=410/nexit=10/nsnap=10`、patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`、无 snapshot PC5/side trace/abort/blacklist/penalty、`-joff` accepted no trace；M8 `call_helper_loop` `46686`/`23316951`、M7 `fallback_coercion` `500500`/`249125`、M6 `table_store_loop` `49906`/`9999864` 与 numeric/table_read/branch_phi 回归精确；#5 `string_ops_loop` `4893`/`688895` 与 `mixed_workload` `10072`/`5252381`（实际 metadata/oracle checksum；workload 未改）保持 honest reject；host load precheck `0.01/0.26/0.32`、timing before `0.50/0.37/0.35` → after `0.43/0.37/0.35`（低负载共享主机指示性，no speedup/C4/default-promotion/full-3.0/unified-IR claim）；artifacts `v3/bench/results/x64_m9_*`，raw logs `coord/x64/bench_logs/m9_*`，report `coord/x64/bench.md` `STATUS=BENCH_READY`；cleanup `coord/x64/bench_logs/m9_cleanup.log` mount/process 扫描（`NO_CONTAINERS_REMOVED`/`NO_RUNNING_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`/`NO_ALL_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`/`NO_MATCHING_PROCESSES`/`REMOTE_TMP_FILES=0`/`CLEANUP_DONE`）。

以下条目是各自提交/树的历史远程验证快照（含早期计数），按时间保留 provenance，不代表当前 `dc189f47` 树重新测量（历史 M9 `a2b7c0db` 快照亦保留）；当前状态以顶部与上述证据为准。全部在 Docker 构建器 `owbuild-builder:bookworm` 中严格串行（全局 flock）执行；
历史基线日志保存在开发环境 `/workspace/luajit3/{gate_final2,matrix_final2,crossbuild_final2,asan_final2}.log`。

- **历史快照：Stage B + XI-SSA M4 集成树远程验证**（192.168.10.183 Docker，串行，`v3-integ` 代码/修复头 `ce48013e` 含 Stage B + M4 impl/verify + audit 修复，`LuaJIT 2.1.1798359117`，binary SHA-256 `77b9f53e3fc8074dff78aa89316a14f30cfd5141840a38e20f4b67b4214b10b3`）：
  clean build 0 warnings/errors；`test/v3/run.sh` **58×2=116 RC=0**（M0/M1/M2/preload/M3/M4 差分 13410/8442/5262/1131/918/2046 checks 全 PASS，默认/`-joff` 同结果）；`v3/verify_m4/trace_audit.lua` **1343/0 PASS**；`doc_check.sh` failures=0；`test_platform_policy.sh` **72/72 PASS**；`matrix.sh` **pass=60 skip=3 fail=0**；`crossbuild.sh` 默认 **pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0**；`seed_check.sh` 与 `test_m0c_loader.sh` PASS；`gate.sh`（selfhost+docs）**ALL GATE CHECKS PASSED**；ASan/UBSan selector **59 文件×2 = 118** **ASAN/UBSAN CHECKS PASSED**（0 ASan/LSan；既有 recover-mode UBSan 2151 行容忍；`V3_ASAN_SKIP_SELFHOST=1`）。M4 独立 verifier `9ccbe1e3` 候选 PASS（M4 2046/M3 918/trace audit 1343/source 69）并合并；集成树 `ce48013e` 独立复验 PASS（commit `e706203e`，`XI_SSA_M4_PROOF.md`）；Stage B 候选独立 PASS 且最终集成树 `06c69c17` 独立复验 PASS 167/0（commit `9424ecf2`，`PLATFORM_B_PROOF.md`）；verifier 分支合并 `9f3bdb1e`/`4a492684`。日志 `/workspace/luajit3/coord/xi_m4_integ_*.log`、`coord/xi_m4_verify_logs/`、`coord/platform_b_verify_logs/`。
- **历史快照：XI-SSA M3 + preload/M0c/Stage C 集成树远程验证**（192.168.10.183 Docker，串行，`v3-integ` 代码头 `c8dc75d` + 文档提交，`LuaJIT 2.1.1798347067`，binary SHA-256 `895cbbc2…edfece0`）：
  clean build 0 warnings/errors；`test/v3/run.sh` **56×2=112 次调用 RC=0**（含 `xi_ssa_m3`、`xi_ssa_m3_diff`、`xi_ssa_preload_diff` 1131 checks，均 default/`-joff` 同结果；合并独立 verifier harness 后 M3 差分 909 checks + `v3/verify_m3/trace_audit.lua` 674 checks 独立 PASS）；`matrix.sh` **pass=60 skip=3 fail=0**；`crossbuild.sh` 默认 **pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0**；`test_platform_policy.sh` **70/70 PASS**；`seed_check.sh` 与 `test_m0c_loader.sh` PASS；`gate.sh`（selfhost+docs）**ALL GATE CHECKS PASSED**；ASan/UBSan selector **57 文件×2 = 114** **ASAN/UBSAN CHECKS PASSED**（0 ASan/LSan；既有 recover-mode UBSan 容忍）；`doc_check.sh` failures=0。M3 独立验证证据见 `XI_SSA_M3_PROOF.md`（原候选 `ea27d32` 独立 FAIL 2 项；集成树 `a616018` 独立 PASS）；日志 `/workspace/luajit3/coord/xi_m3_integ_*.log`、`coord/xi_m3_verify_logs/`。
- **历史快照：Core Selfhost Seed M0b 最终远程验证**（192.168.10.183 Docker，串行，合并头 `ab73b35`）：
  独立 `v3/seed/verify_m0b/verify_m0b.sh` **checks=366 failures=0**、
  `SEED M0b INDEPENDENT VERIFICATION PASSED`（H-T1–H-T8 全 PASS）；
  实现侧 `SEED_CHECK_ASAN=1 seed_check.sh` RC=0 全 PASS；clean build 0 warning；
  默认 ELF SHA-256 `b45403e3…6275182f`（65,536 B）；
  日志 `/workspace/seed_m0b_verify_final.log`、`/workspace/seed_m0b_impl_final.log`（远端）。
- **Platform baseline Stage A 历史远程验证**（192.168.10.183 Docker，串行，分支 `v3/platform-baseline-policy`；历史记录，Stage B 已删除旧后端并替换测试/告警语义）：
  clean build 0 warning；`test_platform_policy.sh` **36 PASS/0 FAIL**（Stage A 历史记录）；
  `crossbuild.sh` **pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0**；
  `matrix.sh` **pass=60 skip=3 fail=0**；日志 `/workspace/platform_policy_test.log`、
  `/workspace/crossbuild_policy.log`、`/workspace/matrix_policy.log`（远端容器）。
- **Core Selfhost Seed M0a 历史远程验证**（192.168.10.183 Docker，串行，合并头 `a59ea36`）：
  独立 verifier `v3/seed/verify/verify_seed.sh` **checks=144 failures=0**、
  `SEED M0a INDEPENDENT VERIFICATION PASSED`（H-S1–H-S8 全 PASS）；实现侧
  `SEED_CHECK_ASAN=1 bash v3/scripts/seed_check.sh` RC=0 全 PASS；独立 ELF SHA-256
  `e91c4b2d7117dc21c1052dcdef02d651e40c830c90a1c360672e5b4dbcdc64a7`（31,264 bytes），
  `ldd` 仅 libc、无宿主 LuaJIT 符号；33+42 差分向量、GC stress、ASan/UBSan/LSan
  均通过；日志 `/workspace/seed_verify_final.log`、`/workspace/seed_impl_final.log`（远端）。
- **历史快照：Core XI-SSA M2 最终远程验证**（192.168.10.183 Docker，串行，合并头 `06c3c99`）：
  clean build `LuaJIT 2.1.1798317464`（0 warning/error）；`xi_ssa_m0/m1/m2` 双模式 PASS；
  `xi_ssa_diff` **13410 checks**、`xi_ssa_m1_diff` **8442 checks**、
  `xi_ssa_m2_diff` **5262 checks** 全 default/`-joff` PASS；全 `test/v3/run.sh`
  **52×2=104 次调用 RC=0、0 FAIL**；`matrix.sh` **pass=60 skip=3 fail=0**；
  ASan/UBSan（53 文件×2，跳过慢 selfhost）**ASAN/UBSAN CHECKS PASSED**、1851 行既有
  core recover-mode UBSan、无 ASan/LSan、零 `lj_xi*`；`doc_check` 0 failures。
- **历史快照：XI-SSA Preload 工具切片最终远程验证**（192.168.10.183 Docker，串行，合并头 `a21c347`）：
  clean build `LuaJIT 2.1.1798338591`（0 warning/error）；`xi_ssa_preload` 双模式 PASS；
  `xi_ssa_m0/m1/m2` 双模式 PASS；`xi_ssa_diff` **13410**、`xi_ssa_m1_diff` **8442**、
  `xi_ssa_m2_diff` **5262** checks 双模式全 PASS；全 `test/v3/run.sh`
  **53×2=106 次调用 RC=0、0 FAIL**；`matrix.sh` **pass=60 skip=3 fail=0**；
  `test_platform_policy.sh` **36/36 PASS**（当时 Stage A 历史记录）；默认 `crossbuild.sh` **pass=4 skip=1
  fail=0 expected_removed=0 expected_unimplemented=0**；`doc_check` 0 failures；
  ASan/UBSan（`V3_ASAN_SKIP_SELFHOST=1`，54 文件×2）**ASAN/UBSAN CHECKS PASSED**、
  108 PASS、1918 行既有 recover-mode UBSan、零 ASan/LSan、7 个 xi 测试日志零 `lj_xi*`。
  日志：`/workspace/xp_test_v3.log`、`xp_matrix.log`、`xp_cross.log`、`xp_policy.log`、
  `/workspace/xi_preload_asan.log`（远端容器）。
- **Core XI-SSA M1 历史远程验证**（192.168.10.183 Docker，串行，合并头 `54b0b74`）：
  clean build `LuaJIT 2.1.1798312431`（0 warning/error）；
  `xi_ssa_m0`/`xi_ssa_m1` PASS default/`-joff`；`xi_ssa_diff` **13285 checks** 与
  `xi_ssa_m1_diff` **8273 checks** 全 PASS 双模式；完整 `test/v3/run.sh`
  **50×2=100 次调用 RC=0、0 FAIL**；`luajit2_test` **508 passed**；`luajit3_test` **11/11**；
  `matrix.sh` default/noffi/gc64 **pass=60 skip=3 fail=0**；ASan/UBSan（51 文件×2，跳过慢
  selfhost）**103 PASS**、`ASAN/UBSAN CHECKS PASSED`、无 ASan/LSan、1752 行既有 core
  recover-mode UBSan、**`lj_xi*` 0 条**；`doc_check.sh` failures=0。
- **Core XI-SSA M0 历史远程验证**：clean build `LuaJIT 2.1.1798306810`（无 warning）；
  `xi_ssa_m0` 与独立 `xi_ssa_diff`（12207 checks）default/`-joff` 全通过；
  `luajit2_test` 508、`luajit3_test` 11；UBSan 独立审查发现的 NULL `memset`
  已修复（`87ed571`）。
- **历史基线 Clean build**：`make clean && make -j1` 成功；`LuaJIT 2.1.1798294709`（非 `ROLLING`）。
- **历史快照：Full gate（早期基线树；含当前树计数注解）**：`V3_CHECK_LJ2=1 V3_CHECK_SELFHOST=1 V3_CHECK_BENCH=1 V3_CHECK_DOCS=1 V3_STRICT_EXTERNAL=1`
  输出 **`ALL GATE CHECKS PASSED`**（RC=0）：
  - arena `luajit3_test`：**11 passed, 0 failed**
  - 6 标准基准 default/`-joff` 输出精确匹配（spectral-norm `0.361967397`、
    n-body `-0.169075164 -0.169092782`、mandelbrot `571628`、
    fannkuch-redux `38 73196`、binary-trees `32767 163830`、nsieve `98610`）
  - `v3/tests/jit_*.lua`：**9×2 = 18/18** 通过
  - selfhost：**19 文件**（16 guest + 3 host-only），`ALL SELFHOST TESTS PASSED`
    （约 469s）；host 391 行 default==`-joff`；stage0..3 双模式一致；全模块固定点、
    stage3 `compiler=C2+nestedVM`、guest codec smoke、TCO/reentry 全部通过
  - `test/v3/*.lua`（当时 46×2=92/92；M1 前 48×2=96/96；M1 时 50×2=100/100；M2 历史 **52×2=104/104**；M3 历史 **56×2=112/112**；M4 集成树历史 **58×2=116/116**（含独立 verifier 接管的 `xi_ssa_m4_diff.lua` 2046 checks 与更新 M3 diff 918 checks，xi 12；M3 历史 56×2=112/112）；当前树 **71×2=142/142**（CP5 #2 M10 S1 W3 P1–P12 PASS 后合并 `b64647e5`，tracker adversarial gate 仍 NOT PASS/残余 blocker 未关闭：71 scripts / xi 25 / quick 69 / default 142 / ASan 72×2=144；W2 candidate `5d6701c3` + W3 exact-SHA PASS `a4ca5cbf` + lead merge `b64647e5`；proof `v3/docs/XI_SSA_M10_PROOF.md` `STATUS=PASS`；历史 post-M9 correctness fix 已验证合并 `dc189f47`：70 scripts / xi 24 / quick 68 / default 140 / ASan 71×2=142；W2 candidate `75deb7cc` + W3 PASS `25aad098` + lead merge `dc189f47`；proof `v3/docs/XI_SSA_POSTM9_FIX_PROOF.md` `STATUS=PASS`；M0–M9 与 post-M9 fix tests/diffs PASS default/`-joff`；历史 M9 集成树 `a2b7c0db` 计数保留 **68×2=136/136**：base `fc35335e` + 冻结 W2 `xi_ssa_m9.lua` + W3 `xi_ssa_m9_diff.lua`；W3 PASS + lead 远程集成验证见 `XI_SSA_M9_PROOF.md`/`coord/x64/lead_logs/m9_*.log`；历史 M8 合并树计数：冻结候选 `b9129a08` 的 `xi_ssa_m8.lua`/`XI_SSA_M8.md` 已与 verifier `xi_ssa_m8_diff.lua` 合入并经 W3 独立验证 PASS（diff `425/0` 双模式同 stdout SHA `76eba05b…ce0e`，trace 153/0、IR 138/0、source/docs 139/0、stress 930/0、ASan 67×2=134；merge `17008d55`）；xi 20，历史候选单独计数 65×2=130/xi 19；历史已验 M7 树 **64×2=128/128** 通过：含 `xi_ssa_m7.lua`、`xi_ssa_m7_diff.lua`，xi 18；M7 diff `1447 checks` 双模式同 stdout SHA `4fdaa7ef…a664`，trace 208/0、IR 470/0、source/docs 152/0、W3 stress 830/0、ASan 65×2=130；历史已验 M6 树 **62×2=124/124** 通过，含 `xi_ssa_m6.lua`、`xi_ssa_m6_diff.lua`，xi 16；M6 diff `1359 checks` 双模式同 stdout SHA `12df8a67…e22901`；独立 proof 见 `XI_SSA_M6_PROOF.md`）；此前 M5 树 60×2=120/120 通过（默认 vs `-joff` 逐字节一致）
  - `luajit2_test`：**508 passed**
  - `doc_check.sh`：**failures=0**
- **Matrix**（default/noffi/gc64）：**pass=60 skip=3 fail=0**
- **Crossbuild**：当前 Stage B 政策默认 `x64 arm64` 为 **pass=4 skip=1 fail=0
  expected_removed=0 expected_unimplemented=0**（obsolete/rv64 按政策记账，obsolete 后端文件已删除）；历史全目标
  **pass=14 skip=5 fail=0** 为 Stage B 前历史记录。
- **ASan/UBSan（M0 树 `9af9291`，CI 口径跳过慢 selfhost）**：**ASAN/UBSAN CHECKS PASSED**，
  49 文件×2 模式共 99 PASS，无 ASan/LSan 错误；1624 行既有 core recover-mode UBSan
  诊断按默认容忍（`lj_xi*` 0 条；已修复 NULL `memset` 的 UBSan 问题）。
- **ASan/UBSan（历史 46 脚本树）**：95 PASS，1467 行既有 recover-mode UBSan（无 ASan/LSan）

## 构建与测试

前置：Linux、`bash`、GNU `make`、C 编译器（`gcc`/`clang`）、coreutils `timeout`、
`git`（仓库根跟踪 `.relver` 是 git-archive 模板 `$Format:%ct$`；只有数值化/物化 `.relver` 被禁止提交，隔离副本可预先生成数值 `.relver`）。

```sh
# 从仓库根目录构建
make clean && make -j"${V3_JOBS:-2}"
./src/luajit -v

# 最小正确性门禁（缺少外部 arena/bench 时 SKIP）
V3_CHECK_BENCH=0 V3_CHECK_LJ3=0 V3_CHECK_LJ2=0 V3_CHECK_51=0 \
  ./v3/scripts/gate.sh ./src/luajit

# 常用脚本
./v3/scripts/ci.sh --quick     # 快速 CI 冒烟
./v3/scripts/gate.sh ./src/luajit
./v3/scripts/matrix.sh         # default/no-FFI/GC64 构建矩阵
./v3/scripts/crossbuild.sh     # 交叉/静态 VM 构建检查
./v3/scripts/asan.sh           # ASan/UBSan 独立构建与关键测试
./v3/scripts/doc_check.sh      # 文档一致性检查
```

在共享构建机上请自行用 `flock` + `timeout` 包裹所有构建/测试/基准命令；仓库内
脚本本身串行执行。门禁环境变量（`V3_CHECK_*`、`V3_SELFHOST_TIMEOUT=300`、
`V3_SELFHOST_WRAP_TIMEOUT=900` 等）详见 [`v3/docs/CI_GATE.md`](v3/docs/CI_GATE.md)
与 [`v3/scripts/README.md`](v3/scripts/README.md)。

## 文档索引

| 文档 | 内容 |
|---|---|
| [`v3/README.md`](v3/README.md) | v3 实验树入口、文件/分支架构、特性矩阵、快速开始 |
| [`v3/docs/V3_STATUS.md`](v3/docs/V3_STATUS.md) | 完整分支表、能力/验证结果、与 #1092 的差距与诚实边界 |
| [`v3/docs/ROUTE_REVIEW.md`](v3/docs/ROUTE_REVIEW.md) | 历史路线审查与参考索引（基线 `9990ca23`，M0–M4）：#1092 对齐/核心差距、可审查性缺口、论文/一手资料、历史优先下一步 + post-M9 状态注记 |
| [`v3/docs/XI_SSA_M0.md`](v3/docs/XI_SSA_M0.md) / [`v3/docs/XI_SSA_PROOF.md`](v3/docs/XI_SSA_PROOF.md) | XI-SSA M0 可执行统一 IR API/子集/限制与独立可证伪验证协议 |
| [`v3/docs/XI_SSA_M1.md`](v3/docs/XI_SSA_M1.md) / [`v3/docs/XI_SSA_M1_PROOF.md`](v3/docs/XI_SSA_M1_PROOF.md) | XI-SSA M1 真实 `TValue`/字符串/局部表/guard/回退契约、GC/写屏障论证与独立 H11–H18 验证报告 |
| [`v3/docs/XI_SSA_M2.md`](v3/docs/XI_SSA_M2.md) / [`v3/docs/XI_SSA_M2_PROOF.md`](v3/docs/XI_SSA_M2_PROOF.md) | XI-SSA M2 只读 upvalue、严格嵌套调用、固定多返回、abort 效果安全论证与独立 H19–H27 验证 |
| [`v3/docs/XI_SSA_PRELOAD.md`](v3/docs/XI_SSA_PRELOAD.md) / [`v3/docs/XI_SSA_PRELOAD_PROOF.md`](v3/docs/XI_SSA_PRELOAD_PROOF.md) | XI-SSA canonical preload/serialization 工具切片：`xi.dump`/`xi.preload` API、`XIB1` format 2、canonical 原型指纹/CRC/verifier/provenance 校验、D1/D2 独立验证与诚实边界 |
| [`v3/docs/XI_SSA_M3.md`](v3/docs/XI_SSA_M3.md) / [`v3/docs/XI_SSA_M3_PROOF.md`](v3/docs/XI_SSA_M3_PROOF.md) | XI-SSA M3 窄 JIT 消费切片：v4 defslot/loop 元数据、`xi.jit.compile/stats`、XI-built numeric-loop root trace、快照/deopt、side-trace 禁用与诚实限制；独立验证原候选 FAIL（forged preload/JIT-patched dump）→ 集成树 PASS（909-check 独立差分 + 674-check trace audit） |
| [`v3/docs/XI_SSA_M4.md`](v3/docs/XI_SSA_M4.md) | XI-SSA M4 只读表加载 JIT 切片：接受/拒绝 shape、M4 rejection messages、typed SLOAD/metatable-null guard/raw `lj_record_idx`/table-PC snapshots、numeric normalization/clean abort、安全不变量、测试与诚实限制；独立验证由 verifier 分支提供 |
| [`v3/docs/XI_SSA_M5.md`](v3/docs/XI_SSA_M5.md) / [`v3/docs/XI_SSA_M5_PROOF.md`](v3/docs/XI_SSA_M5_PROOF.md) | XI-SSA M5 closed acyclic branch/PHI scalar-loop JIT 前置切片：冻结候选 `0768bdbf` + 独立 verifier PASS `a66eb404`（M5 diff 1924 checks 双模式同 stdout SHA、trace audit 904、IR 163、source/docs 75、M3 918、M4 2042、full `run.sh` 120/120、stress 1400/0、ASan 61×2=122）；仍非实测 fallback/abort 收益证明，见路线审计 |
| [`v3/docs/XI_SSA_M6.md`](v3/docs/XI_SSA_M6.md) / [`v3/docs/XI_SSA_M6_PROOF.md`](v3/docs/XI_SSA_M6_PROOF.md) | XI-SSA M6 effect-safe raw table-store loop JIT 切片：outside-loop raw table base 的 TSETV/TSETS/TSETB body-only stores、官方 `lj_record_idx`/`IR_ASTORE`/`IR_HSTORE`/`IR_NEWREF`/`IR_TBAR`、guard-before-effect 与 post-store exact-PC 快照、pending readback forwarding、growth/GC/OOM/metamethod 语义与诚实拒绝边界；冻结候选 `8d9f006a` + 独立 verifier PASS `8c7693c0`，合并 `17a87fff`；M6 diff 1359/0 双模式同 SHA，trace 1739/0、IR 429/0、source/docs 127/0、run.sh 62×2=124、stress W3 840/0、ASan 63×2=126；`table_store_loop` XI JIT accepted/trace_built=1/abort=0/checksum `9999864`，`-joff` accepted no trace；仅 x64 remote 证据，非完整 #1092/性能/默认推广 |
| [`v3/docs/XI_SSA_M7.md`](v3/docs/XI_SSA_M7.md) / [`v3/docs/XI_SSA_M7_PROOF.md`](v3/docs/XI_SSA_M7_PROOF.md) | XI-SSA M7 bounded #3 numeric-string arithmetic coercion loop JIT（verified，merge `aaff9a1c`）：冻结候选 `defa2d93` + 独立 verifier PASS `86a39224`；official `lj_strscan_num`/`lj_vm_foldarith`, exact arithmetic-PC snapshot + guarded `IR_STRTO` (`IRT_NUM`), unchanged v4/format 2/flags/serializer, M2 eligible closed-loop zero fallback/deopt, `fallback_coercion` checksums `500500`/`249125`, M2 `executed=1`/`xi_insns>14`, XI JIT trace_built=1/abort=0/penalties/blacklist=0、单 loop trace/patch、`-joff` compile no trace；M7 diff 1447/0 双模式同 SHA，trace 208/0、IR 470/0、source/docs 152/0、stress 830/0、ASan 65×2=130；lead 集成复核 clean build 同 binary `LuaJIT 2.1.1798372001` sha `d12030dc…70587`, core/probe/aux/gate PASS；x64-only，非完整 #1092/性能/默认推广；#2/#4/#5 未解 |
| [`v3/docs/XI_SSA_M8.md`](v3/docs/XI_SSA_M8.md) / [`v3/docs/XI_SSA_M8_PROOF.md`](v3/docs/XI_SSA_M8_PROOF.md) | XI-SSA M8 verified merged slice (merge `17008d55`): frozen candidate `b9129a08`, independent W3 PASS `5414d086` (`394d733d` cleanup correction); bounded #2 `call_helper_loop` effect-free outer + pure numeric helper call — P0 pure-helper predicate/sidecar/M2 strict execution + guarded JIT helper inline with runtime frame `SLOAD`/guarded `UREFC`/`ULOAD`/`EQ` at exact GETUPVAL source PC, official arithmetic IR/folding, no calls/allocs/stores/tables/strings/barriers/side traces, unchanged v4/format 2/flags/serializer; M2 zero fallback/deopt `executed=1`/`xi_insns=26015`, XI single loop trace (`ir=41`/`mcode=368`), gate checksums `46686`/`23316951`, `-joff` accepted no trace; noneligible effectful/call wrappers entry-fallback before any XI instruction/effect (fixes revision-1 `05562798` replay FAIL); W3 diff `425/0` dual-mode stdout SHA `76eba05b…ce0e`, trace 153/0, IR 138/0, source/docs 139/0, pre-S2 46/0, full run.sh 66×2=132, stress 930/0, ASan 67×2=134, checkhook 32/0; lead build binary SHA `f954e87e…d283` + core/probe/aux/gate PASS; no general call-frame/whole-call deopt, #4/#5/default-promotion/performance/full-3.0 claim |
| [`v3/docs/XI_SSA_M9.md`](v3/docs/XI_SSA_M9.md) / [`v3/docs/XI_SSA_M9_PROOF.md`](v3/docs/XI_SSA_M9_PROOF.md) | XI-SSA M9 verified merged slice (merge `a2b7c0db`; W2 frozen candidate `bddb91d5` tree `e605ab9b` branch `v3/x64-m9` base `fc35335e`, W3 exact-SHA PASS branch `v3/x64-m9-verify` HEAD `d1ffb97d` tree `911e5f9e`, W3 merge candidate `82036f62`; proof SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`): bounded #4 body-local fresh `TNEW` plain fixed array (`hbits==0`, fixed in-capacity keys, straight-line numeric loop, preceding-store forwarding; no escape/TDUP/dynamic keys/hash growth/calls/branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/varargs/child/nojit/ILOOP); source boundary only `src/lj_xi_jit.c` (+169/-11) and `src/lj_xi_lower.c` (+325/-28), unchanged `LXIR_VERSION=4`/`XIB1` format 2/flags/serializer and M8 reject literals; `table_alloc_loop.lua` unchanged; W3 remote build `LuaJIT 2.1.1798374001` SHA `c767cb3a...bc79`, gate points `0/1/2/100/101/102/1000/200000 -> 0/3/9/15150/15453/15759/1501500/299580`, M2 zero fallback/deopt `executed=1`/`xi_insns=19016/3800016`, XI JIT single loop trace `nins=32/nk=12/nexit=10/nsnap=10/mcode=410`, patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`, audits 67/0, 261/0, 271/0, 249/0, 148/0, 47/0, M8/M7/M6/M5 153/138, 208/470, 1739/429, 904/163, diffs PASS both modes, M9 diff SHA `3b7f2ced...01f`, stress 1020/0, determinism 300+50 + five run.sh, full run.sh 68x2=136, doc_check 0, platform/seed PASS, checkhook 36/0 probe 8/8, ASan/UBSan 69x2=138 PASS (0 ASan/LSan, 2555 UBSan tolerated, leak off, selfhost skipped), cleanup PASS; lead accepted PASS and merged `--no-ff` into `v3-integ` at `a2b7c0db` tree `911e5f9e`, lead remote workspace `luajit3_m9_integ` core/aux/gate/cleanup PASS (logs `coord/x64/lead_logs/m9_*`); no general #2/#4-general/#5/default-promotion/C4/C5/speedup/unified-IR/full-3.0/hook-aware-XI-mcode/selfhost-ASan/strict-zero-UB/ARM64/RV64 claim |
| [`v3/docs/XI_SSA_POSTM9_FIX.md`](v3/docs/XI_SSA_POSTM9_FIX.md) / [`v3/docs/XI_SSA_POSTM9_FIX_PROOF.md`](v3/docs/XI_SSA_POSTM9_FIX_PROOF.md) | Post-M9 correctness fix（CORE-01 checkhook guard / CORE-03 NaN GT/GE / CORE-08 cleanup / BLD-02 Makefile.dep；已验证合并 `dc189f47`）：W2 candidate `75deb7cc`（tree `930f9a3a`，base `4b43a13d`），W3 exact-SHA PASS `25aad098`（tree `d5c1ba4a`），lead merge `dc189f47`；proof SHA `fade0e97...` `STATUS=PASS`；manifest `2678eeaf...` 26/26 checks 62/0；default clean build `LuaJIT 2.1.1798471361` SHA `09fc3c73...0e84e`，checkhook build SHA `1a4305a0...15588`；M0–M9/new diffs PASS default/`-joff`；checkhook gate 18/0、IR audit 35/0（两条 hookmask guard chains 在首 effect 前；ordinary/XI trace 均含）、probe 10/0 parity `4004/12005`、store no-replay `210/21`；M9 历史 audits 保留；optional ASan/repeat/stress/full run.sh 未跑；no default/speedup/C4/C5/unified/full-3.0/strict-zero-UB/hook-aware mcode claim |
| [`v3/docs/SELFHOST_SEED_M0.md`](v3/docs/SELFHOST_SEED_M0.md) / [`v3/docs/SELFHOST_SEED_M0_PROOF.md`](v3/docs/SELFHOST_SEED_M0_PROOF.md) | Selfhost standalone seed M0a（历史/归档）：自有 kernel/GC/roots、构建期 SSA→C generator、独立 ELF 边界与 H-S1–H-S8 验证 |
| [`v3/docs/SELFHOST_SEED_M0B.md`](v3/docs/SELFHOST_SEED_M0B.md) / [`v3/docs/SELFHOST_SEED_M0B_PROOF.md`](v3/docs/SELFHOST_SEED_M0B_PROOF.md) | Selfhost standalone seed M0b（默认编译内置路线）：通用数据驱动 VM 引擎、guest IR schema、调用帧/多返回/闭包/GC roots、genericity/linkage/ASan 证据与 H-T1–H-T8 验证 |
| [`v3/docs/SELFHOST_SEED_M0C.md`](v3/docs/SELFHOST_SEED_M0C.md) / [`v3/docs/SELFHOST_SEED_M0C_PROOF.md`](v3/docs/SELFHOST_SEED_M0C_PROOF.md) | Selfhost standalone seed M0c（可选外部 `VmProgram` loader）：`LJ3VM` 二进制格式、校验器/不变量、CLI `--program`、确定性/安全/ASan/GC 独立 244 checks 验证 |
| [`v3/docs/PLATFORM_BASELINE.md`](v3/docs/PLATFORM_BASELINE.md) | 平台基线政策 Stage B+C：manifest/schema 校验、旧后端删除与政策拒绝、helper/capability probes、crossbuild/CI 记账、验证记录与诚实边界 |
| [`v3/docs/ARM64_QEMU_VALIDATION.md`](v3/docs/ARM64_QEMU_VALIDATION.md) | ARM64 QEMU 运行期验证与修复记录：远程 Docker/QEMU 环境、命令与 SHA-256、58×2 全量测试、x64 回归、dual-number/dispatch/hook/XI 修复与诚实边界 |
| [`v3/docs/V3_DESIGN.md`](v3/docs/V3_DESIGN.md) | 设计约束与长期架构边界 |
| [`v3/selfhost/README.md`](v3/selfhost/README.md) | Selfhost SSA VM/编译器/TCO 原型说明 |
| [`v3/docs/selfhost-ssa-report.md`](v3/docs/selfhost-ssa-report.md) | Selfhost 设计、固定点、实测与限制报告 |
| [`v3/docs/CI_GATE.md`](v3/docs/CI_GATE.md) / [`v3/scripts/README.md`](v3/scripts/README.md) | 门禁/CI/工具链与可复现构建 |
| [`v3/docs/JIT_FALLBACK.md`](v3/docs/JIT_FALLBACK.md) | JIT telemetry 与 fallback 治理 |
| [`v3/docs/FFI_V3.md`](v3/docs/FFI_V3.md) | 64 位位段与 128 位 FFI 扩展 |
| [`v3/docs/GC_API.md`](v3/docs/GC_API.md) | GC 限额/计量/分析 API |
| [`v3/docs/PATTERN_REWRITE.md`](v3/docs/PATTERN_REWRITE.md) | 有界 memoized pattern 引擎与内存记账 |
| [`v3/docs/CTFE_PROTOTYPE.md`](v3/docs/CTFE_PROTOTYPE.md) | CTFE 沙箱与资源预算原型 |
| [`v3/serializer/README.md`](v3/serializer/README.md) / [`v3/docs/SERIALIZER_ENVELOPE.md`](v3/docs/SERIALIZER_ENVELOPE.md) | Serializer JSON/信封 v1 与 C 解码器加固 |
| [`v3/docs/GLOBAL_PLUS.md`](v3/docs/GLOBAL_PLUS.md) | 可选 Global+ 加载期绑定 |
| [`v3/docs/VM_INTROSPECTION.md`](v3/docs/VM_INTROSPECTION.md) | VM 自省/assert dump/源码行断点 |

## 诚实边界 / 长期未做

- **完整 XI-SSA 统一 C 引擎/官方 VM 替换、自托管淘汰手写 `*.dasc`**：已完成 M0
  标量切片、M1 真值/字符串/局部表/原始表读写/guard/回退切片、M2 只读 upvalue/
  严格嵌套调用/固定多返回切片（独立 13410+8442+5262 checks 验证）、Preload format 2
  工具切片（1131 checks，显式 canonical blob + provenance，非自动持久化）与 M3
  窄 JIT 消费切片（v4 metadata、`xi.jit.compile`、closed numeric-loop XI-built root
  trace、快照/deopt、侧 trace 禁用；主代理 1912-check impl harness + 独立 verifier 909-check 差分、674-check trace audit、原候选缺陷复测均 PASS）；后续已合并 M4（只读表加载）、
  M5（branch/PHI 前置）、M6（raw table-store）、M7（numeric-string coercion）、
  M8（pure-helper isolated call）与 M9（bounded #4 body-local fresh `TNEW`
  fixed-array raw-access loop；W2 候选 `bddb91d5` + W3 PASS `d1ffb97d`，
  merge `a2b7c0db`，该切片已验证并经 lead 远程集成复核）与 post-M9 correctness fix（CORE-01/03/08+BLD-02，已验证合并 `dc189f47`）；M10 general #2 call-frame/whole-call fallback-deopt pre-S2 probe 在 baseline `4b43a13d` FAIL，lead 决定 DEFER_RTE02_IMPLEMENTATION（M8/M9 冻结、不替换窄模板；未来需新 core-boundary/Option A 设计+更强 probe）；但仍未完成统一所有
  层级、完整 JIT/VM 替换、通用 #2 call-frame/whole-call fallback-deopt、通用 #4
  alloc/GC-escape、#5 string `CAT`/`LEN`、侧 trace JIT、globals/varargs/closures/
  upvalue 写/多结果 CALL/CALLM/尾调用/RETM/metamethod 执行/FFI/coroutine/输入表写；
  M9 仅固定容量/无 escape/无 TDUP/动态/hash/string key 的 body-local TNEW；
  C4/C5=0，无默认推广/性能/speedup/统一 IR/VM/完整 LuaJIT 3.0 声明；
  selfhost ASan 未覆盖，无 strict-zero-UB 声明；x64 GC64 remote Linux only，
  无 ARM64/RV64/hook-aware XI mcode；
  递归 >64 回退原字节码；M0 性能探测约 3.7x `-joff`、28x trace JIT（非性能实现）。
  selfhost 纯 Lua 原型仍依赖宿主 LuaJIT `loadfile`/io/os/arg、VM0 与 lib primitives；
  已有 **standalone seed M0a/M0b/M0c** 独立 ELF（不链接宿主 LuaJIT、自有 kernel
  GC/roots；M0b 为通用数据驱动 IR VM 引擎 + 多函数/调用帧/闭包/upvalue/多返回/
  递归 cap 256；M0c 增加可选外部 `VmProgram` 校验 loader；H-S1–H-S8、H-T1–H-T8
  与 244 checks PASS），但不是官方字节码 VM/自举固定点，构建期仍需宿主 LuaJIT
  generator/verifier/oracle，IR 子集较窄；
  嵌套 VM2 受 VM0 性能限制（stage3 约 105/178s）；builtins/GC/弱表/coroutine/io/os/
  debug/ffi/load/`string.dump` 不完整；缺完整 traceback/变量名/`error(level>=2)` 语义；
  v3 语法仅切片；codec verify smoke 绑定 host `ir0`；TCO 仅支持 `return f()` 形式；
  `dasc` 尚未淘汰。
- **跨架构运行期**：Stage B 删除 obsolete `x86/arm/ppc/mips/mips64` 的 VM/DynASM/emitter/disassembler 后端文件，并将条件编译/buildvm 裁剪为仅 x64（GC64）+ provisional arm64；默认拒绝 obsolete 目标与 legacy non-GC64 x64，`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 被忽略、不恢复任何已删除后端；Stage C 增加只读 capability 占位记录/前置探测与 fail-closed manifest schema 校验，x64-v3/ARM64 Crypto/RV64 RVA23 新后端仍未实现（manifest 均 `implemented=0`）；x64（default/no-FFI/GC64）有当前运行验证；provisional arm64 仅有历史/冻结的远程 Docker QEMU `qemu-aarch64-static` user-mode 运行验证记录（`crossbuild.sh` pass=4 skip=0 fail=0、clean build 0 warnings/errors、`test/v3/run.sh` 58×2=116 RC=0、M0–M4/preload 差分全 PASS、同树 x64 回归 116/116，详见 `ARM64_QEMU_VALIDATION.md`），该记录非当前 x64 核心能力；arm64 验证仅 QEMU user-mode、非物理硬件，arm64-crypto 新后端仍未实现，RV64 未构建/未验证（`EXPECTED-UNIMPLEMENTED`）；legacy `vm_x86` 已删除且不在支持矩阵。实验方向，非 #1092 共识。
- **JIT**：仍为官方 trace JIT 增强；治理回退仍有局部 upvalue FNEW/UCLO、
  `math.frexp`、pattern 函数、`table.sort`、coroutine、`print`、`BC_VARGT`、
  cdata/128 位复合等；无 Pattern JIT、无 mcode 断点补丁。
- **FFI**：128 位 `^`/`bit.*`/位段/完整 by-value ABI/callback/专用 JIT IR 未做。
- **Pattern/CTFE/Serializer**：pattern 未做可选 JIT；CTFE 是进程内协作沙箱，
  未接入 C 编译器/IR/JIT；serializer 信封仅 Lua 层，C wire format 未版本化/流式/schema，
  ADLER-32 非加密；JSON 严格 UTF-8 拒二进制。
- **其它**：`lua5.1_test` 存在既有 baseline `gc.lua` finalizer 失败（与官方参考同点，
  非回归）；no-FFI 仅矩阵 smoke 非全量；Makefile.dep 手工维护；跨架构 CI 运行期矩阵
  与性能阈值未做。

更完整清单见 [`v3/docs/V3_STATUS.md`](v3/docs/V3_STATUS.md) §4。
