# `06_synth` — Logic Synthesis & Front-End STA

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Synthesize RTL to a SKY130 gate-level netlist and run front-end static timing, area and power estimates.

## Inputs

- `01_rtl/`
- `02_intent/sdc/`
- `02_intent/upf/` (when power intent is enabled)

## Outputs

- Gate-level netlist, timing / area / power reports

## Tools

Cadence Genus (primary); Synopsys DC (alternative)

## How to run

_To be added when this stage is set up._

## Pass criteria

No setup/hold violations at the target corners; area within the 3x2-tile budget.

## Folder convention

```text
06_synth/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
