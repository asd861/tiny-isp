# SPU Test Plan

Spec 版本：`src/hardware/00_spec/spu/` 六份规格，commit `c2c4665`　负责人：`Chongxiang Zhao`　日期：`2027-01-01`（初稿，待设计方评审）

**DUT**：完整 SPU 顶层 `spu`（`01_rtl/spu/spu.v`，六级）。标 † 的内容涉及 Gamma 和锐化，要等它们的 Golden 更新后才能运行。
**RM**：`src/software/submodules/` 的 Python Golden，按随机种子预先算出逐级期望值，UVM 读文件比对。TP_003 例外，期望值直接抄自规格，用来防止 Golden 本身理解错误。
**规格简称**：UNP = `spu_in_unpack`，BLC = `spu_blc_dpc`，WB = `spu_wb_gain`，3A = `spu_3a_stats`，GAM = `spu_gamma_tone`，SHP = `spu_sharpen_fx`。

> **更正（2027-01-01，执行后补充，原文未改）**
> 1. Gamma 和锐化的参考值改用 `gen/models.py`，它按规格自写，并与 GAM §5.5、§5.6 和 SHP §5.4 的全部样例核对过。带 † 的项目因此已经运行，不再等待 Golden 更新。
> 2. "通过"指 `./run.py regress --seeds 100` 全部种子通过（`spu_frame_size_max_test` 和 `spu_stats_max_test` 只跑种子 1）。TP_040 指 `--xprop --seeds 5`。TP_041 没有写测试。
> 3. `sharpen_pos_cg` 的处理段长度 1 送不进完整 SPU：分屏列是偶数，宽度是 4 的倍数。该 bin 已去掉，理由写在代码里。
> 4. `config_change_cg` 中"帧首等待中 × Gamma / 锐化"是非法激励，两份规格的第 3 节都要求 SOF 等待期间配置保持不变，已忽略。
> 5. `dpc_cg` 增加一种判定：两侧都超限但方向相反。
> 6. TP_003 的逐拍握手表由 `spu_spec_timing_test` 重放，共 77 行。做不到的有三处：UNP A.1 中第 9～15 沿的暂停（帧首像素后面的流水线总是空的）；WB §5.1 第 1 沿和 GAM §5.5 第 0 沿的下游 ready 只能是 0（当时输出为空，不影响结果）；BLC §5.6 第 9、10 沿的停止输入改在第 4 行之后检查（帧高至少为 4）。`phase`、`partial`、`p0`、`p1` 等内部状态不在端口上，没有比对。
> 7. 独立审计后补充的激励：HREF 出现在 VSYNC 第 2 拍以后（TP_036），VSYNC 跨过复位释放（TP_002、TP_037），明暗混合和全黑的最大帧（TP_009、TP_019），3A 计算期间再来 `opu_frame_done` 或新的一帧（TP_020，3A §5.8）。
> 8. 为第 7 条增加的覆盖点：`error_cg` 的 VSYNC 拍号，`reset_cg` 的释放时 VSYNC 电平，`stats_cg` 的最大帧类型，以及新的 covergroup `calc_disturb_cg`（见第 2 节）。
> 9. 复审后补充：`spu_frame_gap_test` 增加一段 OTU 帧，首像素恰好在上一帧的 C56 进入白平衡，偏置每帧都变（TP_035），`frame_gap_cg` 加对应的 bin。这一段的帧间隔是 68 拍。96 拍的要求针对摄像头引脚（UNP §5.7），片内按 3A §5.8 最早可到 C56。`spu_stats_max_test` 增加两帧接近满比例的画面（TP_019）。各级输入端增加"复位期间 ready 为 0"的断言。

## 1. Testpoints

