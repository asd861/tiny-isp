# `12_signoff` — Sign-Off

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Multi-corner STA, IR-drop, DRC/LVS and the Tiny Tapeout precheck on the final layout.

## Inputs

- Outputs of `11_pnr/`
- repo-root `gds/`, `lef/`, `gl/`

## Outputs

- Sign-off STA / DRC / LVS / precheck reports

## Tools

Cadence Tempus, Voltus, Quantus, Pegasus; Magic / KLayout / Netgen + TT precheck

## How to run

_To be added when this stage is set up._

## Pass criteria

All sign-off checks clean; TT precheck passes.

## Folder convention

```text
12_signoff/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
