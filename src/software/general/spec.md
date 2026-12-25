# `general` Design Specification (Video <-> AXI4-Stream Bridge & Common Protocol)

> Shared bus contract, RGB565 pixel conversion, and verification stimulus bridge between video/image sequences, the `tiny-isp` internal AXI4-Stream Video bus, and the provisional 4-bit external chip-pin stream. This specification is the authoritative reference for the `.axis`, `.memh`, `.vcd`, and `.nib` trace formats.

### File List

| File | Description |
| :---- | :---- |
| `general/__init__.py` | Package exports for `axis`, `rgb565`, `bridge`, `video_io`, `scenes`, and `nibble` |
| `general/rgb565.py` | RGB888/Gray8-to-RGB565 truncation packing, RGB565-to-RGB888 bit-replication expansion, and cached 65536-entry expansion LUT |
| `general/axis.py` | `Beat` and `StreamInfo` definitions, `.axis` trace I/O, `$readmemh` `.memh` I/O, cycle-level `.vcd` waveform generator, stream framing checker, and beat comparator |
| `general/bridge.py` | Lossless bridge between PIL RGB Image lists and AXI4-Stream Video beat lists (`frames_to_beats`, `beats_to_frames`, `quantize_frames`) |
| `general/video_io.py` | Pure-Python loader/saver supporting animated GIF, sorted image directories, uncompressed 8-bit Y4M (`C420`/`C420jpeg`/`C420mpeg2`/`C444` via BT.601 integer math), single still images, lossless PNG directories, and vertical sprite sheets |
| `general/scenes.py` | Deterministic seeded synthetic animated scene generators (`night_street`, `color_ramp`, `sunset_ball`) |
| `general/nibble.py` | **PROVISIONAL** 4-bit chip-pin nibble serializer/deserializer aligned with `full_info.md` §3.2 (`spu_in_unpack` / `OTU` / `opu_stream_pack` boundary) |
| `general/__main__.py` | Command-line interface (`python3 -m general encode|decode|check|scenes`) |
| `general/tests/__init__.py` | Test package initializer |
| `general/tests/test_general.py` | `unittest` verification suite covering bijection, framing checks, trace/memh/VCD/nibble round trips, scenes, video I/O, split-screen marker, and CLI |

### 1. Functional Description

The `general` package sits on the **testbench and stimulus side** of the `tiny-isp` chip and owns the shared bus protocol used by every submodule. It converts standard video files, image folders, or deterministic synthetic scenes into exact pixel-by-pixel AXI4-Stream Video traces that feed the Python golden models (such as `submodules/spu_gamma_tone`) and RTL simulations, and converts output traces back into viewable animations or lossless image sequences.

- **Function 1 (Video <-> AXI4-Stream Video Conversion):** Loads animated GIFs, sorted PNG/JPEG/BMP directories, uncompressed 8-bit Y4M files, single still images, or built-in scenes; resizes frames to the configured width and height; packs pixels into 16-bit RGB565; and attaches frame-start, split-screen, and end-of-line sideband flags. The reverse path unpacks beats back to bit-replicated RGB888 images for display or lossless comparison.
- **Function 2 (Trace, Memory-Hex, and Waveform Generation):** Writes and reads human-readable `.axis` text traces, Verilog `$readmemh`-compatible `.memh` files, and cycle-level `.vcd` waveforms with optional seeded source bubbles and sink backpressure. Provides framing validation and beat-by-beat diff reporting.
- **Function 3 (Provisional 4-bit Chip-Pin Mapping):** Maps internal 16-bit RGB565 beats (or 8-bit grayscale) to the external 4-bit synchronous pin protocol (`pix_in[3:0]`, `cam_href`, `cam_vsync` feeding `OTU` / `spu_in_unpack`, and symmetrically emitted by `opu_stream_pack` on `pix_out[3:0]`). This pin mapping is marked provisional until RTL interface sign-off.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `width` | `160` | Frame width in pixels (matches chip `FRAME_W_DIV4` reset `0x28` × 4) |
| `height` | `120` | Frame height in pixels (matches chip `FRAME_H_DIV4` reset `0x1E` × 4) |
| `frames` / `max_frames` | `24` | Number of generated frames (scenes) or maximum frames loaded (video input) |
| `split_x` | `None` | Optional split-screen boundary column; pixels with `x < split_x` assert `TUSER[1]` (`IS_LEFT_RAW`) |
| `fmt` | `'RGB565'` | Stream pixel format (`'RGB565'` on AXIS; `'RGB565'` or `'GRAY8'` in `nibble.py`) |
| `nibble_lsb_first` | `False` | `False`: high 4-bit nibble first (matches chip `CAM_IF_CFG[4]=0`); `True`: low nibble first |
| `stall_prob` | `0.0` | Probability in `[0.0, 1.0)` of inserting `tvalid=0` bubbles or `tready=0` backpressure in VCD output |
| `seed` | `1` (VCD) / `42` (scenes) | Deterministic PRNG seed for reproducible stalls and scene sensor noise |
| `fps` | `12` | Frame rate metadata for output `.gif` and `.y4m` files |
| `annotate` | `False` | Append `# f=<frame> y=<row> x=<col>` comments to each `.axis` beat line |

