# spu_gamma_tone Design Specification

### File List

| File | Description |
| :---- | :---- |
| `spu_gamma_tone.v` | Planned synthesizable RTL implementation of SPU Stage 3 (submodule of `SPU` in `PD_ISP`): 1-stage pipelined piecewise-linear gamma and night-vision tone curve with SOF-latched shadow controls and split-screen bypass |
| `submodules/spu_gamma_tone/__init__.py` | Python package exports for the `spu_gamma_tone` golden model |
| `submodules/spu_gamma_tone/gamma_tone.py` | Bit-exact transaction-level Python golden model (`tone_curve6`, `build_lut6`, `process_pixel`, `build_lut16`, `process_stream`; imports `Beat`, `TUSER_LEFT_RAW` from `general.axis`) |
| `submodules/spu_gamma_tone/__main__.py` | CLI entry point for running `.axis` traces, printing the 4x64 LUT, and regenerating directed DV vectors |
| `submodules/spu_gamma_tone/vectors/` | Committed directed DV stimulus/expected vectors (`.axis`, `.memh`, and `lut6.txt`) |
| `submodules/spu_gamma_tone/tests/__init__.py` | Test package marker |
| `submodules/spu_gamma_tone/tests/test_gamma_tone.py` | `unittest` verification suite covering curves, endpoints, monotonicity, bypass, performance, CLI, and vector reproducibility |

### 1. Functional Description

This module adjusts the brightness and contrast of every color pixel passing through the image processing pipeline, one pixel per clock cycle, without using any multipliers, lookup ROMs, or frame buffers.

- **Function 1 — Selectable Tone Curve:** Each incoming color pixel is separated into red, green, and blue intensity values. The user selects one of four brightness curves: straight pass-through (Linear), natural perceptual brightening (sRGB), strong dark-scene boost (Night Vision), or shadow-crushing / midtone-boosting contrast enhancement (High-Contrast S).
- **Function 2 — Whole-Frame Tear-Free Updates:** Changes to the enable flag or curve selection are sampled and latched only on the first pixel of a new frame so that the top and bottom halves of a frame never display different curves.
- **Function 3 — Bypass and Split-Screen Support:** When the module is disabled, or when an incoming pixel belongs to the untouched left half of a split-screen demonstration frame, the color value passes through unchanged while keeping exact timing alignment with processed pixels.

#### Why This Module First

`spu_gamma_tone` is a single-pixel, zero-line-buffer, zero-multiplier pipeline stage with a clean AXI4-Stream Video interface and completely deterministic integer math. Implementing and freezing its golden model, specification, and DV vectors first establishes the end-to-end verification flow (software model → `.axis`/`.memh` vectors → future RTL testbench → interactive demo UI) before tackling stateful multi-pixel stages (`spu_blc_dpc`, `spu_sharpen_fx`) or feedback stages (`spu_3a_stats`).

#### Deviation from `full_info.md`

Section 1.2 of `src/full_info.md` specifies nominal segment slopes for the piecewise-linear curves without explicit segment offsets. In the frozen bit-exact contract implemented here:

1. **Continuity offsets:** Segment base offsets (`16`, `36`, `54` for sRGB; `32`, `48` for Night Vision; `8`, `56` for High-Contrast S) were chosen so that adjacent segments join smoothly and remain monotonically non-decreasing with no backward jumps or large flat steps.
2. **sRGB top-segment slope:** The `[48..63]` segment of `sRGB` uses slope `0.625x` (`(d >> 1) + (d >> 3)`) instead of `0.5x` (`d >> 1`), raising peak white (`v=63`) from `~57` to `62` so highlights are not unnecessarily crushed.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `DATA_W` | `16` | RGB565 pixel data width (`{R[4:0], G[5:0], B[4:0]}`) |
| `USER_W` | `2` | AXI4-Stream sideband width (`{is_left_raw, sof}`) |

#### 2.2 Interface Signals

