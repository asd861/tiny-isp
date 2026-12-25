# `otu_dvp_rx` Design Specification

> **Status:** Spec Draft (implementation stub in `dvp_rx.py`)  
> **Hardware block:** `OTU` front-end (`PD_CAM_RX`, powered off in `VIDEO_DIRECT_STREAM` and `SLEEP`)  
> **Registers:** `SYS_CTRL[0]=ov_mode`, `SYS_CTRL[1]=fmt_gray8` (`0x00`), `CAM_IF_CFG[4:0]` (`0x02`: `pclk_en`, `pclk_pol`, `href_pol`, `vsync_pol`, `nibble_lsb_first`).

### File List

| File | Description |
| :---- | :---- |
| `otu_dvp_rx.v` | Planned RTL for 2-FF `cam_pclk` oversampling DVP receiver and AXI4-Stream packer |
| `submodules/otu_dvp_rx/__init__.py` | Package exports (`STATUS = "planned"`, `dvp_to_beats`) |
| `submodules/otu_dvp_rx/dvp_rx.py` | Golden-model API stub |
| `submodules/otu_dvp_rx/spec.md` | This specification |
| `submodules/otu_dvp_rx/tests/__init__.py` | Test package initializer |

### 1. Functional Description

This module receives a 4-bit parallel camera video interface (`HM01B0` native 4-bit Gray8 or externally muxed `OV7670` RGB565), safely detects camera pixel clock edges inside the chip's single clock domain without creating a separate clock tree, and emits a standard 16-bit AXI4-Stream Video feed for `otu_motion_guard` and `SPU`.

- **Function 1 — Glitch-Free Edge Oversampling:** Uses 2-FF synchronization and edge detection on `cam_pclk` (requiring `f_pclk <= f_clk_otu / 5`).
- **Function 2 — Configurable Polarities & Packing:** Supports selectable `pclk`/`href`/`vsync` polarities and MSB/LSB nibble order, assembling RGB565 (4 nibbles/pixel) or Gray8 (2 nibbles/pixel).
- **Function 3 — AXI4-Stream Framing:** Generates clean `SOF` (`tuser[0]`) and `EOL` (`tlast`) markers for internal downstream blocks.

### 2. Parameters and Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk`, `rst_n` | input | 1 | `clk_opp` (gated for `PD_CAM_RX`) and reset |
| `pix_in[3:0]`, `cam_href`, `cam_vsync`, `cam_pclk` | input | 7 | 4-bit DVP camera signals routed from `CRU` |
| `cfg_cam_if[4:0]` | input | 5 | `CAM_IF_CFG` polarities, `pclk_en`, `nibble_lsb_first` |
| `cfg_fmt_gray8` | input | 1 | `0`=RGB565, `1`=Gray8 |
| `m_axis_tdata/tvalid/tready/tuser/tlast` | master | 16+2+1 | Internal RGB565 AXI4-Stream feeding `otu_motion_guard` and `SPU` |

### 3. Input Data Layout

- 4-bit synchronous DVP nibbles sampled on the configured edge of `cam_pclk` (or every `clk_opp` when `pclk_en=0`). Compatible with `general/nibble.py` provisional format.

### 4. Output Data Layout

- Internal 16-bit RGB565 AXI4-Stream Video (`tdata[15:0]`, `tuser[0]=SOF`, `tuser[1]=0`, `tlast=EOL`).

### 5. Computation Process

```mermaid
flowchart LR
    DVP["4-bit DVP Pins\npix_in, href, vsync, pclk"] --> SYNC["2-FF Oversample\n& Edge Detect\n(f_pclk <= f_clk/5)"]
    SYNC --> ASM["Nibble Assembler\n(RGB565 4x / Gray8 2x)"]
    ASM --> OUT["m_axis (RGB565)\n-> otu_motion_guard / SPU"]
```
