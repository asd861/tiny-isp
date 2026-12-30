# `pmu_fsm` — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-30); 100% line, condition and branch coverage, 96.8% toggle. The only bits without a toggle are `timer_last[2:0]`, which are always 1.

Self-checking SystemVerilog testbench for `01_rtl/pmu/pmu_fsm/pmu_fsm.v`. All expected values come from the [spec](../../../00_spec/pmu/pmu_fsm/pmu_fsm.md).

| File | Description |
| :---- | :---- |
| `tb_pmu_fsm.sv` | Testbench: directed checks clock by clock, a reference model compared with every output twice per clock, properties, a behavioural model of `pmu_pwr_seq`, random traffic |
| `run_vcs.sh` | Compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves
./run_vcs.sh +SEED=7  # other random traffic
```

The script exits with 0 only if both sets print `TEST PASSED`. Logs (`min.log`, `max.log`), waves and the coverage report go to `work/`, which is not in git. A run takes about 10 seconds. After 5000 errors a run stops early.

### Stimulus sets

| Set | Watch period | Power sequencer | `vdd_ready` | Frames |
| :---- | :---: | :---- | :---- | :---- |
| `+SET=min` | 0 | minimum time | always 1 | 100 to 110 clocks |
| `+SET=max` | 31 | 5 to 60 clocks per step, random | drops at every voltage request, up to 60 clocks late | 150 to 1500 clocks |

### Instances

| Instance | `WATCH_SCALE_W` | `VDD_SETTLE_W` | `QUIET_FRAMES` | Use |
| :---- | :---: | :---: | :---: | :---- |
| `dut` | 3 | 3 | 5 | all tests; the coverage numbers are for this one |
| `dut_alt` | 2 | 2 | 31 | same inputs, compared with the model and the properties only |
| `dut_def` | default | default | default | 2^8 settle clocks, 16 quiet frames, sleep of 2^20 clocks; in max also 2^21 and 2^25 clocks (period 31) |

### What is covered (in both sets)

- Reset values without a clock; reset in every state and while the timer counts.
- The transition table: 13312 combinations of state, inputs, `frame_cnt`, `frame_busy`, `timer_done` and `wake_irq` edge, each applied for one clock.
- `frame_busy`: all 32 combinations of old value and the four inputs, in both states that use it; video stopping mid-frame, escape with `soft_rst`.
- Exact sleep length for all 32 periods; restart after every sleep, `force_sleep`, `cfg_auto_wake_en` = 0 and `cfg_ov_mode` = 0; period changed while counting; domains that switch off late.
- `wake_irq` at random phases, too short, as a level, disabled, with a domain still on, around the end of a watch period, toggling in the other states.
- Watch period: frames before `otu_on`, no patrol, `motion_hit` from 3 clocks before to 3 clocks after the last `frame_start`.
- Quiet frames: `motion_hit` in every frame, together with `frame_start`, with `stats_done` and with the exit.
- Speed control: all 16 level changes; every target change at each of 11 moments of a level change; `vdd_ready` late, never, dropping; `cap_energy_ok` with automatic and fixed levels in every state; the state machine running on while the speed is stuck.
- `force_sleep` during power-up, patrol with the modelled power sequencer.
- Random traffic following the rules of the chip, and random inputs without any rule.

### Properties

- `cur_vid` is never below `cur_opp`, and the two never change in the same clock.
- `cur_opp` rises only after the full settle time with `vdd_ready_sync` = 1.
- `SLEEP` is left only with both domains off and `cfg_force_sleep` = 0; only the transitions of the table occur.
- `otu_req` and `isp_req` always match `cur_state`; no output is ever X.
- After `cfg_force_sleep` = 1, `SLEEP` is reached within one frame while frames complete (random traffic under the rules of the chip).

### Not covered

- Real metastability, and glitches of `otu_req` / `isp_req` between clock edges.
- The real `pmu_pwr_seq`, `pmu_clk_gen`, `in_mux` and `OTU`; their behaviour is modelled from the spec of this block.
