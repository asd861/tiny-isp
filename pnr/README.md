# Tiny-ISP Commercial EDA Flow (Cadence DDI261 — SKY130A Pure-Digital)

Reusable Cadence **Genus 26.1** + **Innovus 26.1** synthesis, P&R, and Tiny Tapeout SKY130A precheck flow targeting `tt_um_asd861_tiny_isp` (`tiles: "3x2"`, `508.76 × 225.76 µm`, zero `met5`).

## Directory Contents
- `run_flow.sh` — End-to-end launcher (Genus synthesis → Innovus P&R → GDS/LEF/powered-Verilog export).
- `genus_synth.tcl` — Cadence Genus 26.1 (Stylus Common UI) synthesis script loading both `sky130_fd_sc_hd` (RVT) and `sky130_fd_sc_hdll` (HVT) libraries, SKY130 DRC-excluded cell list, tie-cell enforcement, and assign removal.
- `innovus_pnr.tcl` — Cadence Innovus 26.1 (`-legacy_ui` + PODv2 `place_opt_design`/`clock_opt_design`) script importing exact `DIEAREA` and 43 signal pins from `pnr/templates/tt_block_<tiles>_pg.def`, building a `met1`..`met4` PDN (1.6 µm vertical `met4` `VPWR`/`VGND` stripes reaching within 4 µm of top/bottom edges, zero `met5`), routing, decap/filler insertion, and exporting `gds/`, `lef/`, `gl/` artifacts.
- `mmmc.tcl` — Multi-Mode Multi-Corner setup (`ss_100C_1v60` setup, `tt_025C_1v80` nominal, `ff_n40C_1v95` hold) for both `sky130_fd_sc_hd` and `sky130_fd_sc_hdll`.
- `constraints.sdc` — 24 MHz nominal (`41.667 ns`) timing constraints.
- `sky130_tt_streamout.map` — Tiny Tapeout SKY130A GDS stream-out map (`DIEAREA -> 235/4 prBoundary.boundary`, dual `PIN` output on `.pin` `*/16` + `.drawing` `*/20`, labels on `*/5`, no `met5`/`via4`).
- `verify_tt_precheck.sh` & `check_tt_geometry.py` — Local verification wrapper running official `tt-support-tools` Magic DRC, Magic LEF read, KLayout DRC decks (FEOL/BEOL/offgrid/pin-label/zero-area/nwell/special_cl), and exact pin/boundary/layer/cell-name/power-pin checks.

## Usage (NCSU Server)
```bash
# Default 3x2 run on bring-up RTL stub
./pnr/run_flow.sh

# Full tiny-isp RTL override (example)
RTL_FILES="src/project.v src/pmu.v src/cru.v src/otu.v src/spu.v src/opu.v" \
TEMPLATE_DEF="pnr/templates/tt_block_3x2_pg.def" \
OUT_DIR="out" \
./pnr/run_flow.sh

# Switch tile size cleanly (2x2, 3x2, or 4x2)
TEMPLATE_DEF="pnr/templates/tt_block_4x2_pg.def" ./pnr/run_flow.sh

# Re-run P&R only (skip synthesis)
SKIP_SYNTH=1 ./pnr/run_flow.sh

# Run local Tiny Tapeout Magic + KLayout precheck suite
./pnr/verify_tt_precheck.sh
```

## Key Environment Defaults
- `DDI_BIN=/mnt/apps/public/COE/cadence_apps/DDI261/bin`
- `CDS_LIC_FILE=2101@ece-lic-11.ece.ncsu.edu`
- `PDK_ROOT=/mnt/designkits/sky130/dk_open/share/pdk`
- `ENABLE_HDLL=1` (loads `sky130_fd_sc_hdll` alongside `sky130_fd_sc_hd`; set `ALLOW_HDLL_IN_SYNTH=0` to load-check only)
