# `otu_dvp_rx` — RTL

[Candidate implementation](otu_dvp_rx.v) · [Design specification](../../../00_spec/otu/otu_dvp_rx.md) · [Verification](../../../03_dv/otu/otu_dvp_rx/)

The width input comes from the CRU frame-width setting. The receiver holds a stalled beat, discards the damaged frame tail and resynchronizes on VSYNC. Integration must supply a valid sink in watch mode and verify input timing.
