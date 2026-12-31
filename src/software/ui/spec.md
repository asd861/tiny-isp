# `ui` Design Specification (Demo Harness & Interactive HTML Viewer)

> Self-contained end-to-end demo runner, self-checking verification suite, and offline HTML visualizer for the `tiny-isp` golden models.

### File List

| File | Description |
| :---- | :---- |
| `ui/__init__.py` | Package exports (`build_ui`, `run_demo`) |
| `ui/__main__.py` | CLI entry point enabling `python3 -m ui [...]` |
| `ui/run_demo.py` | Runs the bridge reference, OTU receiver and motion guard, Stage 0 unpacker, BLC/DPC, WB, 3A statistics and gamma, writes traces, statistics, sprites, GIFs and a verification report, optionally serves `out/` over HTTP |
| `ui/build_ui.py` | Packs sprites (base64 PNG), frame-0 `.axis` tap streams, 4×64 LUTs, SHA-256 manifest, and checks into `window.DEMO` inside `template.html` |
| `ui/template.html` | Dark-theme offline single-file HTML/CSS/JS viewer (zero CDN or external network dependencies) |
| `ui/spec.md` | This specification |
| `ui/tests/__init__.py` | Test package initializer |
| `ui/tests/test_ui.py` | Unit tests verifying folder specs, stub imports, `run_demo --quick`, `report.json`, and offline HTML invariants |

### 1. Functional Description

The `ui` package gives engineers, reviewers, and newcomers a single command (`python3 -m ui`) that executes the full software golden pipeline, verifies every intermediate AXI4-Stream trace against independent invariants, and produces **one self-contained HTML file** (`out/tiny_isp_demo.html`) that opens directly over `file://` or HTTP.

- **Function 1 — End-to-End Pipeline & Trace Generation:** Encodes built-in synthetic scenes (or user `.gif`, `.y4m`, PNG directories) via `general.bridge`, runs `submodules.spu_gamma_tone` across curves `0..3` plus a hardware split-screen run (`split_x = width // 2`), and writes `.axis`, `.memh`, `.vcd`, `.gif`, and lossless `_sprite.png` files under `out/<scene>/`.
- **Function 2 — Self-Checking Verification Dashboard:** Executes checks `(a)`–`(g)` per scene, computes SHA-256 digests for every generated artifact, stores results in `out/report.json`, and exits non-zero on any failure.
- **Function 3 — Interactive Offline Visualizer:** Renders animated pipeline taps, side-by-side / wipe / hardware-split comparison views, a scrollable/zoomable AXI4-Stream canvas waveform synchronized with video pixel crosshairs and raw `.axis` text diffs, interactive 6-bit tone-curve SVG plot, live luma histogram, RGB565 bit-field explainer, and copyable DV commands.

### 2. Parameters and CLI Flags

Run from `src/software/`:

| Flag | Default | Description |
| :---- | :---- | :---- |
| `--scene NAME [...]` | all built-in | Select synthetic scene(s): `night_street`, `color_ramp`, `sunset_ball` |
| `--all-scenes` | default | Run all built-in synthetic scenes |
| `--input PATH [...]` | `None` | Load user GIF, PNG directory, Y4M, still image, or (with `ffmpeg`) MP4/MOV/MKV/AVI/WEBM |
| `--fit crop\|stretch\|pad` | `crop` | Aspect-ratio handling for `--input` videos |
| `--frames N` | `24` | Number of frames per scene |
| `--en-blc` / `--en-dpc` | `0` / `0` | The UI enables each correction independently. Both default to 1 in the standalone Golden. |
| `--blc-offset` / `--dpc-thresh` | `0` / `6` | Unsigned 5-bit codes for R/B. The G channel uses twice each code. |
| `--wb-gain R G B` | `4 4 4` | RGB gain codes (0–15) before gamma. Enabling Stage 1 or using non-unity WB selects Linear for the initial view. |
| `--width W` / `--height H` | `160` / `120` | Frame dimensions in pixels |
| `--trace-frames K\|all` | `2` | Number of frames written to `.axis`/`.memh` trace files |
| `--quick` | `False` | Fast smoke run: 1 scene (`night_street`), 8 frames |
| `--out DIR` | `out` | Output directory for traces, sprites, `report.json`, and HTML |
| `--serve PORT` | `None` | Start local `http.server` serving `--out` after building |

### 3. Output Artifacts & `window.DEMO` Data Layout

`ui/build_ui.py` injects `window.DEMO = {...}` directly into `template.html`:

- Each `scenes[]` entry includes geometry, source, `blc_dpc` settings, `wb_gain`, recommended curve, PNG sprites and frame-0 data from the saved `.axis` files (`taps.bridge`, `taps.blc_dpc`, `taps.wb`, `taps.gamma["0".."3"]`, `taps.split`).
- The report's `scenes[].stats_file` points to `<scene>/stage2_3a_stats.json`. The viewer embeds that file as `scenes[].stats_3a`. It includes `width`, `height`, `split_x`, `config`, and one [3A result](../submodules/spu_3a_stats/spec.md) per video frame in both `frames` and `split_frames`, even when `--trace-frames` limits the saved pixel traces. The viewer hides the readout for older reports without this field.
- `curves`: `names` map (`0..3`) and exact `luts` (`4 × 64` integer lists from `build_lut6`).
- `report`: full `report.json` contents (`all_pass`, `checks[]`, `files[]` with byte sizes and SHA-256 digests).

### 4. Interactive Views & Deep Links

Append hash parameters to `tiny_isp_demo.html` to jump straight to any state:

```text
tiny_isp_demo.html#scene=night_street&curve=2&view=split&tap=1&frame=0&beat=0
```

