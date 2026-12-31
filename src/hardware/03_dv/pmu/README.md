# `03_dv/pmu` — Tests for Power management unit (PD_AON)

> **Status:** All tests pass in VCS Y-2026.03 (2026-12-31).

One folder per test, each with `run_vcs.sh` (min and max sets):

| Folder | Tests |
| :---- | :---- |
| `pmu_fsm`, `pmu_clk_gen` | One submodule each |
| `pmu_pwr_seq` | The sequencer alone and connected to `pmu_fsm` |
| `top` | The complete `pmu`, and `pmu` + `cru` through the chip pins; check that `pmu.v` has no logic |
