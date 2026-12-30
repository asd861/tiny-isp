# `in_mux` Design Specification

> **Block:** `CRU` (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/cru/in_mux/in_mux.v` | Video input routing and frame-start detection, submodule of `CRU` |
| `01_rtl/common/sync_2ff.v` | Two-flop synchronizer, used once |
| `03_dv/cru/in_mux/` | `tb_in_mux.sv` (min and max sets), `run_vcs.sh` |

### 1. Functional Description

Video enters the chip on one set of pins, but it can come from a camera or directly from a host. This block sends the video to the part of the chip that handles the selected source and keeps the other part quiet. It also tells the rest of the chip when a new frame begins.

- Function 1: in camera mode, pass the pins to the camera receiver.
- Function 2: in direct mode, pass the pins to the image pipeline.
- Function 3: produce one pulse at the start of every frame, in both modes.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

None.

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| clk | input | 1 | Clock (`clk_opp`) |
| rst_n | input | 1 | Active-low asynchronous reset |
| pix_in | input | 4 | Video data (`ui_in[3:0]`) |
| href | input | 1 | Data valid, both modes (pin `cam_href`, `ui_in[4]`) |
| vsync | input | 1 | Frame sync, both modes (pin `cam_vsync`, `ui_in[5]`) |
| cam_pclk | input | 1 | Camera pixel clock (`uio_in[7]`), used as data, never as a clock |
| cfg_ov_mode | input | 1 | 1 = camera, 0 = direct video; changes only in `SLEEP` |
| cfg_vsync_pol | input | 1 | 0 = `vsync` active-high, 1 = active-low; changes only in `SLEEP` |
| otu_pix | output | 4 | Video data to `otu_dvp_rx` |
| otu_href, otu_vsync, otu_pclk | output | 1 each | Camera control signals to `otu_dvp_rx` |
| spu_pix | output | 4 | Video data to `spu_in_unpack` |
| spu_href, spu_vsync | output | 1 each | Video control signals to `spu_in_unpack` |
| frame_start | output | 1 | One-clock pulse per frame, to `reglist` |

### 3. Input Data Layout

- Input data and storage format:

| Input | Format | Meaning |
| :---- | :---- | :---- |
| `pix_in` | 4 bits | One quarter of an RGB565 pixel or one half of a Gray8 pixel; valid while `href` is active |
| `href` | Level | Active while `pix_in` carries data, inactive between lines |
| `vsync` | Level | Active edge marks a new frame; polarity set by `cfg_vsync_pol` |
| `cam_pclk` | Clock-like level | Camera mode only: marks when `pix_in` is valid |

  This block does not look at the pixel content or count pixels, so it works the same for both formats.
- Transfer protocol:
  - Direct mode: all pins are synchronous to `clk`, one 4-bit piece per clock.
  - Camera mode: all pins are asynchronous to `clk`; `otu_dvp_rx` synchronizes them.
- Rules for the video source:
  - `vsync` stays active for at least 2 clocks and inactive for at least 2 clocks.
  - The active edge of `vsync` comes at least 32 clocks after the last 4-bit piece of the previous frame, so that the new settings do not reach pixels still inside the pipeline.
  - The first 4-bit piece of a frame comes at least 96 clocks after the last piece of the previous frame (needed by `spu_3a_stats`).
- Input data layout diagram (direct mode, active-high):

```text
clock     :  0    1    2    3    4    5    6   ...  n    n+1
vsync     :  1    1    0    0    0    0    0   ...  0    0
href      :  0    0    0    1    1    1    1   ...  1    0
pix_in    :  -    -    -   [ first pixel, 4 pieces ] ...  -
             frame start      line data               line end
```

### 4. Output Data Layout

- Output data and storage format:

| Output | Camera mode (`cfg_ov_mode` = 1) | Direct mode (`cfg_ov_mode` = 0) |
| :---- | :---- | :---- |
| `otu_*` | The pins, combinational, not registered | 0 |
| `spu_*` | 0 (registered) | The pins, one clock later |
| `frame_start` | Pulse per frame | Pulse per frame |

- No format conversion: `otu_dvp_rx` and `spu_in_unpack` turn this format into AXI4-Stream Video.
- Polarity is not changed on `otu_*` and `spu_*`; the receivers apply `href_pol` and `vsync_pol` themselves. With an active-low setting, the 0 on the unselected side therefore reads as "active"; the unselected receiver must be off or ignore its input.
- Until the host selects camera mode (`cfg_ov_mode` resets to 0), asynchronous camera pins may reach the `spu_*` flops. This is harmless in `SLEEP` and is a waiver for the CDC check.
- Output data layout diagram (direct mode, `cfg_vsync_pol` = 0):

```text
clock edge  :    1     2     3     4     5
vsync       : ~~~~~~~~~~~~~~|__________________    (changed before edge 1)
spu_vsync   : ___|~~~~~~~~~~~|_________________
frame_start : _________|~~~~~|_________________
cfg_* of reglist (shadow)    | new values
```

### 5. Computation Process

No arithmetic and no pipeline.

- Routing: `otu_*` is the pins ANDed with `cfg_ov_mode`. `spu_*` is a register that takes the pins when `cfg_ov_mode` = 0 and 0 otherwise.
- Frame start: `vsync` passes through two synchronizer flops (`q1`, `q2`) and a third flop `q3`. The polarity is applied after them:

  ```text
  frame_start = (q2 XOR cfg_vsync_pol) AND NOT (q3 XOR cfg_vsync_pol)
  ```

  A change of `cfg_vsync_pol` therefore gives no false pulse while `vsync` is steady.
- Both modes use the same frame-start path. In direct mode the synchronizer is not needed, but the delay is harmless: the new settings are valid after edge 3, before `spu_in_unpack` completes the first pixel.
- Reset puts all flops to 0. If `vsync` is 1 and `cfg_vsync_pol` is 0 (its reset value) at that time, one false pulse follows; it has no effect because the chip is in `SLEEP`.
- Expected size: 9 flops (`spu_*` 6, frame start 3).
