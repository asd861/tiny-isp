# `spu_blc_dpc` Design Specification

> **Status:** Spec Ready (implementation stub in `blc_dpc.py`)  
> **Hardware block:** `SPU` Stage 1 (`PD_ISP`), 0 multipliers, 0 line buffers, `II = 1`  
> **Registers:** `ISP_EN[0]=en_blc` (`0x06`), `ISP_EN[1]=en_dpc` (`0x06`), `BLC_OFFSET[4:0]` (`0x08`), `DPC_THRESH[4:0]` (`0x09`) — all shadow registers latched on `SOF`.

### File List

| File | Description |
| :---- | :---- |
| `spu_blc_dpc.v` | Planned synthesizable RTL for SPU Stage 1 (`PD_ISP`): BLC subtraction + 1×3 horizontal spike DPC |
| `submodules/spu_blc_dpc/__init__.py` | Package exports (`STATUS = "planned"`, `process_stream`) |
| `submodules/spu_blc_dpc/blc_dpc.py` | Golden-model API stub matching the AXI4-Stream `Beat` contract |
| `submodules/spu_blc_dpc/spec.md` | This specification |
| `submodules/spu_blc_dpc/tests/__init__.py` | Test package initializer |

### 1. Functional Description

This module removes dark-current floor bias (black level) and suppresses isolated single-pixel salt-and-pepper noise (hot or dead pixels) along each horizontal scan line without storing any full rows of video.

- **Function 1 — Black Level Correction (BLC):** Subtracts a programmable constant dark offset from the red, green, and blue channels, clamping underflows to zero so true shadows remain clean black instead of wrapping around.
- **Function 2 — 1×3 Horizontal Dead-Pixel Correction (DPC):** Holds a sliding window of three horizontally adjacent pixels (left neighbor, center pixel, right neighbor). If the center pixel is strictly brighter than both neighbors by more than a threshold, or strictly darker than both neighbors by more than a threshold (a same-sign isolated spike), it is replaced with the average of the left and right neighbors. Normal step edges between dark and bright regions are left untouched.
- **Function 3 — Edge Protection & Split-Screen Bypass:** The first and last pixels of every row are never modified by the 3-pixel filter, preventing wrap-around artifacts across rows. When both features are disabled or the split-screen raw flag is set, pixels pass through unchanged while preserving timing alignment.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `DATA_W` | `16` | RGB565 pixel data width (`{R[4:0], G[5:0], B[4:0]}`) |
| `USER_W` | `2` | AXI4-Stream sideband width (`{is_left_raw, sof}`) |
| `BLC_W` | `5` | Black-level offset bit width (`0..31`) |
| `TH_W` | `5` | DPC spike threshold bit width (`0..31`) |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | System / `clk_opp` clock |
| `rst_n` | input | 1 | Active-low reset |
| `cfg_en_blc` | input | 1 | Shadow `ISP_EN[0]` (`0x06`): `1` = enable BLC |
| `cfg_en_dpc` | input | 1 | Shadow `ISP_EN[1]` (`0x06`): `1` = enable 1×3 DPC |
| `cfg_blc_offset` | input | 5 | Shadow `BLC_OFFSET[4:0]` (`0x08`): R/B subtraction amount (G uses `<< 1`) |
| `cfg_dpc_thresh` | input | 5 | Shadow `DPC_THRESH[4:0]` (`0x09`): R/B spike threshold (G uses `<< 1`) |
| `s_axis_tdata` | input | 16 | Incoming RGB565 pixel `{R[4:0], G[5:0], B[4:0]}` |
| `s_axis_tvalid` | input | 1 | Upstream beat valid |
| `s_axis_tready` | output | 1 | Backpressure to upstream |
| `s_axis_tuser` | input | 2 | `[0]` = `SOF`, `[1]` = `IS_LEFT_RAW` |
| `s_axis_tlast` | input | 1 | `EOL` (last pixel of row) |
| `m_axis_tdata` | output | 16 | BLC/DPC-corrected RGB565 pixel |
| `m_axis_tvalid` | output | 1 | Downstream beat valid |
| `m_axis_tready` | input | 1 | Downstream ready |
| `m_axis_tuser` | output | 2 | Aligned passthrough of `s_axis_tuser` |
| `m_axis_tlast` | output | 1 | Aligned passthrough of `s_axis_tlast` |

### 3. Input Data Layout

- **Input data:** One RGB565 pixel per AXI4-Stream Video beat, frame-major, row-major, left-to-right.
- **Storage format:** `tdata[15:11] = R[4:0]`, `tdata[10:5] = G[5:0]`, `tdata[4:0] = B[4:0]`; `tuser[0] = SOF`; `tuser[1] = IS_LEFT_RAW`; `tlast = EOL`.
- **Transfer protocol:** Standard AXI4-Stream Video (`tvalid && tready`).
- **Input data layout diagram:**
```text
s_axis_tdata[15:0]: | R[4:0] (15:11) | G[5:0] (10:5) | B[4:0] (4:0) |
s_axis_tuser[1:0]:  | IS_LEFT_RAW (1) | SOF (0) |     s_axis_tlast: | EOL |
```

