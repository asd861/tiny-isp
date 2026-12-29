# `otu_motion_guard` Design Specification

> **Status:** Spec Draft (implementation stub in `motion_guard.py`)  
> **Hardware block:** `OTU` motion wake-up guard (`PD_CAM_RX`)  
> **Registers:** `MOTION_THRESH` (`0x03`, def `0x10`), `FRAME_W_DIV4` (`0x04`), `FRAME_H_DIV4` (`0x05`), `PMU_STATUS[4]=motion_hit_sticky` (`0x10`).

### File List

| File | Description |
| :---- | :---- |
| `otu_motion_guard.v` | Planned RTL for 48-bit (4×12-bit) quadrant luminance signature and motion detector |
| `submodules/otu_motion_guard/__init__.py` | Package exports (`STATUS = "planned"`, `compute_quadrant_signature`, `detect_motion`) |
| `submodules/otu_motion_guard/motion_guard.py` | Golden-model API stub |
| `submodules/otu_motion_guard/spec.md` | This specification |
| `submodules/otu_motion_guard/tests/__init__.py` | Test package initializer |

### 1. Functional Description

During low-power camera watch mode (`OV_WATCH_LP`), this block monitors incoming frames while the main ISP (`SPU`/`OPU` in `PD_ISP`) stays powered off. It summarizes each frame into four coarse brightness values (top-left, top-right, bottom-left, bottom-right) and wakes the backend whenever any quadrant changes significantly compared to the previous frame.

- **Function 1 — 48-bit Quadrant Signature:** Computes the average brightness of each quadrant as a 12-bit value (8 integer bits, 4 fraction bits) using frame geometry from `FRAME_W_DIV4`/`FRAME_H_DIV4`.
- **Function 2 — Threshold Compare:** At end-of-frame, compares each current quadrant value against the previous frame's value and raises `motion_hit` if any absolute difference is `>= MOTION_THRESH << 2`. One threshold step is 1/4 of a grey level; the default `0x10` is 4 grey levels. The first frame after power-up only sets the reference and never raises `motion_hit`.

### 2. Parameters and Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk`, `rst_n` | input | 1 | `clk_opp` (gated for `PD_CAM_RX`) and reset |
| `s_axis_tdata/tvalid/tready/tuser/tlast` | snoop | 16+2+1 | Pixel stream from `otu_dvp_rx` |
| `cfg_motion_thresh` | input | 8 | `MOTION_THRESH` (`0x03`, default `0x10`) |
| `cfg_frame_w_div4`, `cfg_frame_h_div4` | input | 8 | Quadrant split thresholds (`0x04`, `0x05`) |
| `motion_hit` | output | 1 | Pulse/wake request sent to `PMU` and `motion_irq` |

### 3. Input Data Layout

- 16-bit RGB565 AXI4-Stream Video from `otu_dvp_rx` (frame-major, row-major).

### 4. Output Data Layout

- Single-bit `motion_hit` wake event plus internal 4×12-bit signature register pair (`cur_sig`, `prev_sig`, 8.4 fixed point) and a `prev_valid` flag cleared by reset.

### 5. Computation Process

```mermaid
flowchart LR
    IN["OTU AXIS Stream"] --> QSEL["Quadrant Router\n(x < W/2, y < H/2)"]
    QSEL --> ACC["4x 12-bit Luminance\nAccumulators"]
    ACC --> CMP["Frame-End Compare\nmax |cur[q] - prev[q]|\n>= MOTION_THRESH << 2"]
    CMP --> HIT["motion_hit -> PMU"]
```

- The signature scale (8.4 average brightness) and the threshold alignment are fixed; how the pixel sum is reduced to that scale (sampling, shift) will be finalized alongside RTL area optimization (`~48` pairs of FFs for `cur`/`prev` signatures).
