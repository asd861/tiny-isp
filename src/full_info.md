# `tiny-isp` — 项目全局完整说明书 (`full_info.md`)

> **文档定位**：本文档为 **`tiny-isp`** 项目的单一全局事实来源（Single Source of Truth）。无论是团队协同开发，还是新开 AI 会话接手项目，只需阅读本文件及关联专题文档，即可掌握项目的产品定位、双纯视频流模式、5 大模块分解、ISP 精确算法、24-GPIO 与寄存器契约、低功耗/CDC/DFT 框架、修订后 `3×2` 硅面积精算、Tiny Tapeout 纯数字 `custom_gds@ttsky27a` Precheck 实测规则、SKY130 vs GF180MCU PDK 体检结论与 NCSU 服务器 EDA 环境。
>
> **最后更新**：2026-12-23  
> **本地仓库目录**：`/home/czhao27/tiny-tapeout/tiny-isp/`  
> **专题文档导航**：[项目汇总 (summary.md)](../docs/summary.md) ｜ [寄存器与配置协议 (register_map.md)](../docs/register_map.md) ｜ [低功耗设计 (low_power.md)](../docs/low_power.md) ｜ [CDC 风险点 (cdc_rdc.md)](../docs/cdc_rdc.md) ｜ [DFT 信息 (dft.md)](../docs/dft.md) ｜ [可交互时间轴 (timeline.html)](../docs/timeline.html)  
> **顶层互连矢量图**：[tiny_isp_top_interconnect.svg](../docs/top-specs/tiny_isp_top_interconnect.svg)（[PNG](../docs/top-specs/tiny_isp_top_interconnect.png) ｜ [生成脚本](../docs/top-specs/gen_top_interconnect.py)）

---

## 1. 项目总览与功能定位

| 项目要素 | 冻结规格 |
| :--- | :--- |
| **芯片代号** | **`tiny-isp`** |
| **顶层模块名** | **`tt_um_asd861_tiny_isp`**（官方强制 `tt_um_` 前缀，纯数字接口，无 `ua` / `VAPWR`） |
| **产品定位** | **超低功耗常开多电源域 Mini-ISP 实时视频流协处理器**（Always-On Multi-Power-Domain Mini-ISP Streaming ASIC），**100% 纯视频流输入/输出，0 硬件乘法器，0 行缓存 SRAM，0 外挂 PSRAM** |
| **标称时钟** | **`24 MHz`**（`info.yaml` `clock_hz: 24000000`，由 `PMU` 统一分频/门控生成 `clk_opp` 覆盖多压 DVFS 工作点） |
| **目标工艺** | **SkyWater SKY130 (`sky130A`)** 130nm CMOS，1.8V 标称核压（原生多压 `.lib` 覆盖 `1.28V / 1.44V / 1.60V / 1.76V / 1.80V / 1.95V`；已审计排除 GF180MCU，见 §6.3） |
| **流片平台与班次** | **Tiny Tapeout `TTSKY27a`**（官方预计截稿 **2027-05**，团队内部提前缓冲截稿红线 **`2027-04-20`**，预计发货 **2027-11**） |
| **仓库模板与 CI 交付** | **官方纯数字 `TinyTapeout/ttsky-verilog-template`** + **商业 EDA（Cadence Genus/Innovus/Modus/Conformal LP/Voltus/JasperGold）** + **`TinyTapeout/tt-gds-action/custom_gds@ttsky27a`**（完全绕过 OpenROAD/LibreLane，交付 `gds/` + `lef/` + `gl/`） |
| **物理尺寸与槽位** | **纯数字 `3×2` Tiles**（[tt_block_3x2_pg.def](../pnr/templates/tt_block_3x2_pg.def)），精确尺寸 **`508.76 × 225.76 µm`**（面积 **`114,858 µm²`** ≈ `0.1149 mm²`，43 个标准数字 `met4` 信号引脚 + `VPWR`/`VGND` 电源轨；纯数字通道支持无缝扩展至 **`4×2` / `6×2` / `8×2`**，仓库同时备有 `tt_block_2x2_pg.def` 与 `tt_block_4x2_pg.def`） |
| **硅面积精算（修订）** | 扣除边界与 3 电源域 Halo/N-well 间距/Tap/Power-Switch 后可用标准单元区约 **`~95,000 µm²`**；计入全扫描 DFF、Shadow CSR、3A 累加器、Isolation/Keep-Alive 与 CTS 后，5 大模块实估 **~865–970 FF**、活跃标准单元面积 **`~44,000–52,000 µm²`**（约 `~11,800–13,900` 真 SKY130 NAND2-GE），`3×2` 利用率 **`~47%–55%`**，禁 `met5` 下充裕支撑**方案 A 物理电源门控** |

### 1.1 两大核心工作模式（纯视频流双向架构）
本芯片聚焦“**视频流输入 → 实时硬件 Mini-ISP 算法处理 → 视频流输出**”，分为两大核心工作模式：

1. **模式 1：OV 摄像头模式（`ov_mode = 1`）**
   - 直接接收摄像头 4-bit DVP 视频流，经 `CRU` 输入路由送入 **`OTU`**（`otu_dvp_rx` 用 2-FF 过采样 `cam_pclk` 边沿拼装内部 16-bit AXI4-Stream Video），并由 `otu_motion_guard` 计算 48-bit 四象限亮度签名：
     - **低功耗巡检（`OV_WATCH_LP`）**：仅开启 `OTU`，画面静止时保持后端 `SPU`/`OPU` 断电；一旦任一象限帧间亮度签名（12-bit，8.4 定点平均亮度）变化 `≥ MOTION_THRESH << 2`，拉高 `motion_hit` 唤醒后端进入全速处理（或设 `force_stream=1` 强制持续处理输出）。
     - **全速处理输出（`OV_CAPTURE_HP`）**：像素流经 **`OTU → SPU → OPU`** 完成全部 ISP 算法处理后，以 4-bit 同步视频流实时输出。
   - **真摄像头硬件适配**：
     - **HM01B0（零桥接原生直连）**：原生支持 4-bit DVP（上电由底板 RP2350 经 I²C 写 `Reg 0x0121 = 0x02`）、原生 1.8V IOVDD、`MCLK ≥ 3 MHz`，输出 Gray8（2 拍/像素）。
     - **OV7670（彩色 RGB565 实拍）**：原生 8-bit DVP (`XCLK ≥ 10 MHz`)，上电由底板 RP2350 完成 SCCB 初始化，数据经 RP2350 PIO 8→4 拆包或单颗 `74HC157` 拆成 4-bit 喂入芯片（注意电平转换至 1.8V）。
