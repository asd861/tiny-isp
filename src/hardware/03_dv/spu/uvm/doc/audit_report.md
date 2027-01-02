# SPU UVM 环境与 checklist 独立审计报告

日期：2027-01-01。对象：`src/hardware/03_dv/spu/uvm/`。仓库没有改动，所有编译和仿真都在 `scratchpad/audit/` 的副本里完成（VCS Y-2026.03）。

## 1. 结论

| 阶段 | 结论 |
|---|---|
| V1 | 未达到，checklist 也没有声称达到。已勾的条目除一条外都属实。`V2_CHECKLIST_SCOPED` 应改为"进行中" |
| V2 | 未达到，checklist 也没有声称达到。已勾的条目属实，数字都能复现。环境有 6 个实测漏洞，应先补 |
| V3 | 未达到。已勾的 4 条属实。功能覆盖率 100% 不代表没有漏洞，见第 5 节 |

- 没有发现 RTL 错误。顶层接线逐行核对全部正确。
- 没有发现伪造或夸大的回归证据。
- 注入 134 个 RTL 错误，抓到 113 个。漏掉的 21 个里，14 个等价或在 SPU 内不可达，1 个改动本身无效，**6 个是真实漏洞**。有效变异检出率 113/119（95%）。

## 2. 需要处理的事项（按优先级）

1. **大帧的过亮、过暗计数没有验证**（S14、S15、S16）。最大帧只有"均匀随机"和"全白"两种。全白走满比例特判，绕过除法。把 `n_lo` 或 `n_hi` 的高 5 位去掉，或让计数停在 131,072，全部测试照样通过。3A §A.3 明确要求全黑的最大帧，环境没有做。
   已试过补法：加三帧 1020 × 1020（全黑；上半黑、下半白；前 3/4 白、后 1/4 黑），原 RTL 通过，三个变异全部被抓到，仿真不到 1 分钟。
2. **HREF 与持续中的 VSYNC 重叠没有测**（U24）。UNP §5.5 规定只要 `H && V` 就置故障。驱动只在 VSYNC 第一拍制造重叠，第二拍以后从未出现。
3. **复位释放时 VSYNC 已经有效没有测**（U25）。UNP §5.2 规定"复位后视前一拍无效"。驱动在复位期间总把 VSYNC 放回无效。
4. **3A 计算期间重复的 `opu_frame_done` 没有测**（S36）。3A §5.8 规定"不重启"。checklist 把它列为"激励不制造"，但规格定义了模块的反应，应补一个关闭 `[ENV]` 检查的定向测试，或写成正式 waiver。
5. `V2_CHECKLIST_SCOPED` 改为"进行中"，或补上工作量估计。
6. 代码覆盖率缺口表不完整，见第 6 节。

## 3. Checklist 逐条审计

"属实"指状态与模板要求和证据都一致。

### V1

| 条目 | 填写状态 | 判定 | 依据 |
|---|---|---|---|
| DV_DOC_DRAFT_COMPLETED | 完成 | 属实 | `doc/dv.md` 有目标、策略、结构、弱点。"没有读过 SPU 的 RTL"无法核实 |
| TESTPLAN_COMPLETED | 完成 | 属实 | 实数 41 个 testpoint、20 个 covergroup。缺第 2 节 1～4 的内容 |
| TB_TOP_CREATED | 完成 | 属实 | 逐个核对 50 个端口，与 `spu.v` 的名字和位宽一致 |
| PRELIMINARY_ASSERTION_CHECKS_ADDED | 完成 | 属实 | 三个断言文件均已 bind，覆盖率库里有触发记录 |
| SIM_TB_ENV_CREATED | 完成 | 属实 | 5 个 agent、4 个级间 monitor、scoreboard 都在。证据如实写明没有提交 |
| SIM_RAL_MODEL_GEN_AUTOMATED | N/A | 理由成立 | SPU 没有寄存器总线 |
| CSR_CHECK_GEN_AUTOMATED | N/A | 理由成立 | 同上 |
| TB_GEN_AUTOMATED | N/A | 理由成立 | 模板的示例就是这种写法 |
| SIM_SMOKE_TEST_PASSING | 完成 | 属实 | 日志 6/6。我用种子 7001 重跑 6/6 |
| SIM_CSR_MEM_TEST_SUITE_PASSING | N/A | 理由成立 | RTL 中没有寄存器组和 memory |
| SIM_ALT_TOOL_SETUP | 完成 | 属实 | 原日志早于两个环境文件的最后修改（约 14:16，`spu_output_agents.svh` 为 14:41）。我对当前代码重跑 6/6。工具只在临时目录，版本是开发快照 `v5.054-62`，清理后别人无法复现 |
| SIM_SMOKE_REGRESSION_SETUP | 进行中 | 属实 | 没有定期触发 |
| SIM_NIGHTLY_REGRESSION_SETUP | 进行中 | 属实 | 没有定期触发 |
| SIM_COVERAGE_MODEL_ADDED | 完成 | 属实 | `cm_hier.cfg` 只排除环境自己的模块 |
| TB_LINT_SETUP | 进行中 | 属实 | 重跑 0 条未处理、7 类 waiver |
| PRE_VERIFIED_SUB_MODULES_V1 | 未开始 | 属实 | 子模块平台存在，没有按本 checklist 评定 |
| DESIGN_SPEC_REVIEWED | 未开始 | 属实 | 需要人 |
| TESTPLAN_REVIEWED | 未开始 | 属实 | 需要人 |
| STD_TEST_CATEGORIES_PLANNED | 完成 | 属实 | 引用的 testpoint 都存在，功耗与调试的空缺已说明 |
| V2_CHECKLIST_SCOPED | 完成 | **过于乐观** | 只列了剩余事项，没有工作量（模板示例"约 3 周"）。V3 的同类条目因工期未估而填"进行中"，两处标准不一 |

### V2

