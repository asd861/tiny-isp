# `07_lec` — Logic Equivalence Checking

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Formally prove that each netlist is equivalent to its reference: RTL vs synthesized netlist, synthesized vs DFT-inserted netlist, and pre- vs post-layout netlist.

## Inputs

- `01_rtl/`
- netlists from `06_synth/`, `08_dft/`, `11_pnr/`

## Outputs

- Equivalence reports (unmapped / non-equivalent points)

## Tools

Cadence Conformal LEC (primary); Synopsys Formality (alternative)

## How to run

_To be added when this stage is set up._

## Pass criteria

All compare points equivalent; no unexplained unmapped points.

## Folder convention

```text
07_lec/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
