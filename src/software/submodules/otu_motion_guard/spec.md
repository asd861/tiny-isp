# `otu_motion_guard` Python API

[Hardware specification and sampling rules](../../../hardware/00_spec/otu/otu_motion_guard.md) · [Trace formats](../../general/spec.md)

## Motion detection

Supply an iterable of accepted [`general.axis.Beat`](../../general/axis.py) values, row-major RGB565. Exclude idle or stalled cycles. The width and height arguments are pixel counts, each a multiple of 4 from 4 to 1020. The default chip geometry is 160 × 120. `TUSER[0]` marks the first pixel, `TUSER[1]` must be clear at the OTU tap, and `TLAST` marks the last pixel of every row.

Malformed AXI framing, incomplete frames, invalid frame geometry and out-of-range register or signature values raise `ValueError`. Inputs use the RGB565 values produced by the receiver, including for Gray8 cameras. The original Gray8 byte is unavailable at this tap.

## Results

- `compute_quadrant_signature(beats, width, height)` expects exactly one frame and returns a tuple in top-left, top-right, bottom-left, bottom-right order. Every entry represents sampled average luma as unsigned 8.4 fixed point. Divide each code by 16 to obtain grey levels.
- `detect_motion(prev_sig, cur_sig, motion_thresh=0x10)` returns a boolean. Use `None` for the first reference. Each supplied signature must have four 12-bit integer fields.

A hit requires a valid reference and at least one quadrant with `abs(current - previous) >= (motion_thresh << 2)`. The threshold ranges from 0 to 255. The default 16 corresponds to four gray levels. After each complete frame the current signature becomes the next reference. The sample grid can miss changes outside the sampled positions.

## Command line

The CLI handles multiple frames internally. Only `compute_quadrant_signature` and `detect_motion` are public functions.

Run these commands from `src/software/`. The CLI reads [the common trace format](../../general/spec.md) and writes one JSON entry per frame, starting at index 0. The report includes `quadrant_order`, `motion_thresh`, geometry and a `frames` array with `frame`, `signature_q8_4` and `motion_hit`.

```sh
python3 -m submodules.otu_motion_guard run --in input.axis --out out/motion.json --motion-thresh 0x10
python3 -m unittest submodules.otu_motion_guard.tests.test_motion_guard
```
