# `03_dv` — Simulation & Verification

> **Status:** Placeholder. No testbenches are in this folder yet.

Same block/submodule layout as `01_rtl/`, so every RTL submodule has a matching test folder.

```text
03_dv/
├── common/          # AXI4-Stream driver/monitor/scoreboard, golden-trace reader
├── top/             # chip-level tests through the Tiny Tapeout pins
├── cru/ pmu/ otu/ spu/ opu/
│   └── <submodule>/ # unit testbench for 01_rtl/<block>/<submodule>
```

Expected results come from the bit-exact golden models in `src/software/` (`.axis` / `.memh` traces).
The repo-root `test/` folder stays as the Tiny Tapeout CI entry point.