#### 2.2 Interface Signals

##### AXI4-Stream Video Signal Table (Internal Chip Data Plane)

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `aclk` | input | 1 | Stream clock (25 MHz nominal, 40 ns period in VCD output) |
| `aresetn` | input | 1 | Active-low synchronous reset (held low for 2 cycles at start of VCD) |
| `tvalid` | master -> slave | 1 | Beat valid indicator; must remain asserted while `tready=0` |
| `tready` | slave -> master | 1 | Sink ready / backpressure indicator; beat transfers when `tvalid && tready` |
| `tdata` | master -> slave | 16 | RGB565 pixel `{R[4:0], G[5:0], B[4:0]}` |
| `tuser` | master -> slave | 2 | `tuser[0]` = `SOF` (1 only on `(f, y=0, x=0)`); `tuser[1]` = `IS_LEFT_RAW` (1 for `x < split_x`) |
| `tlast` | master -> slave | 1 | `EOL` end-of-line marker (1 only on `x == width - 1`) |

##### Python API Table

| Module | Function / Symbol | Signature & Description |
| :---- | :---- | :---- |
| `general.rgb565` | `pack565` | `pack565(r8, g8, b8) -> int` — RGB888 to 16-bit RGB565 via truncation |
| `general.rgb565` | `unpack565` | `unpack565(p) -> (r5, g6, b5)` — extract 5/6/5-bit channels |
| `general.rgb565` | `to888` | `to888(p) -> (r8, g8, b8)` — expand RGB565 to RGB888 via bit replication |
| `general.rgb565` | `gray8_to565` | `gray8_to565(y) -> int` — map 8-bit `Y` to `{Y[7:3], Y[7:2], Y[7:3]}` |
| `general.axis` | `Beat` | `namedtuple('Beat', 'tdata tuser tlast')` (plain Python ints) |
| `general.axis` | `StreamInfo` | `namedtuple('StreamInfo', 'width height frames fmt')` |
| `general.axis` | `TUSER_SOF`, `TUSER_LEFT_RAW` | Bit masks `1` and `2` |
| `general.axis` | `write_trace` / `read_trace` | Write/read `.axis` trace files |
| `general.axis` | `write_memh` / `read_memh` | Write/read 19-bit `$readmemh` hex files |
| `general.axis` | `write_vcd` | Emit cycle-level AXI4-Stream VCD waveform with optional random stalls |
| `general.axis` | `check_video_stream` | `check_video_stream(beats, width, height) -> list[str]` (`[]` = PASS) |
| `general.axis` | `compare_beats` | `compare_beats(expected, actual, width=None, height=None, max_report=20) -> list[str]` |
| `general.bridge` | `frames_to_beats` | `frames_to_beats(frames, split_x=None) -> (beats, StreamInfo)` |
| `general.bridge` | `beats_to_frames` | `beats_to_frames(beats, info) -> list[PIL.Image]` |
| `general.bridge` | `quantize_frames` | `quantize_frames(frames) -> list[PIL.Image]` (RGB565 round-trip reference) |
| `general.video_io` | `load_video` | Load `.gif`, sorted image dir, `.y4m`, or still image resized with `BILINEAR` |
| `general.video_io` | `save_gif` / `save_y4m` | Save animated `.gif` (256-color viewer) or uncompressed `.y4m` |
| `general.video_io` | `save_png_frames` / `save_sprite` | Save lossless RGB PNG sequence or single vertical sprite PNG |
| `general.scenes` | `list_scenes` / `make_scene` | List and deterministically generate built-in synthetic scenes |
| `general.nibble` | `beats_to_nibbles` / `nibbles_to_beats` | Provisional 4-bit pin stream conversion (`N, H, V` tuples) |
| `general.nibble` | `write_nibble_trace` / `read_nibble_trace` | Write/read `"N H V"` text nibble trace |

