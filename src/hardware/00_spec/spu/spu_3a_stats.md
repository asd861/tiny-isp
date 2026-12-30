# `spu_3a_stats` Design Specification

> **Block:** `SPU` side-band (power domain `PD_ISP`; results latched in always-on `CRU`) · **Status:** golden model implemented, RTL planned
> **Golden model:** `src/software/submodules/spu_3a_stats/stats_3a.py`

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/spu/spu_3a_stats/spu_3a_stats.v` | (planned) Side-band of `SPU`: frame statistics accumulators, end-of-frame divider, Auto-AE step |
| `src/software/submodules/spu_3a_stats/stats_3a.py` | Bit-exact golden model (`compute_frame_stats`, `next_ae_delta`) |
| `src/software/submodules/spu_3a_stats/tests/test_stats_3a.py` | Golden-model unit tests |

### 1. Functional Description

This block never changes the picture; it only watches it. For every frame it measures how bright the picture is, what fraction is blown out or crushed to black, and the average red, green and blue level, and makes those numbers readable by the host. When automatic exposure is on, it nudges the exposure for the next frame so the brightness settles inside a target window.

- Function 1 — Frame statistics: looks at one pixel in four (every other column of every other row) after white balance and before the tone curve, and computes average brightness, the fraction of very bright and very dark samples, and the average of each colour, each on a 0–255 scale.
- Function 2 — Automatic exposure: compares the average brightness with a low and a high target; too dark raises the exposure offset by one step for the next frame, too bright lowers it, inside the window it stays put (this avoids flicker).
- Function 3 — Always-on readout: at the end of each frame the results are copied into always-on registers, so the host can read them even after the processing domain is powered down.

**Frozen decisions:** split-screen untouched pixels are not counted (E4); bright = brightness ≥ 240, dark = brightness ≤ 15 (E5); averages are exact integer divisions computed at the end of the frame by a shift-and-subtract divider, no multiplier (E6); turning automatic exposure off resets the offset to 0 (E7).

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `CLIP_HI_Y8` | `240` | Brightness at or above which a sample counts as blown out |
| `CLIP_LO_Y8` | `15` | Brightness at or below which a sample counts as crushed |
| `SUM_W` | `28` | Accumulator width (up to 1020×1020/4 samples × 255) |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| clk | input | 1 | Clock (`clk_opp`) |
| rst_n | input | 1 | Active-low reset |
| snoop_tdata / tvalid / tready / tuser / tlast | input | 16 / 1 / 1 / 2 / 1 | Passive tap of the `spu_wb_gain` output stream (counted when `tvalid && tready`) |
| cfg_auto_ae_en | input | 1 | `SYS_CTRL[5]` |
| cfg_ae_target_lo | input | 8 | `AE_TARGET_LO` (reset 0x60 = 96) |
| cfg_ae_target_hi | input | 8 | `AE_TARGET_HI` (reset 0xA0 = 160) |
| opu_frame_done | input | 1 | End-of-frame pulse; starts the end-of-frame division |
| stats_done | output | 1 | One-clock pulse when all results and `ae_delta` are updated, at most 64 clocks after `opu_frame_done`; `CRU` latches the results, `PMU` may then power down `PD_ISP` |
| ae_mean / clip_hi / clip_lo | output | 8 / 8 / 8 | To `AE_MEAN_RO` (0x11), `AE_CLIP_HI_RO` (0x12), `AE_CLIP_LO_RO` (0x13) |
| awb_r_mean / awb_g_mean / awb_b_mean | output | 8 / 8 / 8 | To `AWB_R/G/B_MEAN_RO` (0x14–0x16) |
| ae_delta | output | 4 (signed) | To `spu_wb_gain` (applied from next SOF) and `AE_GAIN_CUR_RO` (0x17) |

### 3. Input Data Layout

- Input data: the linear-domain RGB565 stream after `spu_wb_gain`.
- Storage format (bit width, arrangement): `tdata = {R[4:0], G[5:0], B[4:0]}`, `tuser = {LEFT_RAW, SOF}`, `tlast = EOL`.
- Transfer protocol: passive observation of an AXI4-Stream Video link; this block never stalls it. Coordinates are counted from `SOF` and `tlast`.
- Input data layout diagram:

```text
y\x  0 1 2 3 4 5 ...
 0   S . S . S .        S = sample (x even, y even, LEFT_RAW = 0)
 1   . . . . . .        160x120 frame -> 80x60 = 4800 samples
 2   S . S . S .
