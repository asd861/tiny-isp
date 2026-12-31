# `otu_dvp_rx` Python API

[Hardware specification](../../../hardware/00_spec/otu/otu_dvp_rx.md) · [CRU input timing](../../../hardware/00_spec/cru/in_mux/in_mux.md) · [Trace formats](../../general/spec.md)

## Receiver

```python
dvp_to_beats(dvp_samples, width, height, fmt_gray8=0, nibble_lsb_first=0)
```

- `dvp_samples` supplies one `(pix4, href, vsync, pclk)` tuple per internal clock. The public API uses rising PCLK edges and active-high HREF and VSYNC. Leave at least five internal clocks between selected edges.
- `width` and `height` count pixels. Each is a multiple of 4 from 4 through 1020. The receiver derives line ends from `width`. The RTL obtains the same value from `cfg_frame_w_div4` shifted left by two.
- `fmt_gray8` selects two nibbles per pixel when set, otherwise four for RGB565. Set `nibble_lsb_first` for least significant nibble first.
- The result is a list of accepted [Beat](../../general/axis.py) transactions in raster order. RGB565 pixels carry SOF in `tuser[0]`, zero in `tuser[1]` and EOL in `tlast`. Malformed samples and inconsistent frame geometry raise `ValueError`.

Use full clock traces for timing verification. The OTU tests check that each complete VSYNC level lasts at least 2 internal clocks. The next active VSYNC edge must occur at least 96 internal clocks after the previous frame's last sampled nibble. The check observes VSYNC on every internal clock, even between selected PCLK edges. Delaying the next frame's first pixel cannot make an early sync pulse valid. The public transaction API also accepts compact fixtures. It has no extra timing arguments.

## Command line

Run from `src/software/`. The CLI reads a project `.nib` file, expands each pin sample to six clocks by default and writes an RGB565 `.axis` file. It reads frame geometry, format, nibble order and polarity from header comments when available. Unspecified settings default to 160 × 120, RGB565, MSB first and active-high control signals. Conflicting header and command-line settings or an inconsistent frame count are rejected.

```sh
python3 -m submodules.otu_dvp_rx run --in pins_in_rgb565.nib --out out/rx.axis
python3 -m submodules.otu_dvp_rx run --in pins_in_gray8.nib --fmt GRAY8 --pclk-en 0 --out out/gray.axis
python3 -m unittest submodules.otu_dvp_rx.tests.test_dvp_rx
```

Use `--width`, `--height`, `--fmt`, `--lsb-first` or `--msb-first` for untagged files. The switches `--pclk-en`, `--pclk-pol`, `--href-pol` and `--vsync-pol` accept 0 or 1. With `--pclk-en 0` each row is one internal clock.