### 3. Input Data Layout

- **Input data:**
  - Video files (`.gif`, `.y4m`), sorted directories of images (`.png`, `.jpg`, `.jpeg`, `.bmp`), single still images, or built-in scenes (`night_street`, `color_ramp`, `sunset_ball`).
  - For decoding, `.axis` text traces, `.memh` hex lists, or `.nib` 4-bit pin traces.
- **Storage format (bit width, arrangement):**
  - Pixels are converted to 16-bit packed RGB565 (`tdata[15:0]`):
    ```text
     Bit:   15  14  13  12  11 | 10   9   8   7   6   5 |  4   3   2   1   0
           +-------------------+------------------------+-------------------+
    Field: |      R[4:0]       |         G[5:0]         |      B[4:0]       |
           +-------------------+------------------------+-------------------+
    8->565:   R8[7:3] (>>3)         G8[7:2] (>>2)          B8[7:3] (>>3)
    565->8: (R5<<3)|(R5>>2)       (G6<<2)|(G6>>4)        (B5<<3)|(B5>>2)
    ```
  - Gray8 input maps `Y[7:0]` to `R5 = Y >> 3`, `G6 = Y >> 2`, `B5 = Y >> 3`.
  - `.y4m` input uses 8-bit limited-range BT.601 integer conversion:
    - `C = Y - 16`, `D = U - 128`, `E = V - 128`
    - `R = clamp((298*C + 409*E + 128) >> 8)`
    - `G = clamp((298*C - 100*D - 208*E + 128) >> 8)`
    - `B = clamp((298*C + 516*D + 128) >> 8)`
- **Transfer protocol:**
  - Beat order is **frame-major, row-major, left-to-right**: index `idx = f*(W*H) + y*W + x`.
  - Golden models are transaction-level (ordered list of `Beat`). At cycle level (VCD/RTL), transfers occur only when `tvalid == 1 && tready == 1`.
- **Input data layout diagram (one line with `SOF` and `EOL`, `W=4`):**
  ```text
  Cycle:     0      1      2      3      4      5      6      7      8
  aclk:    _/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_
  tvalid:  __/‾‾‾‾‾‾‾‾‾‾\_____/‾‾‾‾‾‾‾‾‾‾‾‾‾‾\__
  tready:  __/‾‾‾\__/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾\__/‾‾‾‾‾\__
  Beat:       p0   (hold) p1     p2     p3  (idle) ...
  tuser[0]:   1     1      0      0      0         <- SOF on (f, y=0, x=0)
  tlast:      0     0      0      0      1         <- EOL on (x=W-1)
  Handshake:  *    wait    *      *      *         <- * = (tvalid && tready)
  ```

### 4. Output Data Layout

This section is the **authoritative specification** for all `tiny-isp` trace file formats.

#### 4.1 `.axis` Trace Text Format (v1)