| Key | Allowed Values | Effect |
| :---- | :---- | :---- |
| `scene` | scene name | Select active scene |
| `curve` | `0`–`3` | Select tone curve (`0`=Linear, `1`=sRGB, `2`=Night Vision, `3`=High-Contrast S) |
| `view` | `sbs` \| `wipe` \| `split` | Side-by-side, wipe slider, or real hardware `IS_LEFT_RAW` split-screen run |
| `tap` | `0` to `4` | Waveform inspector tap (`0`=bridge out, `4`=BLC/DPC out, `3`=WB out, `1`=gamma out, `2`=split run) |
| `frame`, `beat` | integer | Jump to specific frame index and beat index |

Tap 4 provides **Next DPC repair**. It pauses on frame 0 and visits pixels where the Stage 1 output differs from the BLC-only value. The inspector reconstructs the intermediate BLC values for the three input pixels and reads the output from the saved trace.

### 5. Self-Checking Verification Properties

Every run checks the following properties per scene.

- `(a)` `general.axis.check_video_stream` returns `[]` for bridge output, all 4 gamma outputs, and the split run.
- `(b)` `beats_to_frames(frames_to_beats(f))` equals `quantize_frames(f)` pixel-for-pixel.
- `(c)` Re-encoding decoded gamma frames matches the gamma `Beat` stream.
- `(d)` Reading back every written `.axis` and `.memh` trace matches the in-memory `Beat` list.
- `(e)` `gamma_sel = 0` (Linear) output beats equal the WB output.
- BLC/DPC and WB preserve framing and sidebands. Each stage's saved traces must match the Python output. The split run preserves the original left side. The first processed column may differ from the ordinary run because DPC sees a raw left neighbor.
- The 3A tap samples even columns on even rows and skips `LEFT_RAW` pixels. Every frame must yield `width × height / 4` samples in the full run and `width × height / 8` in the half-width split run.
- `(f)` Frame-0 `process_stream` (LUT16) output equals per-pixel `process_pixel` formula.
- `(g)` Hardware split run leaves every pixel with `x < split_x` completely unchanged.
- `(h)` The 4-bit chip-pin streams (`pins_in_rgb565.nib`, `pins_in_gray8.nib`, camera-like DVP timing with random stalls) read back from disk decode to the expected beats: RGB565 pins equal the stage-0 beats; GRAY8 pins equal `gray8_to565(BT.601 Y)`.
- `(i)` Replay both saved pin traces through [the OTU receiver](../submodules/otu_dvp_rx/spec.md) using six `clk_opp` cycles per sample with the rising edge at offset 3. Verify pixels, frame and line markers and read back `otu_rgb565.axis/.memh` and `otu_gray8.axis/.memh`. The same traces feed the direct unpacker at one clock per tuple. The writer pads only frame boundaries to leave at least 96 clocks from the previous frame’s final active nibble to the next VSYNC active edge on both paths. Each complete VSYNC level lasts at least two clocks. See the [CRU input rules](../../hardware/00_spec/cru/in_mux/in_mux.md).
- `(j)` Check [the motion guard](../submodules/otu_motion_guard/spec.md) independently for RGB565 and Gray8. The first frame seeds the reference. On each subsequent frame, any absolute difference of at least 64 Q8.4 codes (four gray levels at the default threshold) must produce a wake request.

### 5.1 4-bit Chip-Pin Stream Panel

Panel **P** shows up to 3000 pin clocks of frame 0 from `pins_in_rgb565.nib` or `pins_in_gray8.nib`. The clock is a sampling guide. Each HREF-active clock supplies four bits. Use the single-clock controls to inspect **ASSEMBLY** during active samples and gaps. **NIBBLES** shows the whole group with the current digit in brackets. **GOLDEN RGB565** and the SOF/EOL labels come from the matching `stage0_in_unpack_*.axis` file for completed groups. An older report without that file displays a preview.

The format buttons change only this inspector. The full-color pipeline uses the [Stage 0](../submodules/spu_in_unpack/spec.md) RGB565 output, checked against the original bridge trace. The separate split run passes packed video through the OTU input at `SPLIT_X = width / 4` and bypasses processing on the left half. Gray8 output can be viewed in `stage0_in_unpack_gray8.gif`. Only the requested trace frames are saved as numeric data.

The OTU motion table below the waveform shows both input formats for the requested trace frames. The report and offline viewer use `scenes[].otu.RGB565` and `scenes[].otu.GRAY8`. Each row contains `signature` (top left, top right, bottom left and bottom right), `max_delta` (null on the first frame) and `motion_hit`. The table divides the Q8.4 codes by 16 to display gray levels.

### 5.2 3A frame statistics

The readout under the video follows playback and the frame slider. Side-by-side and wipe views use the full frame. Hardware split uses only the processed right half of the split run. At 160 × 120 the sample count therefore changes from 4,800 to 2,400.

The tap observes WB output before gamma. Changing the tone curve leaves the 3A values unchanged. Mean Y and mean R, G and B use a 0–255 scale. Dark and bright counts include samples with Y ≤ 15 and Y ≥ 240, respectively. The model sets `auto_ae_en=0` and `prev_ae_delta=0` for both runs so these measurements never change the selected gains.

### 6. Offline Constraints & Robustness

- **Zero external URLs:** No CDN scripts, fonts, or network calls.
- **Self-diagnostics:** `window.onerror` captures errors into `<pre id="js-errors">`; `document.body.dataset.ready` is set to `"1"` after the first complete render.
- **Remote viewing:** Open `out/tiny_isp_demo.html` in VS Code Remote *Live Preview*, copy locally, or run `python3 -m ui --serve 8765` with `ssh -L 8765:localhost:8765 <host>`.
