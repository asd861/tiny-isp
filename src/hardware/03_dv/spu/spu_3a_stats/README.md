# `spu_3a_stats` 验证

[硬件规格](../../../00_spec/spu/spu_3a_stats.md) · [RTL](../../../01_rtl/spu/spu_3a_stats/spu_3a_stats.v) · [Python Golden](../../../../software/submodules/spu_3a_stats/spec.md)

在本目录运行 `python -B run.py`。需要 Python、Pillow 以及 PATH 中的 `iverilog` 和 `vvp`。[run.py](run.py) 先按 Verilog 2005 检查设计，再用 Icarus 的 SystemVerilog 模式运行三个自检测试平台。脚本检查退出码和每项测试的完成标记。日志为 `work/sim.log`，向量放在 `src/software/out/stats_rtl/`。

| 测试平台 | 运行内容 |
| :--- | :--- |
| [tb_stats_limits.sv](tb_stats_limits.sv) | `+waves +max_frame +overflow`。4 × 4 定向帧，首像素与行尾停顿，帧配置快照，重复完成脉冲，空样本，开关和阈值，偏置 −8～+7，复位打断。另测 4 × 1020、1020 × 4、1020 × 1020 及超长帧 |
| [tb_spu_3a_stats.sv](tb_spu_3a_stats.sv) | 逐拍输入与逐帧 Golden 对照。54 帧含 5 帧手算样例、门限附近纯色、非规则原图掩码、随机配置和一帧含全部 65,536 种 RGB565 采样值的 512 × 512 图 |
| [tb_wb_stats.sv](tb_wb_stats.sv) | 真实 WB 和 3A 两份 RTL 闭环。输入视频为 24 帧 160 × 120 的亮度突变场景，逐像素比对 19 位 WB 数据和标记，逐帧比对 52 位统计值。在上帧 C56 接收下帧首像素，共验证 23 次交接 |

## 怎样核对结果

[回放向量生成器](../../../../software/submodules/spu_3a_stats/rtl_vectors.py)在 `src/software/out/stats_rtl/` 生成 `replay.memh`、`replay_expected.memh` 和便于阅读的 `replay_expected.json`。前五帧的带坐标输入见 `hand/post_wb.axis`。[闭环向量生成器](../../../../software/submodules/spu_3a_stats/feedback_vectors.py)另在 `feedback/` 保存 `feedback_in.memh`、`feedback_wb.memh`、`feedback_stats.memh`。WB 的曝光偏置始终由 3A RTL 产生。

逐拍输入文件每行 6 个十六进制数字，高两位补零，低 22 位如下。

| 位 | 信号 |
| :--- | :--- |
| 21 | `opu_frame_done` |
| 20、19 | `snoop_tready`、`snoop_tvalid` |
| 18 | `snoop_tlast` |
| 17、16 | `snoop_tuser[1:0]`，原图和帧首 |
| 15～0 | `snoop_tdata`，RGB565 |

每帧的 `_expected.memh` 记录共 235 位，最左侧补一个零位写成 59 位十六进制数。从高到低依次打包以下字段。

| 位 | 内容 | 比对时刻 |
| :--- | :--- | :--- |
| 234～218 | 开关 1 位、下限 8 位、上限 8 位 | 在有效 SOF 前驱动 |
| 217～52 | N 18 位，Y、R、G、B 总和各 28 位，过亮和过暗计数各 18 位 | C0 收到帧完成脉冲时 |
| 51～0 | 平均亮度、过亮和过暗比例码、红绿蓝均值各 8 位，偏置补码 4 位 | C55 沿后一起发布，C56 上升沿检查并读出 |

回放时测试平台还检查逐次试减的新余数小于 N、数据从一次发布到下一次发布保持稳定、完成脉冲只持续一拍。在正常回放结束后，`+comparator` 单独强制内部亮度为 15，检查欠曝判断的等号。RGB565 扩位后无法产生该值，所以真实像素另测 14 和 16。覆盖率流程不启用这个内部强制测试。

## 逐样本与比例穷举

