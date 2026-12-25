# `spu_wb_gain` Design Specification

> **Status:** Spec Ready (implementation stub in `wb_gain.py`)  
> **Hardware block:** `SPU` Stage 2 (`PD_ISP`), 0 multipliers, 0 line buffers, `II = 1`  
> **Registers:** `ISP_EN[2]=en_wb` (`0x06`), `SYS_CTRL[5]=auto_ae_en` (`0x00`), `GAIN_R[3:0]` (`0x0A`), `GAIN_G[3:0]` (`0x0B`), `GAIN_B[3:0]` (`0x0C`) — gains are shadow registers latched on `SOF`. Reset default `4'd4 = 1.00×`.

### File List

| File | Description |
| :---- | :---- |
| `spu_wb_gain.v` | Planned synthesizable RTL for SPU Stage 2 (`PD_ISP`): Q2.2 shift-and-add RGB white-balance and exposure gain |
| `submodules/spu_wb_gain/__init__.py` | Package exports (`STATUS = "planned"`, `apply_q22_gain`, `process_pixel`, `process_stream`) |
| `submodules/spu_wb_gain/wb_gain.py` | Golden-model API stub matching the AXI4-Stream `Beat` contract |
| `submodules/spu_wb_gain/spec.md` | This specification |
| `submodules/spu_wb_gain/tests/__init__.py` | Test package initializer |

### 1. Functional Description

This module multiplies the red, green, and blue intensity of every pixel by independent gain factors to correct color temperature (white balance) and brighten or darken the overall image (digital exposure), using only bit shifts and additions.

- **Function 1 — Independent Q2.2 RGB Gain:** Each channel accepts a 4-bit unsigned gain setting representing steps of `0.25×` from `0.00×` (`0`) to `3.75×` (`15`), with `4` equal to unity (`1.00×`). Outputs clamp cleanly at the channel maximum (`31` for red/blue, `63` for green).
- **Function 2 — Optional Auto-Exposure Offset:** When automatic exposure is enabled, a signed frame-level bias from `spu_3a_stats` is added equally to all three gain settings and clamped to `[1..15]` before scaling each pixel.
- **Function 3 — Tear-Free Latching & Split-Screen Bypass:** Gains are updated on the start-of-frame beat so color balance never shifts mid-frame. Disabled mode or split-screen raw pixels pass through unchanged.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `DATA_W` | `16` | RGB565 pixel data width |
| `USER_W` | `2` | AXI4-Stream sideband width (`{is_left_raw, sof}`) |
| `GAIN_W` | `4` | Q2.2 unsigned gain width (`0.00×`–`3.75×`) |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | System / `clk_opp` clock |
| `rst_n` | input | 1 | Active-low reset |
| `cfg_en_wb` | input | 1 | Shadow `ISP_EN[2]` (`0x06`): `1` enables gain |
| `cfg_auto_ae_en` | input | 1 | `SYS_CTRL[5]` (`0x00`): `1` adds `ae_delta` to all 3 gains |
| `cfg_gain_r` | input | 4 | Shadow `GAIN_R[3:0]` (`0x0A`), default `4'd4` (`1.00×`) |
| `cfg_gain_g` | input | 4 | Shadow `GAIN_G[3:0]` (`0x0B`), default `4'd4` (`1.00×`) |
| `cfg_gain_b` | input | 4 | Shadow `GAIN_B[3:0]` (`0x0C`), default `4'd4` (`1.00×`) |
| `ae_delta` | input | 4 (signed) | Signed bias (`-8..+7`) from `spu_3a_stats` (mirrored in `AE_GAIN_CUR_RO` `0x17`) |
| `s_axis_tdata` | input | 16 | Incoming RGB565 pixel |
| `s_axis_tvalid` | input | 1 | Upstream beat valid |
| `s_axis_tready` | output | 1 | Backpressure (`m_axis_tready \| ~m_axis_tvalid`) |
| `s_axis_tuser` | input | 2 | `[0]` = `SOF`, `[1]` = `IS_LEFT_RAW` |
| `s_axis_tlast` | input | 1 | `EOL` |
| `m_axis_tdata` | output | 16 | Gain-adjusted RGB565 pixel (feeds `spu_3a_stats` tap and `spu_gamma_tone`) |
| `m_axis_tvalid` | output | 1 | Downstream beat valid |
| `m_axis_tready` | input | 1 | Downstream ready |
| `m_axis_tuser` | output | 2 | Registered passthrough of `s_axis_tuser` |
| `m_axis_tlast` | output | 1 | Registered passthrough of `s_axis_tlast` |