```text
# tiny-isp AXI4-Stream Video trace v1
# width=160 height=120 frames=24 format=RGB565
# ...optional comment lines...
F81F 1 0
07E0 0 0
001F 0 1
```

- Exact beat line grammar: `<TDATA> <TUSER> <TLAST>` with single ASCII spaces:
  - `TDATA`: 4 uppercase hex digits (`0000`–`FFFF`)
  - `TUSER`: 1 uppercase hex digit (`0`–`3`)
  - `TLAST`: single binary digit (`0` or `1`)
- When `annotate=True`, each beat line appends two spaces and a coordinate comment:
  ```text
  F81F 1 0  # f=0 y=0 x=0
  ```
- Reader rules: blank lines and everything from `#` to end-of-line are ignored. Header metadata is extracted from `key=value` tokens on pure comment lines (so inline `# f=... y=... x=...` annotations never overwrite header metadata).

#### 4.2 `.memh` Verilog `$readmemh` Format

- Pure hexadecimal lines (no `#` comments), one 19-bit word per beat, formatted as **5 uppercase hex digits** (`00000`–`7FFFF`):
  ```text
  word = (tlast << 18) | (tuser << 16) | tdata
  ```
- Bit layout: `word[15:0] = tdata`, `word[17:16] = tuser`, `word[18] = tlast`.
- Example: `Beat(0xF81F, 3, 0)` -> `3F81F`; `Beat(0x001F, 0, 1)` -> `4001F`.

#### 4.3 `.vcd` Cycle-Level Waveform Format

- Standard IEEE 1364 Value Change Dump (`$timescale 1ns $end`, scope `axis_tb`).
- Signals: `aclk` (1), `aresetn` (1), `tvalid` (1), `tready` (1), `tdata` (16), `tuser` (2), `tlast` (1).
- `aresetn` is held low for 2 clock cycles (4 half-cycles of 20 ns), then driven high.
- Seeded random bubbles (`tvalid=0`) and backpressure (`tready=0`) are injected at rate `stall_prob`. Once `tvalid=1` and `tready=0`, `tvalid`, `tdata`, `tuser`, and `tlast` remain strictly stable until `tready=1`.

#### 4.4 `.nib` 4-bit Chip-Pin Nibble Format (PROVISIONAL)

- Aligned with `full_info.md` §3.2 (`pix_in[3:0]` / `pix_out[3:0]`, `cam_href`, `cam_vsync`).
- RGB565 produces 4 clocks per pixel:
  - `nibble_lsb_first=False`: `nibble k = (p >> (12 - 4*k)) & 0xF` (`k = 0..3`).
  - `nibble_lsb_first=True`: `nibble k = (p >> (4*k)) & 0xF` (`k = 0..3`).
- Gray8 produces 2 clocks per pixel: `Y[7:4]`, `Y[3:0]` (reversed if `nibble_lsb_first=True`).
- Text grammar: one clock per line, `N H V` (uppercase hex nibble `0`–`F`, `href` `0/1`, `vsync` `0/1` pulsed on the first nibble of each frame), optional `#` comment lines.

### 5. Computation Process

```text
  [GIF / PNG Dir / Y4M / Still / Scene]
                    |
                    v
         +---------------------+
         | Stage 1: video_io / |  Resize (BILINEAR) -> PIL RGB frames
         |        scenes       |
         +---------------------+
                    |
                    v
         +---------------------+
         | Stage 2: bridge     |  RGB888 -> RGB565 + SOF / LEFT_RAW / EOL
         |  (frames_to_beats)  |
         +---------------------+
                    |
          +---------+---------+---------------------+
          |                   |                     |
          v                   v                     v
   [.axis trace]        [.memh hex]          [.vcd waveform]      [.nib 4-bit pins]
   (golden models /     ($readmemh RTL       (GTKWave /           (PROVISIONAL ->
    cocotb driver)       ROM stimulus)        protocol check)      spu_in_unpack)
```

