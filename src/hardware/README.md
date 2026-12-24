# `tiny-isp` Hardware Flow

> **Status:** Directory skeleton only. Every folder below is a placeholder until its stage is set up.
> Software golden models and the demo UI live in [`../software/`](../software/).

The hardware tree is organized **by flow stage**, numbered in the order the design moves through them.
Only `01_rtl/` and `03_dv/` have one subfolder per block and submodule; the other stages run on the
block or chip level.

## Flow

```mermaid
flowchart LR
    SPEC["00_spec"] --> RTL["01_rtl"]
    INTENT["02_intent<br/>SDC + UPF"] -.-> SYN
    RTL --> DV["03_dv"]
    RTL --> LINT["04_lint"]
    RTL --> CDC["05_cdc_rdc"]
    RTL --> SYN["06_synth"]
    SYN --> LEC["07_lec"]
    SYN --> DFT["08_dft"]
    DFT --> LP["09_lowpower"]
    DFT --> GLS["10_gls"]
    DFT --> PNR["11_pnr"]
    PNR --> SO["12_signoff"]
    SO --> OUT["repo-root gds/ lef/ gl/"]
```

## Folders

| Folder | Stage | Contents |
| :--- | :--- | :--- |
| [`00_spec/`](00_spec/) | Specification | Chip and per-module hardware specs, written from [`Module_Design_Spec_Template.md`](Module_Design_Spec_Template.md) |
| [`01_rtl/`](01_rtl/) | RTL | `common/`, `top/`, and one folder per block (`cru`, `pmu`, `otu`, `spu`, `opu`) with one subfolder per submodule |
| [`02_intent/`](02_intent/) | Design intent | `sdc/` timing constraints and `upf/` power intent, shared by every later stage |
| [`03_dv/`](03_dv/) | Simulation & verification | Same block/submodule layout as `01_rtl/`; reuses golden traces from `../software/` |
| [`04_lint/`](04_lint/) | Lint | RTL static checks |
| [`05_cdc_rdc/`](05_cdc_rdc/) | CDC / RDC | Clock- and reset-domain crossing checks |
| [`06_synth/`](06_synth/) | Synthesis | Netlist, front-end STA, area and power |
| [`07_lec/`](07_lec/) | LEC | Logic equivalence: RTL vs netlist, pre- vs post-DFT, pre- vs post-layout |
| [`08_dft/`](08_dft/) | DFT | Scan insertion, ATPG, coverage |
| [`09_lowpower/`](09_lowpower/) | Low power | Power-intent verification and power analysis |
| [`10_gls/`](10_gls/) | GLS | Gate-level simulation |
| [`11_pnr/`](11_pnr/) | Place & route | Floorplan, placement, CTS, routing |
| [`12_signoff/`](12_signoff/) | Sign-off | Multi-corner STA, IR drop, DRC/LVS, TT precheck |

## Conventions

- Stage folders `04_*` to `12_*` share one layout: `README.md`, `Makefile`, `scripts/`, `waivers/`,
  `reports/`, and a git-ignored `work/`.
- Folder names use underscores (`03_dv`, not `03-dv`) so Python (cocotb) and Tcl can use them directly.
- `.gitkeep` files only keep empty folders in git; delete them once real files are added.

## Tiny Tapeout files that stay where they are

The Tiny Tapeout CI reads fixed paths, so these are **not** moved into this tree:

| Path | Why it stays |
| :--- | :--- |
| `info.yaml`, `src/project.v` | `source_files` currently lists `project.v` (bring-up stub). Tiny Tapeout accepts paths into subfolders of `src/`, so `info.yaml` will point to `hardware/01_rtl/...` once real RTL exists. |
| `test/` | Run by the TT `test.yaml` workflow (cocotb + Icarus). |
| `gds/`, `lef/`, `gl/` | Read by `custom_gds@ttsky27a` and `precheck@ttsky27a`; final outputs of `11_pnr/` / `12_signoff/` are copied here. |
| `pnr/` | Current Genus/Innovus bring-up flow. Not used by TT CI, but its scripts use paths relative to `pnr/`; it moves into `11_pnr/` only after the flow can be re-run and re-verified. |
