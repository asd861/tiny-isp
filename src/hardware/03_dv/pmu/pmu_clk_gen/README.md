# `pmu_clk_gen` — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-31, spec with `cfg_cam_xclk_sel`), with the clock-gate model and with the SKY130 library cell; 100% line, condition and branch coverage. Toggle coverage misses only the test input `te`, which is tied to 0 inside `pmu_clk_gen`.

Self-checking SystemVerilog testbench for `01_rtl/pmu/pmu_clk_gen/pmu_clk_gen.v` and `01_rtl/common/clk_gate.v`, with two real `pmu_pwr_seq`. All expected values come from the [spec](../../../00_spec/pmu/pmu_clk_gen/pmu_clk_gen.md).

| File | Description |
| :---- | :---- |
| `tb_pmu_clk_gen.sv` | Testbench |
| `run_vcs.sh` | Compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03          # on the NCSU servers
./run_vcs.sh              # needs vcs in PATH, or VCS_HOME set, and a license
CELLS=1 ./run_vcs.sh      # clk_gate uses sky130_fd_sc_hd__sdlclkp_1 (functional PDK model)
./run_vcs.sh +VCD         # also writes waves
./run_vcs.sh +SEED=7      # other random traffic
./run_vcs.sh +PART=data   # one part only, see the head of the testbench
./run_vcs.sh +NOMODEL     # without the reference model
```

The script exits with 0 only if both sets print `TEST PASSED`. Logs, waves and the coverage report go to `work/` (`work/cells/` with `CELLS=1`), which is not in git. `PDK_ROOT` is the folder that contains `sky130A`. A run takes about 7 seconds. After 5000 errors a run stops early.

### Stimulus sets

| Set | Base state of the tests | Random traffic |
| :---- | :---- | :---- |
| `+SET=min` | OPP0, domain clocks off, camera clock off | mostly OPP0 and OPP1, a change about every 3 edges |
| `+SET=max` | OPP3, everything on | mostly OPP2 and OPP3, a change about every 13 edges |

Both sets run all tests below. The inputs come from flops on the generated `clk_opp`, as in the chip, with a delay of 0 or 300 ps; only the parts "high phase" and "any time" drive them directly.

### What is covered (in both sets)

- Reset: values without a clock; `rst_n` low at 6 positions of the clock, 5 lengths from 1 ps to 5 clocks, 8 divider phases and 4 levels; random length and release phase; repeated pulses; reset while `clk` stands still. `rst_sync_n` released at the 2nd edge, first `clk_opp` edge at the 10th.
- Every level over 256 clocks, against a literal table of edge positions.
- Every level change at every divider phase that can occur, with all 16 changes of the two domain enables (960 cases).
- Camera clock at 3 and 12 MHz: start and stop at all 64 pairs of divider phases, by `otu_req`, `cfg_cam_xclk_en` or both, at every level and with a level change in between; exact period, duty cycle and position relative to `div_cnt`; independence of level and domain clocks.
- Selection of 3 or 12 MHz: changed while the clock is off and together with a start; also changed while running, which the spec forbids (only the formula of section 5.4 is checked there, not the phase length).
- Inputs that change in the high phase of `clk` (no effect on the running pulse) and at any time; input clocks with 10 to 90 % duty cycle, jitter and long pauses.
- Data between `clk_opp`, `clk_otu` and `clk_isp` without synchronizers: 6 links and 2 rings of three registers, active in every test. The data is X for 90 % of a clock period after launch, so an edge that comes too early would load X.
- Two `pmu_pwr_seq` (`PWR_WAIT` = 1 on `clk_otu`, 15 on `clk_isp`): all 16 level pairs, switched at every edge of a power-up and power-down, then random traffic with soft resets and resets.
- `clk_gate` alone with both enable inputs; each gate goes on when another gated clock is held at 0 (they are fed by `clk` directly).

### How it checks

1. Directed checks with literal tables and clock numbers, without the model.
2. A reference model, compared four times per clock period and before every clock edge.
3. Monitors that are always on: each gated pulse rises and falls together with one `clk` pulse (1 ps resolution, also zero-width glitches); a camera high phase lasts exactly 4 `clk` periods (3 MHz) or 1 (12 MHz), except when a reset cuts it; exact distance between `clk_opp` edges; gated edges only together with `clk_opp` edges; no X.
4. Data: every word is compared, and both ends of a link have always counted the same number of words.
5. Sequencer: exactly one domain clock edge between clock start and reset release, and one between reset assertion and clock stop; none without power.

The testbench was proven with 62 seeded bugs in a separate reference design. All were found in both sets, also with the reference model switched off.

### Limits

Simulation without delays: clock skew between the three clock trees, setup and hold times, and the behaviour when `rst_n` changes within the setup time of a clock edge must be checked by timing analysis.
