# LuaJIT v3 想法落地状态与总报告（当前 M12-S2 已验证合并 `v3-integ` `f18b0b60`（tree `ceacce28`；历史 M12-S1 `7d31b706`/`afca580b`、历史 M11-S2 `ded145a1`/`893647c6`、历史 M11-S1 `bde798f1`/`35564f52`、历史 CP5 S1 rtguard `cbff66ee`/`70944a89` 与 CP5 #2 M10 `b64647e5`/`85deabf3`，历史 post-M9 fix `dc189f47`/`d5c1ba4a`，历史 M9 代码/合并头 `a2b7c0db`），XI-SSA M0–M12-S2 + post-M9 fix + Selfhost Seed M0a–M0c + Platform Stage A–C）

本文汇总基于官方 LuaJIT 2.1 HEAD（`b82d612`）落实 Mike Pall / #1092 LuaJIT 3.0
构想的实验分支与集成分支 `v3-integ`。所有工作均使用官方 C + DynASM + Lua
代码库与目录/风格；未使用 Rust（此前 Rust 尝试已归档、未继续）。未伪造官方
“LuaJIT 3.0”版本号；所有新增行为均为实验分支/开关/原型语义。

**历史补充（CP5 S1 rtguard follow-up，W3 PASS + tracker PASS，lead 合并）**：在历史 M10 `5d6701c3` 合并后，bounded x64 runtime-target entry-guard follow-up candidate `f2e433f64534d1d32aca66c25096043310347f22`（tree `2346012fb8ba473fc02f576aefd8159937dd13d9`，relver `1798554282`，base `5d6701c3`，commits `99812221/03540c23/291ac9a1/f2e433f6`）经 W3 独立 exact-SHA 验证 `STATUS=PASS`（proof `v3/docs/XI_SSA_M10_RTGUARD_PROOF.md` SHA-256 `cfaa4a4f8429e57948b08211926551fd346f26534e8f876c8f4ab595550a453e`，manifest `v3/verify_m10_rtguard/candidate_manifest.sha256` 652 entries SHA-256 `fe4caa80665b243cd1287d526d007e02aecf55f447c5fe061dade76271458251`；P1–P13 candidate default 97/97、`-joff` 97/97、`COMPARE_STATUS=PASS probes=7 phases=13`、`CP5_PROBE_GATE=PASS`；先前 `291ac9a1` 的 W3 `-joff` FAIL 保留于 `coord/x64/cp5_verify_rtguard.md`/日志）及 tracker 独立 exact-SHA `GATE_VERDICT=PASS`（p01–p39 38/38 双模式、p30/p33-case1/p34 token13/trace0/cf_built0/clean/parity，numeric/primitive controls accepted，`-joff` 无 runtime guard/token side effect，full `run.sh` 142 headers rc0）后，由 lead `--no-ff` 合入：candidate merge `10dc15e2`、verifier merge `cbff66ee`（tree `70944a898e189e0e632f6e2b96a8a46e6f4f3ca8`）；随后 `doc_check.sh`/docs closeout 在 top。该 follow-up 关闭历史 `5d6701c3` 的 tracker `p30`/`p33-case1`/`p34` runtime-target overwrite/re-entry blocker；`-joff` 下 runtime entry guard 不运行，仍遵守 historical no-JIT contract；S2/default/C4/C5/unified-IR/full-3.0 仍未授权/未声明。下方历史 `b64647e5`/`32a8d376` 段落与旧残余 gap 列表保留为当时快照；其中仅 runtime-target blocker 已由本 follow-up 关闭，其余 gap 仍开放。

**当前补充（M12-S2 bounded LEN/CAT whole-function LXIR v6 entry，W3 PASS + tracker PASS，lead 合并 `f18b0b60`）**：candidate `d5020fb9823fd21492bcc95c5b9535da729ea8e8`（tree `0e5e4932e94a6cd879a792225a2141a4b1b7f43b`，relver `1798603470`，base `488d3d75ad4269b62a004eb94e375c24d9a49725`）经 W3 exact-SHA 独立验证 `STATUS=PASS`（`v3/x64-m12s2-verify` final `243e98a79ab209b3f58146b0ce4121cb73d6dba8` tree `46427f54c1abf86036fad0c7b09f44719729c47f`，proof `v3/docs/XI_SSA_M12S2_PROOF.md` SHA-256 `651c559a267e296c84d18beab9272da162e3a6cadffda06d84cd5b8d2c4eb747` `STATUS=PASS`，manifest `v3/verify_m12s2/candidate_manifest.sha256` 810 entries SHA-256 `e610ac1ebd003ad313569f02cb8cef8edac8bdae3c8f77e610462678d8b32c5f`）与 tracker exact-SHA PASS（freeze `d31b336f373fa02e6627a4a954c5a852f283e290`，同 candidate tree `0e5e4932`；report SHA `62a75e6c...`，`GATE_VERDICT=PASS`/`VERIFIED_NO_CANDIDATE_BLOCKER`）后由 lead `--no-ff` 合入（candidate merge `cb2059fa`、verifier merge `f18b0b60`）；范围：distinct runtime-only `xi.m12s2.optin/stats/statsreset`（legacy `xi.m11.*`/`xi.m11s2.*`/`xi.m12s1.*` 与 `xi.stats` 不变），LXIR v6/XIB1 format 4 新 opcodes `XI_OP_LEN=33`/`XI_OP_CAT=34`，bounded raw string/no-metatable-table LEN 与 guarded strings/numbers CAT（official helpers、strict pre-effect guards types/tlen/GC-safe/string-table headroom/tmpbuf/exact max_delta/threshold、exact CFrame PC/rooting/slot sync、effect ledger/exact-PC deopt no-replay、Plan 4.4 preload clearing、C7 noncomposition），legacy v4/v5/XIB1 2/3 bytes/diagnostics unchanged；W3/tracker evidence：clean remote build `LuaJIT 2.1.1798603470` binary SHA `2d7904860a2cb0efe1c114440aa14210e375a65492a32e591dac8114a0d8414b`（0 warnings/errors/rolling）、three-lane probes `COMPARE_STATUS=PASS probes=10 P=13`、diff x30 default/`-joff` 同 stdout SHA `4153386e...`、full `run.sh` 79 scripts x2=158 0 FAIL、legacy 64 runs 0 fail、M10 x30、scoped checkhook PASS、scoped ASan-only PASS、scoped cfg PASS、cleanup PASS；combined ASan+UBSan 未构建/未运行/未声称 PASS；无 default promotion/C4/C5/unified-IR/full-3.0/performance/cross-arch/selfhost/Platform claim。
**历史补充（M12-S1 bounded allocation/raw-store whole-function LXIR entry，W3 PASS + tracker PASS，lead 合并 `7d31b706`）**：candidate `68c54a6c8b0a367a2c0edf7fdcf736c8dd2c07f6`（tree `4d1c7258052b61e1c375e886db10d641c8840aa7`，relver `1798594139`，base `fb5143b59b29b5008f24ed35a982878af2b65294`）经 W3 exact-SHA 独立验证 `STATUS=PASS`（`v3/x64-m12s1-verify` final `986bb9c3ddb48c1612e3fcb7656212a335db75fe` tree `b695a87a4df1d9fd8a35a60b4dcfba4c172ff5f1`，proof `v3/docs/XI_SSA_M12S1_PROOF.md` SHA-256 `995cc74d33b9b61e2d66e599a24fd04209a3a8c7765e97d990abb886f42572cd` `STATUS=PASS`，manifest `v3/verify_m12s1/candidate_manifest.sha256` 771 entries SHA-256 `ea02449cf8d16e7ba78ce7e0ae9f3357142054808e71b41d3a404dc0774acdf7`）与 tracker exact-SHA PASS（freeze `7c330efd`，同 tree `4d1c7258`）后由 lead `--no-ff` 合入（candidate merge `901082ed`、verifier merge `7d31b706`）；范围：distinct runtime-only `xi.m12s1.optin/stats/statsreset`（legacy `xi.m11.*`/`xi.m11s2.*` 不变），M11-S1/S2-compatible non-allocating ops + `TNEW`/`TDUP`（official `lj_tab_new`/`lj_tab_dup`）/`TSETV`/`TSETS`/`TSETB` raw store（`lj_tab_set` + `lj_gc_barriert`），entry GC-safe gate、per-TNEW/TDUP threshold exact-PC delegation before allocation、exact cframe PC/rooting、store guard ordering/barrier、effect-ledger exact-PC deopt/no-replay、Plan 4.4 preload clearing；key/value subset 排除 metatable/weak/finalizer/function/userdata/thread/cdata/calls/varargs/upvalues/globals/CAT-LEN/OOM-TABOV parity；legacy v4/v5/XIB1 2/3 不变；scoped ASan-only PASS，combined ASan+UBSan wide 在未改基线 `src/lj_parse.c:1493:12`/`src/lj_func.c:153:46` 诊断上 FAIL 未声称 PASS；W3/tracker evidence：clean remote build `LuaJIT 2.1.1798594139` binary SHA `5eaa2a74f4d0a962eafae73af31694099e6abf267d00944dc2b7e706a85e0909`（0 warnings/errors/rolling）、three-lane P01–P13 default/`-joff`/oracle `COMPARE_STATUS=PASS`（42/42 runs, criteria 0 failures）、diff 174 checks both lanes identical stdout SHA `e99a6762...`、full `run.sh` 76 scripts x2=152 0 FAIL、legacy 24/24、M10 x30 30/30 per lane、checkhook PASS、scoped ASan-only PASS，combined ASan+UBSan wide FAIL baseline not waived、cleanup PASS；无 M12-S2/default promotion/C4/C5/unified-IR/full-3.0/performance claim。

**历史补充（M11-S2 string/table/read-only-upvalue whole-function LXIR entry，W3 PASS + tracker PASS，lead 合并 `ded145a1`）**：candidate `2ac65243635370832242161da918b284b1915069`（tree `0d84510d4dab55846ae8b9719b07a3146174b14e`，relver `1798582041`，base `bba5bb9d0ba3c6e0fd9a3caf4df414ef3013afa2`）经 W3 exact-SHA 独立验证 `STATUS=PASS`（`v3/x64-m11s2-verify` final `ce4f826e283d168a866b9f1ec413941bdaeb43bd` tree `4bb397d362eecdff6b0c9c99ec60ae209fdb51b2`，proof `v3/docs/XI_SSA_M11S2_PROOF.md` SHA-256 `1f6d1e05687dcf1c0eae9bad60f0d300f7631c081f196bf4b5b86357576e4143` `STATUS=PASS`，manifest `v3/verify_m11s2/candidate_manifest.sha256` 734 entries SHA-256 `526357215fe57d1e013a3d9cfc1664b32b9b0b29546d11ed62d8f009fdec1fa6`）以及 tracker 独立 synthetic exact-tree freeze `450651f5`（同 tree `0d84510d`）`GATE_VERDICT=PASS` 后，由 lead `--no-ff` 合入（candidate merge `af10d75e` + verifier merge `ded145a1`，candidate/verifier blobs 保留）。范围：distinct runtime-only `xi.m11s2.optin/stats/statsreset`（legacy `xi.m11.*` 与 M11-S1 tests 不变），bounded string scalar constants/EQ/NE/LT/LE/GT/GE、string-key fixed-slot raw `TGETS/TSETS`（store 限 numeric/boolean/nil scalar）、dynamic string-key `TGETV/TSETV` existing raw slot guards、read-only `GETUPVAL`、M11-S1 effect/guard/resume exact-PC deopt/no-replay、Plan 4.4 same-blob preload clearing（runtime marker/provenance 不序列化）、pre-effect fail-closed；无 calls/varargs/upvalue 或 global writes/`CAT`/`LEN`/`TNEW`/`TDUP`/GC escape/barrier/metamethod/error/FFI/coroutines/hooks/table growth/new key。先前 `01ea370a`（tree `0e8a4aad`，relver `1798578608`）因 legacy `while i <= n` preq 与 S2 重算不一致被 tracker `GATE_VERDICT=NOT PASS` 并保留 BLOCKED/NOT PASS 历史；`2ac65243` 在 `src/lj_xi_lower.c` 仅接受存储 preq 精确等于 S2 或 legacy 双派生（malformed 仍拒绝）后重验 PASS。W3/tracker 证据：remote clean build `LuaJIT 2.1.1798582041` binary SHA-256 `51c4b35bf653de3255adef993f5ae601f2b5a64e1c0e9bdec54aa104f352bfdb`（0 warnings/errors/rolling）；three-lane probes `COMPARE_STATUS=PASS probes=12 P=12 S=13`、candidate default/`-joff` criteria `213/0` each lane、diff `166 checks` 双模式同 stdout SHA `aaef9b58...`、full `run.sh` 150 headers/75 scripts zero FAIL、legacy 56 runs 0 fail、M10 x30、checkhook PASS、scoped ASan-only PASS；combined ASan+UBSan wide 在未改基线 `src/lj_func.c:153:46` 诊断上 FAIL 且如实保留；cleanup first-scan+recheck PASS。无 M12-S1/default/C4/C5/unified-IR/full-3.0/performance/cross-arch/selfhost claim；下方 historical 段落保留当时快照。

**历史补充（M11-S1 single-frame whole-function LXIR entry，W3 PASS + tracker PASS，lead 合并 `bde798f1`）**：candidate `dcf692a200fa3dd1f01c529fa09c912f03152a9a`（tree `e00cf014a971d2074153f6ad27168f0dd4eac0e5`，relver `1798572682`，base `293fd699`；commits 含 `a8ceeded` checkpoint 与 `dcf692a2`）经 W3 exact-SHA 独立验证 `STATUS=PASS`（`v3/x64-m11-verify` final `a5e1d005b2a7c8977c3fd37ef5fdb128061b0958` tree `dd54063d`，proof `v3/docs/XI_SSA_M11_PROOF.md` SHA-256 `1a1f82808a98dd741f0b6ca3628dd05c6b74793ec5b761c7eaa9bec84786882b` `STATUS=PASS`，manifest `v3/verify_m11/candidate_manifest.sha256` 701 entries SHA-256 `1ed7effd3485495329fb58c71871e5a0c484e26c1a300cd1653812b8be8ca245`）以及 tracker 独立 synthetic exact-tree freeze `3bf94d95`（同 tree `e00cf014`）`GATE_VERDICT=PASS` 后，由 lead `--no-ff` 合入 candidate/verifier blobs（`bde798f1` tree `35564f525dae297ac1b893590b31677344fc1b2b`）。范围：现有 Lua frame 内 real VM entry（无 C wrapper frame）、verifier-derived effect/guard/live-slot/resume metadata、effect 前后 exact-PC deopt 不复放、numeric raw table read/write pre-effect guards、whole-function params（missing/extra）/locals/arith/branches/loops/early/multi returns、official RET path、fail-closed before effect；accepted paths 不含 calls/varargs/upvalue or global writes/string CAT-LEN/TNEW-TDUP allocation/GC escape/metamethods/errors/FFI/coroutines/hooks；legacy v4/v5 blob 不能激活 entry；runtime-only marker 不序列化且成功 preload/deserialize 清理（含 same-blob）。历史 `e016b456` 因 Plan §4.4 same-blob preload 保留 marker 被 W3 判 BLOCKED（注册 mark 回归）；`dcf692a2` 修复并在 `-joff` 重验，新增 runtime-only `XI_F_M11_VERIFIED` provenance bit（不从 blob 接受，flags 恒 0）；旧 manifest/failure logs 保留。W3 证据：remote clean build `LuaJIT 2.1.1798572682` binary SHA-256 `3a52c13da9493e9e0bada45e415cd65ebfe9ea54942a25abe761a6eb5000b216`（0 warnings/errors/rolling）；8 probes three-lane compare PASS，P1–P12 default 84/84 + `-joff` 84/84，diff 137 checks，legacy/full `run.sh` `RUN_SH_RC=0`（144 headers），repeat x30 双模式，checkhook PASS，scoped ASan-only PASS；combined wide ASan+UBSan 在未改基线 `src/lj_parse.c:1493:12`/`src/lj_func.c:153:46` 诊断上 FAIL 且如实保留（未抑制/未声称 PASS）。Tracker：12 adversarial probes default 与 genuine `-joff` 各 2553 checks/0 failures，legacy xi 52 runs/0 failures，M10 x30 双模式，full `run.sh` 144 headers 0 FAIL/SKIP，cleanup first/recheck PASS。无 S2/default/C4/C5/unified-IR/full-3.0/performance/cross-arch/selfhost claim；下方 historical 段落保留当时快照。

当前集成分支为 `v3-integ`（历史代码/合并头 `b64647e55149bba0c5c29e4371261854b45a9f43`，tree `85deabf33e878c66ac4b4ed0b6a4e01f32adc0a3`：lead 接受 W3 CP5 #2 M10 exact-SHA PASS（`v3/x64-cp5-verify` final `a4ca5cbf41877656b3ba25af793d422c2ba873fb`，proof `v3/docs/XI_SSA_M10_PROOF.md` `STATUS=PASS`）后将 `v3/x64-cp5-impl` candidate `5d6701c33ca38d6f28eff6f60314d27b717f1ed6`（tree `bf838f5471fce5c4c1fffedf026f4ab080c5800f`）与 verifier branch `--no-ff` 合入，candidate/verifier blobs 保留；base `a7dbb4cae7afc914797cf0b51b96f325f33d1493`（tree `c080ad9cb3fbd5cd381919204eec5d463eff6435`）；docs closeout 在其上；历史 post-M9 fix 合并 `dc189f47`/`25aad098`（tree `d5c1ba4a`，W2 candidate `75deb7cc` tree `930f9a3a`，W3 merge candidate `986077d0` tree `7a275029`，base `4b43a13d` tree `7a088af5`）保留；组织仓库 refs 见 `coord/lsremote_org.txt`；post-M9 correctness fix CORE-01/03/08+BLD-02 已验证合并；历史 audit2/lead docs 合并头 `7e19cc44`（tree `be2caf4d`）与历史 M9 代码/合并头 `a2b7c0dbba48ceab6b6445d8817bd5484d700b33`，tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`：lead 接受 W3 PASS 后将 `v3/x64-m9-verify` HEAD `d1ffb97d72ff9538197c6b265ab117b26a5a3bc5` `--no-ff` 合入，candidate blobs preserved，integ clean；历史集成头 `74d3e9a4` = M8 merge `17008d55` + W3 清理更正 merge `2b186c5e` + lead docs `1693ccd5` + G2d merge `9c0b8763` + G4 收敛文档清理 merge `74d3e9a4` 保留为历史基线）：已合并 Stage B（`a0032a3f`，平台基线裁剪实验方向；非 #1092 共识）、XI-SSA M4 实现/独立验证（`7b0264f5` + `9ccbe1e3`，merge `e536eae3`）、M5（`0768bdbf` + `a66eb404`）、M6（`8d9f006a` + `8c7693c0`，merge `17a87fff`）、C1/C2 证据、M7（`defa2d93` + 独立 verifier PASS `86a39224`，merge `aaff9a1c`）、M8（`b9129a08` + 独立 verifier PASS `5414d086`，merge `17008d55`）、G2d M8 timing（`58c4d6a1`，merge `9c0b8763`）、G4 docs cleanup（`219cd088`，merge `74d3e9a4`）、M9（W2 冻结候选 `bddb91d5`，W3 exact-SHA PASS `d1ffb97d`，lead merge `a2b7c0db`）、M9 后 G2e timing/artifacts（`b0252858`/`d849ce53`，merge `8a00ebcd`）、W0 M9 docs closeout（`db0df669`，merge `69b7b62c`）、audit 修复/文档（`7e19cc44`/`4b43a13d`）及 post-M9 correctness fix（W2 `75deb7cc`，W3 PASS `25aad098`，lead merge `dc189f47`）。Stage B 删除 obsolete `x86/arm/ppc/mips/mips64` 的 VM/DynASM/emitter/assembler/target/disassembler 后端与 host buildvm 分支，仅保留 x64 GC64 + provisional arm64；`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 不再恢复已删除后端；最终树 policy tests **72 checks**（Stage C 历史 70 checks、初始候选 55 checks、Stage A 历史 36 checks）。集成分支已合并全部增强分支、`v3/docs-final-sync` 文档同步、`v3/enhance-selfhost-tco`、Stage B、M4–M9 与全部 verifier 分支（合并提交见 §1）；Stage A/C 报告为历史，Stage B 验证记录见 §2.16 与 `/workspace/luajit3/coord/platform_b_impl.md`，当前 post-M9 fix 集成验证见 §0 与 §3（M9 历史快照按提交标注）。后续 ARM64 QEMU 运行期验证分支 `v3/qemu-arm64-runtime`（基于 `9990ca23`，代码/测试修复 `f6fbcfe1`）是历史/冻结的 provisional arm64 记录，见 §2.18 与 `ARM64_QEMU_VALIDATION.md`；该验证不改变 `arm64-crypto`/RV64 `implemented=0` 边界。计数口径说明：`test/v3`、`v3/tests`、selfhost 测试文件数与分类从最终树
**直接静态计数**；各功能状态来自已合并增强提交与配套报告；运行期通过/性能
数字标明为 **reported**（分支报告测量；最终集成树已由主代理完成 Docker 串行
构建/门禁/matrix/crossbuild/ASan 验证，结果见 §3 与 `coord/STATUS.md`）。

CP5 #2 M10 S1 W3 exact-SHA P1–P12 PASS 后合并（tracker 同 SHA 独立对抗门禁仍 `NOT PASS / FINDINGS_BLOCK_S1_PLAN_GATE`；W2 冻结候选 `5d6701c33ca38d6f28eff6f60314d27b717f1ed6`，tree `bf838f5471fce5c4c1fffedf026f4ab080c5800f`，relver `1798541828`，base `a7dbb4ca`；W3 exact-SHA PASS `a4ca5cbf41877656b3ba25af793d422c2ba873fb`，proof `v3/docs/XI_SSA_M10_PROOF.md` `STATUS=PASS`，manifest `v3/verify_m10/candidate_manifest.sha256` 652 entries SHA-256 `56f5c6e673557e036f30acfaad8e9514ed7c176658559fd0f46d54b0638e4a49`，P1–P12 candidate default 73/73、`-joff` 73/73、`COMPARE_STATUS=PASS probes=6 phases=12`、`CP5_PROBE_GATE=PASS`；lead merge `b64647e5`）：LXIR v5 + XIB1 format 3 `XICallSite` sidecar、opt-in `xi.jit.compile_callframe(f)` 返回原函数 identity、on-demand preload、legacy API 拒绝 v5 callframe sidecar、official-recorder bridge 支持 verified fixed-result `BC_CALL`、effect commit-once/resume、hook line/count parity、M2 pre-effect reject map、USET `XI_OP_SETUPVAL` primitive accept 与 closure/upvalue swap guard-exit；source boundary 8 core files + `test/v3/xi_ssa_m10.lua` + verifier `v3/verify_m10/*` + `XI_SSA_M10_PROOF.md`；metadata `v3/metadata/x64_contract.tsv` 新增 `op:SETUPVAL`（33 ops / 64 rows）。诚实残余 gap（历史 5d6701c3 快照；其中 runtime upvalue target mutation overwrite/re-entry（`p30`/`p33` case1/`p34`）已由后续 rtguard candidate `f2e433f6` 的 W3 PASS + tracker PASS 关闭并合并）：fixed-result CALL nresults=0 或 >1 token 16；string USETS token 13；non-primitive USETV token 13；upvalue index >=64 token 13；每 proto 第二 sidecar token 18；v5 effect-row 只记录 caller table-store class、未含 USET metadata；`J->xi_effect_epoch/proto/pc` 写入未读；UBSan 未通过（既有 `src/lib_jit.c:792:7`）；更广泛 CP3-style checkhook gate/全量 ASan gate 未跑；无 S2/default promotion/performance/C4/C5/unified IR/完整 LuaJIT 3.0 声明。

历史 Post-M9 correctness fix 已验证合并（branch `v3/x64-postm9-fix-verify` final `25aad098`，tree `d5c1ba4a`；W2 candidate `75deb7cc` tree `930f9a3a`，base `4b43a13d`，lead merge `dc189f47`）：CORE-01 共享 `lj_record_emit_checkhook_guard`（`LUAJIT_ENABLE_CHECKHOOK` 下 snapshot #0 后、PHI/body 前；默认编译掉/不变）、CORE-03 NaN GT/GE unordered via `lj_ir_numcmp`、CORE-08 仅删冗余 `lj_xi_jit.c:1125-1126`、BLD-02 手工 `Makefile.dep` 依赖；4 个 core 文件 + 新 `test/v3/xi_ssa_postm9_fix.lua` + 新 `v3/docs/XI_SSA_POSTM9_FIX.md`；verifier namespace `v3/verify_postm9_fix/*` 与独立 diff `test/v3/xi_ssa_postm9_fix_diff.lua`；M9 历史 proof/manifest/verifier 不可变。W3 proof `v3/docs/XI_SSA_POSTM9_FIX_PROOF.md` `STATUS=PASS` SHA-256 `fade0e97940feacabf46b2e8123b4c33d9783b8495736e374ec648137380cd4a`；manifest 26/26 SHA `2678eeaf8302c18eb1950c5258cd1a80120bf41a78826cba446843e2fa4ad70b` checks 62/0；gate_values SHA `bb09e900ce8d2b694cbaf7ffd65c7df1a31e7b33f103c1644f6b6c5321c54c56`；diff SHA `a4a1ed30a57a6655384ea05a70c331d9691ce148c98c86f6d6cc4537380fb9ec` checks 168 digest `d2959585` stdout SHA `3bc4e4650f7b0cb04cb00ea67179edbb3d5fabb8aa063a7e1672bee6262aa3d5`；source/docs audit SHA `417eaa32...` checks 173/0；C2 snapshot SHA `9cd505d2...` 39 OK + manifest test 5/0；remote default clean build `LuaJIT 2.1.1798471361` binary SHA `09fc3c7326db59ec648b68df7e9513809ac74a74abb916f9ad409f3e36a0e84e`（与 lead 集成 build 一致），checkhook build SHA `1a4305a0d89b17adb2e879ed7d91b64376465a70de5e523754aa1f88715588`；M0–M9/new tests/diffs default/`-joff` PASS；M9 历史 audits trace 271/0、IR 249/0、pre-S2 runtime 261/0 audit 67/0、M8/M7/M6/M5 153/138,208/470,1739/429,904/163；checkhook gate 18/0、IR audit 35/0（ordinary/XI 均两条 volatile `XLOAD/BAND+12/EQ0` guard chains rows 1-3/19-21，首 effect 前，snapshot #0 pos6 nslots8）、probe 10/0 parity `4004/12005` plain_joff=plain_jit=xi_jit、store no-replay `210/21` table_c=20 hits 84/166、hook-off resume OK；strict UBSan XI 54 ub0/all-probe 133 ub0，recover non-XI tolerated 1161/2428 `RECOVER_XI_SOURCE_UB_LOCATIONS=0`；optional ASan/repeat/determinism/stress/full run.sh 未跑。计数 **70 个脚本** / xi 24 / quick 68 / default 140 / ASan 71 文件×2=142。Lead 远程集成（已有 Docker，workspace `luajit3_x64_postm9_fix_integ`，logs `coord/x64/postm9_fix_integ_logs/001..007`）doc_check rc0、manifest 62/0、source 173/0、m9_history 38 local/36 remote、C2 39 OK+5/0、quick gate `ALL GATE CHECKS PASSED`（2 internal benchmarks skipped）、remote_probe checksums table_alloc `1501500`（default/`-joff`）/call_helper `46686`/fallback `500500`/table_store `49906`、checkhook 18/0+probe 10/0、cleanup remote/local PASS（self-match corrected；legacy `/tmp/integ_*` Dec27 untouched）。**M10**：general #2 call-frame/whole-call fallback-deopt pre-S2 probe 在 baseline `4b43a13d` FAIL（`coord/x64/m10_pre_s2_probe.md`，baseline binary `646f4ccd...`；无 general call frame、whole-call entry/mid fallback restart、error traceback extra wrapper frame、hooks parity fail、无 positive GC/root 证据）；lead `DEFER_RTE02_IMPLEMENTATION`（`coord/x64/m10_plan_logs/002_probe_decision.log`）：不启动 RTE-02 S1/S2（`lj_xi*`-only 边界）、不替换窄模板、M8/M9 冻结；未来 #2 需新 explicit core-boundary plan 或单独审查 Option A virtual-frame 设计 + 更强 probe；下一步 CP3 verifier consolidation/B1 metadata contract/C4 pre-registration（模板未填）；无 default/speedup/C4/C5/unified/full-3.0/hook-aware/strict-zero-UB 声明。

历史 M9 已由 W3 独立验证 `STATUS=PASS`，并由 lead 接受后合入 `v3-integ` 为历史 M9 集成头 `a2b7c0db`：W2 冻结候选 `bddb91d5a8564d6f7a1a071219d33ab090d0a456`（tree `e605ab9b9c1df94f765ccb109b88d6fd1d80e501`，branch `v3/x64-m9`，base `fc35335e1737dede025a9a77ef3993459f2ebd27`）；W3 分支 `v3/x64-m9-verify` final HEAD `d1ffb97d72ff9538197c6b265ab117b26a5a3bc5`（tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`），W3 merge candidate `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` 保留候选 blob。批准范围仅 #4 bounded body-local fresh `TNEW` plain fixed array（`hbits==0`、fixed in-capacity keys、straight-line numeric loop、preceding-store forwarding；no escape/TDUP/dynamic keys/hash growth/calls/branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/varargs/child/nojit/ILOOP），`table_alloc_loop.lua` 未改（SHA-256 `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`）。proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`（`STATUS=PASS`）；track `coord/x64/m9_verify_track.md` SHA `7a729a7ba3505c889b473fceb51b353fd1ce70a69a016d4a5faf6f58f6e671d1`；独立验证/结果与 lead 远程集成复核见 §0、§3、`XI_SSA_M9_PROOF.md`、`coord/x64/m9_verify_logs/` 与 `coord/x64/lead_logs/m9_*.log`。

