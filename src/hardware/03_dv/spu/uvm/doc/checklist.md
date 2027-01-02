# SPU 验证 Checklist

DUT：`spu`。更新：2027-01-01。数字来自 VCS Y-2026.03、UVM 1.2。所有路径相对 `src/hardware/03_dv/spu/uvm/`，`work/` 不进 git，需要时用所列命令重新生成。

**状态填：** 未开始 / 进行中 / 完成 / Waived / N/A
**证据填：** 报告路径、数字、commit 或链接；Waived 和 N/A 写理由

## V1：环境可用，smoke 通过

| 条目 | 要求 | 证据示例 | 状态 | 证据 |
|---|---|---|---|---|
| DV_DOC_DRAFT_COMPLETED | 验证文档初稿：目标、策略、TB 结构 | `doc/dv.md` | 完成 | `doc/dv.md`：目标、策略、结构、弱点 |
| TESTPLAN_COMPLETED | testpoint 和 covergroup 已写完 | `testplan.md`，25 条 | 完成 | `doc/testplan.md`，41 个 testpoint，20 个 covergroup，执行后又加了 1 个。评审另见 TESTPLAN_REVIEWED |
| TB_TOP_CREATED | 顶层例化 DUT，主要接口已连接 | `tb/tb_top.sv` | 完成 | `tb/tb_top.sv`，例化完整 `spu`，50 个端口全部连接 |
| PRELIMINARY_ASSERTION_CHECKS_ADDED | 已有的接口断言已接入 | `tb/fir_sva.sv` 已 bind | 完成 | `sva/` 四个文件，经 `tb/spu_bind.sv` bind |
| SIM_TB_ENV_CREATED | UVM env 含 agent，并连到 scoreboard | commit `a1b2c3d` | 完成 | `env/spu_env.svh`：5 个 agent，4 个级间 monitor，1 个复位 monitor，scoreboard。尚未提交，无 commit 号 |
| SIM_RAL_MODEL_GEN_AUTOMATED | RAL 自动生成并例化 | `make ral` | N/A | SPU 没有寄存器，寄存器都在 CRU |
| CSR_CHECK_GEN_AUTOMATED | CSR 检查自动生成并 bind | N/A：只有 4 个寄存器，手写 | N/A | 同上 |
| TB_GEN_AUTOMATED | TB 自动生成（适用时） | N/A：TB 手写 | N/A | TB 手写 |
| SIM_SMOKE_TEST_PASSING | 主数据通路 smoke 通过 | `fir_smoke_test`，seed 1 | 完成 | `./run.py smoke`，7/7，seed 1，`work/results_smoke.md` |
| SIM_CSR_MEM_TEST_SUITE_PASSING | 寄存器和 memory 测试通过 | reset、bit bash 均通过 | N/A | SPU 没有寄存器和 memory |
| SIM_ALT_TOOL_SETUP | smoke 在第二个仿真器上通过 | N/A：只有 VCS license | 完成 | 2027-01-01 用当前源文件重跑：Verilator 5.054（开发快照 `v5.054-62-ge4c94116f`），`./run.py alt`，7/7，日志 `work/alt/`。服务器没有装这个工具，本次用临时目录里自编译的版本，清理后要重装才能复现。它只有两态，X 检查不算数，编译时关闭了 lint 类警告 |
| SIM_SMOKE_REGRESSION_SETUP | smoke 集定期运行 | 每次 push 触发 | 进行中 | push 触发已写好：`.github/workflows/spu_uvm.yaml`，用 Verilator 跑 smoke，同样的步骤在本地干净副本里 7/7 通过。推送并在 GitHub 上跑通一次后才算完成 |
| SIM_NIGHTLY_REGRESSION_SETUP | 多 seed 随机 nightly，建议每个 test 100 次 | 12 个 test × 100 seed | 进行中 | `nightly.sh` 已写好：在 `origin/main` 的干净副本上跑 lint、regress、xprop、faults，每天换新种子，结果记在 `history.csv`。1 个种子试跑通过，故意改坏 RTL 时报 FAIL。还没有定时启动 |
| SIM_COVERAGE_MODEL_ADDED | 代码覆盖率已开，covergroup 外壳已建 | `fir_cov.sv` | 完成 | `env/spu_coverage.svh`，代码覆盖率由 `run.py` 打开，只统计 `tb_top.u_dut`（`tb/cm_hier.cfg`） |
| TB_LINT_SETUP | TB lint 定期运行 | 0 error，3 条 waiver | 进行中 | `./run.py lint`（VCS `+lint=all`）0 条未处理，7 类 waiver 在 `sva/lint.waive`。`nightly.sh` 每次都会跑，还没有定时启动。waiver 未批准 |
| PRE_VERIFIED_SUB_MODULES_V1 | 单独验证的子模块达到 V1 | FIFO 已达 V2 | 未开始 | 六个子模块有设计方自己的测试平台，但没有按本 checklist 评定过阶段。本环境已在完整 SPU 内逐级比对 |
| DESIGN_SPEC_REVIEWED | 设计 spec 已评审 | 2027-01-10，评审人姓名 | 未开始 | 需要人评审 |
| TESTPLAN_REVIEWED | testplan 已和设计方评审 | 会议纪要链接 | 未开始 | 需要和设计方评审，问题清单见 testplan 第 3 节 |
| STD_TEST_CATEGORIES_PLANNED | 已考虑错误、功耗、性能、调试、压力类测试 | 新增 TP_020–TP_024 | 完成 | 错误 TP_032、TP_036；性能 TP_033、TP_038；压力 TP_009、TP_031、TP_035、TP_039；功耗只在 TP_041（断电）计划，未做；SPU 没有调试功能 |
| V2_CHECKLIST_SCOPED | 已评估 V2 工作量 | 约 3 周 | 进行中 | V2 剩余事项：两次评审、子模块评定、每晚自动回归、`spu.md` 提交后核对版本。工作量还没有估，需要负责人填 |

