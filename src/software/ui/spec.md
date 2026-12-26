# `ui` Design Specification (Demo Harness & Interactive HTML Viewer)

> Self-contained end-to-end demo runner, self-checking verification suite, and offline HTML visualizer for the `tiny-isp` golden models.

### File List

| File | Description |
| :---- | :---- |
| `ui/__init__.py` | Package exports (`build_ui`, `run_demo`) |
| `ui/__main__.py` | CLI entry point enabling `python3 -m ui [...]` |
| `ui/run_demo.py` | Orchestrates `general` and `submodules.spu_gamma_tone`, writes `.axis`/`.memh`/`.vcd`/`.gif`/sprites/`report.json`, runs checks `(a)`–`(g)`, optionally serves `out/` over HTTP |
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
| `--width W` / `--height H` | `160` / `120` | Frame dimensions in pixels |
| `--trace-frames K\|all` | `2` | Number of frames written to `.axis`/`.memh` trace files |
| `--quick` | `False` | Fast smoke run: 1 scene (`night_street`), 8 frames |
| `--out DIR` | `out` | Output directory for traces, sprites, `report.json`, and HTML |
| `--serve PORT` | `None` | Start local `http.server` serving `--out` after building |

### 3. Output Artifacts & `window.DEMO` Data Layout

`ui/build_ui.py` injects `window.DEMO = {...}` directly into `template.html`:

- `scenes[]`: per-scene metadata (`name`, `label`, `description`, `width`, `height`, `frames`, `trace_frames`, `split_x`, `recommended_curve`), base64 PNG data URIs for `input_sprite`, `output_sprites["0".."3"]`, `split_sprite`, and compact frame-0 beat payloads read back **from the `.axis` files** (`taps.bridge`, `taps.gamma["0".."3"]`, `taps.split`).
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
| `tap` | `0` \| `1` \| `2` | Waveform inspector tap (`0`=bridge out, `1`=gamma out, `2`=split run) |
| `frame`, `beat` | integer | Jump to specific frame index and beat index |

### 5. Self-Checking Verification Properties (`(a)`–`(g)`)

Every `python3 -m ui` run enforces all seven checks per scene:

- `(a)` `general.axis.check_video_stream` returns `[]` for bridge output, all 4 gamma outputs, and the split run.
- `(b)` `beats_to_frames(frames_to_beats(f))` equals `quantize_frames(f)` pixel-for-pixel.
- `(c)` Re-encoding decoded gamma frames matches the gamma `Beat` stream.
- `(d)` Reading back every written `.axis` and `.memh` trace matches the in-memory `Beat` list.
- `(e)` `gamma_sel = 0` (Linear) output beats equal input beats.
- `(f)` Frame-0 `process_stream` (LUT16) output equals per-pixel `process_pixel` formula.
- `(g)` Hardware split run leaves every pixel with `x < split_x` completely unchanged.
- `(h)` The 4-bit chip-pin streams (`pins_in_rgb565.nib`, `pins_in_gray8.nib`, camera-like DVP timing with random stalls) read back from disk decode to the expected beats: RGB565 pins equal the stage-0 beats; GRAY8 pins equal `gray8_to565(BT.601 Y)`.

### 5.1 4-bit Chip-Pin Stream Panel

The **P** panel draws the first 3000 pin clocks of frame 0, read back from `pins_in_rgb565.nib`: `PCLK`, `VSYNC`, `HREF`, `PIX[3:0]`, and a `PIXEL` row that colors every nibble with the RGB565 pixel it belongs to. Buttons jump to the vsync pulse, the first pixel, the first horizontal blanking, and the next random stall; hovering a clock shows its phase (vertical sync / back porch / nibble k of 4 / blanking / stall) and the decoded pixel.

### 6. Offline Constraints & Robustness

- **Zero external URLs:** No CDN scripts, fonts, or network calls.
- **Self-diagnostics:** `window.onerror` captures errors into `<pre id="js-errors">`; `document.body.dataset.ready` is set to `"1"` after the first complete render.
- **Remote viewing:** Open `out/tiny_isp_demo.html` in VS Code Remote *Live Preview*, copy locally, or run `python3 -m ui --serve 8765` with `ssh -L 8765:localhost:8765 <host>`.
