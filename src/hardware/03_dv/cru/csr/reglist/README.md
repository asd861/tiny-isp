# `reglist` — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-30); 100% line, condition, toggle and branch coverage.

Self-checking SystemVerilog testbench for `01_rtl/cru/csr/reglist/reglist.v`. All expected values come from the [spec](../../../../00_spec/cru/csr/reglist/reglist.md).

| File | Description |
| :---- | :---- |
| `tb_reglist.sv` | Testbench: directed checks, plus a reference model compared with every output twice per clock |
| `run_vcs.sh` | Compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves
```

The script exits with 0 only if both sets print `TEST PASSED`. Logs (`min.log`, `max.log`), waves and the coverage report go to `work/`, which is not in git.

### Stimulus sets

| Set | Registers written with | Status and statistics inputs | `ae_delta` |
| :---- | :---: | :---: | :---: |
| `+SET=min` | `0x00` | all 0 | 0 and -8 |
| `+SET=max` | `0xFF` | all ones | all ones and +7 |

Each set is applied from reset, from the opposite value, and in `SLEEP`.

### What is covered (in both sets)

- Reset values, before any clock edge and after release; asynchronous reset in the middle of operation.
- All 64 addresses; unused and read-only addresses ignore writes; reserved bits read 0; each register bit alone.
- RW fields change one clock after the write; RW-S fields one clock after `frame_start`, or by direct copy in `SLEEP`.
- `shadow_hold`, and a write in the same clock as `frame_start`.
- Event bits (set, stay, clear one at a time, set wins), statistics latch, `motion_irq` for all 16 combinations.
- `soft_rst_pulse` length and timing; no write unless `psel`, `penable` and `pwrite` are all 1.
- `CHIP_ID` default and override; 3000 clocks of random traffic against the model.
