# `08_dft` — Design for Test

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Scan insertion (full-scan chains), test-mode control of clock gates and asynchronous resets, ATPG pattern generation and fault coverage.

## Inputs

- Synthesized netlist from `06_synth/`
- `02_intent/sdc/`
- DFT configuration in `scripts/`

## Outputs

- Scan-inserted netlist, scan-chain definition, ATPG patterns, coverage report

## Tools

Cadence Genus DFT + Modus (primary); Siemens Tessent (alternative)

## How to run

_To be added when this stage is set up._

## Pass criteria

All flops scannable or justified; stuck-at coverage target met.

## Folder convention

```text
08_dft/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
