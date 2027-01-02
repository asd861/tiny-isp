# `spu` Design Specification

> **Block:** `SPU` top level (power domain `PD_ISP`) · **Status:** RTL simulated in VCS with the UVM environment in `03_dv/spu/uvm`
> Submodule specs: [`spu_in_unpack`](spu_in_unpack.md), [`spu_blc_dpc`](spu_blc_dpc.md), [`spu_wb_gain`](spu_wb_gain.md), [`spu_3a_stats`](spu_3a_stats.md), [`spu_gamma_tone`](spu_gamma_tone.md), [`spu_sharpen_fx`](spu_sharpen_fx.md)

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/spu/spu.v` | Top level of `SPU`: instances and wires only |
| `01_rtl/spu/spu_pipeline/spu_pipeline.v` | First four stages connected: unpack, BLC/DPC, white balance, 3A |
| `01_rtl/spu/spu_gamma_tone/spu_gamma_tone.v` | Tone curve |
| `01_rtl/spu/spu_sharpen_fx/spu_sharpen_fx.v` | Sharpening and effects |
| `03_dv/spu/uvm/` | UVM environment: plan, checklist and results in `doc/` |

### 1. Functional Description

This is the image-processing part of the chip. Pixels from a host or from the camera enter on one side; corrected and enhanced pixels leave on the other side in the same order.

- Function 1: correct the picture (black level, faulty pixels, white balance) and enhance it (tone curve, sharpening, effects).
- Function 2: measure brightness and colour of every frame and adjust the exposure of the next one.
- Function 3: pass the left part of the picture through unchanged when the comparison view is on.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

None.

#### 2.2 Interface Signals

Every port has the same name, width and meaning as the submodule port it connects to.

| Signal | Direction | Width | Connects to |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | `clk_isp` of `pmu`; all submodules |
| `rst_n` | input | 1 | `isp_rst_n` of `pmu`; all submodules |
| `cfg_ov_mode`, `cfg_fmt_gray8`, `cfg_href_pol`, `cfg_vsync_pol`, `cfg_nibble_lsb_first`, `cfg_split_demo_en`, `cfg_en_blc`, `cfg_en_dpc`, `cfg_en_wb`, `cfg_auto_ae_en` | input | 1 each | `spu_pipeline`, from `cru` |
| `cfg_frame_w_div4`, `cfg_frame_h_div4`, `cfg_split_x`, `cfg_ae_target_lo`, `cfg_ae_target_hi` | input | 8 each | `spu_pipeline`, from `cru` |
| `cfg_blc_offset`, `cfg_dpc_thresh` | input | 5 each | `spu_pipeline`, from `cru` |
| `cfg_gain_r`, `cfg_gain_g`, `cfg_gain_b` | input | 4 each | `spu_pipeline`, from `cru` |
| `cfg_en_gamma` | input | 1 | `spu_gamma_tone`, from `cru` |
| `cfg_gamma_sel` | input | 2 | `spu_gamma_tone`, from `cru` |
| `cfg_en_sharp` | input | 1 | `spu_sharpen_fx`, from `cru` |
| `cfg_fx_mode`, `cfg_sharp_k`, `cfg_sharp_coring` | input | 2 each | `spu_sharpen_fx`, from `cru` |
| `direct_pix_in` | input | 4 | `spu_pipeline`, from `cru` (`spu_pix`) |
| `href`, `vsync` | input | 1 each | `spu_pipeline`, from `cru` (`spu_href`, `spu_vsync`) |
| `otu_axis_tdata` | input | 16 | `spu_pipeline`, from `otu` |
| `otu_axis_tuser` | input | 2 | `spu_pipeline`, from `otu` |
| `otu_axis_tvalid`, `otu_axis_tlast` | input | 1 each | `spu_pipeline`, from `otu` |
| `otu_axis_tready` | output | 1 | `spu_pipeline`, to `otu` |
| `m_axis_tdata` | output | 16 | `spu_sharpen_fx`, to `opu_top` |
| `m_axis_tuser` | output | 2 | `spu_sharpen_fx`, to `opu_top` |
| `m_axis_tvalid`, `m_axis_tlast` | output | 1 each | `spu_sharpen_fx`, to `opu_top` |
| `m_axis_tready` | input | 1 | `spu_sharpen_fx`, from `opu_top` |
| `opu_frame_done` | input | 1 | `spu_pipeline`, from `opu_top` |
| `stats_done` | output | 1 | `spu_pipeline`, to `cru` and `pmu` |
| `ae_mean`, `clip_hi`, `clip_lo`, `awb_r_mean`, `awb_g_mean`, `awb_b_mean` | output | 8 each | `spu_pipeline`, to `cru` |
| `ae_delta` | output | 4 (signed) | `spu_pipeline`, to `cru` |

### 3. Input Data Layout

- Direct video and camera video: see `spu_in_unpack` section 3.
- Settings are levels from `cru`; each stage takes them over at its own first pixel of a frame.

### 4. Output Data Layout

- One RGB565 pixel per transfer, AXI4-Stream Video, same order as the input: see `spu_sharpen_fx` section 4.
- Measurements with `stats_done`: see `spu_3a_stats` section 4.

### 5. Computation Process

- **No logic at this level**: only module instances and wires.

```mermaid
flowchart LR
    IN["direct pins / otu_axis"] --> P["spu_pipeline<br/>unpack, BLC/DPC, WB, 3A"]
    P -->|"lin_* (linear video)"| G["spu_gamma_tone"]
    G -->|"gam_*"| S["spu_sharpen_fx"]
    S --> OUT["m_axis to opu_top"]
    DONE["opu_frame_done"] --> P
    P --> ST["stats_done, measurements"]
```

- `lin_*` is the white-balance output. The 3A block inside `spu_pipeline` watches the same transfers, so the measurement is taken before the tone curve, as required.
- Latency with continuous input and no pause: 7 clocks from the acceptance of a pixel to its earliest delivery (unpack 1, BLC/DPC 2, white balance 1, tone curve 1, sharpening 2). BLC/DPC and sharpening wait for the right neighbour, so gaps in the input add to this.

#### 5.1 Rule for Direct Video

The direct input cannot be paused. With continuous input, `m_axis` must therefore take **one pixel every 4 clocks (RGB565) or every 2 clocks (Gray8) on average, without any extra clock per pixel**. `opu_stream_pack` fulfils this, because it accepts the next pixel in the clock in which it sends the last piece of the current one. A consumer that pauses one extra clock per pixel overflows `spu_in_unpack` after a few dozen pixels. Confirmed in simulation (testplan TP_033).

#### 5.2 Open Points

- `spu_gamma_tone` and `spu_sharpen_fx` use a synchronous reset, the other stages an asynchronous one. `pmu` gives one `clk_isp` edge during every reset, so both work; a common style is still preferred.
- A protocol error stops `spu_in_unpack` until the next reset, and no status bit tells the host.
- In direct mode, data that arrives after a reset but before the next `vsync` counts as such an error. A soft reset while the host is still sending therefore stops the SPU again at once: the host must stop sending first, write `soft_rst`, wait for `sys_active` = 1 and restart with a new frame. Ignoring data until the first `vsync` would remove this trap; to be decided with the owner of `spu_in_unpack`.
