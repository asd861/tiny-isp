# `09_lowpower` — Low-Power Verification & Power Analysis

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Static verification of power intent (isolation, power switches, level shifting, always-on paths) against RTL and netlists, plus power estimation.

## Inputs

- `02_intent/upf/`
- `01_rtl/` and netlists from `06_synth/` / `11_pnr/`
- switching activity from `03_dv/`

## Outputs

- Low-power check reports, power reports

## Tools

Cadence Conformal Low Power; Voltus / Genus power analysis

## How to run

_To be added when this stage is set up._

## Pass criteria

Zero unwaived power-intent violations; power report reviewed for each operating mode.

## Folder convention

```text
09_lowpower/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
