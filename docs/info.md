<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

`tiny-isp` is an always-on, multi-power-domain Mini-ISP streaming vision coprocessor targeting SkyWater SKY130 (`sky130A`, pure-digital `3x2` tiles, hardened via commercial Cadence Genus/Innovus EDA and submitted through Tiny Tapeout `custom_gds@ttsky27a`). It operates with **zero hardware multipliers** and **zero line-buffer SRAM** at `II = 1` real-time streaming throughput across two pure video-stream operating modes:

1. **OV Camera Mode (`ov_mode = 1`)**: Receives a 4-bit DVP camera stream (native 4-bit HM01B0 or nibble-split OV7670) via `OTU`, performs 2-FF oversampling of `cam_pclk` and 48-bit 4-quadrant luminance motion detection (`OV_WATCH_LP`), and wakes the ISP backend (`SPU -> OPU`) on motion hit (`OV_CAPTURE_HP`).
2. **Direct Video Stream Mode (`ov_mode = 0`)**: Accepts a 4-bit synchronous RGB565 (4 nibbles/pixel) or Gray8 (2 nibbles/pixel) stream directly from an external host (RP2350/FPGA), bypassing and power-gating `OTU`, and outputs a 1:1 rate-matched processed 4-bit video stream with optional zero-offset hardware split-screen comparison (`split_demo_en`).

### Architecture (5 Top-Level Modules & 3 Power Domains)

- **`PMU` (`PD_AON`, HVT)**: 4-state power FSM (`SLEEP`, `OV_WATCH_LP`, `OV_CAPTURE_HP`, `VIDEO_DIRECT_STREAM`), DVFS voltage-ID (`vid[1:0]`) & `vdd_ready`/`cap_energy_ok` handshake, unified `clk_opp` clock gating/division, `cam_xclk` generation, reset sequencing, and LP-DFT clamp/bypass.
- **`CRU` (`PD_AON`, HVT)**: Glitch-free 2-wire asynchronous configuration interface (`cfg_sck`/`cfg_sio`) with CDC bridge, APB-Lite CSR bank (`0x00`–`0x1F`, `CHIP_ID = 0xA1`; the chip stays in `SLEEP` after reset until the host clears `force_sleep`, `SYS_CTRL[4]`), shadow registers updated at each frame start (`cam_vsync` active edge) (`0x06`–`0x0D`), always-on 3A readout cache (`0x11`–`0x17`), and input mux.
- **`OTU` (`PD_CAM_RX`, switchable)**: 4-bit DVP receiver (`otu_dvp_rx`) to internal 16-bit RGB565 AXI4-Stream plus 4-quadrant motion guard (`otu_motion_guard`).
- **`SPU` (`PD_ISP`, switchable)**: Multiplier-free real-time Mini-ISP pipeline — Black Level Correction (BLC), 1x3 horizontal Defective Pixel Correction (DPC), Q2.2 shift-add AWB/AE gain with closed-loop 3A statistics (`spu_3a_stats`), 4-curve piecewise-linear Gamma/Night-Vision tone mapping, and 1x3 horizontal sharpening / FX (sharpen, edge outline, hardware grayscale, night-vision green).
- **`OPU` (`PD_ISP`, switchable)**: 1:1 symmetric 4-bit video packer (`pix_out[3:0]`, `out_valid`, `out_sof`), `uio_oe` isolation control, and built-in hardware color-bar self-test pattern generator.

## How to test

1. **Clock and Reset**: Provide a nominal 24 MHz clock on `clk`, pull `rst_n` low for at least 5 clock cycles, and tie `vdd_ready` (`ui[6]`) and `cap_energy_ok` (`uio[6]`) high when running on a fixed 1.8 V Tiny Tapeout demo board (keep `test_mode` `ui[7] = 0`).
2. **Configuration Read/Write**: Communicate over the 2-wire synchronous-header interface on `uio[4]` (`cfg_sck`, with `f_cfg_sck <= f_clk_opp / 8`) and `uio[5]` (`cfg_sio`). Read address `0x1F` (`CHIP_ID`) to confirm `0xA1`. After writing the configuration, clear `force_sleep` (`SYS_CTRL[4] = 0`) to start.
3. **Self-Test & Direct Video Stream**:
   - Enable `opu_test_pat` (`SYS_CTRL[6] = 1`) to verify the 4-bit video output stream (`uio[3:0]`, `uo[7]` `out_valid`, `uo[6]` `out_sof`) without an external camera.
   - Stream 4-bit RGB565 or Gray8 frames on `ui[3:0]` with `ui[4]` (`cam_href`/`pix_valid`) and `ui[5]` (`cam_vsync`/`frame_sync`) while toggling ISP stages (`ISP_EN`, `0x06`) and hardware split-screen (`split_demo_en`).
4. **Camera Watch-and-Wake Mode**: Connect a 1.8 V 4-bit DVP camera (such as HM01B0), set `ov_mode = 1` and `motion_irq_en = 1` (`0x18[0]`), monitor `uo[0]` (`cam_xclk`) and `uo[3]` (`motion_irq`), and verify automatic wake-up into full ISP streaming when motion exceeds `MOTION_THRESH` (`0x03`).

## External hardware

- **Tiny Tapeout Demo Board** (RP2350 / RP2040 host) for 2-wire configuration, direct 4-bit video stream feeding, and output frame capture.
- **Optional Camera Sensor**: Native 4-bit 1.8 V **HM01B0** (direct connection) or **OV7670** (with 8-to-4 nibble splitting and 1.8 V level shifting) for live `OV_WATCH_LP` / `OV_CAPTURE_HP` demos.
- **Optional External PMIC**: For multi-voltage DVFS experiments using `vid[1:0]` (`uo[2:1]`), `vdd_ready` (`ui[6]`), and `cap_energy_ok` (`uio[6]`).