入口索引与快速构建/兼容性说明见 [`../README.md`](../README.md)；设计边界见
[`V3_DESIGN.md`](V3_DESIGN.md)；路线审查与参考索引见
[`ROUTE_REVIEW.md`](ROUTE_REVIEW.md)；工具链见 [`CI_GATE.md`](CI_GATE.md) 与
[`../scripts/README.md`](../scripts/README.md)。

## 0. 最新状态（x64-first 阶段；当前 M13-S1 已验证合并 `v3-integ` `8f024f46`（tree `9440042d`；历史 M12-S2 `f18b0b60`/`ceacce28`、历史 M12-S1 `7d31b706`/`afca580b`、历史 M11-S2 `ded145a1`/`893647c6`、历史 M11-S1 `bde798f1`/`35564f52`、历史 CP5 S1 rtguard `cbff66ee`/`70944a89`、CP5 #2 M10 `b64647e5`/`85deabf3`、post-M9 fix `dc189f47`/`d5c1ba4a`；历史 M9 代码/合并头 `a2b7c0db`）；XI-SSA M0–M12-S2 + post-M9 fix + rtguard + G2e + lead 远程集成验证；历史 M10/M11-S1/M11-S2/M12-S1/M8/G2d/G4 合并树保留）

- **M13-S1 Option-A boundary handoff LXIR v7 entry（当前权威状态；W2 candidate `dd33297a`；W3 exact-SHA PASS `032fd7e1`；tracker PASS `cd3c265d`；lead merge `8f024f46`）**：
  - **身份/范围**：candidate `dd33297ad9f3a259b778596feccd45cc73c2f1fe`（tree `c83ca84650007e6b254b3f30279fd5065afe5eac`，relver `1798652216`，base `c21ffb26`/tree `5635ed1c`）；W3 final `032fd7e158aa2e8d7aef8a27d5d3338f04a069c7`（tree `9440042d`）；lead `--no-ff` candidate merge `faa2bb10` + verifier merge `8f024f46`；distinct runtime-only `xi.m13s1.optin/stats/statsreset`，LXIR v7/XIB1 format 5 `XI_OP_BOUNDARY=35`，exact-PC effect-safe prefix boundary handoff to official VM，bounded M13-A1 `BC_IFUNCV` hook，inherited `BC_IFUNCF` marker/entry，bounded A1/A2 active-V7 JIT fail-closed guards incl. BC_CALLT/BC_CALLMT tailcall；legacy v4/v5/v6/XIB1 2/3/4 unchanged。
  - **验证证据**：W3 proof `v3/docs/XI_SSA_M13S1_PROOF.md` `STATUS=PASS` SHA `1cc10a74...`；candidate manifest 9 entries SHA `123dc265...`；clean remote build `LuaJIT 2.1.1798652216` binary SHA `edd4cf88...bd3b4`；candidate test checks 22677 both lanes，diff 116 checks x30 same stdout，full `run.sh` 81 scripts x2=162 PASS，legacy fingerprint diff 0，scoped checkhook/ASan-only PASS；combined ASan+UBSan 未声称 PASS；无 default promotion/C4/C5/unified-IR/full-3.0/performance/cross-arch/selfhost/Platform claim。
- **历史 M12-S2 bounded LEN/CAT whole-function LXIR v6 entry（历史权威状态；W2 candidate `d5020fb9`；W3 exact-SHA PASS `243e98a7`；tracker PASS `d31b336f`；lead merge `f18b0b60`）**：
  - **身份/范围**：candidate `d5020fb9823fd21492bcc95c5b9535da729ea8e8`（tree `0e5e4932e94a6cd879a792225a2141a4b1b7f43b`，relver `1798603470`，base `488d3d75`）；W3 final `243e98a79ab209b3f58146b0ce4121cb73d6dba8`（tree `46427f54c1abf86036fad0c7b09f44719729c47f`）；tracker freeze `d31b336f` 同 candidate tree；lead `--no-ff` candidate merge `cb2059fa` + verifier merge `f18b0b60`（tree `ceacce28`）；distinct runtime-only `xi.m12s2.optin/stats/statsreset`，LXIR v6/XIB1 format 4 `XI_OP_LEN=33`/`XI_OP_CAT=34`，bounded raw string/no-metatable table LEN + guarded strings/numbers CAT（official `lj_tab_len`/`lj_meta_cat`、strict pre-effect guards、exact CFrame PC/rooting/slot sync、effect ledger/exact-PC deopt no-replay、Plan 4.4 preload clearing、C7 noncomposition），legacy v4/v5/XIB1 2/3 不变。
  - **验证证据**：W3 proof `v3/docs/XI_SSA_M12S2_PROOF.md` `STATUS=PASS` SHA `651c559a...`；manifest 810 entries SHA `e610ac1e...`；clean remote build `LuaJIT 2.1.1798603470` binary SHA `2d790486...414b`；three-lane probes PASS；diff x30 default/`-joff` 同 stdout SHA `4153386e...`；full `run.sh` 79 scripts x2=158 PASS；legacy 64 runs 0 fail；M10 x30；scoped checkhook/ASan-only/cfg PASS（combined ASan+UBSan 未声称 PASS）；cleanup PASS；无 default promotion/C4/C5/unified-IR/full-3.0/performance/cross-arch/selfhost/Platform claim。
- **历史 M12-S1 bounded allocation/raw-store whole-function LXIR entry（历史权威状态；W2 candidate `68c54a6c`；W3 exact-SHA PASS `986bb9c3`；tracker PASS；lead merge `7d31b706`）**：
  - **身份/范围**：candidate `68c54a6c8b0a367a2c0edf7fdcf736c8dd2c07f6`（tree `4d1c7258052b61e1c375e886db10d641c8840aa7`，relver `1798594139`，base `fb5143b5`）；W3 final `986bb9c3ddb48c1612e3fcb7656212a335db75fe`（tree `b695a87a4df1d9fd8a35a60b4dcfba4c172ff5f1`）；tracker freeze `7c330efd`（同 candidate tree）；lead `--no-ff` candidate merge `901082ed` + verifier merge `7d31b706`（tree `afca580b82f7401b42db826d086017bac6da418a`）。范围：runtime-only `xi.m12s1.optin/stats/statsreset`（legacy `xi.m11.*`/`xi.m11s2.*` 不变）、M11-S1/S2-compatible non-allocating ops、`TNEW`/`TDUP` official helpers、`TSETV`/`TSETS`/`TSETB` raw stores（guards + `lj_gc_barriert`）、GC-safe entry gate、per-TNEW/TDUP threshold exact-PC delegation、exact cframe PC/rooting、effect-ledger exact-PC deopt/no-replay、Plan 4.4 preload clearing；无 metatable/weak/finalizer/function/userdata/thread/cdata/calls/varargs/upvalue/global writes/CAT-LEN/OOM-TABOV-exact-parity；legacy LXIR v4/v5 + XIB1 2/3 不变；serialized flags zero；不激活 fresh blob。
  - **验证证据**：W3 proof `v3/docs/XI_SSA_M12S1_PROOF.md` `STATUS=PASS` SHA `995cc74d...`；manifest 771 entries SHA `ea02449c...`；clean remote build `LuaJIT 2.1.1798594139` binary SHA `5eaa2a74...0909`；three-lane P01–P13 PASS；diff 174 checks 双模式同 stdout SHA `e99a6762...`；full `run.sh` 76 脚本 x2=152 PASS；legacy 24/24；M10 x30；checkhook PASS；scoped ASan-only PASS（combined ASan+UBSan baseline FAIL 未声称 PASS）；cleanup PASS；无 M12-S2/default/C4/C5/unified-IR/full-3.0/performance claim。
- **历史 M11-S2 string/table/read-only-upvalue whole-function LXIR entry（历史权威状态；W2 candidate `2ac65243`；W3 exact-SHA PASS `ce4f826e`；tracker PASS；lead merge `ded145a1`）**：
  - **身份/范围**：candidate `2ac65243635370832242161da918b284b1915069`（tree `0d84510d4dab55846ae8b9719b07a3146174b14e`，relver `1798582041`，base `bba5bb9d`）；W3 final `ce4f826e283d168a866b9f1ec413941bdaeb43bd`（tree `4bb397d362eecdff6b0c9c99ec60ae209fdb51b2`）；tracker freeze `450651f5`（同 candidate tree）；lead `--no-ff` candidate merge `af10d75e` + verifier merge `ded145a1`（tree `893647c6527e742a534d91bb7b045d5f5f6c6072`）。范围：runtime-only `xi.m11s2.optin/stats/statsreset`（legacy `xi.m11.*` 不变）、string scalar constants/EQ/NE/LT/LE/GT/GE、string-key fixed-slot raw `TGETS/TSETS`、dynamic string-key `TGETV/TSETV` existing raw slot guards、read-only `GETUPVAL`、exact-PC deopt/no-replay、Plan 4.4 preload clearing；无 calls/varargs/upvalue or global writes/`CAT`/`LEN`/`TNEW`/`TDUP`/GC escape/barrier/metamethod/error/FFI/coroutines/hooks/table growth/new key；legacy v4/v5 + XIB1 2/3 unchanged。先前 `01ea370a` BLOCKED/NOT PASS 历史保留；`2ac65243` 精确 S2/legacy paramreq 双派生校验修复 malformed fail-closed。
  - **验证证据**：W3 proof `v3/docs/XI_SSA_M11S2_PROOF.md` `STATUS=PASS` SHA-256 `1f6d1e05687dcf1c0eae9bad60f0d300f7631c081f196bf4b5b86357576e4143`；manifest 734 entries SHA-256 `526357215fe57d1e013a3d9cfc1664b32b9b0b29546d11ed62d8f009fdec1fa6`；clean remote build `LuaJIT 2.1.1798582041` binary SHA-256 `51c4b35bf653de3255adef993f5ae601f2b5a64e1c0e9bdec54aa104f352bfdb`（0 warnings/errors/rolling）；three-lane probes `COMPARE_STATUS=PASS probes=12 P=12 S=13`，candidate default/`-joff` criteria `213/0` each lane；diff 166 checks both lanes identical stdout SHA `aaef9b58...`；full `run.sh` 150 headers/75 scripts zero FAIL；legacy 56 runs 0 fail；M10 x30；checkhook PASS；scoped ASan-only PASS；combined ASan+UBSan wide 在未改基线 `src/lj_func.c:153:46` 诊断上 FAIL 未声称 PASS；cleanup first-scan+recheck PASS。
- **历史 Post-M9 correctness fix（历史快照；W2 candidate `75deb7cc`；W3 exact-SHA PASS `25aad098`；lead merge `dc189f47`）**：
  - **身份/边界**：W2 candidate `75deb7cc8eb7eac5dc1368228e997169b2dffa4b`（tree `930f9a3a35340f996d211f051eff7772ad354a10`，branch `v3/x64-postm9-fix`，base `4b43a13d`）；W3 final `25aad09805dc5504fb8ae23daba8ceaa8a473f8e`（tree `d5c1ba4a577fc8dbcedbccf73a8dcdf7b505c1ee`），W3 merge candidate `986077d03d8a1d9c2470f99cd0694c9bdb992ced`（tree `7a275029`）；lead 将 `v3/x64-postm9-fix-verify` `--no-ff` 合入 `v3-integ` 得 `dc189f47d7340bf5aa8f89f91df15afed0b82e92`（tree `d5c1ba4a`），保留 W2 六 blob 逐字节一致；docs closeout 在其上；组织仓库 refs 见 `coord/lsremote_org.txt`。范围：CORE-01 共享 `lj_record_emit_checkhook_guard`（`LUAJIT_ENABLE_CHECKHOOK` 下 snapshot #0 后、PHI/body 前；默认构建编译掉/不变）、CORE-03 `xi_cmp_known` NaN GT/GE unordered via `lj_ir_numcmp`、CORE-08 仅删 `lj_xi_jit.c:1125-1126` 冗余条件、BLD-02 手工补 `Makefile.dep` 直接依赖 `lj_strscan.h`/`lj_state.h`/`lj_tab.h`；4 个 core 文件 + 新 `test/v3/xi_ssa_postm9_fix.lua` + 新 `v3/docs/XI_SSA_POSTM9_FIX.md`；verifier namespace `v3/verify_postm9_fix/*` 与 verifier diff；M9 历史 proof/manifest/verifier 不可变。
  - **W3 独立验证**：proof `XI_SSA_POSTM9_FIX_PROOF.md` `STATUS=PASS` SHA `fade0e97940feacabf46b2e8123b4c33d9783b8495736e374ec648137380cd4a`；manifest 26/26 SHA `2678eeaf8302c18eb1950c5258cd1a80120bf41a78826cba446843e2fa4ad70b` checks 62/0；gate_values SHA `bb09e900ce8d2b694cbaf7ffd65c7df1a31e7b33f103c1644f6b6c5321c54c56`；diff SHA `a4a1ed30a57a6655384ea05a70c331d9691ce148c98c86f6d6cc4537380fb9ec` checks 168 digest `d2959585` stdout SHA `3bc4e4650f7b0cb04cb00ea67179edbb3d5fabb8aa063a7e1672bee6262aa3d5`；source/docs audit SHA `417eaa32...` checks 173/0；C2 snapshot SHA `9cd505d2...` 39 OK + manifest test 5/0；remote default clean build `LuaJIT 2.1.1798471361` binary SHA `09fc3c7326db59ec648b68df7e9513809ac74a74abb916f9ad409f3e36a0e84e`（0 warnings/errors/rolling；与 lead 集成 build 一致），checkhook build SHA `1a4305a0d89b17adb2e879ed7d91b64376465a70de5e523754aa1f88715588`；M0–M9/new tests/diffs default/`-joff` PASS；M9 历史审计 trace 271/0、IR 249/0、pre-S2 runtime 261/0 audit 67/0、M8/M7/M6/M5 153/138,208/470,1739/429,904/163；checkhook gate 18/0、IR audit 35/0（ordinary nins35/nk15/nexit5 + XI nins38/nk16/nexit10 均两条 volatile hookmask guard chains `XLOAD/BAND+12/EQ0` rows 1-3/19-21，guard 在首 effect 前，snapshot #0 pos6 nslots8）；hook probe 10/0 exact line/count parity `4004/12005`（plain_joff=plain_jit=xi_jit）、store no-replay `210/21` table_c=20 hits 84/166、hook-off resume OK；strict UBSan XI scope runs 54 ub0、all-probe runs 133 ub0、recover non-XI tolerated 1161/2428 `RECOVER_XI_SOURCE_UB_LOCATIONS=0`；deferred optional ASan/repeat/determinism/stress/full `run.sh` 未运行。
  - **Lead 远程集成**（已有 `owbuild-builder:bookworm` 镜像，无本地编译；workspace `luajit3_x64_postm9_fix_integ`，logs `coord/x64/postm9_fix_integ_logs/001..007`）：build 匹配 binary/version/source hashes；doc_check rc0、manifest 62/0、source 173/0、m9_history 38 local/36 remote、C2 39 OK+5/0；lead quick gate（selfhost+docs）`ALL GATE CHECKS PASSED`（NOTE 2 internal benchmarks skipped）；remote_probe rc0 checksums table_alloc `1501500`（default/`-joff`）、call_helper `46686`、fallback `500500`、table_store `49906`；checkhook rc0 runs18/0 probe10/0；cleanup `REMOTE_CLEANUP_PROOF=PASS`/`LOCAL_CLEANUP_PROOF=PASS`（self-match corrected note；legacy `/tmp/integ_*` Dec27 untouched）。W3 report `coord/x64/postm9_fix_verify.md`、logs `coord/x64/postm9_fix_verify_logs/`；W2 report `coord/x64/postm9_fix_impl.md`。
  - **M10 规划与 probe 决定**：plan/verify/governance/bench/postm9_fix_plan 文档在 `coord/x64/`；general #2 call-frame/whole-call fallback-deopt pre-S2 probe 在 baseline `4b43a13d` **FAIL**（`coord/x64/m10_pre_s2_probe.md`，baseline binary `646f4ccdabc46da1dbb7b8fc6a86e0c8e974fa3c5df8d7381282ba0d8b814877`；无 general call frame、whole-call entry/mid fallback restart、error traceback extra wrapper frame、hooks parity fail、无 positive frame/GC/root 证据）；lead **`DEFER_RTE02_IMPLEMENTATION`**（`coord/x64/m10_plan_logs/002_probe_decision.log`）：不实现 RTE-02 S1/S2（`lj_xi*`-only 边界）、不替换窄模板、M8/M9 冻结；未来 #2 需新 plan-only 明确核心边界或单独审查 Option A virtual-frame 设计 + 更强 probe；下一步 CP3 verifier consolidation / B1 metadata contract / C4 pre-registration（governance plan 与未填模板在 `coord/x64/`；C4/C5=0）；无 default/speedup/C4/C5/unified/full-3.0/hook-aware/strict-zero-UB 声明。
  - **计数**：当前 M12-S2 merged tree 79 scripts / xi 33 / quick 77（77×2=154）/ default 158（79×2）/ ASan 80 文件×2=160（M12-S2 merge `f18b0b60`；W2 candidate `d5020fb9` + W3 `243e98a7` + tracker PASS）；历史 M12-S1 77 scripts / xi 31 / quick 75（75×2=150）/ default 154（77×2）/ ASan 78 文件×2=156（merge `7d31b706`）；历史 M11-S2 75 scripts / xi 29 / quick 73（73×2=146）/ default 150（75×2）/ ASan 76 文件×2=152（merge `ded145a1`）；历史 M11-S1 73 scripts / xi 27 / quick 71（71×2=142）/ default 146（73×2）/ ASan 74 文件×2=148（merge `bde798f1`）；历史 M10/rtguard 71/25/69/142/72×2=144；历史 post-M9 fix 70/24/68/136/140/71×2=142；历史 M9 `a2b7c0db` 68/22/66/136/69×2=138 保留历史。

- **历史 M9 verified merged slice（W2 冻结候选 `bddb91d5...`；W3 exact-SHA PASS `d1ffb97d`；历史 merge `a2b7c0db`）**：
  - **来源/边界**：W2 冻结候选 `bddb91d5a8564d6f7a1a071219d33ab090d0a456`（tree `e605ab9b9c1df94f765ccb109b88d6fd1d80e501`，branch `v3/x64-m9`，base `fc35335e1737dede025a9a77ef3993459f2ebd27`）；W3 分支 `v3/x64-m9-verify` final HEAD `d1ffb97d72ff9538197c6b265ab117b26a5a3bc5`（tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`），W3 merge candidate `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` 保留候选 blob；proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962` `STATUS=PASS`；track `coord/x64/m9_verify_track.md` SHA `7a729a7ba3505c889b473fceb51b353fd1ce70a69a016d4a5faf6f58f6e671d1`；冻结 manifest `v3/verify_m9/frozen_candidate.sha256` SHA `8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0` entries 23/23；`v3/verify_m9/gate_values.txt` SHA `59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51`；`v3/verify_m9/pre_s2_probe_evidence.txt` SHA `070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33`；`test/v3/xi_ssa_m9_diff.lua` SHA `2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208`。批准范围仅 #4 bounded body-local fresh `TNEW` plain fixed array（`hbits==0`、fixed in-capacity keys、straight-line numeric loop、preceding-store forwarding；no escape/TDUP/dynamic keys/hash growth/calls/branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/varargs/child/nojit/ILOOP）；`table_alloc_loop.lua` 未改（SHA-256 `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`）。source boundary `fc35335e..a2b7c0db` 仅 `src/lj_xi_jit.c`（+169/-11）与 `src/lj_xi_lower.c`（+325/-28）；`src/lj_xi.c`/header/serializer/recorder/trace/optimizer/assembler/GC/VM/parser/core/Makefile 未改；`LXIR_VERSION=4`/`XIB1` format 2/flags/serializer 与 exact M8 reject literals 不变。
  - **W3 exact-SHA 独立验证结果**：remote clean build `LuaJIT 2.1.1798374001` binary SHA `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`（0 warnings/errors/rolling，9 core hashes matched）；M9 gate points `0/1/2/100/101/102/1000/200000 -> 0/3/9/15150/15453/15759/1501500/299580`；M2 both modes zero fallback/mid/deopt `executed=1` `xi_insns=19016/3800016`；XI JIT single loop-linked root trace `compile_attempts=1 rejections=0 trace_built=1 trace_aborts=0`；`nins=32 nk=12 nexit=10 nsnap=10 mcode_bytes=410`；patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`；no snapshot at PC5/side trace/abort/blacklist/penalty；official TNEW/FLOAD/AREF/ASTORE/PHI rows；audits pre-S2 evidence 67/0、runtime probe 261/0、trace 271/0、IR metadata/preload/mutation 249/0、source/docs 148/0、manifest 47/0；M8/M7/M6/M5 audits 153/138、208/470、1739/429、904/163；diffs PASS default+`-joff` same stdout SHA：`xi_ssa_diff 13410`、M1 8442、M2 5262、preload 1131、M3 926、M4 2045、M5 1928、M6 1359、M7 1439（lifted `ACCEPT table_alloc_loop M9_BODY_LOCAL_TNEW_RAW_LOOP`）、M8 425、independent M9 diff PASS（default stdout SHA `3b7f2cedb9ba57a63ce73807231613c3d8865d29a0635bc46694a21fa7ddd01f`，identical `-joff`）；M8 rev1 `410/1,1,1,1,1` 与 rev2 helper calls 5 exact；stress 1020 runs/0 failures；repeat/determinism 300+50 impl runs + five full `run.sh` passes（headers=136 faillines=0）failures=0；combined counts 68 scripts / xi 22 / quick 66 / default 136 / ASan 69 files x2=138；full `run.sh` 68x2=136 PASS；doc_check 0；platform PASS；seed PASS；checkhook binary SHA `f90e85341ad6474397569217681e462c0c08bd7d3f1cf06a9af4960a57ab8557` runs=36 failures=0 probe 8/8；ASan/UBSan 69x2=138 PASS（0 ASan/LSan，2555 recoverable UBSan lines tolerated，`ASAN_DETECT_LEAKS=0`，selfhost skipped `V3_ASAN_SKIP_SELFHOST=1`）；cleanup proof `coord/x64/m9_verify_logs/35_remote_cleanup_proof.log` `REMOTE_CLEANUP_PROOF=PASS`；verifier-only non-weakening reconciliations recorded in proof，intermediate verifier-side failures `07/14/15/21` preserved。
  - **Lead acceptance/integration**：lead 接受 W3 PASS，将 `v3/x64-m9-verify` `--no-ff` 合入 `v3-integ`，创建 integration code/merge head `a2b7c0dbba48ceab6b6445d8817bd5484d700b33`（tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`，candidate blobs preserved，integ clean）。Lead 独立 remote 验证（workspace `luajit3_m9_integ`）：clean build 同 binary `LuaJIT 2.1.1798374001` SHA `c767cb3a...bc79`（0 warnings/errors/rolling，9 core hashes match）；core `PASS xi_m9_verify_core failures=0`（M0–M9 diffs PASS identical cross-mode stdout；M9 diff SHA `3b7f2ced...`；audits trace 271/0、IR 249/0、source/docs 148/0、pre-S2 runtime 261/0、pre-S2 audit 67/0；M8/M7/M6/M5 audits PASS）；aux full `test/v3/run.sh` 68 scripts x2=136 PASS（`RUNSH_RC=0`）、doc_check 0（`DOC_CHECK_RC=0`）、platform PASS、seed PASS；gate with selfhost+docs `ALL GATE CHECKS PASSED`；cleanup `coord/x64/lead_logs/m9_cleanup.log` `REMOTE_CLEANUP_PROOF=PASS` + `LOCAL_CLEANUP_PROOF=PASS`（`RUNNING_CONTAINERS=0`、`BAD_MOUNT_COUNT=0`、`NO_RUNNING_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`NO_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`REMOTE_MATCH_PROC_COUNT=0`、`PROC_MOUNTINFO_LUAJIT3_COUNT=0`、`REMOTE_TMP_COUNT=0`、`REMOTE_WS_TMP_COUNT=0`、`LOCAL_MATCH_PROC_COUNT=0`）；earlier self-match diagnostic logs `m9_cleanup_selfmatch_diag.log`/`m9_cleanup_selfmatch_diag2.log` preserved historically and corrected by self-safe shell-loop/python scan；unrelated exited containers untouched。日志 `coord/x64/lead_logs/m9_{sync,build,core,aux,gate,cleanup}.log` 与 `m9_integ_merge_review.log`。
  - **计数与历史/非声明**：历史 M9 集成树 68 scripts / xi 22 / quick 66 / default 136 / ASan 69 files x2=138（当前 post-M9 fix 70/24/68/136/140/71×2=142 见顶部 §0）；历史 M8 合并树 66/20/64/132/67×2=134 保留；W2 候选单独历史 67/21/65/134/68×2=136。M9 不声称通用 #2 call-frame/whole-call fallback-deopt、#5 `CAT`/`LEN`、escaping/GC-barrier/general allocation/TDUP/dynamic/hash/string keys、default promotion、C4/C5、speedup/performance、unified IR/VM、完整 LuaJIT 3.0、ARM64/RV64、hook-aware XI mcode、selfhost ASan、strict-zero-UB；剩余 blocker 为 #2 通用 call-frame/whole-call fallback-deopt、#4 通用 alloc/GC-escape（M9 仅 bounded body-local TNEW fixed-array slice 已验证合并）、#5 string `CAT`/`LEN`；W2/W3 logs/proofs 保留历史失败/reconciliation 记录。
