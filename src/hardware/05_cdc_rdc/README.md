# `05_cdc_rdc` — Clock Domain Crossing & Reset Domain Crossing

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Structural CDC/RDC checks: synchronizer recognition, multi-bit crossings, reconvergence, glitch-prone logic before synchronizers, asynchronous reset de-assertion and reset-domain crossings.

## Inputs

- `01_rtl/`
- `02_intent/sdc/` (clock definitions)
- clock/reset setup scripts in `scripts/`

## Outputs

- CDC/RDC reports, waiver list

## Tools

Cadence JasperGold CDC (`check_cdc`, including RDC)

## How to run

_To be added when this stage is set up._

## Pass criteria

Zero unwaived CDC/RDC violations; every crossing is listed with its synchronization scheme.

## Folder convention

```text
05_cdc_rdc/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