2. **模式 2：直接视频流模式（`ov_mode = 0`）**
   - 外部主机（RP2350 / FPGA / 测试台）按 4-bit 同步流格式直接喂入 RGB565 或 Gray8 视频流，经 `CRU` 绕过 `OTU` 直通 **`SPU → OPU`**，实时完成全部 ISP 算法处理并 1:1 输出处理后的 4-bit 视频流（**`OTU` 所在电源域物理断电零功耗**）。
   - 支持打开硬件左右分屏开关（`split_demo_en = 1`），实时展示 **左半屏原图 vs 右半屏芯片硬件 ISP 精修图**，0 像素错位。

### 1.2 全套 ISP 算法处理规格（0 乘法器、0 行缓存 SRAM、`II = 1`）
内部总线统一为 **16-bit RGB565 (`{R[4:0], G[5:0], B[4:0]}`)**（Gray8 入口按 `R=Y[7:3], G=Y[7:2], B=Y[7:3]` 映射），各级均带独立 `isp_en` Bypass 与局部 ICG (`sdlclkp`)。

| 流水级 | 子模块 | 算法与定点公式（0 乘法器 / 0 行缓存） | 边界与细节 |
| :---: | :--- | :--- | :--- |
| **Stage 0** | `spu_in_unpack` | • 仲裁 `OTU` 16-bit AXI4-Stream 与 `CRU` 4-bit Video-Direct 直通流（RGB565 4 拍拼 1 像素，Gray8 2 拍拼 1 像素）<br>• 维护 `col_cnt / row_cnt`，生成 1-bit `is_left_raw = split_demo_en && (col_cnt < SPLIT_X*2)` | `is_left_raw` 仅 1 FF/级随流透传，左半屏每级透明直通 1 拍，仅用 5 FF 实现 **0 像素错位左右分屏** |
| **Stage 1** | `spu_blc_dpc` | • **BLC 黑电平校正**：`R' = max(0, R - blc)`, `G' = max(0, G - 2*blc)`, `B' = max(0, B - blc)`<br>• **1×3 水平 DPC 坏点/椒盐去噪**：2 像素移位寄存 `p0, p1` + 输入 `p2`；仅当 `p1` 相对 `p0, p2` 为**同向尖峰**（`(p1 > p0+th && p1 > p2+th)` 或 `(p1+th < p0 && p1+th < p2)`）时替换为 `(p0+p2)>>1` | 行首 (`col==0`) 与行尾 (`eol==1`) 直接输出 `p1`，杜绝跨行黑边伪影；不误伤正常黑白边缘 |
| **Stage 2** | `spu_wb_gain` | • **三通道白平衡 + 曝光数字增益（Q2.2 移位加）**：4-bit 系数 `g[3:0]` 表示 `g / 4`（`0.00×`–`3.75×`，步进 `0.25×`，默认 `4'd4 = 1.00×`）：<br>`out = (g[3]? x<<1:0) + (g[2]? x:0) + (g[1]? x>>1:0) + (g[0]? x>>2:0)`，饱和至 `31/63/31`<br>• `auto_ae_en=1` 时叠加 `spu_3a_stats` 的增益偏置 `ae_delta`（饱和 `[1..15]`） | 纯 3 加法器无乘法器；物理上可与 Stage 3 合并同拍省 20 FF（保持独立开关不变） |
| **旁挂** | `spu_3a_stats` | • **挂载位置在 Stage 2 后、Stage 3 前**（采集线性域增益后结果，形成真负反馈闭环且不受 Gamma 畸变干扰）<br>• 1/4 像素抽样统计平均亮度 `AE_MEAN`（`0..255`）、过曝/欠曝计数 `CLIP_HI/LO`、R/G/B 均值 `AWB_R/G/B`<br>• 帧尾与 `[AE_TARGET_LO, AE_TARGET_HI]` 迟滞比较，自动 ±1 调整下一帧 `ae_delta` | `opu_frame_done` 启动帧尾串行除法，算完后发 `stats_done`（≤ 64 个 `clk_opp` 周期）锁存入常开 `CRU` 只读寄存器；`PMU` 须等 `stats_done` 后才能关断 `PD_ISP`，断电后主机仍可读出 |
| **Stage 3** | `spu_gamma_tone` | 统一扩至 6-bit (`v∈[0..63]`) 做纯移位 4 段折线（0 ROM，R/B 算完右移回 5-bit 防色偏）：<br>• `00` **Linear**：直通<br>• `01` **sRGB Gamma**（γ≈1/2.2）：`[0..7]` `2×` → `[8..23]` `1.25×` → `[24..47]` `0.75×` → `[48..63]` `0.5×`<br>• `10` **Night Vision 夜视**：`[0..7]` `4×` → `[8..23]` `1×` → `[24..63]` `0.5×`<br>• `11` **High Contrast S 曲线**：暗部 `0.5×` → 中间 `1.5×` → 高光 `0.5×` | 仅比较器 + 移位加，肉眼夜视与对比度提升极其直观 |
| **Stage 4** | `spu_sharpen_fx` | 2 像素移位寄存 `p0, p1` + 输入 `p2`，高频细节 `hp = 2*p1 - p0 - p2`：<br>• `fx_mode=00` **正常锐化**：`|hp| < sharp_coring` 置 0 防放噪，按 `sharp_k ∈ {0, 1/4, 1/2, 1}` 算 `clamp(p1 + k*hp)`<br>• `fx_mode=01` **边缘轮廓提取**：输出 `|p2 - p0|` 高亮轮廓<br>• `fx_mode=10` **硬件灰度**：`Y6 = ({R,0} + 2*G + {B,0}) >> 2`<br>• `fx_mode=11` **夜视荧光绿**：保留 G 通道输出夜视仪风格 | 行首/行尾旁路保护；`is_left_raw=1` 时保持原图透明输出完成分屏合流 |

