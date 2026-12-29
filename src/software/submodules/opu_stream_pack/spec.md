# `opu_stream_pack` Design Specification

> **Status:** Spec Draft (implementation stub in `stream_pack.py`; provisional wire model in `general/nibble.py`)  
> **Hardware block:** `OPU` output stage (`PD_ISP`)  
> **Registers:** `SYS_CTRL[1]=fmt_gray8` (`0x00`), `CAM_IF_CFG[4]=nibble_lsb_first` (`0x02`).

### File List

| File | Description |
| :---- | :---- |
| `opu_stream_pack.v` | Planned RTL for 1:1 symmetric 4-bit output stream packer and `opu_frame_done` pulse |
| `submodules/opu_stream_pack/__init__.py` | Package exports (`STATUS = "planned"`, `pack_stream`) |
| `submodules/opu_stream_pack/stream_pack.py` | Golden-model API stub |
| `submodules/opu_stream_pack/spec.md` | This specification |
| `submodules/opu_stream_pack/tests/__init__.py` | Test package initializer |

### 1. Functional Description

This output stage converts the processed internal 16-bit color pixel stream back into the 4-bit external pin format at the exact same pixel rate as the input, so no large frame buffer is ever needed and the output never overflows.

- **Function 1 — Symmetric 4-bit Packing:** Sends RGB565 as 4 nibbles/pixel (`{R[4:1]}`, `{R[0],G[5:3]}`, `{G[2:0],B[4]}`, `{B[3:0]}` by default) or Gray8 as 2 nibbles/pixel (`{G[5:2]}`, `{G[1:0],G[5:4]}`), matching `CAM_IF_CFG[4]` (`nibble_lsb_first`).
- **Function 2 — Pin Sync & Frame-Done Pulse:** Drives `out_valid` (`uo_out[7]`), `out_sof` (`uo_out[6]`), `pix_out[3:0]` (`uio[3:0]`, isolated to `0`/Hi-Z when `PD_ISP` is off or `scan_en=1`), and emits `opu_frame_done` at end-of-frame to latch 3A stats into `CRU`.

### 2. Parameters and Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk`, `rst_n` | input | 1 | `clk_opp` clock and active-low reset |
| `s_axis_tdata/tvalid/tready/tuser/tlast` | slave | 16+2+1 | Processed RGB565 stream from `SPU` (or `opu_test_pat`) |
| `cfg_fmt_gray8`, `cfg_nibble_lsb_first` | input | 1 | Format and nibble-order controls |
| `pix_out[3:0]` | output | 4 | External 4-bit video data (`uio[3:0]`) |
| `out_valid`, `out_sof` | output | 1 | Sync strobes (`uo_out[7:6]`) |
| `opu_frame_done` | output | 1 | End-of-frame pulse to `spu_3a_stats` (starts the 3A division) and `PMU` |

### 3. Input Data Layout

- Internal 16-bit RGB565 AXI4-Stream Video (`tdata[15:0]`, `tuser[0]=SOF`, `tlast=EOL`).

### 4. Output Data Layout

- 4-bit synchronous stream on `pix_out[3:0]` with `out_valid` and `out_sof` aligned per `full_info.md` §3.2 (and provisional `general/nibble.py`).

### 5. Computation Process

```mermaid
flowchart LR
    IN["SPU / opu_test_pat\n16-bit AXIS"] --> SER["Nibble Serializer\n(RGB565: 4 clk / Gray8: 2 clk)"]
    SER --> OUT["pix_out[3:0]\nout_valid, out_sof\n(via ISO clamps)"]
    SER --> FD["opu_frame_done -> spu_3a_stats/PMU"]
```
