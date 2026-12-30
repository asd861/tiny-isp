# `tiny-isp` 项目架构与规格汇总 (`docs/summary.md`)

> **定位**：面向团队快速查阅的轻量级总览与导航页。完整工程细节、PDK 体检与服务器工具链请见全局手册 [src/full_info.md](../src/full_info.md)。  
> **目标工艺 / 班次**：SkyWater SKY130 (`sky130A`) · Tiny Tapeout `TTSKY27a`（**纯数字 `3×2` Tiles**，`508.76 × 225.76 µm = 114,858 µm²`，[tt_block_3x2_pg.def](../pnr/templates/tt_block_3x2_pg.def)，可无缝扩展至 `4×2` / `6×2` / `8×2`）  
> **模板与交付链路**：官方纯数字 `TinyTapeout/ttsky-verilog-template` + **商业 EDA（Cadence Genus / Innovus / Modus / Conformal LP / Voltus / JasperGold）** + **`custom_gds@ttsky27a`**（完全绕过 OpenROAD/LibreLane，直出 `gds/`、`lef/`、`gl/` 过官方 `precheck@ttsky27a`）

---

## 1. 功能定位与工作模式

**`tiny-isp`** 是一款超低功耗常开多电源域 **Mini-ISP 实时视频流协处理器**（0 硬件乘法器、0 行缓存 SRAM、`II=1` 实时吞吐；顶层模块 `tt_um_asd861_tiny_isp`，修订后实估 **~865–970 FF**、**~44,000–52,000 µm²** 活跃标准单元面积，`3×2` 利用率 **~47%–55%**，充裕容纳方案 A 物理电源门控），支持两大纯视频流输入/输出模式：

1. **OV 摄像头模式（`ov_mode = 1`）**：接收外部 4-bit DVP 摄像头视频流（原生 4-bit HM01B0 或经拆包的 OV7670），经 `OTU` 解包与 48-bit 四象限运动守门后，送入 `SPU → OPU` 完成全套实时 ISP 算法处理并输出 4-bit 处理后视频流（静止巡检时保持后端断电，运动命中或强制流模式时唤醒处理）。
2. **直接视频流模式（`ov_mode = 0`）**：外部主机直接喂入 4-bit 同步视频流，绕过 `OTU`（`OTU` 所在域物理断电零功耗），经 `SPU → OPU` 实时 ISP 处理后直接输出 4-bit 视频流，支持硬件左右分屏原图/精修实时对比。

### 核心 ISP 处理流水线（统一内部 RGB565，每级带独立 Bypass 与 ICG）
- **Stage 0 (`spu_in_unpack`)**：输入格式统一（RGB565 4 拍 / Gray8 2 拍）与 1-bit `is_left_raw` 硬件分屏标记（0 像素错位对齐）
- **Stage 1 (`spu_blc_dpc`)**：BLC 黑电平校正 + 1×3 水平坏点/椒盐去噪（同向尖峰检测 + 行首尾保护）
- **Stage 2 (`spu_wb_gain`)**：R/G/B Q2.2 移位加白平衡与曝光增益（`0.00×`–`3.75×`）+ 片内 Auto-AE 闭环增益偏置
- **旁挂 (`spu_3a_stats`)**：挂在 Stage 2 后、Stage 3 前，1/4 抽样统计帧均亮度、过/欠曝计数与 R/G/B 均值，内置迟滞比较 Auto-AE 步进器，帧尾锁存入 `CRU`
- **Stage 3 (`spu_gamma_tone`)**：4 曲线分段线性 Gamma / 暗光夜视 Tone Mapping（Linear / sRGB / Night Vision / High Contrast S 曲线）
- **Stage 4 (`spu_sharpen_fx`)**：1×3 水平锐化（带防噪 coring 门限）+ 视觉特效（正常锐化 / 边缘提取 / 硬件灰度 / 夜视绿）

