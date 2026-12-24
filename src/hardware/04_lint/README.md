# `04_lint` — RTL Lint

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Static RTL quality checks: synthesizability, width mismatches, latch inference, multi-driven nets, blocking/non-blocking misuse, naming rules.

## Inputs

- `01_rtl/` (via `01_rtl/filelist.f`)

## Outputs

- Lint report, waiver list

## Tools

Cadence JasperGold Superlint (sign-off); Verilator `--lint-only` / Icarus `-Wall` (quick local checks)

## How to run

_To be added when this stage is set up._

## Pass criteria

Zero unwaived errors and warnings; every waiver has a written reason.

## Folder convention

```text
04_lint/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
