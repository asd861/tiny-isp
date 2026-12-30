# Register access chain — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-30); 100% line, toggle and branch coverage of the three blocks.

Self-checking SystemVerilog testbench for `cfg_if` + `cdc_bridge` + `reglist` connected together. It works like the real host: only `cfg_sck` and the shared line `cfg_sio` (tri-state, with pull-up and contention check), plus the other inputs of `reglist`. Expected values come from [`docs/register_map.md`](../../../../../../docs/register_map.md) §1 and the three specs in [`00_spec/cru/csr/`](../../../../00_spec/cru/csr/).

| File | Description |
| :---- | :---- |
| `tb_csr_chain.sv` | Testbench: host, register model, wire delays between the two clock domains |
| `run_vcs.sh` | Compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves
```

The script exits with 0 only if both sets print `TEST PASSED`. Logs (`min.log`, `max.log`), waves and the coverage report go to `work/`, which is not in git.

### Stimulus sets

| Set | `cfg_sck` |
| :---- | :---- |
| `+SET=min` | Exactly `clk / 8`, swept and random phase, high time from 0.5 to 7.5 clocks |
| `+SET=max` | Irregular, period 20 to 90 clocks, with random pauses at both levels |

Register data are the same in both sets: `0x00`, `0xFF`, a distinct value for each register and its inverse.

### What is covered (in both sets)

- `CHIP_ID` = `0xA1` as the first access; reset values of all 64 addresses.
- All writable registers written and read back; `cfg_*` outputs right in `SLEEP` and after `frame_start`; read-only and unused addresses ignore writes.
- Group update with `shadow_hold`, and the split update without it.
- Event bits set, read and cleared one at a time; live status; interrupt; statistics; `soft_rst_pulse`.
- Discarded write (`STOP` = 0) changes nothing.
- Back-to-back frames in all four orders, with 0 to 1 clock of delay on the wires between `cfg_if` and `cdc_bridge`.
- `cfg_sck` pause in every bit at both levels.
- Frame cut after every bit, 20 ones, then a correct access. The possible wrong write (`cfg_if` spec section 6.4) is predicted and checked.
- Reset in every bit of both frame types, two clocks long, with both toggles at 1.
- Random traffic with events, status changes, recoveries and resets against the register model (6000 operations in min, 1200 in max).

In bit 5 of every frame the testbench also compares all `cfg_*` outputs, `motion_irq` and the number of register accesses.

Bugs that do not change what the host sees, such as an access one clock early or late, do not show here; the unit testbenches find them. Illegal states are not reached, so condition coverage stays below 100%.
