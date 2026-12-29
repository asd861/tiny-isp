# `spu_3a_stats` Design Specification

> **Status:** Spec Draft (implementation stub in `stats_3a.py`)  
> **Hardware block:** `SPU` side-band (`PD_ISP`), tapped **after Stage 2 (`spu_wb_gain`) and before Stage 3 (`spu_gamma_tone`)**  
> **Registers:** `AE_TARGET_LO` (`0x0E`, def `0x60`), `AE_TARGET_HI` (`0x0F`, def `0xA0`), `AE_MEAN_RO` (`0x11`), `AE_CLIP_HI_RO` (`0x12`), `AE_CLIP_LO_RO` (`0x13`), `AWB_R/G/B_MEAN_RO` (`0x14`–`0x16`), `AE_GAIN_CUR_RO` (`0x17`, signed 4-bit `-8..+7`).

### File List

| File | Description |
| :---- | :---- |
| `spu_3a_stats.v` | Planned RTL for linear-domain 3A statistics accumulators and hysteresis Auto-AE updater |
| `submodules/spu_3a_stats/__init__.py` | Package exports (`STATUS = "planned"`, `compute_frame_stats`) |
| `submodules/spu_3a_stats/stats_3a.py` | Golden-model API stub |
| `submodules/spu_3a_stats/spec.md` | This specification |
| `submodules/spu_3a_stats/tests/__init__.py` | Test package initializer |

### 1. Functional Description

This passive monitoring block measures brightness, clipping, and color balance of every video frame in the linear domain (before gamma distortion) and computes a gentle automatic exposure adjustment for the next frame.

- **Function 1 — 1/4 Subsampled Frame Statistics:** Samples every fourth pixel to accumulate mean brightness (`AE_MEAN`), over-exposed and under-exposed pixel counts (`CLIP_HI`/`CLIP_LO`), and red/green/blue channel means (`AWB_R/G/B`), normalized to `0..255`.
- **Function 2 — Hysteresis Auto-AE Loop:** Compares the frame mean against `[AE_TARGET_LO, AE_TARGET_HI]`, nudging the signed 4-bit gain offset `ae_delta` by `+1` if too dark or `-1` if too bright (holding steady inside the deadband to avoid flicker).
- **Function 3 — Always-On Readout:** At end-of-frame, `opu_frame_done` starts the division; when it finishes, `stats_done` pulses and results latch into the always-on `CRU` read-only registers so the host can still read them after `PD_ISP` powers down.

### 2. Parameters and Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk`, `rst_n` | input | 1 | `clk_opp` clock and active-low reset |
| `s_axis_tdata/tvalid/tready/tuser/tlast` | snoop | 16+2+1 | Passive tap on `spu_wb_gain` output (never stalls pipeline) |
| `cfg_ae_target_lo`, `cfg_ae_target_hi` | input | 8 | Hysteresis brightness window (`0x0E`, `0x0F`) |
| `cfg_auto_ae_en` | input | 1 | `SYS_CTRL[5]` (`0x00`) |
| `opu_frame_done` | input | 1 | End-of-frame pulse that starts the end-of-frame division |
| `stats_done` | output | 1 | Results ready (≤ 64 clocks after `opu_frame_done`): `CRU` latches, `PMU` may power down `PD_ISP` |
| `ae_mean`, `awb_r/g/b_mean` | output | 8 | Frame averages (`0..255`) |
| `ae_clip_hi`, `ae_clip_lo` | output | 8 | Clip ratios `min(255, n*256 // N)` |
| `ae_delta` | output | 4 (signed) | Feedback offset (`-8..+7`) sent to `spu_wb_gain` & `0x17` |

### 3. Input Data Layout

- Linear-domain RGB565 AXI4-Stream Video beats tapped between `spu_wb_gain` and `spu_gamma_tone`. Split-screen raw pixels (`tuser[1]=1`) should be excluded from statistics or handled per final RTL decision.

### 4. Output Data Layout

- Six 8-bit RO statistics + 4-bit signed `ae_delta` latched into `CRU` registers `0x11`–`0x17` on `stats_done`.

### 5. Computation Process

```mermaid
flowchart LR
    TAP["Post-WB Linear AXIS\n(passive snoop)"] --> SUB["1/4 Subsampler"]
    SUB --> ACC["R/G/B/Y Accumulators\n& Clip Counters"]
    ACC --> EOF["On opu_frame_done:\nDivide, normalize 0..255\nstats_done: latch to CRU"]
    EOF --> HYST["Hysteresis Compare\nvs [AE_TARGET_LO, HI]\nae_delta +/- 1"]
    HYST --> WB["spu_wb_gain"]
```

- Averages are exact integer divisions by a serial shift-and-subtract divider; see [`spu_3a_stats.md`](../../../hardware/00_spec/spu/spu_3a_stats.md) for the bit-exact definition and timing.
