# `01_rtl` — RTL Source

> **Status:** Placeholder. No RTL is in this folder yet.

One folder per block, one subfolder per submodule (matching `src/full_info.md` section 2.1).

```text
01_rtl/
├── filelist.f       # master file list used by every tool stage
├── common/          # synchronizers, reset sync, ICG wrappers, shared packages
├── top/             # tt_um_asd861_tiny_isp
├── cru/             # csr/cfg_if, csr/cdc_bridge, csr/reglist, in_mux
├── pmu/             # pmu_fsm, pmu_pwr_seq, pmu_clk_gen, pmu_dft_clamp
├── otu/             # otu_dvp_rx, otu_motion_guard
├── spu/             # spu_in_unpack, spu_blc_dpc, spu_wb_gain, spu_3a_stats, spu_gamma_tone, spu_sharpen_fx
└── opu/             # opu_stream_pack, opu_sync_ctrl, opu_test_pat
```

Each submodule folder will hold its `.v` / `.sv` files. Its spec lives in `../00_spec/<block>/<submodule>.md`.
