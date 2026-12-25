# `spu_sharpen_fx` Design Specification

> **Status:** Spec Ready (implementation stub in `sharpen_fx.py`)  
> **Hardware block:** `SPU` Stage 4 (`PD_ISP`), 0 multipliers, 0 line buffers, `II = 1`  
> **Registers:** `ISP_EN[4]=en_sharp` (`0x06`), `ISP_EN[7:6]=fx_mode` (`0x06`), `GAMMA_SHARP[3:2]=sharp_k` (`0x0D`), `GAMMA_SHARP[5:4]=sharp_coring` (`0x0D`) — all shadow registers latched on `SOF`.

### File List

| File | Description |
| :---- | :---- |
| `spu_sharpen_fx.v` | Planned synthesizable RTL for SPU Stage 4 (`PD_ISP`): 1×3 horizontal sharpening with coring + 3 FX modes |
| `submodules/spu_sharpen_fx/__init__.py` | Package exports (`STATUS = "planned"`, `FX_*`, `process_stream`) |
| `submodules/spu_sharpen_fx/sharpen_fx.py` | Golden-model API stub matching the AXI4-Stream `Beat` contract |
| `submodules/spu_sharpen_fx/spec.md` | This specification |
| `submodules/spu_sharpen_fx/tests/__init__.py` | Test package initializer |

### 1. Functional Description

This final image-processing stage enhances horizontal edge crispness or converts the video stream into one of three stylized diagnostic visual modes, operating on a 3-pixel horizontal sliding window with no line buffers and no multipliers.

- **Function 1 — Coring-Gated Horizontal Sharpening (`fx_mode = 00`):** Measures how strongly the center pixel differs from the average of its left and right neighbors. Small differences below a configurable coring threshold are ignored so flat noisy areas are not amplified; larger edges are boosted by a shift-selectable gain (`0`, `1/4`, `1/2`, or `1×`) and clamped to valid channel bounds.
- **Function 2 — Visual Effect Modes (`fx_mode = 01/10/11`):** Supports absolute horizontal edge-outline extraction (`|p2 - p0|`), hardware luminance grayscale conversion, and night-vision phosphor green output.
- **Function 3 — Edge Protection & Split-Screen Merge:** First and last pixels of every row bypass the horizontal filter to avoid cross-row artifacts. Pixels carrying `IS_LEFT_RAW` pass through untouched to produce zero-misalignment split-screen comparison frames.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `DATA_W` | `16` | RGB565 pixel data width |
| `USER_W` | `2` | AXI4-Stream sideband width (`{is_left_raw, sof}`) |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | System / `clk_opp` clock |
| `rst_n` | input | 1 | Active-low reset |
| `cfg_en_sharp` | input | 1 | Shadow `ISP_EN[4]` (`0x06`): `1` enables Stage 4 |
| `cfg_fx_mode` | input | 2 | Shadow `ISP_EN[7:6]` (`0x06`): `00`=Sharpen, `01`=Edge, `10`=Grayscale, `11`=NV Green |
| `cfg_sharp_k` | input | 2 | Shadow `GAMMA_SHARP[3:2]` (`0x0D`): `00`=0, `01`=1/4, `10`=1/2, `11`=1× |
| `cfg_sharp_coring` | input | 2 | Shadow `GAMMA_SHARP[5:4]` (`0x0D`): `00`=0, `01`=1, `10`=2, `11`=4 |
| `s_axis_tdata` | input | 16 | Incoming RGB565 pixel from `spu_gamma_tone` |
| `s_axis_tvalid` | input | 1 | Upstream beat valid |
| `s_axis_tready` | output | 1 | Backpressure to upstream |
| `s_axis_tuser` | input | 2 | `[0]` = `SOF`, `[1]` = `IS_LEFT_RAW` |
| `s_axis_tlast` | input | 1 | `EOL` |
| `m_axis_tdata` | output | 16 | Final processed RGB565 pixel feeding `OPU` (`opu_stream_pack`) |
| `m_axis_tvalid` | output | 1 | Downstream beat valid |
| `m_axis_tready` | input | 1 | Downstream ready |
| `m_axis_tuser` | output | 2 | Aligned passthrough of `s_axis_tuser` |
| `m_axis_tlast` | output | 1 | Aligned passthrough of `s_axis_tlast` |

### 3. Input Data Layout