Control registers originate from `CRU` shadow registers: `ISP_EN[3]` (`0x06`) drives `cfg_en_gamma` and `GAMMA_SHARP[1:0]` (`0x0D`) drives `cfg_gamma_sel`. Both are captured into active registers inside `spu_gamma_tone` on a handshaken SOF beat (`s_axis_tvalid & s_axis_tready & s_axis_tuser[0]`).

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | System / `clk_opp` clock |
| `rst_n` | input | 1 | Active-low synchronous/async reset |
| `cfg_en_gamma` | input | 1 | Shadow register `ISP_EN[3]` (`0x06`): `1` enables tone curve, `0` bypasses |
| `cfg_gamma_sel` | input | 2 | Shadow register `GAMMA_SHARP[1:0]` (`0x0D`): `00`=Linear, `01`=sRGB, `10`=Night Vision, `11`=High-Contrast S |
| `s_axis_tdata` | input | 16 | Incoming RGB565 pixel `{R[4:0], G[5:0], B[4:0]}` |
| `s_axis_tvalid` | input | 1 | Upstream beat valid |
| `s_axis_tready` | output | 1 | Backpressure to upstream (`m_axis_tready \| ~m_axis_tvalid`) |
| `s_axis_tuser` | input | 2 | Bit 0: `SOF` (start of frame); Bit 1: `IS_LEFT_RAW` (split-screen raw passthrough) |
| `s_axis_tlast` | input | 1 | `EOL` (end of line) |
| `m_axis_tdata` | output | 16 | Processed (or bypassed) RGB565 pixel |
| `m_axis_tvalid` | output | 1 | Downstream beat valid (registered) |
| `m_axis_tready` | input | 1 | Downstream ready |
| `m_axis_tuser` | output | 2 | Registered passthrough of `s_axis_tuser` |
| `m_axis_tlast` | output | 1 | Registered passthrough of `s_axis_tlast` |

### 3. Input Data Layout

- **Input data:** One RGB565 color pixel per AXI4-Stream Video beat, accompanied by `tuser[1:0]` and `tlast`.
- **Storage format (bit width, arrangement):**
  - `s_axis_tdata[15:11]` = `R[4:0]` (5-bit red, unsigned `0..31`)
  - `s_axis_tdata[10:5]` = `G[5:0]` (6-bit green, unsigned `0..63`)
  - `s_axis_tdata[4:0]` = `B[4:0]` (5-bit blue, unsigned `0..31`)
  - `s_axis_tuser[0]` = `SOF` (`1` only on the first pixel of each frame)
  - `s_axis_tuser[1]` = `IS_LEFT_RAW` (`1` marks untouched left half of split-screen)
  - `s_axis_tlast` = `EOL` (`1` only on the last pixel of each row)
  - Default frame size is `160 x 120` (reset values of `FRAME_W_DIV4=0x28`, `FRAME_H_DIV4=0x1E`), frame-major, row-major, left-to-right.
- **Transfer protocol:** Standard AXI4-Stream Video handshake (`tvalid && tready`).
- **Input data layout diagram:**

```text
s_axis_tdata [15:0]
+-------------------+-----------------------+-------------------+
|     R [15:11]     |       G [10:5]        |      B [4:0]      |
|      5 bits       |        6 bits         |      5 bits       |
+-------------------+-----------------------+-------------------+

s_axis_tuser [1:0]             s_axis_tlast
+---------------+----------+   +----------+
|  IS_LEFT_RAW  |   SOF    |   |   EOL    |
|     bit 1     |  bit 0   |   |  bit 0   |
+---------------+----------+   +----------+
```

### 4. Output Data Layout

- **Output data:** One RGB565 color pixel per beat with identical frame geometry and beat ordering as the input stream.
- **Storage format (bit width, arrangement):** Identical to Section 3 (`m_axis_tdata[15:0] = {R'[4:0], G'[5:0], B'[4:0]}`, `m_axis_tuser[1:0]`, `m_axis_tlast`). Sidebands `tuser` and `tlast` are forwarded unchanged with the same 1-cycle latency.
- **Transfer protocol:** Registered AXI4-Stream Video handshake (`m_axis_tvalid && m_axis_tready`).
- **Output data layout diagram:**

```text
m_axis_tdata [15:0]
+-------------------+-----------------------+-------------------+
|     R' [15:11]    |       G' [10:5]       |      B' [4:0]     |
|      5 bits       |        6 bits         |      5 bits       |
+-------------------+-----------------------+-------------------+

m_axis_tuser [1:0]             m_axis_tlast
+---------------+----------+   +----------+
|  IS_LEFT_RAW  |   SOF    |   |   EOL    |
|     bit 1     |  bit 0   |   |  bit 0   |
+---------------+----------+   +----------+
```

### 5. Computation Process

The module uses **1 pipeline register stage** (latency = 1 cycle, throughput `II = 1`, zero bubbles under sustained `m_axis_tready = 1`). Backpressure uses the standard single-stage skidless ready equation:

```text
s_axis_tready = m_axis_tready | ~m_axis_tvalid
```

#### Complete Module Block Diagram

