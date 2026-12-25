# `spu_in_unpack` Design Specification

> **Status:** Spec Draft (implementation stub in `in_unpack.py`)  
> **Hardware block:** `SPU` Stage 0 (`PD_ISP`), `II = 1`  
> **Registers:** `SYS_CTRL[0]=ov_mode` (`0x00`), `SYS_CTRL[1]=fmt_gray8` (`0x00`), `CAM_IF_CFG[4]=nibble_lsb_first` (`0x02`), `FRAME_W_DIV4` (`0x04`), `FRAME_H_DIV4` (`0x05`), `ISP_EN[5]=split_demo_en` (`0x06`), `SPLIT_X` (`0x07`).

### File List

| File | Description |
| :---- | :---- |
| `spu_in_unpack.v` | Planned RTL for SPU Stage 0 (`PD_ISP`): input mux, nibble unpacker, coordinate counters, split marker |
| `submodules/spu_in_unpack/__init__.py` | Package exports (`STATUS = "planned"`, `process_stream`) |
| `submodules/spu_in_unpack/in_unpack.py` | Golden-model API stub |
| `submodules/spu_in_unpack/spec.md` | This specification |
| `submodules/spu_in_unpack/tests/__init__.py` | Test package initializer |

### 1. Functional Description

This entry stage feeds the rest of the image processing pipeline with a single uniform 16-bit color pixel stream regardless of whether video came from the camera front-end or directly from an external host. It also tracks each pixel's column and row position and marks the untouched left half of a split-screen comparison view.

- **Function 1 — Source Arbitration:** Selects between the 16-bit stream from `otu_dvp_rx` (`ov_mode = 1`) and the 4-bit direct video stream routed through `CRU` (`ov_mode = 0`).
- **Function 2 — Nibble Unpacking:** Assembles 4 clocks per pixel for RGB565 or 2 clocks per pixel for Gray8 (mapping `Y` to `{Y[7:3], Y[7:2], Y[7:3]}`), honoring `nibble_lsb_first`.
- **Function 3 — Split-Screen Tagging:** Tracks `col_cnt` and `row_cnt`, asserting `TUSER[1]` (`is_left_raw`) when `split_demo_en == 1 && col_cnt < SPLIT_X * 2`, guaranteeing 0-pixel misalignment across downstream stages.

### 2. Parameters and Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk`, `rst_n` | input | 1 | `clk_opp` clock and active-low reset |
| `cfg_ov_mode`, `cfg_fmt_gray8` | input | 1 | Mode select (`SYS_CTRL[1:0]`) |
| `cfg_nibble_lsb_first` | input | 1 | Nibble order (`CAM_IF_CFG[4]`) |
| `cfg_frame_w_div4`, `cfg_frame_h_div4` | input | 8 | Frame geometry ÷ 4 (`0x04`, `0x05`) |
| `cfg_split_demo_en`, `cfg_split_x` | input | 1 / 8 | Split-screen enable and half-column threshold (`0x06[5]`, `0x07`) |
| `otu_axis_*` | input | 16+2+1 | 16-bit AXI4-Stream Video from `OTU` |
| `direct_pix_in[3:0]`, `href`, `vsync` | input | 6 | 4-bit direct video stream from `CRU` |
| `m_axis_tdata/tvalid/tready/tuser/tlast` | master | 16+2+1 | Unified RGB565 AXI4-Stream Video feeding `spu_blc_dpc` |

### 3. Input Data Layout

- Direct RGB565 (`fmt_gray8=0`, `nibble_lsb_first=0`): beat 0=`{R[4:1]}`, beat 1=`{R[0], G[5:3]}`, beat 2=`{G[2:0], B[4]}`, beat 3=`{B[3:0]}` (matches provisional `general/nibble.py`).
- Direct Gray8 (`fmt_gray8=1`, `nibble_lsb_first=0`): beat 0=`Y[7:4]`, beat 1=`Y[3:0]`.
- `OTU` input: pre-packed 16-bit RGB565 AXI4-Stream Video.

### 4. Output Data Layout

- Standard `tiny-isp` AXI4-Stream Video (`tdata[15:0]=RGB565`, `tuser[0]=SOF`, `tuser[1]=IS_LEFT_RAW`, `tlast=EOL`).

### 5. Computation Process

```mermaid
flowchart LR
    OTU["OTU 16-bit AXIS"] --> MUX["ov_mode Mux"]
    DIR["CRU 4-bit Nibbles\n(RGB565 4-clk / Gray8 2-clk)"] --> UNP["Nibble Unpacker\n(nibble_lsb_first)"]
    UNP --> MUX
    MUX --> CNT["col_cnt / row_cnt\nSOF, EOL, is_left_raw\n(col < SPLIT_X * 2)"]
    CNT --> OUT["m_axis (RGB565)\n-> spu_blc_dpc"]
```

- Align with `general/nibble.py` when finalizing RTL pin timing and `href`/`vsync` edge rules.
- Coordinate counters reset on `SOF` and wrap cleanly at `FRAME_W_DIV4 * 4` and `FRAME_H_DIV4 * 4`.
