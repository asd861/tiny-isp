# `pmu_pwr_seq` — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-30); 100% line, condition, toggle and branch coverage of the module (all instances and both sets together).

Self-checking SystemVerilog testbench for `01_rtl/pmu/pmu_pwr_seq/pmu_pwr_seq.v`, alone and connected to the real `pmu_fsm`. All expected values come from the specs of [pmu_pwr_seq](../../../00_spec/pmu/pmu_pwr_seq/pmu_pwr_seq.md) and [pmu_fsm](../../../00_spec/pmu/pmu_fsm/pmu_fsm.md).

| File | Description |
| :---- | :---- |
| `tb_pmu_pwr_seq.sv` | Testbench: `unit_env` (one sequencer) and `pair_env` (`pmu_fsm` with an OTU and an ISP sequencer) |
| `run_vcs.sh` | Compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves
./run_vcs.sh +SEED=7  # other random traffic
```

The script exits with 0 only if both sets print `TEST PASSED`. Logs (`min.log`, `max.log`), waves and the coverage report go to `work/`, which is not in git. A run takes about 5 seconds. After 5000 errors a run stops early.

### Stimulus sets

| Set | Unit tests | Pair test | Frames in random traffic |
| :---- | :---- | :---- | :---- |
| `+SET=min` | `PWR_WAIT` = 1 and 5 | `PWR_WAIT` = 1 | 12 to 40 clocks |
| `+SET=max` | `PWR_WAIT` = 15 (the default, not overridden) and 5 | `PWR_WAIT` = 15 | 60 to 200 clocks |

In the pair `pmu_fsm` uses `WATCH_SCALE_W` = 2, `VDD_SETTLE_W` = 2, `QUIET_FRAMES` = 4.

### What is covered (in both sets)

One sequencer:

- Reset values without a clock; reset in every step up and down and at every count of the wait.
- All outputs at every clock of a power-up and a power-down against literal tables; the clock counts of section 6.3.
- `req` withdrawn at every clock of a power-up and returned after 1 to 6 clocks; returned at every step of a power-down; one-clock pulses; the full wait after every restart.
- `soft_rst_pulse` in every step, together with every change of `req`, and repeated every 1, 2 and 3 clocks.
- Every input sequence of 5 clocks from every step.
- The 11 illegal output combinations, forced, with all inputs. This test and the check of `wait_cnt` in reset use names inside the RTL; `+define+GATE_SIM` removes them.
- 100,000 clocks of random traffic for each `PWR_WAIT`.

`pmu_fsm` with two sequencers:

- Every state change, clock by clock; motion again at every clock of the ISP power-down.
- `force_sleep` at every clock of a power-up; wake-up at every clock of a power-down, by setting and by `wake_irq`.
- Soft reset while running, `force_sleep` inside a frame, host escape from a stopped frame.
- Patrol loops with a sleep limited by the power-down (5 clocks) and by the timer (8, 12 and 128 clocks).
- 300,000 clocks of random traffic.

### How it checks

1. Directed checks with literal values at literal clock numbers, without a model.
2. Reference models compared at every clock. In the pair the models form their own closed loop.
3. Properties that hold for any input: at most one output changes per clock (except a soft reset in `ON`), isolation on while power, clock or reset is not ready, clock only with power, reset released only with a clock, `on` and `off` never both 1, changes only at a clock edge or reset, exact wait, `ON` or `OFF` reached in bounded time, `SLEEP` left only with both domains off, ISP power never requested off inside a frame.

The testbench was proven with 24 seeded bugs in a separate sequencer and 6 in a copy of `pmu_fsm`. All were found, also with the reference models switched off.
