![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg)

# `tiny-isp` — Always-On Multi-Power-Domain Mini-ISP Vision Co-Processor

> **工艺与流片平台**：SkyWater SKY130 (`sky130A`) · Tiny Tapeout `TTSKY27a`（**纯数字 `3×2` Tiles**，`508.76 × 225.76 µm = 114,858 µm²`，[tt_block_3x2_pg.def](pnr/templates/tt_block_3x2_pg.def)，可无缝扩展至 `4×2` / `6×2` / `8×2`）  
> **物理实现与交付链路**：官方纯数字模板 `TinyTapeout/ttsky-verilog-template` + **商业 EDA（Cadence Genus / Innovus / Modus / Conformal LP / Voltus / JasperGold）** 后端硬核化 + **`TinyTapeout/tt-gds-action/custom_gds@ttsky27a`**（跳过 OpenROAD/LibreLane，直出 `gds/` + `lef/` + `gl/` 过官方 `precheck@ttsky27a`）  
> **核心定位**：纯视频流输入/输出超低功耗 Mini-ISP 硬件协处理器（OV 摄像头模式 + 直接视频流模式，0 硬件乘法器，0 行缓存 SRAM，3 电源域低功耗设计；修订后实估 ~785–895 FF、~40,000–48,000 µm² 标准单元面积，`3×2` 利用率 ~42%–50%，充裕支撑方案 A 真物理电源门控）

---

## 快速导航（推荐先看汇总页）

- 👉 **[项目架构与规格汇总 (`docs/summary.md`)](docs/summary.md)** — **团队主入口**：功能模式、ISP 流水线、5 大模块分解、PDK 选型结论（SKY130 vs GF180MCU）、专题入口、可交互时间轴与商业/开源 EDA 工具链对照
- 📘 **[项目全局完整说明书 (`src/full_info.md`)](src/full_info.md)** — Single Source of Truth（含精确算法公式、修订后 `3×2` 硅面积精算、24-GPIO 引脚表、SKY130 vs GF180MCU PDK 体检结论与 NCSU 服务器环境）
- 🗂️ **专题规格文档**：
  - [配置协议与寄存器映射表 (`docs/register_map.md`)](docs/register_map.md)
  - [低功耗设计：Power Domain / DVFS / 工作模式 (`docs/low_power.md`)](docs/low_power.md)
  - [CDC / RDC 风险点 (`docs/cdc_rdc.md`)](docs/cdc_rdc.md)（待补充）
  - [DFT 可测性设计 (`docs/dft.md`)](docs/dft.md)（待补充）
  - [可交互拖动项目时间轴 (`docs/timeline.html`)](docs/timeline.html)（克隆到本地或通过 GitHub Pages 用浏览器打开即可拖拽编辑）
- 📄 **[Tiny Tapeout 官方 Datasheet (`docs/info.md`)](docs/info.md)** — 供 GitHub Actions `docs.yaml` 自动构建提交页使用

---

## Tiny Tapeout 模板与 CI 说明

本项目基于官方纯数字模板 **`TinyTapeout/ttsky-verilog-template`** 搭建（顶层模块 `tt_um_asd861_tiny_isp`，无任何模拟引脚与 `ua[*]` / `VAPWR` 端口），在 `.github/workflows/gds.yaml` 中接入 **`TinyTapeout/tt-gds-action/custom_gds@ttsky27a`**，自动打包商业 EDA（Cadence Innovus）产出的 `gds/tt_um_asd861_tiny_isp.gds`、`lef/tt_um_asd861_tiny_isp.lef`、`gl/tt_um_asd861_tiny_isp.v`，并执行 **`precheck@ttsky27a`** 与 **`viewer@ttsky27a`**（同时保留 `docs.yaml` 与 `test.yaml` 自动检查）。

- 为什么保留 **SKY130 (`sky130A`)** 而未切换 GF180MCU (`gf180mcuD`)：实测 `gf180mcuD` 开源标准单元库缺失 MVT/HVT 多阈值库、零 Isolation/Level-Shifter/Keep-Alive 低功耗单元、缺乏细粒度多压 DVFS `.lib` 工艺角，且尚无官方 `ttgf27a` 标签（详见 [src/full_info.md §6.3](src/full_info.md#63-pdk-选型体检结论为何保留-sky130-而非-gf180mcu)）。
- Tiny Tapeout 官网与文档：https://tinytapeout.com
