# Complete CRU — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-30); 100% line, toggle and branch coverage of `cru` with all submodules.

Self-checking SystemVerilog testbench for `cru`, using only its ports. The register behaviour in depth is tested in [`../csr/chain/`](../csr/chain/); this test looks at what is new when everything is connected. Expected values come from [`cru.md`](../../../00_spec/cru/cru.md), the submodule specs and [`docs/register_map.md`](../../../../../docs/register_map.md) §1.

| File | Description |
| :---- | :---- |
| `tb_cru.sv` | Testbench: host on the shared line, video source, events, model of the whole block |
| `check_no_glue.py` | Fails if `cru.v` holds anything except declarations and the four instances, or joins ports of different names |
| `run_vcs.sh` | Runs the glue logic check, compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves
```

The script exits with 0 only if the glue logic check passes and both sets print `TEST PASSED`. Logs, waves and the coverage report go to `work/`, which is not in git. Another random sequence: `+ntb_random_seed=<n>`.

### Stimulus sets

| Set | `cfg_sck` | Video timing | First values |
| :---- | :---- | :---- | :---- |
| `+SET=min` | Exactly `clk / 8`, any phase and duty cycle | Shortest legal: `vsync` 2 clocks, at least 32 clocks after the last piece (stricter than the 96 of the spec) | Registers `0x00`, video `0` |
| `+SET=max` | Irregular, period 20 to 90 clocks, with pauses | Long lines, blanking and `vsync` | Registers `0xFF`, video `0xF` |

Both sets also use a distinct value per register, its inverse, and random data.

### How it checks

- A model of the whole block, driven by the pins only, predicts every output of two instances (`CHIP_ID` `0xA1` and `0x5E`) in every clock, with the exact clock of each access and each frame start.
- The directed tests compare with literal values, without the model.
- A scoreboard compares the pixels that come out with those that were sent.

### What is covered (in both sets)

- `CHIP_ID` as the first access, default and overridden; reset values of all addresses.
- One bit walked through every writable field, from all 0 and from all 1, in `SLEEP` and (shadow fields) through a real frame start: only the right output changes.
- One bit walked through every measurement and status input.
- Frame start in both modes and polarities: new shadow settings exactly after edge 3 of `vsync`, nothing at the other edge; `shadow_hold`; direct copy in `SLEEP`; shortest `vsync`.
- A frame start from 2 clocks before to 4 clocks after a register write or a `shadow_hold` change; events around a clear.
- `ov_mode` written over the serial port moves the video between `spu_*` and `otu_*`; the other side is 0.
- Video and configuration at the same time; all pieces come out in order.
- Start-up sequence of the register map, three frames with group updates, measurements and interrupts, back to `SLEEP`.
- Events, interrupt enables, clear, `soft_rst_pulse`, discarded writes.
- Reset for two clocks in every bit of both frame types while video and events run.
- Random configuration, video, events, status, mode changes and resets together (30000 operations in min, 6000 in max).

Not covered here: wire delays between the clock domains and loss of synchronization, see [`../csr/chain/`](../csr/chain/). Illegal states are not reached, so condition coverage stays below 100%.