## V2：功能测试完成

| 条目 | 要求 | 证据示例 | 状态 | 证据 |
|---|---|---|---|---|
| DESIGN_DELTAS_CAPTURED_V2 | 设计变更已同步到文档和 testplan | spec v1.1 已同步 | 进行中 | testplan 对应 commit `c2c4665`，但 `spu.md` 和 `spu.v` 还没有提交，版本无法固定 |
| DV_DOC_COMPLETED | 验证文档完整 | `doc/dv.md` v1.0 | 进行中 | `doc/dv.md` 内容对应当前环境，未评审，不含 TP_041 |
| FUNCTIONAL_COVERAGE_IMPLEMENTED | 所有 covergroup 已实现并采样 | 6/6 | 完成 | 计划的 20/20，另加 `calc_disturb_cg`，共 21 个，全部有采样，`work/cov_report/groups.txt` |
| ALL_INTERFACES_EXERCISED | 所有端口已连接并有激励 | 端口 toggle 报告 | 完成 | `spu` 端口 50/50、372/372 个翻转方向，`work/cov_report/modinfo.txt` |
| ALL_ASSERTION_CHECKS_ADDED | 计划内断言全部启用 | 15/15 | 完成 | DUT 内 53 条断言全部触发过，0 失败；13 条 cover 全部命中，`work/cov_report/asserts.txt` |
| SIM_TB_ENV_COMPLETED | scoreboard 做端到端检查 | 注入 bug 后能报错 | 完成 | `./run.py faults`，注入 16 种错误，16/16 报出预期信息，`work/results_faults.md`。独立审计第一轮 134 个 RTL 变异找到的 6 个漏洞，审计方已确认全部补上（U24、U25、S36 为 30/30 个种子，S14～S16 由 `stats_max` 抓到）。第二轮 39 个变异找到 A、B、C 三个较小的漏洞，已补上，审计方重跑 N9、N10、N16、N17、N27、N38 全部抓到，见 `doc/audit_report.md` |
| SIM_ALL_TESTS_PASSING | 所有 test 至少一个 seed 通过 | 25/25 | 完成 | 43/43 个测试通过，覆盖 TP_001～TP_040。TP_041（V3）没有测试 |
| SIM_NIGHTLY_REGRESSION_V2 | nightly 通过率 ≥ 90% | 96% | 进行中 | 手动回归：4102/4102（100%），`work/results_regress.md`。还没有每晚运行 |
| SIM_CODE_COVERAGE_V2 | line/toggle/FSM/branch/assertion 均 ≥ 90% | 97/92/100/94/95 | 完成 | line/toggle/FSM/branch/assertion = 100/98.78/100/100/100，cond 98.92。取 `tb_top` 一行，4102 次合并，没有排除项。cond 含 bind 语句里的最多 6 个条件，去掉后为 98.91。总表的 assertion 97.10 含 VCS 自带 UVM 库的 2 条 |
| SIM_FUNCTIONAL_COVERAGE_V2 | 功能覆盖率 ≥ 90% | 93% | 完成 | 100%（21 个 covergroup），`work/cov_report/dashboard.txt` |
| PRE_VERIFIED_SUB_MODULES_V2 | 子模块达到 V2 | FIFO 已达 V2 | 未开始 | 同 V1 |
| NO_HIGH_PRIORITY_ISSUES_PENDING | P0、P1 设计 bug 全部关闭 | 0 个未关闭 | 完成 | 本环境没有发现 RTL bug，未关闭 0 个。规格问题 Q1、Q4、Q5、Q6 仍待答复，不计为 bug |
| ALL_LOW_PRIORITY_ISSUES_ROOT_CAUSED | P2、P3 bug 已找到根因 | 2 个，已定位 | 完成 | RTL 0 个。环境和生成脚本的问题见文末，均已定位并修复 |
| DV_DOC_TESTPLAN_REVIEWED | 文档和 testplan 再次评审 | 2027-02-05，评审人姓名 | 未开始 | 需要人评审 |
| V3_FUNCTIONAL_CHECKLIST_SCOPED | 已评估 V3 工作量 | 约 2 周 | 进行中 | 剩余工作已列在文末，工期需要负责人估 |

