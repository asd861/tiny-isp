# `tiny-isp` Software Golden-Model Specification

> **Scope**: Three-pillar project architecture, per-folder specification index, AXI4-Stream Video dataflow, and Design Verification (DV) contract for `tiny-isp/src/software/`.  
> **Hardware source of truth**: [../full_info.md](../full_info.md) (§1.2, §2.1, §3.2) and [../../docs/register_map.md](../../docs/register_map.md).  
> **Trace format authority**: [general/spec.md](general/spec.md) (authoritative specification for `.axis`, `.memh`, `.vcd`, `.nib`, and RGB565 packing).

---

## 1. Purpose & Design Constraints

This directory is the **bit-exact Python golden reference model** for the `tiny-isp` Tiny Tapeout SKY130 Mini-ISP chip (`tt_um_asd861_tiny_isp`, 0 multipliers, 0 line buffers, II = 1).

| Constraint | Value |
| :--- | :--- |
| Runtime | Python **3.6.8** + **Pillow 5.1.1** only (no numpy, cv2, ffmpeg, pytest, or flask) |
| Test framework | Python standard library `unittest` |
| Default frame geometry | `160 × 120` (matches `FRAME_W_DIV4=0x28`, `FRAME_H_DIV4=0x1E` reset values) |
| Internal pixel format | **RGB565**: `tdata[15:0] = {R[4:0], G[5:0], B[4:0]}` |
| Stream semantics | Transaction-level AXI4-Stream Video (`Beat(tdata, tuser, tlast)`), frame-major → row-major → left-to-right |
| Split-screen marker | `TUSER[1]` (`IS_LEFT_RAW = 2`): when set, every ISP stage passes `tdata` unchanged |
| Frame start / line end | `TUSER[0]` (`SOF = 1`) on first pixel of each frame; `TLAST` (`EOL = 1`) on last pixel of each row |

---

## 2. Three-Pillar Layout & Per-Folder Spec Index

Every component lives in its own folder with its own `spec.md`, Python package, and `tests/` suite:

1. **`general/`** — Shared AXI4-Stream Video protocol, RGB565 helpers, video/scene I/O bridge, and provisional 4-bit nibble mapping.
2. **`ui/`** — End-to-end demo runner (`python3 -m ui`), self-checking verification suite, and single-file offline HTML visualizer.
3. **`submodules/`** — One dedicated folder per chip video/ISP submodule (`OTU`, `SPU`, `OPU`).