| 条目 | 填写状态 | 判定 | 依据 |
|---|---|---|---|
| DESIGN_DELTAS_CAPTURED_V2 | 进行中 | 属实 | `spu.md`、`spu.v`、`filelist.f` 的改动都没有提交 |
| DV_DOC_COMPLETED | 进行中 | 属实 | 未评审 |
| FUNCTIONAL_COVERAGE_IMPLEMENTED | 完成 | 属实 | 20/20 有采样。个别项采样的是意图，见第 6 节 |
| ALL_INTERFACES_EXERCISED | 完成 | 属实 | `modinfo.txt`：端口 50/50，372/372 |
| ALL_ASSERTION_CHECKS_ADDED | 完成 | 属实 | 52 条减去 UVM 库 3 条为 49 条，失败 0。cover 13/13 |
| SIM_TB_ENV_COMPLETED | 完成 | 属实 | 重跑 13/13。我另做 134 个 RTL 变异，达到"注入 bug 后能报错"，但有 6 个漏洞 |
| SIM_ALL_TESTS_PASSING | 完成 | 属实 | 39 个测试都有通过日志 |
| SIM_NIGHTLY_REGRESSION_V2 | 进行中 | 属实 | 从原始日志数出 3801/3801 |
| SIM_CODE_COVERAGE_V2 | 完成 | 属实 | 由 `merged.vdb` 重新出报告，100/98.40/100/100/100，cond 97.39 |
| SIM_FUNCTIONAL_COVERAGE_V2 | 完成 | 属实 | 重新出报告为 100% |
| PRE_VERIFIED_SUB_MODULES_V2 | 未开始 | 属实 | |
| NO_HIGH_PRIORITY_ISSUES_PENDING | 完成 | 属实 | 我也没有发现 RTL 错误 |
| ALL_LOW_PRIORITY_ISSUES_ROOT_CAUSED | 完成 | 属实 | 第一次回归 3789/3801，12 个失败都是 `dpc_split`，与说明一致 |
| DV_DOC_TESTPLAN_REVIEWED | 未开始 | 属实 | 需要人 |
| V3_FUNCTIONAL_CHECKLIST_SCOPED | 进行中 | 属实 | |

### V3

| 条目 | 填写状态 | 判定 | 依据 |
|---|---|---|---|
| DESIGN_DELTAS_CAPTURED_V3 | 未开始 | 属实 | |
| X_PROP_ANALYSIS_COMPLETED | 完成 | 属实 | 原始日志 191/191，六个模块都已插入。我用种子 9101 重跑 38/38 |
| SIM_NIGHTLY_REGRESSION_AT_V3 | 未开始 | 属实 | |
| SIM_CODE_COVERAGE_AT_100 | 进行中 | 属实 | 原因表不完整，见第 6 节 |
| SIM_FUNCTIONAL_COVERAGE_AT_100 | 完成 | 属实 | 数字正确，忽略项我逐条核对均合理 |
| ALL_TODOS_RESOLVED | 完成 | 属实 | 重跑命令结果为 0，另查 XXX、HACK、TBD 也没有 |
| NO_TOOL_WARNINGS_THROWN | 完成 | 属实 | VCS 编译 0 条，3992 份日志 0 条。Verilator 编译用 `-Wno-lint -Wno-style` 关掉了警告，不在此列 |
| TB_LINT_COMPLETE | 进行中 | 属实 | 没有签字 |
| PRE_VERIFIED_SUB_MODULES_V3 | 未开始 | 属实 | |
| NO_ISSUES_PENDING | 进行中 | 属实 | |

签字栏为空，没有替人勾选的条目。

## 4. 回归证据

- `work/runs/` 有 3992 份日志（3801 + 191）。每份都有唯一的 `SPU_RESULT PASSED`，错误、致命、警告计数为 0，五级比对数均大于 0，种子和测试名与目录一致。
- **时间顺序**：`gen.py` 和 `run.py` 在 15:16 改过，晚于两次回归、故障注入和覆盖率。我用当前 `gen.py` 重新生成全部 3992 份 `scen.txt`，逐字相同，所以结果仍然有效。`px.bin` 已被脚本删除，不能直接比。
- **新种子**：种子 9001～9008 跑全部 38 个测试，304/304 通过。304 次的覆盖率：line 100、cond 96.74、toggle 96.35、功能 99.44（没跑最大帧，所以略低）。
- **随机稳定**：38 个测试各取种子 1～3 重跑，114 次的结束时间和比对数与原日志全部相同。
- `smoke`、`frame_size_max` 等测试的数据量基本固定，换种子只改变像素值。

## 5. 注入 RTL 错误

每个错误单独改一处，用 38 个测试的种子 5001 跑一遍。漏掉的再加跑最大帧或更多种子。未改动的 RTL 全部通过。

### 真实漏洞

| 编号 | 错误 | 缺少的检查 |
|---|---|---|
| U24 | VSYNC 持续期间 HREF 有效，不报故障 | `E_OVERLAP` 增加"VSYNC 第 2 拍以后"的情况，`error_cg` 加对应的 bin |
| U25 | `v_prev` 不复位 | 复位期间保持 VSYNC 有效并跨过释放沿，检查仍能开帧 |
| S14 | `n_lo` 高 5 位丢失 | 全黑的最大帧 |
| S15 | `n_hi` 高 5 位丢失 | 过亮点超过 8,192 但不满的帧 |
| S16 | 统计停在 131,072 个样本 | 上下内容不同的最大帧 |
| S36 | 计算中再来 `opu_frame_done` 会重启 | 定向测试，期望仍在原来的 C56 发布一次 |

另有两处检出偏弱：U12（首个 VSYNC 与 HREF 重叠）16 个种子只抓到 9 个，100 个种子足够；S13、S30、S32 只有 `frame_size_max` 一个测试能抓到。

### 全表