```

### 4. Output Data Layout

- Output data: six 8-bit statistics and the signed 4-bit `ae_delta`, once per frame.
- Storage format (bit width, arrangement): unsigned 0..255 each; `AE_GAIN_CUR_RO[3:0]` holds `ae_delta` in two's complement (e.g. −3 → `0xD`).
- Transfer protocol: results are stable when `stats_done` pulses, and `CRU` latches them into its read-only registers on that pulse only. `stats_done` follows every `opu_frame_done`, also when `N = 0`. The input needs at least 96 clocks between the last nibble of a frame and the active edge of the next `vsync`, so the division ends before the accumulators are cleared. `ae_delta` takes effect in `spu_wb_gain` at the next SOF.
- Output data layout diagram:

```text
0x11 AE_MEAN  0x12 CLIP_HI  0x13 CLIP_LO  0x14 AWB_R  0x15 AWB_G  0x16 AWB_B  0x17 {4'b0, ae_delta[3:0]}
```

### 5. Computation Process

- Complete module block diagram:

```mermaid
flowchart LR
    TAP["post-WB stream (snoop)"] --> SUB["Sample select<br/>x, y even, not LEFT_RAW"]
    SUB --> CONV["8-bit expand + luma<br/>Y8 = (R8+2G8+B8)>>2"]
    CONV --> ACC["Accumulators<br/>N, sumY, sumR/G/B, nHi, nLo"]
    ACC --> DIV["End of frame:<br/>shift-subtract divider"]
    DIV --> AE["Auto-AE step"]
    DIV --> REG["CRU RO registers"]
    AE --> WB["ae_delta -> spu_wb_gain"]
```

- Stage 1 (Pipeline S0) — Sampling and per-sample values:
  - Input data: pixel `{R5, G6, B5}`, coordinates `x, y`, `LEFT_RAW`.
  - Computation: sample only if `x` even, `y` even and `LEFT_RAW = 0`. Then
    ```text
    R8 = (R5<<3) | (R5>>2)    G8 = (G6<<2) | (G6>>4)    B8 = (B5<<3) | (B5>>2)
    Y8 = (R8 + 2·G8 + B8) >> 2
    ```
  - Output data: `R8, G8, B8, Y8` of the sample.
  - Hardware diagram: see block diagram (Sample select, 8-bit expand + luma).
- Stage 2 (Pipeline S1) — Accumulation (whole frame):
  - Input data: sample values.
  - Computation: `N += 1`, `sumY += Y8`, `sumR += R8`, `sumG += G8`, `sumB += B8`; `nHi += (Y8 >= 240)`, `nLo += (Y8 <= 15)`. All cleared at SOF.
  - Output data: frame accumulators.
  - Hardware diagram: see block diagram (Accumulators).
- Stage 3 (Pipeline S2) — End-of-frame results:
  - Input data: accumulators, previous `ae_delta`, targets.
  - Computation (exact integer division; if `N = 0` all results are 0 and `ae_delta` is held):
    ```text
    AE_MEAN = sumY // N          AWB_R = sumR // N   AWB_G = sumG // N   AWB_B = sumB // N
    CLIP_HI = min(255, (nHi·256) // N)        CLIP_LO = min(255, (nLo·256) // N)
    auto_ae_en = 0          -> ae_delta = 0
    AE_MEAN < AE_TARGET_LO  -> ae_delta = min(+7, ae_delta + 1)
    AE_MEAN > AE_TARGET_HI  -> ae_delta = max(−8, ae_delta − 1)
    otherwise               -> ae_delta unchanged
    ```
  - Timing: started by `opu_frame_done`; six 8-bit quotients, one bit per clock (48 clocks) plus control, at most 64 clocks in total, then `stats_done` pulses.
  - Output data: register values, the new `ae_delta` (used from the next frame), `stats_done`.
  - Hardware diagram: see block diagram (divider, Auto-AE step).

---

### Appendix: Verification Files

| File (from `python3 -m ui.stages`) | Role |
| :--- | :--- |
| `03_s2_wb_gain.axis` / `.memh` | Stimulus (the observed stream) |
| `03_s2_3a_stats.json` | Expected per-frame accumulators, register values (0x11–0x17) and `ae_delta` |