### PDK 选型体检结论（为何保留 SKY130 而非 GF180MCU）
- 经 NCSU 服务器实测审计 `/mnt/designkits/gf180MCU/dk_open/share/pdk/gf180mcuD/` 与 `/mnt/designkits/sky130/dk_open/share/pdk/sky130A/`，**明确保留 SkyWater SKY130 (`sky130A`)**：
  1. **`gf180mcuD` 缺失多阈值 MVT/HVT 库**：开源库仅提供单阈值 5V 厚氧单元（`mcu7t5v0` / `mcu9t5v0`），而 SKY130 具备等高 9T RVT (`sky130_fd_sc_hd`) + 长沟道 HVT (`sky130_fd_sc_hdll`) 混排能力。
  2. **`gf180mcuD` 零 UPF 低功耗专用单元**：无 Isolation / Level-Shifter / Keep-Alive 单元；SKY130 `hd` 原生自带 `lpflow_inputiso*` / `lpflow_isobufsrc*` / `lpflow_clkbufkapwr*` / `lpflow_lsbuf*` 及 `sdlclkp`、`sdf*` 扫描单元。
  3. **`gf180mcuD` 缺乏细粒度多压 DVFS 工艺角**：SKY130 原生带 `1.28V / 1.44V / 1.60V / 1.76V / 1.80V / 1.95V` 多压 `.lib`，天然支撑 MCMM DVFS 签核。
  4. **流片班次就绪度**：Tiny Tapeout 官方 `tt-gds-action` 已发布 **`@ttsky27a`** 标签与完整纯数字 `tt_block_*_pg.def` 模板，而尚无 `ttgf27a` 标签。

---

## 2. 大模块分解

| 模块名 | 功能 | 内部子模块 |
| :--- | :--- | :--- |
| **`OTU`** | OV 摄像头转换视频流模块：接收外部 4-bit DVP 摄像头信号，2-FF 过采样 `cam_pclk` 解包为内部统一 16-bit AXI4-Stream 视频流；同时执行 4 象限 48-bit 亮度签名运动检测，静止时不唤醒后端处理 | `otu_dvp_rx`<br>`otu_motion_guard` |
| **`SPU`** | 视频流处理模块：接收 `OTU` 或直接视频流输入，执行全套 0 乘法器、0 行缓存、`II=1` 实时 Mini-ISP 处理（BLC/DPC、AWB/AE 增益、分段 Gamma/夜视、1×3 锐化与特效、硬件左右分屏对比）及旁挂 3A 统计与 Auto-AE 闭环 | `spu_in_unpack`<br>`spu_blc_dpc`<br>`spu_wb_gain`<br>`spu_3a_stats`<br>`spu_gamma_tone`<br>`spu_sharpen_fx` |
| **`OPU`** | 输出处理模块：将 `SPU` 处理后的内部视频流按 1:1 对称速率打包为外部 4-bit 实时视频流（RGB565 4 拍 / Gray8 2 拍），输出打拍同步信号（`pix_out[3:0]`, `out_valid`, `out_sof`）与 `uio_oe` 控制，帧尾产生 `opu_frame_done`；附带硬件测试彩条自检模式便于回片点亮 | `opu_stream_pack`<br>`opu_sync_ctrl`<br>`opu_test_pat` |
| **`CRU`** | 控制及寄存器模块：提供外部异步 2 线配置接口与 CDC 跨时钟桥，维护内部 APB-Lite CSR 寄存器组（含 `frame_start` 帧同步 Shadow 寄存器与常开 3A 只读回传缓存），并根据模式路由外部像素输入至 `OTU` 或直通 `SPU` | `cru_cfg_if`<br>`cru_cdc_bridge`<br>`reglist`<br>`cru_in_mux` |
| **`PMU`** | 能源管理模块：统筹系统状态机（休眠 / 巡检 / 抓拍 / 直接视频流）、DVFS 握手与低电保护、统一 `clk_opp` 脉冲分频与时钟门控、`cam_xclk` 输出、软复位释放及 LP-DFT 旁路钳位 | `pmu_fsm_dvfs`<br>`pmu_clk_gen`<br>`pmu_dft_clamp` |

![tiny-isp 顶层互连框图](./top-specs/tiny_isp_top_interconnect.svg)

---

## 3. 配置协议与寄存器表

- **协议简述**：外部采用纯 `cfg_sck` 同步帧头半双工 2 线协议（`uio[4]=cfg_sck`, `uio[5]=cfg_sio`），经 `cru_cdc_bridge` 转内部 APB-Lite；`0x06`–`0x0D` 与 `auto_ae_en` 为 `frame_start`（`cam_vsync` 有效沿）生效的 Shadow 寄存器，`0x11`–`0x17` 为常开 3A 只读统计，`0x18` 为中断使能与 Shadow 成组更新控制，`0x1F` 为 `CHIP_ID (0xA1)`。
- **详细文档**：👉 **[register_map.md](./register_map.md)**

---

## 4. CDC 风险点

- *待补充*
- **详细文档**：👉 **[cdc_rdc.md](./cdc_rdc.md)**

---

## 5. DFT 信息

