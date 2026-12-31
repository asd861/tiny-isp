# `pmu_clk_gen` Design Specification

> **Block:** `PMU` (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/pmu/pmu_clk_gen/pmu_clk_gen.v` | Clock speed, clock switching, camera clock and reset synchronizer, submodule of `PMU` |
| `01_rtl/common/clk_gate.v` | Clock-gate wrapper, used three times |
| `03_dv/pmu/pmu_clk_gen/` | `tb_pmu_clk_gen.sv` (min and max sets), `run_vcs.sh` (`CELLS=1` uses the library cell) |

### 1. Functional Description

The chip gets one clock from outside. This block makes the clocks of all parts of the chip from it, at the speed that is currently wanted, and stops the clock of a part that is not in use.

- Function 1: slow the chip clock down to one of four speeds, without disturbing any part.
- Function 2: switch the clocks of the camera part and of the image part on and off.
- Function 3: make a steady clock for the external camera.
- Function 4: release the reset of the chip in step with the clock.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

None.

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| clk | input | 1 | Chip clock from the pin, 24 MHz |
| rst_n | input | 1 | Reset pin, active-low, asynchronous |
| cur_opp | input | 2 | Speed level, from `pmu_fsm` (changes with `clk_opp`) |
| otu_clk_en | input | 1 | `clk_en` of the camera part, from `pmu_pwr_seq` (changes with `clk_opp`) |
| isp_clk_en | input | 1 | `clk_en` of the image part, from `pmu_pwr_seq` (changes with `clk_opp`) |
| otu_req | input | 1 | From `pmu_fsm`: the camera part is wanted |
| cfg_cam_xclk_en | input | 1 | From `reglist`: enable the camera clock |
| cfg_cam_xclk_sel | input | 1 | From `reglist`: 0 = 3 MHz, 1 = 12 MHz; changes only while the camera clock is off |
| clk_opp | output | 1 | Clock of `CRU` and `PMU`, never stopped after reset |
| clk_otu | output | 1 | Clock of `OTU` |
| clk_isp | output | 1 | Clock of `SPU` and `OPU` |
| cam_xclk | output | 1 | Camera clock, to pin `uo_out[0]` |
| rst_sync_n | output | 1 | Synchronized reset, for every flop of `CRU` and `PMU` |

### 3. Input Data Layout

- All inputs except `clk` and `rst_n` are levels from flops on `clk_opp`. They are used without synchronizers, because every `clk_opp` edge is also an edge of `clk`.

### 4. Output Data Layout

- `clk_opp`, `clk_otu` and `clk_isp` are `clk` with some pulses left out. Every pulse that passes is a complete high phase of `clk`; there are no shorter or longer pulses. The duty cycle is not 50 %, so **logic on these clocks may use only the rising edge**.
- Every edge of `clk_otu` and `clk_isp` is also an edge of `clk_opp`, so signals between these clocks need no synchronizers.
- `cam_xclk` comes straight from a flop: `clk` / 8 = 3 MHz or `clk` / 2 = 12 MHz, 50 % duty cycle, independent of the speed level.

```text
clk         : _|~|_|~|_|~|_|~|_|~|_|~|_|~|_|~|_
OPP3 (all)  : _|~|_|~|_|~|_|~|_|~|_|~|_|~|_|~|_
OPP2 (1/2)  : _|~|_____|~|_____|~|_____|~|_____
OPP1 (1/4)  : _|~|_____________|~|_____________
OPP0 (1/8)  : _|~|_____________________________
cam_xclk 12 : _|~~~|___|~~~|___|~~~|___|~~~|___
cam_xclk 3  : _|~~~~~~~~~~~~~~~|_______________
```

### 5. Computation Process

No arithmetic and no pipeline.

#### 5.1 Reset Synchronizer

Two flops on `clk` with asynchronous reset `rst_n`; the first takes the constant 1, the second drives `rst_sync_n`. Reset is active at once; it is released at the second `clk` edge after `rst_n` = 1. All other flops of this block use `rst_sync_n`.

#### 5.2 Speed

- `div_cnt`: 3 bits, adds 1 at every `clk` edge, wraps from 7 to 0; reset value 1.
- `pulse_en` is decided from the values before a `clk` edge; the edge passes to `clk_opp` only if `pulse_en` = 1:

| `cur_opp` | `pulse_en` |
| :---: | :---- |
| `11` | 1 |
| `10` | `div_cnt[0]` = 0 |
| `01` | `div_cnt[1:0]` = 0 |
| `00` | `div_cnt` = 0 |

- During reset no edge passes (`cur_opp` = 0, `div_cnt` = 1). The first `clk_opp` edge is the eighth `clk` edge after the edge that releases `rst_sync_n`, so all flops see a clean release.
- After a change of `cur_opp`, the distance to the next edge is at least one `clk` period and at most the period of the new level.

#### 5.3 Clock Gates

| Output | Enable |
| :---- | :---- |
| `clk_opp` | `pulse_en` |
| `clk_otu` | `pulse_en` AND `otu_clk_en` |
| `clk_isp` | `pulse_en` AND `isp_clk_en` |

- All three gates are fed by `clk` directly, not one after the other.
- No extra delay: if `otu_clk_en` changes at one `clk_opp` edge, the next `clk_opp` edge is the first one with the new setting. With `pmu_pwr_seq` this gives exactly one clock edge to the domain between clock start and reset release, and one between reset and clock stop.
- `clk_gate` (ports `clk`, `en`, `te`, `gclk`): the edge passes if `en` or `te` was 1 before it. The enable is held by a latch that is open while `clk` is low, so changes of `en` during the high phase have no effect. With the macro `SKY130_CELLS` it is the library cell `sky130_fd_sc_hd__sdlclkp_1` (`CLK`, `GATE` = `en`, `SCE` = `te`, `GCLK`), otherwise an equivalent model. `te` is the test input, tied to 0 until DFT is added.

#### 5.4 Camera Clock

- `cam_xclk` changes only at a `clk` edge with `cam_tick` = 1 before it: `cam_tick` = (`cfg_cam_xclk_sel` = 1) OR (`div_cnt[1:0]` = 3). At such an edge: if `otu_req` = 1 and `cfg_cam_xclk_en` = 1, `cam_xclk` inverts; otherwise it becomes 0. At all other edges it holds.
- Every high phase therefore lasts exactly 4 `clk` periods (3 MHz) or 1 `clk` period (12 MHz), also the last one before a stop. Only a chip reset can cut a high phase.
- With 3 MHz the clock starts and stops up to 4 `clk` periods after the request.
- It stops as soon as the camera part is no longer wanted, before the power-down of that part is finished. With automatic speed, the last edges of the camera's own clock are then over before `pmu_fsm` listens to `wake_irq` on the shared pin (limits: `pmu.md` section 6).
- The camera has no clock in `SLEEP`. Cameras that need a clock for their setup must be set up in `OV_WATCH_LP`.

### 6. Rules for the Neighbours

- The host keeps `cfg_sck` at or below 1/8 of the slowest `clk_opp` in use.
- `cam_pclk` is at most 1/5 of the slowest `clk_opp` used while the camera runs (1.2 MHz at OPP1). HM01B0 with 4-bit output and its largest divider gives `cam_pclk` = `cam_xclk` / 4: 0.75 MHz at 3 MHz, which fits OPP1 to OPP3 (right after a wake-up the chip still runs at OPP0 for a moment, a ratio of only 4, but the first frame is discarded anyway); 3 MHz at 12 MHz, which needs the level fixed at OPP3.
- `cur_opp` is 0 during reset (`pmu_fsm`), so no clock runs in reset.
- The false-wake argument of section 5.4 needs a camera whose own clock stops with `cam_xclk`. With 3 MHz and the level fixed at OPP3 the margin is gone, because the last edge may come in the clock in which the camera part reports off; this combination should not be used together with `cfg_wake_irq_en`.
- `cfg_cam_xclk_sel` changes only in `SLEEP`, like all of `CAM_IF_CFG`.

For synthesis and timing:

- Synthesis must define `SKY130_CELLS`; the netlist must contain no latches outside the clock-gate cells.
- The three clock trees are balanced together. `div_cnt`, `cam_xclk` and the gate enables run at 24 MHz at every level, also when the voltage is lowered.
- In direct video mode, the host sends one 4-bit piece per `clk_opp` edge and does not change the speed level while sending.

### 7. Reset and Size

- Reset values: `rst_sync_n` 0, `div_cnt` 1, `cam_xclk` 0.
- Expected size: 6 flops (reset 2, `div_cnt` 3, `cam_xclk` 1) and 3 clock gates.