## V3：最终 signoff

| 条目 | 要求 | 证据示例 | 状态 | 证据 |
|---|---|---|---|---|
| DESIGN_DELTAS_CAPTURED_V3 | 最后的设计变更已同步 | spec v1.2 已同步 | 未开始 |  |
| X_PROP_ANALYSIS_COMPLETED | 已开启 X-propagation 并处理结果 | `-xprop` 回归通过 | 完成 | `./run.py regress --xprop --seeds 5`（`-xprop=tmerge`），207/207，`work/results_regress_xprop.md`。六个子模块都已插入 X 传播，见 `work/build_xprop/xprop.log` |
| SIM_NIGHTLY_REGRESSION_AT_V3 | 多 seed 100% 通过，至少持续一周 | 02-10 至 02-17 全过 | 未开始 | 需要连续一周的每晚回归 |
| SIM_CODE_COVERAGE_AT_100 | 各项代码覆盖率 100% | 100%，含 4 条已批准的排除项 | 进行中 | cond 98.92、toggle 98.78，其余 100。没有批准任何排除项，未覆盖的原因见文末 |
| SIM_FUNCTIONAL_COVERAGE_AT_100 | 功能覆盖率 100% | 100% | 完成 | testplan 第 2 节的 20 个和新增的 1 个 covergroup 为 100%。忽略的 bin 都在代码里写了理由，理由未经设计方评审 |
| ALL_TODOS_RESOLVED | TB 中没有遗留 TODO | `grep` 结果为 0 | 完成 | `grep -rni -e TODO -e FIXME tb env seq tests sva gen run.py alt_sim.py` 结果为 0 |
| NO_TOOL_WARNINGS_THROWN | 编译和运行无 warning | 日志路径 | 完成 | VCS 编译 0 条（`work/build/compile.log`、`work/build_xprop/compile.log`），4309 份仿真日志 0 条 warning |
| TB_LINT_COMPLETE | TB lint 干净，waiver 已签字 | 0 error，waiver 已批准 | 进行中 | 0 条未处理，waiver 没有签字 |
| PRE_VERIFIED_SUB_MODULES_V3 | 子模块达到 V3 | FIFO 已达 V3 | 未开始 | 同 V1 |
| NO_ISSUES_PENDING | 设计和 TB 的 bug 全部关闭 | 0 个未关闭 | 进行中 | bug 0 个未关闭，规格问题 Q1、Q4、Q5、Q6 未答复，TP_041 未做 |

## 签字

| 阶段 | 评审人 | 日期 |
|---|---|---|
| V1 | | |
| V2 | | |
| V3 | | |

## 附：证据补充

**代码覆盖率缺口（全部，未排除，等评审）**

数字和位置取自 `work/cov_report/modinfo.txt`。

