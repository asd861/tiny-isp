# `opu_test_pat` Design Specification

> **Status:** Spec Draft (implementation stub in `test_pat.py`)  
> **Hardware block:** `OPU` bring-up self-test (`PD_ISP`)  
> **Registers:** `SYS_CTRL[6]=opu_test_pat` (`0x00`), `FRAME_W_DIV4` (`0x04`), `FRAME_H_DIV4` (`0x05`).

### File List

| File | Description |
| :---- | :---- |
| `opu_test_pat.v` | Planned RTL for hardware color-bar test pattern generator |
| `submodules/opu_test_pat/__init__.py` | Package exports (`STATUS = "planned"`, `generate_color_bars`) |
| `submodules/opu_test_pat/test_pat.py` | Golden-model API stub |
| `submodules/opu_test_pat/spec.md` | This specification |
| `submodules/opu_test_pat/tests/__init__.py` | Test package initializer |

### 1. Functional Description

This built-in self-test block produces a crisp vertical color-bar test video directly inside the output stage so the chip's 4-bit video output pins and host decoder can be verified within seconds of power-on without attaching a camera or feeding input video.

### 2. Parameters and Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk`, `rst_n` | input | 1 | `clk_opp` clock and active-low reset |
| `cfg_test_pat_en` | input | 1 | `SYS_CTRL[6]` (`0x00`): `1` overrides `OPU` output with color bars |
| `cfg_frame_w_div4`, `cfg_frame_h_div4` | input | 8 | Bar width & frame height ÷ 4 (`0x04`, `0x05`) |
| `m_axis_tdata/tvalid/tready/tuser/tlast` | master | 16+2+1 | Deterministic RGB565 color-bar stream feeding `opu_stream_pack` |

### 3. Input Data Layout

- Controlled purely by register configuration (`SYS_CTRL[6]`, `FRAME_W_DIV4`, `FRAME_H_DIV4`); requires no incoming pixel stream.

### 4. Output Data Layout

- Standard 16-bit RGB565 AXI4-Stream Video (`8` vertical bars: White, Yellow, Cyan, Green, Magenta, Red, Blue, Black — exact bar widths to be frozen during implementation).

### 5. Computation Process

```mermaid
flowchart LR
    CFG["FRAME_W_DIV4 / H_DIV4\nopu_test_pat=1"] --> CNT["x/y Counter\n+ Bar Index (x >> shift)"]
    CNT --> LUT["8-Entry RGB565\nColor Constant Mux"]
    LUT --> OUT["m_axis (RGB565)\n-> opu_stream_pack"]
```