| Folder | Maps to RTL | Status | Folder Spec | Summary |
| :--- | :--- | :---: | :---: | :--- |
| `general/` | Bus contract & TB I/O | **Implemented** | [general/spec.md](general/spec.md) | `axis`, `rgb565`, `bridge`, `video_io`, `scenes`, provisional `nibble`, CLI (`python3 -m general`) |
| `ui/` | Harness & offline viewer | **Implemented** | [ui/spec.md](ui/spec.md) | `run_demo.py`, `build_ui.py`, `template.html`, `report.json`, CLI (`python3 -m ui`) |
| `submodules/spu_gamma_tone/` | `SPU` Stage 3 | **Implemented** | [spu_gamma_tone/spec.md](submodules/spu_gamma_tone/spec.md) | 6-bit piecewise shift-add tone curves (Linear, sRGB, Night Vision, High-Contrast S), LUTs, DV `vectors/` |
| `submodules/spu_blc_dpc/` | `SPU` Stage 1 | **Spec Ready** | [spu_blc_dpc/spec.md](submodules/spu_blc_dpc/spec.md) | Black-level subtraction + 1×3 horizontal same-sign spike DPC filter (stub) |
| `submodules/spu_wb_gain/` | `SPU` Stage 2 | **Spec Ready** | [spu_wb_gain/spec.md](submodules/spu_wb_gain/spec.md) | Q2.2 shift-and-add RGB digital gain with saturation and Auto-AE offset (stub) |
| `submodules/spu_sharpen_fx/` | `SPU` Stage 4 | **Spec Ready** | [spu_sharpen_fx/spec.md](submodules/spu_sharpen_fx/spec.md) | 1×3 high-pass sharpening with coring, edge outline, grayscale, night-vision green (stub) |
| `submodules/spu_in_unpack/` | `SPU` Stage 0 | **Spec Draft** | [spu_in_unpack/spec.md](submodules/spu_in_unpack/spec.md) | 4-bit RGB565 / Gray8 nibble unpacking, `col_cnt`/`row_cnt`, `is_left_raw` generation (stub) |
| `submodules/spu_3a_stats/` | `SPU` side-band | **Spec Draft** | [spu_3a_stats/spec.md](submodules/spu_3a_stats/spec.md) | 1/4-subsampled AE mean, clip counts, AWB channel means, hysteresis Auto-AE update (stub) |
| `submodules/otu_dvp_rx/` | `OTU` front-end | **Implemented** | [otu_dvp_rx/spec.md](submodules/otu_dvp_rx/spec.md) | 2-FF `cam_pclk` oversampling DVP camera receiver to 16-bit AXI4-Stream, polarity and spacing checks |
| `submodules/otu_motion_guard/` | `OTU` motion wake | **Implemented** | [otu_motion_guard/spec.md](submodules/otu_motion_guard/spec.md) | 48-bit (4×12-bit) quadrant luminance signature and motion wake trigger with shift-normalized sample means |
| `submodules/opu_stream_pack/` | `OPU` output | **Spec Draft** | [opu_stream_pack/spec.md](submodules/opu_stream_pack/spec.md) | 1:1 symmetric 4-bit nibble output packer and `opu_frame_done` pulse (stub) |
| `submodules/opu_test_pat/` | `OPU` self-test | **Spec Draft** | [opu_test_pat/spec.md](submodules/opu_test_pat/spec.md) | Hardware color-bar bring-up test pattern generator (stub) |

---

## 3. Pipeline & Trace Tap Diagram

```mermaid
flowchart LR
    SRC["Video Source<br/>(synthetic / GIF / PNG / Y4M)"]
    BR_E["general.bridge<br/>frames_to_beats"]
    TAP0(["Tap 0<br/>stage0_bridge_out.axis / .memh"])
    GAM["submodules.spu_gamma_tone<br/>process_stream<br/>(en_gamma, gamma_sel)"]
    TAP1(["Tap 1<br/>stage1_gamma_selN.axis / .memh"])
    SPLIT(["Tap 2 (Split)<br/>split_gamma_selK.axis"])
    BR_D["general.bridge<br/>beats_to_frames"]
    OUT["ui / Outputs<br/>(GIF, sprite PNG, HTML UI)"]

    SRC --> BR_E
    BR_E -->|"AXI4-Stream RGB565<br/>TDATA[15:0] TUSER[1:0] TLAST"| TAP0
    TAP0 --> GAM
    GAM -->|"AXI4-Stream RGB565<br/>tuser/tlast preserved"| TAP1
    GAM -.->|"split_x = W/2<br/>TUSER[1]=1 bypassed"| SPLIT
    TAP1 --> BR_D
    BR_D --> OUT
```

When additional `submodules/spu_*` stages are implemented, they insert sequentially between `TAP0` and `TAP1` using the exact same `Beat` list contract and expose per-stage golden traces (`stage{k}_{name}.axis` / `.memh`).

---

### OTU checks in the shared UI

The [receiver](submodules/otu_dvp_rx/spec.md) and [guard](submodules/otu_motion_guard/spec.md) use the traced frames for both RGB565 and Gray8. The receiver converts raw PCLK samples into RGB565 beats. The guard consumes the same beats and reports frame-end motion separately. See the [motion specification](submodules/otu_motion_guard/spec.md).

## 4. Verification & DV Flow (Golden Traces → cocotb Scoreboard)