- **Input data:** Tone-mapped RGB565 pixel per beat from Stage 3 (`spu_gamma_tone`).
- **Storage format:** `tdata[15:11]=R[4:0]`, `tdata[10:5]=G[5:0]`, `tdata[4:0]=B[4:0]`; `tuser[0]=SOF`, `tuser[1]=IS_LEFT_RAW`, `tlast=EOL`.
- **Transfer protocol:** AXI4-Stream Video (`tvalid && tready`).

### 4. Output Data Layout

- **Output data:** Final RGB565 pixel stream feeding `OPU` (`opu_stream_pack`) with identical geometry and sideband alignment.

### 5. Computation Process

#### Complete Module Block Diagram

```mermaid
flowchart LR
    IN["s_axis (RGB565)\np2 + tuser/tlast"] --> CFG["SOF Shadow Latch\nen_sharp, fx_mode,\nsharp_k, sharp_coring"]
    IN --> SR["1x3 Shift Register\np0 <- p1 <- p2\n(track col==0, eol)"]
    SR --> HP["fx=00: Sharpen\nhp = 2*p1 - p0 - p2\ncoring & shift k\nclamp(p1 + k*hp)"]
    SR --> ED["fx=01: Edge\n|p2 - p0|"]
    SR --> GR["fx=10: Grayscale\nY6=(2R+2G+2B)>>2"]
    SR --> NV["fx=11: NV Green\n{0, G, 0}"]
    CFG --> MUX["Mode / Edge / LEFT_RAW Mux"]
    HP --> MUX
    ED --> MUX
    GR --> MUX
    NV --> MUX
    MUX --> OUT["m_axis (RGB565)\naligned tuser/tlast"]
```

- **Stage 1 (1×3 Window + Mode Datapath):**
  - **Edge / bypass rule:** If `active_en_sharp == 0` or `is_left_raw(p1) == 1`, emit `p1` unchanged. For horizontal 1×3 modes (`fx_mode ∈ {00, 01}`), if `col(p1) == 0` or `eol(p1) == 1`, emit `p1` unchanged (or `0` for edge outline — to be frozen during implementation; default `p1` passthrough per `full_info.md` §1.2).
  - **Coring LUT:** `coring_val = {0: 0, 1: 1, 2: 2, 3: 4}[sharp_coring]` (for G channel scale by 1× or 2× consistently with RTL — freeze exact G coring in vector test; baseline applies `coring_val` directly to each channel difference).
  - **`fx_mode = 00` (Normal Sharpening, per channel in signed arithmetic):**
    - `hp = 2*p1 - p0 - p2`
    - If `abs(hp) < coring_val`: `hp_c = 0`, else `hp_c = hp`
    - Shift scaling `delta`: `sharp_k == 0`: `0`; `1`: `hp_c >> 2`; `2`: `hp_c >> 1`; `3`: `hp_c` (arithmetic right shift toward `-inf` as in Verilog `>>>`)
    - `out = clamp(p1 + delta, 0, max_ch)` (`max_ch = 31` for R/B, `63` for G)
  - **`fx_mode = 01` (Edge Outline, per channel):**
    - `out = min(max_ch, abs(p2 - p0))`
  - **`fx_mode = 10` (Hardware Grayscale):**
    - `Y6 = ((R << 1) + (G << 1) + (B << 1)) >> 2` (exact `full_info.md`: `Y6 = ({R, 0} + 2*G + {B, 0}) >> 2`, clamped to `63`)
    - `out_r = Y6 >> 1`, `out_g = Y6`, `out_b = Y6 >> 1`
  - **`fx_mode = 11` (Night-Vision Phosphor Green):**
    - `out_r = 0`, `out_g = G(p1)`, `out_b = 0`

#### Rough Area Estimate (SKY130)

- **Flip-flops:** ~62–72 FF (`2 × 16` window regs + `2 × 3` sideband + output reg + `7` shadow config + `1` `col_is_zero`).
- **Combinational:** 3 signed 1×3 high-pass add/sub networks, coring comparator, arithmetic shift mux, 4:1 FX mux. Zero multipliers, zero SRAMs.

#### Planned DV Vectors & Tests

- Directed step-edge test confirming `sharp_k ∈ {0,1,2,3}` overshoot/undershoot and clamping at `0` and `31/63`.
- Small-ripple noise test confirming coring suppresses `|hp| < coring_val`.
- Separate directed frames for `fx_mode = 01`, `10`, `11`, plus `col==0`/`eol==1` protection and `LEFT_RAW` passthrough.