```mermaid
flowchart LR
    subgraph IN["Input (AXI4-S)"]
        S_D["s_axis_tdata[15:0]"]
        S_U["s_axis_tuser[1:0]"]
        S_L["s_axis_tlast"]
        S_V["s_axis_tvalid"]
    end

    CFG["Shadow Latch (on SOF)\nactive_en, active_sel[1:0]"]

    subgraph COMB["Stage 1 Combinational Datapath"]
        EXP["Unpack & Expand\nR6=(R5<<1)|(R5>>4)\nG6=G6\nB6=(B5<<1)|(B5>>4)"]
        TC_R["tone_curve6 (R)\n3 comps + mux + shift-add"]
        TC_G["tone_curve6 (G)\n3 comps + mux + shift-add"]
        TC_B["tone_curve6 (B)\n3 comps + mux + shift-add"]
        PACK["Pack RGB565\n{R'[5:1], G'[5:0], B'[5:1]}"]
        BP["Bypass Mux\n(~eff_en | IS_LEFT_RAW)"]
    end

    subgraph REG["Pipeline Stage S0 (~20 FF)"]
        R_D["m_axis_tdata_q [15:0]"]
        R_U["m_axis_tuser_q [1:0]"]
        R_L["m_axis_tlast_q [0]"]
        R_V["m_axis_tvalid_q [0]"]
    end

    S_U --> CFG
    CFG --> TC_R
    CFG --> TC_G
    CFG --> TC_B
    CFG --> BP
    S_D --> EXP
    S_D --> BP
    EXP --> TC_R --> PACK
    EXP --> TC_G --> PACK
    EXP --> TC_B --> PACK
    PACK --> BP
    BP --> R_D
    S_U --> R_U
    S_L --> R_L
    S_V --> R_V
```

- **Stage 1 (Pipeline S0):**
  - **Input data:** `s_axis_tdata[15:0]`, `s_axis_tuser[1:0]`, `s_axis_tlast`, `s_axis_tvalid`, and shadow inputs `cfg_en_gamma`, `cfg_gamma_sel[1:0]`.
  - **Computation:**
    1. **SOF shadow update (combinational `eff_en` / `eff_sel` used for the current beat and latched for subsequent beats):** When `s_axis_tvalid && s_axis_tready && s_axis_tuser[0]`, capture `cfg_en_gamma` and `cfg_gamma_sel` so the very first pixel of the new frame already uses the updated curve.
    2. **6-bit channel expansion:** `R6 = (R5 << 1) | (R5 >> 4)`, `B6 = (B5 << 1) | (B5 >> 4)`, `G6 = G6`.
    3. **Per-channel piecewise-linear curve (`tone_curve6`):** Three parallel instances (one each for R, G, B), each implemented using **3 threshold comparators + segment mux + shift-add**, with **0 multipliers and 0 ROMs**. Every right-shift term is truncated (floored) separately before addition:
       - `sel = 0` (**Linear**): `f(v) = v`
       - `sel = 1` (**sRGB-approx**):
         - `v < 8`: `2 * v`
         - `8 <= v < 24`: `d = v - 8`; `16 + d + (d >> 2)`
         - `24 <= v < 48`: `d = v - 24`; `36 + (d >> 1) + (d >> 2)`
         - `48 <= v <= 63`: `d = v - 48`; `54 + (d >> 1) + (d >> 3)` (max `62`)
       - `sel = 2` (**Night Vision**):
         - `v < 8`: `4 * v`
         - `8 <= v < 24`: `32 + (v - 8)`
         - `24 <= v <= 63`: `min(63, 48 + ((v - 24) >> 1))`
       - `sel = 3` (**High-Contrast S**):
         - `v < 16`: `v >> 1`
         - `16 <= v < 48`: `d = v - 16`; `8 + d + (d >> 1)`
         - `48 <= v <= 63`: `56 + ((v - 48) >> 1)`
    4. **Re-pack & bypass mux:** `R5' = f(R6) >> 1`, `G6' = f(G6)`, `B5' = f(B6) >> 1`. If `~eff_en | s_axis_tuser[1]`, forward `s_axis_tdata` unchanged.
    5. **Output register update:** On `s_axis_tvalid && s_axis_tready`, load `{R5', G6', B5'}` (or raw `s_axis_tdata`), `s_axis_tuser`, `s_axis_tlast`, and set `m_axis_tvalid = 1`. When `m_axis_tready && ~s_axis_tvalid`, clear `m_axis_tvalid = 0`.
  - **Output data:** Registered `m_axis_tdata[15:0]`, `m_axis_tuser[1:0]`, `m_axis_tlast`, `m_axis_tvalid`.
  - **Hardware diagram:** See the complete module block diagram above.

#### Tone Curve Lookup Tables (4 x 64)

