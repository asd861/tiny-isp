# Motion guard RTL verification

The [self-checking testbench](tb_otu_motion_guard.sv) uses small directed frames and checks each reference register and the wake output after every clock. It requires SystemVerilog and the [motion guard RTL](../../../01_rtl/otu/otu_motion_guard/otu_motion_guard.v). No vectors or external Python packages are needed.

An 8×8 frame has exactly 16 pixels in each quadrant. Its 8.4 mean code equals the sum of the 16 luma values. Precomputed RGB565 stimuli therefore exercise the exact difference codes 63, 64 and 65 in both directions for all four quadrants. The bottom-right vectors place the critical sample on the final beat. The test also covers black, white, zero and maximum thresholds, threshold changes at the final handshake, held SOF and EOL, invalid cycles, early SOF, reset during a partial frame and first-reference suppression.

Run from this directory with Icarus Verilog on PATH.

```sh
iverilog -g2012 -s tb_otu_motion_guard -o motion.vvp ../../../01_rtl/otu/otu_motion_guard/otu_motion_guard.v tb_otu_motion_guard.sv
vvp motion.vvp
```

A passing run prints `PASS otu_motion_guard`. A mismatch calls `$fatal(1, ...)`. This unit test does not drive the camera pins or verify power control.

The [grid bench](tb_otu_grid.sv) checks all 65,280 legal local positions along a quadrant axis and runs 19 shapes including nonuniform 160×120 content. It stresses the half-frame accumulator handoff and compares against an independent arithmetic oracle. See the [automated suite](../README.md).
