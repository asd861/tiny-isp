# `otu_dvp_rx` Design Specification

[OTU 接线与集成条件](otu.md)

> **Interface** — The receiver keeps all 13 ports in the [upstream interface](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/software/submodules/otu_dvp_rx/spec.md#2-parameters-and-interface-signals) and appends `cfg_frame_w_div4[7:0]` for line-end generation. It shares the existing CRU width setting with the motion guard. System integration still needs to confirm the maximum downstream stall duration.

### File List

| File | Description |
| :---- | :---- |
| [otu_dvp_rx.v](../../01_rtl/otu/otu_dvp_rx/otu_dvp_rx.v) | Camera receiver in the OTU front end |
| [dvp_rx.py](../../../software/submodules/otu_dvp_rx/dvp_rx.py) | Reference decoder for complete valid captures |
| [Software interface](../../../software/submodules/otu_dvp_rx/spec.md) | Input tuple definition, CLI and trace format |
| [Verification directory](../../03_dv/otu/otu_dvp_rx/) | Hardware verification files |

### 1. Functional Description

- The receiver takes four camera data bits at a time and joins them into complete pixels.
- Color and grayscale inputs share a single output format. Each pixel carries markers for the beginning of the picture and the end of a row.
- One complete pixel can wait for the next processing block. If another complete pixel arrives before that space becomes available, the receiver preserves the waiting pixel and discards new data until the next frame synchronization signal. There is no separate loss indication.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| None | — | Format, width and interface polarity are runtime inputs. |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | Camera domain instance of the internal clock `clk_opp`. |
| `rst_n` | input | 1 | Asynchronous active-low reset. Integrator provides synchronized release to this clock. |
| `pix_in` | input | 4 | Camera nibble. |
| `cam_href` | input | 1 | Camera data qualifier. Inactive gaps pause assembly. |
| `cam_vsync` | input | 1 | Frame sync. Must be active on at least one selected sample before the first pixel. |
| `cam_pclk` | input | 1 | Camera pixel clock observed as a data input. |
| `cfg_cam_if` | input | 5 | `CAM_IF_CFG[4:0]`. Bit 0 enables PCLK sampling. Bit 1 selects falling edges. Bits 2 and 3 make HREF and VSYNC active-low. Bit 4 selects low nibble first. |
| `cfg_fmt_gray8` | input | 1 | `SYS_CTRL[1]`. Set for Gray8, clear for RGB565. |
| `m_axis_tdata` | output | 16 | RGB565 pixel. |
| `m_axis_tvalid` | output | 1 | Registered output contains one complete pixel. |
| `m_axis_tready` | input | 1 | Downstream accepts the current beat at the next rising edge when valid. |
| `m_axis_tuser` | output | 2 | Bit 0 marks the first pixel of a frame. Bit 1 is zero. |
| `m_axis_tlast` | output | 1 | Final pixel of this row. |
| `cfg_frame_w_div4` | input | 8 | Driven by CRU `FRAME_W_DIV4` at `0x04`. Values 1 to 255 select 4 to 1020 pixels per row. The reset value `0x28` selects 160 pixels. |

Keep configuration fixed while the domain operates. The host changes these registers in SLEEP as specified in the [register map](../../../../docs/register_map.md). The receiver does not check frame height or schedule the power domains.

### 3. Input Data Layout

In camera mode, [CRU](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/hardware/00_spec/cru/cru.md) forwards `otu_pix`, `otu_href`, `otu_vsync` and `otu_pclk` to `pix_in`, `cam_href`, `cam_vsync` and `cam_pclk`, respectively. The system packs the five camera configuration bits as shown in the [top-level mapping](otu.md#3-input-data-layout). The receiver applies the polarities. In direct mode, CRU drives the camera path to zero. With active-low controls the system must keep the unselected receiver powered down or in reset. Pixels arrive in row order. The following examples show each nibble on one selected camera sample.

```text
Payload            high first   low first    valid samples
RGB565 0xF800      F 8 0 0      0 0 8 F          4
Gray8  0xAB        A B          B A              2
```

The [input multiplexer specification](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/hardware/00_spec/cru/in_mux/in_mux.md#3-input-data-layout) and [system timing requirements](../../../full_info.md) place these limits on the video source, measured in `clk_opp` periods.

- VSYNC must remain active for at least 2 clocks and inactive for at least 2 clocks. The active interval must include a selected sample.
- The source must allow at least 96 `clk_opp` cycles between sampling the previous frame's final valid nibble and the next active VSYNC edge. The VSYNC edge is measured at the pin, before the receiver's synchronization delay.
- With PCLK sampling enabled, the selected camera edges must be at least 5 clocks apart.

These timing limits apply at the input. The RTL has no period or blanking monitor.

A legal frame begins with sampled VSYNC while HREF is inactive, followed by the configured number of pixels on each row. With `cfg_cam_if[0]=0` every rising edge of `clk` is a sample. In the chip's direct video mode the input multiplexer bypasses this receiver entirely. Sampled VSYNC has priority over HREF, resets the column and partial word, and arms the next frame. After reset or loss, input data are ignored until sampled VSYNC. The Python verifier rejects malformed captures while the hardware uses this resynchronization behavior.

### 4. Output Data Layout

```text
TDATA  [15:11] R5 | [10:5] G6 | [4:0] B5
TUSER  [1]     0  | [0]   SOF
TLAST  [0]     EOL
```

For Gray8, TDATA equals `{Y[7:3], Y[7:2], Y[7:3]}`. A transfer occurs at a rising clock edge with both TVALID and TREADY high. Payload and markers remain stable during a stall, even across VSYNC. Reset clears all pending data. The first complete pixel after sampled VSYNC carries SOF. TLAST is generated from the configured width, never from a pause in HREF.

**Recovery from a blocked output.** A full output register can drain and refill on the same clock. When a new pixel completes with the register full and TREADY low, the pending transaction remains untouched. The receiver discards the new pixel and subsequent input until sampled VSYNC. It has no separate error output. This can leave a partial frame downstream. The [SPU input stage](../spu/spu_in_unpack.md) latches `stream_fault` on misplaced markers following a truncated frame. Once latched, the system must reset the video path to restore readiness. During camera-only watch mode the local consumer must provide readiness independently of the powered-down ISP. Neither recovery in downstream logic nor PMU sequencing is part of this module.

### 5. Computation Process

```text
cam_pclk XOR polarity -> S0 sampler -> S1 sample -> edge detector ---+
VSYNC, HREF, PIX[3:0] -> S0 delay   -> S1 delay --------------------+-> S2 assembler -> S3 valid/data slot -> AXI
synchronous input ---------------------------------------- bypass --+                      | ready
```

- **S0 — Capture.** Sample normalized PCLK and the six camera pins on the internal clock. The selected edge becomes a rising edge for either polarity. The normalized clock registers reset to zero, corresponding to an initially inactive PCLK.
- **S1 — Alignment.** Delay controls and data by the same two registers as the clock indication. Compare synchronized PCLK with a one-cycle history. A transition sampled at edge `t` qualifies the accompanying pins at edge `t+2`. With PCLK disabled both stages are bypassed. This digital alignment model requires separate physical verification of the camera bus stability window and clock crossing.
- **S2 — Assembly.** A two-bit phase tracks accepted nibbles. A 12-bit history retains up to three previous nibbles. On phase 1 for gray or 3 for color, combinational wiring combines the current nibble with the history in the selected order. The gray path takes the upper six bits and uses the upper five of these for red and blue.
- **S3 — Registered output.** A complete word loads the available slot on the same edge that processes its final nibble. There is no extra pipeline register between S2 completion and S3 loading. The next transfer is possible one internal clock later. Advance the column on slot load, wrap after `4 * cfg_frame_w_div4 - 1` and hold all offered data until a transfer. The multiplication by four is fixed wiring. If the slot is blocked at completion, follow the recovery rule above.