- *待补充*
- **详细文档**：👉 **[dft.md](./dft.md)**

---

## 6. 低功耗设计

- 涵盖 3 电源域（`PD_AON` / `PD_CAM_RX` / `PD_ISP`）与 5 大模块映射、DVFS 工作点表（待定）及 4 种系统工作模式上电矩阵。
- **详细文档**：👉 **[low_power.md](./low_power.md)**

---

## 7. 分工与流程时间线

### 7.1 团队分工
- *待补充*

### 7.2 流程时间线（可交互拖动）
- **交互式甘特图（浏览器直接打开，支持拖拽平移/拉伸、编辑、导出 Markdown/JSON）**：👉 **[timeline.html](./timeline.html)**
- **Batch 提前截止缓冲红线**：**`2027-04-20`**（`TTSKY27a` 官方预计 `2027-05` 截稿，已提前预留缓冲；内部锁版冻结目标 **`2027-04-12`**）。

| Milestone | 建议起止日期 | 交付要点 |
| :--- | :---: | :--- |
| 1. 架构与规格冻结 | `2026-12-23` ~ `2027-01-03` | `full_info.md`、寄存器表、接口契约冻结 |
| 2. 算法建模 (Python) | `2027-01-01` ~ `2027-01-18` | 5 级 ISP + 3A + 48b 运动检测黄金模型 |
| 3. RTL 设计编码 | `2027-01-12` ~ `2027-02-10` | `OTU / SPU / OPU / CRU / PMU` 全部模块 |
| 4. 前仿验证 (SV/UPF) | `2027-01-28` ~ `2027-02-26` | 单模块 + 全芯片回归 + UPF 掉电仿真 |
| 5. FPGA 原型验证 | `2027-02-14` ~ `2027-03-10` | 摄像头与直接视频流上板实拍分屏 |
| 6. CDC / DFT / 低功耗签核 | `2027-02-22` ~ `2027-03-18` | JasperGold CDC/RDC / Conformal LP / Modus ATPG |
| 7. 综合与后端 P&R | `2027-03-01` ~ `2027-03-31` | Genus / Innovus `3×2` / MCMM / Voltus |
| 8. 后仿 (GLS) & DRC/LVS | `2027-03-22` ~ `2027-04-11` | 带 SDF 网表后仿 + 物理规则清零 |
| 9. TT Precheck & 锁版提交 | `2027-04-08` ~ `2027-04-18` | `custom_gds@ttsky27a` + Precheck 全绿，赶在 `2027-04-20` 前提交 |

---

## 8. 关联文档索引

| 文档 | 用途 |
| :--- | :--- |
| [README.md](../README.md) | GitHub 仓库主页导航 |
| [src/full_info.md](../src/full_info.md) | 项目全局完整说明书（Single Source of Truth：架构、公式、引脚、PDK 与服务器环境） |
| [docs/register_map.md](./register_map.md) | 2 线配置协议与全部 CSR 寄存器定义 |
| [docs/low_power.md](./low_power.md) | Power Domain 划分、DVFS 工作点与工作模式矩阵 |
| [docs/cdc_rdc.md](./cdc_rdc.md) | CDC / RDC 风险点与签核记录（待补充） |
| [docs/dft.md](./dft.md) | DFT 扫描链与 ATPG 信息（待补充） |
| [docs/timeline.html](./timeline.html) | 可交互拖动项目进度时间轴 |
| [docs/info.md](./info.md) | Tiny Tapeout 官方英文 Datasheet（CI 自动构建用） |

---

## 9. 全流程 EDA 工具链对照与授权实测（商业 EDA vs TT 开源 EDA）

> **核验基准**：以下结论已于 `claws-compute3.ece.ncsu.edu` 逐项实测 **二进制可执行文件 + 实时 License Server (`lmstat` / 实际签出) + SKY130 PDK 文件读取权限**。  
> **核心结论**：**Cadence 全家桶（Genus / Innovus / Conformal LP / Modus / JasperGold / Xcelium / Tempus / Voltus / Quantus / Pegasus）在当前账号 + SKY130 上 100% 授权与 PDK 配套齐全**，作为商业主力流并经 `custom_gds@ttsky27a` 直出交付（完全绕过 OpenROAD/LibreLane）；Team 成员在本地电脑或 GitHub CI 上使用 **TT 开源工具链**做算法、功能仿真（`test.yaml`）与最终 Precheck。

### 9.1 分步骤工具对照与执行归属表

