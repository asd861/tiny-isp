# `pmu` Design Specification

> **Block:** `PMU` top level (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS
> Submodule specs: [`pmu_fsm`](pmu_fsm/pmu_fsm.md), [`pmu_pwr_seq`](pmu_pwr_seq/pmu_pwr_seq.md), [`pmu_clk_gen`](pmu_clk_gen/pmu_clk_gen.md)

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/pmu/pmu.v` | Top level of `PMU`: instances and wires only |
| `01_rtl/pmu/pmu_fsm/pmu_fsm.v` | Operating states, speed and voltage level |
| `01_rtl/pmu/pmu_pwr_seq/pmu_pwr_seq.v` | Power-up and power-down sequence, used twice (`u_seq_otu`, `u_seq_isp`) |
| `01_rtl/pmu/pmu_clk_gen/pmu_clk_gen.v` | Clocks and reset synchronizer |
| `01_rtl/common/sync_2ff.v`, `01_rtl/common/clk_gate.v` | Synchronizer and clock gate |
| `03_dv/pmu/top/` | VCS testbench: `PMU` alone and `PMU` + `CRU`; `check_no_glue.py` |

### 1. Functional Description

This is the energy manager of the chip. It decides which parts of the chip are on and how fast they run, and it makes the clocks, resets and power signals that put this decision into effect.

- Function 1: operating state of the chip (sleep, watch, capture, direct video).
- Function 2: safe switching of the camera part and of the image part.
- Function 3: clocks and reset for the whole chip, and the clock for the camera.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `WATCH_SCALE_W` | `20` | Passed to `pmu_fsm` |
| `VDD_SETTLE_W` | `8` | Passed to `pmu_fsm` |
| `QUIET_FRAMES` | `16` | Passed to `pmu_fsm` |
| `PWR_WAIT` | `15` | Passed to both `pmu_pwr_seq` |

#### 2.2 Interface Signals

| Signal | Direction | Width | Connects to |
| :---- | :---- | :---- | :---- |
| `clk`, `rst_n` | input | 1 each | Pins; only `pmu_clk_gen` uses them |
| `cfg_ov_mode`, `cfg_force_sleep`, `cfg_force_stream`, `cfg_auto_wake_en`, `cfg_wake_irq_en`, `cfg_dvfs_auto_en` | input | 1 each | `pmu_fsm` |
| `cfg_watch_period_cfg` | input | 5 | `pmu_fsm` |
| `cfg_force_opp_sel` | input | 2 | `pmu_fsm` |
| `cfg_cam_xclk_en`, `cfg_cam_xclk_sel` | input | 1 each | `pmu_clk_gen` |
| `soft_rst_pulse` | input | 1 | `pmu_fsm` and both `pmu_pwr_seq` |
| `frame_start`, `motion_hit`, `stats_done` | input | 1 each | `pmu_fsm` |
| `vdd_ready`, `cap_energy_ok`, `wake_irq` | input | 1 each | Pins, `pmu_fsm` |
| `cur_state`, `cur_vid` | output | 2 each | `pmu_fsm`; to `CRU`, `cur_vid` also to pins |
| `vdd_ready_sync`, `cap_ok_sync` | output | 1 each | `pmu_fsm`; to `CRU` |
| `clk_opp` | output | 1 | `pmu_clk_gen`; clock of `CRU`, also used inside `PMU` |
| `rst_sync_n` | output | 1 | `pmu_clk_gen`; reset of `CRU`, also used inside `PMU` |
| `clk_otu`, `clk_isp` | output | 1 each | `pmu_clk_gen`; clocks of the two switched parts |
| `cam_xclk` | output | 1 | `pmu_clk_gen`; pin |
| `otu_pwr_en`, `otu_rst_n`, `otu_iso_en` | output | 1 each | `u_seq_otu`: `pwr_en`, `dom_rst_n`, `iso_en` |
| `isp_pwr_en`, `isp_rst_n`, `isp_iso_en` | output | 1 each | `u_seq_isp`: `pwr_en`, `dom_rst_n`, `iso_en` |
| `sys_active` | output | 1 | `u_seq_isp`: `on`; pin. 1 = the image part is ready. It does not tell that the final speed is reached (section 6) |

### 3. Input Data Layout

See the submodule specs. All settings and events come from flops on `clk_opp` or on a domain clock derived from the same source; the three pins `vdd_ready`, `cap_energy_ok` and `wake_irq` are asynchronous.

### 4. Output Data Layout

Steady values in each operating state (automatic speed):

| Signal | `SLEEP` | `OV_WATCH_LP` | `OV_CAPTURE_HP` | `VIDEO_DIRECT_STREAM` |
| :---- | :---: | :---: | :---: | :---: |
| `cur_state` | `00` | `01` | `10` | `11` |
| `cur_vid` | 0 | 1 | 3 | 3 |
| `clk_opp` | 3 MHz | 6 MHz | 24 MHz | 24 MHz |
| `clk_otu` | off | 6 MHz | 24 MHz | off |
| `clk_isp` | off | off | 24 MHz | 24 MHz |
| `cam_xclk` (if enabled) | off | 3 or 12 MHz | 3 or 12 MHz | off |
| `otu_pwr_en`, `otu_rst_n`, `otu_iso_en` | 0, 0, 1 | 1, 1, 0 | 1, 1, 0 | 0, 0, 1 |
| `isp_pwr_en`, `isp_rst_n`, `isp_iso_en` | 0, 0, 1 | 0, 0, 1 | 1, 1, 0 | 1, 1, 0 |
| `sys_active` | 0 | 0 | 1 | 1 |

### 5. Computation Process

- **No logic at this level**: `pmu.v` contains only module instances and wires. No gates, no flops, no `assign`, no constants tied to ports.
- Internal connections:

| From | Signal | To |
| :---- | :---- | :---- |
| `pmu_clk_gen` | `clk_opp`, `rst_sync_n` | `clk` and `rst_n` of `pmu_fsm` and both `pmu_pwr_seq` |
| `pmu_fsm` | `cur_opp` | `pmu_clk_gen` |
| `pmu_fsm` | `otu_req` | `u_seq_otu` (`req`), `pmu_clk_gen` |
| `pmu_fsm` | `isp_req` | `u_seq_isp` (`req`) |
| `u_seq_otu` | `clk_en` as `otu_clk_en` | `pmu_clk_gen` |
| `u_seq_isp` | `clk_en` as `isp_clk_en` | `pmu_clk_gen` |
| `u_seq_otu` | `on`, `off` as `otu_on`, `otu_off` | `pmu_fsm` |
| `u_seq_isp` | `on` as `sys_active`, `off` as `isp_off` | `pmu_fsm` (`isp_on`, `isp_off`) |

```mermaid
flowchart LR
    CFG["settings, events, pins"] --> FSM["pmu_fsm"]
    FSM -->|"otu_req"| SO["pmu_pwr_seq (OTU)"]
    FSM -->|"isp_req"| SI["pmu_pwr_seq (ISP)"]
    SO -->|"on, off"| FSM
    SI -->|"on, off"| FSM
    FSM -->|"cur_opp, otu_req"| CK["pmu_clk_gen"]
    SO -->|"clk_en"| CK
    SI -->|"clk_en"| CK
    CK -->|"clk_opp, rst_sync_n"| FSM
    CK --> OUT["clk_opp, clk_otu, clk_isp, cam_xclk, rst_sync_n"]
    SO --> PO["otu_pwr_en, otu_rst_n, otu_iso_en"]
    SI --> PI["isp_pwr_en, isp_rst_n, isp_iso_en, sys_active"]
```

- Size: the sum of the submodules, 52 + 8 + 8 + 6 = 74 flops and 3 clock gates. Trial synthesis (Genus, `sky130_fd_sc_hd`, `ss_100C_1v60`, no scan, clock tree or power switches) gives the same numbers and about 3,460 µm².

### 6. Use by the Host and Known Limits

- **Direct video:** fix the level at OPP3 in `SLEEP`, wait at least 2^`VDD_SETTLE_W` slow clocks (about 100 µs) for the new speed, clear `force_sleep`, wait for `sys_active` = 1, then send one 4-bit piece per `clk` period. At lower levels the host cannot know which `clk` edges are used, so they are not suitable for direct video.
- The host cannot read `cur_opp`; `cur_vid` in `PMU_STATUS` changes already at the request.
- **`wake_irq` on the shared pin:** a late edge of the camera's pixel clock can look like a wake-up. With automatic speed there is no false wake for camera delays up to 120 ns. With a fixed OPP2 or OPP3 the margin is only a few ns to about 60 ns, so wake-up by pin should not be combined with a camera on this pin at these levels; use the timer instead.
- `wake_irq` works only if the shared pin is low in `SLEEP` before the edge.
- `vdd_ready` must fall within 2^`VDD_SETTLE_W` clocks after a new voltage request, or it is taken as the answer to it.
