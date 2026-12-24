# `10_gls` — Gate-Level Simulation

> **Status:** Placeholder. Nothing is implemented in this folder yet.

## Purpose

Re-run selected DV tests on gate-level netlists (zero-delay and SDF-annotated) to catch X-propagation, reset and timing issues missed at RTL.

## Inputs

- Netlists from `06_synth/`, `08_dft/`, `11_pnr/`
- tests from `03_dv/`
- SDF from `11_pnr/` / `12_signoff/`

## Outputs

- GLS logs, waveforms, pass/fail summary

## Tools

Cadence Xcelium / Synopsys VCS (SDF, UPF-aware); Icarus Verilog + cocotb (functional GLS)

## How to run

_To be added when this stage is set up._

## Pass criteria

Selected tests pass on every netlist with no unexplained X.

## Folder convention

```text
10_gls/
├── README.md     # this file: purpose, inputs, outputs, how to run, pass criteria
├── Makefile      # (planned) single entry point: make run / make clean
├── scripts/      # tool scripts (Tcl, etc.), tracked in git
├── waivers/      # waived violations, each with a written justification
├── reports/      # key summary reports only, tracked in git
└── work/         # tool run directory, git-ignored
```
