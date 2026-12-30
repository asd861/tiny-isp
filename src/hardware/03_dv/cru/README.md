# `03_dv/cru` — Tests for Control & register unit (PD_AON)

> **Status:** All tests pass in VCS Y-2026.03 (2026-12-30).

One folder per test, each with `run_vcs.sh` (min and max sets):

| Folder | Tests |
| :---- | :---- |
| `csr/cfg_if`, `csr/cdc_bridge`, `csr/reglist`, `in_mux` | One submodule each |
| `csr/chain` | The three `csr` modules together, through the host pins |
| `top` | The complete `cru`, plus a check that `cru.v` has no logic |
