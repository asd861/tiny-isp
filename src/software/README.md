# `tiny-isp` Software Golden Model & Interactive Demo

Bit-exact Python **3.6.8** golden reference models for the `tiny-isp` Tiny Tapeout SKY130 Mini-ISP chip (`0` multipliers, `0` line buffers, `II = 1`), organized into three clean pillars—`general/`, `ui/`, and `submodules/`—where every folder carries its own `spec.md`, code, and `tests/`.

- Top-level architecture & spec index: [spec.md](spec.md)
- General AXI4-Stream & trace format spec: [general/spec.md](general/spec.md)
- UI harness & viewer spec: [ui/spec.md](ui/spec.md)
- OTU camera and motion models: [DVP receiver](submodules/otu_dvp_rx/spec.md) and [motion guard](submodules/otu_motion_guard/spec.md)
- Implemented ISP module spec: [submodules/spu_gamma_tone/spec.md](submodules/spu_gamma_tone/spec.md)
- Hardware register map: [../../docs/register_map.md](../../docs/register_map.md)

## Directory Layout

```text
src/software/
├── README.md
├── spec.md                     # Top-level architecture & index of every folder's spec.md
├── run_tests.sh                # Unit tests + quick demo smoke test
├── general/                    # Shared AXI4-Stream Video, RGB565, video I/O, scenes, nibbles
│   ├── spec.md
│   ├── axis.py, rgb565.py, bridge.py, video_io.py, scenes.py, nibble.py
│   ├── __main__.py             # `python3 -m general encode|decode|check|scenes`
│   └── tests/test_general.py
├── ui/                         # Demo runner, self-checks, and offline HTML UI builder
│   ├── spec.md
│   ├── run_demo.py, build_ui.py, template.html
│   ├── __main__.py             # `python3 -m ui [...]`
│   └── tests/test_ui.py
└── submodules/                 # One folder per chip video/ISP submodule (each has spec.md)
    ├── spu_gamma_tone/         # [Implemented] Stage 3 tone curves + DV vectors + tests
    ├── spu_blc_dpc/            # [Spec Ready]  Stage 1 BLC + 1x3 spike DPC (stub)
    ├── spu_wb_gain/            # [Spec Ready]  Stage 2 Q2.2 WB/AE gain (stub)
    ├── spu_sharpen_fx/         # [Spec Ready]  Stage 4 1x3 sharpen & FX (stub)
    ├── spu_in_unpack/          # [Spec Draft]  Stage 0 nibble unpack + split tag (stub)
    ├── spu_3a_stats/           # [Spec Draft]  Side-band 3A stats + Auto-AE (stub)
    ├── otu_dvp_rx/             # [Implemented] Camera 4-bit DVP oversampling RX
    ├── otu_motion_guard/       # [Implemented] 48-bit motion signature and wake reference
    ├── opu_stream_pack/        # [Spec Draft]  1:1 symmetric 4-bit output packer (stub)
    └── opu_test_pat/           # [Spec Draft]  Color-bar bring-up test pattern (stub)
```

The [DVP receiver](submodules/otu_dvp_rx/spec.md) and [motion guard](submodules/otu_motion_guard/spec.md) run in the shared `python3 -m ui` demo. It compares RGB565 and Gray8 camera input against the expected pixels and checks the motion signatures.

## Python Environment

Needs **Python 3.6+** and **Pillow**. Both interpreters on the NCSU server work:

| Interpreter | How it gets Pillow |
| :--- | :--- |
| conda `(base)` `python3` 3.8 (`/mnt/designkits/sky130/tools/miniconda`) | Pillow 10.4 installed in your user site (`~/.local/lib/python3.8`) with `python3 -m pip install --user 'Pillow>=9,<11'` |
| system `/usr/bin/python3` 3.6.8 | Pillow 5.1.1 preinstalled |

On another machine: `python3 -m pip install --user Pillow`. `./run_tests.sh` automatically picks a Python that has Pillow (or set `PYTHON=/path/to/python3`).

