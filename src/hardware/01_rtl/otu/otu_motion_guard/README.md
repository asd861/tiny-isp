# otu_motion_guard

[Functional reference RTL](otu_motion_guard.v) for the camera motion guard. The output is a one-clock wake request on a qualifying frame's final accepted pixel. See the [hardware specification](../../../00_spec/otu/otu_motion_guard.md) for the handshake and reset contract, [Python model](../../../../software/submodules/otu_motion_guard/motion_guard.py) for arithmetic and [verification directory](../../../03_dv/otu/otu_motion_guard/) for simulation.

The guard checks the symmetric sample grid only for motion statistics. Two 14-bit accumulators are reused at the half-frame boundary. Fixed shifts map 4/8/16/32/64 selected luminances to Q8.4. Full video resolution and the timing of motion_hit are preserved. See [sampling tests](../../../03_dv/otu/otu_motion_guard/tb_otu_grid.sv).
