# `cru` Design Specification

> **Block:** `CRU` top level (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS
> Submodule specs: [`cfg_if`](csr/cfg_if/cfg_if.md), [`cdc_bridge`](csr/cdc_bridge/cdc_bridge.md), [`reglist`](csr/reglist/reglist.md), [`in_mux`](in_mux/in_mux.md)

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/cru/cru.v` | Top level of `CRU`: instances and wires only |
| `01_rtl/cru/csr/cfg_if/cfg_if.v` | Two-wire serial interface |
| `01_rtl/cru/csr/cdc_bridge/cdc_bridge.v` | Clock crossing and register access |
| `01_rtl/cru/csr/reglist/reglist.v` | Registers |
| `01_rtl/cru/in_mux/in_mux.v` | Video input routing and frame start |
| `01_rtl/common/sync_2ff.v` | Two-flop synchronizer |
| `03_dv/cru/top/` | `tb_cru.sv` (min and max sets), `check_no_glue.py`, `run_vcs.sh` |

### 1. Functional Description

This is the always-on control part of the chip. The host configures the chip and reads its status through it, and the incoming video passes through it on the way to the selected processing part.

- Function 1: configuration path from the two host wires to the settings of all blocks.
- Function 2: video path from the input pins to the camera receiver or to the image pipeline.
- Function 3: status, measurements and interrupt back to the host.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `CHIP_ID` | `8'hA1` | Passed to `reglist` |

#### 2.2 Interface Signals

Every port has the same name, width and meaning as the submodule port it connects to.

| Signal | Direction | Width | Connects to |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | `clk_opp`: `cdc_bridge`, `reglist`, `in_mux` |
| `rst_n` | input | 1 | All submodules; held for at least two `clk` periods, released with `cfg_sck` low |
| `cfg_sck`, `sio_in` | input | 1 each | `cfg_if` |
| `sio_out`, `sio_oe` | output | 1 each | `cfg_if` |
| `pix_in` | input | 4 | `in_mux` |
| `href`, `vsync`, `cam_pclk` | input | 1 each | `in_mux` |
| `otu_pix` | output | 4 | `in_mux` |
| `otu_href`, `otu_vsync`, `otu_pclk` | output | 1 each | `in_mux` |
| `spu_pix` | output | 4 | `in_mux` |
| `spu_href`, `spu_vsync` | output | 1 each | `in_mux` |
| `frame_start` | output | 1 | `in_mux`; also used by `reglist` |
| `motion_hit`, `stats_done` | input | 1 each | `reglist` |
| `ae_mean`, `clip_hi`, `clip_lo`, `awb_r_mean`, `awb_g_mean`, `awb_b_mean` | input | 8 each | `reglist` |
| `ae_delta` | input | 4 | `reglist` |
| `cur_state`, `cur_vid` | input | 2 each | `reglist` |
| `vdd_ready_sync`, `cap_ok_sync` | input | 1 each | `reglist` |
| `soft_rst_pulse`, `motion_irq` | output | 1 each | `reglist` |
| `cfg_ov_mode`, `cfg_fmt_gray8`, `cfg_auto_wake_en`, `cfg_force_stream`, `cfg_force_sleep`, `cfg_auto_ae_en`, `cfg_opu_test_pat`, `cfg_dvfs_auto_en`, `cfg_pclk_en`, `cfg_pclk_pol`, `cfg_href_pol`, `cfg_vsync_pol`, `cfg_nibble_lsb_first`, `cfg_wake_irq_en`, `cfg_cam_xclk_en`, `cfg_cam_xclk_sel`, `cfg_en_blc`, `cfg_en_dpc`, `cfg_en_wb`, `cfg_en_gamma`, `cfg_en_sharp`, `cfg_split_demo_en` | output | 1 each | Settings from `reglist` |
| `cfg_force_opp_sel`, `cfg_fx_mode`, `cfg_gamma_sel`, `cfg_sharp_k`, `cfg_sharp_coring` | output | 2 each | Settings from `reglist` |
| `cfg_gain_r`, `cfg_gain_g`, `cfg_gain_b` | output | 4 each | Settings from `reglist` |
| `cfg_watch_period_cfg`, `cfg_blc_offset`, `cfg_dpc_thresh` | output | 5 each | Settings from `reglist` |
| `cfg_motion_thresh`, `cfg_frame_w_div4`, `cfg_frame_h_div4`, `cfg_split_x`, `cfg_ae_target_lo`, `cfg_ae_target_hi` | output | 8 each | Settings from `reglist` |

### 3. Input Data Layout

- Host frames on `cfg_sck` / `sio_in`: see `cfg_if`.
- Video on `pix_in`, `href`, `vsync`, `cam_pclk`: see `in_mux`.
- Events, measurements and status: see `reglist`.

### 4. Output Data Layout

- Read data on `sio_out` / `sio_oe`: see `cfg_if`.
- Video to `OTU` and `SPU`: see `in_mux`.
- Settings, soft reset and interrupt: see `reglist`.

### 5. Computation Process

- **No logic at this level**: `cru.v` contains only module instances and wires. No gates, no flops, no `assign` with an expression, no constants tied to ports.
- Internal connections:

| From | Signal | To |
| :---- | :---- | :---- |
| `cfg_if` | `wr_req_tog`, `rd_req_tog`, `req_addr`, `req_wdata` | `cdc_bridge` |
| `cdc_bridge` | `rd_data` | `cfg_if` |
| `cdc_bridge` | `psel`, `penable`, `pwrite`, `paddr`, `pwdata` | `reglist` |
| `reglist` | `prdata` | `cdc_bridge` |
| `in_mux` | `frame_start` (also a port) | `reglist` |
| `reglist` | `cfg_ov_mode`, `cfg_vsync_pol` (also ports) | `in_mux` |

```mermaid
flowchart LR
    HOST["cfg_sck, sio"] <--> IF["cfg_if"]
    IF -->|"toggles, address, data"| BR["cdc_bridge"]
    BR -->|"rd_data"| IF
    BR <-->|"APB-Lite"| RL["reglist"]
    RL --> CFG["cfg_*, soft_rst_pulse, motion_irq"]
    ST["events, measurements, status"] --> RL
    PIN["pix_in, href, vsync, cam_pclk"] --> MX["in_mux"]
    MX -->|"frame_start"| RL
    RL -->|"ov_mode, vsync_pol"| MX
    MX --> OTU["otu_*"]
    MX --> SPU["spu_*"]
```

- Size: the sum of the submodules, 210 + 24 + 31 + 9 = 274 flops. Trial synthesis (Genus, `sky130_fd_sc_hd`, `ss_100C_1v60`, no scan, clock tree or power gating) gives 274 flops, no latches, about 10,150 µm².