## Quickstart (3 commands)

```bash
cd /home/czhao27/tiny-tapeout/tiny-isp/src/software
python3 -m unittest discover -s . -t . -p 'test_*.py'
python3 -m ui
python3 -m ui --serve 8765
```

Outputs are written to `out/`:
- `out/tiny_isp_demo.html` — single self-contained offline interactive demo (works from `file://` or HTTP)
- `out/report.json` — verification checks, beat counts, file sizes, and SHA-256 digests
- `out/<scene>/` — `.gif`, `_sprite.png`, `.axis` traces, `.memh` Verilog `$readmemh` vectors, and `frame0_bridge.vcd`

For a fast smoke run (1 scene, 8 frames):
```bash
python3 -m ui --quick
# or run tests + quick demo together:
./run_tests.sh
```

## Opening the HTML Demo Remotely

Because `out/tiny_isp_demo.html` has zero external dependencies (all CSS, JS, sprites, LUTs, and frame-0 traces are inlined), you have three easy options:

1. **VS Code Remote**: Right-click `out/tiny_isp_demo.html` → *Open with Live Preview* (or *Download* and open locally in Chrome/Firefox).
2. **SSH port forward with built-in HTTP server**:
   ```bash
   # On the remote host:
   python3 -m ui --serve 8765
   # On your laptop:
   ssh -L 8765:localhost:8765 <user>@<host>
   ```
   Then open `localhost:8765/tiny_isp_demo.html` in your local browser.
3. **Copy locally**: `scp <user>@<host>:.../src/software/out/tiny_isp_demo.html .` and double-click it.

### Deep links
```text
tiny_isp_demo.html#scene=night_street&curve=2&view=split&tap=1
```
Supported keys: `scene`, `curve` (`0`..`3`), `view` (`sbs` | `wipe` | `split`), `tap` (`0` | `1` | `2`), `frame`, `beat`.

## Running Your Own Video

```bash
python3 -m ui --input my_clip.mp4 --frames 24                 # MP4/MOV/MKV/AVI/WEBM via ffmpeg
python3 -m ui --input my_clip.mp4 --fit pad                   # letterbox instead of center-crop
python3 -m ui --input my_clip.gif --frames 24 --width 160 --height 120
python3 -m ui --input path/to/png_frames/ --frames 24
python3 -m ui --input sample.y4m --frames 24 --width 160 --height 120
```

- **Compressed video** (`.mp4`, `.mov`, `.mkv`, `.avi`, `.webm`, ...) is decoded by `ffmpeg`. On the NCSU server a static
  `ffmpeg`/`ffprobe` is installed at `/home/czhao27/tiny-tapeout/tools/ffmpeg/` and added to `PATH` in `~/.bashrc`
  (open a new shell). Elsewhere, install `ffmpeg` or point `TINYISP_FFMPEG` / `TINYISP_FFPROBE` at the executables.
- **Aspect ratio:** `--fit crop` (default, center crop), `--fit stretch`, or `--fit pad` (letterbox).
- **Frame size:** `--width` / `--height` must be multiples of 4 in 4..1020 (chip `FRAME_W_DIV4` / `FRAME_H_DIV4`).

## Module CLI Commands

```bash
# Encode / check / decode with general bridge
python3 -m general encode --scene night_street --out /tmp/in.axis --memh /tmp/in.memh
python3 -m general encode --scene night_street --out /tmp/in.axis --nibble /tmp/pins.nib --nibble-gap-prob 0.03
python3 -m general check --in /tmp/in.axis
python3 -m general decode --in /tmp/in.axis --out /tmp/out.gif --sprite /tmp/out_sprite.png

# Run Stage 3 (spu_gamma_tone) directly on a trace
python3 -m submodules.spu_gamma_tone run --in out/night_street/stage0_bridge_out.axis \
  --out /tmp/gamma_check.axis --gamma-sel 2
python3 -m submodules.spu_gamma_tone lut
python3 -m submodules.spu_gamma_tone vectors
```
