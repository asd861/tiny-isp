# `spu_wb_gain` Python Golden Model

The [hardware specification](../../../hardware/00_spec/spu/spu_wb_gain.md) defines the
register interface, bit widths, frame updates and timing of SPU Stage 2.
The Python model implements its integer arithmetic and accepted transfers.

### Python API

Import the following functions from [`submodules.spu_wb_gain`](wb_gain.py).

| Function | Inputs and result |
| :--- | :--- |
| `apply_q22_gain(val, gain_q22, max_val)` | Scale one native channel with independent right-shift truncation. Use `max_val=31` for R/B and `63` for G. |
| `process_pixel(tdata, gain_r=4, gain_g=4, gain_b=4, ae_delta=0, auto_ae_en=0)` | Apply gain to one packed RGB565 word and return a packed RGB565 word. |
| `process_stream(beats, en_wb=1, gain_r=4, gain_g=4, gain_b=4, ae_delta=0, auto_ae_en=0)` | Return a new list of [`Beat`](../../general/axis.py) values. Preserve TUSER and TLAST. Pass data through when WB is disabled or `TUSER_LEFT_RAW` is set. |

Use integer gain codes from 0 to 15 in steps of 0.25×, with 4 giving 1×.
In automatic mode, the model adds the signed bias (−8 to +7) and clamps each
effective code to 1 through 15. Manual mode permits zero and ignores the bias.

Each `process_stream` call uses one configuration for all accepted transfers.
For frame-dependent exposure, call it once per frame with the signed bias from
the previous frame. The caller supplies `ae_delta`. The WB model does not compute
statistics or simulate clock edges, backpressure, or register writes.
For a WB and 3A replay, pass the same active `auto_ae_en` value to both models.
The [CRU register bank](../../../hardware/01_rtl/cru/csr/reglist/reglist.v)
reads and writes the shadow copy of `SYS_CTRL[5]`. During streaming, the
active copy updates at `frame_start` when `shadow_hold` is clear.

For example, RGB565 word `0x5D3D` contains `(11, 41, 29)`. With manual codes
`(7, 8, 3)`, the results are `11 + 5 + 2 = 18`, `min(63, 82) = 63` and
`14 + 7 = 21`. The packed output is `0x97F5`. Multiplying by 1.75 and rounding
down only once would give an incorrect red value of 19.

### CLI and verification

Run the [CLI](__main__.py) from `src/software/` with Python and Pillow. The UI and standalone examples
use the same RGB gain codes. Linear displays WB alone.

```sh
python -m unittest discover -v -s submodules/spu_wb_gain/tests -t .
python -m ui --scene sunset_ball color_ramp night_street --wb-gain 3 4 6 --out out/wb_gain
python -m submodules.spu_wb_gain run --in out/wb_gain/sunset_ball/stage0_bridge_out.axis --out out/wb_gain/check.axis --wb-gain 3 4 6 --memh
```

Compare the standalone output with `sunset_ball/stage2_wb_gain.axis` and
`sunset_ball/stage2_wb_gain.memh` under the demo directory. GIF previews can
lose colors during palette conversion. To apply a fixed AE bias in the standalone
run, add `--auto-ae-en 1 --ae-delta -1`. Use `--en-wb 0` to test full bypass.

### Unit test coverage

- Check both saturation boundaries before reducing the output width. With 2× gain, `0x8410` becomes `0xFFFF`. An automatic gain sum of −8 clamps to 1, while 22 clamps to 15.
- Exhaustive check for `gain = 0..15` across all `R ∈ [0..31]` and `G ∈ [0..63]` verifying exact floored shift-add equation and saturation.
- `gain = 4` (`1.00×`) identity over all 65,536 RGB565 codes.
- All 16 gain codes with all 16 signed AE offsets, testing manual and automatic modes.
- Three successive frames with new biases at the first pixel of each frame.
- `en_wb = 0` bypass and `TUSER_LEFT_RAW` passthrough.
- Reject invalid register values, malformed traces and output paths that would overwrite the input.
- With FFmpeg and ffprobe available, decode a real four-frame MP4 and verify all 3,072 pixels,
  split flags, SOF and EOL against the decoded RGB samples. A corrupt MP4 must raise an error.

### RTL vectors

[`vectors.write_vectors(directory)`](vectors.py) uses `process_stream` to generate
`input.memh`, `expected.memh` and `config.memh` for the
[WB testbench](../../../hardware/03_dv/spu/spu_wb_gain/README.md).
Run `python src/hardware/03_dv/spu/spu_wb_gain/run.py` from the repository root
to regenerate these files under `src/software/out/wb_rtl/` and simulate the RTL.