| 位置 | 未覆盖 | 原因 |
|---|---|---|
| `spu_sharpen_fx` 第 40 行，条件，3 种组合 | 中心为空且上一中心不是行尾时来了既不带 SOF 也不带原图标记的像素；处理像素后面紧跟原图像素；行中出现 SOF | 第一种只有复位后首个像素不带 SOF 才会发生。原图区总在行的左侧。标记由解包级保证正确 |
| `spu_in_unpack` 第 64 行，条件，1 种组合 | OTU 模式下直连仍处于开帧状态 | 模式只能在复位中修改 |
| `spu_3a_stats` 第 72 行，条件，1 种组合 | 行尾落在偶数列 | 宽度是 4 的倍数，行尾总在奇数列 |
| `spu_3a_stats` 四个 `sum[27:26]`，翻转 | 恒为 0 | 3A §5.4：最大值只需 26 位，高两位是余量 |
| `spu_in_unpack` 的 `boundary[0]`、`new_boundary[0]`、`frame_boundary[0]`，翻转 | 恒为 0 | 分屏边界由 `{split_x, 1'b0}` 拼成 |
| `spu_in_unpack` 的 `last_phase[0]`，翻转 | 恒为 1 | 末相位只有 1 和 3 |
| `spu_blc_dpc` 绿色通道的 `offset[0]`、`threshold[0]`，翻转 | 恒为 0 | 绿色偏置和门限由拼接 `1'b0` 得到 |
| `spu_wb_gain` 的 `red[7]`、`blue[7]`，翻转 | 恒为 0 | WB §5.3：红蓝最大 115 |
| `spu_sharpen_fx` 的 `threshold[7:3]`、`red[5]`、`blu[5]`、`gray_sum[0]`，翻转 | 恒为 0 | 门限最大 4，红蓝只有 5 位，灰度三项都乘 2 |

**执行中发现的问题（全部在环境侧，已修复）**

| 现象 | 原因 |
|---|---|
| `protocol_error` 各种子 WATCHDOG | 直连尺寸为 0 时，驱动没有通知"错误已注入" |
| `config_frame` 种子 3 在 WB 级不一致 | 激励让自动曝光开关晚到，违反 3A §3.2。已加 `[ENV]` 检查 |
| `dpc_split` 12 个种子没有启动 | 生成脚本算出负的像素值 |
| SOF 上没有长暂停 | 换帧时把已抽取的暂停清掉了 |
| `calc_disturb` 种子 1、3、4 的偏置不一致 | 3A 在 C0 取自动曝光开关时，激励还在随机改它 |

**独立审计找到的漏洞和补充（2027-01-01）**

| 审计编号 | 原来的漏洞 | 补充 |
|---|---|---|
| U24 | HREF 只在 VSYNC 第 1 拍重叠 | `spu_protocol_error_test` 加 `E_HELD`，`error_cg` 加 VSYNC 拍号，故障注入 14 |
| U25 | 复位释放时 VSYNC 总是无效 | `spu_reset_vsync_test`，两种极性，`reset_cg` 加释放时电平，故障注入 15 |
| S14、S15、S16 | 最大帧只有均匀画面 | `spu_stats_max_test`：全黑，上黑下白各半，3/4 白加 1/4 黑，3/4 黑加 1/4 白。`stats_cg` 区分这几类 |
| S36 | 计算中再来 `opu_frame_done` | `spu_calc_disturb_test`，同时送入新的一帧，`calc_disturb_cg` |
| A（N27、N38） | 白平衡从未在 C56 当拍使用新偏置 | `spu_frame_gap_test` 每个种子 31 帧首像素恰好在 C56 进入白平衡，偏置每帧都变，晚 1 拍必然改变像素。`frame_gap_cg` 加 bin，故障注入 16 |
| B（N9、N10） | 满比例比较的高位没有用到 | `spu_stats_max_test` 加两帧：暗点 N − 8,192 个，亮点 N − 131,072 个。`stats_cg` 加 bin |
| C（N16、N17） | 复位期间各级输入 ready 没有检查 | `sva/spu_ready_sva.sv`，BLC、WB、Gamma、锐化各一条 |

**V3 剩余工作**：TP_041（真实 CRU、PMU、OPU 联调），连续一周每晚回归，代码覆盖率排除项评审，lint waiver 评审，规格问题 Q1、Q4、Q5、Q6。
