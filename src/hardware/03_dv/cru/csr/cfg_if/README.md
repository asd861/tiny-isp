# `cfg_if` — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-30); 100% line, condition, toggle and branch coverage.

Self-checking SystemVerilog testbench for `01_rtl/cru/csr/cfg_if/cfg_if.v`. All expected values come from the [spec](../../../../00_spec/cru/csr/cfg_if/cfg_if.md).

| File | Description |
| :---- | :---- |
| `tb_cfg_if.sv` | Testbench: directed checks, a reference model compared with every output around each `cfg_sck` edge, and output-change monitors |
| `run_vcs.sh` | Compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves
```

The script exits with 0 only if both sets print `TEST PASSED`. Logs (`min.log`, `max.log`), waves and the coverage report go to `work/`, which is not in git.

### Stimulus sets

| Set | Address | Write data | Read data |
| :---- | :---: | :---: | :---: |
| `+SET=min` | `0x00` | `0x00` | `0x00` |
| `+SET=max` | `0x3F` | `0xFF` | `0xFF` |

Each set is applied from reset, from the opposite value and twice in a row. All zeros or all ones cannot show swapped bits, so both sets also run walking and asymmetric patterns, every address, every data value and random frames.

### What is covered (in both sets)

- Reset values before any clock; clocks during reset; asynchronous reset in every bit of both frame types, at both `cfg_sck` levels.
- The two examples of spec section 6.3, bit by bit, with literal values.
- Toggles change at bit 16 (write) or bit 7 (read), once per request, 0->1 and 1->0.
- `STOP` = 0 discards the write; bit 16 or 18 = 0 is not taken as START.
- All four frame orders, back-to-back and with 1, 2, 3 and 25 idle ones between.
- `cfg_sck` pauses at both levels in every bit while the inputs move.
- `sio_in` random, X, 0, 1 or looped back in bits 8 to 18 of a read; `rd_data` X, inverted or random outside its window.
- `sio_oe` = 1 for exactly the 8 data bits; `sio_out` = 0 otherwise.
- `req_addr` and `req_wdata` hold after a toggle; a read does not change `req_wdata`.
- Recovery with 20 ones (and the minimum of 18) after a frame cut at every position, including the possible false write or read.
- Unused `cnt` values return to idle. This test sets `dut.cnt` directly, so it needs that register name and does not run on a gate-level netlist.
- 1500 random frames with random timing, pauses and resets, and 6000 random bits against the model.
