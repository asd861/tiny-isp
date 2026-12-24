# `02_intent` — Design Intent (SDC + UPF)

> **Status:** Placeholder. No constraint or power-intent files are in this folder yet.

Timing constraints and power intent are **design inputs** read by many stages (synthesis, STA, LEC,
low-power checks, GLS, place & route). Keeping a single copy here avoids diverging versions.

| Subfolder | Contents | Read by |
| :--- | :--- | :--- |
| [`sdc/`](sdc/) | Clocks, I/O delays, clock groups, timing exceptions | `05_cdc_rdc`, `06_synth`, `08_dft`, `11_pnr`, `12_signoff` |
| [`upf/`](upf/) | Power domains, switches, isolation, power-state table | `06_synth`, `07_lec`, `09_lowpower`, `10_gls`, `11_pnr` |