| | ID | Spec 出处 | Feature | Testpoint | Stage | 激励 | 检查 | Pass/Fail 判据 | Test Type | Coverage Method | Test 名 | 优先级 | 状态 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| | TP_001 | UNP §4，BLC §5.3，WB §5.4 | 基本数据通路 | `smoke` | V1 | 直连 RGB565，4 × 4 一帧，各级全部关闭，`tready` 常高 | 16 个输出像素与输入相同，SOF、EOL 位置正确 | Self Checking | Directed Self-Checking | Testcase | `spu_smoke_test` | P0 | 通过 |
| | TP_002 | UNP §5.1，BLC §5.1，WB §5.1，3A §5.1 | 复位 / 复位值 | `reset_state` | V1 | 上电复位，复位期间输入随机变化 | `tvalid`、`otu_axis_tready`、`stats_done` 为 0，52 位统计输出为 0；复位后没有多余输出 | Self Checking | Directed Self-Checking | Testcase | `spu_reset_state_test`，`spu_reset_vsync_test` | P0 | 通过 |
| | TP_003 | BLC A.1，WB A.1，3A A.1，GAM §5.5 †，SHP §5.4 † | 规格手算样例 | `spec_examples` | V1 | 逐条送入规格表格里的像素和配置 | 输出等于规格表中写出的数值，不经过 Golden | Self Checking | Directed Self-Checking | Testcase | `spu_spec_examples_test`，`spu_spec_timing_test`（逐拍表） | P0 | 通过（不可达的拍见更正 6） |
| | TP_004 | 各规格 §2.2 默认值 | 基本数据通路 / 默认配置 | `default_config` | V1 | 寄存器复位默认值，160 × 120 RGB565 自然图像两帧 | 每级输出和统计与 RM 一致 | Check against RM | Directed Non-Self-Checking | Testcase | `spu_default_config_test` | P0 | 通过 |
| | TP_005 | UNP §3.1、§5.2 | 直连输入 / 格式 | `direct_formats` | V2 | RGB565 / Gray8 × 高位 / 低位先到 × HREF 极性 × VSYNC 极性，共 16 种，随机像素 | 拼出的像素与 RM 一致，Gray8 展开正确 | Check against RM | Constrained-Random | Functional Coverage | `spu_direct_format_test` | P0 | 通过 |
| | TP_006 | UNP §3.1 | 直连输入 / 空拍 | `direct_gaps` | V2 | 像素的每个半字节之间随机插空拍，行间无空拍或长空拍，VSYNC 1 拍或多拍 | 拼接进度在空拍中保持；一次 VSYNC 只开一帧；按像素数换行，不受 HREF 影响 | Check against RM | Constrained-Random | Functional Coverage | `spu_direct_gaps_test` | P1 | 通过 |
| | TP_007 | UNP §3.2、§5.4 | OTU 输入 / 握手 | `otu_input` | V2 | OTU 模式，`tvalid` 随机间断，下游随机暂停 | 每次握手只收一个像素；`tuser[1]` 按本级分屏配置重建 | Check against RM + Assertion Check | Constrained-Random | Functional Coverage | `spu_otu_input_test` | P0 | 通过 |
| | TP_008 | UNP §5.1、A.4 | 输入选择 / 隔离 | `unselected_input` | V2 | 两种模式下，未选中的一路随机翻转或为 X | 输出与未选中的一路安静时完全相同；直连时 `otu_axis_tready` = 0 | Check against RM | Constrained-Random | Functional Coverage | `spu_unselected_input_test` | P1 | 通过 |
| | TP_009 | UNP §5.3、§5.6 | 帧尺寸边界 | `frame_size` | V2 | 4 × 4、4 × 1020、1020 × 4、1020 × 1020，两路输入 | 像素总数、行列回零、SOF / EOL 位置正确，最大帧 1,040,400 个像素全部一致 | Check against RM | Directed Non-Self-Checking | Functional Coverage | `spu_frame_size_test`，`spu_frame_size_max_test`，`spu_stats_max_test`（1020 × 1020） | P0 | 通过 |
| | TP_010 | UNP §5.3，WB §5.4，GAM §5.2 †，SHP §5.2 † | 分屏 | `split_screen` | V2 | 分屏开关随机，`split_x` 取 0、1、40、254、255 及超过行宽的值，各级处理全开 | `LEFT_RAW` 像素与原图逐位相同，其余与 RM 一致，分界列正确 | Check against RM | Constrained-Random | Functional Coverage | `spu_split_test` | P0 | 通过 |
| | TP_011 | UNP §4，GAM §4 †，SHP §4 † | 标记传递 | `frame_marks` | V2 | 所有测试持续检查 | 每帧一个 SOF，每行一个 EOL，标记始终跟随自己的像素 | Assertion Check | Constrained-Random | Assertion Coverage | `spu_base_test`（全部测试继承） | P0 | 通过 |
| | TP_012 | BLC §5.2、§5.4 | 黑电平 | `blc_subtract` | V2 | 偏置 0～31，像素含 0、偏置减一、偏置、偏置加一、最大值 | 减到 0 为止不回绕，绿色减两倍，与 RM 一致 | Check against RM | Constrained-Random | Functional Coverage | `spu_blc_test` | P0 | 通过 |
| | TP_013 | BLC §5.3 | 坏点 / 判定 | `dpc_threshold` | V2 | 孤立亮点、暗点、正常阶跃；与邻居的差刚好小于、等于、大于门限；门限 0～31 | 只有两侧同时超过才替换，等于不替换，三通道独立，平均值向下取整 | Check against RM | Constrained-Random | Functional Coverage | `spu_dpc_threshold_test` | P0 | 通过 |
| | TP_014 | BLC §5.3、§5.5 | 坏点 / 行边界 | `dpc_line_edge` | V2 | 坏点放在行首、行尾、下一行行首，相邻两个坏点 | 首尾像素不修复，上下两行不互相取邻居，已修复的值不进入窗口 | Check against RM | Directed Non-Self-Checking | Functional Coverage | `spu_dpc_edge_test` | P1 | 通过 |
| | TP_015 | BLC §5.3 分屏边界 | 坏点 / 分屏交界 | `dpc_split_neighbor` | V2 | 分屏开，处理区第一个像素为坏点，左邻在原图区 | 左邻取原始值参与判断，结果与规格表一致 | Check against RM | Directed Non-Self-Checking | Testcase | `spu_dpc_split_test` | P1 | 通过 |
| | TP_016 | WB §5.3 | 白平衡 / 增益 | `wb_gain` | V2 | 三通道各 16 个增益码 × 全部分量值 | 每个右移项单独取整，超出时停在 31 / 63，不回绕 | Check against RM | Constrained-Random | Functional Coverage | `spu_wb_gain_test` | P0 | 通过 |
| | TP_017 | WB §5.2 | 白平衡 / 自动曝光偏置 | `wb_ae_offset` | V2 | 通过多帧闭环让偏置走到 −8～+7，增益码 0～15，自动与手动各一遍 | 自动时有效增益限制在 1～15；手动时忽略偏置且允许 0 | Check against RM | Constrained-Random | Functional Coverage | `spu_wb_ae_offset_test` | P1 | 通过 |
| | TP_018 | 3A §5.2、§5.3、§5.5 | 3A / 统计值 | `stats_values` | V2 | 随机图像、尺寸、分屏、WB 开关 | 六个读数与 RM 一致；只统计偶数行列且非原图的像素 | Check against RM | Constrained-Random | Functional Coverage | `spu_stats_values_test` | P0 | 通过 |
| | TP_019 | 3A §5.5、A.3 | 3A / 边界 | `stats_boundary` | V2 | 全部为原图（无样本）、全黑、全白、亮度 14 / 16 / 239 / 240 的纯色帧 | 无样本时六项为 0；满比例读 255 而不是 0；过亮、过暗的边界含等号 | Check against RM | Directed Non-Self-Checking | Functional Coverage | `spu_stats_boundary_test`，`spu_stats_max_test` | P1 | 通过 |
| | TP_020 | 3A §5.6 | 3A / 交付时序 | `stats_timing` | V2 | 帧末像素交付后 2～8 拍给 `opu_frame_done` | 该采样沿记为 C0，`stats_done` 在 C56 被采到，只有一拍；此前输出保持旧值 | Assertion Check | Constrained-Random | Assertion Coverage | `spu_stats_timing_test`，`spu_calc_disturb_test` | P0 | 通过 |
| | TP_021 | 3A §5.7，WB §5.2 | 自动曝光闭环 | `ae_closed_loop` | V2 | 连续 24 帧以上，由暗到亮再到暗；中途关闭再打开自动曝光 | 每帧最多变一档，停在 −8 / +7，落在目标区间时不变，关闭后归零，新偏置从下一帧起生效 | Check against RM | Constrained-Random | Functional Coverage | `spu_ae_loop_test` | P0 | 通过 |
| | TP_022 | 3A §3.2、§5.7 | 自动曝光目标 | `ae_target_update` | V2 | 在帧首之前、同沿、帧中改上下限；上下限相等；下限大于上限 | 以帧首采到的值为准；非法配置时偏置保持 | Check against RM | Constrained-Random | Functional Coverage | `spu_ae_target_test` | P1 | 通过 |
| | TP_023 | 3A §5.8 | 3A / 无视频的帧完成 | `frame_done_without_video` | V2 | 没有任何像素，直接给 `opu_frame_done`（彩条自检场景） | 按正常时序给出零统计和 `stats_done`，不沿用旧帧 | Self Checking | Directed Self-Checking | Testcase | `spu_done_no_video_test` | P1 | 通过 |
| | TP_024 | GAM §5.3、§5.6 | Gamma / 曲线 | `gamma_curves` † | V2 | 4 条曲线 × 全部 65,536 个像素值 | 与 RM 一致，并与规格 §5.6 的 256 个数值逐一相等，高光不回绕 | Check against RM | Constrained-Random | Functional Coverage | `spu_gamma_test` | P0 | 通过 |
| | TP_025 | GAM §5.2，3A §3.1 | Gamma / 与 3A 独立 | `gamma_no_stats_effect` † | V2 | 同一组画面，切换 4 条曲线和不同的下游暂停 | 统计结果和偏置完全不变 | Self Checking | Directed Self-Checking | Testcase | `spu_gamma_stats_test` | P2 | 通过 |
| | TP_026 | SHP §5.2 模式 00 | 锐化 / 强度与门限 | `sharpen_gain_coring` † | V2 | 4 档强度 × 4 档门限，差值为正、为负、等于门限、极值 | 小于门限不动、等于门限生效，负数向负无穷取整，结果限制在 0～最大值 | Check against RM | Constrained-Random | Functional Coverage | `spu_sharpen_test` | P0 | 通过 |
| | TP_027 | SHP §5.2 模式 01～11 | 特效 | `fx_modes` † | V2 | 边缘、灰度、荧光绿，随机像素及纯色 | 与 RM 一致；白色灰度为 `0xFFDF`；强度和门限不影响这三种模式 | Check against RM | Constrained-Random | Functional Coverage | `spu_fx_test` | P1 | 通过 |
| | TP_028 | SHP §5.1 | 锐化 / 边界 | `sharpen_edges` † | V2 | 行首、行尾、分屏交界、处理区只有 1 或 2 个像素 | 缺少邻居时原样输出，不跨行、不跨帧、不越过原图区取邻居 | Check against RM | Directed Non-Self-Checking | Functional Coverage | `spu_sharpen_edge_test` | P1 | 通过（1 个像素的处理段在完整 SPU 内不可达，见更正 3） |
| | TP_029 | 各规格旁路规则 | 各级开关 | `stage_enables` | V2 | 各级开关全部组合，其余配置随机 | 关闭的级原样通过，任何组合都与 RM 一致 | Check against RM | Constrained-Random | Functional Coverage | `spu_enable_test` | P1 | 通过 |
| | TP_030 | BLC §5.1，WB §5.2，GAM §5.2 †，SHP §5.1 † | 配置 / 按帧生效 | `config_per_frame` | V2 | 每帧换配置；帧中随机改动配置端口；帧首等待握手多拍 | 每一级都从帧首像素起用新值，帧中改动不影响本帧 | Check against RM | Constrained-Random | Functional Coverage | `spu_config_frame_test` | P1 | 通过 |
| | TP_031 | 各规格握手章节 | 握手 / 下游暂停 | `output_backpressure` | V2 | OTU 输入，随机拉低 `tready`，含 1,024 拍的长暂停 | 不丢、不重、不乱序；等待期间 `tvalid`、数据、标记不变 | Check against RM + Assertion Check | Constrained-Random | Functional Coverage | `spu_backpressure_test` | P0 | 通过 |
| | TP_032 | UNP §5.4、§5.5 | 握手 / 直连暂停边界 | `direct_overflow_boundary` | V2 | 直连连续输入，下游分别在最晚允许的前一拍、刚好、晚一拍恢复 | 前两种无损；晚一拍时停止接收，等待中的旧像素不被覆盖 | Self Checking | Directed Self-Checking | Functional Coverage | `spu_direct_overflow_test` | P0 | 通过 |
| | TP_033 | UNP §5.4，SHP §4 † | 吞吐 / 按 OPU 速率输出 | `opu_rate_no_overflow` | V2 | 直连无空拍连续输入，下游按 OPU 速率接收（RGB565 每 4 拍、Gray8 每 2 拍一个），多行多帧 | 全程不溢出，像素全部一致 | Check against RM | Directed Non-Self-Checking | Testcase | `spu_opu_rate_test` | P0 | 通过 |
| | TP_034 | BLC §5.5，SHP §5.3 † | 帧尾排空 | `last_pixel_drain` | V2 | 一帧结束后不再有任何输入 | 最后一个像素自行送出，不需要下一帧推动 | Self Checking | Directed Self-Checking | Testcase | `spu_drain_test` | P0 | 通过 |
| | TP_035 | UNP §5.7，3A §5.8 | 连续帧 / 最小间隔 | `min_frame_gap` | V2 | VSYNC 有效沿比上一帧最后的数据晚 96 拍，连续多帧，自动曝光开 | 新偏置在下一帧首像素前已就绪，两帧不混淆 | Check against RM + Assertion Check | Constrained-Random | Functional Coverage | `spu_frame_gap_test` | P0 | 通过 |
| | TP_036 | UNP §5.5 | 异常 / 输入协议错误 | `protocol_error` | V2 | 帧中重来 VSYNC、HREF 与 VSYNC 重叠、帧前或帧满后多送、OTU 标记错位、尺寸为 0 | 停止接收，不输出错误像素，已有像素仍能送出；复位后从新帧恢复正常 | Self Checking | Constrained-Random | Functional Coverage | `spu_protocol_error_test` | P1 | 通过 |
| | TP_037 | 各规格复位章节 | 复位 / 运行中复位 | `reset_during_traffic` | V2 | 半个像素、行中、暂停中、3A 计算中、发布前后随机复位 | 无残留像素，不补发 `stats_done`，偏置归零，下一帧正确 | Check against RM | Constrained-Random | Functional Coverage | `spu_reset_traffic_test`，`spu_reset_vsync_test` | P1 | 通过 |
| | TP_038 | BLC §5.6，WB §5.1，GAM §4 †，SHP §4 † | 性能 | `latency_throughput` | V2 | OTU 连续输入，下游常高 | 稳定后每拍一个像素；从接收到最早交付：BLC 2 拍、WB 1 拍、Gamma 1 拍、锐化 2 拍 | Self Checking | Directed Self-Checking | Testcase | `spu_latency_test` | P2 | 通过 |
| | TP_039 | 全部 | 综合随机 | `random_all` | V2 | 输入方式、尺寸、配置、图像、空拍、暂停、复位全部随机，每次多帧 | 每级输出和统计与 RM 一致，所有断言通过 | Check against RM + Assertion Check | Constrained-Random | Functional Coverage | `spu_random_test` | P0 | 通过 |
| | TP_040 | 各规格复位章节 | X 传播 | `x_propagation` | V3 | 打开 `-xprop`，复位前全部为 X，重跑主要测试 | 复位后有效输出、握手信号、统计结果不出现 X | Assertion Check | Constrained-Random | Testcase | `spu_random_test`（`-xprop`） | P1 | 通过 |
| | TP_041 | 3A §5.8，CRU、PMU、OPU 规格 | 系统联调 | `cru_pmu_opu_integration` † | V3 | 接真实 CRU、PMU、OPU，配置经串口写入，含影子寄存器和断电 | WB 与 3A 采到同一个自动曝光开关；CRU 在 `stats_done` 锁存后 PMU 才断电；重新上电后偏置从 0 开始 | Check against RM + Assertion Check | Constrained-Random | Functional Coverage | `spu_integration_test` | P1 | 未开始 |