---

## 2. 5 大顶层模块分解与数据/控制面架构

### 2.1 5 大模块分解表
| 模块名 | 功能 | 内部子模块 |
| :--- | :--- | :--- |
| **`OTU`** | OV 摄像头转换视频流模块：接收外部 4-bit DVP 摄像头信号，2-FF 过采样 `cam_pclk` 解包为内部统一 16-bit AXI4-Stream 视频流；同时执行 4 象限 48-bit 亮度签名运动检测，静止时不唤醒后端处理 | `otu_dvp_rx`<br>`otu_motion_guard` |
| **`SPU`** | 视频流处理模块：接收 `OTU` 或直接视频流输入，执行全套 0 乘法器、0 行缓存、`II=1` 实时 Mini-ISP 处理（BLC/DPC、AWB/AE 增益、分段 Gamma/夜视、1×3 锐化与特效、硬件左右分屏对比）及旁挂 3A 统计与 Auto-AE 闭环 | `spu_in_unpack`<br>`spu_blc_dpc`<br>`spu_wb_gain`<br>`spu_3a_stats`<br>`spu_gamma_tone`<br>`spu_sharpen_fx` |
| **`OPU`** | 输出处理模块：将 `SPU` 处理后的内部视频流按 1:1 对称速率打包为外部 4-bit 实时视频流（RGB565 4 拍 / Gray8 2 拍），输出打拍同步信号（`pix_out[3:0]`, `out_valid`, `out_sof`）与 `uio_oe` 控制，帧尾产生 `opu_frame_done`；附带硬件测试彩条自检模式便于回片点亮 | `opu_stream_pack`<br>`opu_sync_ctrl`<br>`opu_test_pat` |
| **`CRU`** | 控制及寄存器模块：提供外部异步 2 线配置接口与 CDC 跨时钟桥，维护内部 APB-Lite CSR 寄存器组（含 `frame_start` 帧同步 Shadow 寄存器与常开 3A 只读回传缓存），并根据模式路由外部像素输入至 `OTU` 或直通 `SPU` | `cfg_if`<br>`cdc_bridge`<br>`reglist`<br>`in_mux` |
| **`PMU`** | 能源管理模块：统筹系统状态机（休眠 / 巡检 / 抓拍 / 直接视频流）、DVFS 握手与低电保护、统一 `clk_opp` 脉冲分频与时钟门控、`cam_xclk` 输出、软复位释放及 LP-DFT 旁路钳位 | `pmu_fsm`<br>`pmu_pwr_seq`<br>`pmu_clk_gen`<br>`pmu_dft_clamp` |

### 2.2 顶层互连框图（控制面与数据面分离）
![tiny-isp 顶层互连框图](../docs/top-specs/tiny_isp_top_interconnect.svg)

> 矢量源文件：[tiny_isp_top_interconnect.svg](../docs/top-specs/tiny_isp_top_interconnect.svg) ｜ PNG 预览：[tiny_isp_top_interconnect.png](../docs/top-specs/tiny_isp_top_interconnect.png) ｜ Python 绘图脚本：[gen_top_interconnect.py](../docs/top-specs/gen_top_interconnect.py)

### 2.3 修订后真实硅面积与触发器预算（SKY130 纯数字 `3×2` Tile 精算）
> 按 SKY130 实测标准单元尺寸精算：`nand2_1 = 3.754 µm²`（1 GE）、`sdfxtp_1`（无复位扫描 DFF，用于数据移位/流水）`= 27.53 µm²`、`sdfrtp_1`（带异步复位扫描 DFF，用于 FSM/CSR）`= 32.53 µm²`，并充分计入 `0x00`–`0x1F` 完整 CSR + Shadow 双缓冲、3A 统计累加器、2-FF CDC/RDC 同步器、跨界 Isolation/Keep-Alive 单元与 CTS 时钟树开销。  
> `3×2` Die 面积 **`508.76 × 225.76 µm = 114,858 µm²`**，扣除边界 Halo 及 3 电源域（`PD_AON` / `PD_CAM_RX` / `PD_ISP`）独立 N-well 间距、Tap 与方案 A Header Power-Switch 开销后，可用标准单元行面积约 **`~95,000 µm²`**（对比：`2×2` 可用约 ~58,000 µm²，利用率将飙升至 ~76%–90%，在禁 `met5` + 3 电源域下过于拥挤；升级 `3×2` 后回落至 **~47%–55%** 健康区间，且纯数字模板可随时无缝扩至 `4×2` / `6×2` / `8×2`）。