- **Stage 1 (Media Load / Scene Synthesis):**
  - *Input:* File path (GIF, image folder, Y4M, or still image) or scene name + seed.
  - *Computation:* Decodes pixels to RGB888 (using cached integer BT.601 tables for Y4M) and resizes with `Image.BILINEAR` if needed; or renders deterministic animated scenes (`night_street`, `color_ramp`, `sunset_ball`).
  - *Output:* List of same-size `PIL.Image` objects in `RGB` mode.
- **Stage 2 (AXI4-Stream Video Packing):**
  - *Input:* List of `RGB` frames and optional `split_x`.
  - *Computation:* Precomputes per-frame `tuser` (`TUSER_SOF` at `(0, 0)`, `TUSER_LEFT_RAW` where `x < split_x`) and `tlast` (`1` at `x == W-1`) masks, then packs each pixel via truncation into `Beat(tdata, tuser, tlast)` using `getdata()`.
  - *Output:* `(beats, StreamInfo)`.
- **Stage 3 (Trace Export & Pin Serialization):**
  - *Input:* `(beats, StreamInfo)`.
  - *Computation:* Streams formatted text chunks to `.axis`, 19-bit hex words to `.memh`, AXI4-Stream handshake-accurate cycles to `.vcd`, and optional 4-bit pin cycles to `.nib`.
  - *Output:* On-disk verification artifacts.
- **Stage 4 (Decode & Viewing):**
  - *Input:* `.axis` trace.
  - *Computation:* Parses beats, validates framing via `check_video_stream` (CLI `check`), expands RGB565 to RGB888 via a cached 65536-entry bit-replication LUT, and saves `.gif`, `.y4m`, lossless PNG frame directory, or vertical sprite PNG.
  - *Output:* Decoded visual output.

#### 5.1 CLI Usage & How DV Uses the Traces

Run from `src/software/`:

```bash
python3 -m general encode --scene night_street --out in.axis --memh in.memh --vcd in.vcd
python3 -m general check --in in.axis
python3 -m general decode --in in.axis --out out.gif --sprite out_sprite.png
python3 -m general scenes
```

- **cocotb driver / monitor:** Reads `.axis` via `general.axis.read_trace()`, drives `tdata`/`tuser`/`tlast` on the DUT input interface respecting `tvalid`/`tready`, captures output beats, and validates them with `check_video_stream()` and `compare_beats()`.
- **Verilog/SystemVerilog `$readmemh`:** Loads `.memh` directly into a `reg [18:0] mem [0:N-1]` array using `$readmemh("stim.memh", mem);`, unpacking `{tlast, tuser, tdata} = mem[i]`.
- **Chip-pin testbench (provisional):** Feeds `.nib` rows `(N, H, V)` directly to `ui_in[3:0]` (`pix_in`), `ui_in[4]` (`cam_href`), and `ui_in[5]` (`cam_vsync`) into `OTU` / `spu_in_unpack`, and compares `opu_stream_pack` output nibbles (`uio[3:0]`, `uo_out[7:6]`) symmetrically.

#### 5.2 Limitations

- **GIF output is 256-color:** Pillow GIF export quantizes each frame to an 8-bit palette and is intended **for human viewing only**. Bit-exact checks must always use `.axis`/`.memh` traces or lossless `.png` frames/sprites.
- **Compressed video containers (`.mp4`, `.avi`, `.mov`, etc.):** Not decoded directly because the runtime environment has only Python 3.6 + Pillow 5.1.1. Convert elsewhere first, e.g. `ffmpeg -i in.mp4 -vf scale=160:120 -frames:v 24 out.gif`.
- **Y4M scope:** Supports 8-bit `C420`, `C420jpeg`, `C420mpeg2`, and `C444` only (no 10/12-bit or `C422`).
- **Provisional nibble protocol:** `nibble.py` reflects `full_info.md` §3.2 and must be re-verified once `spu_in_unpack` and `opu_stream_pack` RTL are frozen.