- **G2e post-M9 W1 benchmark/timing follow-up（DONE；W1 self-run evidence，lead 审阅合并；W3 verification 不适用于 bench/docs-only follow-up）**：W1 branch `v3/x64-bench-m9` artifacts commit `b0252858`、docs commit `d849ce53`（base code head `a2b7c0db`，merge `8a00ebcd`），未改 workload/driver/schema/source/tests；clean candidate build `LuaJIT 2.1.1798374001` SHA-256 `c767cb3a...bc79`、official ref `LuaJIT 2.1.1795877850` SHA `36aa6b39...1998`；QUICK+ref `108 ok=64 skip=44 fail=0 RESULT=PASS`，timing `REPEAT=3+ref 324 ok=192 skip=132 fail=0 RESULT=PASS`（所有 OK `verify=ok`）；相对 G2d 增量恰为 accepted `table_alloc_loop` 的 `cur.xi_jit.jit/.joff`（quick +2/-2、timing +6/-6）；`table_alloc_loop` checksums `1501500`/`299580`，M2 双模式 zero fallback/mid/deopt `executed=1`、`xi_insns=19016`/`3800016`，XI JIT 单 loop-linked root trace `attempts=1/rejections=0/trace_built=1/aborts=0/links_loop=1/trace_count=1/ir=32/nk=12/mcode=410/nexit=10/nsnap=10`、patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`、无 snapshot PC5/side trace/abort/blacklist/penalty、`-joff` accepted no trace；M8 `call_helper_loop` `46686`/`23316951`、M7 `fallback_coercion` `500500`/`249125`、M6 `table_store_loop` `49906`/`9999864` 与 numeric/table_read/branch_phi 回归精确；#5 `string_ops_loop` `4893`/`688895` 与 `mixed_workload` `10072`/`5252381`（实际 metadata/oracle checksum；workload 未改）保持 honest reject；host load precheck `0.01/0.26/0.32`、timing before `0.50/0.37/0.35` → after `0.43/0.37/0.35`（低负载共享主机指示性，no speedup/C4/default-promotion/full-3.0/unified-IR claim）；artifacts `v3/bench/results/x64_m9_*`，raw logs `coord/x64/bench_logs/m9_*`，report `coord/x64/bench.md` `STATUS=BENCH_READY`；cleanup `coord/x64/bench_logs/m9_cleanup.log` mount/process 扫描（`NO_CONTAINERS_REMOVED`/`NO_RUNNING_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`/`NO_ALL_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`/`NO_MATCHING_PROCESSES`/`REMOTE_TMP_FILES=0`/`CLEANUP_DONE`）。
- **M8 verified merged slice（`v3/x64-m8` `b9129a0827ade4ea739e86346712b29415dda8bf`，tree `199e57c13aed952736165257273e165326fdb275`，基于已验证 M7 合并树 `c4134e23`；W3 PASS `5414d086`，cleanup correction `394d733d`/merge `2b186c5e`，merge `17008d55`；历史 revision-1 `05562798` 的 W3 `STATUS=FAIL` history/logs 保留）**：
  - 范围仅 bounded #2 `call_helper_loop` helper-call slice：批准计划 Option A 的 P0 pure-helper predicate/helper sidecar compile-preload lifecycle/M2 strict execution + S1/S2 guarded JIT helper inline。外层必须 effect-free；helper 为无 upvalue、固定参数、straight-line numeric body Lua closure；运行时在 exact `GETUPVAL` source PC snapshot 后以 frame `SLOAD` + guarded `UREFC`/`ULOAD`/`EQ` 校验动态 helper 闭包，再以官方 IR arithmetic/folding（含 MOD floor-div、UNM NEG/ksimd）内联；不修改 `LXIR_VERSION=4`/XIB1 format 2/flags/serializer/default JIT/recorder-asm/核心文件。
  - M2 对合格 shape 不再 whole-call fallback（`call_helper_loop` `compiled=1 rejected=0 fallbacks=0 midfallbacks=0 deopts=0 executed=1`，`xi_insns=26015`），XI JIT 单 loop-linked root trace/单 backedge patch（`compile_attempts=1`/`rejections=0`/`trace_built=1`/`trace_aborts=0`/`links_loop=1`/`trace_count=1`/`ir=41`/`mcode=368`）、`-joff` 接受无 trace；gate checksums `0/94/182/46686/23316951`；无 replay/duplicate effects，call+store/alloc/string 与 `mixed_workload`/`table_alloc_loop`/`string_ops_loop` 诚实拒绝；无通用 call-frame/whole-call deopt、#4/#5/默认推广/性能声明。
  - W3 exact-SHA 独立验证 PASS：reproducer `410 1,1,1,1,1` 双向一致、`XI_STATS 1 0 0 0 0`；entry-safety probe 109/0；pre-S2 probe audit 46/0；M8 diff `425/0` 双模式同 stdout SHA `76eba05b7c5f53ec177ff201ff4d874b736204304093a9e03b30980c88f1ce0e`；lifted M3–M7 diffs `926/2045/1928/1359/1443`；trace 153/0、IR metadata 138/0、source/docs 139/0；M0–M8/preload tests 双模式 PASS；full `run.sh` 66×2=132 PASS；stress 930/0；determinism 350 runs + 5 `run.sh` PASS；checkhook 32/0；ASan/UBSan 67×2=134 PASS（0 ASan/LSan，2739 行 recover-mode UBSan 容忍，strict zero-UB 未声称）；doc_check 0、policy 72/0、seed PASS、gate ALL PASS。proof 见 `v3/docs/XI_SSA_M8_PROOF.md`（含 cleanup correction：W3 原始名称过滤漏掉的随机命名孤儿容器由 lead 清除，`coord/x64/lead_logs/m8_cleanup.log`，mount/process 复查无残留）。
  - Revision-1 `05562798` W3 独立验证发现 noneligible M2 effect-before-fallback replay 缺陷（`STATUS=FAIL`，oracle `1,1,1,1,1` vs XI `2,1,1,1,1`），lead 拒绝该候选并保留全部 FAIL 证据；revision 2 在 `src/lj_xi.c` 添加 entry-only pre-effect safety scan，非eligible effectful/call/参数表 store wrapper 在任何 XI 指令前 entry fallback（`fallbacks=1`，`midfallbacks/deopts/executed/xi_insns=0`），并新增非幂等 effect/metatable/alloc/alias/pre-existing 负例；W2 logs/report 见 `coord/x64/m8_impl_logs/`（`091`–`103` 为 revision 2）、`coord/x64/m8_impl.md`；W3 track/proof 见 `coord/x64/m8_verify_track.md`、`XI_SSA_M8_PROOF.md`。
  - Lead 最终集成复核（merge `17008d55` + cleanup merge `2b186c5e`；logs `coord/x64/lead_logs/m8_{sync,build,core,probe_aux,gate,cleanup}.log`）：clean sync/build 同 binary `LuaJIT 2.1.1798373001` sha `f954e87ef9f2e51847fc742d47aa3f8396deafd2b232ac8cb81065d17d70d283`（0 warnings/errors/rolling）；core `PASS xi_m8_verify_core failures=0`（M8 diff 425/0 同 SHA、trace 153/0、IR 138/0、source/docs 139/0、pre-S2 46/0、M7–M5 历史审计回归）；probe/entry-safety/aux full `run.sh` `RUNSH_RC=0`、doc_check 0、platform 72/0、seed PASS；gate selfhost+docs `ALL GATE CHECKS PASSED`；cleanup 记录并修复 W3 孤儿容器（name filter 漏检）后 mount/process 复查无残留。
- **G2d post-M8 W1 benchmark/timing follow-up（DONE，lead 审阅合并；W3 不适用于 bench/docs-only follow-up）**：W1 branch `v3/x64-bench-m8` commit `58c4d6a1`（base `1693ccd5`，merge `9c0b8763`）；clean candidate build `LuaJIT 2.1.1798373001` sha `f954e87e...d283`、official ref `LuaJIT 2.1.1795877850` sha `36aa6b39...1998`；QUICK+ref `108 ok=62 skip=46 fail=0 RESULT=PASS`，timing `REPEAT=3+ref 324 ok=186 skip=138 fail=0 RESULT=PASS`（所有 OK `verify=ok`）；host load precheck `0.04/0.19/0.75`、timing before `0.45/0.29/0.73` → after `0.46/0.31/0.73`（低负载共享主机指示性，no speedup/C4 claim）；`call_helper_loop` checksums `46686`/`23316951`，M2 双模式 zero fallback/mid/deopt `executed=1`、`xi_insns=26015`/`13000015`，XI JIT `attempts=1/rejections=0/trace_built=1/aborts=0/blacklisted=0/penalties=0/links_loop=1/trace_count=1/ir=41/mcode=368`、`-joff` accepted no trace；M6 `table_store_loop` `49906`/`9999864`、M7 `fallback_coercion` `500500`/`249125`、numeric/table_read/branch_phi 精确回归；#4 `table_alloc_loop`、#5 `string_ops_loop`/`mixed_workload` 保持 honest reject（M8 活拒消息）；artifacts `integ/v3/bench/results/x64_m8_*`，logs `coord/x64/bench_logs/m8_*`，report `coord/x64/bench.md`；cleanup logs `NO_CONTAINERS_REMOVED`/`NO_RUNNING_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`/`NO_ALL_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`/`NO_MATCHING_PROCESSES`/`REMOTE_TMP_FILES=0`/`DOCKER_MATCHING=NONE`/`PS_MATCHING=NONE`/`CLEANUP_DONE`；lead 对 bench/docs-only follow-up 审阅合并，无新源码/测试改动，无默认推广/性能/full 3.0 声明；docs 指针见 `X64_BENCH_BASELINE.md` M8/G2d 节。
- **G4 收敛文档清理（DONE，W0 docs-only commit `219cd088`，merge `74d3e9a4`）**：更新共享 README/V3_STATUS/CI_GATE/V3_DESIGN/ROUTE_REVIEW/X64_CONVERGENCE_SPEC，分开 prior audit estimates（来源 `coord/x64/GOALS.md`/G4 ledger，非新测量）、给历史/冻结段加标签与当前指针、保留 66/20/64/132/67×2=134 计数与 `当前树 **66×2=132/132**` 正则；coord 旧尾部/交接文档加 historical-superseded banners；`doc_check.sh` 0 failures、`source_docs_audit` 139/0、worktree clean；`X64_BENCH_BASELINE.md` top pointer 由 lead 在 G2d 合并后补齐（docs-only，无代码/默认/JIT 改动）。
- **M6 effect-safe raw table-store loop JIT（历史里程碑记录；当前权威状态见顶部 §0 post-M9 fix，M9 为历史；冻结候选 `8d9f006a4365eedaa07d0b7314f9560e1e7aafd1`，独立 verifier PASS `8c7693c02f2cb90fb7185f8a9f3604b462ceea38`，合并 `17a87fff`）**：
  - 验收 gate：`table_store_loop` n=0/1/2/100/1000/200000 校验和 `0/7/21/5050/49906/9999864`；default `cur.xi_jit.jit` accepted（`compile_attempts=1`/`compile_rejections=0`/`trace_built=1`/`trace_aborts=0`、loop-linked root trace、`BC_LOOP(85)→BC_JLOOP(87)` patch、dump 稳定）；`-joff` accepted 且无 trace/no patch；`mixed_workload` 仍在 lowerer 被 `CAT`/`LEN` 拒绝；`header_short_circuit_store` clean M6 reject，无静默错误编译。
  - 实现范围：M5 single natural acyclic-interior loop + body-only `TSETV`/`TSETS`/`TSETB` stores 到 outside-loop TNEW/TDUP/PARAM raw table bases；官方 `lj_record_idx` 产生 `IR_ASTORE`/`IR_HSTORE`/`IR_NEWREF`/`IR_TBAR`；guard-before-effect、精确 source-PC snapshot（store 前 guard 退出恢复 store PC；store 后退出恢复下一 PC 且已完成的写保留一次；禁止 whole-call restart/replay）；growth/GC barrier/OOM/metamethod/nil/error 语义沿用官方路径；`XI_F_M6_PARAM_STORE` transient flag 仅使 M2 runtime 对 param-store shape 在任何 effect 前安全回退原始字节码，未序列化；`LXIR_VERSION=4`/XIB1 format 2/`XILoop.flags`/serializer/`lj_xi.c`/`lj_record.c`/`lj_trace.c` 未改；`LUAJIT_ENABLE_TABLE_BUMP` 显式不支持 M6 stores。
  - 独立验证（W3，exact frozen candidate；manifest 18/18 OK SHA-256 `074055cc...ff0`）：clean build `LuaJIT 2.1.1798371001` sha `874eec82fd0ec8b3311115c69e13c0a27cc28e27e3d10fe946b4612fddcbbd71`（0 warnings/errors/rolling）；M6 diff default/`-joff` `1359/0` 双模式同 stdout SHA `12df8a6798d0455209593d48f3711b1569c6f565c55d9d32f4ed55c53ce22901`；trace audit 1739/0、IR metadata 429/0、source/docs 127/0；M0/M1/M2/preload/M3/M4/M5 diffs 全 0 failures 且 default/`-joff` 同 SHA（M3 926、M4 2045、M5 1928 checks；M5 historical audits 904/0、163/0）；full `run.sh` 124 invocation headers（62×2）PASS；determinism impl 350 runs（M6 candidate 300 default + 50 joff）+ 5 full `run.sh` 0 failures；stress 840/0；ASan/UBSan 63×2=126 PASS，0 ASan/LSan，2575 行既有 recover-mode UBSan 容忍（strict zero-UB 未声称）；doc_check 0、policy 72/0、seed PASS；remote x64 only，无 arm64/rv64/性能/full-3.0 声明。
  - Lead 最终集成复核（merge `17a87fff`；日志 `/workspace/luajit3/coord/x64/lead_logs/m6_*.log`）：clean sync/build 同 binary sha `874eec82...bd71` 0 warnings/errors；gate selfhost+docs `ALL GATE CHECKS PASSED`；core `xi_m6_verify_core failures=0`（上述所有 diff/audits）；probe `TRACE 1 STATS 1 0 1 0` + `CHECKSUM 49906 9999864`；`x64_perf.sh QUICK=1` `runs=108 ok=42 skip=66 fail=0`（`table_store_loop cur.xi_jit.jit` accepted trace、`-joff` no trace、checksum exact）；aux full run.sh `RUNSH_RC=0`、doc_check 0、policy 72/0、seed 0；repeat M6/M5/trace/IR 全部 0 failures 同 SHA；cleanup `NO_M6_INTEG_CONTAINERS`。
  - 诚实定位：M6 实际降低了 C1 #1 isolated blocker（`table_store_loop` 从 M5 reject 到 M6 accepted trace），但仍是 opt-in closed x64 slice；#2 helper call/whole-call fallback/deopt、#3 coercion fallback、#4 per-iteration alloc、#5 string CAT/LEN 仍未解决；未达 C4 默认推广阈值；不是统一 IR/VM/完整 LuaJIT 3.0；`v3/docs/XI_SSA_M6_PROOF.md`/`coord/x64/m6_verify_track.md`/`coord/x64/m6_impl.md` 保存完整证据。
- **M7 bounded #3 numeric-string arithmetic coercion loop JIT（历史里程碑记录；当前权威状态见顶部 §0 post-M9 fix，M9 为历史；冻结候选 `defa2d9364094cf50c0a7b5aeb469e6a6fc5b7bc`，独立 verifier PASS `86a39224bc5a6983e7cc91c1f171527fc5ed1506`，合并 `aaff9a1c`）**：
  - 范围仅 bounded #3 numeric-string arithmetic coercion：M6 closed loop 内 raw table load (`TGETV`/`TGETS`/`TGETB`) 的运行时 numeric-string 消费于已有 binary `ADD`/`SUB`/`MUL`/`DIV`/`MOD`；M2 使用 official `lj_strscan_num`/`lj_vm_foldarith`，JIT 在 exact arithmetic source PC snapshot 之后发 official guarded `IR_STRTO`/`IRT_NUM`；nonnumeric/unsupported 保留 M2 fallback 或 clean pre-effect abort，string stores/returns/PHIs/keys/comparisons/`CAT`/`LEN`/calls/allocs 不扩围；`LXIR_VERSION=4`/XIB1 format 2/`lj_xi.h`/serializer/`lj_record.c`/`lj_trace.c`/optimizer/asm/strscan/meta 未改；仅 `src/lj_xi.c`、`src/lj_xi_lower.c`、`src/lj_xi_jit.c` 三个正式源文件改动。
  - 独立验证（W3，exact frozen candidate；manifest 19/19 OK SHA-256 `49449718...04693`）：clean build `LuaJIT 2.1.1798372001` sha `d12030dcc904eeea09eb94a100d56248a6cbca4727c4187613618d436a070587`（0 warnings/errors/rolling）；M7 diff default/`-joff` 双模式 `1447/0` 同 stdout SHA `4fdaa7ef33bc89dd42166149f1c540de74e934b84a955591c8fa71dfecbaa664`；trace audit 208/0、IR metadata 470/0、source/docs 152/0；M0–M6/preload diffs 全 PASS 同模式 SHA（M6 lifted 1359/0、M5 lifted 1928/0、M4 lifted 2045/0、M3 lifted 926/0）；full `run.sh` 64×2=128 PASS；W3 determinism 350 impl runs + 5 full run.sh、stress 830/0、checkhook 28 runs PASS、ASan/UBSan 65×2=130 PASS（0 ASan/LSan，2665 行 recover-mode UBSan 容忍，strict zero-UB 未声称）；doc_check 0、policy 72/0、seed PASS、gate selfhost+docs ALL PASS、cleanup `NO_MATCHING_CONTAINERS`/`NO_MATCHING_PROCESSES`。
  - 验收 gate：`fallback_coercion` n=0/1/100/1000/500000 checksums `0/1/5050/500500/249125`；M2 default 与 `-joff` `compiled=1 rejected=0 fallbacks=0 midfallbacks=0 deopts=0 executed=1`、n=1000 `xi_insns>14`、`jit_trace_aborts/jit_blacklisted/jit_penalties=0` genuinely measured；XI JIT default `attempts=1 rejections=0 trace_built=1 trace_aborts=0 blacklisted=0 penalties=0`、单 loop-linked root trace/单 `BC_LOOP→BC_JLOOP` patch、无 side trace、official guarded `IR_STRTO` 位于精确 arithmetic source-PC snapshot 之前（`FALLBACK_AUDIT arith_pc=7 load_pc=6 strto=2`）；`-joff` accepted compile `trace_built=0/trace_aborts=0` 无 trace；store-then-string-load guard exit 单次精确原始 arithmetic error、store prefix 保留一次、无 replay/duplicate；`table_store_loop` M6 回归 `49906`/`9999864` 精确且 trace/store/snapshot 审计保留；`mixed_workload`/`call_helper_loop`/`table_alloc_loop`/`string_ops_loop` 仍 honest reject。
  - Lead 集成复核（merge `aaff9a1c`；logs `/workspace/luajit3/coord/x64/lead_logs/m7_*.log`）：clean sync/build 同 binary sha `d12030dc...70587` 0 warnings/errors；probe RC=0（`FALLBACK STATS 1 0 1 0`、`FALLBACK CHECKSUM 500500 249125`、`IR 13 STRTO`→`IR 14 ADD`、`FALLBACK TRACE 1 NINS 29`、patch 单次）；core `PASS xi_m7_verify_core failures=0`（M7 diff 1447/0 双模式同 SHA、trace 208/0、IR 470/0、source/docs 152/0、M6/M5 历史 audit 回归）；aux full `run.sh` 64×2=128 `RUNSH_RC=0`、doc_check 0、policy 72/0、seed 0；gate selfhost+docs `ALL GATE CHECKS PASSED`；cleanup `NO_M7_INTEG_CONTAINERS`/`NO_MATCHING_PROCESSES`。
  - 实现 messages 更新为 M7 语义；M0–M2/preload 历史差分保持 0 failures；`xi_ssa_m7.lua`/`xi_ssa_m7_diff.lua` 覆盖 gate/coercion/parser/guard-exit/no-replay/GC/weak/hooks/preload/negative metadata/fuzz/regression，default/`-joff` PASS；W2/W3 logs/report/proof 见 `coord/x64/m7_impl_logs/`、`coord/x64/m7_impl.md`、`coord/x64/m7_verify_logs/`、`coord/x64/m7_verify_track.md` 与 `XI_SSA_M7_PROOF.md`。
  - G2c M7 后时序证据（W1 branch `v3/x64-bench-m7` commit `66e07259`，merge `dc9a4966`；lead 审阅合并，bench/docs-only 无新源码改动）：clean build 同 binary `LuaJIT 2.1.1798372001` sha `d12030dc…70587`；QUICK+ref `runs=108 ok=60 skip=48 fail=0 RESULT=PASS`，timing `REPEAT=3+ref runs=324 ok=180 skip=144 fail=0 RESULT=PASS`，所有 OK `verify=ok`；host load `0.64/0.42/0.52`→`0.53/0.41/0.51`（低负载共享主机指示性，不作 speedup/C4 声明）；`fallback_coercion` checksums `500500/249125`，M2 default/`-joff` zero fallback/deopt/executed=1/xi_insns `10015`/`5000015`、default-JIT counters 0，XI JIT `attempts=1/rejections=0/trace_built=1/trace_aborts=0/links_loop=1/trace_count=1/ir=29/mcode=401`，`-joff` accepted no trace；指示性 min/median `cur.xi_jit.jit` `0.004724/0.005276s`（M6 `0.008585/0.008622s`），`cur.jit` `0.004723/0.005040s`，`ref.jit` `0.004996/0.005020s`，`cur.xi_interp.jit` `0.018302/0.019017s`（M7 全循环在 sidecar 执行、零 fallback 导致 slower，非 regress/overclaim）；M6 `table_store_loop` 回归 `49906/9999864`、trace `attempts=1/rejections=0/trace_built=1/trace_aborts=0/ir=37/mcode=313`、指示性 `0.001097/0.001295s`；artifacts `integ/v3/bench/results/x64_m7_*`，logs `coord/x64/bench_logs/m7_*`，report `coord/x64/bench.md`；lead 本地校验 `doc_check` 0、source/docs 152/0、manifest 19/19、worktree clean、remote cleanup `DOCKER_MATCHING=NONE`/`PS_MATCHING=NONE`；W1 自报证据已由 lead 审阅合并，无默认推广/性能/完整 #1092 声明。
  - 诚实定位：M7 实际降低 C1 #3 isolated coercion blocker（`fallback_coercion`），但仍为 opt-in closed x64 slice；#2 helper call/whole-call fallback/deopt、#4 allocations、#5 string CAT/LEN 仍未解决；未达 C4 默认推广阈值；不是统一 IR/VM/完整 LuaJIT 3.0；无性能/speedup/ARM64/RV64 声明。
- **当前集成合并头/历史代码头**：`v3-integ` = `dc189f47d7340bf5aa8f89f91df15afed0b82e92`（tree `d5c1ba4a577fc8dbcedbccf73a8dcdf7b505c1ee`；lead 将 `v3/x64-postm9-fix-verify` final `25aad098`（tree `d5c1ba4a`）`--no-ff` 合入，保留 W2 candidate `75deb7cc`（tree `930f9a3a`）六 blob 逐字节一致，W3 merge candidate `986077d0`（tree `7a275029`），base `4b43a13d`（tree `7a088af5`）；docs closeout 在其上；组织仓库 refs 见 `coord/lsremote_org.txt`），历史 audit2/lead docs 合并头 `7e19cc44`（tree `be2caf4d`），历史 M9 代码/合并头 = `a2b7c0dbba48ceab6b6445d8817bd5484d700b33`（tree `911e5f9e`；lead 接受 W3 M9 PASS `d1ffb97d` 后将 `v3/x64-m9-verify` `--no-ff` 合入，W2 候选 `bddb91d5`，W3 merge candidate `82036f62`；candidate blobs preserved，integ clean）；post-M9 follow-ups：W0 M9 docs merge `69b7b62c`（`db0df669`）、W1 G2e bench/docs merge `8a00ebcd`（`b0252858`/`d849ce53`，W1 self-run evidence reviewed/merged by lead，W3 verification N/A for bench/docs-only follow-up，indicative only/no speedup/C4/default/full-3.0 claim）、lead 最终 docs closeout `e34641fa`。历史集成头 `74d3e9a4` = M8 merge `17008d55` + W3 cleanup correction merge `2b186c5e` + lead docs `1693ccd5` + G2d merge `9c0b8763` + G4 docs cleanup merge `74d3e9a4`（candidate `b9129a08` + verifier `5414d086`，G2d W1 `58c4d6a1`）保留为历史基线。保持 x64-only；M5/M6/M7/M8 历史记录保留在下方；当前计数 68 scripts/xi 22/quick 66/default 136/ASan 69×2=138，历史 M8 合并树 66/20/64/132/67×2=134。
- **Audit2 四路只读审查 + 首批修复（2026-12-28；P0–P3 共 40 findings：P0=2 战略缺口/P1=14/P2=14/P3=10）**：CORE（8）、VERIFY（10）、BUILD/DOCS（8）、ROUTE（14）报告见 `coord/x64/audit2_{core,verify,build,route}.md`，综合排序/交接见 `coord/x64/audit2_summary.md`。已合并三组修复：`v3/x64-fix-verify`（C2 `remote_build.sh` manifest fail-closed + 当前树 snapshot manifest/负向测试、C2 scope 文档诚实化、M9 `remote_probe.sh` rc/输出聚合 fail-closed、`pre_s2_probe_audit.sh` 硬绑定 binary `c767cb3a...bc79`/version `2.1.1798374001`、M9 `remote_verify_core.sh` 与 M7/M8 checkhook gate 缺失即 FAIL、checkhook probe `plain_*/xi_m2` hits>0；`9a2f266e`/`a226b4a1`）、`v3/x64-fix-tests`（gate 对 `v3/tests/jit_*.lua` 仅允许 `jit_syntax_record.lua`/`jit_telemetry.lua` rc-only，其余 default/`-joff` stdout 比较；`jit_hotpaths.lua` 全 workload 固定期望/oracle 断言；perf/LJ2 清 `LUA_PATH`/`LUA_INIT`；`808f616a`）、`v3/x64-fix-hygiene`（`v3/seed/.gitignore` + `seed_check.sh` 默认输出 `$WORK`、补齐 10 个 `REQUIRED_DOCS`、`.relver` 模板/workspace-aware doc_check、GOALS/仓库指针同步与 gate 文档；`915cf622`/`70d45deb`），合并为 `59434793`/`14836182`/`7e19cc44`。Core 动态复核：CORE-01 在 `LUAJIT_ENABLE_CHECKHOOK` 构建动态确认 XI trace 缺 `XLOAD/BAND/EQ` hookmask guard（普通 trace 有；hook hits M5/M7/M9 XI 3/7 vs 普通 23/106、63/126、83/246），需下一 post-M9 candidate cycle 修复，本轮不动冻结 M9 源文件；CORE-02 间接表 base 变体全部被 verifier `table store base is not a local table` 拒绝，重放怀疑当前树 NOT-REPRODUCED（报告见 `coord/x64/audit2_core_repro.md`）。Lead 使用已有 Docker 镜像 `owbuild-builder:bookworm` 远程（无本地编译）workspace `luajit3_x64_fix_integ` 验证：clean build 同 M9 binary `LuaJIT 2.1.1798374001` SHA `c767cb3a...bc79`（0 warnings/errors/rolling、9 core hashes match）；lead quick gate（selfhost+docs）`ALL GATE CHECKS PASSED`；`remote_verify_core` rc=0；M9 `remote_probe` rc=0；checkhook 36 runs/0 failures + probe 8/8；远程非 git numeric `.relver` 下 `doc_check` rc=0；cleanup mount/process scan `REMOTE_CLEANUP_PROOF=PASS`/`LOCAL_CLEANUP_PROOF=PASS`（日志 `coord/x64/audit2_logs/integ/001..008_*.log`）。未修项/边界（audit2 当时快照；post-M9 fix 后续已修 CORE-01/CORE-03/CORE-08/BLD-02）：CORE-04/05/06/07、BLD-03 redaction、BLD-05、BLD-06、VER-07/09（冻结测试/proof 不改）、RTE-01/02/03/04/05/08/09/10/11/13/14 均明确排期或冻结（RTE-02 M10 probe FAIL 后暂缓实现）；C4/C5=0、x64-only 冻结、无默认推广/性能/full-3.0/unified-IR 声明。
- **M5 最终独立验证（PASS；历史前置切片里程碑，当前权威状态见顶部 §0 post-M9 fix，M9 为历史）**：clean x64 remote build 0 warnings/errors `LuaJIT 2.1.1798370001`，
  binary SHA-256 `190e809e790a9c04bcc4999c04970239e6759145eafb65ee8cb50a170933524d`；
  frozen candidate manifest 11 blobs 与 9 source blobs 全部匹配；M5 diff 双模式
  `1924 checks / 0 failures` 且 stdout 逐字节一致 SHA-256
  `6ae2787ede0b8bac2606092f8100e330ce6cd44325ad50d1ac15377ffaa88eae`；trace audit
  904/0、IR metadata 163/0、source/docs 75/0、M3 diff 918/0、M4 diff 2042/0；
  候选自有测试 default 400/400 + `-joff` 100/100 fresh PASS + 5/5 full `run.sh`
  120/120；fresh-process stress 1400/0；ASan/UBSan 61×2=122 PASS（0 ASan/LSan，
  2220 行既有 recover-mode UBSan 诊断容忍，strict zero-UB 未声称）；`doc_check` 0；
  `gate.sh`（selfhost+docs）`ALL GATE CHECKS PASSED`；lead 独立重跑 gate/core PASS。
  早期候选 `07f20bc9` 的 FAIL 与修复历史、`09d0dbee` 的 `-joff` 1894-checks gate
  不匹配历史均保留在 `XI_SSA_M5_PROOF.md` 与 `coord/x64/m5_verify_track.md`。
- **M5 诚实范围**：M5 是 closed single-loop acyclic interior CFG 的 scalar branch/PHI
  前置验证切片（v4/format 2 不变；无 stores/allocations/calls/upvalues/globals/string
  concat/table PHI/nested loops/side traces）；**不是**统一 IR JIT 完成、不是完整 #1092
  或新 VM/`dasc` 淘汰，也没有证明实测 fallback/deopt/abort 降低。
- **G1 C1 证据已完成（历史证据基线快照，`v3-integ` `d8a7880a`）**：W1b bench 扩展
  `82174ad3`（merge `d8a7880a`；raw artifacts `v3/bench/results/x64_c1_*`，
  日志 `/workspace/luajit3/coord/x64/bench_logs/c1_*`，报告
  `/workspace/luajit3/coord/x64/bench.md`；`X64_BENCH_BASELINE.md` 记录完整表）
  新增 `branch_phi_loop`、`table_store_loop`、`table_alloc_loop`、
  `call_helper_loop`、`string_ops_loop`，共 9 workload。远端 x64 QUICK
  `108 runs ok=58 skip=50 fail=0 PASS`；timing `REPEAT=3`
  `324 runs ok=174 skip=150 fail=0 PASS`（共享机残余 load 0.6–0.7，仅低负载
  指示性、不是专用硬件声明）。M5 branch/PHI coverage 已实测（
  `branch_phi_loop` M5 accepted、JIT `trace_built=1`、`trace_aborts=0`、checksum
  一致），但**不降低既有 blocker**。Blocker 排名：#1 table stores/effect-safe
  writes（`table_store_loop`/`mixed_workload` M5 reject），#2 helper call +
  whole-call fallback/deopt（`call_helper_loop` M2 fallbacks/midfallbacks/deopts=1、
  executed=0；M5 reject），#3 coercion fallback+trace aborts（`fallback_coercion`），
  #4 per-iteration alloc（`table_alloc_loop`），#5 string CAT/LEN lowerer reject
  （`string_ops_loop`）。**该排名/C1 结果保留为历史快照**；其后 M6 已降低 #1 isolated store、M7 已降低 #3 coercion、M8 仅降低 #2 isolated effect-free pure-helper shape、M9 仅降低 #4 isolated bounded body-local fresh `TNEW` fixed-array shape（W2 `bddb91d5` + W3 PASS `d1ffb97d`，lead merge `a2b7c0db` 并经 lead remote integration validation PASS），剩余 #2 通用 call-frame/whole-call fallback-deopt、#4 通用 alloc/GC-escape、#5 string CAT/LEN 仍未解（见顶部 M9 与 `coord/x64/g4_convergence_ledger.md` §8）。
- **路线审计与 x64-first 目标（历史审计估算，非新测量）**：`ROUTE_REVIEW.md` 是历史路线审计快照（基线 `9990ca23`、M0–M4 范围），给出方向/缺口定性判断与参考索引，但不含百分比；三项需分开的 **prior audit estimates** 来自 `coord/x64/GOALS.md` 与 `coord/x64/g4_convergence_ledger.md`：方向对齐 **约 75–85%**、直接核心工作占比 **约 10–18%**、#1092 核心完成度 **约 5–10%**（非本轮测量，不能合并为单一百分比，也不能声称“90% 没走偏”）。冻结 ARM64/RV64/selfhost seed/Platform Stage B/C 扩展；C1 9-workload 证据、C2 验证与 M5–M9 opt-in 切片已归档（见顶部 M9/M8、§3 与 `X64_BENCH_BASELINE.md`）；按 `X64_CONVERGENCE_SPEC.md` C0–C5 门禁推进，C4/C5 仍为 0，未达到 C4 阈值不得默认推广；M9（W2 候选 `bddb91d5` + W3 PASS `d1ffb97d`）已合入 `v3-integ` `a2b7c0db` 并经 lead 远程集成验证 PASS，仅降低 #4 bounded body-local TNEW fixed-array slice，剩余 blocker 为 #2 通用 call-frame/whole-call fallback-deopt、#4 通用 alloc/GC-escape、#5 string `CAT`/`LEN`。G2d W1 M8 final benchmark 已完成并合并（`58c4d6a1`，merge `9c0b8763`；W1 self-run evidence，lead 审阅，W3 不适用于 bench/docs-only follow-up），证据见顶部 G2d 条目/§3/`X64_BENCH_BASELINE.md`。

## 1. 分支与提交

| 分支 | 最终提交 | 内容 |
|---|---|---|
| `v3-base` | `b82d612` | 官方 LuaJIT 2.1 HEAD 基线 |
| `v3/selfhost` | `893e524` | 纯 Lua SSA 编译器/IR verifier/解释器/builtins/stage0–3 bootstrap |
| `v3/jit` | `f1dfd0f` | JIT fallback telemetry + 扩展录制覆盖减少 NYI 回退 |
| `v3/instr` | `b023890` | VM 自省 C/Lua API、assert dump、源码行断点 |
| `v3/ffi` | `36e5894` | 64 位位段 + partial 128 位整数 |
| `v3/gc` | `3525cdc` | 分配器限额/C API、辅助内存计量与 pacing、meminfo/memprofile、加固 |
| `v3/syntax` | `d2a028c` | `//`/`//=`/`__idiv`、位运算元方法、复合赋值第三参 `true`、命名 vararg `...name` |
| `v3/global` | `e97b2b7` | 可选 Global+ 加载期绑定、顶层 require 提升、linter |
| `v3/pattern` | `97ebdba` | 有界 memoized Lua pattern 引擎重写（防 ReDoS/缓存/低分配） |
| `v3/fix-sh-core` | `342823f` | selfhost 赋值求值序、vararg 上下文、步长 0、比较元方法、IR verifier、错误行号/帧上限 |
| `v3/fix-sh-lib` | `9bd738c` | selfhost table/format/pattern 库语义、guest 错误格式、无 host 路径泄漏 |
| `v3/fix-ffi-pattern` | `338f976` | 128 位转换/对齐/ABI 防护、packed 位段 JIT 安全、pattern 预算/溢出修复 |
| `v3/fix-jit` | `abd6cb0` | JIT stats 每状态隔离、`//`/复合运算录制、dump flags/flag overlap 修复 |
| `v3/fix-gc-global-instr` | `a432830` | GC 限额/紧急 GC/mcode、Global+ 路径边界与 rollback、assertdump 每 VM 隔离 |
| `v3/fix-core-arch` | `47d8820` | 非 x64 新 opcode 实现、GC tag 偏移、PROTO flags/dump 校验、Global+ no-FFI |
| `v3/feature-serializer` | `ecad677` | 确定性纯 Lua JSON 原型 + `lj_serialize.c` 畸形计数加固 |
| `v3/feature-ctfe` | `b8b04da` | 沙箱化 CTFE 原型（纯 Lua，限制/超时/内存/序列化） |
| `v3/feature-tooling` | `3887b00` | 可移植 gate、ci/crossbuild/asan 脚本、GitHub workflow 模板与文档 |
| `v3/enhance-selfhost-syntax` | `b1bdc5d` (merge `1622532`) | selfhost v3 语法切片（`//`/位运算/复合赋值/命名 vararg/短 lambda） |
| `v3/enhance-ffi128-ops` | `8717338` (merge `d3e4b8e`) | FFI 128 位位运算/移位/除模/floor div + 语义测试 |
| `v3/fix-critical2` | `148567c`, `a87d5c9` (merge `75276e2`) | 非 x64 位运算元方法返回值修复；dump loader 加固 + `dump_compat` 矩阵 |
| `v3/enhance-selfbuild-fixedpoint` | `22f85d6` (merge `3e1503c`) | 确定性行号 IR dump、版本化 IR codec v1、全模块固定点、stage3 C2/VM2 |
| `v3/enhance-tooling-repro` | `cccecc1` (merge `81f42a1`) | 构建/依赖/版本/ARM 断言/无 FFI 修复；gate/asan/crossbuild/matrix/doc_check |
| `v3/enhance-jit-frontier` | `1b732ae` (merge `b8408fc`) | `..=`/`table.remove`/非十进制 `tonumber` 录制 + fallback budget 门禁 |
| `v3/enhance-selfhost-phi` | `0f6f848` (merge `00e32a3`) | PHI 剪枝/转发、VM PHI plan 缓存、frame 常量共享 |
| `v3/enhance-pattern-ctfe-accounting` | `0891dc4` (merge `0b85961`) | pattern 堆缓冲 GC 记账；CTFE 确定性内存/大小预算 + 测试 |
| `v3/enhance-gc-matrix` | `533593e` (merge `d8afea0`) | finalizer/vmevent 捕获 OOM 后恢复 GC flags；GC matrix 测试 |
| `v3/enhance-serializer-envelope` | `207a6cc` (merge `97bd03b`) | serializer envelope v1、C decoder 加固、确定性 fuzz 矩阵与文档 |
| `v3/docs-final-sync` | `9c27068` (merge `b79704e`) | 文档同步：新增 `v3/README.md`、修正过期声明/计数，`doc_check.sh` 0 failures |
| `v3/enhance-selfhost-tco` | `110cf84` (merge `0ff2f0a`) | selfhost `TAILCALL` 帧复用 TCO、全局 `host_depth`/`max_reentry=256` 重入预算与错误恢复、内部 chunk 路径过滤修正、`19_stack_tco.lua` |
| `v3/core-xi-ssa` | `97537b0`,`daf508f`,`07c30e8`,`eaf2d59`,`87ed571` (merge `2e097d4`,`9af9291`) | **核心 XI-SSA M0**：bytecode→CFG-SSA／PHI/verifier、无字节码 C 解释器、`require("jit.xi").compile`、标量数值/布尔子集、独立 12207 检查差分 harness、UBSan null-memset 修复 |
| `v3/core-xi-m1` / `v3/core-xi-m1-verify` | `4f74207`,`6a78100`,`5c306e6`,`3d6b80a`,`cbb6bf5` (merge `89d0bba`,`54b0b74`) | **核心 XI-SSA M1**：真实 `TValue`、字符串常量（proto KGc 索引）、局部表 `TNEW/TDUP`、原始表读写、入口/运行时 guard、安全 mid-run 回退、写屏障/GC；独立 M1 8273 checks + 扩展 M0 13285 checks，H11–H18 全 PASS |
| `v3/core-seed-m0` / `v3/core-seed-m0-verify` | `1d3434c`..`143c940`,`211187c` (merge `c9ec638`,`a59ea36`) | **核心 Selfhost Seed M0a**：独立 ELF（仅 libc，不链接宿主 LuaJIT）、构建期 guest SSA→C generator、自有 kernel/GC/roots/字符串/表；独立 144 checks H-S1–H-S8 全 PASS |
| `v3/core-xi-m2` / `v3/core-xi-m2-verify` | `08edfd8`,`13e36a9`,`4a0ddb6`,`de974c5`,`1384aa1`,`a7b93ef` (merge `079e6ce`,`06c3c99`) | **核心 XI-SSA M2**：只读 upvalue 活值读取、严格 XI-to-XI 嵌套调用（固定参数、0/1 结果；安全 abort 回退原调用者）、固定多返回 RET0/RET1/RETN、verifier/selftest；独立 M2 5262 checks、改编 M0/M1 13410/8442 checks，H19–H27 全 PASS |
| `v3/core-seed-m0b` / `v3/core-seed-m0b-verify` | `2793a38`,`4da1ff7`,`bbec7b9`,`f308a26` (merge `1e2ce34`,`ab73b35`) | **核心 Selfhost Seed M0b**：通用数据驱动独立 C VM 引擎 + 确定性 guest IR 数据；多函数/调用帧/PHI/0/1/2+ 返回/闭包/可变 upvalue/递归 cap 256/表字符串/GC roots；9 custom guests 共用同一 normalized 引擎代码；独立 366 checks H-T1–H-T8 全 PASS |
| `v3/core-seed-m0c` | `dc8374f`,`e941b0d` + 文档提交 | **核心 Selfhost Seed M0c**：可选外部 `VmProgram` 序列化 loader（`--program`/`--load-program`）；确定性 `LJ3VM` 小端格式（magic/format+program version/CRC-32/固定 13 section 表/规范紧凑布局/限制）；`vm_loader.{h,c}` 在创建 kernel/执行前完整校验 header/边界/规范 slice/值 id/常量/字符串/闭包/PHI/term 等不变量并拥有 libc 元数据；`ssa2c.lua` 可发 `.vmprog`/`.lj3vm`，`SEED_PROG`/Makefile `PROG`；默认 M0b 内置路线不变（生成 C SHA-256 相同）；独立验证 244 checks PASS |
| `v3/platform-baseline-policy` | Stage A policy branch (historical) | **平台基线政策 Stage A**：manifest/helper、默认拒绝 obsolete 目标与 legacy non-GC64 x64、crossbuild/CI 裁到 x64/arm64、obsolete/rv64 诚实计数；36 checks PASS（历史）；未删后端/未实现新 baseline 后端（旧后端已在后续 Stage B 删除） |
| `v3/platform-baseline-probe-fix` | Stage C branch (merged historical after Stage B) | **平台基线政策 Stage C**：11 字段 manifest schema fail-closed 校验、manifest 派生 capabilities、x64-v3/ARM64 Crypto/RV64 RVA23 只读前置 probe 与 `implemented=0` non-claim、RV64 显式 unimplemented 负测；Stage C 历史 **70 checks PASS**（Stage C 初始候选 55 checks；Stage A 历史 36 checks；Stage B 后当前 72 checks） |
| `v3/platform-baseline-remove-verify-integ` | Stage B integrated-tree re-verification branch (based on `06c69c17`, merged `4a492684`) | 最终集成树独立复验 **PASS 167/0**（commit `9424ecf2`，`PLATFORM_B_PROOF.md` §8）：clean build 0 warnings/errors `LuaJIT 2.1.1798360141` sha `5495a9675e73dc22198210f6e52cb9810c55e0bca981a0316e0ce0dfb28b038d`、`run.sh` 58×2=116 RC=0、`test_platform_policy.sh` 72/0、matrix 60/3/0、crossbuild 4/1/0、gate ALL PASS、source integrity PASS、doc_check 0；保留历史候选 `a0032a3f` 164/0 记录；ASan 未由 verifier 复跑（lead `ce48013e` 59×2 PASS 作为 context） |
| `v3/platform-baseline-remove` | Stage B branch (merged into `v3-integ` `e337d4ba`; based on `dab1c711`) | **平台基线政策 Stage B**：删除 obsolete x86/arm/ppc/mips/mips64 VM/DynASM/emitter/assembler/target/disassembler 后端与 host buildvm 分支、删除 `xedkbuild.bat`/`psvitabuild.bat`，裁剪核心条件编译到 x64+arm64；保留共享 x64/x86 文件与 ARM64 文件；`src/Makefile`/`lj_arch.h` 拒绝 obsolete/legacy non-GC64 x64，`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 被忽略；crossbuild/policy tests/docs 更新；**72 checks PASS**（Stage B 实测）；未实现新 baseline 后端；Stage B 当时仅 x64 运行验证/arm64 静态生成，后续 provisional arm64 的 QEMU 运行期验证见 §2.18，RV64 仍未验证，非 #1092 共识 |
| `v3/core-xi-preload` | `xi.dump`/`xi.preload` canonical blob + prototype fingerprint + strict verify | **XI-SSA Preload 工具切片**：`XIB1` LE blob、CRC-32、64-bit 原型指纹、严格解码/`lj_xi_verify`、规范表内容指纹与 lowering provenance；不改 M2 stats/`string.dump`；`test/v3/xi_ssa_preload.lua`/独立 harness 双模式 PASS；不是 M3 shared JIT |
| `v3/core-xi-m3` | 基于 `b7f064a`，已合并 + 集成修复（`a3e7942`,`7beb287`,`6ca03cb`）+ 独立验证合并（`f1878865`） | **XI-SSA M3 窄 JIT 切片**：`LXIR_VERSION=4`/`XIB1` format 2 def→slot 与 natural-loop 元数据、独立 verifier/selftest 负例、`xi.jit.compile`/`xi.jit.stats`、`lj_xi_jit.c` 在标准 trace 状态机内生成 closed numeric-loop XI-built root trace（快照/deopt、侧 trace 禁用、`-joff` 保留）；集成修复 JIT-patched bytecode 归一化、CFG 越界检查、v4 metadata provenance；原候选 `ea27d32` 独立 FAIL（forged preload constant / JIT-patched dump），集成树 `a616018` 独立 PASS（909-check 差分 + 674-check trace audit，`XI_SSA_M3_PROOF.md`）；不是完整 LuaJIT 3.0/新 VM/性能声明；初始独立验证为 x64 远程验证，后续 ARM64 QEMU 下 M3 diff 918 checks 双模式 PASS（§2.18） |
| `v3/core-xi-m4` | 基于集成头 `dab1c711`（实现 `7b0264f5` + 独立 verifier `9ccbe1e3` + 集成树复验 verifier `e706203e` 已合并，merge `e536eae3`/`9f3bdb1e`） | **XI-SSA M4 只读表加载 JIT 切片**：同一已验证 `LXIR_VERSION=4`/`XIB1` format 2 sidecar，扩展 `xi_compute_eligibility`/selftest 与 `lj_xi_jit.c`，在 closed numeric-loop root trace 中支持 outside-loop TAB base（无 metatable）的 `TGETS`/`TGETB`/numeric-key `TGETV`；typed `IRT_TAB`/`IRT_NUM` SLOAD、metatable-null `FLOAD` guard、raw `RecordIndex`/`lj_record_idx` (`idxchain=0`)、table PC snapshots、numeric result normalization/clean abort；不改 M2 runtime/serializer/recorder/trace 核心；新增 `test/v3/xi_ssa_m4.lua` 与实现自有 `test/v3/xi_ssa_m4_diff.lua`（独立 verifier 分支 `9ccbe1e3` 替换/接管为 2046-check harness、更新 M3 diff 918 checks 并补 `v3/verify_m4`/`XI_SSA_M4_PROOF.md`；候选独立验证 PASS（M4 2046 checks + trace audit 1343 + source/docs 69；M3 updated 918；集成树 `ce48013e` 独立复验 PASS commit `e706203e`）；M4 集成树当时真实计数 `test/v3` 58×2=116（xi 12；quick 56×2=112）、ASan 59 文件×2=118（历史快照） |
| `v3/x64-m9` (W2 frozen candidate) | `bddb91d5a8564d6f7a1a071219d33ab090d0a456`（tree `e605ab9b9c1df94f765ccb109b88d6fd1d80e501`；base `fc35335e1737dede025a9a77ef3993459f2ebd27`） | W2 冻结候选：仅 #4 bounded body-local fresh `TNEW` plain fixed array（`hbits==0`、fixed in-capacity keys、straight-line numeric loop、preceding-store forwarding；no escape/TDUP/dynamic keys/hash growth/calls/branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/varargs/child/nojit/ILOOP）；source boundary 仅 `src/lj_xi_jit.c`（+169/-11）与 `src/lj_xi_lower.c`（+325/-28）；`src/lj_xi.c`/header/serializer/recorder/trace/optimizer/assembler/GC/VM/parser/core/Makefile 未改；`LXIR_VERSION=4`/`XIB1` format 2/flags/serializer 与 exact M8 reject literals 不变；`table_alloc_loop.lua` 未改 SHA-256 `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`；pre-S2 evidence SHA `070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33`；manifest `v3/verify_m9/frozen_candidate.sha256` SHA `8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0` entries 23/23；`gate_values.txt` SHA `59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51` |
| `v3/x64-m9-verify` (W3 exact-SHA PASS) | `d1ffb97d72ff9538197c6b265ab117b26a5a3bc5`（tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`；W3 merge candidate `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` 保留候选 blob） | W3 独立验证 `STATUS=PASS`：proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`；track `coord/x64/m9_verify_track.md` SHA `7a729a7ba3505c889b473fceb51b353fd1ce70a69a016d4a5faf6f58f6e671d1`；独立 diff `test/v3/xi_ssa_m9_diff.lua` SHA `2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208`；remote clean build `LuaJIT 2.1.1798374001` binary SHA `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`（0 warnings/errors/rolling，9 core hashes matched）；gate points `0/1/2/100/101/102/1000/200000 -> 0/3/9/15150/15453/15759/1501500/299580`；M2 both modes zero fallback/mid/deopt `executed=1` `xi_insns=19016/3800016`；XI JIT single loop trace `compile_attempts=1 rejections=0 trace_built=1 trace_aborts=0`；`nins=32 nk=12 nexit=10 nsnap=10 mcode_bytes=410`，patch PC5 `BC_LOOP(85)->BC_JLOOP(87)`；audits pre-S2 67/0、runtime 261/0、trace 271/0、IR 249/0、source/docs 148/0、manifest 47/0、M8/M7/M6/M5 153/138、208/470、1739/429、904/163；diffs PASS default/`-joff` 同 stdout SHA（xi_ssa_diff 13410/M1 8442/M2 5262/preload 1131/M3 926/M4 2045/M5 1928/M6 1359/M7 1439 lifted `ACCEPT table_alloc_loop M9_BODY_LOCAL_TNEW_RAW_LOOP`/M8 425；M9 default stdout SHA `3b7f2cedb9ba57a63ce73807231613c3d8865d29a0635bc46694a21fa7ddd01f` identical `-joff`）；stress 1020/0、determinism 300+50 impl runs + five full `run.sh`（headers=136 faillines=0）0 failures；full `run.sh` 68x2=136 PASS、doc_check 0、platform/seed PASS；checkhook binary SHA `f90e85341ad6474397569217681e462c0c08bd7d3f1cf06a9af4960a57ab8557` runs=36 failures=0 probe 8/8；ASan/UBSan 69x2=138 PASS（0 ASan/LSan，2555 recoverable UBSan lines tolerated，`ASAN_DETECT_LEAKS=0`，selfhost skipped `V3_ASAN_SKIP_SELFHOST=1`）；cleanup proof `coord/x64/m9_verify_logs/35_remote_cleanup_proof.log` `REMOTE_CLEANUP_PROOF=PASS`；verifier-only non-weakening reconciliations recorded in proof，intermediate failures `07/14/15/21` preserved；combined counts 68/22/66/136/ASan 69 文件×2=138（候选单独历史 67/21/65/134/68 文件×2=136；历史 M8 合并树 66/20/64/132/67 文件×2=134） |
| `v3/x64-m9-docs` (W0 M9 docs closeout) | `db0df669b4f1b4be68f5e784018ee02c026ec4ea`（merge `69b7b62c`，base `a2b7c0db`） | docs-only M9 integration closeout：更新共享 README/V3_STATUS/CI_GATE/V3_DESIGN/ROUTE_REVIEW/X64_CONVERGENCE_SPEC/scripts README 当前状态/标签；记录 #2 general call-frame/whole-call fallback-deopt、#4 general alloc/GC-escape（M9 bounded slice verified/merged）、#5 `CAT`/`LEN` 仍未解决，C4/C5=0；无源码/测试/workload 改动；计数 68/22/66/136/ASan 69×2=138 保持不变；`doc_check` 0 failures |
| `v3/x64-bench-m9` (G2e done) | `b0252858`（artifacts）/ `d849ce53`（docs）（merge `8a00ebcd`，base code head `a2b7c0db`） | Post-M9 W1 benchmark/timing follow-up：clean candidate `LuaJIT 2.1.1798374001` SHA `c767cb3a…bc79`、official ref `LuaJIT 2.1.1795877850` SHA `36aa6b39…1998`；QUICK+ref `108 ok=64 skip=44 fail=0`、timing `REPEAT=3+ref 324 ok=192 skip=132 fail=0`；`table_alloc_loop` 现被接受 checksums `1501500`/`299580`，M2 zero fallback/deopt `executed=1`/`xi_insns=19016`/`3800016`，XI JIT 单 loop trace `ir=32`/`nk=12`/`mcode=410`/`nexit=10`/`nsnap=10` patch PC5，`-joff` no trace；M8/M7/M6/M5/numeric/table_read/branch_phi 回归精确；#5 `string_ops_loop` `4893`/`688895` 与 `mixed_workload` `10072`/`5252381`（实际 metadata checksum）honest reject；host load precheck `0.01/0.26/0.32`、timing `0.50/0.37/0.35`→`0.43/0.37/0.35`（指示性，no speedup/C4/default/full-3.0；W3 verification N/A for bench/docs-only）；artifacts `v3/bench/results/x64_m9_*`，logs `coord/x64/bench_logs/m9_*`，cleanup mount/process scan clean |
| `v3-integ` | 当前集成合并头 `dc189f47`（tree `d5c1ba4a`；lead 将 `v3/x64-postm9-fix-verify` final `25aad098` tree `d5c1ba4a` `--no-ff` 合入，W2 candidate `75deb7cc` tree `930f9a3a` 六 blob 逐字节一致，W3 merge candidate `986077d0` tree `7a275029`，base `4b43a13d` tree `7a088af5`；post-M9 correctness fix CORE-01/03/08+BLD-02 已验证合并；docs closeout 在其上；组织仓库 refs 见 `coord/lsremote_org.txt`；历史 audit2/lead docs `7e19cc44`/`4b43a13d`、历史 M9 `a2b7c0db` tree `911e5f9e`、historical chain `74d3e9a4`） | 历史 M9 集成头：`v3-integ` = `a2b7c0dbba48ceab6b6445d8817bd5484d700b33`（tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`；candidate blobs preserved，integ clean）；含 M0–M9（M5 `0768bdbf`/`a66eb404`、M6 `8d9f006a`/`8c7693c0` merge `17a87fff`、M7 `defa2d93`/`86a39224` merge `aaff9a1c`、M8 `b9129a08`/`5414d086`/merge `17008d55`、M9 W2 `bddb91d5`/W3 PASS `d1ffb97d`/merge `a2b7c0db`）；历史链 G2d W1 `58c4d6a1`/merge `9c0b8763`、G4 docs cleanup `219cd088`/merge `74d3e9a4`、W3 cleanup correction `2b186c5e`、lead docs `1693ccd5` 保留；Preload format 2、C1/C2 证据、Selfhost Seed M0a/M0b/M0c、Platform Policy Stage A+C + Stage B obsolete 后端删除（仅 x64 GC64 + provisional arm64；非 #1092 共识、非上游删除声明）；M9 lead 远程集成验证（workspace `luajit3_m9_integ`）：clean build 同 binary `LuaJIT 2.1.1798374001` SHA `c767cb3a...bc79`（0 warnings/errors/rolling，9 core hashes match）；core `PASS xi_m9_verify_core failures=0`（M0–M9 diffs identical cross-mode stdout；M9 diff SHA `3b7f2ced...`；trace 271/0、IR 249/0、source/docs 148/0、pre-S2 runtime 261/0、pre-S2 audit 67/0；M8/M7/M6/M5 audits PASS）；aux full `run.sh` 68 scripts x2=136 PASS `RUNSH_RC=0`、doc_check 0 `DOC_CHECK_RC=0`、platform PASS、seed PASS；gate selfhost+docs `ALL GATE CHECKS PASSED`；cleanup `coord/x64/lead_logs/m9_cleanup.log` `REMOTE_CLEANUP_PROOF=PASS` + `LOCAL_CLEANUP_PROOF=PASS`（`RUNNING_CONTAINERS=0`、`BAD_MOUNT_COUNT=0`、`NO_RUNNING_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`NO_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`REMOTE_MATCH_PROC_COUNT=0`、`PROC_MOUNTINFO_LUAJIT3_COUNT=0`、`REMOTE_TMP_COUNT=0`、`REMOTE_WS_TMP_COUNT=0`、`LOCAL_MATCH_PROC_COUNT=0`）；earlier self-match diagnostic logs 保留并由 self-safe scan 更正；logs `coord/x64/lead_logs/m9_{sync,build,core,aux,gate,cleanup}.log`/`m9_integ_merge_review.log`；当前树静态计数 `test/v3` 68×2=136（xi 22；quick 66×2=132）、ASan selector 69 文件×2=138；历史 M8/G4 合并树计数 66×2=132（xi 20；quick 64×2=128）、ASan 67 文件×2=134；M8/G2d/G4 历史证据与 M9 证据见 §0 顶部、§3、`XI_SSA_M9_PROOF.md` 与 `/workspace/luajit3/coord/STATUS.md`；历史 M4 集成树计数 58×2=116（xi 12；quick 56×2=112）、ASan 59 文件×2=118 仅作历史快照；后续 ARM64 QEMU 验证分支仅历史/冻结 provisional arm64 记录，见 §2.18 |
| `v3/qemu-arm64-runtime` | 基于 `9990ca23`（代码/测试修复 `f6fbcfe1` + 文档/状态更新） | **ARM64 QEMU 运行期验证与修复**：远程 Docker `lj3-qemu-arm64` + `qemu-aarch64-static`/`aarch64-linux-gnu-gcc`；修复 extended normal opcode dispatch 范围、`vm_arm64.dasc` trace-exit hook `TMP1` 静态分派、dual-number FFI bitop `numberVnum`、XI dual-number ADD/SUB/MUL/MOD/UNM 整数语义、serializer/preload 测试 dual-number 期望；clean ARM64 cross build 0 warnings/errors（`LuaJIT 2.1.1798360813`，sha `058dc859…a5dd`），QEMU `test/v3/run.sh` **58×2=116 RC=0**，M0–M4/preload 13410/8442/5262/1131/918/2046 双模式 PASS，同树 x64 回归 clean build + **116/116 RC=0**；仅保留现有 provisional arm64 后端验证，不实现 arm64-crypto 新后端，RV64 仍未验证；详见 §2.18 与 `ARM64_QEMU_VALIDATION.md` |