| 大模块 | 修订预估 FF 数量 | 修订预估活跃标准单元面积（含组合/扫描/低功耗开销） | 备注与物理收敛要点 |
| :--- | :---: | :---: | :--- |
| **`PMU`** | ~75–85 FF | ~4,200–5,000 µm² | 4 状态 FSM、巡检唤醒定时器、3-bit 分频器、RDC 同步、电源开关/ISO 时序控制器与 DFT 旁路（`PD_AON` `hdll`）；RTL 已完成（除 `pmu_dft_clamp`），Genus 试综合为 74 FF + 3 ICG、~3,460 µm²（不含扫描、时钟树与低功耗开销） |
| **`CRU`** | ~255–280 FF | ~13,400–15,000 µm² | 2 线异步配置接口、CDC 单向 Toggle 桥、`0x00`–`0x1F` CSR 组、`0x06`–`0x0D` Shadow 双缓冲、常开 3A 只读缓存与输入路由（`PD_AON` `hdll`）；`CRU` RTL 已完成，Genus 试综合为 274 FF、~10,150 µm²（不含扫描、时钟树与低功耗开销） |
| **`OTU`** | ~165–185 FF | ~8,000–9,500 µm² | `otu_dvp_rx` 2-FF 过采样与解包 + 4×12-bit 四象限现值/前值亮度签名寄存器与差分比较器（`PD_CAM_RX`） |
| **`SPU`** | ~325–365 FF | ~16,400–19,500 µm² | Stage 0–4 全流水（1×3 窗 2 像素移位寄存器 + Q2.2 增益 + 4 段 Gamma + 1×3 锐化/特效）+ `spu_3a_stats` 累加器与 Auto-AE 闭环（`PD_ISP`） |
| **`OPU`** | ~45–55 FF | ~2,200–3,000 µm² | 1:1 对称 4-bit 打包、打拍同步与 `uio_oe` 隔离控制 + 硬件彩条自检发生器（`PD_ISP`） |
| **全芯片合计** | **~865–970 FF** | **~44,000–52,000 µm²**（~11,800–13,900 真 NAND2-GE） | **`3×2` 利用率约 `~47%–55%`**（`44k–52k / 95k`），禁 `met5` + 3 电源域 + **方案 A 物理电源门控** + 全扫描链下布线与 IR-Drop 裕量充裕 |

---

## 3. 接口契约、引脚分配与时钟/像素协议

### 3.1 Tiny Tapeout 24-GPIO 精确引脚分配表（零冲突、纯数字视频流对称）
- **Tiny Tapeout 纯数字专用脚**：`clk` (`clk_sys`，标称 `24 MHz`)、`rst_n` (`rst_aon_n`，低有效硬复位)、`ena`（上电常 1）；物理层电源网为标准纯数字 **`VPWR`** / **`VGND`**（来自 `tt_block_3x2_pg.def`，**无 `analog_pins`、无 `ua[*]`、无 `VAPWR`**）。

| 方向组 | 引脚 | 信号名 | 关联模块 | 功能说明 | DFT 复用 (`test_mode=1`) |
| :---: | :---: | :--- | :---: | :--- | :--- |
| **`ui_in`** | `[0]` | `pix_in[0]` | `CRU`→`OTU`/`SPU` | 4-bit 输入像素流 bit 0 | **`scan_in`** |
| **`ui_in`** | `[1]` | `pix_in[1]` | `CRU`→`OTU`/`SPU` | 4-bit 输入像素流 bit 1 | **`scan_en`** |
| **`ui_in`** | `[2]` | `pix_in[2]` | `CRU`→`OTU`/`SPU` | 4-bit 输入像素流 bit 2 | 保留 |
| **`ui_in`** | `[3]` | `pix_in[3]` | `CRU`→`OTU`/`SPU` | 4-bit 输入像素流 bit 3 | — |
| **`ui_in`** | `[4]` | `cam_href` | `CRU`→`OTU`/`SPU` | 行有效 / `pix_valid` | — |
| **`ui_in`** | `[5]` | `cam_vsync` | `CRU`→`OTU`/`SPU` | 帧同步 / `frame_sync` | — |
| **`ui_in`** | `[6]` | `vdd_ready` | `PMU` | 外部 PMIC 升压稳定握手输入（高有效；固定电源板直接拉高 `1`） | 旁路忽略 |
| **`ui_in`** | `[7]` | `test_mode` | `PMU` | LP-DFT 测试模式使能（高有效） | 高电平激活 Scan/旁路 |
| **`uo_out`** | `[0]` | `cam_xclk` | `PMU` | 门控摄像头时钟输出（50% 占空比，`cam_xclk_sel` 选 3 或 12 MHz，不随档位变化） | 保持门控或透传 |
| **`uo_out`** | `[2:1]` | `vid[1:0]` | `PMU` | 外部 PMIC 4 档调压请求输出 | — |
| **`uo_out`** | `[3]` | `motion_irq` | `PMU` | 运动命中 / 帧完成中断输出（由 `IRQ_CTRL` 分别使能，复位默认关闭） | — |
| **`uo_out`** | `[4]` | `sys_active` | `PMU` | `SPU`/`OPU` 激活状态指示（调试 LED） | — |
| **`uo_out`** | `[5]` | `scan_out` | `PMU` / `PD_ISP` (经 ISO) | 扫描链串行输出（非测试/休眠钳位 `0`） | **Scan 串行输出** |
| **`uo_out`** | `[6]` | `out_sof` | `OPU` (经 ISO) | 输出视频流帧起始同步脉冲（断电钳位 `0`） | — |
| **`uo_out`** | `[7]` | `out_valid` | `OPU` (经 ISO) | 输出视频流像素/nibble 有效标志（兼行有效；断电钳位 `0`） | — |
| **`uio`** | `[3:0]` | `pix_out[3:0]` | `OPU` (经 ISO) | 4-bit 输出视频流（`PD_ISP` 激活时 `oe=4'b1111`，断电或 `scan_en=1` 时 `4'b0000` 高阻） | 扫描移位期高阻 |
| **`uio`** | `[4]` | `cfg_sck` | `CRU` (`oe=0`) | 外部异步 2 线配置时钟 (`clk_cfg`) | — |
| **`uio`** | `[5]` | `cfg_sio` | `CRU` (双向) | 外部异步 2 线配置数据（仅读事务 `RDATA` 阶段 `oe=1`，其余 `0`） | 扫描移位期 `oe=0` |
| **`uio`** | `[6]` | `cap_energy_ok` | `PMU` (`oe=0`) | PMIC Power-Good 输入（低电时限制高档升压；常规板直接拉高 `1`） | — |
| **`uio`** | `[7]` | `cam_pclk` / `wake_irq` | `CRU` / `PMU` (`oe=0`) | 工作态：摄像头像素时钟 `cam_pclk`（2-FF 过采样）；`SLEEP` 态（`cam_xclk=0`）：外部上升沿唤醒中断 `wake_irq` | — |