| 流程步骤 | 你可用的商业 EDA（NCSU + SKY130 实测可用） | TT 开源 EDA（给 Team 用） | 谁来跑 / 商业独占 | SKY130 授权与配套实测备注 |
| :--- | :--- | :--- | :---: | :--- |
| **1. 算法建模** | —（通用 Python） | **Python 3 + NumPy / Pillow / OpenCV** | **Team + 你（共用开源）** | 无需商业 EDA，全员统一黄金模型 |
| **2. RTL 静态 Lint** | **Cadence JasperGold Superlint** (`jasper_2026.06p002`, `check_superlint`) | **Verilator (`--lint-only`) / Icarus (`iverilog -Wall`)** | Team 日常预检；**你跑商业签核** | 实测 `jasper_fao` / `jasper_lint` 授权签出通过；*注意 Synopsys SpyGlass 未安装* |
| **3. 前仿验证（功能 + UPF）** | **Cadence Xcelium (`XCELIUM2603`)** / **Synopsys VCS (`Y-2026.03`) + Verdi** / **Siemens Questa (`questa2026.1`)** | **cocotb + Icarus Verilog (`iverilog`) / Verilator + GTKWave / Surfer** | Team 跑常规功能仿真；**你独跑 UPF 掉电腐蚀仿真** | 三家商业仿真器授权齐全；**开源仿真器不支持 IEEE 1801 UPF 掉电仿真** |
| **4. CDC / RDC 签核** | **Cadence JasperGold CDC/RDC** (`jasper_2026.06p002`, `check_cdc` 含 `-reset` RDC) | 无商业级开源替代 | **仅商业 EDA（你来跑）** | 已实测 `check_cdc -init` 签出 `jasper_fao` 成功；*SpyGlass / VC Static / Questa CDC 均缺二进制不可用* |
| **5. 低功耗 UPF 2.1 签核** | **Cadence Conformal Low Power** (`CONFRML261/bin/lec -lp`)；备选 **Synopsys Formality-LP** | 无开源替代（Yosys/OpenLane 不支持多域 UPF） | **仅商业 EDA（你来跑）** | 已实测 `Conformal_Low_Power 26.1` 授权签出通过（300 授权） |
| **6. FPGA 原型验证** | **Xilinx Vivado** / **Intel Quartus**（服务器与个人电脑免费版均可用） | **Yosys + nextpnr**（若用 iCE40/ECP5 板） | **Team 可直接跑** | 个人电脑可装免费版 Vivado Standard / Quartus Lite |
| **7. 逻辑综合（MVT + UPF + DFT）** | **Cadence Genus** (`DDI261`: `Genus_Synthesis` + `Genus_Low_Power_Opt`)；备选 **Synopsys DC**（需 `lc_shell` 转 `.db`） | **Yosys**（仅单域粗估面积/门数） | Team 可摸底单模块；**最终全芯片仅你用商业 EDA 跑** | Genus 原生直读 `sky130_fd_sc_hd/hdll` `.lib`；Yosys 不支持多域 UPF / MVT 混排 / 商业 Scan 插链 |
| **8. DFT 扫描链 & ATPG** | **Cadence Genus DFT + Modus** (`MODUS261`, `Modus_DFT_Opt` + `modus_atpg`)；备选 **Siemens Tessent 2021.2** | 无开源替代 | **仅商业 EDA（你来跑）** | Modus 实测 300 授权 & 二进制就绪；*Synopsys TestMAX (`txs`) 未安装* |
| **9. 物理实现 P&R（`3×2` 纯数字 Custom GDS）** | **Cadence Innovus** (`DDI261`, `Innovus_Impl_System` + `Low_Power_Syn_Opt`) | 无（CI 经 `custom_gds@ttsky27a` 完全跳过 OpenROAD/LibreLane） | **最终 `3×2` Custom GDS 仅你用 Innovus 跑** | 基于纯数字模板 `tt_block_3x2_pg.def`（43 信号脚 + `VPWR`/`VGND`），严禁 `met5`；需扩槽时直接换 `tt_block_4x2_pg.def` |
| **10. 寄生参数提取（RC / SPEF）** | **Cadence Quantus** (`QUANTUS261`) | **OpenRCX / Magic `ext2spef`** | **签核级 RC 仅你用 Quantus 跑** | `dk_cadence/sky130_pdk_latest/quantus/extraction/typical/qrcTechFile` 实测可读；*StarRC 缺 `.nxtgrd` 不可用* |
| **11. 多角静态时序（MCMM STA）** | **Cadence Tempus** (`SSV261`)；备选 **Synopsys PrimeTime**（需 `lc_shell` 将多压 `.lib` 编译为 `.db`） | **OpenSTA**（Team 单角预检） | **多压 DVFS 签核由你用商业 EDA 跑** | `hd` 与 `hdll` 均实测含 `1.28V/1.44V/1.60V/1.76V/1.80V` 完整多压 `.lib` |
| **12. 功耗分析与 IR-Drop** | **Cadence Voltus** (`SSV261`) + **Synopsys PrimePower / PT-PX** | OpenSTA 粗略功耗（无 IR-Drop） | **仅商业 EDA（你来跑）** | SKY130 无现成 `.cl` PGV，Voltus 跑 IR-Drop 前需用 `libgen` 基于 `.lef+.spice+Quantus` 现建 PGV；PrimePower 可直读 `.db`+VCD+SPEF |
| **13. 物理验证（DRC / LVS / Antenna）** | **Cadence Pegasus** (`PEGASUS261`: `Pegasus_DRC` + `Pegasus_LVS`) | **Magic DRC + KLayout (`sky130A_mr.drc`) + Netgen LVS + TT CI `precheck@ttsky27a`** | **双轨必过：你跑 Pegasus + 开源 Magic/KLayout/Netgen** | `dk_cadence` 实测自带 NCSU 维护的 SKY130 Pegasus DRC/LVS `.pvl`；*Calibre 缺 SKY130 DRC 规则不可用*；**最终提交必须 100% 通过 TT 开源 Precheck** |
| **14. 门级后仿（SDF GLS）与 LEC** | **Xcelium / VCS / Questa**（SDF + UPF GLS）+ **Cadence Conformal LEC** / **Synopsys Formality** | **cocotb + Icarus Verilog**（仅基础功能门级仿真，无 LEC） | Team 可跑无 UPF 门仿；**LEC 与 UPF+SDF 后仿由你跑** | Conformal LEC（300 授权）与 Formality（60 授权）均就绪 |
| **15. （可选）自建 Power Switch 宏表征** | **Cadence Virtuoso (`IC261`) + Spectre + Liberate (`LIBERATE261`)** | Magic / Xschem + Ngspice（无自动 `.lib` 表征） | **仅商业 EDA（你来跑）** | 仅方案 A 做真物理断电宏时需要；`sky130_pdk_latest` 自带 Virtuoso/Spectre 模型 |

