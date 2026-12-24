# `11_pnr` — Place & Route (Back-End Implementation)

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Floorplan on the Tiny Tapeout 3x2 template, power grid (met4 only, no met5), placement, CTS, routing and GDS/LEF/netlist export.

## Inputs

- DFT netlist from `08_dft/`
- `02_intent/sdc/`
- `02_intent/upf/`
- TT DEF templates

## Outputs

- Routed design, GDS, LEF, power-pin gate-level netlist, SPEF

## Tools

Cadence Innovus

## How to run

_To be added when this stage is set up._

## Pass criteria

Routed with no DRC/timing violations; deliverables copied to repo-root `gds/`, `lef/`, `gl/`.

## Folder convention

```text
11_pnr/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