### 3.2 4-bit 像素流格式与采样约束
- **RGB565（`fmt_gray8 = 0`，4 拍/像素）**：默认 `nibble_lsb_first = 0`（高位先出）：拍 0=`{R[4:1]}`、拍 1=`{R[0], G[5:3]}`、拍 2=`{G[2:0], B[4]}`、拍 3=`{B[3:0]}`；输入与输出位序完全对称，1:1 同速无溢出。
- **Gray8（`fmt_gray8 = 1`，2 拍/像素）**：拍 0=`Y[7:4]`、拍 1=`Y[3:0]`；`OPU` 输出同样按 2 拍送出 `{G[5:0], G[5:4]}`，保证 1:1 永不溢出。
- **`cam_pclk` 2-FF 过采样约束**：OV 模式下启用 `pclk_en = 1` 时，不引入额外片内时钟树，要求传感器内部预分频（HM01B0 `OSC_CLK_DIV` / OV7670 `CLKRC`）满足 $f_{\text{pclk}} \le f_{\text{clk\_otu}} / 5$。
- **最小帧间消隐**：`cam_vsync` 有效沿须比上一帧最后一个 nibble 晚 ≥ 96 个 `clk_opp` 周期，留给流水线排空、3A 帧尾除法（≤ 64 拍）与 `stats_done`，保证新旧两帧不重叠。
- **内部统一数据面（AXI4-Stream Video）**：`pix_data[15:0]` (`{r[4:0], g[5:0], b[4:0]}`)、`pix_valid`、`pix_sof` (`tuser`)、`pix_eol` (`tlast`)、`is_left_raw`。

### 3.3 时钟架构建议（兼顾低压时序收敛与零域间 CDC）
- 仅在 `PMU` 入口放置极小的 **3-bit 同步分频计数器**（~10 FF，2 级逻辑）挂在原始 `clk` 上；
- 通过 `sdlclkp` 同步脉冲门控出统一 **`clk_opp`** 供给 `PMU`/`CRU` 主逻辑、`OTU`（经域级 ICG）与 `SPU`/`OPU`（经域级 ICG），另出一路 50% 占空比 `cam_xclk`；
- **收益**：天然无毛刺、三域同源零域间 CDC、低电压工作点下慢速 HVT 常开域与后端同步降频轻松收敛。

### 3.4 配置协议与寄存器映射
- 复位后 `force_sleep = 1`，芯片停在 `SLEEP`，主机写好配置后清零启动；Shadow 寄存器在 `frame_start`（`cam_vsync` 有效沿）更新，可用 `IRQ_CTRL.shadow_hold`（`0x18`）成组更新。
- 完整 2 线异步协议帧格式（17 拍写 / 19 拍含 2 拍 Turnaround 读、防失步复位、Shadow 机制）及 `0x00`–`0x1F` 全部寄存器定义见独立专题文档：👉 **[docs/register_map.md](../docs/register_map.md)**。

---

## 4. 专题架构文档入口（持续迭代）

- **低功耗设计（Power Domain 划分 / DVFS 工作点[待定] / 工作模式矩阵）**：👉 **[docs/low_power.md](../docs/low_power.md)**
- **CDC / RDC 风险点与签核记录（待补充）**：👉 **[docs/cdc_rdc.md](../docs/cdc_rdc.md)**
- **DFT 扫描链与 ATPG 信息（待补充）**：👉 **[docs/dft.md](../docs/dft.md)**
- **分工与可交互流程时间线（分工待补充；含 `TTSKY27a` 提前红线 `2027-04-20`）**：👉 **[docs/timeline.html](../docs/timeline.html)** ｜ **[docs/summary.md](../docs/summary.md)**

---

## 5. 商业 EDA 签核计划（NCSU 服务器 + SKY130 实测授权校验）

