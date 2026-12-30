# `00_spec` — Hardware Specifications

> **Status:** Placeholder. No module specs are written here yet.

This folder is the **single source of truth** for hardware specs. Software golden-model specs in
`src/software/submodules/<module>/spec.md` will keep only their Python API and link here.

## How to write a module spec

1. Copy [`../Module_Design_Spec_Template.md`](../Module_Design_Spec_Template.md).
2. Keep its section order and headings exactly: File List, 1. Functional Description,
   2. Parameters and Interface Signals, 3. Input Data Layout, 4. Output Data Layout,
   5. Computation Process.
3. Write the Functional Description in plain language that someone outside the team can understand.

## Planned layout

```text
00_spec/
├── chip_top.md            # top level: pins, blocks, clocks, resets, power domains
├── cru/cru.md             # CRU top level
├── cru/in_mux/in_mux.md
├── cru/csr/<submodule>/<submodule>.md   # cfg_if, cdc_bridge, reglist
├── pmu/<submodule>/<submodule>.md
├── otu/<submodule>.md
├── spu/<submodule>.md     # e.g. spu/spu_gamma_tone.md
└── opu/<submodule>.md
```