All four curves satisfy `f(0) = 0` and are monotonically non-decreasing. Linear, Night Vision, and High-Contrast S map `63 -> 63`; sRGB maps `63 -> 62`.

**`gamma_sel = 0` — Linear**

```text
 0..15:  0  1  2  3  4  5  6  7  8  9 10 11 12 13 14 15
16..31: 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31
32..47: 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47
48..63: 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63
```

**`gamma_sel = 1` — sRGB**

```text
 0..15:  0  2  4  6  8 10 12 14 16 17 18 19 21 22 23 24
16..31: 26 27 28 29 31 32 33 34 36 36 37 37 39 39 40 40
32..47: 42 42 43 43 45 45 46 46 48 48 49 49 51 51 52 52
48..63: 54 54 55 55 56 56 57 57 59 59 60 60 61 61 62 62
```

**`gamma_sel = 2` — Night Vision**

```text
 0..15:  0  4  8 12 16 20 24 28 32 33 34 35 36 37 38 39
16..31: 40 41 42 43 44 45 46 47 48 48 49 49 50 50 51 51
32..47: 52 52 53 53 54 54 55 55 56 56 57 57 58 58 59 59
48..63: 60 60 61 61 62 62 63 63 63 63 63 63 63 63 63 63
```

**`gamma_sel = 3` — High-Contrast S**

```text
 0..15:  0  0  1  1  2  2  3  3  4  4  5  5  6  6  7  7
16..31:  8  9 11 12 14 15 17 18 20 21 23 24 26 27 29 30
32..47: 32 33 35 36 38 39 41 42 44 45 47 48 50 51 53 54
48..63: 56 56 57 57 58 58 59 59 60 60 61 61 62 62 63 63
```

#### Rough Area Estimate (SKY130)

- **Pipeline registers:** ~20 FF (`16` `m_axis_tdata` + `2` `m_axis_tuser` + `1` `m_axis_tlast` + `1` `m_axis_tvalid`).
- **Shadow control latches:** `3` additional FF (`1` `active_en` + `2` `active_sel`) if latched locally rather than in `CRU`.
- **Combinational logic:** 3 identical 6-bit datapaths (each 3 comparators, 1 4:1 segment mux, and a small shift-add network), 1 bypass mux, and ready/valid control. Zero multipliers, zero SRAMs, zero ROMs.
- **Estimated cell footprint:** ~20–23 DFF (~550–650 µm² for `sdfxtp`/`sdfrtp`) plus modest combinational logic well within the `PD_ISP` budget.

#### How DV Drives `vectors/`

The committed directory `submodules/spu_gamma_tone/vectors/` contains deterministic stimulus and golden reference files for RTL testbench verification (`64 x 4`, 2 frames = 512 beats):

| File | Description |
| :---- | :---- |
| `directed_in.axis` / `directed_in.memh` | Frame 0: row 0 = R ramp (`R5=x>>1`), row 1 = G ramp (`G6=x`), row 2 = B ramp (`B5=x>>1`), row 3 = gray ramp. Frame 1: seeded random pixels (`seed=0x5A17`) with `TUSER_LEFT_RAW` (`tuser[1]=1`) on columns `x < 16`. |
| `directed_out_sel0.{axis,memh}` | Expected output for `cfg_en_gamma=1`, `cfg_gamma_sel=0` (Linear) |
| `directed_out_sel1.{axis,memh}` | Expected output for `cfg_en_gamma=1`, `cfg_gamma_sel=1` (sRGB) |
| `directed_out_sel2.{axis,memh}` | Expected output for `cfg_en_gamma=1`, `cfg_gamma_sel=2` (Night Vision) |
| `directed_out_sel3.{axis,memh}` | Expected output for `cfg_en_gamma=1`, `cfg_gamma_sel=3` (High-Contrast S) |
| `directed_out_bypass.{axis,memh}` | Expected output for `cfg_en_gamma=0`, `cfg_gamma_sel=1` (bypass proof) |
| `lut6.txt` | Human-readable 4 x 64 tone-curve lookup table |

Each `.memh` line holds one 19-bit word packed as `(tlast << 18) | (tuser << 16) | tdata` formatted as 5 uppercase hex digits, ready for `$readmemh` in SystemVerilog/Verilog testbenches.

- **Regenerate vectors:** `python3 -m submodules.spu_gamma_tone vectors` (from `tiny-isp/src/software`)
- **Print LUT:** `python3 -m submodules.spu_gamma_tone lut`
- **Process an arbitrary trace:** `python3 -m submodules.spu_gamma_tone run --in in.axis --out out.axis --gamma-sel 2 --en-gamma 1 --memh`
