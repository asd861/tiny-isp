# <DUT 名> 验证 Checklist

**状态填：** 未开始 / 进行中 / 完成 / Waived / N/A
**证据填：** 报告路径、数字、commit 或链接；Waived 和 N/A 写理由

## V1：环境可用，smoke 通过

| 条目 | 要求 | 证据示例 | 状态 | 证据 |
|---|---|---|---|---|
| DV_DOC_DRAFT_COMPLETED | 验证文档初稿：目标、策略、TB 结构 | `doc/dv.md` | | |
| TESTPLAN_COMPLETED | testpoint 和 covergroup 已写完 | `testplan.md`，25 条 | | |
| TB_TOP_CREATED | 顶层例化 DUT，主要接口已连接 | `tb/tb_top.sv` | | |
| PRELIMINARY_ASSERTION_CHECKS_ADDED | 已有的接口断言已接入 | `tb/fir_sva.sv` 已 bind | | |
| SIM_TB_ENV_CREATED | UVM env 含 agent，并连到 scoreboard | commit `a1b2c3d` | | |
| SIM_RAL_MODEL_GEN_AUTOMATED | RAL 自动生成并例化 | `make ral` | | |
| CSR_CHECK_GEN_AUTOMATED | CSR 检查自动生成并 bind | N/A：只有 4 个寄存器，手写 | | |
| TB_GEN_AUTOMATED | TB 自动生成（适用时） | N/A：TB 手写 | | |
| SIM_SMOKE_TEST_PASSING | 主数据通路 smoke 通过 | `fir_smoke_test`，seed 1 | | |
| SIM_CSR_MEM_TEST_SUITE_PASSING | 寄存器和 memory 测试通过 | reset、bit bash 均通过 | | |
| SIM_ALT_TOOL_SETUP | smoke 在第二个仿真器上通过 | N/A：只有 VCS license | | |
| SIM_SMOKE_REGRESSION_SETUP | smoke 集定期运行 | 每次 push 触发 | | |
| SIM_NIGHTLY_REGRESSION_SETUP | 多 seed 随机 nightly，建议每个 test 100 次 | 12 个 test × 100 seed | | |
| SIM_COVERAGE_MODEL_ADDED | 代码覆盖率已开，covergroup 外壳已建 | `fir_cov.sv` | | |
| TB_LINT_SETUP | TB lint 定期运行 | 0 error，3 条 waiver | | |
| PRE_VERIFIED_SUB_MODULES_V1 | 单独验证的子模块达到 V1 | FIFO 已达 V2 | | |
| DESIGN_SPEC_REVIEWED | 设计 spec 已评审 | 2027-01-10，评审人姓名 | | |
| TESTPLAN_REVIEWED | testplan 已和设计方评审 | 会议纪要链接 | | |
| STD_TEST_CATEGORIES_PLANNED | 已考虑错误、功耗、性能、调试、压力类测试 | 新增 TP_020–TP_024 | | |
| V2_CHECKLIST_SCOPED | 已评估 V2 工作量 | 约 3 周 | | |

## V2：功能测试完成

| 条目 | 要求 | 证据示例 | 状态 | 证据 |
|---|---|---|---|---|
| DESIGN_DELTAS_CAPTURED_V2 | 设计变更已同步到文档和 testplan | spec v1.1 已同步 | | |
| DV_DOC_COMPLETED | 验证文档完整 | `doc/dv.md` v1.0 | | |
| FUNCTIONAL_COVERAGE_IMPLEMENTED | 所有 covergroup 已实现并采样 | 6/6 | | |
| ALL_INTERFACES_EXERCISED | 所有端口已连接并有激励 | 端口 toggle 报告 | | |
| ALL_ASSERTION_CHECKS_ADDED | 计划内断言全部启用 | 15/15 | | |
| SIM_TB_ENV_COMPLETED | scoreboard 做端到端检查 | 注入 bug 后能报错 | | |
| SIM_ALL_TESTS_PASSING | 所有 test 至少一个 seed 通过 | 25/25 | | |
| SIM_NIGHTLY_REGRESSION_V2 | nightly 通过率 ≥ 90% | 96% | | |
| SIM_CODE_COVERAGE_V2 | line/toggle/FSM/branch/assertion 均 ≥ 90% | 97/92/100/94/95 | | |
| SIM_FUNCTIONAL_COVERAGE_V2 | 功能覆盖率 ≥ 90% | 93% | | |
| PRE_VERIFIED_SUB_MODULES_V2 | 子模块达到 V2 | FIFO 已达 V2 | | |
| NO_HIGH_PRIORITY_ISSUES_PENDING | P0、P1 设计 bug 全部关闭 | 0 个未关闭 | | |
| ALL_LOW_PRIORITY_ISSUES_ROOT_CAUSED | P2、P3 bug 已找到根因 | 2 个，已定位 | | |
| DV_DOC_TESTPLAN_REVIEWED | 文档和 testplan 再次评审 | 2027-02-05，评审人姓名 | | |
| V3_FUNCTIONAL_CHECKLIST_SCOPED | 已评估 V3 工作量 | 约 2 周 | | |

## V3：最终 signoff

| 条目 | 要求 | 证据示例 | 状态 | 证据 |
|---|---|---|---|---|
| DESIGN_DELTAS_CAPTURED_V3 | 最后的设计变更已同步 | spec v1.2 已同步 | | |
| X_PROP_ANALYSIS_COMPLETED | 已开启 X-propagation 并处理结果 | `-xprop` 回归通过 | | |
| SIM_NIGHTLY_REGRESSION_AT_V3 | 多 seed 100% 通过，至少持续一周 | 02-10 至 02-17 全过 | | |
| SIM_CODE_COVERAGE_AT_100 | 各项代码覆盖率 100% | 100%，含 4 条已批准的排除项 | | |
| SIM_FUNCTIONAL_COVERAGE_AT_100 | 功能覆盖率 100% | 100% | | |
| ALL_TODOS_RESOLVED | TB 中没有遗留 TODO | `grep` 结果为 0 | | |
| NO_TOOL_WARNINGS_THROWN | 编译和运行无 warning | 日志路径 | | |
| TB_LINT_COMPLETE | TB lint 干净，waiver 已签字 | 0 error，waiver 已批准 | | |
| PRE_VERIFIED_SUB_MODULES_V3 | 子模块达到 V3 | FIFO 已达 V3 | | |
| NO_ISSUES_PENDING | 设计和 TB 的 bug 全部关闭 | 0 个未关闭 | | |

## 签字

| 阶段 | 评审人 | 日期 |
|---|---|---|
| V1 | | |
| V2 | | |
| V3 | | |
