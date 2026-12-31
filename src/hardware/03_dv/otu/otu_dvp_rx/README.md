# OTU DVP receiver verification

The [directed testbench](tb_otu_dvp_rx.sv) checks the [candidate receiver](../../../01_rtl/otu/otu_dvp_rx/otu_dvp_rx.v) under stalls, frame discard, VSYNC, recovery and reset. It uses a held output beat to check that pending data and markers remain stable under backpressure. The [combined bench](../tb_otu_random.sv) adds randomized camera and downstream timing with Python Golden expectations.

See the [OTU verification instructions](../README.md) for local runs and coverage definitions.