在本目录执行 `python -B run.py --sweep`。该选项单独生成 `src/software/out/stats_rtl/sweep/` 下的扩展向量，编译带 `STATS_SWEEP` 的同一回放平台，日志保存在 `work/sweep.log`。原来的 54 帧回放和代码覆盖率测试保持各自的统计口径。

例如一帧中红和蓝的总和恰好相同，交换两个通道可能仍得到相同的总数。[逐拍检查器](stats_sweep.svh)用外部握手自行计算坐标，根据[单样本 Golden](../../../../software/submodules/spu_3a_stats/sweep_vectors.py)预测七个累加器每次应增加的数值。每拍在寄存器更新后核对总和、计数和下一个坐标的奇偶状态。发生首像素握手时先清旧值，再决定首点是否计入。普通原图点和非采样点仅移动坐标，等待和空拍则连坐标也保持。帧尾除法会复用累加器的低位，C1～C56 改由原回放平台检查除法、输出稳定性和完成脉冲。

| 专项输入 | 通过条件 | 已通过的帧数 |
| --- | --- | ---: |
| 512 × 512 全码帧 | 采样坐标依序接收 `0x0000` 到 `0xFFFF`，其他位置放反色。逐项比对 65,536 个样本 | 1 |
| 两个 4 × 4 原图掩码 | 首点均带原图标记，分别只选 `(2,2)` 和不选任何样本。前帧总和不能带入 | 2 |
| 28 × 36 黑白序列 | N＝252，过亮和过暗计数分别覆盖 0～252 | 253 |
| 32 × 32 黑白序列 | N＝256，过亮和过暗计数分别覆盖 0～256，满比例码饱和为 255 | 257 |
| 20 × 52 黑白序列 | N＝260，过亮和过暗计数分别覆盖 0～260 | 261 |

黑白序列的过亮、过暗计数之和必须等于 N，因此每帧同时检查一个过亮计数和它的互补过暗计数。检查器在 C0 查验总数并记录实际覆盖的计数值，缺少任意一个值就报错。全部 774 帧还必须逐帧通过 C0 的 166 位累加值和 C56 的 52 位结果检查。比例除法有 504 帧出现非零余数。

种子 42 实测共 1,051,808 次握手，其中 262,945 次入选、31 次原图、788,832 次在其余坐标。122,800 拍有效等待中，候选样本 24,266 拍、原图 31 拍、其余坐标 98,503 拍。帧首等待 1,948 拍、行尾等待 39,170 拍与这些分类重叠。原图、不规则掩码和停顿均在 3A 监测接口直接构造。

## 跟着第一帧看波形

基础回归生成 `work/stats_limits.vcd`。若已安装 Surfer，可在本目录运行 `surfer work/stats_limits.vcd -c first_pixels.sucl`，按[信号布局](first_pixels.sucl)定位到第一帧帧尾，时间单位为 ps。`C0` 可见 `n=4` 和 `sum_y=445`。到 `C9`，`sum_y` 低 8 位被复用，保存 `445 // 4 = 111`。`C55` 后 `ae_mean` 变成 111，`stats_done` 拉高。`C56` 上升沿读取新值，随后脉冲变低。最大帧期间停止写波形以控制体积。

## 验证范围

已安装 pyslang 时，在本目录运行 `python -B ../quality.py` 可复现[随机时序、双工具 Lint 与覆盖率](../QUALITY.md)。每个种子使用最近两帧 WB Golden，测试平台的计数须与[逐拍回读](../../../../software/submodules/spu_3a_stats/timing_vectors.py)一致。生成器给出的末像素后 2～8 拍完成延迟、脉冲后 96 拍空闲仅用于该组测试。

本目录用测试平台模拟 OPU 帧完成和 CRU 接收。测试直接驱动 3A 配置端口，帧中翻转开关用于检查首像素快照。接入 [CRU](../../../01_rtl/cru/csr/reglist/reglist.v) 时，`SYS_CTRL[5]` 经过影子寄存器，WB 和 3A 使用同一份前台值。尚未验证与真实 OPU、CRU、PMU 的配合、外部最小帧间消隐、隔离关电和物理时序。无 WB 输入时按空样本完成的规则已做模块测试，仍需与彩条模式联调。