> 完整“商业 EDA vs TT 开源 EDA”分步骤对照与无权限/未安装避坑清单见 [docs/summary.md §9](../docs/summary.md#9-全流程-eda-工具链对照与授权实测商业-eda-vs-tt-开源-eda)。

| 签核维度 | 目标落点 | 实测可用商业 EDA（已验证二进制 + 实时授权 + SKY130 配套） |
| :--- | :--- | :--- |
| **1. CDC / RDC** | `cfg_sck` (`clk_cfg`) ↔ `clk_opp` 异步配置桥；`rst_n` ↔ `rst_rx_n / rst_isp_n` 域级软复位 | **Cadence JasperGold (`jasper_2026.06p002`)** `check_cdc`（含 `-reset` RDC 检查，已实测签出 `jasper_fao`；*注：SpyGlass / VC Static / qverify 在当前服务器未安装*） |
| **2. UPF 2.1** | 3 电源域（`PD_AON` / `PD_CAM_RX` / `PD_ISP`）+ 4 状态 PST + 跨界 Isolation | **Cadence Conformal Low Power (`CONFRML261/bin/lec -lp`)**（实测签出 `Conformal_Low_Power 26.1`）+ **Xcelium (`XCELIUM2603`) / VCS + Verdi UPFA** 掉电仿真 |
| **3. DVFS / MCMM & RC** | 多压角 Setup/Hold 收敛 + 寄生提取 + 功耗与 IR-Drop | **Cadence Genus / Innovus (`DDI261`)** + **Quantus (`QUANTUS261`, 已验证 SKY130 `qrcTechFile` 可读)** + **Tempus / Voltus (`SSV261`, Voltus 需 `libgen` 现建 PGV)**；备选 Synopsys **PrimeTime / PrimePower**（先用 `lc_shell` 将 `.lib` 转 `.db`；*StarRC 缺 SKY130 `.nxtgrd` 不可用*） |
| **4. Power Gating** | **方案 A（`3×2` 充裕支撑）**：`IC261 + LIBERATE261` 自建 9T 兼容 `pfet_01v8_hvt` Header Switch 宏（注意独立 N-well `VPB` 偏置与护环）；**方案 B（保底）**：前端 UPF 满血，物理层用双层 ICG + Isolation + 外部调压 | UPF + `CONFRML261` + `DDI261` + `SSV261` (+ `IC261`/`SPECTRE261`/`LIBERATE261`) |
| **5. LP-DFT** | 全芯片 Scan Chain（`sdfrtp` + `sdfxtp` + `sdlclkp`），测试旁路 ICG/开关/Iso | **Cadence Genus DFT (`DDI261`) + Modus (`MODUS261`, 实测 300 授权)**；备选 **Siemens Tessent (`tessent2021.2`)**（*注：Synopsys `txs`/TestMAX 未安装*） |
| **6. DRC / LVS** | `3×2` 纯数字 Custom GDS 物理签核与 TT 强制门槛 | **Cadence Pegasus (`PEGASUS261`)**（实测自带 NCSU SKY130 `sky130_magic_cross.drc.pvl` & `sky130.lvs.v0.0_1.2.pvl.ncsuflavor`）+ **TT 官方开源 Magic / KLayout / Netgen + GitHub CI `custom_gds@ttsky27a` + `precheck@ttsky27a`**（*注：商业 NDA `/mnt/designkits/skywater/pdk/V2.1.308` 实测 `Permission denied`，Calibre 缺 SKY130 DRC 规则*） |

---

## 6. 已实测的 Tiny Tapeout 规则、PDK 体检与服务器环境

### 6.1 仓库关键模板与交付契约
- **官方纯数字模板与 CI 工作流**：
  - [info.yaml](../info.yaml)（`yaml_version: 6`，纯数字 `tiles: "3x2"`，`clock_hz: 24000000`，`top_module: "tt_um_asd861_tiny_isp"`，无 `analog_pins`/`uses_vapwr`/`ua[*]`）
  - `.github/workflows/gds.yaml`（对齐 `TinyTapeout/tt-gds-action/custom_gds@ttsky27a`、`precheck@ttsky27a`、`viewer@ttsky27a`，`pdk: sky130A`，`gds_path: gds/${top}.gds`、`lef_path: lef/${top}.lef`、`verilog_path: gl/${top}.v`，**完全绕过 OpenROAD/LibreLane**）
  - `.github/workflows/docs.yaml` & [docs/info.md](../docs/info.md)（TT 官方英文 Datasheet 自动构建，图片单张 <512 KB、总计 <1 MB）
  - `.github/workflows/test.yaml` & `test/`（cocotb 2.1 + Icarus Verilog RTL 回归测试）
  - [src/project.v](../src/project.v)（纯数字 RTL 顶层封装，无 `ua`/`VAPWR`）与纯数字 DEF 模板：
    - 主力槽位：**[pnr/templates/tt_block_3x2_pg.def](../pnr/templates/tt_block_3x2_pg.def)**（`DIEAREA ( 0 0 ) ( 508760 225760 )`，43 个 `met4` 信号引脚 + `VPWR`/`VGND`）
    - 备选槽位：[pnr/templates/tt_block_2x2_pg.def](../pnr/templates/tt_block_2x2_pg.def)（`334.88 × 225.76 µm`）、[pnr/templates/tt_block_4x2_pg.def](../pnr/templates/tt_block_4x2_pg.def)（`682.64 × 225.76 µm`）
- **纯数字电源网统一优势**：
  - 切换为官方纯数字模板后，`tt_block_3x2_pg.def` 中的 `SPECIALNETS`（**`VPWR` / `VGND`**）、Innovus 导出的 LEF/GDS 电源端口、以及带电源引脚的门级网表 `gl/tt_um_asd861_tiny_isp.v` 全部统一使用 **`VPWR` / `VGND`**，彻底消除了原模拟模板 `VDPWR` vs `VPWR` 命名不一致的隐患！

### 6.2 Tiny Tapeout `sky130A` 纯数字 Precheck 源码实测规则
- **模板自动匹配**：当 `info.yaml` 不含 `analog_pins`（或为 0）时，`tt-support-tools/precheck/precheck.py` 自动选取 `tech/sky130A/def/tt_block_<tiles>_pg.def`（支持 `1x1, 1x2, 2x2, 3x2, 4x2, 6x2, 8x2`）。
- **仅有的 3 个禁用层**：`met5.drawing`、`met5.pin`、`met5.label`（严禁出现任何 Metal 5！）。
- **白名单常规层**：`hvtp`、`lvtn`、`dnwell`、`nwell`、`met1`–`met4` 全部允许。
- **电源条规则**：`VPWR` / `VGND` 必须是 `met4` 垂直条且线宽 **≥ 1.2 µm**（1200 DBU），延伸至距上下边界 10 µm 以内，并在 GDS 中同时具备重叠的 `met4.drawing` + `met4.pin` + `met4.label`；LEF 中标记 `USE POWER` / `USE GROUND`。
- **信号引脚与边界**：43 个数字信号引脚坐标/尺寸必须严格匹配 `tt_block_3x2_pg.def`（`met4.drawing` + `met4.pin` + `met4.label`），`prBoundary.boundary` 必须严格为 `(0, 0)-(508.76, 225.76)` 且零图形越界。
- **DRC 与网表检查**：Magic DRC + KLayout `sky130A_mr.drc` + `zeroarea.rb.drc` + `pin_check` + `power_pin_check`（要求 `gl/tt_um_asd861_tiny_isp.v` 含 `VPWR`/`VGND` 且通过 `yowasp-yosys read_verilog -sv`）；GDS 顶层 cell、LEF macro、`info.yaml` `top_module` 必须完全同名。

### 6.3 PDK 选型体检结论：为何保留 SKY130 (`sky130A`) 而非 GF180MCU (`gf180mcuD`)

经对 NCSU 服务器双工艺套件实测体检（`/mnt/designkits/sky130/dk_open/share/pdk/sky130A/libs.ref/` vs `/mnt/designkits/gf180MCU/dk_open/share/pdk/gf180mcuD/libs.ref/`），**明确保留 SkyWater SKY130 (`sky130A`) 作为本芯片目标工艺**：

| 评估维度 | SkyWater SKY130 (`sky130A`) — **选定** | GlobalFoundries GF180MCU (`gf180mcuD`) — **排除** |
| :--- | :--- | :--- |
| **多阈值库 (MVT / HVT)** | ✅ 具备等高 9T RVT (`sky130_fd_sc_hd`) + 长沟道低漏电 HVT (`sky130_fd_sc_hdll`, `L=180 nm`)，支持 `PD_AON` 与 `PD_ISP` 混排 | ❌ 开源库仅提供单阈值 5V 厚氧标准单元（`gf180mcu_fd_sc_mcu7t5v0` / `mcu9t5v0`），无 MVT/HVT 划分 |
| **UPF 低功耗单元** | ✅ 原生自带 `lpflow_inputiso*`、`lpflow_isobufsrc*`、`lpflow_clkbufkapwr*`、`lpflow_lsbuf*` + `sdlclkp` 扫描 ICG + `sdf*` 扫描 DFF | ❌ **0 个** Isolation / Level-Shifter / Keep-Alive 单元，无法完整跑通多域 UPF 2.1 低功耗闭环 |
| **多压 DVFS `.lib` 工艺角** | ✅ 原生覆盖 `1.28V / 1.44V / 1.60V / 1.76V / 1.80V / 1.95V` 细粒度低压角，直接支撑 MCMM DVFS 签核 | ❌ 面向 5V/3.3V 粗粒度高压供电，缺乏细粒度低压 DVFS `.lib` 工艺角 |
| **Tiny Tapeout 班次就绪度** | ✅ 官方 `tt-gds-action` 已发布 **`@ttsky27a`** 标签与完整纯数字 `tt_block_*_pg.def` 模板 | ❌ 尚无 `ttgf27a` 官方标签 |

#### 本地 SKY130 PDK 低功耗单元体检明细
路径：`/mnt/designkits/sky130/dk_open/share/pdk/sky130A/libs.ref/`（Cadence 9T 参考库 `/mnt/designkits/sky130/dk_cadence/sky130_scl_9T_0.0.5/`）。

| 库名 | 行高/Tracks | 底层晶体管（`.spice` 实测） | 已确认的关键低功耗单元 | 结论与避坑点 |
| :--- | :---: | :--- | :--- | :--- |
| **`sky130_fd_sc_hd`** | 9T (`2.72 µm`) | `nfet_01v8` + `pfet_01v8_hvt` (`L=150 nm`) | `dlclkp_1/2/4`、`sdlclkp_1/2/4`、`lpflow_inputiso{0n,0p,1n,1p,latch}_1`、`lpflow_isobufsrc*`、`lpflow_clkbufkapwr*`、`lpflow_lsbuf*` | **主力域 `PD_ISP` 黄金库**，100% 过 TT Precheck |
| **`sky130_fd_sc_hdll`** | 9T (`2.72 µm`) | `nfet_01v8` + `pfet_01v8_hvt` (**`L=180 nm`** 长沟道低漏电) | `sdlclkp_1/2/4`、`isobufsrc_1/2/4/8/16` | **常开域 `PD_AON` 黄金库**，与 `hd` 等高可混放。<br>**避坑**：库内含极少数引用 `sky130_fd_pr__res_generic_m5` 的单元，综合/P&R 必须将含 `m5` 单元设 `dont_use`！ |
| **`sky130_fd_sc_lp`** | 11T (`3.33 µm`) | `nfet_01v8` + `pfet_01v8` + `pfet_01v8_hvt` | `srsdfrtp_1` 等 State-Retention Scan DFF | 11T 与 9T 行高不兼容，且本设计配置全在常开 `CRU`，无需引入 |
| **Power Switch Header/Footer** | — | — | 实测开源库与 `dk_cadence` 均无现成标准单元 | 方案 A 需用 `IC261 + LIBERATE261` 自建并表征 9T 兼容 `pfet_01v8_hvt` Header Switch 宏（`3×2` 面积充裕） |

**多压 `.lib` 实测可用**：`hd` 与 `hdll` 原生带 `ff_n40C_1v56/1v65/1v76/1v95`、`ss_n40C_1v28/1v44/1v60/1v76`、`tt_025C_1v80`、`ss_100C_1v60` 等 Corner，原生支撑后续多压 DVFS 签核。

### 6.4 NCSU 服务器实测可用的商业 EDA 工具、开源工具与参考流

> **服务器授权入口**：Cadence `2101@cadence-lic.ece.ncsu.edu` ｜ Synopsys `27000@synopsys-lic.ece.ncsu.edu` ｜ Siemens `1717@mg-salt-lic.ece.ncsu.edu` ｜ 开源 Conda：`/mnt/designkits/sky130/tools/miniconda/envs/ncsu-sky130/bin`

| 步骤 | 商业 EDA（NCSU + SKY130 实测可用） | 开源 EDA（服务器 / TT CI） | 不可用 / 实测避坑 |
| :--- | :--- | :--- | :--- |
| **Lint** | **Cadence JasperGold** (`jasper_2026.06p002`, `check_superlint`) | `iverilog -Wall`（服务器已装）；`Verilator`（Team 本机/CI） | Synopsys `spyglass` 目录为空未安装 |
| **验证仿真（前仿 / 后仿）** | **Cadence Xcelium** (`XCELIUM2603/tools/bin/xrun`)、**Synopsys VCS + Verdi** (`Y-2026.03`)、**Siemens Questa** (`questa2026.1`) | `iverilog` + `pytest`/`cocotb`（服务器与 TT CI `test.yaml`）；`Verilator`（Team 本机） | 开源仿真器不支持 UPF 掉电腐蚀仿真 |
| **CDC / RDC** | **Cadence JasperGold** (`jasper_2026.06p002`, `check_cdc` 含 `-reset` RDC，实测签出 `jasper_fao`) | 无商业级开源替代 | `spyglass` / `vc_static` / `qverify` 均缺二进制 |
| **低功耗验证 (UPF)** | **Cadence Conformal LP** (`CONFRML261/bin/lec -lp`，实测签出 `Conformal_Low_Power 26.1`)；备选 **Synopsys Formality-LP**；动态仿真用 **Xcelium / VCS + Verdi UPFA** | 无开源替代 | 仅商业工具支持 IEEE 1801 多域静态与掉电仿真 |
| **综合** | **Cadence Genus** (`DDI261`, 原生直读 `.lib`)；备选 **Synopsys DC** (`syn`, 需先用 `lc_shell` 将 `.lib` 转 `.db`) | `Yosys`（Team 本机单域摸底） | `Yosys` 不支持多域 UPF / `hd`+`hdll` MVT 混排 |
| **DFT / ATPG** | **Cadence Genus DFT + Modus** (`MODUS261`, 300 授权)；备选 **Siemens Tessent** (`tessent2021.2`) | 无开源替代 | Synopsys `txs` (TestMAX) 目录为空未安装 |
| **物理实现 (P&R)** | **Cadence Innovus** (`DDI261`, 300 授权，SKY130 纯数字 `3×2` Custom GDS 主力)；备选 **ICC2 / Fusion Compiler** | CI 经 `custom_gds@ttsky27a` 完全绕过 OpenROAD/LibreLane | 禁 `met5`；严格对齐 `tt_block_3x2_pg.def` 引脚与 `VPWR`/`VGND` 电源条 |
| **寄生提取 (RC)** | **Cadence Quantus** (`QUANTUS261`, `dk_cadence/sky130_pdk_latest/quantus/extraction/typical/qrcTechFile` 实测可读) | `Magic ext2spef`（服务器已装）；`OpenRCX`（Team 本机） | **StarRC 不可用**：缺 SKY130 `.nxtgrd`（商业 NDA `/mnt/designkits/skywater/pdk/V2.1.308` 实测 `Permission denied`） |
| **静态时序 (STA)** | **Cadence Tempus** (`SSV261`, 直读 `.lib`)；备选 **Synopsys PrimeTime** (`prime`, 需 `lc_shell` 转 `.db`) | `OpenSTA`（Team 本机单角预检） | `hd`/`hdll` 均含完整多压 `.lib` 支持 MCMM |
| **功耗 / IR-Drop** | **Cadence Voltus** (`SSV261`, 300 授权) + **Synopsys PrimePower** (`prime`, 180 授权) | `OpenSTA` 粗略功耗（无 IR-Drop） | SKY130 无现成 `.cl` PGV，Voltus 需先用 `libgen` 现建 PGV |
| **物理验证 (DRC/LVS)** | **Cadence Pegasus** (`PEGASUS261`, 自带 `sky130_magic_cross.drc.pvl` 与 `sky130.lvs.v0.0_1.2.pvl.ncsuflavor`) | **Magic DRC + KLayout (`sky130A_mr.drc`) + Netgen LVS + TT CI `precheck@ttsky27a`** | **Calibre DRC 不可用**：NDA PDK 无权限，缺 `calibre-drc.rul` |
| **等价性检查 (LEC)** | **Cadence Conformal LEC** (`CONFRML261`, 300 授权)；备选 **Synopsys Formality** (`fm`, 60 授权) | 无商业级开源替代 | — |
| **自建宏与表征 (可选)** | **Cadence Virtuoso (`IC261`) + Spectre + Liberate (`LIBERATE261`)** | `Magic` / `Xschem` + `Ngspice`（服务器已装，无自动表征） | 仅方案 A 自建 PMOS Header Switch 宏时需要 |

- **可复用参考流**：
  1. NCSU Silicon Den SKY130 `mflowgen`：`/home/czhao27/silicon-den/clubs-silicon-den--2026-sprg-sky130-digital-onboarding/` 与 `clubs-silicon-den--2026-sprg-sky130-mixed-chipbuilder/`（含 Pegasus LVS 实测通关流 `LVS_DEFAULT_FLOW.md`）
  2. ECE 720 Synopsys PDRM：`/mnt/coe/workspace/ece/ece720-common/flows/gf180MCU/pdrm.tar.gz`

---

## 7. 回片实机演示剧本（纯视频流双向验证）

1. **直接视频流分屏 + 多级算法实测（`VIDEO_DIRECT_STREAM`，`OTU` 断电）**：
   - 底板 RP2350（兼容 RP2040）喂入暗光/偏色/含椒盐噪点视频流，打开 `split_demo_en=1` → 上位机实时接收 4-bit 输出流，大屏呈现 **左半屏暗噪原图 vs 右半屏芯片硬件 ISP 实时精修**；在线通过 2 线配置口动态开关 BLC / DPC / 白平衡 / 夜视 Gamma / 锐化 / 边缘提取 / 夜视绿，并实时观测 Auto-AE 闭环收敛。
   - 带硬件彩条模式（`opu_test_pat=1`），回片上电 3 秒即可脱离摄像头验证输出链路与上位机解码。
2. **OV 摄像头常开巡检与按需唤醒实测（`OV_WATCH_LP ↔ OV_CAPTURE_HP`）**：
   - 接入原生 4-bit 1.8V HM01B0（或拆包后的彩色 OV7670）+ 功率计；画面静止时仅 `OTU` 巡检，`SPU`/`OPU` 断电待机；目标进入视野瞬间触发 `motion_hit` 唤醒后端完成实时 ISP 处理并输出清晰视频流。
