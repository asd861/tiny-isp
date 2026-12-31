# Complete PMU — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-31). Line, condition and branch coverage of `pmu` with all submodules is 100% except the unreachable `default` states and one input pair of `pmu_fsm` (timer finished while the timer is disabled).

Self-checking SystemVerilog testbench for `pmu`, alone and connected to the real `cru`. The submodules are tested in depth in their own folders; this test looks at what is new when everything is connected. Expected values come from [`pmu.md`](../../../00_spec/pmu/pmu.md), its submodule specs and [`cru.md`](../../../00_spec/cru/cru.md).

| File | Description |
| :---- | :---- |
| `tb_pmu_top.sv` | Top: picks the set, runs all environments at the same time, prints the result |
| `tb_pmu_a.sv` | Part A, `env_a`: `pmu` alone, only its ports; also one run with the default parameters |
| `tb_pmu_b.sv` | Part B, `env_b`: `pmu` + `cru`, host on `cfg_sck`/`sio` and pins, behavioural camera, OTU and SPU |
| `pmu_tb_common.sv` | Reference model of the PMU, rules at its pins, supply model, event flop of a switched part |
| `check_no_glue.py` | Fails if `pmu.v` holds anything except declarations and the four instances, or if its netlist is not exactly the one of `pmu.md` |
| `run_vcs.sh` | Runs the glue logic check, compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves (about 4 GB per set)
./run_vcs.sh +ntb_random_seed=7   # other random traffic
./run_vcs.sh +NOMODEL # without the reference model, only directed checks and rules
```

The script exits with 0 only if the glue logic check passes and both sets print `TEST PASSED`. Logs, waves and the coverage report go to `work/`, which is not in git. A run takes about 10 seconds. After 3000 errors a run stops early.

### Stimulus sets

| Set | Part A | Part B |
| :---- | :---- | :---- |
| `+SET=min` | `PWR_WAIT` 1, `WATCH_SCALE_W` 2, `VDD_SETTLE_W` 2, `QUIET_FRAMES` 4 | The same; frames of 4 × 8 pieces, camera session at automatic speed, OPP1 and OPP0, supply 0.5 µs |
| `+SET=max` | 15, 5, 5, 31 | 15, 9, 8, 16; frames of 8 × 32 pieces, camera session at automatic speed and at OPP3 with 12 MHz, supply 9 µs |

Both sets also run `pmu` without parameter overrides (sleep of 2^20 clocks, settle time 256, 16 quiet frames, `PWR_WAIT` 15).

### How it checks

1. Directed checks with literal values, without a model.
2. Rules at the pins for any input (`pmu_mon`, `dom_mon`): no domain clock without power, a domain clock edge during every reset, isolation on whenever power or reset is not ready, order of every step, `PWR_WAIT` clocks from power to clock, `clk_opp` never faster than `cur_vid` and the real supply allow, full clock pulses, camera clock shape and states, levels change only at a `clk_opp` edge, no X.
3. A reference model of the complete PMU at `clk` accuracy, compared in both phases of every `clk` period.

Settings and events come from flops on `clk_opp`, `clk_otu` and `clk_isp` without any delay, as in the chip, so a race between the clocks would be seen. The flops of the switched parts have a synchronous reset and are X without power: without the clock edge during reset they stay X.

### What is covered (in both sets)

Part A:

- Power-up of the chip, exact start sequence, reset pin at every `clk` of a power-up, speed change and power-down.
- Steady-state table of `pmu.md` section 4: four states × automatic and four fixed levels × camera clock off, 3 and 12 MHz, frequencies measured at the outputs.
- Order of power, clock, reset and isolation of both domains for all eight state changes at every level, and for a soft reset.
- `vdd_ready` always 1, late, missing, too early, dropping; `cap_energy_ok` dropping at 12 phases; all changes between fixed levels; level changed again before the voltage arrives.
- `sys_active` timing, `force_sleep` inside a frame, together with `frame_start` and in `OV_WATCH_LP`, escape from stopped video, soft reset and `force_sleep` at every clock of a power-up, start again at every clock of a power-down.
- Patrol with timer and with `wake_irq`, lost edges, motion, quiet frames, motion together with the last `frame_start`.
- Camera pixel clock on the shared `wake_irq` pin (see below).
- Random traffic, with protocol-true frames and with events at any time.

Part B:

- First contact (`CHIP_ID`, reset values), settings, `force_sleep` = 0, `sys_active`.
- Direct video session at 24 MHz with serial traffic, statistics, frame interrupt, `force_sleep` inside a frame, statistics readable after the image part is off.
- Soft reset and escape from a stopped video or camera over the serial port.
- Camera session: quiet patrol, motion, interrupt, capture, quiet frames, back to patrol, `force_stream`, `force_sleep`.
- Wake-up by the pin; reconfiguration in `SLEEP` for another mode.
- Serial access in every state at every level with `cfg_sck` = `clk_opp` / 8, and during level changes with 1/8 of the slowest level.
- Random host, camera, video, supply, wake-up and reset pin.

### Camera clock and false wake-ups

The specs give no limit for the delay from `cam_xclk` to `cam_pclk`. The test measures it and prints it as `NOTE` lines; only the automatic level up to 120 ns is a pass/fail check. Smallest tested delay (2, 20, 40, 60, 80, 120, 160, 200, 260, 320, 480, 640 ns) that wakes the chip by mistake while `cfg_wake_irq_en` = 1:

| Camera clock | Automatic | OPP0 | OPP1 | OPP2 | OPP3 |
| :---- | :---: | :---: | :---: | :---: | :---: |
| 3 MHz, `cam_pclk` launched by rising edges | 640 | – | 480 | 260 | 120 |
| 3 MHz, launched by falling edges | 480 | – | 260 | 60 | **2** |
| 12 MHz, rising | 480 | – | 480 | 260 | 120 |
| 12 MHz, falling | 480 | – | 480 | 200 | 60 |

### Proof of the testbench

46 seeded changes in a separate copy of the top level: swapped, missing and tied connections, wrong clocks, raw reset, parameters not passed, extra logic. The glue logic check finds all of them. The simulation finds the other 42, also with the reference model switched off (`PWR_WAIT` not passed only in the min set, because max uses the default value). Four changes cannot be seen at the pins: `otu_off` and `isp_off` swapped (they are only used together), the raw reset at `pmu_fsm` or at the sequencers (no clock runs until the release), and a double inverter.