### 4. Output Data Layout

- **Output data:** Identical RGB565 geometry, beat count, `tuser`, and `tlast` framing as input.
- **Storage format:** `m_axis_tdata[15:0] = {R'[4:0], G'[5:0], B'[4:0]}`.
- **Transfer protocol:** Registered AXI4-Stream Video (`m_axis_tvalid && m_axis_tready`).
- **Alignment note:** Because the 1×3 window centers on `p1` (delayed 1 pixel behind incoming `p2`), RTL drains the final pixel of each row (`eol`) cleanly without cross-row bleeding and preserves exact `SOF`/`EOL`/`IS_LEFT_RAW` alignment.

### 5. Computation Process

#### Complete Module Block Diagram

```mermaid
flowchart LR
    IN["s_axis (RGB565)\np2 + tuser/tlast"] --> CFG["SOF Shadow Latch\nen_blc, en_dpc, blc, th"]
    IN --> BLC["Stage S0: BLC\nR'=max(0,R-blc)\nG'=max(0,G-2*blc)\nB'=max(0,B-blc)"]
    CFG --> BLC
    BLC --> SHIFT["1x3 Shift Register\np0 <- p1 <- p2_blc\n(track col==0, eol)"]
    SHIFT --> DPC["Stage S1: 1x3 DPC\nsame-sign spike detect\nreplace with (p0+p2)>>1"]
    CFG --> DPC
    DPC --> MUX["Edge / LEFT_RAW\nBypass Mux"]
    MUX --> OUT["m_axis (RGB565)\naligned tuser/tlast"]
```

- **Stage 1 (Pipeline S0 — BLC Subtraction):**
  - **Input data:** Unpacked unsigned channels `R ∈ [0..31]`, `G ∈ [0..63]`, `B ∈ [0..31]`, `blc = cfg_blc_offset ∈ [0..31]`.
  - **Computation:** When `active_en_blc == 1` and `is_left_raw == 0`:
    - `R_blc = max(0, R - blc)` (5-bit unsigned, floor at 0)
    - `G_blc = max(0, G - (blc << 1))` (6-bit unsigned, floor at 0)
    - `B_blc = max(0, B - blc)` (5-bit unsigned, floor at 0)
    - Otherwise pass `(R, G, B)` unchanged.
  - **Output data:** `p2_blc = {R_blc[4:0], G_blc[5:0], B_blc[4:0]}` shifted into the 1×3 window.
- **Stage 2 (Pipeline S1 — 1×3 Horizontal Same-Sign Spike DPC):**
  - **Input data:** Post-BLC sliding window `(p0, p1, p2)` where `p1` is the center pixel under evaluation; thresholds `th_rb = active_dpc_thresh`, `th_g = active_dpc_thresh << 1`.
  - **Computation:** Evaluated **independently per channel** using widened unsigned arithmetic (7-bit for G, 6-bit for R/B) to avoid overflow:
    - Edge bypass: if `col(p1) == 0` or `eol(p1) == 1` or `active_en_dpc == 0` or `is_left_raw(p1) == 1`, output `p1` unchanged.
    - Hot spike test: `is_hot = (p1 > p0 + th) && (p1 > p2 + th)`
    - Dead spike test: `is_dead = (p1 + th < p0) && (p1 + th < p2)`
    - Replacement: if `is_hot || is_dead`, `out = (p0 + p2) >> 1` (floored integer average, exact 6-bit/7-bit sum shifted right by 1); else `out = p1`.
  - **Output data:** `m_axis_tdata = {R_out[4:0], G_out[5:0], B_out[4:0]}` with `p1`'s `tuser`/`tlast`.

#### Rough Area Estimate (SKY130)

- **Flip-flops:** ~62–72 FF (`2 × 16` for `p0, p1` shift regs + `2 × 3` sideband + `16 + 3 + 1` output stage + `12` shadow config + `1` `col_is_zero` flag).
- **Combinational:** 3 subtracters + 6 threshold comparators + 3 shift-add averages (`(p0 + p2) >> 1`). Zero multipliers, zero SRAMs.

#### Planned DV Vectors & Tests

- Directed 16×4 test: flat field + single hot pixel + single dead pixel + legitimate vertical step edge (must NOT be altered) + row-start (`col==0`) and row-end (`eol==1`) spikes (must NOT be altered) + BLC underflow saturation + `LEFT_RAW` passthrough.
- Golden vectors saved as `.axis`/`.memh` under `vectors/` when implemented.