## 2. Covergroups

| | Covergroup | Coverpoints 和 bins | Cross | 采样时机 | 对应 ID |
|---|---|---|---|---|---|
| | `input_format_cg` | 输入 {直连, OTU}；格式 {RGB565, Gray8}；半字节顺序 {高, 低}；HREF 极性 {0, 1}；VSYNC 极性 {0, 1} | 直连时四项全交叉（16 种） | 每帧首像素 | TP_005、TP_007、TP_008 |
| | `input_gap_cg` | 空拍位置 {像素内第 1/2/3 个间隔, 像素间, 行间}；长度 {0, 1, 2–7, ≥8}；VSYNC 宽度 {1, 2–7, ≥8} | 位置 × 长度 | 每次直连收到半字节 | TP_006 |
| | `frame_size_cg` | 宽 {4, 8–156, 160, 164–1016, 1020}；高同样分档 | 宽 × 高的四个极值角 | 每帧结束 | TP_009 |
| | `split_cg` | 开关 {0, 1}；`split_x` {0, 1, 2–39, 40, 41–253, 254, 255}；边界与行宽 {小于, 等于, 大于} | 开关 × 边界关系 | 每帧首像素 | TP_010、TP_015 |
| | `stage_enable_cg` | `en_blc`、`en_dpc`、`en_wb`、`en_gamma` †、`en_sharp` †、`auto_ae_en` | 全部开关交叉 | 每帧首像素 | TP_029 |
| | `blc_cg` | 偏置 {0, 1–30, 31}；每通道结果 {钳到 0, 刚好 0, 大于 0}；通道 {R, G, B} | 通道 × 结果 | 每个非原图像素 | TP_012 |
| | `dpc_cg` | 判定 {亮点, 暗点, 仅左超限, 仅右超限, 都不超限}；差值与门限 {小于, 等于, 大于}；门限 {0, 1–30, 31}；邻居和 {奇, 偶}；位置 {行首, 行中, 行尾, 分屏后第一个} | 通道 × 判定；判定 × 位置 | 每个像素写入输出时 | TP_013、TP_014、TP_015 |
| | `wb_gain_cg` | 增益码 {0–15 各一}；通道 {R, G, B}；结果 {未饱和, 刚好等于上限, 饱和} | 通道 × 增益码 × 结果（排除不可能的组合） | 每个非原图像素 | TP_016 |
| | `ae_offset_cg` | 偏置 {−8～+7 各一}；自动 {0, 1}；有效增益 {被抬到 1, 1–15, 被压到 15} | 偏置 × 自动 | 每帧首像素 | TP_017、TP_021 |
| | `stats_cg` | 样本数 {0, 1–3, 4, 5–4799, 4800, 260100}；`clip_hi`、`clip_lo` {0, 1–254, 255}；平均亮度 {0, 1–254, 255} | 样本数 {0, 非 0} × `clip_hi` × `clip_lo` | 每次 `stats_done` | TP_018、TP_019、TP_023 |
| | `ae_step_cg` | 亮度与目标 {低于, 等于下限, 区间内, 等于上限, 高于}；动作 {+1, −1, 保持, 归零, 停在 +7, 停在 −8}；目标 {正常, 上下限相等, 下限大于上限} | 亮度关系 × 动作（排除不可能的组合） | 每次 `stats_done` | TP_021、TP_022 |
| | `gamma_cg` † | 曲线 {0, 1, 2, 3}；6 位输入 {0–63 各一}；通道 {R, G, B} | 曲线 × 输入 × 通道（R/B 只含可出现的 32 个输入） | 每个非原图像素 | TP_024、TP_025 |
| | `sharpen_cg` † | 模式 {0–3}；强度 {0–3}；门限 {0–3}；差值 {负, 0, 正}；与门限 {小于, 等于, 大于}；结果 {钳到 0, 正常, 钳到最大} | 模式 00：强度 × 门限 × 差值符号 | 每个非原图像素 | TP_026、TP_027 |
| | `sharpen_pos_cg` † | 位置 {行首, 行中, 行尾, 分屏后第一个}；处理段长度 {1, 2, ≥3}；模式 {0–3} | 位置 × 模式 | 每个非原图像素 | TP_028 |
| | `handshake_cg` | 下游暂停 {0, 1, 2–7, 8–63, ≥64}；暂停时的像素 {SOF, 行中, EOL, 帧末} | 暂停长度 × 像素位置 | 每次输出握手完成 | TP_031、TP_034 |
| | `overflow_cg` | 格式 {RGB565, Gray8}；恢复时刻 {早一拍, 刚好, 晚一拍} | 格式 × 恢复时刻 | 直连像素收齐时 | TP_032 |
| | `config_change_cg` | 改动时刻 {帧首前, 与帧首同沿, 帧首等待中, 帧中, 帧间}；改动项 {BLC/DPC, WB, Gamma †, 锐化 †, AE 目标} | 时刻 × 改动项 | 配置端口变化时 | TP_022、TP_030 |
| | `frame_gap_cg` | 末数据到下一个 VSYNC {96, 97–127, ≥128}；`opu_frame_done` 延迟 {2, 3–7, 8}；自动曝光 {0, 1} | 间隔 × 自动曝光 | 每次开帧 | TP_020、TP_035 |
| | `error_cg` | 错误 {帧中 VSYNC, 同步重叠, 帧前数据, 帧满多送, OTU 的 SOF 错, OTU 的 EOL 错, 宽为 0, 高为 0, 溢出}；发生时输出 {空, 有待送像素} | 错误 × 输出状态 | 注入错误时 | TP_032、TP_036 |
| | `reset_cg` | 复位时状态 {空闲, 半个像素, 行中, 下游暂停, 等帧完成, 3A 计算中, `stats_done` 当拍} | 无 | 每次复位有效 | TP_002、TP_037 |
| | `calc_disturb_cg`（执行后补充） | 干扰 {再来一次 `opu_frame_done`, 像素, SOF}；C0 后的拍数 {0, 1, 2–54, 55, 56} | 干扰 × 拍数（排除 C0 自身的脉冲） | 3A 计算期间在引脚和 WB 输出实测 | TP_020 |