### 3. Input Data Layout

- **Input data:** Linear-domain RGB565 pixel per beat (after `spu_blc_dpc`, before `spu_3a_stats` and `spu_gamma_tone`).
- **Storage format:** `tdata[15:11]=R[4:0]`, `tdata[10:5]=G[5:0]`, `tdata[4:0]=B[4:0]`; `tuser[0]=SOF`, `tuser[1]=IS_LEFT_RAW`, `tlast=EOL`.
- **Transfer protocol:** AXI4-Stream Video (`tvalid && tready`).

### 4. Output Data Layout

- **Output data:** Saturated RGB565 pixel per beat with identical framing and sidebands.
- **Note:** Output feeds both the `spu_3a_stats` linear-domain sideband tap and Stage 3 (`spu_gamma_tone`).

### 5. Computation Process

#### Complete Module Block Diagram

```mermaid
flowchart LR
    IN["s_axis (RGB565)"] --> UN["Unpack R5, G6, B5"]
    CFG["SOF Shadow Latch\nen_wb, gain_r/g/b"] --> AE["Auto-AE Clamp\nif auto_ae_en:\nclamp(g+ae_delta, 1, 15)"]
    AED["ae_delta (signed 4b)"] --> AE
    AE --> GR["Q2.2 Shift-Add + Sat[31] (R)"]
    AE --> GG["Q2.2 Shift-Add + Sat[63] (G)"]
    AE --> GB["Q2.2 Shift-Add + Sat[31] (B)"]
    UN --> GR
    UN --> GG
    UN --> GB
    GR --> PK["Pack RGB565"]
    GG --> PK
    GB --> PK
    PK --> BP["Bypass Mux\n(~en_wb | IS_LEFT_RAW)"]
    IN --> BP
    BP --> REG["Stage S0 Reg (~20 FF)"] --> OUT["m_axis (RGB565)"]
```

- **Stage 1 (Pipeline S0 — Single-Cycle Combinational + Output Register):**
  - **Input data:** `R ∈ [0..31]`, `G ∈ [0..63]`, `B ∈ [0..31]`, latched `en_wb`, `gain_r/g/b ∈ [0..15]`, optional signed `ae_delta ∈ [-8..+7]`.
  - **Computation:**
    1. **Effective gain (per channel `c ∈ {r, g, b}`):**
       - If `auto_ae_en == 1`: `eff_g = clamp(gain_c + ae_delta, 1, 15)`
       - Else: `eff_g = gain_c` (`0..15`)
    2. **Q2.2 Shift-Add scaling (every shift floored separately, exact 8-bit unsigned intermediate):**
       ```text
       raw_out = (eff_g[3] ? (x << 1) : 0)
               + (eff_g[2] ?  x       : 0)
               + (eff_g[1] ? (x >> 1) : 0)
               + (eff_g[0] ? (x >> 2) : 0)
       ```
    3. **Channel saturation:**
       - `R' = min(31, raw_r)`
       - `G' = min(63, raw_g)`
       - `B' = min(31, raw_b)`
    4. **Bypass:** If `~active_en_wb || s_axis_tuser[1]`, emit `s_axis_tdata` unchanged.
  - **Output data:** Registered `m_axis_tdata`, `m_axis_tuser`, `m_axis_tlast`, `m_axis_tvalid` (`latency = 1`, `II = 1`).
  - **Physical note:** Per `full_info.md` §1.2, this stage can optionally be merged combinational-to-register with Stage 3 (`spu_gamma_tone`) during P&R to save ~20 FF while preserving independent enable bits.

#### Rough Area Estimate (SKY130)

- **Flip-flops:** ~20 FF (`16` data + `2` `tuser` + `1` `tlast` + `1` `tvalid`), plus `13` shadow FF if latched locally.
- **Combinational:** Three 4-term shift-and-add trees (0 multipliers, 0 ROMs) + saturation comparators.

#### Planned DV Vectors & Tests

- Exhaustive check for `gain = 0..15` across all `R ∈ [0..31]` and `G ∈ [0..63]` verifying exact floored shift-add equation and saturation.
- `gain = 4` (`1.00×`) identity over all 65,536 RGB565 codes.
- `auto_ae_en = 1` with `ae_delta ∈ {-8, -1, 0, +1, +7}` verifying `[1..15]` clamping.
- `en_wb = 0` bypass and `TUSER_LEFT_RAW` passthrough.
