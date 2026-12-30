# `cdc_bridge` — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-30); 100% line, condition, toggle and branch coverage.

Self-checking SystemVerilog testbench for `01_rtl/cru/csr/cdc_bridge/cdc_bridge.v`. All expected values come from the [spec](../../../../00_spec/cru/csr/cdc_bridge/cdc_bridge.md). The block together with its two neighbours is tested in [`../chain`](../chain/README.md).

| File | Description |
| :---- | :---- |
| `tb_cdc_bridge.sv` | Testbench: directed checks edge by edge, a reference model compared with every output twice per clock, a scoreboard (one access per request) and protocol assertions |
| `run_vcs.sh` | Compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves
```

The script exits with 0 only if both sets print `TEST PASSED`. Logs (`min.log`, `max.log`), waves and the coverage report go to `work/`, which is not in git.

### Stimulus sets

| Set | Address | Write data | `prdata` | `cfg_sck` |
| :---- | :---: | :---: | :---: | :---- |
| `+SET=min` | `0x00` | `0x00` | `0x00` | exactly `clk / 8`, frames back-to-back (requests 64 clocks apart) |
| `+SET=max` | `0x3F` | `0xFF` | `0xFF` | about `clk / 50`, irregular, with pauses |

All zeros or all ones cannot show swapped bits, so both sets also run walking and asymmetric patterns, every address, every data value and random frames.

### What is covered (in both sets)

- Reset values without a clock; reset in every state and at every step of the synchronizer, with both toggles at 1 or 0, minimum length of two clocks; no false request afterwards.
- Every output after each of the edges 1 to 6 of spec section 7.2, for reads and writes and both toggle directions.
- Toggle at many phases of `clk`, down to 1 ps before and after an edge. A just missed edge moves everything by one clock, which is also what a late synchronizer does.
- Up to one clock of delay on every bit, separately: address and data late, toggle late, random.
- Address and data taken at edge 3 only; no access while they change without a toggle.
- `prdata` X, inverted or random except at the end of a read access; `rd_data` unchanged by writes.
- All four frame orders at the minimum spacing; `rd_data` ready and stable while `cfg_if` samples it.
- Random frames, delays, idle time and resets against the model (3000 in min, 600 in max).

RTL-only tests, for cases the chip cannot reach (spec section 7.1, last paragraph), marked `RTL-only` in the log: both changes in one clock, a change detected in SETUP or ACCESS, random toggles with no minimum spacing, and `psel` = 0 with `penable` = 1. The last one forces `dut.penable`, so it does not run on a gate-level netlist.

### What simulation cannot show

Real metastability, and whether the layout meets the delay and placement rules of spec section 6 (rules 4 and 5). These need the timing constraints and a CDC check.
