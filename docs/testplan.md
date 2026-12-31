# <DUT 名> Test Plan

Spec 版本：`<填：文档名 + 版本>`　负责人：`<填>`　日期：`<填>`

## 1. Testpoints

| | ID | Spec 出处 | Feature | Testpoint | Stage | 激励 | 检查 | Pass/Fail 判据 | Test Type | Coverage Method | Test 名 | 优先级 | 状态 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **填什么** | 递增编号 | 文档 + 章节号 | 功能 / 子功能 | 小写下划线，不带 test | V1 / V2 / V3 | 发什么数据、什么配置 | 什么结果算对 | Self Checking / Signature Check / Check against RM / Assertion Check | Directed Self-Checking / Directed Non-Self-Checking / Constrained-Random | Testcase / Functional Coverage / Assertion Coverage / Code Coverage | 对应的 uvm_test | P0–P3 | 未开始 / 进行中 / 通过 |
| 示例 | TP_001 | FIR spec §2.1 | 基本数据通路 | `smoke` | V1 | 固定系数，送 16 个输入 | 输出与 RM 一致 | Check against RM | Directed Non-Self-Checking | Testcase | `fir_smoke_test` | P0 | 通过 |
| 示例 | TP_002 | FIR spec §4.1 | 寄存器 / 复位值 | `csr_hw_reset` | V1 | 复位后读所有寄存器 | 读值等于 spec 复位值 | Self Checking | Directed Self-Checking | Testcase | `fir_csr_reset_test` | P0 | 通过 |
| 示例 | TP_003 | FIR spec §3.2 | 输出 / 饱和 | `output_saturation` | V2 | 极值系数 × 极值输入，正负都触发 | 钳位到最大或最小值，不回绕 | Check against RM | Constrained-Random | Functional Coverage | `fir_sat_test` | P0 | 进行中 |
| 示例 | TP_004 | FIR spec §3.4 | 握手 / backpressure | `output_backpressure` | V2 | 随机拉低 out_ready | 等待期间 valid 和 data 不变，不丢数据 | Check against RM + Assertion Check | Constrained-Random | Functional Coverage | `fir_bp_test` | P0 | 未开始 |
| 示例 | TP_005 | FIR spec §2.3 | 复位 / 运行中复位 | `reset_during_traffic` | V2 | 传输中随机插入复位 | 复位后无残留数据，后续结果正确 | Check against RM | Constrained-Random | Functional Coverage | `fir_reset_test` | P1 | 未开始 |
| | TP_001 | | | | | | | | | | | | |
| | TP_002 | | | | | | | | | | | | |
| | TP_003 | | | | | | | | | | | | |
| | TP_004 | | | | | | | | | | | | |
| | TP_005 | | | | | | | | | | | | |

## 2. Covergroups

| | Covergroup | Coverpoints 和 bins | Cross | 采样时机 | 对应 ID |
|---|---|---|---|---|---|
| **填什么** | 以 `_cg` 结尾，与代码同名 | 要覆盖的变量和取值 | 要组合覆盖的变量 | monitor 采到什么时采样 | testpoint ID |
| 示例 | `output_sat_cg` | 饱和类型 {无, 正, 负}；tap 数 {最小, 中间, 最大} | 饱和类型 × tap 数 | 每笔输出完成 | TP_003 |
| 示例 | `handshake_cg` | 等待周期 {0, 1, 2–7, ≥8} | 无 | 每次输出握手完成 | TP_004 |
| 示例 | `reset_cg` | 复位时状态 {空闲, 输入中, 输出中} | 无 | 每次复位有效 | TP_005 |
| | | | | | |
| | | | | | |
| | | | | | |