### 9.2 实测避坑：哪些商业 EDA 在当前 SKY130 环境下**不可用或受限**？

1. ❌ **Synopsys SpyGlass / VC SpyGlass（无安装）**：`/mnt/apps/public/COE/synopsys_apps/spyglass` 为空目录，服务器亦无 `vc_static` 二进制（尽管 License Server 有 `VC-CDC-BASE`/`VC-RDC-BASE` 授权）；Siemens `Questa CDC (qverify)` 同样有授权但未装二进制。→ **CDC/RDC 签核统一采用已实测签出成功的 Cadence JasperGold (`check_cdc`)**。
2. ❌ **Synopsys TestMAX (`txs`)（无安装）**：目录为空。→ **DFT/ATPG 统一采用 Cadence Genus DFT + Modus (`MODUS261`)**（备选 `Tessent 2021.2`）。
3. ❌ **Siemens Calibre DRC 与 Synopsys StarRC（缺 SKY130 商业 NDA PDK 权限）**：当前账号访问 `/mnt/designkits/skywater/pdk/V2.1.308` 返回 **`Permission denied`**，公开库与 `dk_cadence` 均缺失 `calibre-drc.rul` 和 StarRC `.nxtgrd`。→ **物理验证用 Cadence Pegasus + TT 开源 Magic/KLayout/Netgen；寄生提取用 Cadence Quantus**。
4. ⚠️ **Synopsys `.db` 转换与 Voltus PGV 注意**：
   - SKY130 开源标准单元库（`sky130_fd_sc_hd` / `hdll`）只提供 `.lib`，用 Synopsys DC / PrimeTime / PrimePower 前需先调用已授权的 **`lc_shell`（Library Compiler）** 生成 `.db`；**Cadence 全家桶直接读 `.lib`**，衔接最顺畅。
   - NCSU 服务器 Conda 环境 `ncsu-sky130` 实测已装 `iverilog / magic / klayout / netgen / ngspice / pytest`，但未装 `verilator / yosys / openroad / librelane`（Team 可在本机装开源工具或直接借助 GitHub Actions 跑 `test.yaml` 与 `custom_gds` + `precheck@ttsky27a`）。
