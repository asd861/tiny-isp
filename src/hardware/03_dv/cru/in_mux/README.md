# `in_mux` — Verification

> **Status:** Both sets pass in VCS Y-2026.03 (2026-12-30); 100% line, condition, toggle and branch coverage.

Self-checking SystemVerilog testbench for `01_rtl/cru/in_mux/in_mux.v`. All expected values come from the [spec](../../../00_spec/cru/in_mux/in_mux.md).

| File | Description |
| :---- | :---- |
| `tb_in_mux.sv` | Testbench: directed checks edge by edge, a reference model compared with every output twice per clock, a `frame_start` scoreboard fed by the pin driver, and a monitor that registered outputs change only at a clock edge or at reset |
| `run_vcs.sh` | Compiles once and runs both sets in Synopsys VCS |

### How to run

```bash
ml vcs/Y-2026.03      # on the NCSU servers
./run_vcs.sh          # needs vcs in PATH, or VCS_HOME set, and a license
./run_vcs.sh +VCD     # also writes waves
```

The script exits with 0 only if both sets print `TEST PASSED`. Logs (`min.log`, `max.log`), waves and the coverage report go to `work/`. Another random sequence: `+ntb_random_seed=<n>`.

### Stimulus sets

| Set | Base data | Direct frame | `vsync` active | Gaps |
| :---- | :---: | :---: | :---: | :---- |
| `+SET=min` | `0x0` | 8 pieces x 2 lines | 2 clocks | `vsync` after 32 clocks (stricter than the 96 of the spec), 1 clock between lines |
| `+SET=max` | `0xF` | 320 pieces x 8 lines | 200 clocks, also 3000 | 300 clocks before the first line, 50 between lines |

Both sets also run walking-one, asymmetric and random data. Camera frames are 8 x 2 (min) and 96 x 6 (max) pieces, with a `cam_pclk` unrelated to `clk`.

### What is covered (in both sets)

- `otu_*` before, during and after reset and with `clk` stopped; `spu_*` and `frame_start` 0 in reset without a clock.
- The output diagram of spec section 4, edges 1 to 5, in both modes and polarities.
- All 128 pin values, walking one and walking zero in every mode and polarity; the unselected side is 0, also with X on its pins.
- `spu_*` exactly one clock late, with a new value every clock.
- `clk` stopped while all pins move, `cam_pclk` included: the registered outputs hold.
- `cfg_vsync_pol` changes with `vsync` steady at 0 or 1, with `clk` running or stopped: no pulse, and the next frame gives one. `cfg_ov_mode` changes: `otu_*` at once, `spu_*` at the next edge, no pulse.
- Shortest `vsync` (2 clocks on, 2 off) at 139 phases of `clk` per setting, down to 1 ps from an edge.
- Whole frames, gaps between lines and inside a line; one pulse per frame, none at the end of a long `vsync`.
- Reset at every step after the `vsync` edge, also shorter than a clock; the false pulse of spec section 5 at its exact clock.
- Independent asynchronous pins, and random frames, settings and resets in the middle of a frame.

With `cfg_vsync_pol` = 1 and `vsync` = 1 at reset, the testbench expects no false pulse: this follows from the formula in spec section 5.

### What simulation cannot show

Real metastability of the first synchronizer flop, and glitches on the combinational `otu_*` paths. Pins never change exactly at a clock edge. The checks allow 0.1 ns for combinational paths, so a gate-level netlist with delays needs a larger `SETTLE`.