详细设计与限制见 [`../README.md`](../README.md)、本目录专题文档、
[`ROUTE_REVIEW.md`](ROUTE_REVIEW.md)、
`v3/selfhost/README.md`、`v3/ctfe/README.md`、`v3/serializer/README.md`、
`v3/scripts/README.md`。所有提交与远端状态由集成者维护；本次 docs pass 仅本地
提交，不操作其他 worktree/remote。

## 2. 已完成能力（历史基础切片快照 + M5–M9；当前 post-M9 权威状态见 §0 顶部与 §3）

> 下列 §2.1–§2.10 与 §2.11–§2.14c 的 M0–M4 条目保留当时实现与验证数字，属于历史基础/前置切片记录；M5 是前置验证切片（非实测收益证明），M6/M7/M8/M9 是后续已验证合并里程碑。当前 M9 merged integration 树（`v3-integ` `a2b7c0db`）计数为 68 脚本/xi 22/quick 66/default 136/ASan 69 文件×2=138（历史 W2 候选单独 67/21/65/134/68×2=136；历史 M8 合并树 66/20/64/132/ASan 67 文件×2=134）与剩余 blocker 以 §0 顶部 M9 与 §3 为准。

### 2.1 Syntax Extensions 与跨架构后端
- `//` / `//=` / `__idiv`，含常量折叠、FFI/cdata 特殊值（除零、`INT64_MIN // -1`）。
- 位运算元方法 `__bnot/__band/__bor/__bxor/__shl/__shr/__sar`，保留数字/`bit.*` 快路径；
  历史增强（Stage B 删除 obsolete 后端前）：非 x64 后端忽略 `lj_meta_bitop` 返回值的问题
  已修复（`148567c`，曾覆盖 x86/ARM/ARM64/MIPS/MIPS64/PPC；当时报告称 x86-32 多库运行期
  已验证通过，其他架构曾静态验证）；Stage B 后仅保留 x64 GC64 + arm64 源文件/静态生成，
  obsolete 目标被默认拒绝。
- 复合赋值统一为 `BC_COMPOUND`，所有运算符（含 `//=`、位运算、`..=`）调用元方法
  时第三参为 `true`；x64 JIT 已录制 `//`、数值/位运算复合赋值和 `..=`；
  cdata/128 位复合运算走安全回退/解释器；命名 vararg `BC_VARGT` 保留 `PROTO_NOJIT`
  由 loader 重建。
- 命名 vararg `...name`：const 表（数组 1..n + 字段 `n`），支持 nil 计数、方法/短函数/尾调用。
- 新 opcode 追加在既有 opcode 之后保持编号；`BCDUMP_F_EXT` 标记扩展 dump。
  `PROTO_BITOP` 与闭包计数冲突已移除（dump BITOP/EXT 由递归字节码扫描推导）；
  `PROTO_NOJIT` 不序列化（保持 `string.dump` append-only 语义），loader 重建并传播
  不支持的 `BC_VARGT` fallback 标记；`..=` 不再使用 `PROTO_NOJIT`。
- dump loader 加固（`a87d5c9`）：缓冲读取/ULEB128 长度与溢出、畸形/proto/kgc/常量/
  debug 计数上限、扩展 opcode 操作数（COMPOUND subop/reg、IDIV 寄存器、VARGT 参数）
  校验；新增 `test/v3/dump_compat.lua` 正/负向矩阵（EXT 缺失、未知 opcode、非法 subop、
  legacy 0x80 接受并剥离、截断/超长 ULEB/巨大计数等）。
- 历史（Stage B 前）：`BC_IDIV`/`BC_COMPOUND`/`BC_VARGT` 曾为
  x86/ARM/ARM64/MIPS/MIPS64/PPC DynASM 后端实现并修复 dispatch 范围拆分；Stage B 已删除
  x86/arm/ppc/mips/mips64 后端，当前仅保留 x64 GC64 与 arm64 源/静态生成；
  `BC_KCDATA` GC tag 偏移按 GC64 选 `+9`/`+5`。
- 普通源码 dump 与基线一致；Global+ 表/函数常量不再强制 `PROTO_FFI`
  （仅真实 cdata 常量设置该 flag），`-DLUAJIT_DISABLE_FFI` 构建/矩阵及关键测试已覆盖。
- 测试：`test/v3/` 中 syntax/dump 7 个脚本（`test_audit_subset`、`test_bitop_metamethods`、
  `test_compound3`、`test_idiv_bitmm`、`test_namedvararg`、`test_syntax_edges`、
  `dump_compat`）+ `test_ffi128_ops` 等，均在默认/`-joff` 路径覆盖（reported）。

### 2.2 Pattern Matching Rewrite
- `src/lib_string.c` 重写：token 编译、快速递归匹配 + 显式栈迭代回退、有界 failed-state memo、
  backref 累计预算、mandatory literal 预过滤、literal match 快路径、per-thread 直接映射缓存、
  静态 class bitmap、大/复杂 pattern 堆回退、有界 aux（8 MiB）。
- ReDoS 防护：无 backref 多项式有界；backref 每调用预算 + `gsub`/`gmatch` 累计工作预算
  （修复子匹配/多次替换绕过预算）；超预算返回兼容 `pattern too complex`。
