# `pmu_fsm` Design Specification

> **Block:** `PMU` (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/pmu/pmu_fsm/pmu_fsm.v` | Operating-state machine of the chip, submodule of `PMU` |
| `01_rtl/common/sync_2ff.v` | Two-flop synchronizer, used three times |
| `03_dv/pmu/pmu_fsm/` | `tb_pmu_fsm.sv` (min and max sets), `run_vcs.sh` |

### 1. Functional Description

This block decides what the chip is doing: sleeping, watching for motion with the camera, processing camera video, or processing video from a host. From that it decides which parts of the chip need power and how fast the chip should run.

- Function 1: choose the operating state from the host settings and from events.
- Function 2: ask for power for the camera part and the image part.
- Function 3: choose the speed and voltage level, and change them in a safe order.

It does not switch power, clocks or resets itself; `pmu_pwr_seq` and `pmu_clk_gen` do.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `WATCH_SCALE_W` | `20` | One step of `cfg_watch_period_cfg` is 2^20 clocks (0.35 s at 3 MHz) |
| `VDD_SETTLE_W` | `8` | Minimum wait after a voltage request: 2^8 clocks |
| `QUIET_FRAMES` | `16` | Frames without motion before leaving `OV_CAPTURE_HP` (4 to 31) |

Tests may use smaller values; the logic must work for `WATCH_SCALE_W` ≥ 2 and `VDD_SETTLE_W` ≥ 2.

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| clk | input | 1 | `clk_opp`; runs in every state |
| rst_n | input | 1 | Active-low asynchronous reset |
| cfg_ov_mode | input | 1 | 1 = camera, 0 = direct video; read only in `SLEEP` |
| cfg_force_sleep | input | 1 | 1 = go to `SLEEP` and stay |
| cfg_force_stream | input | 1 | Camera mode: 1 = process all frames without waiting for motion |
| cfg_auto_wake_en | input | 1 | 1 = wake by timer |
| cfg_wake_irq_en | input | 1 | 1 = wake by the `wake_irq` pin |
| cfg_watch_period_cfg | input | 5 | Sleep time between two watch periods |
| cfg_dvfs_auto_en | input | 1 | 1 = speed follows the state, 0 = `cfg_force_opp_sel` in every state |
| cfg_force_opp_sel | input | 2 | Fixed speed level |
| soft_rst_pulse | input | 1 | From `reglist`; here it only clears `frame_busy` |
| frame_start | input | 1 | New-frame pulse, from `CRU` |
| motion_hit | input | 1 | Motion pulse, from `OTU` |
| stats_done | input | 1 | Frame completely processed, from `SPU` |
| vdd_ready | input | 1 | Pin, asynchronous: supply has reached the requested voltage |
| cap_energy_ok | input | 1 | Pin, asynchronous: enough energy for the fast levels |
| wake_irq | input | 1 | Pin, asynchronous: external wake-up |
| otu_on, isp_on | input | 1 each | From `pmu_pwr_seq`: 1 = domain ready for use |
| otu_off, isp_off | input | 1 each | From `pmu_pwr_seq`: 1 = domain completely off |
| otu_req, isp_req | output | 1 each | Power request to `pmu_pwr_seq` |
| cur_state | output | 2 | Operating state |
| cur_vid | output | 2 | Voltage request, to pins and `reglist` |
| cur_opp | output | 2 | Speed level, to `pmu_clk_gen` |
| vdd_ready_sync, cap_ok_sync | output | 1 each | Synchronized pins, to `reglist` |

### 3. Input Data Layout

- Settings are levels. `frame_start`, `motion_hit`, `stats_done` and `soft_rst_pulse` are one-clock pulses. All are synchronous to `clk`.
- The three pins are asynchronous and pass through `sync_2ff`. A third flop after the synchronizer of `wake_irq` detects its rising edge.
- `wake_irq` shares its pin with the camera clock. Its edges count only in `SLEEP` with `all_off` = 1 (section 6.1); all others are lost.

### 4. Output Data Layout

- `cur_state`, `cur_vid`, `cur_opp`, `vdd_ready_sync` and `cap_ok_sync` come straight from flops. `otu_req` and `isp_req` are decoded from `cur_state` and nothing else; `pmu_pwr_seq` samples them with `clk`.

| `cur_state` | Name | `otu_req` | `isp_req` | Automatic level |
| :---: | :---- | :---: | :---: | :---: |
| `00` | `SLEEP` | 0 | 0 | OPP0 |
| `01` | `OV_WATCH_LP` | 1 | 0 | OPP1 |
| `10` | `OV_CAPTURE_HP` | 1 | 1 | OPP3 |
| `11` | `VIDEO_DIRECT_STREAM` | 0 | 1 | OPP3 |

| Level | `cur_opp` / `cur_vid` | Clock |
| :---- | :---: | :---: |
| OPP0 | `00` | 24 MHz / 8 = 3 MHz |
| OPP1 | `01` | 24 MHz / 4 = 6 MHz |
| OPP2 | `10` | 24 MHz / 2 = 12 MHz |
| OPP3 | `11` | 24 MHz |

### 5. Computation Process

No arithmetic and no pipeline. Section 6 is the operating-state machine, section 7 the speed and voltage control. They run in parallel; neither waits for the other.

### 6. Operating-State Machine

#### 6.1 Helper Signals

| Name | Definition |
| :---- | :---- |
| `all_off` | `otu_off && isp_off` |
| `patrol` | `cfg_auto_wake_en \|\| cfg_wake_irq_en`: sleep between watch periods |
| `sleep_timer` | `WATCH_SCALE_W + 5` bits. Counts up by 1 per clock while the state is `SLEEP`, `cfg_force_sleep` = 0, `cfg_ov_mode` = 1 and `cfg_auto_wake_en` = 1, and holds its value while `timer_done`; otherwise it is set to 0 |
| `timer_done` | `sleep_timer >= (cfg_watch_period_cfg + 1) * 2^WATCH_SCALE_W - 1` |
| `wake` | (`cfg_auto_wake_en` and `timer_done`) or (`cfg_wake_irq_en` and a rising edge of the synchronized `wake_irq` in this clock) |
| `frame_cnt` | 5 bits. Set to 0 at every state change, by `motion_hit` and while `otu_on` = 0; otherwise +1 on `frame_start`, stopping at 31 |
| `frame_busy` | 1 = the image part is inside a frame. In order of priority: `isp_on` = 0 clears it; `soft_rst_pulse` clears it; `frame_start` sets it; `stats_done` clears it |

#### 6.2 State Transitions

In each clock the conditions of the current state are checked from top to bottom; the first true one decides the state after the next clock edge. If none is true, the state stays. All helper signals are used with their value before the edge.

| From | Condition | To |
| :---- | :---- | :---- |
| `SLEEP` | `cfg_force_sleep` = 1, or `all_off` = 0 | `SLEEP` |
| | `cfg_ov_mode` = 0 | `VIDEO_DIRECT_STREAM` |
| | `cfg_force_stream` = 1 | `OV_CAPTURE_HP` |
| | `patrol` = 0, or `wake` | `OV_WATCH_LP` |
| `OV_WATCH_LP` | `cfg_force_sleep` = 1 | `SLEEP` |
| | `cfg_force_stream` = 1, or `motion_hit` = 1 | `OV_CAPTURE_HP` |
| | `patrol` = 1, `frame_start` = 1, `otu_on` = 1 and `frame_cnt` ≥ 2 | `SLEEP` |
| `OV_CAPTURE_HP` | `cfg_force_sleep` = 1, `frame_busy` = 0 and `frame_start` = 0 | `SLEEP` |
| | `cfg_force_stream` = 0, `motion_hit` = 0, `frame_cnt` ≥ `QUIET_FRAMES`, `frame_busy` = 0 and `frame_start` = 0 | `OV_WATCH_LP` |
| `VIDEO_DIRECT_STREAM` | `cfg_force_sleep` = 1, `frame_busy` = 0 and `frame_start` = 0 | `SLEEP` |

```mermaid
stateDiagram-v2
    [*] --> SLEEP
    SLEEP --> VIDEO_DIRECT_STREAM: ov_mode = 0
    SLEEP --> OV_WATCH_LP: camera mode, wake or no patrol
    SLEEP --> OV_CAPTURE_HP: camera mode, force_stream
    OV_WATCH_LP --> OV_CAPTURE_HP: motion or force_stream
    OV_WATCH_LP --> SLEEP: patrol and no motion, or force_sleep
    OV_CAPTURE_HP --> OV_WATCH_LP: 16 quiet frames
    OV_CAPTURE_HP --> SLEEP: force_sleep
    VIDEO_DIRECT_STREAM --> SLEEP: force_sleep
```

#### 6.3 Notes

- A watch period ends at the third `frame_start`: the first ends a partly received frame, the second ends the reference frame, the third ends the compared frame. `motion_hit` of a frame comes before the next `frame_start`.
- Because the timer starts from 0 on entry, a sleep lasts exactly `(cfg_watch_period_cfg + 1) × 2^WATCH_SCALE_W` clocks, or longer if the domains need more time to switch off.
- `frame_start` comes at least 96 clocks after the last data of the previous frame (rule of `in_mux`), so `stats_done` of a frame always comes before the next `frame_start`.
- A soft reset switches `otu_on` to 0 for a few clocks, which restarts the watch period, because the camera part has lost its reference frame.
- A soft reset clears `frame_busy`, because the image part drops its frame; a following `force_sleep` does not wait for the rest of it.
- If the video stops in the middle of a frame, `frame_busy` stays 1. The host then writes `force_sleep` = 1 together with `soft_rst` = 1 to reach `SLEEP`.
- In `VIDEO_DIRECT_STREAM` the host sends data at the chip clock. It should therefore select a fixed level in `SLEEP`, wait until the level is reached, and only then start; with the automatic level the clock changes shortly after the start. A drop of `cap_energy_ok` also changes the clock.
- With a fixed level, the sleep time scales with the clock: the same period is eight times shorter at OPP3 than at OPP0.
- There is no timeout for missing video. If the camera delivers no frames, the state stays in `OV_WATCH_LP` or `OV_CAPTURE_HP` until the host sets `force_sleep`.
- Frames are counted in `OV_CAPTURE_HP` also while `cfg_force_stream` = 1, so clearing it may lead to `OV_WATCH_LP` at the end of the current frame.
- If only `cfg_wake_irq_en` is used, an edge that comes before `all_off` = 1 is lost; the host or sensor must repeat it.
- A drop of `vdd_ready` at a level already reached does not lower the speed.

### 7. Speed and Voltage Control

- `target` = the automatic level of `cur_state` (section 4) if `cfg_dvfs_auto_en` = 1, else `cfg_force_opp_sel`. If `cap_ok_sync` = 0, `target` is limited to at most OPP1, also with a fixed level.
- `settle_cnt` has `VDD_SETTLE_W` bits.
- In each clock exactly one row applies, the first true one:

| Condition | Action at the next clock edge |
| :---- | :---- |
| `target` < `cur_opp` | `cur_opp` = `target`; `settle_cnt` = 0 (`cur_vid` holds) |
| `target` = `cur_opp` | `cur_vid` = `cur_opp`; `settle_cnt` = 0 |
| `target` > `cur_opp` and `cur_vid` ≠ `target` | `cur_vid` = `target`; `settle_cnt` = 0 |
| `settle_cnt` < 2^`VDD_SETTLE_W` − 1 | `settle_cnt` + 1 |
| `vdd_ready_sync` = 1 | `cur_opp` = `target`; `settle_cnt` = 0 |
| otherwise | nothing changes |

- Going up, the voltage request changes first and the speed at least 2^`VDD_SETTLE_W` clocks later. Going down, the speed changes first and the voltage request one clock later. `cur_vid` is therefore never below `cur_opp`.
- If `vdd_ready` never arrives, the chip stays at the slower speed and keeps working; the host sees this in `PMU_STATUS`.

### 8. Reset and Size

- Reset sets every flop to 0: `SLEEP`, OPP0, all counters 0, `frame_busy` 0.
- Expected size with default parameters: 52 flops (state 2, timer 25, `frame_cnt` 5, `frame_busy` 1, `cur_opp` 2, `cur_vid` 2, `settle_cnt` 8, synchronizers 6, `wake_irq` edge 1).