1. **Generate golden traces & HTML UI** (from `src/software/`):
   ```bash
   python3 -m ui --frames 24 --trace-frames 2
   ```
   Produces under `out/<scene>/`:
   - `stage0_bridge_out.axis` and `.memh` (stimulus for RTL DUT)
   - `stage1_gamma_sel{0..3}.axis` and `.memh` (expected output for each `gamma_sel`)
   - `split_gamma_sel{K}.axis` (expected output with `TUSER[1]=1` on `x < width//2`)
   - `frame0_bridge.vcd` (cycle-level AXI4-Stream waveform at 24 MHz with `stall_prob=0.25`)
   - `pins_in_rgb565.nib` / `pins_in_gray8.nib` (4-bit chip-pin stimulus with camera-like DVP timing)
   - `out/report.json` (machine-readable PASS/FAIL checks and SHA-256 digests)
2. **Drive RTL in Verilog / cocotb**:
   - Verilog testbenches can load stimulus directly via `$readmemh("stage0_bridge_out.memh", mem)` where each 5-hex-digit word encodes `(tlast << 18) | (tuser << 16) | tdata`.
   - cocotb scoreboards parse `.axis` files using `general.axis.read_trace()` and verify every handshaken cycle (`TVALID && TREADY`) against the golden `Beat` sequence with `general.axis.compare_beats(expected, actual, width, height)`.
3. **Self-checking properties verified on every `python3 -m ui` run**:
   - `(a)` `check_video_stream` passes for bridge output and all gamma outputs.
   - `(b)` `beats_to_frames(frames_to_beats(f))` equals `quantize_frames(f)` pixel-for-pixel.
   - `(c)` Re-encoding decoded gamma frames reproduces the exact gamma `Beat` stream.
   - `(d)` Every `.axis` and `.memh` file read back from disk equals the in-memory `Beat` list.
   - `(e)` `gamma_sel=0` (Linear) output beats equal input beats exactly.
   - `(f)` Frame-0 `process_stream` (LUT16) output matches per-pixel `process_pixel` formula.
   - `(g)` Split-screen run leaves every pixel with `x < split_x` completely unchanged.
   - `(h)` 4-bit chip-pin streams (`pins_in_rgb565.nib`, `pins_in_gray8.nib`) decode back to the expected beats.
   - `(i)` DVP decoding yields the expected pixels, markers and trace readback in both formats.
   - `(j)` OTU signatures and frame-end requests agree with the default threshold and reference rules.

---

## 5. Trace Format Authority

See **[general/spec.md](general/spec.md)** for the authoritative `.axis`, `.memh`, `.vcd`, `.nib`, RGB565↔RGB888 conversion, and `TUSER`/`TLAST` framing specification. All submodules must import `general.axis` rather than re-implementing parsers or packers.

---

## 6. How to Implement or Add a Submodule

1. **Follow the per-submodule folder layout**:
   ```text
   src/software/submodules/<module_name>/
   ├── __init__.py
   ├── __main__.py        # CLI: `python3 -m submodules.<module_name> run --in ... --out ...`
   ├── <core>.py          # Pure Python 3.6.8 implementation + docstrings
   ├── spec.md            # Filled from src/hardware/Module_Design_Spec_Template.md
   ├── vectors/           # Optional committed golden test vectors
   └── tests/
       ├── __init__.py
       └── test_<core>.py # stdlib unittest suite
   ```
2. **Implement the `process_stream` contract**:
   ```python
   from general.axis import Beat, TUSER_LEFT_RAW

   def process_stream(beats, en_stage=1, ...):
       """Return a new list of Beat preserving tuser and tlast.

       When en_stage == 0 or (beat.tuser & TUSER_LEFT_RAW), pass beat.tdata unchanged.
       """
   ```
3. **Register & wire into verification**:
   - Remove `STATUS = "planned"` once implemented and update `ui/tests/test_ui.py` and the status table above.
   - Verify `python3 -m unittest discover -s . -t . -p 'test_*.py'` discovers and passes all tests.
   - Add a tap and self-checks in `ui/run_demo.py`, then expose the tap in `ui/build_ui.py` and `ui/template.html`.