- 修复 frame 栈溢出检查、TLS 缓存失效时禁用而非共享、`lj_err_callerv` 栈同步。
- **内存记账（`0891dc4`）**：pattern token/set workspace、memo 表、runlen/DSU、frame、
  堆程序缓冲统一通过 GC allocator 记账（`pat_mem_alloc` → `lj_gc_mem_try` +
  `g->allocf` + `lj_gc_mem_account`，经 `lj_mem_free` 释放）；失败路径先释放部分缓冲
  再抛 `not enough memory`，无 raw malloc/free；对 `collectgarbage("count"/"meminfo")`、
  allocator limit 与 emergency GC 可见。逻辑上限仍为 memo 16 MiB / aux 8 MiB。
- 测试：`pattern_semantics.lua` 157 项、`pattern_redos.lua` 30 项、
  `fix_pattern_backref.lua`、`fix_pattern_bounds.lua`、新增 `pattern_memory.lua`
  （报告 87 checks，默认/`-joff` 通过）；差分 168 行边界 + 2,500 随机用例/10,000 输出行
  与基线逐字节一致；ASan/UBSan 下无 pattern 内存错误（reported）。
- 性能（历史测量，reported）：22 项微基准相对基线几何平均 **0.875x JIT / 0.876x
  `-joff`**（约快 12.5%）；牺牲项：`balanced` 约 1.07–1.09x、`cache_churn` 约
  1.05x/1.49x。

### 2.3 Garbage Collector
- `collectgarbage` 扩展：`setallocatorlimit` / `getallocatorlimit` / `allocated` /
  `meminfo` / `memprofile`；原 stop/restart/collect/count/step/setpause/setstepmul/isrunning 不变。
- C API（`src/lua.h`）：选项 10–14、`lua_gc_allocated/peak/setallocatorlimit/getallocatorlimit/meminfo` 等。
- 限额超限先紧急全量 GC，再抛可捕获 `not enough memory`；安全点延期、防递归 GC 死锁、
  recent 对象保护；修复 recent 重复/溢出、`gc_recent_grow` 绕过限制、延期紧急 GC flags、
  JIT mcode limit、threshold restore、meminfo/pacing、部分构造对象 GC 安全。
- JIT/FFI callback mcode 纳入 total/peak/GC pacing；profiler 9 类对象 + 9 类 aux 严格一致；
  加固表/缓冲/字符串/trace 溢出、`string.rep` 异常重复次数拒绝；no-FFI 构建兼容。
- **捕获 OOM 的 GC flags 恢复（`533593e`）**：`gc_call_finalizer` 与 `lj_vmevent_call`
  在受保护回调前后保存/恢复 `gc_busy`/`limit_busy`/`no_shrink`/`no_finalize`/
  `limit_bypass`；修复 `lj_err_mem()` 清理 flags 后错误被 pcall 捕获导致后续 GC
  状态损坏。
- 测试：`run_gc_tests.lua`（5 个 `gc_*.lua`）5/5、`fix_gc_limits.lua`
  （JIT/`-joff`、普通及 `LUAJIT_USE_SYSMALLOC`）、新增 `gc_matrix.lua`（约 960 行：
  weak keys/values/ephemerons/cdata weak/finalizers 顺序与复活/错误、allocator limits/
  emergency GC/recovery/meminfo/options/stopped collector、invalid limit 参数、
  count/allocated/gcinfo；默认/`-joff` 输出一致，仅 stderr 两条 finalizer 错误诊断）；
  文档 `GC_API.md` + `doc/extensions.html`。分支报告与最终 gate（`run_gc_tests.lua`、
  `gc_matrix.lua`）已双模式验证通过。

### 2.4 Global+ Scope（可选开关）
- CLI `--global-plus` / `--global-plus-strict`、env `LUAJIT_GLOBAL_PLUS`、C API
  `luaJIT_setglobalplus`；默认关闭。
- 加载期快照绑定全局/模块字段/`math.pi`/嵌套路径；赋值目标保持动态；非表/元表/缺失回退；
  顶层 `local m = require "mod"` 提升（单次副作用、缓存、循环/失败回滚，失败时回滚
  `package.loaded` 与绑定状态）；路径向量/长度边界安全报错；require guard 堆化。
- linter 普通模式 stderr 警告、strict 报错；默认关闭字节码兼容：35 个文件确定性 dump
  与基线 35/35 一致；Global+ 数值 dump 可被基线加载（reported 历史测量）。
- 表/函数 GC 常量使用动态 `BC_KCDATA` tag，不再强制 `PROTO_FFI`；只有实际 cdata
  常量设置 `PROTO_FFI`。测试的 re-exec/spawn 子进程传播 `-joff`/`V3_JIT_MODE` 与
  `V3_LUAJIT_BIN`/`arg[-1]`，并断言子进程 JIT 状态（`2d0e9c8`）。
- 微基准（历史测量，reported）：JIT 分支交替 abs/module ~1.41–1.43x；`-joff`
  math.abs ~1.29x、string.format ~1.07x、模块调用 ~1.12–1.15x、交替 ~1.09x。
- 文件：8 个 `global_plus_*.lua`（含 microbench）+ `fix_global_plus.lua`（共 9）
  + 6 fixtures；文档 `GLOBAL_PLUS.md`。

### 2.5 Self-hosted SSA VM 原型（固定点/codec/PHI 增强）
- `v3/selfhost/`：纯 Lua 编译器、SSA IR/verifier/确定性 dump（含行号与确定性数字/字符串
  编码）、版本化确定性二进制 IR codec v1（`ir_codec.lua`，magic/version/schema/
  opcode 绑定/hash/分配前长度与数量检查/`ir.verify`）、可执行 SSA 解释器、builtins
  子集、stage0→stage1→stage2→stage3 自举/嵌套 VM2；selfhost 自身无 C 源码修改。
- 修复/增强：赋值 LHS 求值序、vararg 上下文检查、数值 for `step=0/-0/NaN`、比较元方法同
  handler 规则、return/break 后语句拒绝、table/format/pattern 库主机语义、运行期错误行号与
  帧上限 (10,000)；IR verifier 严格 proto/debug 字段/行号/资源上限/opcode O+names；
  `--selfcheck` 校验 `C0==C1p==C2p` 及 opcodes/ir/lib/vm/compiler **全模块 C0/C1/C2 固定点**
  （bytes/hash 运行时动态计算，文档不硬编码）；stage3 由 guest C2 编译 lib/vm/guest 测试并
  构造嵌套 VM2，含 VM0 guest C2 `ir_codec` roundtrip smoke；`--fixedpoint-selftest` 注入
  模块/行号 mutation 负例。
- v3 语法切片（`b1bdc5d`）：`//`、位运算 `& | ~ << >> ~>>`、复合赋值
  `+= -= *= /= %= ..= //= &= |= ~= <<= >>= ~>>=`（`^=` 有意拒绝）、命名 vararg
  `...name`、短 lambda；guest VM 实现 `IDIV BAND BOR BXOR SHL SHR SAR BNOT VARGT`
  与元方法/错误/常量折叠语义，测试 `16_v3_syntax.lua`。
- PHI 优化（`0f6f848`）：compiler 迭代转发 trivial PHI、移除未使用/死循环 PHI 并稠密
  压缩 value id；VM 懒构建每 proto PHI predecessor plan（保持并行复制/swap 语义）、
  frame 共享 `proto.consts` `__index` 常量表、去掉 per-call 闭包；新增 guest 测试
  `18_phi_semantics.lua`。报告单次测量 `phi_exec` 降幅：fib 77.8%（9→2）、
  numloop 57.1%（700,012→300,003）、tableloop 71.4%（280,018→80,003）；值在四种
  模式（host/ssa × JIT/`-joff`）一致；性能仍受纯 Lua 解释器主导（报告 after 比值
  SSA/host 约 23.7x–514.3x，单次 ±5–15% 噪声，非成熟 VM 倍率）。
- 验证：host default == host `-joff`；stage0..3 × {default, `-joff`} 输出一致；stage2/3
  per-module + all-module fixedpoint 一致，`--selfcheck` 报 `C0==C1p==C2p fixed point ok`，
  stage3 报 `nested VM2 built`/`guest C2/VM0 ir_codec smoke ok`/`compiler=C2+nestedVM` 且无
  `compiler0`；最终树为 **19 个测试文件（16 guest 差分 + 3 host-only：verifier 64 检查、
  compiler 负例、codec 49 检查）**，含 TCO/host-reentry `19_stack_tco.lua`；
  `run_tests.sh` 实测 `ALL SELFHOST TESTS PASSED`（约 469s，stage3 约 105/178s，
  default/`-joff`），宿主 default==`-joff` 16 guest 测试 391 行一致；报告见
  `coord/enhance_selfhost_tco.md`。

### 2.6 JIT Fallback / NYI 治理
- `jit.util.stats()` / `statsreset()` + 可选 `LUAJIT_JITSTATS=1` teardown 统计；
  JitStats 移至每 `GG_State`（追加在 `recent_fixed` 后，不改变既有字段偏移），支持多 VM 隔离；
  `jit_stats_multistate.lua` 用 C harness 验证多状态/顺序销毁。
- 录制覆盖：`math.fmod`、`string.format("%s")` 原语、`table.insert(t,pos,v)`（`lj_tab_insert`）、
  无局部 upvalue `BC_FNEW`、`BC_UCLO`、`BC_IDIV`（`IR_DIV`+`IR_FPMATH(FLOOR)`）、
  数值/位运算/`..=` `BC_COMPOUND` 与 metamethod 第三参 `true`（含 `rec_mm_arith3`）、
  `table.remove` 1/2 参（`LJLIB_CF` + `lj_tab_remove*`，别名/写屏障）、非十进制
  `tonumber(s, base)`（`lj_strscan_base`/`IRCALL_lj_strscan_base`，base 2..36 与
  `base != 10` 守卫）；`lj_opt_mem.c` 写屏障、`lj_err_callerv` 栈同步、
  `meta_cat2` GC 前 `L->top` 同步、`BC_KCDATA` 显式 GC 类型映射。
- 每状态 fallback budget 测试 `v3/tests/jit_fallback_budget.lua`：有效热
  `..=`/`table.remove`/`tonumber(s,base)` 循环无 trace abort、无
  NYIBC/COMPOUND/CAT/`table_remove`/`tonumber` fallback、links > 0；
  NaN remove 与非字符串 tonumber 边界计数单独断言并验证 `statsreset()` 清理。
- 历史微基准（reported）：fmod 1.27x、format `%s` 2.88x、table.insert 1.17x；
  `fnew` 工作负载 FNEW abort 14（本地 upvalue 有意保留）。
- 仍保留治理回退：本地 upvalue FNEW/UCLO、`math.frexp`、pattern
  `string.find/match/gsub/gmatch`、`table.sort`、coroutine `wrap_aux/yield`、
  `print`、`BC_VARGT`、cdata/128 位复合运算，以及 CUNROLL/LLEAVE/LINNER/NYIRETL/
  寄存器压力/mcode/snapshot 限制；详见 `JIT_FALLBACK.md`。
- 测试：`v3/tests/jit_*.lua` **9 个**（`jit_concat_compound`、`jit_fallback_budget`、
  `jit_hotpaths`、`jit_semantics`、`jit_stats_multistate`、`jit_syntax_record`、
  `jit_table_remove`、`jit_telemetry`、`jit_tonumber_base`），默认/`-joff` 由门禁
  rc 校验（部分输出含模式摘要）；增强分支报告默认与 `-joff` 均通过（reported）。

### 2.7 FFI Completion（部分）
- 64 位位段：`CTBSZ_MAX=64`、GCC x86-64 兼容布局、packed overhang (`CTBF_OVER`)、
  读写/RMW、>32 位 boxing、JIT I64/U64 录制，overhang/跨容器访问 trace 安全拒绝；
  issue #951 场景通过。
- 128 位整数：转换/cast/十进制 tostring/比较/加减乘/一元负；修复
  `cconv_num_to_u128` IEEE-754 解码、16 字节对齐（`lj_cdata_newx`）、
  `ccall_ct_has_128` 拒绝按值 128 位 C call、`lj_carith_canbit64` 排除 >8 字节整数；
  **新增（`8717338`/`37a911e`）** 可移植 64 位半字实现的 128 位位运算
  `&`/`|`/二元与一元 `~`、移位 `<<`/`>>`/`~>>`（0..127，越界 `shift count out of range`）、
  整数 `/`/`%`/`//`（有符号向零/余数随被除数/floor、除零报错、signed min/-1 回绕、
  129 位 carry 修复大除数）；signed/unsigned 结果类型规则与混合 number/64 位操作数转换。
- 仍不支持并明确报错/回退：`^` 幂、`bit.*` 对 128 位操作数、128 位位段、
  按值 128 位 C ABI/callback、专门 128 位 JIT IR（trace abort `NYICONV` 后解释器执行）；
  packed overhang 全支持、FFI #27/#28/#29/#57 未做。
- 测试：`ffi_bitfield64.lua`、`ffi_bitfield64_jit.lua`、`ffi_int128.lua`、
  `fix_ffi_128.lua`、`fix_ffi_bitfield_jit.lua`、`fix_ffi_bitfield_jv.lua`、
  `test_ffi128_ops.lua`（约 560 行综合语义测试）默认/`-joff` 通过（reported）；
  文档 `FFI_V3.md`。

### 2.8 Instrumentation / Debugging（有限子集）
- `src/lj_introspect.{c,h}`：`debug.vmstate/vmstats`、`jit.util.vmstats`、扩展 `funcinfo`
  (`nojit`/`hasbreakpoints`/`trace`)；C ABI `luaJIT_getvmstats` / `luaJIT_vmstats`；
  低开销 `objects=false`；新增函数通过 debug metatable `__index` 暴露保持 `pairs(debug)` 兼容。
- Assert dump：`lj_err_assert`/`assert`、`debug.setassertdump/getassertdump`、
  `LUAJIT_ASSERT_DUMP`，默认关闭；修复每 VM 递归 guard、多状态隔离、vmstats 帧/continuation 边界。
- 源码行断点：`debug.setbreakpoint/getbreakpoint/getbreakpoints/clearbreakpoints`；
  `PROTO_NOJIT` + trace flush + 解释器行检查，清除后恢复 JIT，与 hook/coroutine/tail call 共存；
  断点清除/枚举与 flush 竞态修复；不是机器码补丁。
- 文档 `VM_INTROSPECTION.md` + 3 测试（`instr_vmstats`/`instr_assertdump`/
  `instr_breakpoints`）+ `fix_instr_limits.lua`（默认/`-joff`）。

### 2.9 新特性原型（来自 #1092 长期清单）
- **Serializer**：`v3/serializer/json.lua` 确定性纯 Lua JSON 编解码（严格 UTF-8/语法、
  array/object 模式、循环/共享引用策略、深度/大小限制、错误格式）；
  `v3/serializer/envelope.lua` 版本化信封 v1（magic `LJ3S`/version/flags/schema/
  length/ADLER-32 校验，默认 `max_payload` 1 MiB，严格拒绝截断/超长/未知版本/
  校验损坏/尾随数据，`try_*` 返回 `nil,error`）；`lj_serialize.c` 保持二进制线格式
  不变并加固解码边界（size_t 剩余长度、dictionary index 溢出、零/不一致 table count）；
  测试 `serializer_json.lua` 1562 checks + `serializer_buffer.lua` 4237 checks +
  `serializer_fuzz.lua` 确定性 PRNG 变异矩阵/CTFE 子集一致性（4638 checks，默认与
  `-joff` 输出一致，reported）；文档 `v3/serializer/README.md` +
  `v3/docs/SERIALIZER_ENVELOPE.md`。
- **CTFE**：`v3/ctfe/ctfe.lua` 纯 Lua 沙箱式编译期求值原型（步骤/CPU/递归/内存/字符串/
  输出限制、白名单纯函数、host 字符串元表临时重定向防绕过、资源清理、Lua literal/JSON
  序列化、CLI `-e/--fold/--json/-f`）；`0891dc4` 增加确定性内存/大小预算（序列化/
  JSON 转义长度预核算、统一 limit 错误与清理）；支持 v3 语法，但尚未接入 C 编译器/IR/JIT；
  测试 `test/v3/ctfe_core.lua` + `test/v3/ctfe_memory.lua`（报告 112 checks），文档
  `CTFE_PROTOTYPE.md`；其 JSON/literal 与 `v3.serializer`/信封在支持子集内的一致性由
  `serializer_fuzz.lua` 覆盖（未对不支持特性或二进制 string.buffer 强行统一）。

### 2.11 核心进展：XI-SSA M0 可执行统一 IR 切片（`v3/core-xi-ssa`）

> 这是对 #1092 “Unified IR / XI-SSA” 的第一个真实 C 层垂直切片；**不是完整
> XI-SSA/VM/JIT 统一实现**，不虚报完成。
>
> **历史基础切片记录（M0；当时计数/验证为历史快照）**：当前 post-M9 权威状态与计数见 §0 顶部与 §3；下文的 12207 checks/48×2 等数字保留为当时证据。

- `src/lj_xi.h`：不可变 packed `LXIR`（blocks/PHIs/instructions/source map/limits），
  常量仅标量（number/boolean/nil），不持有 GC 指针。
- `src/lj_xi_lower.c`：从官方 `GCproto` 字节码（先做白名单校验）构造 CFG、支配树、
  dominance-frontier PHI 插入、SSA 重命名、源 PC/行号、不可变 IR 打包；verifier 校验
  layout/limits/CFG 边与可达性/单一入口/SSA 唯一定义/终结符/PHI 参数与支配/标量类型；
  `_verify_selftest` 覆盖坏 magic/layout/CFG/支配/PHI/类型等负例。
- `src/lj_xi.c`：不经过字节码的解释器，直接在 Lua 栈 `TValue` 槽上执行块/PHI 并行复制；
  C closure 包装器保存原函数为 upvalue；每个固定参数须为 number 才走 XI，否则在任何
  XI 副作用前按原参数/原结果回退原函数；`stats/statsreset` 统计；`require("jit.xi")`
  与 `jit.xi` 暴露 `compile`。GC 生命周期：`GCproto.xi` 仅由 parser/bcread 初始化为
  NULL，在 `lj_func_freeproto` 释放，**不进入 dump 序列化**，旧 dump 不受影响。
- 支持的 M0 子集：固定数值参数；数值/布尔/nil 标量局部与常量；`MOV/KSHORT/KNUM/
  KPRI/KNIL/ADD/SUB/MUL/DIV/MOD/UNM/NOT/比较/IST/ISF/ISTC/ISFC/JMP/LOOP/RET0/RET1`；
  `if`/`while`/`repeat`/`break`/`and`/`or` 标量控制流及循环/分支 PHI。其余（调用/
  表/字符串/全局/upvalue/vararg/闭包/多返回/metamethod/FFI/coroutine/数值 for/
  `^`/`//`/位运算/已热补丁字节码）干净拒绝（`nil, err`），原函数与 dump 不变。
- 验证：远程 builder clean build（`LuaJIT 2.1.1798306810`，无 warning）后：
  `test/v3/xi_ssa_m0.lua` default/`-joff` PASS；独立 `test/v3/xi_ssa_diff.lua`
  default/`-joff`/重复运行均 `PASS checks=12207 failures=0`；全 `test/v3/run.sh`
  **48×2=96 次调用 RC=0**；`luajit2_test` 508 passed、`luajit3_test` 11/11；
  独立 tracker 报告 H1–H10 功能 PASS，修复 `lj_xi_lower.c` 在 `argcur==0` 时对 NULL
  `memset(...,0)` 的 UBSan 问题（`87ed571`）。
- 诚实边界：不是完整统一 IR/JIT/VM 替换，无 XI IR 序列化/反序列化、无 full Lua/
  calls/tables/strings/GC-object/FFI/coroutine、无 deopt/guard/真实 Lua frame 语义、
  无 trace recorder/JIT 统一；`stats` 为进程全局；`GCproto` 增加一个 MRef 字段（不改变
  dump 线格式）。详见 `v3/docs/XI_SSA_M0.md` 与 `v3/docs/XI_SSA_PROOF.md`。

### 2.12 核心进展：XI-SSA M1 真实值/字符串/局部表/守卫回退（`v3/core-xi-m1`）

> M1 是 M0 之上的第二个可执行垂直切片：**不是完整 XI-SSA/JIT/VM 实现**。
>
> **历史基础切片记录（M1；当时计数/验证为历史快照）**：当前 post-M9 权威状态见 §0 顶部；下文的 8273/13285 checks 与 50×2 保留为当时证据。

- **一般值**：`PARAM`/`MOV`/PHI/`RET1` 可承载任意合法 Lua `TValue`（值仍在 Lua 栈
  `TValue` 槽，IR 不持有 GC 指针）。字符串常量 `XI_C_STR` 只保存 proto KGc 索引；
  `XI_C_NUM/NIL/BOOL` 保持标量。
- **表语义**：`TNEW`/`TDUP` 分配局部表（TDUP 模板表仅存 proto KGc 索引 + `lj_tab_dup`，
  支持 `{1,2}` 等常量表字面量；作为明确文档化的 M1 扩展）；原始表读
  `TGETV/TGETS/TGETB` 与写 `TSETV/TSETS/TSETB`；不使用 `__index/__newindex`，
  输入/加载表读要求 `metatable == NULL`，否则回退；写操作仅允许对本函数 TNEW/TDUP
  局部表（跨 MOV/PHI 的局部性分析，写输入/加载表干净拒绝）。每次写入执行
  `lj_gc_barriert`；`TNEW/TDUP` 前执行 `lj_gc_check_fixtop` 并按栈顶重建 `vals`。
- **守卫/回退**：函数入口参数 guard 元数据（`XI_PREQ_NUM`/`XI_PREQ_TAB`）在 verifier
  中重新推导并交叉校验；M0 数字必需参数的“回退前 0 XI 指令/原参数调用”行为保持。
  mid-run guard（算术/有序比较非数值、非原始 equality、非法表基/键/metatable）
  返回安全回退标记，wrapper 恢复栈顶按原参数重调原函数；因接受子集对外无副作用
  （只读输入表 + 只写不可逃逸局部表），重启安全。`fallbacks/midfallbacks/deopts/
  executed/xi_insns` 语义在 `XI_SSA_M1.md` 文档化。
- **拒绝范围**：calls/globals/upvalues/varargs/闭包/多返回/元方法执行/FFI/coroutine/
  `^`/`//`/位运算/for/LEN/CAT/SETLIST/TSETM/输入表写/模板表以外 GC 常量等仍干净拒绝
  `nil, err`；原函数可用、dump 字节不变、sidecar 不序列化。
- **验证**：M1 远程 clean build `LuaJIT 2.1.1798310321`/合并头 `2.1.1798312431`（0 warning）；
  `xi_ssa_m1.lua`/`xi_ssa_m0.lua` PASS 双模式；独立 M1 diff **8273 checks** 与扩展 M0 diff
  **13285 checks** default/`-joff` 全 PASS；全 `test/v3/run.sh` **50×2=100 次调用 RC=0**；
  独立审查 H11–H18 全 PASS（TDUP 经主代理合同修订为接受扩展后重跑通过）；无 `lj_xi*`
  ASan/UBSan 诊断。详见 `v3/docs/XI_SSA_M1.md` 与 `v3/docs/XI_SSA_M1_PROOF.md`。

### 2.14 核心进展：XI-SSA M2 只读 upvalue/严格嵌套调用/固定多返回（`v3/core-xi-m2`）

> M2 是 M0/M1 之上的第三个可执行切片：**不是完整 XI-SSA/JIT/VM 实现**。
>
> **历史基础切片记录（M2；当时计数/验证为历史快照）**：当前 post-M9 权威状态见 §0 顶部；下文的 5262/13410/8442 checks 与 52×2 保留为当时证据。

- **只读 upvalue**：`BC_UGET` → `XI_OP_GETUPVAL`（索引整数，IR 无 GC 指针）；runtime
  读取原闭包 `uvptr`/`uvval()` 的 open/closed 活 cell 并拷入 Lua 栈 `TValue` 槽；
  `SETUPVAL`/`FNEW`/子 proto/写 upvalue 表仍拒绝；`GETUPVAL` 结果静态 `ANY` 非局部。
- **严格 XI-to-XI 嵌套调用**：`BC_CALL` 实际编码 `B=nresults+1`、`C=nargs+1`；
  接受固定参数（`C>=1`，寄存器/帧界内）且仅 0/1 结果（`B=1/2`）；拒绝 `B=0/B>=3`、
  `C=0`、CALLM/CALLT/TAILCALL/varargs/多结果 CALL。目标必须是 runtime 的 XI wrapper
  C closure；非 wrapper、callee 入口/mid-run guard 失败、栈/深度 cap（64 层）均
  strict abort → 外层 wrapper 仅重跑原调用者一次（不调用原 callee、不重复副作用）；
  接受子集外部无副作用（输入表只读、只写不可逃逸局部表）保证重启安全。
- **固定多返回**：`RET0/RET1/RETN`；`RETN` 在 `opargs` 存结果 SSA def，runtime 先
  拷入临时 buffer 再按精确数量/nil/截断写回 Lua 栈；嵌套 CALL 只取首个结果或 nil；
  栈预留覆盖 `max(ndefs, framesize)`；宽 `RETN` >256 结果 runtime 保守回退。
- **统计/验证**：外层 entry fallback 仍保持 0 `xi_insns`/不变 `executed`；nested accept
  仅外层 `executed+1`，`xi_insns` 含所有进入帧；outer abort 一次
  `fallbacks/midfallbacks/deopts`；`_verify_selftest` 增加 M2 畸形模板/负向变异。
  独立 M2 harness `xi_ssa_m2_diff.lua` **5262 checks**、改编 M0/M1 **13410/8442 checks**
  双模式全 PASS；全 `test/v3/run.sh` **52×2=104 次调用 RC=0/0 FAIL**；全 ASan/UBSan
  53 文件×2 `ASAN/UBSAN CHECKS PASSED`、1851 行既有 recover-mode、零 `lj_xi*`/
  ASan/LSan；H19–H27 全 PASS（D1 为 prompt BC_CALL 标签互换，lead 合同修订为接受
  任意固定参数；verifier 增加 H27 多参差分/abort/GC 检查后重跑 PASS）。

### 2.16 核心进展：平台基线政策 Stage B + Stage C（Stage B 已合并实验方向）

> 这是跟随 #1092 target-platform 讨论的**实验集成方向，不是 #1092 共识**，
> 也不是上游 LuaJIT 删除或已达成共识的平台基线。Stage B 删除 obsolete
> 后端并裁剪条件编译，Stage C 保留只读 capability 占位/probe 与 manifest
> schema 校验；不声称新 baseline 后端已完成；Stage B 当时无 ARM64/RV64 运行期验证，后续 provisional arm64 的 QEMU 运行期验证见 §2.18，RV64 仍未验证。

- **Stage B 后端删除/裁剪**：删除 `vm_x86.dasc`、`vm_arm.dasc`、
  `vm_ppc.dasc`、`vm_mips.dasc`、`vm_mips64.dasc`，obsolete `lj_target_*`/
  `lj_emit_*`/`lj_asm_*`、`dynasm/dasm_{arm,ppc,mips,mips64}.*`、
  `src/jit/dis_{arm,ppc,mips*}.lua` 与 `xedkbuild.bat`/`psvitabuild.bat`；核心
  `lj_arch.h`/`lj_target.h`/`lj_frame.h`/`lj_jit.h`/`lj_obj.h`/`lj_ctype.h`/
  `lj_ircall.h`/`lj_vm.h`/`lj_snap.c`/`lj_buf.c`/`lj_mcode.c`/`lj_trace.c`、
  FFI/CCall/callback/record/parse/clib/err/gdbjit/dispatch/console 等条件
  分支裁剪为 x64+arm64；host `buildvm.c`/`buildvm_asm.c`/`buildvm_peobj.c`、
  `bcsave.lua`/`dump.lua`、`src/Makefile`/根 `Makefile` 仅保留 x64+arm64。
  保留共享 x64/x86 文件（`vm_x64.dasc`、`lj_target_x86.h`、`lj_emit_x86.h`、
  `lj_asm_x86.h`、`dasm_x86.*`、`dasm_x64.lua`、`dis_x86.lua`、`dis_x64.lua`）
  及 ARM64 文件（`vm_arm64.dasc`、`dasm_arm64.*`、`dis_arm64*.lua`）；无 fake
  后端。