TP_039 和 TP_041 不单设 covergroup，用来补齐以上各项的覆盖率。

优先级：P0 = 出错时画面或数据不可用，P1 = 特定配置或异常情况下出错，P2 = 不影响功能正确性。

## 3. 需要设计方确认的问题

> **执行后补充**：Q2 已用自写模型绕过，Golden 本身仍需更新。Q3 两种复位方式在仿真中都通过。Q1、Q4、Q5、Q6 仍需设计方答复，当前按规格原文验证并通过。审计新提一个问题，建议和 Q4 一起决定：直连模式下，如果 SPU 在主机送一帧的中途退出复位，第一个 HREF 就会让解包进入故障，直到再次复位。UNP §5.7 把责任交给顶层，要放进 TP_041 验证。

写计划时从规格里发现的，评审时一起过。

| 编号 | 问题 | 影响 |
|---|---|---|
| Q1 | 完整 SPU 顶层由验证方补写（`spu.v`，只有例化和连线），需要设计方核对 `00_spec/spu/spu.md` | 独立审计已逐行核对接线、没有发现错误，仍需设计方确认 |
| Q2 | Gamma 和锐化的 Golden 还没更新到新规格 | TP_024～TP_028 目前用验证方按规格自写的模型作 RM |
| Q3 | 复位方式不一致：前四级写异步复位，Gamma、锐化写同步复位 | TP_002、TP_037 的检查时刻不同；建议统一为异步复位 |
| Q4 | 解包出错后停在故障状态，但芯片没有任何状态位或中断告诉主机 | TP_036 只能在仿真里看到；需要决定是否给主机一个可读的标志 |
| Q5 | 分屏交界的邻居规则不同：坏点修复使用原图区的左邻，锐化不使用 | 按各自规格验证；请确认这是有意的 |
| Q6 | 彩条自检时由 OPU 单独给 `opu_frame_done`，规格写的是"提案，待联调" | TP_023 的期望值需要定稿 |