| 编号 | 错误 | 结果 | 抓到它的测试（最多列 3 个），或漏掉的原因 |
|---|---|---|---|
| U1 | LSB-first nibble order wrong | 抓到 12/38 | direct_format[PIXEL] direct_gaps[PIXEL] direct_overflow[PIXEL] |
| U2 | Gray8 blue bits wrong | 抓到 13/38 | config_frame[PIXEL] direct_format[PIXEL] direct_gaps[PIXEL] |
| U3 | split boundary <= | 抓到 37/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| U4 | split column not latched | 抓到 34/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| U5 | VSYNC level instead of edge | 抓到 18/38 | config_frame[WATCHDOG] default_config[WATCHDOG] direct_format[WATCHDOG] |
| U7 | no overflow fault | 抓到 2/38 | direct_overflow[EXTRA,ERR] protocol_error[EXTRA] |
| U8 | pending word dropped on fault | 抓到 1/38 | protocol_error[ERR,SVA] |
| U9 | VSYNC clears the fault | 抓到 2/38 | direct_overflow[EXTRA,ERR] protocol_error[EXTRA] |
| U10 | OTU EOL error ignored | 抓到 1/38 | protocol_error[EXTRA,OTU_ERR] |
| U11 | height 0 not checked | 抓到 1/38 | protocol_error[EXTRA,OTU_ERR] |
| U12 | sync overlap not a fault | 抓到 9/16 | protocol_error[EXTRA]（16 个种子中的 9 个；首轮种子未抓到） |
| U13 | data outside frame not a fault | 抓到 1/38 | protocol_error[EXTRA] |
| U14 | VSYNC in frame not a fault | 抓到 1/38 | protocol_error[EXTRA] |
| U15 | col_cnt not reset | 抓到 38/38 | ae_loop[WATCHDOG] ae_target[WATCHDOG] backpressure[WATCHDOG] |
| U16 | phase not reset | 抓到 13/38 | default_config[WATCHDOG] direct_format[WATCHDOG] direct_gaps[WATCHDOG] |
| U17 | unpack slot no replace in same clock | 抓到 2/38 | direct_overflow[WATCHDOG] latency[LATENCY] |
| U18 | frame height MSB lost | 抓到 1/38 | frame_size[WATCHDOG] |
| U19 | split_x MSB lost | 抓到 2/38 | reset_traffic[PIXEL] split[PIXEL] |
| U20 | direct state not cleared in OTU mode | 漏掉 | 等价：模式只能在复位中改，OTU 模式下 direct_take 已被屏蔽 |
| U21 | OTU ready in direct mode | 抓到 19/38 | config_frame[SVA] default_config[SVA] direct_format[SVA] |
| U22 | OTU SOF error ignored | 抓到 1/38 | protocol_error[EXTRA,OTU_ERR] |
| U23 | LEFT_RAW from OTU | 抓到 32/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| B1 | left neighbour across rows | 抓到 20/38 | ae_loop[PIXEL,STATS] backpressure[PIXEL] blc[PIXEL,STATS] |
| B2 | green threshold not doubled | 抓到 25/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL,STATS] |
| B3 | right hot compare >= | 抓到 24/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| B4 | average rounds up | 抓到 26/38 | ae_loop[PIXEL,STATS] backpressure[PIXEL] blc[PIXEL] |
| B5 | repaired value fed back | 抓到 26/38 | ae_loop[PIXEL,STATS] backpressure[PIXEL] blc[PIXEL] |
| B6 | config latched while SOF waits | 漏掉 | 等价：等待中的 SOF 之前，中心只可能是行尾，不用配置 |
| B7 | threshold not latched | 抓到 24/38 | ae_loop[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| B8 | DPC applied to original pixel | 抓到 22/38 | backpressure[PIXEL,RAW] blc[PIXEL,RAW] config_frame[PIXEL,RAW] |
| B9 | BLC wraps | 抓到 25/38 | backpressure[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| B10 | DPC on last pixel of row | 抓到 21/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| B11 | row end does not drain | 抓到 38/38 | ae_loop[WATCHDOG] ae_target[WATCHDOG] backpressure[WATCHDOG] |
| B12 | p1_valid not reset | 抓到 38/38 | ae_loop[SVA] ae_target[SVA] backpressure[SVA] |
| B13 | reset value of frame_cfg | 漏掉 | SPU 内不可达：复位后第一个像素必带 SOF |
| B14 | BLC on original pixel | 抓到 23/38 | backpressure[PIXEL,RAW] blc[PIXEL,RAW] config_frame[PIXEL,RAW] |
| B15 | BLC ready loses one slot | 抓到 2/38 | direct_overflow[WATCHDOG] protocol_error[ERR] |
| B16 | neighbour sum loses carry | 抓到 26/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| B17 | first pixel uses old offset | 抓到 25/38 | backpressure[PIXEL,STATS] blc[PIXEL,STATS] config_frame[PIXEL,STATS] |
| W1 | fraction rounded once | 抓到 26/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| W2 | red 32 wraps | 抓到 16/38 | ae_loop[PIXEL] ae_target[PIXEL] config_frame[PIXEL] |
| W3 | lower gain limit 0 | 抓到 21/38 | backpressure[PIXEL] blc[PIXEL] config_frame[PIXEL,STATS] |
| W4 | upper gain limit | 抓到 11/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| W5 | manual mode uses offset | 抓到 23/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| W6 | WB on original pixel | 抓到 24/38 | backpressure[PIXEL,RAW] blc[PIXEL,RAW] config_frame[PIXEL,RAW] |
| W7 | RAW first pixel does not latch | 抓到 19/38 | backpressure[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| W8 | WB reset synchronous | 抓到 38/38 | ae_loop[SVA] ae_target[SVA] backpressure[SVA] |
| W9 | WB ready loses its slot | 抓到 4/38 | config_frame[WATCHDOG] direct_overflow[WATCHDOG] protocol_error[WATCHDOG] |
| W10 | first pixel uses old gain | 抓到 27/38 | ae_loop[PIXEL,STATS] ae_target[PIXEL,STATS] backpressure[PIXEL,STATS] |
| S1 | bright limit 241 | 抓到 9/38 | ae_loop[STATS] ae_target[STATS] direct_format[STATS] |
| S2 | dark limit 14 | 漏掉 | 等价：RGB565 亮度不可能等于 15 |
| S3 | dark limit 16 | 抓到 23/38 | ae_loop[STATS] blc[STATS] config_frame[STATS] |
| S4 | G8 not replicated | 抓到 37/38 | ae_loop[STATS] ae_target[PIXEL,STATS] backpressure[STATS] |
| S5 | full clip before N=0 | 抓到 24/38 | backpressure[STATS] blc[STATS] config_frame[STATS] |
| S6 | (bypass only) | 漏掉 | 等价：商已强制为 255 |
| S7 | equal to lower target steps | 抓到 3/38 | ae_target[PIXEL,STATS] blc[PIXEL,STATS] reset_traffic[STATS] |
| S8 | +7 wraps | 抓到 1/38 | ae_loop[PIXEL,STATS] |
| S9 | inverted target not held | 抓到 1/38 | ae_target[PIXEL,STATS] |
| S10 | AE switch read at publish | 抓到 31/38 | ae_loop[PIXEL,STATS] ae_target[PIXEL,STATS] backpressure[PIXEL,STATS] |
| S11 | upper target not latched | 抓到 17/38 | ae_loop[PIXEL,STATS] ae_target[PIXEL,STATS] blc[PIXEL,STATS] |
| S12 | stats_done 1 clock late | 抓到 38/38 | ae_loop[SVA,STATS] ae_target[SVA,STATS] backpressure[SVA,STATS] |
| S13 | sum_y loses top bits | 抓到 1/39 | frame_size_max[STATS]（只有这个测试能抓到） |
| S14 | n_lo loses top 5 bits | 漏掉 | 真实漏洞 |
| S15 | n_hi loses top 5 bits | 漏掉 | 真实漏洞 |
| S16 | counting stops at 131072 samples | 漏掉 | 真实漏洞 |
| S17 | grid not restarted at SOF | 漏掉 | SPU 内不可达：帧总是完整的，奇偶位已回零 |
| S18 | sum_r not cleared at SOF | 抓到 29/38 | ae_loop[STATS] ae_target[STATS] backpressure[STATS] |
| S19 | empty event keeps old sums | 抓到 1/38 | done_no_video[STATS] |
| S20 | 3A ignores ready | 抓到 31/38 | ae_loop[STATS] ae_target[PIXEL,STATS] backpressure[STATS] |
| S21 | clip_lo not reset | 抓到 38/38 | ae_loop[SVA] ae_target[SVA] backpressure[SVA] |
| S22 | AE steps with N = 0 | 抓到 21/38 | backpressure[PIXEL,STATS] blc[PIXEL,STATS] config_frame[STATS] |
| S23 | 3A counts original pixels | 抓到 26/38 | backpressure[STATS] blc[PIXEL,STATS] config_frame[STATS] |
| S24 | odd rows counted | 抓到 37/38 | ae_loop[STATS] ae_target[PIXEL,STATS] backpressure[STATS] |
| S25 | first sample not in n_hi | 抓到 19/38 | ae_target[STATS] direct_format[STATS] direct_overflow[STATS] |
| S26 | sample guard removed | 漏掉 | 合法尺寸下不可达 |
| S27 | empty event keeps old switch | 抓到 1/38 | done_no_video[STATS] |
| G1 | night clip missing | 抓到 20/38 | backpressure[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| G2 | sRGB segment border | 漏掉 | 等价：v=28 两段都得 45 |
| G3 | S-curve border | 抓到 14/38 | blc[PIXEL] config_frame[PIXEL] direct_format[PIXEL] |
| G4 | B not replicated | 抓到 25/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| G5 | config follows port while SOF waits | 漏掉 | 等价：SOF 像素直接用端口值，等待期间没有别的像素使用 |
| G6 | gamma on original pixel | 抓到 20/38 | backpressure[PIXEL,RAW] blc[PIXEL,RAW] config_frame[PIXEL,RAW] |
| G7 | gamma config not latched | 抓到 33/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| G8 | full not reset | 抓到 38/38 | ae_loop[SVA] ae_target[SVA] backpressure[SVA] |
| G9 | gamma ready loses its slot | 抓到 3/38 | config_frame[WATCHDOG] direct_overflow[WATCHDOG] protocol_error[ERR] |
| H1 | coring <= | 抓到 18/38 | backpressure[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| H2 | rounds to zero | 抓到 17/38 | ae_loop[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| H3 | threshold code 3 = 3 | 抓到 10/38 | direct_format[PIXEL] direct_overflow[PIXEL] dpc_split[PIXEL] |
| H4 | neighbour across rows | 抓到 21/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| H5 | right RAW neighbour used | 漏掉 | SPU 内不可达：原图区总在行左侧 |
| H6 | SOF does not cut window | 漏掉 | SPU 内不可达：SOF 前必为 EOL |
| H7 | left RAW neighbour used | 抓到 14/38 | blc[PIXEL] dpc_edge[PIXEL] dpc_split[PIXEL] |
| H8 | red limit 63 | 抓到 24/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| H9 | edge without abs | 抓到 20/38 | backpressure[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| H10 | sharpen config not latched | 抓到 34/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| H11 | row end does not drain | 抓到 38/38 | ae_loop[WATCHDOG] ae_target[WATCHDOG] backpressure[WATCHDOG] |
| H12 | last pixel uses new mode | 抓到 2/38 | config_frame[PIXEL] random[PIXEL] |
| H13 | effects on original pixel | 抓到 20/38 | backpressure[PIXEL,RAW] blc[PIXEL,RAW] config_frame[PIXEL,RAW] |
| H14 | sharpen ready loses a slot | 抓到 2/38 | direct_overflow[WATCHDOG] protocol_error[ERR] |
| H15 | gray rounds | 抓到 21/38 | blc[PIXEL] config_frame[PIXEL] direct_gaps[PIXEL] |
| H16 | center_valid not reset | 抓到 38/38 | ae_loop[SVA] ae_target[SVA] backpressure[SVA] |
| T1 | G and B gain swapped | 抓到 25/38 | backpressure[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| T2 | strength and threshold swapped | 抓到 28/38 | ae_loop[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| T3 | clip_hi and clip_lo swapped | 抓到 35/38 | ae_loop[STATS] ae_target[STATS] backpressure[STATS] |
| T4 | targets swapped | 抓到 29/38 | ae_loop[PIXEL,STATS] ae_target[PIXEL,STATS] backpressure[PIXEL,STATS] |
| T5 | enables swapped | 抓到 21/38 | backpressure[PIXEL] blc[PIXEL] config_frame[PIXEL] |
| T6 | R and B mean swapped | 抓到 36/38 | ae_loop[STATS] ae_target[STATS] backpressure[STATS] |
| T7 | polarities swapped | 抓到 11/38 | config_frame[WATCHDOG] direct_format[WATCHDOG] direct_overflow[WATCHDOG] |
| T8 | offset and threshold swapped | 抓到 28/38 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| T9 | EOL wire to gamma lost | 抓到 38/38 | ae_loop[SVA,PIXEL] ae_target[SVA,PIXEL] backpressure[SVA,PIXEL] |
| T10 | tuser bits swapped | 抓到 38/38 | ae_loop[PIXEL,SVA] ae_target[SVA,PIXEL] backpressure[PIXEL,SVA] |
| T11 | split_x bit 0 lost | 抓到 22/38 | blc[PIXEL] config_frame[PIXEL] direct_format[PIXEL] |
| P1 | 3A ready tied high | 抓到 32/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| P2 | 3A data before WB | 抓到 38/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| P3 | loop open | 抓到 19/38 | ae_loop[PIXEL] ae_target[PIXEL] backpressure[PIXEL] |
| U24 | H during a held VSYNC not a fault | 漏掉 | 真实漏洞 |
| U25 | v_prev not reset | 漏掉 | 真实漏洞 |
| U26 | gray format applied to OTU | 抓到 4/38 | otu_input[PIXEL,RAW] reset_state[PIXEL] split[PIXEL] |
| U27 | col_cnt 9 bits | 抓到 2/38 | frame_size[PIXEL,SVA] split[PIXEL,SVA] |
| U28 | row restarts at 1 | 抓到 33/38 | ae_loop[WATCHDOG] ae_target[WATCHDOG] backpressure[WATCHDOG] |
| U29 | pins can stop OTU mode | 抓到 32/38 | ae_loop[WATCHDOG] ae_target[WATCHDOG] backpressure[WATCHDOG] |
| U30 | gap restarts the pixel | 抓到 12/38 | config_frame[PIXEL] default_config[PIXEL] direct_format[PIXEL] |
| S28 | (second frame_done in calc, no restart path) | 漏掉 | 改动本身无作用（无效变异） |
| S29 | state not reset | 抓到 38/38 | ae_loop[SVA,STATS] ae_target[SVA,STATS] backpressure[SVA,STATS] |
| S30 | divisor loses top bit | 抓到 1/39 | frame_size_max[STATS]（只有这个测试能抓到） |
| S31 | ae_delta not reset | 抓到 38/38 | ae_loop[SVA] ae_target[SVA] backpressure[SVA] |
| S32 | sum_r loses top bits | 抓到 1/39 | frame_size_max[STATS]（只有这个测试能抓到） |
| S33 | green weight 1 | 抓到 37/38 | ae_loop[STATS] ae_target[PIXEL,STATS] backpressure[STATS] |
| S35 | empty event keeps old target | 漏掉 | 等价：N=0 时不用目标值 |
| S36 | second frame_done restarts the calculation | 漏掉 | 真实漏洞（规格定义的违例保护） |
| H17 | abs missing in coring | 抓到 13/38 | direct_format[PIXEL] direct_overflow[PIXEL] dpc_split[PIXEL] |
| H18 | sign bit wrong | 抓到 14/38 | backpressure[PIXEL] blc[PIXEL] direct_format[PIXEL] |
| G11 | gamma reset setting | 漏掉 | SPU 内不可达：复位后第一个像素必带 SOF |
| H19 | sharpen reset setting | 漏掉 | SPU 内不可达：同上 |
编号：U 解包，B 黑电平与坏点，W 白平衡，S 3A，G Gamma，H 锐化，P 四级连线，T 顶层连线。

## 6. 覆盖率

**忽略项：** 没有发现不合理的。
- `wb_gain_cg`：穷举全部分量值，忽略的组合确实不会出现，也没有漏忽略。
- `stats_cg`、`ae_step_cg`、`dpc_cg`、`error_cg`：与规格一致。
- `config_change_cg`：Gamma、锐化在帧首等待中改动，规格第 3 节确实禁止。
- `sharpen_pos_cg` 长度 1：分屏列为偶数，宽为 4 的倍数，确实送不进去。
- 代码覆盖率没有排除文件（`.el`）。

**采样问题：** 都不影响比对结果。
- `frame_gap_cg` 的延迟采样的是计划值，发生在脉冲之前。我另加探针实测，2～8 拍都真实出现，数值可信。
- `reset_cg` 采样的是计划状态。`error_cg` 的溢出项把"有待送像素"写死为 1。
- `stats_cg`、`ae_step_cg`、`split_cg`、`stage_enable_cg` 的数值取自场景文件，只有触发时刻来自 DUT。结果不一致时也会采样。
- `stats_cg` 的 `max = {260100}` 被两帧均匀画面命中，给人"最大样本数已验证"的印象，实际见第 2 节第 1 条。
- `config_change_cg` 没有"分屏"这一组，与 testplan 一致。激励里有，U4 能被抓到。

**代码覆盖率缺口表的遗漏和错误：**
- 缺：3A 第 72 行，行尾落在偶数列（宽为 4 的倍数，不可达）。
- 缺：3A 第 46 行，`WAIT_SOF` 中收到无 SOF 的像素（不可达）。
- 缺：几组恒定位，即锐化的 `threshold[7:3]`、`red[5]`、`blu[5]`、`gray_sum[0]`，白平衡的 `red[7]`、`blue[7]`，解包的 `last_phase[0]`。
- 错：锐化的"复位期间中心有效"。实际是中心为空时，来的像素既不带 SOF，上一中心也不是行尾，即复位后首个像素不带 SOF。
- `n_lo[17:13]` 从未翻转，不只是"缺一帧"，它对应真实漏洞 S14。

## 7. Testplan 追溯（41 条）

逐条读过测试、生成函数和时序设置。

| 结论 | ID |
|---|---|
| 激励和检查与描述相符 | TP_001、002、004～008、010～027、029～035、037～040 |
| 只做了一部分 | TP_003、TP_009、TP_028、TP_036 |
| 未做，如实标注 | TP_041 |

| ID | 缺什么 |
|---|---|
| TP_003 | 各规格附录 A 的单像素手算表基本齐全，抄写全部正确。没有放进去的：BLC A.1 "两个开关都关"一行（`smoke` 间接覆盖）、BLC A.2 的 5 个定位样本、WB A.1 "任意值 × 4/4/4"一行、各规格的逐拍握手表（`dv.md` 已说明） |
| TP_009 | 尺寸、像素数和标记都做到了。最大帧的统计只有均匀画面，3A §A.3 的全黑最大帧没有做 |
| TP_028 | "处理区只有 1 个像素"在完整 SPU 内做不到。更正 3 已说明，但原行仍写"通过" |
| TP_036 | HREF 与 VSYNC 重叠只在 VSYNC 第一拍制造 |

补充说明：
- TP_031 的 1,024 拍暂停在 100 个种子里每次都出现（覆盖率的 bin 只要求 ≥ 64）。
- TP_035 的"C56 先于下一帧 SOF 进入白平衡"没有直接断言，只靠数据比对。我加探针实测，没有违反，最小间隔 5 拍。

**手抄数值核对：** Gamma §5.5 的 12 行、§5.6 的 256 个值由脚本从规格文本解析后比对，全部相同。WB A.1 有具体数值的 15 行全部存在且正确。BLC、3A、解包、锐化的数值人工逐个核对，正确。Gray8 第 4 个输入值规格没有给出，环境自选 `0x10` 并注明。

## 8. 独立性和环境质量

- Scoreboard 在五个级间接口用 `!==` 比较全部 19 位，期望值不来自 DUT。统计值同样比较。
- 没有比较数据就不能通过：scoreboard、`check_phase`、`run.py` 三处都会报失败。没有降级或屏蔽错误。超过 20 个错误会提前结束，结果仍判失败。
- Monitor 在时钟沿采样握手，没有竞争。DUT 停住时看门狗报错。
- **Gamma 模型**：256 个值、精确分数公式、整数算法三者一致。
- **锐化模型**：R/B 全部 (左, 中, 右) 组合、G 每隔 3 取右邻，乘以 16 种强度和门限，与按规格文字另写的计算完全一致，包括负数向下取整和等于门限的情况。灰度和荧光绿遍历 65,536 个值，一致。
- **前四级**：Golden 出自设计方。我对照规格读过 Golden 和 RTL，没有发现共同的误解。

## 9. RTL、规格和顶层

- **`spu.v` 逐行核对**：三个实例 44、14、16 个端口全部连接，名字和位宽一致，每条线只有一个驱动，顶层端口没有悬空。`spu_pipeline.v` 的四个实例也核对过，正确。11 个接线变异全部被抓到。
- 没有发现 RTL 与规格不一致。补做的三帧大画面统计也全部正确。
- 提醒设计方：
  - 直连模式下，如果 SPU 在主机送流的帧中间退出复位，第一个有效 HREF 会让解包进入故障，直到再次复位，主机看不到任何标志。规格把责任交给顶层（UNP §5.7），`cru/in_mux` 目前直接转发引脚，没有等新帧。应放进 TP_041，并与 Q4 一起决定。
  - `spu.md` 开头仍写"not simulated yet"，文件表仍写 UVM 环境"(planned)"，需要更新。

## 10. 无法核实或没有做

- "编写环境时没有阅读 RTL"只能相信作者。
- 原回归的 `px.bin` 已删除，只能用重新生成的场景间接确认。
- 没有用真实 CRU、PMU、OPU 联调，没有做门级仿真。
- 变异只用一个种子跑全部测试，未逐个跑 100 个种子。但 6 个漏洞都由激励的写法决定，换种子也不会抓到。
- 变异抽样不能证明没有其他漏洞。

---

# 第二部分：复审（2027-01-01 17:05 之后的版本）

在新副本里完成，仓库没有改动。RTL 和 Golden 与第一次审计时逐字相同，只有验证环境变了。

## 11. 复审结论

- 第一次报告的 6 个漏洞**全部补上**，检出率稳定，不依赖碰运气。
- 没有发现原有检查被削弱。第一次抓到的变异抽查 32 个，仍全部抓到。
- 新注入 39 个错误：抓到 30 个，3 个等价或无效，6 个漏掉，归为 **3 个新漏洞**（A 最重要）。
- 新数字全部能从原始日志和数据库复现。`V2_CHECKLIST_SCOPED` 已改正。没有过于乐观的勾选。
- 仍然没有发现 RTL 错误。
- V1、V2、V3 都还没有达到，原因见第 17 节。

## 12. 第一次的漏洞

| 编号 | 结果 | 抓到它的测试 | 多种子检出率 |
|---|---|---|---|
| U24 | 抓到 | `protocol_error` | 30/30 |
| U25 | 抓到 | `reset_vsync` | 30/30 |
| S14、S15、S16 | 抓到 | `stats_max`（`frame_size_max` 仍抓不到） | 只跑种子 1，图像固定，与种子无关 |
| S36 | 抓到 | `calc_disturb` | 30/30 |
| U12（原来偏弱） | 抓到 | `protocol_error` | 30/30，原来 9/16 |
| S13、S30、S32（原来偏弱） | 抓到 | `frame_size_max` 和 `stats_max` 两个 | 与种子无关 |

## 13. 新漏洞

| 编号 | 漏洞 | 严重程度 | 依据 | 建议 |
|---|---|---|---|---|
| A | **C56 当拍就用新偏置，没有测过。** 让偏置晚 1 拍或 4 拍到白平衡（N27、N38），100 次仿真全部通过。晚 12 拍才有 13/100 抓到 | 中 | 3A §5.8："最早可在上一帧的 C56 由 WB 取样"。第一次审计时实测的最小间隔是 5 拍 | 让下一帧 SOF 恰好在 C56 进入白平衡，自动曝光打开 |
| B | **满比例判断的高位没有测。** 只比较 `n_lo` 低 13 位或 `n_hi` 低 17 位（N9、N10），全部通过 | 低 | 3A §5.5 的满比例特判。只有计数与 N 的低位恰好相同才会出错 | 最大帧加一帧，使暗点数为 N − 8,192，亮点数为 N − 131,072 |
| C | **复位期间各级 `s_axis_tready` 为 0 没有检查**（N16、N17） | 低 | WB §5.1、GAM §5.4。在完整 SPU 内没有外部影响 | 在 `spu_axis_sva` 或各级输入端加断言。只对解包的 OTU 口有检查 |

漏洞 A 的补法已在另一份副本里试过：`frame_gap` 的 OTU 帧改为 `done_delay = 8`、`lead = 2`、`frame_gap = 68`。原 RTL 5 个种子全部通过，说明 RTL 在 C56 是正确的。N27、N38 各有 4/5 个种子抓到，要求每个种子都抓到则需固定增益和图像。

这几项不影响 checklist 现有的勾选，但建议在宣布 V2 之前补上 A。

## 14. 新注入的错误

先用 41 个测试的种子 5001，再对与最大帧或随机时刻有关的加跑。未改动的 RTL 全部通过。

| 编号 | 错误 | 结果 | 抓到它的测试（最多列 3 个），或漏掉的原因 |
|---|---|---|---|
| N1 | SOF during the calculation clears the sums | 抓到 1/41，多种子 30/30 | calc_disturb[STATS] |
| N2 | pixel or SOF on C0 is taken | 抓到 1/41，多种子 22/30 | calc_disturb[STATS] |
| N3 | frame_done or SOF accepted at C56 | 抓到 2/41，多种子 30/30 | calc_disturb[PIXEL,STATS] done_no_video[STATS] |
| N4 | frame_done or SOF accepted at C55 | 抓到 41/41，多种子 30/30 | ae_loop[SVA,STATS] ae_target[SVA,STATS] backpressure[SVA,STATS] |
| N5 | SOF during the calculation overwrites the settings | 抓到 1/41，多种子 30/30 | calc_disturb[STATS] |
| N6 | (no path, LOAD) | 漏掉 | 改动本身无作用（无效变异） |
| N7 | N has 17 bits | 抓到 2/43 | frame_size_max[STATS] stats_max[STATS] |
| N8 | n_hi has 17 bits | 抓到 2/43 | frame_size_max[STATS] stats_max[STATS] |
| N9 | full-scale compare of n_lo uses 13 bits | 漏掉 | **漏洞 B** |
| N10 | full-scale compare of n_hi uses 17 bits | 漏掉 | **漏洞 B** |
| N11 | divider loses top remainder bit | 抓到 2/43 | frame_size_max[STATS] stats_max[STATS] |
| N12 | v_prev resets to 1 | 抓到 1/41，多种子 30/30 | reset_vsync[WATCHDOG] |
| N13 | overlap with an open frame not a fault | 抓到 1/41，多种子 30/30 | protocol_error[EXTRA] |
| N14 | frame_open not reset | 抓到 2/41 | reset_traffic[WATCHDOG] reset_vsync[WATCHDOG] |
| N15 | fault survives the reset | 抓到 2/41 | direct_overflow[WATCHDOG] protocol_error[WATCHDOG] |
| N16 | WB ready high in reset | 漏掉 | **漏洞 C** |
| N17 | gamma ready high in reset | 漏掉 | **漏洞 C** |
| N18 | gamma valid not gated by reset | 抓到 41/41 | ae_loop[SVA] ae_target[SVA] backpressure[SVA] |
| N19 | sharpen valid not gated by reset | 抓到 41/41 | ae_loop[SVA] ae_target[SVA] backpressure[SVA] |
| N20 | BLC EOL from the input | 抓到 41/41 | ae_loop[SVA,PIXEL] ae_target[SVA,PIXEL] backpressure[SVA,PIXEL] |
| N21 | half strength: logic shift | 抓到 21/41 | backpressure[PIXEL] blc[PIXEL] calc_disturb[PIXEL] |
| N22 | sRGB first border | 抓到 27/41 | ae_loop[PIXEL] backpressure[PIXEL] blc[PIXEL] |
| N23 | signed compare with the upper target | 抓到 20/41 | ae_loop[PIXEL,STATS] ae_target[PIXEL,STATS] blc[PIXEL,STATS] |
| N24 | lower AE limit -7 | 抓到 3/41 | ae_loop[PIXEL,STATS] spec_examples[PIXEL,STATS] wb_ae_offset[PIXEL,STATS] |
| N25 | row_cnt 9 bits | 抓到 1/41 | frame_size[SVA,PIXEL] |
| N26 | right dead compare <= | 抓到 25/41 | backpressure[PIXEL] blc[PIXEL] calc_disturb[PIXEL] |
| N27 | AE offset reaches WB 1 clock(s) late | 漏掉 | **漏洞 A**，另跑 100 次仍漏掉 |
| N28 | one clock lost after each row (sharpen) | 抓到 4/41 | direct_overflow[ENV] drain[DRAIN] latency[LATENCY] |
| N29 | one clock lost after each row (BLC) | 抓到 3/41 | direct_overflow[ENV,WATCHDOG] latency[LATENCY] spec_timing[TABLE] |
| N30 | RAW first pixel does not latch sharpen settings | 抓到 18/41 | blc[PIXEL] calc_disturb[PIXEL] config_frame[PIXEL] |
| N31 | RAW first pixel does not latch gamma settings | 抓到 21/41 | backpressure[PIXEL] blc[PIXEL] calc_disturb[PIXEL] |
| N32 | RAW first pixel does not latch BLC settings | 抓到 24/41 | backpressure[PIXEL] blc[PIXEL] calc_disturb[PIXEL] |
| N33 | no ACK state: ready for a frame at C56 | 抓到 1/41，多种子 30/30 | calc_disturb[STATS,SVA] |
| N34 | empty event skips one item | 抓到 3/41 | calc_disturb[SVA,STATS] done_no_video[SVA,STATS] random[SVA,STATS] |
| N35 | N = 0 result not forced to 0 | 漏掉 | 等价：N=0 时被除数也为 0 |
| N36 | row parity not restarted | 抓到 1/41 | calc_disturb[PIXEL,STATS] |
| N37 | pixels without SOF are taken in WAIT_SOF | 漏掉 | 等价：下一次 SOF 或空帧完成会清零 |
| N38 | AE offset reaches WB 4 clock(s) late | 漏掉 | **漏洞 A**，另跑 100 次仍漏掉 |
| N39 | AE offset reaches WB 12 clock(s) late | 抓到 5/41 | ae_loop[PIXEL] ae_target[PIXEL] blc[PIXEL] |

重跑第一次抓到的 32 个，全部仍抓到：U1、U4、U8、U10、U15、U17、U19、B2、B5、B8、B9、B15、W1、W4、W7、W9、S1、S7、S8、S9、S19、S22、S27、G1、G9、H2、H12、H14、T1、T11、P1、P3。另外 S17 原来判为"SPU 内不可达"，现在 `calc_disturb` 故意违反规则，也能抓到。B6、G5、S26、S28 仍漏掉，原判断（等价、不可达或无效）不变。

## 15. 改动检查

| 改动 | 判定 |
|---|---|
| `spu_stats_max_test` | 正确。四帧的期望比例由行数手算，我复算一致（383/510、127/510） |
| `spu_reset_vsync_test` | 正确。VSYNC 确实跨过释放沿，两种极性、两种格式都有 |
| `spu_calc_disturb_test` | 正确。重复脉冲、像素、SOF 覆盖 C0、C1、中间、C55、C56。丢失的帧按空帧结算，符合 §5.8 |
| `spu_spec_timing_test` | 七张表共 77 行，我逐行对照规格，全部正确。三处做不到的情况属实，更正 6 已说明。内部状态没有比对，已说明 |
| `[ENV]` 检查的关闭 | 只在 `calc_disturb` 里把 `break_rules` 置 1，全仓库只有这一处。关掉的是 3A 的规则检查，共 4 处，对 DUT 的断言都保留 |
| 延迟断言改为只认空闲时的 `opu_frame_done` | 合理，没有削弱。其他测试里 `m_single` 仍会拦下重复脉冲，S36 也能抓到 |
| 新增 `[ENV]` 检查：SOF 不得早于 C56 进入白平衡 | 加强，补上了 TP_035 原来缺的断言 |
| 65,536 个值的 WB 测试 | 正确。期望值等于输入，不经过模型，覆盖 `0x0000`～`0xFFFF` 各一次 |
| BLC A.2 | 5 个样本与规格逐字核对，不符就停止生成。整幅图的其余像素用 Golden，已说明 |
| 新的忽略项 | `calc_disturb_cg` 的 C0 脉冲（它本身就是 C0）和 `E_HELD` 的"有待送像素"，都合理 |
| 覆盖率采样 | `frame_gap_cg` 延迟、`reset_cg`、溢出、统计值已改为实测 |
| 被删除的检查 | 没有 |

文字需要改的两处：
- `dv.md` 写"时序、错误、复位状态都由 monitor 测出，不取激励的计划值"。`error_cg` 里除重叠拍号和溢出外，其余错误种类仍由 sequence 填入，只有"有没有待送像素"是实测。
- testplan 第 2 节的表里没有 `calc_disturb_cg` 一行，只在更正 8 里提到。

## 16. 新数字和 checklist 变化

| 条目 | 新证据 | 判定 |
|---|---|---|
| SIM_SMOKE_TEST_PASSING | 7/7 | 属实 |
| SIM_ALT_TOOL_SETUP | Verilator 7/7，日志晚于最后一次源文件修改 | 属实，这次没有重跑 |
| V2_CHECKLIST_SCOPED | 进行中 | 属实，已按意见改正 |
| TESTPLAN_COMPLETED、SIM_TB_ENV_CREATED | 覆盖组加 1，monitor 加 1 | 属实 |
| FUNCTIONAL_COVERAGE_IMPLEMENTED | 21 个 | 属实 |
| SIM_TB_ENV_COMPLETED | 15/15 | 属实，我重跑 15/15。"等审计方重跑变异确认"可改为已确认，并写上漏洞 A、B、C |
| SIM_ALL_TESTS_PASSING | 43/43 | 属实 |
| SIM_NIGHTLY_REGRESSION_V2 | 4102/4102，进行中 | 属实 |
| SIM_CODE_COVERAGE_V2 | 100/98.78/100/100/100，cond 98.91 | 属实，由数据库重新出报告 |
| SIM_FUNCTIONAL_COVERAGE_V2、_AT_100 | 100% | 属实 |
| X_PROP_ANALYSIS_COMPLETED | 207/207 | 属实 |
| NO_TOOL_WARNINGS_THROWN | 4309 份日志 | 属实 |
| SIM_CODE_COVERAGE_AT_100 | 缺口表 | 现在完整：5 种条件组合和全部未翻转位都在表里，原因正确 |

- 4309 份日志全部通过，警告 0，种子与目录一致。全部晚于最后一次源文件修改，`sources.sha1` 与当前文件一致。
- 我用新种子 9201～9206 重跑 41 个测试，246/246；X 传播种子 9301，41/41；lint 0 条。
- 新测试中 `spec_timing` 的统计比对数为 0，它只检查握手，不构成问题。
- Testplan 更新的行属实。TP_003、TP_009、TP_036 现在完整。TP_028 已注明不可达。TP_035 还缺漏洞 A。TP_041 未做。

## 17. 各阶段还缺什么

| 阶段 | 是否达到 | 技术工作 | 只有人能做 |
|---|---|---|---|
| V1 | 否 | smoke、nightly、lint 的定期触发；六个子模块按本 checklist 评定 V1 的材料 | 设计 spec 评审；testplan 评审；估计 V2 工作量；签字 |
| V2 | 否 | 先达到 V1；每晚自动回归；子模块 V2；`spu.v`、`spu.md` 提交后固定版本并核对 testplan；建议补漏洞 A、B、C | 决定并批准提交；文档和 testplan 再次评审；估计 V3 工作量；签字 |
| V3 | 否 | 先达到 V2；TP_041（真实 CRU、PMU、OPU）；每晚回归连续一周全过；子模块 V3；把已批准的覆盖率缺口写成排除文件；最后的设计变更同步 | 批准覆盖率缺口和忽略项；批准 7 类 lint waiver；答复 Q1、Q4、Q5、Q6 和"帧中退出复位"的问题；签字 |

SPU 本身的功能验证，除漏洞 A、B、C 外，技术上已接近 V2。卡住阶段的主要是流程和评审。

## 18. 这次没有做

- 没有重跑 Verilator。
- 变异抽样不能证明没有其他漏洞。

---

# 第三部分：最后一次复查（18:35 的版本）

在新副本里完成，仓库没有改动。RTL 和 Golden 与前两次相同。

## 19. 结论

漏洞 A、B、C **全部补上**。没有检查被削弱，数字都能复现，没有发现 RTL 错误。三个阶段的判定不变（见第 17 节），其中"漏洞 A、B、C"可以划掉。

| 漏洞 | 变异 | 结果 | 抓到它的测试 | 检出率 |
|---|---|---|---|---|
| A | N27、N38 | 抓到 | `frame_gap` | 各 30/30（种子 7001～7030），原来 0/100 |
| B | N9、N10 | 抓到 | `stats_max` | 图像固定，与种子无关 |
| C | N16、N17 | 抓到 | 新断言 `u_ready_sva.a_reset` | 各 20/20（4 个测试 × 5 个种子） |

S14、S15、S16 用新的 `stats_max` 重跑，仍抓到。原 RTL 在上述 A、B 的运行中全部通过，另用新种子 9401、9402 跑 41 个测试，82/82。故障注入 16/16，lint 0 条。

## 20. 改动和数字

- **C56 帧**：种子 1～100 每个都有 31 帧，与说明一致。覆盖率的 bin 由 monitor 实测。帧间隔 68 拍小于引脚要求的 96 拍，更正 9 已说明原因，理由成立：96 拍约束摄像头引脚，片内按 3A §5.8 最早可到 C56。
- **两帧接近满比例的画面**：期望码 247/8 和 126 由手算，我复算一致。
- **没有放宽或删除任何检查**。`cm_hier.cfg` 只多排除两个环境自己的模块。没有新增忽略项或 waiver 种类。
- **日志**：4102 + 207 = 4309 份全部通过，警告 0，全部晚于最后一次源文件修改，`sources.sha1` 一致。
- **覆盖率**：由数据库重新出报告，100/98.78/100/100/100，cond 98.92，功能 100（21 个）。WB 多出的 3 个条件来自 bind 语句，说明属实。未覆盖的 5 种条件组合没有变化。
- **断言**：共 56 条，减去 UVM 库 3 条为 53 条，失败 0。
- **文字**：第二部分指出的两处（`dv.md` 的覆盖率说明、testplan 第 2 节缺的一行）都已改正。checklist、testplan、`dv.md` 改动的内容均属实。
- 需要更新：checklist 和 `dv.md` 里"变异还没有重跑"可改为"审计方已确认"。

没有重跑 Verilator 和 X 传播，只查了日志（7/7、207/207）。