- **政策/构建拒绝**：`src/Makefile`/`src/lj_arch.h`/`lj_target.h` 等对 obsolete
  `TARGET_LJARCH` 与 legacy non-GC64 x64（`LUAJIT_DISABLE_GC64`/无 `LJ_FR2`）
  给出明确 Stage B 政策拒绝诊断；`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 被忽略、
  不再恢复已删除后端（无兼容 override 路径）；x64 GC64 与 provisional arm64
  保持可构建；MSVC/PS4/PS5/NX `.bat` 路径只保留 x64/arm64 可行配置。
- **Manifest/helper 与 Stage C**：`v3/platform_baseline.tsv` 保留三个
  baseline（`x64-v3`/`arm64-crypto`/`rv64-rva23`，均 `implemented=0`、
  `capability_implemented=0`、`planned_unimplemented`）与五个 obsolete 行
  （`x86/arm/ppc/mips/mips64`，`deprecated_by_policy`，注明 Stage B 后端文件
  已删除）；`platform_policy.sh` 继续逐条命令 fail-closed 校验 11 字段 schema，
  `capabilities` 从 manifest 派生且 obsolete override 报告 `none`；
  `capability`/`probe`/`expect-unimplemented` 保持只读报告、
  `runtime_support=no`/`jit_support=no`/`backend_support=no` 与 `implemented=0`
  non-claim，`probe rv64`/`expect-unimplemented rv64` 为
  `EXPECTED-UNIMPLEMENTED`。
- **Crossbuild/CI/测试**：`crossbuild.sh` 默认 `x64 arm64`；显式 obsolete 输出
  `EXPECTED-REMOVED`（不调用 make/dasc/buildvm、不计 PASS/SKIP），`rv64` 输出
  `EXPECTED-UNIMPLEMENTED`；`LUAJIT_ALLOW_OBSOLETE_TARGET=1` 无效；要求 64-bit
  host，删除 obsolete/32-bit host/target 路径。`test_platform_policy.sh` 更新为
  Stage B 检查：`override_rejected` 断言所有 obsolete 目标/legacy x64 在
  override 下仍非零且给出 Stage B 诊断，并审计 obsolete 文件已删除、共享
  x64/x86+ARM64 文件保留；`.github/workflows/v3.yml` 保持 `platform-policy` job
  与 x64/arm64 cross-arch 矩阵（无 rv64 假构建 job）。
- **验证**：Stage B 候选 `a0032a3f` 独立 verifier `verify_platform_b.sh`
  **164 checks / 0 fail PASS**（`PLATFORM_B_PROOF.md`；原 `760fba53` 因 6 处
  stale docs FAIL，文档修复后重验 PASS）。最终集成树（Stage B + M4 + audit
  修复 `ce48013e`）lead 远程验证 `test_platform_policy.sh` **72 PASS/0 FAIL**
  （Stage C 历史 70 checks、初始候选 55 checks、Stage A 历史 36 checks）；
  clean x64 build 0 warnings/errors（`LuaJIT 2.1.1798359117`，binary SHA-256
  `77b9f53e…10b3`）；默认 `crossbuild.sh` **pass=4 skip=1 fail=0
  expected_removed=0 expected_unimplemented=0**（x64 本机全量+smoke；arm64 无交叉
  工具链 SKIP 全量，静态 dasc/buildvm PASS，非运行期验证）；`matrix.sh`
  **pass=60 skip=3 fail=0**；`sh test/v3/run.sh` **58×2=116 RC=0**；
  `doc_check.sh` **failures=0**；`gate.sh` selfhost + v3 JIT + test/v3 + docs
  **ALL GATE CHECKS PASSED**；ASan/UBSan selector **59 文件×2=118 PASS**
  （0 ASan/LSan，2151 行既有 recover-mode UBSan 诊断容忍，
  `V3_ASAN_SKIP_SELFHOST=1`）。历史 `xi_ssa_m3.lua` trace-built 计数 flake
  已由 M4 测试 helper `jit.off` + 局部断言修复，最终树 50 cycles 与完整
  ASan 复跑稳定；历史 Stage B 候选的间歇性断言在未改动基线 `dab1c711` 也可
  复现（1/50），详见 `v3/docs/PLATFORM_BASELINE.md` §4.3 与
  `/workspace/luajit3/coord/platform_b_logs/`。Stage B 独立 harness 已适配并在
  集成树 `06c69c17` 独立复验 **PASS 167/0**（verifier commit `9424ecf2`，
  `PLATFORM_B_PROOF.md` §8：`LuaJIT 2.1.1798360141` sha
  `5495a9675e73dc22198210f6e52cb9810c55e0bca981a0316e0ce0dfb28b038d`，
  `run.sh` 58×2=116 RC=0、policy 72/0、matrix 60/3/0、crossbuild 4/1/0、
  gate ALL PASS、source integrity PASS、doc_check 0；ASan 未由 verifier 复跑，
  lead `ce48013e` 59×2 PASS 为 context；保留历史候选 `a0032a3f` 164/0 记录）；
  Stage A/C 历史 verifier harness 的断言先于 Stage B
  删除（旧 manifest note、旧 `src/Makefile` SHA、旧“旧后端文件仍存在”检查），
  历史记录见 `PLATFORM_BASELINE.md`；Stage B 实现日志 `coord/platform_b_impl.md`。
- **诚实边界**：obsolete 后端文件已删除且政策拒绝/override 无效；x64-v3/
  ARM64+Crypto/RV64 RVA23 特性/新后端均未实现（`implemented=0`）；x64
  （default/no-FFI/GC64）有当前运行验证；provisional arm64 仅有历史/冻结的 QEMU
  user-mode 运行验证记录，见 §2.18 与 `ARM64_QEMU_VALIDATION.md`；arm64-crypto 新后端未实现，RV64 未构建/
  未验证；QEMU 验证非物理硬件；非 #1092 共识。详见
  `v3/docs/PLATFORM_BASELINE.md` 与 `coord/platform_b_impl.md`。

### 2.17 XI-SSA canonical preload/serialization 工具切片（`v3/core-xi-preload`）

> 这是 M2 之后的**显式工具切片**：**不是 M3 shared JIT，不是自动持久化**。

- **API**：`xi.dump(fn)` 返回 canonical `XIB1` blob 或 `nil, err`；
  `xi.preload(fn, blob)` 校验并附着 sidecar 或返回 `nil, err`。两者均不改变
  M2 `xi.stats()` 计数；`xi.dump` 不附着临时 IR；`xi.preload` 后 `xi.compile(fn)`
  按既有 `reused`/`compiled` 记账。已附着同 blob 幂等，不同 blob 拒绝且保留原 sidecar；
  失败不附着。
- **格式**：48-byte header（magic `XIB1`、format=1、`LXIR_VERSION=3`、payload
  length、CRC-32、`proto_sizebc/kgc`、`numparams/framesize`、flags、64-bit
  原型指纹）+ 无 padding little-endian payload（blocks/insns/phis/phiargs/preds/
  consts/opargs/paramreq；后续 M3 集成升级到 format=2/`LXIR_VERSION=4`，见 §2.14b）。指纹覆盖规范化 bytecode、数值常量、字符串/模板表
  canonical 内容与原型布局元数据（排除 `PROTO_NOJIT`/debug 行信息；模板表哈希
  独立于 `asize`/`hmask`/node 顺序，JIT-patched bytecode 归一化），同形状不同
  常量的函数也会拒绝。
- **校验**：截断/尾随/长度/魔数/版本/flags/CRC/原型元数据/指纹/limits/常量 tag/
  `lj_xi_verify`/编译器 re-lowering provenance 全部检查；结构/校验失败路径释放
  分配且不改变 proto（allocator OOM longjmp 不作恢复承诺）。
- **测试**：`test/v3/xi_ssa_preload.lua` 覆盖确定性、stats 零副作用、M2 op 家族
  roundtrip（算术/分支/RETN/局部表/字符串/upvalue/call/loop）、指纹/元数据拒绝、
  畸形 blob（含重算 CRC 的 payload 变异）、幂等/参数错误/entry fallback/
  `string.dump` 表模板交互、GC/lifecycle stress。工作树远程验证：clean build 0
  warning；default/`-joff` PASS；M0–M2 差分 13410/8442/5262 checks 全 PASS；
  `test/v3/run.sh` **53×2=106 RC=0、0 FAIL**。合并头 `a21c347` 验证：clean build
  `LuaJIT 2.1.1798338591`、0 warning；policy 36/36（当时 Stage A 历史记录）、crossbuild `pass=4 skip=1
  fail=0`、matrix `pass=60 skip=3 fail=0`、doc_check 0 failures（日志
  `/workspace/xp_*.log`）。
- **诚实边界**：不是 M3 XI→trace-IR JIT；`string.dump` 仍不携带 sidecar；
  blob format 1 绑定当前 `LXIR_VERSION`/构建原型指纹，不承诺跨版本/跨架构互换；
  模板表指纹按 canonical 内容计算而非内部表布局，但仍是本构建原型常量绑定；
  初始验证为同构建 x64（M3 升级为 format 2/LXIR_VERSION=4 后适配）；后续 ARM64
  QEMU 下 preload 差分 1131 checks 双模式 PASS（§2.18；dual-number 整数常量指纹
  期望已适配）；仍不宣称跨架构 blob 互换。详见 `v3/docs/XI_SSA_PRELOAD.md`。

### 2.14b 核心进展：XI-SSA M3 窄 JIT 切片（`v3/core-xi-m3`，已合并 + 集成修复）

> M3 是 M0–M2 之后的**窄 JIT 消费切片**：不是完整 LuaJIT 3.0、不是新 VM/替换
> trace JIT、不是零字节码/无 warmup/性能声明；不包含表/字符串/upvalue/调用/
> 分配/侧 trace 的 XI JIT。
>
> **历史基础切片记录（M3；当时计数/验证为历史快照）**：当前 post-M9 权威状态见 §0 顶部；M3 的 909/918/674 等计数保留为当时证据。

- **v4 元数据/verifier**：`src/lj_xi.h`/`lj_xi_lower.c`/`lj_xi_ser.c` 增加
  `XIDefSlot`/`XILoop` 数组、`LXIR_VERSION=4`、`XI_F_JIT_ELIGIBLE`/`XI_LOOP_SIMPLE`；
  lowerer 记录 def→slot 并独立计算 natural loop；verifier 从 bytecode/CFG
  独立重算/校验 defslot 与 loop 元数据；selftest 增加 M3 loop 模板和负向变异；
  preload `XIB1` format 2 序列化/反序列化校验后重算 flags，测试同步更新。
- **JIT API/证据**：新增 `src/lj_xi_jit.c` 并接入 `Makefile`/`Makefile.dep`/
  `ljamalg.c`；`xi.jit.compile(fn)` 返回 wrapper 或 `nil,err`，`xi.jit.stats()`
  独立计数 `compile_attempts/compile_rejections/trace_built/trace_aborts`，
  不污染 M2 `xi.stats()`；在 `lj_record_setup` root `BC_LOOP` 分支直接消费
  已验证 XI IR，经 `lj_ir_set`/`lj_opt_fold`/`lj_snap_add`/`lj_record_stop`
  复用标准 loop 优化/汇编/退出/字节码 patch；禁用 marked proto 的侧 trace。
- **测试/文档**：新增 `test/v3/xi_ssa_m3.lua`、`test/v3/xi_ssa_m3_diff.lua`、
  `v3/docs/XI_SSA_M3.md`；核心远程验证（clean build 0 warning、
  `xi_ssa_m3` default/`-joff` PASS、diff 1912 checks 双模式同 SHA、M0/M1/M2/
  preload PASS）见 `/workspace/luajit3/coord/xi_m3_impl.md`。诚实限制：header
  短条件（`or`/`and` 多块）拒绝；side trace 禁用；`LUAJIT_ENABLE_CHECKHOOK`
  未接入；初始独立验证为 x64 远程验证，后续 ARM64 QEMU 下 M3 差分 918 checks
  双模式 PASS（见 §2.18）。
- **远程验证记录（候选 `ab2999e`，`LuaJIT 2.1.1798345914`，binary SHA-256
  `5426d74c66050b5fbb98404c41f682aa941d06dccfa9ba7c17555619b69a83f0`）**：clean
  build 0 warning；`xi_ssa_m0/m1/m2/preload/m3` 双模式 PASS；四套差分
  13410/8442/5262/1912 checks 双模式 PASS 且 stdout SHA 相同；`test/v3/run.sh`
  55×2=110 RC=0，quick 53×2=106 RC=0；matrix pass=60 skip=3 fail=0；selected
  ASan/UBSan PASSED（1986 existing recoverable UBSan，0 失败）；doc_check
  failures=0。日志 `/tmp/xi_m3_*.log`，实现报告 `coord/xi_m3_impl.md`。
- **合并到 `v3-integ` 后的集成修复**（`1abda7c`,`9d866db`,`a3e7942`,`7beb287`,`81e1a8a`,`6ca03cb`,`c8dc75d`）：
  - preload format 2 适配：`xi_ssa_preload.lua` 的 provenance 测试改为合法数值
    CONST 变异，`xi_ssa_preload_diff.lua` 独立 parser 支持 11 counts + trailing
    defslots/loops；D1/D2 等 1131 checks 保留并通过；
  - `lj_xi_norm_bc()` 统一归一化 JIT-patched bytecode（trace `startins` 或直接
    patch opcode）供 v4 lowering/verifier 使用，修复 hot loop dump/preload
    `missing BC_LOOP`；`xih_norm_bc` 复用之；
  - verifier CFG edge 检查先做目标 block predecessor 范围 bounds check，修复
    malformed payload 下 ASan 捕获的 `lj_xi_verify` OOB read；
  - `lj_xi_ir_equal()` 增加 v4 `ndefslots`/`nloops` 与 packed `XIDefSlot`/`XILoop`
    比较，防止 provenance 漏比元数据；
  - `src/Makefile.dep` 补 `lj_xi_lower.o` 的 `lj_jit.h`/`lj_dispatch.h` 依赖。
- **集成树主代理远程验证（Stage B 前历史快照）**（`luajit3_core`，`LuaJIT 2.1.1798347067`，binary SHA-256
  `895cbbc25e2cbccd072c033b25f4125965bd9ce4283bcc803f825f70aedfece0`）：
  clean build 0 warnings/errors；`test/v3/run.sh` **56×2=112 RC=0**（含 M3 1912、
  preload 1131 checks 双模式）；`xi_ssa_m0/m1/m2/preload/m3` 双模式 PASS；matrix
  **pass=60 skip=3 fail=0**；crossbuild 默认 **pass=4 skip=1 fail=0
  expected_removed=0 expected_unimplemented=0**；`test_platform_policy.sh`
  **70/70**（Stage C 历史记录；Stage B 当前 72/72）；`seed_check.sh`/`test_m0c_loader.sh` PASS；`gate.sh`
  （selfhost+docs）**ALL GATE CHECKS PASSED**；ASan/UBSan selector **57 文件×2=114**
  **ASAN/UBSAN CHECKS PASSED**（0 ASan/LSan，既有 recover-mode UBSan 容忍）；
  doc_check failures=0；日志 `/workspace/luajit3/coord/xi_m3_integ_*.log`。
- **独立 M3 验证（`v3/core-xi-m3-verify`，`f1878865`，合并 `860b6df`）**：
  verifier 在独占远程 workspace `luajit3_verify_xi_m3` 独立验证（x64 Docker，
  串行 `flock` + `timeout`，无本地构建/无 push/无 CNB）。
  - 原候选 `ea27d32`（epoch `1798346064`）：**FAIL**。候选自带测试通过，但
    独立探针发现：(a) 重算 CRC 的 forged numeric CONST payload 被 `xi.preload`
    接受并产生错误结果（缺少 re-lowering provenance）；(b) 普通 JIT patch
    `BC_LOOP`→`BC_JLOOP` 后 `xi.dump` 报 `missing BC_LOOP for natural loop`
    （原始 bytecode 未归一化）；(c) 源码审计发现 verifier CFG 边检查未先做目标
    block predecessor 范围 bounds check。三项已分别在集成树修复
    （`6ca03cb`/`1abda7c`/`9d866db`、`a3e7942`、`7beb287`）并独立复测。
  - 集成树 `a616018`（epoch `1798347422`，`LuaJIT 2.1.1798347422`，binary
    SHA-256 `2c887b9c7e827e0c4e30f469bc12692930cbb05bc0b2daa3e5428d2144e24dda`）：
    **PASS**。clean build 0 warnings；独立 `test/v3/xi_ssa_m3_diff.lua`（verifier
    重写并已合并，当前树即为该 909-check 独立 harness）**909 checks / 0 fail**
    default+`-joff` 同 stdout；`v3/verify_m3/trace_audit.lua` **674 checks / 0 fail**
    （zero-trip 无 root trace、单个 XI `trace_built`、单个 `BC_LOOP`→`BC_JLOOP`
    patch site、trace IR 仅 `IR_LOOP`/numeric SLOAD/算术/比较 guard/PHI、有效
    mcode/snapshot、guard exits 无侧 trace/new XI trace/abort、flush/off/on/GC/
    dump/loadstring/deep-stack 生命周期）；M0/M1/M2/preload 双模式 PASS
    （13410/8442/5262/1131 checks）；full `test/v3/run.sh` 56×2=112 RC=0；
    `doc_check.sh` failures=0；ASan/UBSan selector 57 文件×2 PASS
    （`V3_ASAN_SKIP_SELFHOST=1`，recover-mode UBSan 2069 行既有诊断容忍，0 ASan）。
  - 诚实限制：M3 独立验证当时为 x64 remote only；后续 ARM64 QEMU 下 M3 diff
    918 checks 双模式 PASS（§2.18）；未独立重跑 selfhost gate；未测
    `LUAJIT_ENABLE_CHECKHOOK`；trace authenticity 证据为源码审计 + `jit.util`
    运行时检查，非形式化 C 等价证明；M3 仍 closed numeric-loop 子集，无性能/
    零 warmup/零字节码声明。报告 `coord/xi_m3_track.md`，proof
    `v3/docs/XI_SSA_M3_PROOF.md`，日志 `coord/xi_m3_verify_logs/`。
- **最终集成树主代理复验**（`bdc05f97`，`LuaJIT 2.1.1798349057`，binary
  SHA-256 `0d146412e7c6e6a3337400ff73c4812be423c61c74db52bf663a1c316f2b448d`）：
  clean build 0 warnings/errors；full `test/v3/run.sh` RC=0（56×2=112，含
  `xi_ssa_m3_diff` 909 checks 双模式同 stdout SHA-256
  `b9b73c1635fc99af893f731d46b04647e49324a5ad62f0187728030c6242724f`）；
  `v3/verify_m3/trace_audit.lua` 674 checks / 0 fail；`doc_check.sh` failures=0。
  日志 `/workspace/luajit3/coord/xi_m3_final_integ_{run,extra}.log`。

### 2.14c 核心进展：XI-SSA M4 只读表加载 JIT 切片（`v3/core-xi-m4` + `v3/core-xi-m4-verify`，已合并与独立验证）

> M4 是 M3 closed numeric-loop JIT 的最小读表扩展：仍是同一个 verified v4
> sidecar/同一标准 trace 状态机/optimizer/assembler/snapshot 路径，不是新 VM、
> 不是完整 LuaJIT 3.0、不做性能/零 warmup/零字节码声明；不包含 stores/
> allocations/calls/upvalues/globals/metamethod trace ops/side traces。
>
> **历史基础切片记录（M4；当时计数/验证为历史快照）**：当前 post-M9 权威状态见 §0 顶部；下文的 58×2/116、2046/1343/69 等数字保留为当时证据。

- **eligibility/verifier**：`xi_compute_eligibility` 允许 loop 外 `PREQ_TAB`
  param 或 pre-loop `MOV` alias 作为 table base（单 scalar slot、无 metatable），
  接受 `TGETS` string const、`TGETB` 0..255、`TGETV` numeric const/outside
  numeric scalar/header PHI key；load 结果仅可被 numeric arithmetic/ordered
  compare/header numeric data 消费（并经 MOV 临时传播），禁止作为 base/PHI/
  loop-carried/store/call arg/outside def；保留独立 verifier 重算 paramreq/
  defslots/loops/eligibility，新增 M4 known-good table-loop selftest 模板与
  base/key/result/slot/key-range/paramreq 负向变异。
- **builder**：`lj_xi_jit.c` 增加 scratch per-def kind 映射、typed
  `xi_load_slot`（`IRT_NUM`/`IRT_TAB` + SLOAD typecheck）、table base SLOAD
  实际 TValue/slot 跟踪、metatable-null `FLOAD TAB_META` + `IRTG(IR_EQ,
  IRT_TAB, null)` guard、`xi_emit_table_read` 在 table instruction `srcpc`
  设 `J->pc`/`lj_snap_add` 后调用官方 raw `lj_record_idx(J,&ix)`（`idxchain=0`），
  `int` load 转 numeric 用于算术同时保留原始 slot TRef 供 snapshots，非数字
  load/key 用 `LJ_TRERR_BADTYPE` clean abort。保留 `lj_record_stop(J,
  LJ_TRLINK_LOOP, traceno)`、side/non-loop root blocking、stats 隔离、
  wrapper 行为与 M2 stats 不变。
- **测试/文档**：新增 `test/v3/xi_ssa_m4.lua`（默认/`-joff` PASS；覆盖 API/
  stats 隔离、接受/拒绝 shape 与 M4 messages、`jit.util` trace IR/mcode/
  snapshot/patch/side-trace 证据、表差分/错误精确性、metatable guard/deopt/
  progress/line hooks、clean abort、preload/forge/line mutation、flush/off/on/
  GC/dump/deep/wide frame）；`test/v3/xi_ssa_m3.lua` 更新 M4 messages；
  `v3/docs/XI_SSA_M4.md` 新增；`XI_SSA_M3.md`/`XI_SSA_PRELOAD.md`/README/
  `CI_GATE.md`/`V3_DESIGN.md`/`v3/scripts/README.md`/根 README 同步计数与边界；
  `v3/scripts/doc_check.sh` 增加 M4 doc/过期 message 扫描与 Stage B stale-doc
  guards；集成前不修改 verifier-owned
  `test/v3/xi_ssa_m3_diff.lua`/`XI_SSA_M3_PROOF.md`/`XI_SSA_PRELOAD_PROOF.md`/
  `v3/verify_m3/*`/`verify_platform_c.sh`。独立 verifier 分支 `9ccbe1e3` 已合并
  （merge `e536eae3`）并接管 `test/v3/xi_ssa_m4_diff.lua`（2046 checks 双模式
  同 stdout SHA-256 `0c76a3c71e04c975396921fca2bc1a182bc3c4f9b9b5a44837a38cfed141c0fc`）、
  更新 `test/v3/xi_ssa_m3_diff.lua`（918 checks，移除 12 个旧 M3 message 期望）、
  新增 `v3/verify_m4/`（trace audit 1343 checks + source/docs audit 69 checks）
  与 `XI_SSA_M4_PROOF.md`；M4 集成树历史计数为 `test/v3` 58×2=116（xi 12；quick
  56×2=112）、ASan selector 59 文件×2=118；历史 M5 候选 + verifier 合并树（含 `xi_ssa_m5.lua` 与 `xi_ssa_m5_diff.lua`）真实计数为 `test/v3` 60×2=120（xi 14；quick 58×2=116）、ASan selector 61 文件×2=122；历史已验 M6 candidate + verifier 合并树（新增 `xi_ssa_m6.lua` 与 `xi_ssa_m6_diff.lua`）为 `test/v3` 62×2=124（xi 16；quick 60×2=120）、ASan selector 63 文件×2=126。
- **远程验证与边界**：required clean sync + clean build RC=0（0 warnings/errors，
  `LuaJIT 2.1.1798349186`，`src/luajit` SHA-256
  `e9804829b4d506bdb3b90db23d5af4b0c82f1e2738016de8f6b6eb33c939efd5`）；
  `_verify_selftest()==true`，M0/M1/M2/preload/M3/M4/M4-diff default/`-joff`
  PASS，旧差分 13410/8442/5262/1131 checks 双模式同 stdout；新实现自有
  `xi_ssa_m4_diff` 249 checks 双模式同 stdout SHA-256
  `db6b9096a41a4a328da08dbafb18a7c0b6cf42f4a4a1a0d9ea68833e14439ac9`；
  M4/M3 各 50 cycles×双模式（200 次）及最终 10 cycles×双模式全 PASS，证实
  helper `jit.off` + 局部 trace 检查消除 1/20 计数 flake；完整树 `run.sh` 唯一
  失败为未修改的历史 verifier-owned `xi_ssa_m3_diff.lua` 旧 M3 message 期望
  （909 checks/12 failures 双模式），移出该远程文件后其余 `57×2=114` 完整调用
  RC=0、quick `55×2=110` RC=0；`matrix` 60/3/0、platform policy 70/70、seed、
  `doc_check`（真实 58/12/quick56/116、ASan59/118）均 PASS；`gate.sh` 除 stale
  m3diff 外全 PASS（含 selfhost 与 doc_check，RC=1 仅 stale m3diff）；ASan 移出
  stale 后 58 文件×2=116 调用 `ASAN/UBSAN CHECKS PASSED`（0 ASan/LSan，2101
  行既有 recover-mode UBSan 诊断容忍）。最终记录见
  `/workspace/luajit3/coord/xi_m4_impl.md` 与 `coord/xi_m4_logs/`；本切片仍是
  closed read-only-table numeric loop 子集，M4 候选独立验证当时为 x64 remote only；
  后续 ARM64 QEMU 下 M4 diff 2046 checks 双模式 PASS（§2.18）；无性能/零 warmup/
  零字节码/full 3.0/新 ARM64 baseline 后端声明。
- **独立验证与最终集成树验证**：候选 `7b0264f5` 独立验证 PASS（clean build
  0 warnings/errors，binary SHA-256
  `e9804829b4d506bdb3b90db23d5af4b0c82f1e2738016de8f6b6eb33c939efd5`；
  M4 2046 checks 双模式同 stdout、M3 918 checks、trace audit 1343/0、
  source/docs audit 69、完整 `run.sh` 116 调用、policy 70/0、matrix 60/3/0、
  ASan 59×2 PASS；`XI_SSA_M4_PROOF.md`）。集成树（Stage B + M4 impl/verify +
  audit 修复 `ce48013e`）lead 远程 clean build 0 warnings/errors
  （`LuaJIT 2.1.1798359117`，binary SHA-256
  `77b9f53e3fc8074dff78aa89316a14f30cfd5141840a38e20f4b67b4214b10b3`）：
  `test/v3/run.sh` **58×2=116 RC=0**（M0/M1/M2/preload/M3/M4 差分
  13410/8442/5262/1131/918/2046 checks 全 PASS）；`verify_m4/trace_audit.lua`
  1343/0；`doc_check.sh` failures=0；`test_platform_policy.sh` 72/0；
  `matrix.sh` 60/3/0；`crossbuild.sh` 4/1/0；`seed_check.sh` 与
  `test_m0c_loader.sh` PASS；`gate.sh`（selfhost+docs）ALL GATE CHECKS PASSED；
  ASan/UBSan 59×2=118 PASS（0 ASan/LSan，2151 行 recover-mode UBSan 容忍，
  `V3_ASAN_SKIP_SELFHOST=1`）。集成树 `ce48013e` 独立复验 **PASS**（verifier
  commit `e706203e`，`XI_SSA_M4_PROOF.md`：M4 2046 checks、M3 918 checks、
  trace audit 1343、source/docs audit 69、full `run.sh` 116 调用 RC=0、
  doc_check failures=0；source/docs audit 使用集成哈希期望的临时远端副本，
  提交的 candidate script 未变）；日志 `/workspace/luajit3/coord/xi_m4_integ_*.log`。
  边界同实现：closed read-only-table numeric loop 子集，集成树独立验证为 x64；
  后续 ARM64 QEMU 下 M4 diff 2046 checks 双模式 PASS（§2.18）；无性能/零 warmup/
  零字节码/full 3.0/新 ARM64 baseline 后端声明。

### 2.18 ARM64 QEMU 运行期验证与修复（`v3/qemu-arm64-runtime`；历史/冻结记录）

> **Historical/frozen snapshot（历史/冻结记录；非当前 x64 核心能力，x64-first 期间不推进）**：
> 这是对 Stage B 保留的现有 provisional arm64 后端（`src/vm_arm64.dasc`）的
> **运行期正确性验证**；不是 `arm64-crypto` 新 baseline 后端实现，不是物理 ARM64
> 硬件验证，也不是 RV64 验证。全部构建/运行在远程构建机 Docker 容器
> `lj3-qemu-arm64`（`owbuild-builder:bookworm` + `qemu-user-static` +
> `gcc-aarch64-linux-gnu`/`libc6-dev-arm64-cross`）内串行执行，远端命令内嵌
> `timeout`，外部用共享 `flock`。

- **构建**：干净同步（无旧构建物/旧测试文件）后以 `.relver=1798360813` 串行
  `make clean` + `make BUILDMODE=static TARGET_SYS=Linux HOST_CC=gcc
  CROSS=aarch64-linux-gnu- TARGET_STRIP=:`；ARM64 clean build RC=0、0 warnings/
  0 errors，`LuaJIT 2.1.1798360813`，AArch64 ELF SHA-256
  `058dc859edcf4edee2d8080d12363335666a9fb0d42dd86dd356435ff4cda5dd`（未 strip）。
- **QEMU 全量测试**：`qemu-aarch64-static -L /usr/aarch64-linux-gnu` wrapper，
  `LUAJIT=/tmp/qemu-luajit bash test/v3/run.sh`：**58 scripts ×2 = 116 calls
  RC=0、0 FAIL**；M0/M1/M2/preload/M3/M4 差分 13410/8442/5262/1131/918/2046
  checks 双模式全 PASS；包含 `ctfe_core.lua`（hook/JIT/compound 路径）、
  `gc_matrix.lua`、FFI bitop/128 位、serializer 与全部 XI 测试。
- **交叉构建**：在安装交叉工具链的环境下 `crossbuild.sh` 为
  **pass=4 skip=0 fail=0**（x64 全量+smoke；ARM64 full cross + QEMU smoke PASS）；
  无交叉工具链时仍保持诚实的 `pass=4 skip=1 fail=0`（ARM64 full SKIP、静态
  dasc/buildvm PASS）。
- **同树 x64 回归**：在容器内用同一源树副本做 x64 clean build（同 `.relver`），
  0 warnings/0 errors、`LuaJIT 2.1.1798360813`、SHA-256
  `c60c2d1c4b587f4943f285be1efef0b8fd77d47c8f863559fd90ed583f856331`；
  `test/v3/run.sh` **116/116 RC=0**、差分计数一致。
- **修复的 ARM64 缺陷**（代码/测试修复提交 `f6fbcfe1`，仅改 7 个文件）：
  1. `src/lj_dispatch.c`/`src/lj_dispatch.h`：`BC_IDIV`/`BC_COMPOUND`/`BC_VARGT`
     追加在 `BC_FUNCF` 后但属 normal opcode；修复 `GG_LEN_SDISP` 为 `BC__MAX`、
     初始化/更新循环及 call-hook 区间拆分，避免 call hook + extended opcode
     错分派/崩溃。
  2. `src/vm_arm64.dasc`：trace-exit 的 ins-hook/hotcall 普通分派路径使用过期
     `TMP1` 静态槽地址，导致 JIT + debug hook（如 CTFE/count hook）崩溃；在
     header 检查前计算 `TMP1 = GL + (INS & 0xff)<<3` 并修正静态 dispatch 装载。
  3. `src/lj_meta.c`：ARM64 `LJ_DUALNUM=1` 下 FFI bitop 的 Lua number 操作数
     改用 `numberVnum()`，修复 `uint64_t` shift 等错误结果。
  4. `src/lj_xi.c`：`#if LJ_DUALNUM` 下 XI ADD/SUB/MUL/MOD 保留整数快路径
     （含 `lj_vm_modi` 同语义 floor mod、int32 溢出回退 double）与 UNM 特例；
     后续只读审计发现 integral `XI_C_NUM` 常量仍被统一物化为 double，导致
     整数变量与整型常量混合运算（如 `a * -1`）符号零/子类型与 VM 不一致，
     已由 follow-up `978b810b` 在 dual-number 下按 parser/proto 归一化规则
     将 int32 常量物化为 int TValue（排除 `+-0`），并在
     `test/v3/xi_ssa_m0.lua` 增加整数/常量混合差分测试；ARM64 QEMU 在
     epoch `1798368240` 重新 clean build（0 warnings/errors、`LuaJIT
     2.1.1798368240`、sha `94fbf6be…3e46`）+ `run.sh` 116/116 RC=0、M0/M1/
     M2/preload/M3/M4 差分 13410/8442/5262/1131/918/2046 双模式 PASS
     （`qemu_arm64_91_audit_fix_build.log`/`92_audit_fix_runsh.log`）；x64
     单数模式不变。
  5. `test/v3/serializer_buffer.lua`/`test/v3/xi_ssa_preload_diff.lua`：按
     `jit.arch == "arm64"` 适配 dual-number `SER_TAG_INT` 与原型指纹 tag 3/int32
     期望；生产 serializer/format 未改。
- **最终整树复核（lead，文档/harness 更新后）**：x64 clean build 0 warnings/errors
  （epoch `1798365774`，`LuaJIT 2.1.1798365774`，sha `297b0e68…36e64`）、
  `test/v3/run.sh` 116/116 RC=0、`verify_m4/trace_audit.lua` 1343/0、integrated-hash
  M4 source/docs audit 69/0、`doc_check.sh` 0、policy 72/0、`crossbuild.sh` 交叉工具链
  下 4/0；阶段 B harness `verify_platform_b.sh`（文档诚实性检查已按 ARM64 QEMU 事实
  更新，不放松技术检查）在干净一次性 base 容器中复跑 **pass=167 fail=0**（含 clean
  build、run.sh 116、matrix 60/3/0、crossbuild 4/1/0、doc_check 0、gate selfhost+v3
  PASS）。日志 `qemu_arm64_88_x64_final_checks.log`/`qemu_arm64_89_verifyb_x64.log`；
  该复核为 lead 使用 verifier harness 执行，历史独立 integrated 证明仍见
  `PLATFORM_B_PROOF.md` §8。
- **后续只读审计修复（`v3/qemu-arm64-audit-fix`，`978b810b` + docs/scripts）**：
  修复 XI dual-number 整型常量物化（见上 item 4；此前临时副本 integrated-hash
  source/docs audit 69/0 运行早于该 `src/lj_xi.c` 改动，未在该 follow-up 后重跑，
  已在该文档与 `coord/audit_arm64_post_qemu.md` 明示；follow-up 由 clean build、
  全量 run.sh 与全部差分覆盖）；修正 `ARM64_QEMU_VALIDATION.md`
  中 dispatch layout 变更表述与 `verify_platform_b.sh` epoch 覆盖说明；`doc_check.sh`
  新增 `ARM64_QEMU_VALIDATION.md`/`ROUTE_REVIEW.md` 必需文档检查及非 proof 文档
  的过期“无 ARM64/RV64 runtime validation”声明扫描。该 follow-up 树（源码/测试
  `978b810b`）以 `.relver=1798368240`/`SOURCE_DATE_EPOCH=1798368240`/
  `V3_VERIFY_EXPECT_EPOCH=1798368240` 在干净一次性 base 容器复跑 verifier harness
  **pass=167 fail=0**（clean x64 build 0 warnings/errors、`LuaJIT 2.1.1798368240`、
  binary sha `2cbe3c1b…295d`、`run.sh` 116/116、policy 72/0、matrix 60/3/0、
  crossbuild 4/1/0、doc_check 0、gate PASS；`qemu_arm64_93_audit_fix_verifyb_x64.log`；
  `lj3-qemu-arm64-fix` 已清理，`qemu_arm64_94_audit_fix_cleanup.log`）。历史独立
  integrated 证明（`PLATFORM_B_PROOF.md` §8）保持原记录；harness 默认 epoch
  `1798360141` 仍对应 `06c69c17` 快照。
- **诚实限制**：QEMU user-mode 非物理 ARM64 硬件；ARM64 QEMU 未跑 ASan/UBSan；
  `LUAJIT_ENABLE_CHECKHOOK`/strict zero-UB 未测；仅现有 provisional arm64 后端，
  `arm64-crypto` 仍 `implemented=0` 且无 CPU feature detection/codegen；RV64 未构建/
  未验证仍 `EXPECTED-UNIMPLEMENTED`；M0–M4 仍为各自 closed 子集，非完整 #1092；
  QEMU 验证由主代理执行、未形成每提交自动 CI 矩阵。详细记录、命令、日志路径、
  清理协议见 `v3/docs/ARM64_QEMU_VALIDATION.md`；`PLATFORM_B_PROOF.md`/
  `XI_SSA_M3_PROOF.md`/`XI_SSA_M4_PROOF.md` 保留各自当时 x64 验证范围的历史记录。

### 2.15 核心进展：Selfhost standalone seed M0b 通用 VM 引擎（`v3/core-seed-m0b`）

> M0b 是 M0a 之上的第二个垂直切片：**不是官方 LuaJIT 字节码 VM、自举固定点或 `dasc` 淘汰**。

- **通用引擎 + 数据分离**：`v3/seed/vm_engine.c` 编译一次、通用 switch 分发执行
  `VmProgram` 数据（`v3/seed/vm_guest.h`：protos/blocks/instrs/PHIs/consts/strings/
  callargs/retvals/closures）；构建期 `ssa2c.lua` 由宿主 LuaJIT+`v3/selfhost` 编译
  guest IR 并只生成确定性数据表 `generated_guest.c`（无 per-guest goto/函数体 C）；
  不同 guest 只改数据，引擎/CLI 归一化反汇编相同（验证者测 9 custom guests + 默认/
  alternate = 10 组数据，相同 `.text` size `0x6f1f`）。
- **语义/GC**：多函数、显式 `GuestFrame` 调用帧（cap 256）、PHI、0/1/2+ 返回
  （`KTuple`/retvals）、闭包/`KCell` 可变 upvalue、递归、表/字符串/数值/len/concat/
  compare/unary；kernel 新增 `FUNC/CELL/TUPLE` 对象、mark/sweep、显式 per-frame root
  slot 与常量池 roots；stress 强制每次分配 GC，正常/stress `live_objects=live_bytes=
  root_frames=0`。拒绝 TAILCALL/TCO、numeric for/TONUM、POW、IDIV/bitwise、varargs、
  globals、SETLISTM；CONCAT 仅字符串；recursion cap 256（n=254 匹配 stock，n>=255
  干净 `guest call depth exceeded (limit 256)`，与 stock 深递归不同）；OOM/type 错误
  进程级 exit 2；无外部 IR loader（编译内置信任数据）。
- **独立验证**：`v3/seed/verify_m0b/verify_m0b.sh` 独立生成 9 custom guests、源审计、
  链接/符号/strings/干净环境/strace、差分 35 默认 + 121 custom 向量与 stock `-joff`/
  JIT、GC stress/repeat、深浅递归边界、ASan/UBSan/LSan、负例；**checks=366 failures=0**，
  **H-T1–H-T8 全 PASS**；默认 ELF 65,536 B SHA-256
  `b45403e345393c9b921d39c9908733af37058c0f43b5d73d320e167a6275182f`；`ldd`/`readelf -d`
  仅 libc，无 host LuaJIT 符号/dlopen/spawn；主代理合并头 `ab73b35` 复跑
  `verify_m0b.sh` 亦 **checks=366 failures=0**。
- **历史 M0a** 归档于 `v3/seed/m0a_legacy/` 与 `v3/seed/verify/`（旧 `verify_seed.sh`
  只针对 base `e6e9477` 的 specialized CFG 快照，不在当前 M0b 默认树上运行）。

### 2.18 核心进展：Selfhost standalone seed M0c 外部序列化 `VmProgram` loader（`v3/core-seed-m0c`）

> M0c 是 M0b 之上的**可选外部程序文件加载器**：**不是官方 LuaJIT 字节码 VM、
> 自举固定点或 `dasc` 淘汰**；默认 M0b 编译内置数据路线保持不变。

- **可选边界**：无 `--program` 时 `lj3_seed` 仍只执行编译进 `generated_guest.c` 的
  `VmProgram`（默认输出/统计/压力/重复/负例行为不变；主 guest 生成 C 仍 13,046 字节
  SHA-256 `6c301830...aec2f5`）；加 `--program FILE`（别名 `--load-program`）时由
  `v3/seed/vm_loader.{h,c}` 在创建 kernel 状态/执行前解码并验证文件，再由同一通用
  `vm_engine.c`/kernel 执行。`--dump-ir --program FILE`、`--stress`/`--repeat`/
  `--gc-stats` 均支持，加载/校验错误统一 exit 2、stderr 单条
  `lj3_seed: program error: ...`、无 stdout/无执行。
- **确定性 `LJ3VM` v1 格式**：64 字节头（8 字节 magic `LJ3VM\0\0\0`、format
  version、program version、header size 272、flags=0、精确 total_size、整文件
  CRC-32（checksum 字段置零计算）、entry_proto、精确 max_phis、section_count=13、
  保留字段=0）+ 13×16 字节 section 表（offset/byte_length/count/reserved=0）+ 固定
  顺序紧凑 section（protos/consts/blocks/instrs/phis/phiargs/terms/params/callargs/
  retvals/closuresrcs/strdata/childids），无主机指针/padding；`VmConst` 线上 20 字节
  （kind u32 + num_bits u64 LE + str_off/str_len u32）。加载器强制 section 连续无
  空隙/重叠/尾随、count×elem==byte_length、文件<=16 MiB 及各表上限。
- **不变量/不可信输入校验**：magic/version/header/flags/reserved/size/CRC/section
  布局；entry proto（`nupvals=0`、`nparams=1`）；每个 proto/block/PHI/instr/term
  slice 规范且无未引用/尾随项；常量 kind/未用字段规范/字符串 slice；参数与目标值
  id（可写 >nconst）及源值 id（1..nvalues）；block 0 无 PHI、PHI pred 范围/去重；
  仅 M0b 子集 opcode 且操作数/未用字段/slice/upvalue/CLOSURE child/源/参数/返回
  规范；`max_phis` 精确；未知/不支持 opcode 与畸形记录在加载期拒绝，不进入执行。
  Loader 元数据用 libc `malloc/calloc` 独立拥有并在成功/所有失败路径
  `lj3_seed_vm_program_free` 释放（非 kernel GC 对象、不计入 `KStats`；kernel
  `KVal`/GC/roots 记账与 M0b 相同，运行后 live/roots=0）。
- **生成/构建/测试**：`ssa2c.lua` 增加 `--prog <out>` 与 `.vmprog`/`.lj3vm` 输出
  （保留原 C/meta 接口与字节；原子写、失败清理所有输出）；`seed_build.sh` 支持
  `SEED_PROG`，Makefile 支持 `PROG`；新增 `v3/seed/test_m0c_loader.sh` +
  `vmprog_test_tool.lua`（host LuaJIT 仅构建期测试工具）及
  `v3/scripts/seed_check.sh` 的 M0c 组：确定性程序字节、默认/alternate/自定义
  simple/multi/closure/depth 的 compiled-in vs loaded vs stock、`--dump-ir`/stats/
  stress/repeat、34 类 malformed/truncated/corrupt/未知版本/越界拒绝、clean-env/
  strace/ELF/linkage/source audit、`SEED_REGEN=0`/repro/失败清理、ASan/UBSan/LSan
  loaded+malformed。远程 `SEED_CHECK_ASAN=1 seed_check.sh` 35 PASS 组/0 FAIL
  （`CHECK_RC=0`），默认 program 6,598 B SHA-256
  `7c724c5a...802a1fef`，alternate program 3,509 B SHA-256
  `a1f428e7...d6776b94`，ELF 78,560 B SHA-256
  `b52745c0...c15a95e`，ASan ELF 1,157,544 B SHA-256
  `4300d901...13e5da9c`；日志副本见本地
  `/workspace/luajit3/coord/seed_m0c_{check,host_build,evidence,doc_check}.*`。
- **诚实边界**：M0c 仅是本 seed 窄 IR 子集的可选外部 `VmProgram` 文件 loader，
  不是官方 LuaJIT 字节码 loader/VM、不是自举固定点、不是通用不可信代码沙箱；
  构建期仍需宿主 LuaJIT generator/verifier/oracle，默认内置 M0b 路线未移除/未回归；
  x86-64 Linux、256 帧递归上限、STW GC（无增量/写屏障/弱表/finalizer）、kernel
  OOM/type 错误进程级 exit 2 等 M0b 限制不变；CRC-32 仅完整性非认证。详见
  `v3/docs/SELFHOST_SEED_M0C.md`。

### 2.13 核心进展：Selfhost standalone seed M0a（历史/归档，`v3/core-seed-m0`）

> M0a 是真实独立 ELF 的**垂直切片**：**不是完整 selfhost VM/自举固定点，也未淘汰 `dasc`**。

- **自有 kernel**：`v3/kernel/` 实现最小 ABI、malloc 记账、mark-sweep GC（显式
  `KFrame` roots 链 + 临时 root scope）、不可变字符串、原始表（正整型数组键 + 字符串
  哈希键）与操作；最终二进制不包含/链接宿主 LuaJIT 头、`GCproto`/GC/对象或 `lua_*`/
  `lj_*` 运行时。
- **构建期生成**：`v3/seed/ssa2c.lua` 由宿主 LuaJIT 在构建期加载 `v3/selfhost`
  compiler/IR/verifier，将 `v3/seed/guest.lua` 编译为 CFG-SSA 并生成确定性
  `generated_seed.c`（无时间戳/路径，原子写入，畸形/不支持输入干净拒绝并清理旧产物）；
  generated C 不提交，由 `SEED_REGEN=1` 重建，`SEED_REGEN=0` 可仅用 C compiler 重建。
  guest 每轮分配表/字符串并读写，驱动 kernel GC 与 roots。
- **独立验证**：`v3/seed/verify/verify_seed.sh` 独立 oracle/custom guests/链接审计/
  strace/差分/GC stress/ASan/UBSan/LSan/负例/确定性重建，**checks=144 failures=0**，
  **H-S1–H-S8 全 PASS**；ELF 31,264 bytes SHA-256
  `e91c4b2d7117dc21c1052dcdef02d651e40c830c90a1c360672e5b4dbcdc64a7`，`readelf -d`
  仅 `libc.so.6`，无宿主 LuaJIT 符号/dlopen/spawn/字符串；空目录 `env -i
  PATH=/nonexistent` 运行一致；33 默认向量 + 42 custom-guest 向量与 stock `-joff`
  精确匹配；GC stress `live_objects=0/live_bytes=0`；ASan/UBSan/LSan 干净；主代理
  合并头 `a59ea36` 独立重跑亦为 `checks=144 failures=0`。
- **诚实边界**：单函数/单参数/单返回的生成式 CFG 子集（无 calls/closures/globals/
  varargs/for/multret/coroutine/io/os/ffi/pcall 完整语义/`^`/`//`/bitwise）；构建期
  仍需宿主 LuaJIT generator/oracle；非官方字节码 VM/固定点 seed；x86-64 Linux only；
  stop-the-world GC 无 write barrier/weak/finalizer；runtime error 进程级 exit 2；
  极端 `%.14g` 边界不声明 bit-for-bit；`dasc` 路径未淘汰。详见
  `v3/docs/SELFHOST_SEED_M0.md` 与 `v3/docs/SELFHOST_SEED_M0_PROOF.md`。

### 2.10 工程化 / 可移植 CI / 交叉架构验证
- `v3/scripts/gate.sh` 去除硬编码 arena，支持 `LUAJIT_ARENA`、自动探测、显式
  `V3_BENCH_DIR`/`V3_TESTS_DIR`；缺失外部套件明确 SKIP（`V3_STRICT_EXTERNAL=1` 失败）；
  保留串行/timeout/输出校验；支持 `V3_CHECK_LJ2/LJ3/51/SELFHOST/PERF/BENCH/
  INTERNAL_BENCH/DOCS`；`test/v3` 确定性输出默认/`-joff` 逐字节比较（排除
  `pattern_redos` 与 2 个内部基准）；子进程 JIT 模式传播并断言（`2d0e9c8`）。
- `ci.sh`（build+gate，`V3_QUICK=1` 等）、`asan.sh`（独立 static ASan+UBSan 构建与扩展
  测试选择/selfhost；记录既有 UBSan 告警，默认容忍；LeakSanitizer 默认关闭，
  `ASAN_DETECT_LEAKS=1` 开启）、`matrix.sh`（独立副本 `default`/`noffi`/`gc64`、
  `.relver` 数值化/版本检查/运行时 FFI+GC64 smoke/定向测试）、`crossbuild.sh`
  （Stage B 默认 `x64 arm64`；obsolete=`EXPECTED-REMOVED`、rv64=`EXPECTED-UNIMPLEMENTED`，`LUAJIT_ALLOW_OBSOLETE_TARGET` 无效；
  x64 本机、其他 arch 静态 VM 生成；真实源码错误 FAIL；缺工具链/QEMU 显式 SKIP）、
  `doc_check.sh`（必需文档 + 过期声明扫描，当前 0 failures）、
  `.github/workflows/v3.yml`（6 jobs：x86_64-gate/arena-bench/platform-policy/
  cross-arch/build-matrix/sanitizer）、`CI_GATE.md`、`v3/scripts/README.md`。
- 构建/复现修复（`876b003`/`cccecc1`）：隔离副本物化数值 `.relver`（`SOURCE_DATE_EPOCH`/
  `git show -s --format=%ct`/numeric `.relver`）并检查构建日志/`-v` 无 ROLLING；
  `Makefile.dep` 手工补齐 `lib_jit.o`/`lj_gc.o`/`lj_ir.o`/`lj_trace.o` 缺失直接
  include（**未运行 `make depend`**，仍手工维护）；`host/buildvm_arch.h` 依赖
  `dynasm.lua`/`dasm_*.h`、`luajit.h` 依赖 `genversion.lua`；no-FFI `lj_meta.c`
  bitop 元方法 fall-through 修复（Stage B 已移除 obsolete ARM32 padding 分支）。
- 历史集成树验证结果快照（主代理在 Docker builder 内串行执行；当前 M9 见 §0 与本节 M9 lead 复核；日志
  `/workspace/luajit3/{gate_final2,matrix_final2,crossbuild_final2,asan_final2}.log`）：
  - `crossbuild.sh` 历史全目标 **pass=14 skip=5 fail=0**（已被政策切换取代；
    当前 Stage B 默认 `x64 arm64` 见 §2.16）。
  - `matrix.sh` **pass=60 skip=3 fail=0**（default/noffi/gc64；arena smoke SKIP；M1 合并后重跑）。
  - `asan.sh`（`ASAN_DETECT_LEAKS=0`，CI 口径 `V3_ASAN_SKIP_SELFHOST=1`）：
    历史 46 脚本树 95 个 PASS、1467 行既有 recover-mode UBSan；M0 树 49 文件×2 =
    99 PASS；M1 树 `54b0b74` 51 文件×2 模式 = 103 PASS、1752 行既有 core
    recover-mode UBSan；M2 树 `06c3c99` 53 文件×2 模式 = 106 PASS、1851 行既有 core
    recover-mode UBSan、6 个 xi 测试日志 `lj_xi*` 0 条；**历史 Preload 合并树（合并头
    `a21c347`）54 文件×2 模式 = 108 PASS、1918 行既有 core recover-mode UBSan、
    7 个 xi 测试日志零 `lj_xi*`**，无 ASan/LSan 错误，
    **ASAN/UBSAN CHECKS PASSED**（54 文件×2 = 108 PASS、1918 行既有 recover-mode
    UBSan）；历史 Preload 修复树（当时）ASan selector
    静态计数 55 文件×2 = 110 次调用（含 8 个 xi 测试）；历史 M9 merged integration 树 ASan
    selector 为 69 文件×2=138（历史 CP5 M10 S1 为 72 文件×2=144；历史 M11-S1 为 74 文件×2=148；当前 M12-S2 为 80 文件×2=160；历史 M12-S1 为 78 文件×2=156；历史 M11-S2 为 76 文件×2=152；历史 post-M9 fix 为 71 文件×2=142）（历史 M8 合并树为 67 文件×2=134；见 §0 顶部与本节文件计数），本轮 docs pass 未重跑构建/测试；
    排除 2 个 exact child-stdio 测试
    （`global_plus_cli.lua`/`global_plus_linter.lua`）。
  - **M1 当前树最终远程验证**（`54b0b74`，`LuaJIT 2.1.1798312431`）：clean build 0
    warning；`xi_ssa_m0/m1/diff/m1_diff` 双模式全 PASS；`test/v3/run.sh` 100 次调用
    RC=0/0 FAIL；`luajit2_test` 508、`luajit3_test` 11/11；`doc_check` 0 failures；
    ASan 见上；matrix 见上。
  - **Seed M0a 合并头验证**（`a59ea36`，`LuaJIT 2.1.1798315295`）：主代理在
    `luajit3_core` 重跑独立 `verify_seed.sh`：**checks=144 failures=0**、
    `SEED M0a INDEPENDENT VERIFICATION PASSED`；`SEED_CHECK_ASAN=1 seed_check.sh`
    RC=0 全 PASS；ELF SHA-256 `e91c4b2d...dc64a7`；日志
    `/workspace/seed_verify_final.log`、`/workspace/seed_impl_final.log`（远端容器）。
  - **M2 历史树主代理远程验证**（`06c3c99`，`LuaJIT 2.1.1798317464`）：clean build 0
    warning/error；`xi_ssa_m0/m1/m2` 双模式 PASS；`xi_ssa_diff` 13410、
    `xi_ssa_m1_diff` 8442、`xi_ssa_m2_diff` 5262 checks 全 PASS；`test/v3/run.sh`
    **104 entries / 0 FAIL、RC=0**；matrix **pass=60 skip=3 fail=0**；ASan/UBSan 53 文件×2
    **ASAN/UBSAN CHECKS PASSED**、1851 UBSan lines；`doc_check` 0 failures。
  - **Preload 工具切片远程验证**（`v3/core-xi-preload` 工作树）：clean build 0
    warning；`xi_ssa_preload` default/`-joff` PASS；`xi_ssa_m0/m1/m2` 双模式 PASS；
    `xi_ssa_diff` 13410、`xi_ssa_m1_diff` 8442、`xi_ssa_m2_diff` 5262 checks 双模式
    PASS；`test/v3/run.sh` **53×2=106 RC=0、0 FAIL**。
  - **Preload 合并头最终远程验证**（`a21c347`，`LuaJIT 2.1.1798338591`）：clean build
    0 warning；`xi_ssa_preload`/M0–M2 与三套差分双模式全 PASS；`test/v3/run.sh`
    **53×2=106 RC=0、0 FAIL**；matrix **pass=60 skip=3 fail=0**；policy **36/36**；
    默认 crossbuild **pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0**；
    doc_check 0 failures；ASan/UBSan（`V3_ASAN_SKIP_SELFHOST=1`）**ASAN/UBSAN CHECKS
    PASSED**、54 文件×2 = 108 PASS、1918 行 recoverable UBSan、零 `lj_xi*`/ASan/LSan。
  - **Seed M0b 合并头主代理远程验证**（`ab73b35`，`LuaJIT 2.1.1798318098`）：clean build 0
    warning；独立 `verify_m0b.sh` **checks=366 failures=0**、`SEED M0b INDEPENDENT
    VERIFICATION PASSED`（H-T1–H-T8）；`SEED_CHECK_ASAN=1 seed_check.sh` RC=0；日志
    `/workspace/seed_m0b_verify_final.log`、`/workspace/seed_m0b_impl_final.log`（远端）。
  - **Seed M0c 工作树远程验证**（`v3/core-seed-m0c`，候选树 `127efe4`，实现提交 `dc8374f`/`e941b0d`，宿主
    LuaJIT `2.1.1798340553`）：clean build 0 warning；`SEED_CHECK_ASAN=1
    seed_check.sh` **CHECK_RC=0、35 PASS、0 FAIL**（默认 M0b 全部保持通过，新增
    M0c loader/程序文件/负例/ASan 组）；默认生成 C 哈希仍
    `6c301830...aec2f5`；日志副本见本地
    `/workspace/luajit3/coord/seed_m0c_check.log`、
    `/workspace/luajit3/coord/seed_m0c_host_build.log`、
    `/workspace/luajit3/coord/seed_m0c_evidence.txt`。独立 verifier harness
    `v3/seed/verify_m0c/verify_m0c.sh` **244 checks PASS / 0 FAIL**（详见
    `SELFHOST_SEED_M0C_PROOF.md`）。
  - **Platform baseline Stage C 修复分支远程验证**（`v3/platform-baseline-probe-fix`，代码提交 `baa09d3`）：
    clean x64 build 0 warning；`test_platform_policy.sh` **pass=70 fail=0**；
    默认 `crossbuild.sh` **pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0**；
    `matrix.sh` **pass=60 skip=3 fail=0**；`doc_check.sh` failures=0；独立 verifier
    harness（policy 期望数 55→70）**156/156 PASS**；日志见
    `/workspace/luajit3/coord/platform_c_fix_logs/`。
  - **Platform baseline Stage A 历史远程验证**（`v3/platform-baseline-policy`）：
    clean build 0 warning；`test_platform_policy.sh` **pass=36 fail=0**（Stage A 历史记录）；
    `crossbuild.sh` 默认 `x64 arm64` **pass=4 skip=1 fail=0 expected_removed=0
    expected_unimplemented=0**；`matrix.sh` **pass=60 skip=3 fail=0**；日志
    `/workspace/platform_policy_test.log`、`/workspace/crossbuild_policy.log`、
    `/workspace/matrix_policy.log`（远端容器）。
  - **Platform baseline Stage C 加固候选远程验证**（`v3/platform-baseline-probe-fix`）：
    `test_platform_policy.sh` **pass=70 fail=0**；clean x64 build 0 warning
    （`LuaJIT 2.1.1798344039`）；`doc_check.sh` 0 failures；默认 `crossbuild.sh`
    `pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0`；独立
    verifier harness（仅将硬编码 policy 测试数期望 55 更新为 70）
    **pass=156 fail=0**、`PLATFORM C VERIFICATION PASSED`；日志
    `/workspace/luajit3/coord/platform_c_fix_logs/`（本地保存，远端工作区
    `luajit3_platform_c_fix`）。

## 3. 验证与测试计数（当前 M11-S2 合并集成树 `ded145a1` 与历史 M11-S1 `bde798f1`、M10/rtguard、post-M9 fix `dc189f47`、M9 `a2b7c0db`/M8/G2d/G4 快照；按分支/提交标注）

> Seed M0a/M0b/M0c 不新增 `test/v3/*.lua` 或 `v3/selfhost/tests` 脚本：验证入口为
> `v3/scripts/seed_check.sh`（当前默认 M0b + 可选 M0c loader）、独立
> `v3/seed/verify_m0b/verify_m0b.sh`（M0b 366 checks）、`v3/seed/verify_m0c/verify_m0c.sh`
> （M0c 244 checks）及 `v3/seed/test_m0c_loader.sh`（M0c 外部程序文件 loader）；
> M0a 历史验证器 `v3/seed/verify/verify_seed.sh`（144 checks）仅针对 base
> `e6e9477` 的归档快照；当前 M12-S2 merged integration `test/v3` 计数为 **79 脚本**（xi 33；`v3-integ` `f18b0b60` tree `ceacce28`，candidate `d5020fb9` + W3 exact-SHA PASS `243e98a7` + tracker PASS，proof `XI_SSA_M12S2_PROOF.md`；历史 M12-S1 merged integration `test/v3` 计数为 **77 脚本**（xi 31；`v3-integ` `7d31b706` tree `afca580b`，candidate `68c54a6c` + W3 exact-SHA PASS `986bb9c3` + tracker PASS，proof `XI_SSA_M12S1_PROOF.md`；历史 M11-S2 merged integration `test/v3` 计数为 **75 脚本**（xi 29；`v3-integ` `ded145a1` tree `893647c6`，candidate `2ac65243` + W3 exact-SHA PASS `ce4f826e` + tracker PASS，proof `XI_SSA_M11S2_PROOF.md`；历史 M11-S1 merged integration `test/v3` 计数为 **73 脚本**（xi 27；`v3-integ` `bde798f1` tree `35564f52`，candidate `dcf692a2` + W3 exact-SHA PASS `a5e1d005` + tracker PASS，proof `XI_SSA_M11_PROOF.md`）；历史 post-M9 correctness fix merged integration `test/v3` 计数为 **70 脚本**（xi 24；`v3-integ` `dc189f47` tree `d5c1ba4a`，W2 candidate `75deb7cc` tree `930f9a3a` + W3 PASS `25aad098` tree `d5c1ba4a`，base `4b43a13d`；新 `xi_ssa_postm9_fix.lua` + verifier `xi_ssa_postm9_fix_diff.lua`，W3 独立验证 PASS 见 `XI_SSA_POSTM9_FIX_PROOF.md`，lead 合并 `dc189f47` 并远程集成复核 PASS；历史 M9 merged integration `test/v3` 计数为 68 脚本/xi 22（`a2b7c0db` tree `911e5f9e`，W3 PASS 见 `XI_SSA_M9_PROOF.md`）；历史 W2 M9 候选单独 67 脚本/xi 21；历史已验证 M8 合并树 66 脚本/xi 20，已验证候选 `b9129a08` + verifier `xi_ssa_m8_diff.lua`；历史候选单独 65 脚本/xi 19；历史已验 M7 合并树 64 脚本/xi 18；历史已验 M6 candidate + verifier 合并树 62 脚本/xi 16；历史 M5 候选 + verifier 合并树 60 脚本/xi 14；M4 集成树历史计数 58 脚本/xi 12；此前 verifier 分支单独 59 脚本/xi 13）。

### 构建/运行环境
- 各合并分支报告使用 Linux Docker builder（`make clean && make -j1 && make -j2`、
  gcc 12.2.0 等）成功；`src/Makefile` 生成 header 并行依赖屏障保留。
- 所有测试/基准严格串行、单进程、timeout 保护并校验输出；历史早期最终树快照在 Docker builder
  中 `make clean && make -j1` 成功（`LuaJIT 2.1.1798294709`），随后完整门禁
  `V3_CHECK_LJ2=1 V3_CHECK_SELFHOST=1 V3_CHECK_BENCH=1 V3_CHECK_DOCS=1 V3_STRICT_EXTERNAL=1`
  输出 **ALL GATE CHECKS PASSED**（`/workspace/luajit3/logs/legacy_root/gate_final2.log`）。
- **M9 lead 最终集成复核（merge `a2b7c0db`）**：lead 接受 W3 `STATUS=PASS`（proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`）并 `--no-ff` 将 `v3/x64-m9-verify`（HEAD `d1ffb97d72ff9538197c6b265ab117b26a5a3bc5`，tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`）合入 `v3-integ`；W3 merge candidate `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` 保留候选 blob，integ clean。Lead 独立 remote 验证 workspace `luajit3_m9_integ`：clean build 同 binary `LuaJIT 2.1.1798374001` SHA `c767cb3a...bc79`（0 warnings/errors/rolling，9 core hashes match）；core `PASS xi_m9_verify_core failures=0`（M0–M9 diffs PASS identical cross-mode stdout；M9 diff SHA `3b7f2ced...`；audits trace 271/0、IR 249/0、source/docs 148/0、pre-S2 runtime 261/0、pre-S2 audit 67/0；M8/M7/M6/M5 audits PASS）；aux full `test/v3/run.sh` 68 scripts x2=136 PASS `RUNSH_RC=0`、doc_check 0 `DOC_CHECK_RC=0`、platform PASS、seed PASS；gate with selfhost+docs `ALL GATE CHECKS PASSED`；cleanup final `coord/x64/lead_logs/m9_cleanup.log` `REMOTE_CLEANUP_PROOF=PASS` + `LOCAL_CLEANUP_PROOF=PASS`（`RUNNING_CONTAINERS=0`、`BAD_MOUNT_COUNT=0`、`NO_RUNNING_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`NO_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`、`REMOTE_MATCH_PROC_COUNT=0`、`PROC_MOUNTINFO_LUAJIT3_COUNT=0`、`REMOTE_TMP_COUNT=0`、`REMOTE_WS_TMP_COUNT=0`、`LOCAL_MATCH_PROC_COUNT=0`）；earlier self-match diagnostic logs `m9_cleanup_selfmatch_diag.log`/`m9_cleanup_selfmatch_diag2.log` preserved historically and corrected by self-safe shell-loop/python scan；unrelated exited containers untouched；logs `coord/x64/lead_logs/m9_{sync,build,core,aux,gate,cleanup}.log` 与 `m9_integ_merge_review.log`。
- **M8 lead 最终集成复核**：clean build 同 binary `LuaJIT 2.1.1798373001` sha `f954e87ef9f2e51847fc742d47aa3f8396deafd2b232ac8cb81065d17d70d283` 0 warnings/errors；core `PASS xi_m8_verify_core failures=0`（M8 diff 425/0 双模式同 stdout SHA `76eba05b…ce0e`、trace 153/0、IR 138/0、source/docs 139/0、pre-S2 46/0、M7–M5 历史审计回归）；probe/entry-safety/aux full `run.sh` RC=0、doc_check 0、platform 72/0、seed PASS；gate selfhost+docs `ALL GATE CHECKS PASSED`；logs `coord/x64/lead_logs/m8_*.log`；W3 名称过滤漏掉的孤儿容器已记录并清除（`m8_cleanup.log`，mount/process 无残留），proof cleanup correction 见 `XI_SSA_M8_PROOF.md`。

### 文件计数（直接静态计数）与报告状态
- **`test/v3/*.lua`：81 个脚本**（当前 M13-S1 merged integration `8f024f46` tree `9440042d`：W2 candidate `dd33297a` tree `c83ca846` + W3 exact-SHA PASS `032fd7e1` tree `9440042d` + tracker exact-SHA PASS；proof `XI_SSA_M13S1_PROOF.md` `STATUS=PASS` SHA `1cc10a74...`，manifest `v3/verify_m13s1/candidate_files.sha256` 9 entries SHA `123dc265...`；历史 M12-S2 merged integration `f18b0b60` tree `ceacce28`：W2 candidate `d5020fb9` tree `0e5e4932` + W3 exact-SHA PASS `243e98a7` tree `46427f54` + tracker exact-SHA PASS；proof `XI_SSA_M12S2_PROOF.md` `STATUS=PASS` SHA `651c559a...`，manifest `v3/verify_m12s2/candidate_manifest.sha256` 810 entries SHA `e610ac1e...`；历史 M12-S1 merged integration `7d31b706` tree `afca580b`：W2 candidate `68c54a6c` tree `4d1c7258` + W3 exact-SHA PASS `986bb9c3` tree `b695a87a` + tracker exact-SHA PASS；proof `XI_SSA_M12S1_PROOF.md` `STATUS=PASS` SHA `995cc74d...`，manifest `v3/verify_m12s1/candidate_manifest.sha256` 771 entries SHA `ea02449c...`；历史 M11-S2 merged integration `ded145a1` tree `893647c6`：W2 candidate `2ac65243` tree `0d84510d` + W3 exact-SHA PASS `ce4f826e` tree `4bb397d3` + tracker exact-SHA PASS；proof `XI_SSA_M11S2_PROOF.md` `STATUS=PASS` SHA `1f6d1e05...`，manifest `v3/verify_m11s2/candidate_manifest.sha256` 734 entries SHA `52635721...`；历史 M11-S1 merged integration `bde798f1` tree `35564f52`：W2 candidate `dcf692a2` tree `e00cf014` + W3 exact-SHA PASS `a5e1d005` tree `dd54063d` + tracker exact-SHA PASS；proof `XI_SSA_M11_PROOF.md` `STATUS=PASS`，manifest `v3/verify_m11/candidate_manifest.sha256` 701 entries SHA `1ed7effd...`；历史 CP5 #2 M10 S1 W3 exact-SHA P1–P12 PASS 后合并 `b64647e5` tree `85deabf3`（当时 tracker NOT PASS；runtime-target blocker 已由 rtguard `f2e433f6` 关闭）：W2 candidate `5d6701c3` tree `bf838f54` + W3 exact-SHA PASS `a4ca5cbf`，base `a7dbb4ca`；新 namespace `v3/verify_m10/`、candidate `xi_ssa_m10.lua`、proof `XI_SSA_M10_PROOF.md` `STATUS=PASS` 已合并验证；历史 Post-M9 correctness fix 已验证合并 `dc189f47` tree `d5c1ba4a`：W2 candidate `75deb7cc` tree `930f9a3a` + W3 PASS `25aad098` tree `d5c1ba4a`，base `4b43a13d`；历史 namespace `v3/verify_postm9_fix/`、verifier `xi_ssa_postm9_fix_diff.lua`、candidate `xi_ssa_postm9_fix.lua`、proof `XI_SSA_POSTM9_FIX_PROOF.md` `STATUS=PASS`；历史 M9 merged integration 树 `v3-integ` `a2b7c0db` tree `911e5f9e` 计数保留 68 脚本/xi 22/quick 66/default 136/ASan 69 文件×2=138；历史 W2 M9 候选单独 67 脚本/xi 21；历史 W3 M8 合并树计数 66 脚本/xi 20；历史候选单独计数 65 脚本/xi 19；分类：syntax/dump 7、pattern 6、gc 8、global+ 9、
  instr 4、ffi 7、serializer 3、ctfe 2、xi 35：`xi_ssa_m0`、`xi_ssa_m1`、`xi_ssa_m2`、
  `xi_ssa_preload`、`xi_ssa_diff`、`xi_ssa_m1_diff`、`xi_ssa_m2_diff`、
  `xi_ssa_preload_diff`、`xi_ssa_m3`、`xi_ssa_m3_diff`、`xi_ssa_m4`、
  `xi_ssa_m4_diff`、`xi_ssa_m5`、`xi_ssa_m5_diff`、`xi_ssa_m6`、`xi_ssa_m6_diff`、
  `xi_ssa_m7`、`xi_ssa_m7_diff`、`xi_ssa_m8`、`xi_ssa_m8_diff`、
  `xi_ssa_m9`（冻结 W2 候选）、`xi_ssa_m9_diff`（verifier-owned 独立 harness；W3 PASS `d1ffb97d`，lead merge `a2b7c0db`，lead 远程集成验证 68 scripts x2=136 PASS；历史 M7 实现自有测试与独立 verifier harness 均已验证合并；历史 M6 实现自有测试 + 独立 verifier harness；历史独立 verifier 接管 M4/M5 差分：M4 diff 2046 checks、M3 diff 918 checks）、`xi_ssa_postm9_fix`（历史已验证合并 `dc189f47`）、`xi_ssa_postm9_fix_diff`（verifier-owned 独立 harness）、`xi_ssa_m10`（历史 CP5 #2 M10 S1 W3 P1–P12 PASS 后合并 `b64647e5`；当时 tracker NOT PASS）、`xi_ssa_m11`（M11-S1 W2 candidate `dcf692a2` + verifier harness，W3 PASS + tracker PASS 后合并 `bde798f1`）、`xi_ssa_m11_diff`（verifier-owned 独立 M11-S1 harness）、`xi_ssa_m11s2`（M11-S2 W2 candidate `2ac65243` + verifier harness，W3 PASS + tracker PASS 后合并 `ded145a1`）、`xi_ssa_m11s2_diff`（verifier-owned 独立 M11-S2 harness）、`xi_ssa_m12s1`（M12-S1 W2 candidate `68c54a6c` + verifier harness，W3 PASS + tracker PASS 后合并 `7d31b706`）、`xi_ssa_m12s1_diff`（verifier-owned 独立 M12-S1 harness）、`xi_ssa_m12s2`（M12-S2 W2 candidate `d5020fb9` + verifier harness，W3 PASS + tracker PASS 后合并 `f18b0b60`）、`xi_ssa_m12s2_diff`（verifier-owned 独立 M12-S2 harness）、`xi_ssa_m13s1`（M13-S1 W2 candidate `dd33297a` + verifier harness，W3 PASS + tracker PASS 后合并 `8f024f46`）、`xi_ssa_m13s1_diff`（verifier-owned 独立 M13-S1 harness））。其中
  `pattern_bench.lua`、`global_plus_microbench.lua` 是 2 个内部计时基准；
  `run_gc_tests.lua` 是包装器。当前 M13-S1 已验证合并计数：默认 gate 运行 81×default/`-joff` = **162 次调用**；
  `V3_CHECK_INTERNAL_BENCH=0`/quick 跳过 2 个基准后 79×2 = **158 次调用**；
  ASan selector 82 文件×2 = **164 次调用**。历史 M12-S2 计数保留 79×default/`-joff` = 158 次调用、quick 77×2 = 154 次调用、ASan 80 文件×2=160；历史 M12-S1 计数保留 77×default/`-joff` = 154 次调用、quick 75×2 = 150 次调用、ASan 78 文件×2=156；历史 M11-S2 计数保留 75×default/`-joff` = 150 次调用、quick 73×2 = 146 次调用、ASan 76 文件×2=152；历史 M11-S1 计数保留 73×default/`-joff` = 146 次调用、quick 71×2 = 142 次调用、ASan 74 文件×2=148；历史 M10/rtguard 计数保留 71×default/`-joff` = 142 次调用、quick 69×2 = 138 次调用、ASan 72 文件×2=144；历史 post-M9 fix 计数保留 70×default/`-joff` = 140 次调用、quick 68×2 = 136 次调用、ASan 71 文件×2=142；历史 M9 merged integration 树计数保留 68×default/`-joff` = 136 次调用、quick 66×2 = 132 次调用、ASan 69 文件×2=138。
  确定性测试默认/`-joff` 输出逐字节相等，排除 `pattern_redos.lua` 与 2 个计时
  基准。历史 Preload 合并树（`a21c347`）远程全量实测 **53×2=106 次调用 RC=0、
  0 FAIL**（当时七个 xi 测试）；M3 候选分支核心测试与全量验证记录见
  `coord/xi_m3_impl.md`；M3 集成树历史为 56×2=112（xi 10）；历史已验集成树
  含独立 verifier 接管的 `xi_ssa_m4_diff.lua`（2046 checks）与更新 M3 diff
  （918 checks），M4 集成树历史真实计数 58×2=116（xi 12；quick 56×2=112；ASan 59 文件
  ×2=118）；历史 W3 M8 合并树计数 66×2=132（xi 20；quick 64×2=128；ASan 67 文件×2=134；已验证候选 `b9129a08` + verifier `xi_ssa_m8_diff.lua`，W3 独立验证 PASS（M8 proof 见 `XI_SSA_M8_PROOF.md`）；历史候选单独 65×2=130、xi 19、quick 63×2=126、ASan 66 文件×2=132；历史已验 M7 合并树 64×2=128（xi 18；quick 62×2=124；ASan 65 文件×2=130；M7 独立 proof PASS 见 `XI_SSA_M7_PROOF.md`）；历史已验 M6 candidate + verifier 合并树真实计数 62×2=124（xi 16；quick 60×2=120；ASan 63 文件×2=126；M6 独立 proof 见 `XI_SSA_M6_PROOF.md`））；历史 M5 集成树计数 60×2=120（xi 14；quick 58×2=116；ASan 61 文件×2=122），M5 独立验证记录见 `XI_SSA_M5_PROOF.md`。matrix 历史树 60 PASS。
- **`v3/tests/jit_*.lua`：9 个** × default/`-joff`（rc 校验；部分输出模式摘要），
  最终 gate 实测 18/18 通过。
- **Selfhost：19 个测试文件**（16 guest 差分 + 3 host-only：verifier 64 检查、
  compiler 负例、codec 49 检查），含 `19_stack_tco.lua`；host default/`-joff` +
  stage0..3 × default/`-joff` 输出一致（391 行/16 guest），全模块固定点/stage3 VM2/
  codec smoke/负例/TCO+reentry 通过（实测 `ALL SELFHOST TESTS PASSED`，约 469s；
  stage0 0.79/0.94s、stage1 4.01/6.58s、stage2 31.10/50.10s、stage3 104.77/177.71s，
  default/`-joff`；gate 默认超时提升为 300/900s）。
- **Arena `luajit3_test/test.lua`：11 passed, 0 failed**（最终 gate 实测通过）。
- **`luajit2_test/test.lua`：508 passed**（最终 gate 实测通过；含 `lib/string/dump.lua`
  `jit.off` dump 兼容回归修复）。
- **`lua5.1_test/all.lua`**：在 `gc.lua` 既有 finalizer/GC 断言处失败，与 `v3-base`/
  官方参考二进制同点（既有 baseline 问题，非本文档树回归；reported）。
- `doc_check.sh`：最终树收尾后运行 **0 failures**（gate 内 `PASS doc_check`）。

### 六标准基准（历史报告：首轮集成 3 轮串行交替中位数，ms；输出精确匹配）
| 基准 | base JIT | new JIT | 比值 | base `-joff` | new `-joff` | 比值 |
|---|---:|---:|---:|---:|---:|---:|
| spectral-norm | 177 | 177 | 1.000 | 2989 | 2981 | 0.997 |
| n-body | 133 | 134 | 1.008 | 813 | 822 | 1.011 |
| mandelbrot | 215 | 215 | 1.000 | 1027 | 1027 | 1.000 |
| fannkuch-redux | 833 | 848 | 1.018 | 3568 | 3518 | 0.986 |
| binary-trees | 477 | 487 | 1.021 | 621 | 645 | 1.039 |
| nsieve | 160 | 159 | 0.994 | 367 | 364 | 0.992 |
- 上表为早期集成报告的历史数据；最终 gate 已再次验证六标准基准 default/`-joff` 输出
  精确匹配（耗时见 `/workspace/luajit3/logs/legacy_root/gate_final2.log`）。期望输出：spectral-norm `0.361967397`；
  n-body `-0.169075164 -0.169092782`；mandelbrot `571628`；
  fannkuch-redux `38 73196`；binary-trees `32767 163830`；nsieve `98610`。

## 4. 与 #1092 的差距 / 诚实边界

- **完整 XI-SSA 统一 C 引擎/替换官方 VM**：完成 M0 标量切片、M1 真实值/字符串/
  局部表 TNEW/TDUP/原始表读写/guard/安全回退切片、M2 只读 upvalue/严格嵌套固定参数
  调用/固定多返回切片，以及 M3–M9 已验证 opt-in closed root-trace 切片：M3 numeric
  loop、M4 closed read-only-table loads、M5 acyclic branch/PHI（前置覆盖，非收益
  证明）、M6 effect-safe raw table stores、M7 bounded numeric-string arithmetic
  coercion、M8 effect-free 外层 + pure numeric helper call（仅 `call_helper_loop`
  pure-helper isolated shape）、M9 bounded #4 body-local fresh `TNEW` plain fixed-array
  loop（仅 `table_alloc_loop`；`hbits==0`、fixed in-capacity keys、straight-line
  numeric loop、preceding-store forwarding；no escape/TDUP/dynamic/hash/string
  keys/general allocation/GC barriers/metamethods/strings/FFI/coroutines/varargs/
  child/nojit/ILOOP；W2 `bddb91d5` + W3 PASS `d1ffb97d`，merge `a2b7c0db`；
  `table_alloc_loop.lua` 未改；source boundary 仅 `src/lj_xi_jit.c`/`src/lj_xi_lower.c`，
  保持 v4/format 2/flags/serializer 与 M8 reject literals；仍有独立 13410 + 8442 +
  5262 checks 差分验证与 H11–H18/H19–H27）。仍未完成完整统一 IR 所有层级、通用
  #2 call-frame/whole-call fallback-deopt、#4 通用 alloc/GC-escape、#5 string
  `CAT`/`LEN`、globals/varargs/closures/upvalue 写/多结果 CALL/CALLM/尾调用/RETM/
  元方法执行/FFI/coroutine/输入表写/侧 trace、JIT/VM 替换与 selfhost 独立 bootstrap；
  递归 >64 层回退原字节码。M0 性能 probe ~3.7x `-joff`、~28x trace JIT；C4/C5=0，
  无默认推广/性能/speedup/unified IR/VM/完整 LuaJIT 3.0/ARM64/RV64/hook-aware XI
  mcode/selfhost ASan/strict-zero-UB 声明。XI 显式 canonical `xi.dump`/`xi.preload`
  工具已实现（非自动持久化、非 shared JIT）。已有纯 Lua selfhost SSA IR 与官方
  trace JIT fallback 改进；不声称已替换官方 C 解释器/JIT。
- **自托管淘汰手写 `*.dasc`**：未完成；纯 Lua 原型运行在宿主 LuaJIT 上（host
  `loadfile`/io/os/arg、lib primitives、VM0 为宿主 Lua），无宿主独立自举固定点；
  **seed M0a/M0b/M0c** 已实现不链接宿主 LuaJIT 的独立 ELF + 自有 kernel/GC/roots；
  M0a 为 specialized CFG 子集（H-S1–H-S8），M0b 为通用数据驱动 IR VM 引擎，支持
  多函数/调用帧/PHI/多返回/闭包/可变 upvalue/递归 cap 256（H-T1–H-T8）；M0c 增加
  可选外部 `VmProgram` 文件 loader（确定性 `LJ3VM` 格式、加载期完整校验不可信数据、
  `--program`/`--load-program`，默认 M0b 内置路线不变）；但三者构建期仍需宿主
  LuaJIT generator/verifier/oracle，均非官方字节码 VM/固定点 seed，子集较窄，且未
  淘汰 `dasc`。
  全模块固定点只证明 C0/C1/C2 对同一源生成相同确定性 IR dump + verifier 通过，codec
  smoke 的 verify 仍绑定宿主 `ir0`。未覆盖完整 GC/弱表/coroutine/io/os/debug/ffi/load，
  builtins 为子集；pattern 为有界纯 Lua 回溯、`string.format` 依赖 native primitive
  （`%s` 不调 guest `__tostring`）；v3 语法仅切片（`//`/位运算/复合赋值/命名 vararg/
  短 lambda 等）；已实现 guest `TAILCALL` 尾调用帧复用与全局 `host_depth`/
  `max_reentry=256` 重入预算（pcall/元方法/sort/gsub 回调错误可捕获并恢复、过滤内部
  vm.lua/lib.lua 路径），但仍缺完整调用栈 traceback/变量名/`error(msg, level>=2)`
  完整语义；嵌套 VM2 性能受纯 Lua VM0 floor 限制；NaN sign bit 无法在纯 Lua 5.1 区分。
- **跨架构运行期 / 平台基线**：Stage B 实验政策（`platform_baseline.tsv`、
  `platform_policy.sh`）删除 obsolete x86/arm/ppc/mips/mips64 VM/DynASM/
  emitter/disassembler 后端与 host buildvm 分支，仅保留 x64 GC64 + provisional
  arm64；默认拒绝 obsolete 目标与 legacy non-GC64 x64，`LUAJIT_ALLOW_OBSOLETE_TARGET=1`
  被忽略、不恢复已删除后端；crossbuild/CI 裁到 x64/arm64，obsolete/rv64 分别计
  `EXPECTED-REMOVED`/`EXPECTED-UNIMPLEMENTED`；Stage C 保留 fail-closed manifest
  schema 校验、派生 capabilities 与只读 x64-v3/ARM64 Crypto/RV64 RVA23 前置 probe
  及 `implemented=0` non-claim；x64-v3/ARM64 Crypto/RV64 RVA23 新后端未实现；
  x64（default/GC64/no-FFI）有当前运行验证；provisional arm64 仅有历史/冻结的
  QEMU user-mode（远程 Docker 交叉工具链）运行验证记录，见 §2.18 与
  `ARM64_QEMU_VALIDATION.md`；arm64-crypto 新后端未实现，RV64 未构建/未验证；
  QEMU 验证非物理硬件、未跑 ARM64 ASan/UBSan；非 #1092 共识；legacy `vm_x86`
  已删除且不在支持矩阵。
- **Syntax**：`BC_VARGT` 与 cdata/128 位复合赋值仍走解释器/回退（`..=` 已录制，不再
  使用 `PROTO_NOJIT`），命名 vararg 每次调用分配新表；扩展 dump 旧加载器不兼容（由
  flag 拒绝）；旧 dump legacy 0x80 bit 被接受并剥离；Stage B 后仅 x64/arm64 保留，
  arm64 仅有历史/冻结的 QEMU user-mode 运行验证记录（§2.18，非物理硬件/非新
  baseline 后端），obsolete 后端已删除。
- **Pattern**：未提供可选 pattern JIT；backref/长模式累计预算可能比无界旧实现更早
  返回 `pattern too complex`（为 ReDoS 防护有意行为）；`balanced`/`cache_churn` 微基准
  略慢；堆缓冲虽经 GC allocator 记账（memo/aux 逻辑上限仍 16/8 MiB），但没有新的
  压缩/无分配算法；selfhost pattern 库是另一套有界递归实现。
- **GC**：是 API/计量/加固扩展（含 finalizer/vmevent 捕获 OOM 后 GC flags 恢复），不是
  完整新 GC；紧急 GC 不执行 finalizer/不收缩栈/字符串表；binary-trees 约 2–4% 开销
  （历史报告）；`string.rep` 超 int32 次数报错为有意加固；GC matrix 只是确定性覆盖，
  不是全组合/跨架构证明。
- **Global+**：默认关闭；同一 chunk 读写在加载期快照语义；任意表/函数绑定不支持
  `string.dump`/`-b`（优雅报错）；解析失败仅回滚 `package.loaded`，不撤销加载期模块副作用；
  完整 yield/reentrancy 矩阵未补；`PROTO_FFI` 仅用于真实 cdata 常量，不再用于 Global+
  表/函数常量。
- **FFI**：128 位已支持位运算/移位/`/`/`%`/`//`，但仍缺 `^` 幂、`bit.*` 128 位、
  128 位位段、C call ABI/callback、专门 JIT IR；packed overhang/跨容器位段 trace abort；
  #27/#28/#29/#57 未做；布局/语义运行验证限于 x86-64（默认/`-joff`，128 运算用可移植
  64 位半字实现）。
- **Instrumentation**：断点为源码行级解释器检查（启用时有全局行 dispatch 开销），
  不是机器码补丁；assert dump 默认关闭；自省 schema 为新增实验 API。
- **JIT**：仍是官方 trace JIT 增强；显式 `jit.off`/断点的 `PROTO_NOJIT` 不在 dump
  phead 中保留（保持上游 append-only dump 语义，loader 仅重建扩展/`BC_VARGT` fallback）；
  部分 fallback 有意保留并记录；没有 SSA 级 JIT 或新后端。
- **Serializer / CTFE**：均为实验原型。JSON 严格 UTF-8 拒绝任意二进制字符串、无
  streaming/pretty/dict/reference IR；版本化信封是纯 Lua 层（`v3.serializer.envelope`
  包装 JSON/原始 payload），未集成进 C 编译器/IR/`string.buffer`，无跨语言 schema/
  单帧流式 API，ADLER-32 仅完整性非加密认证；`lj_serialize.c` 线格式未版本化/未改格式，
  仅加固解码边界。CTFE 是进程内协作式沙箱，非 OS 级隔离，未接入 C 解析器/IR/JIT，
  无宏语法/依赖图/持久缓存；内存/输出预算已确定性预核算并有 `ctfe_memory.lua`，
  但其自带 JSON/literal 编码与 `v3.serializer.json` 在支持子集内做一致性测试，
  空表/数字格式等差异仍保留。
- **构建/验证环境**：`Makefile.dep` 仍手工维护（`make depend` 未运行）；no-FFI/GC64
  由 `matrix.sh` 覆盖（`LUAJIT_DISABLE_GC64` legacy `vm_x86` 已在 Stage B 删除并
  被政策拒绝，不在支持矩阵）；ASan leak 默认关闭，UBSan recover 默认容忍；全量
  cross/QEMU 运行与 `zig cc` 取决于环境，Stage B 仅支持 x64/arm64 构建；六标准
  基准/perf 无 CI 阈值；lua5.1 既有失败
  非回归；最终集成树已在 Docker builder 中重跑构建、门禁、matrix、crossbuild 与
  focused ASan（日志见 `/workspace/luajit3/*_final2.log`）。
- **长期未做**：完整 XI-SSA C 引擎/替换 VM、自托管完整 guest VM/官方字节码执行/
  宿主独立 bootstrap 固定点（当前仅 seed M0a/M0b/M0c 垂直切片；M0c 为可选外部
  `VmProgram` loader，仍非官方字节码/固定点且未淘汰 `dasc`）、完整 builtins/GC/
  coroutine/cross-arch runtime、x64-v3 / ARM64+Crypto / RV64 RVA23 新后端、完整
  128 位 ABI/callback/JIT IR、完整 Extensible Compiler/CTFE 集成、Pattern JIT、
  mcode 断点、GC finalizer/shrink 重新设计、C serializer 信封/流式/schema、完整
  跨架构 CI 运行期矩阵。

## 5. 复现命令

在有 `bash`/GNU make/C 编译器/coreutils `timeout`/git 的主机或 Linux builder
容器中，从 checkout 根目录执行（共享主机建议外面套 `flock` 与 timeout）：

```sh
make clean && make -j"${V3_JOBS:-2}"
./src/luajit -v                                      # 2.1.<commit-epoch>，非 ROLLING
V3_CHECK_LJ2=1 ./v3/scripts/gate.sh ./src/luajit      # 全门禁（含 LuaJIT2 报告 508）
./v3/scripts/ci.sh                                    # build + gate（可 --quick / V3_QUICK=1）
./v3/scripts/matrix.sh                                # default/noffi/gc64 独立副本矩阵
./v3/scripts/crossbuild.sh                            # Stage B default x64 arm64; obsolete EXPECTED-REMOVED, rv64 EXPECTED-UNIMPLEMENTED
bash v3/scripts/test_platform_policy.sh              # Stage B deletion/override_rejected + Stage C manifest schema/helper/probes/crossbuild accounting
./v3/scripts/asan.sh                                  # 独立 static ASan+UBSan（默认 leak off）
ASAN_DETECT_LEAKS=1 ./v3/scripts/asan.sh               # 显式开启 LeakSanitizer
bash v3/scripts/doc_check.sh                          # 文档一致性（当前 0 failures）

# 单独运行组件测试
./src/luajit test/v3/test_compound3.lua
./src/luajit -joff test/v3/test_compound3.lua
./src/luajit test/v3/serializer_fuzz.lua
./src/luajit test/v3/ctfe_memory.lua
LUAJIT=./src/luajit sh v3/selfhost/run_tests.sh
SEED_CHECK_ASAN=1 bash v3/scripts/seed_check.sh   # standalone seed M0b/M0c + kernel/GC
bash v3/seed/test_m0c_loader.sh                   # M0c external program loader tests
bash v3/seed/verify_m0b/verify_m0b.sh             # independent H-T1..H-T8 verifier
# historical M0a verifier only for base e6e9477 snapshot: v3/seed/verify/verify_seed.sh
```

`V3_CHECK_SELFHOST=0` 可跳过自举测试（含全模块固定点/codec/stage3 VM2）；
`V3_CHECK_51=1` 可选但本环境会报既有 baseline 失败；缺少外部 arena 时相关套件/
bench 明确 `SKIP`（`V3_STRICT_EXTERNAL=1` 则失败）。所有环境变量与 timeout/lock
期望见 `CI_GATE.md` 与 `v3/scripts/README.md`。本 docs pass 仅本地提交文档，
不操作远端/其他 worktree。
