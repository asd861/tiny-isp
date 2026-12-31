# `otu_motion_guard` Design Specification

[OTU 接线与集成条件](otu.md)

> **Interface** — All 11 ports follow the [upstream specification](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/software/submodules/otu_motion_guard/spec.md#2-parameters-and-interface-signals). The symmetric sample grid and shared accumulators are local implementation choices. Physical area and timing remain to be verified.
>
> **Power domain** — PD_CAM_RX. See [architecture](../../../full_info.md), [register map](../../../../docs/register_map.md) and [power modes](../../../../docs/low_power.md).

### File List

| File | Description |
| :---- | :---- |
| [otu_motion_guard.v](../../01_rtl/otu/otu_motion_guard/otu_motion_guard.v) | Passive stream monitor and registered frame-end event |
| [motion_guard.py](../../../software/submodules/otu_motion_guard/motion_guard.py) | Transaction-level reference |
| [test_motion_guard.py](../../../software/submodules/otu_motion_guard/tests/test_motion_guard.py) | Golden-model tests including threshold boundaries and maximum frame geometry |
| [Verification directory](../../03_dv/otu/otu_motion_guard/) | Hardware testbench location |

### 1. Functional Description

The camera monitor divides a picture into four equal regions and compares the average brightness of a symmetric selection of points in each region with the same region in the preceding picture. This lets the rest of the image processor remain off while the camera watches a quiet scene.

- The first complete picture after reset supplies a reference.
- A change in either direction that reaches the threshold in any region produces a wake request for one clock cycle.
- Every completed picture replaces the reference, including pictures that cause a wake request. Lighting changes can cause a request. Movement that leaves regional averages unchanged can go undetected.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

There are no compile-time parameters. The following settings are inputs from the [register block](../cru/csr/reglist/reglist.md).

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `MOTION_THRESH` | `0x10` | Unsigned threshold in quarter grey levels, 0 through 255 |
| `FRAME_W_DIV4` | `0x28` | Frame width divided by four, 1 through 255 |
| `FRAME_H_DIV4` | `0x1E` | Frame height divided by four, 1 through 255 |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | Rising-edge camera-domain clock derived from clk_opp |
| `rst_n` | input | 1 | Asynchronous active-low reset, released synchronously by the parent |
| `s_axis_tdata` | input | 16 | RGB565 data from otu_dvp_rx |
| `s_axis_tvalid` | input | 1 | Source presents a valid beat |
| `s_axis_tready` | input | 1 | Observed acceptance at the active sink |
| `s_axis_tuser` | input | 2 | Bit 0 marks the first pixel of the frame. Bit 1 must be zero |
| `s_axis_tlast` | input | 1 | Last pixel in each row |
| `cfg_motion_thresh` | input | 8 | Threshold observed at the final pixel handshake |
| `cfg_frame_w_div4` | input | 8 | Width setting |
| `cfg_frame_h_div4` | input | 8 | Height setting |
| `motion_hit` | output | 1 | Registered request to the power manager and register block |

Geometry must remain stable and nonzero while the block is enabled. Change it in SLEEP. The threshold is an immediate register. The reference samples its pre-edge value at the final handshake. A simultaneous register write using nonblocking assignment takes effect after that edge. A Python stream call assumes one threshold throughout. To model changes, compare consecutive signatures explicitly with the threshold observed at each frame end.

### 3. Input Data Layout

```text
TDATA      15            11 10               5 4              0
           +--------------+-------------------+----------------+
           |     R5       |       G6          |       B5       |
           +--------------+-------------------+----------------+
Position       x < W/2          x >= W/2
 y < H/2          TL               TR
 y >= H/2         BL               BR
```

- The [DVP receiver](otu_dvp_rx.md#3-input-data-layout) handles camera sampling. At the camera input, each VSYNC level lasts at least two clocks. The next active VSYNC edge must follow the last valid nibble sample by at least 96 clocks. The guard takes its frame boundaries from accepted stream markers.
- Frames are row-major. Both dimensions are multiples of four in 4 through 1020. Gray8 has already been converted to RGB565. No original grey byte is available here.
- Advance only when both valid and ready are high. Ignore transfers marked with the illegal split-screen bit. A stalled pixel must remain stable until accepted. This block observes the handshake and never generates ready.
- The accepted first pixel starts a fresh accumulation at (0,0). A premature start discards the partial picture and preserves the most recent complete reference. After reset or completion, disregard unmarked pixels until a start. Legal rows end at x = W − 1. A complete frame ends on an accepted row-end marker at (W − 1, H − 1). Other malformed sequences are outside the RTL contract. The Python model rejects malformed inputs.
- In OV_WATCH_LP the backend is off. The parent must provide a live local acceptance path independent of the isolated backend. In OV_CAPTURE_HP observe the actual downstream handshake. The receiver handles blocked pixels. The parent handles wake handoff and ensures the sink can accept the camera rate.

### 4. Output Data Layout

The only external output is `motion_hit`. On the clock edge accepting the final pixel the block stores the current four values, updates reference validity and registers the event from the old reference comparison. The pulse lasts until the next rising edge or reset. A stall after the final pixel does not extend it.

```text
Rising edge                     k-1        k         k+1
final pixel valid                1         1          0
ready                            0         1          0
motion_hit after edge            0         1          0
reference after edge            old       new        new
```

The example assumes a valid reference and a threshold crossing. Internally `prev_tl`, `prev_tr`, `prev_bl`, `prev_br` are unsigned 12-bit Q8.4 values in that order. `prev_valid` is cleared by reset. The register block separately captures the one-cycle event, holds the sticky status and drives the interrupt. The power manager controls power sequencing. The [top level](otu.md) forwards the pulse to both consumers.

### 5. Computation Process

```text
accepted input -> position within quadrant -> symmetric sample selector
RGB565 -> channel replication -> shift/add luma ----> gated contribution
                                                           |
                         two 14-bit accumulators <--- shared adder
                                   |
                           fixed shift to Q8.4
                                   |
           end of upper half -> store TL/TR, clear accumulators
           end of lower half -> compare all four codes and commit
```

**Sample coordinates.** For one image axis let `d` be its configured length in units of four pixels. A quadrant spans `2d` pixels along that axis. Use the same local coordinates in both halves. When d is 1 or 2, select all positions. When d is 3 select 0, 2, 3, 5. For d of 4 or more, take the four positions below and their reflections about the quadrant center. All shifts are constant, and intermediate values have 11 bits.

```text
p0 = d >> 3
p1 = (d + (d << 1)) >> 3
p2 = (d + (d << 2)) >> 3
p3 = ((d << 3) - d) >> 3
mirror(p) = (d << 1) - 1 - p
```

An accepted pixel contributes only at an intersection of selected rows and columns. All accepted pixels advance the position tracker. The receiver still delivers the complete video stream. One quadrant uses N = 4, 8, 16, 32 or 64 samples. The number of samples is implicit in the sum of the two base-two count exponents. There is no width-by-height datapath.

**Luma and scaling.** Replicate the top three bits of R5/B5 and top two bits of G6 to produce unsigned 8-bit channels. Fixed shift/add networks implement weights 77, 150 and 29. Retain all 16 bits of the weighted sum through the final right shift by eight. The maximum luma is 255. A 14-bit sum S holds up to 16,320. For the five values of N in ascending order, form the Q8.4 code by selecting `S << 2`, `S << 1`, `S`, `S >> 1` or `S >> 2`. This rounds down once, preserving the exact mean of the selected pixels to four fractional bits. Cap the widened result at 4,080 before taking 12 bits.

**Register reuse.** At SOF restart the running sums, counting the first pixel only if selected. At the upper half's final handshake, include that beat if selected, snapshot the two 12-bit upper codes and clear both sums. Reuse those registers for the lower half. At EOF, include the current contribution exactly once and compare TL, TR, BL and BR with the previous complete reference. Compute unsigned absolute differences by subtracting the smaller code from the larger. With a valid reference any delta at least `cfg_motion_thresh << 2` triggers one cycle of motion_hit. A premature SOF never overwrites the last complete reference. There is no frame-end calculation stall or extra latency.

**Scope.** The 123-bit guard contains 28 running-sum bits, 24 upper code bits, 48 previous reference bits, 20 coordinate bits and three control bits. The receiver adds 60 bits. The structural top adds none, for a total of 183 bits. [Lint](../../04_lint/scripts/otu_lint.py) checks RTL arithmetic and Yosys cells before technology mapping. [Grid tests](../../03_dv/otu/otu_motion_guard/tb_otu_grid.sv) exercise the full axis setting range. The sampled result can differ from a full-quadrant mean, particularly for small objects. Physical timing and power still require technology-specific verification.
