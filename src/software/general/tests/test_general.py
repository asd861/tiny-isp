"""Unit tests for general (AXI4-Stream, RGB565, and video bridge)."""

import os
import shutil
import tempfile
import unittest

from PIL import Image

from general import __main__ as cli
from general import axis, bridge, nibble, rgb565, scenes, video_io


def _parse_vcd_handshakes(vcd_path):
    """Parse our AXI4-Stream VCD and return (handshaken_beats, stability_errors)."""
    id_to_name = {}
    state = {}
    handshakes = []
    stability_errors = []
    prev_aclk = 0
    prev_held = None
    in_defs = True

    with open(vcd_path, "r", encoding="utf-8") as fh:
        for raw in fh:
            line = raw.strip()
            if not line:
                continue
            if in_defs:
                if line.startswith("$var "):
                    parts = line.split()
                    sym = parts[3]
                    name = parts[4]
                    id_to_name[sym] = name
                    state[name] = 0
                elif line.startswith("$enddefinitions"):
                    in_defs = False
                continue

            if line.startswith("$"):
                continue
            if line.startswith("#"):
                continue

            if line[0] in ("b", "B"):
                val_str, sym = line[1:].split()
                val = int(val_str, 2)
            else:
                val = int(line[0], 2)
                sym = line[1:]

            name = id_to_name.get(sym)
            if name is None:
                continue
            state[name] = val

            if name == "aclk":
                if prev_aclk == 0 and val == 1:
                    if state.get("aresetn", 0) == 1:
                        tv = state.get("tvalid", 0)
                        tr = state.get("tready", 0)
                        cur = (
                            state.get("tdata", 0),
                            state.get("tuser", 0),
                            state.get("tlast", 0),
                        )
                        if prev_held is not None:
                            if tv != 1 or cur != prev_held:
                                stability_errors.append(
                                    "AXI stability violation: held {} changed to (tv={}, {})".format(
                                        prev_held, tv, cur
                                    )
                                )
                        if tv == 1 and tr == 1:
                            handshakes.append(axis.Beat(cur[0], cur[1], cur[2]))
                            prev_held = None
                        elif tv == 1 and tr == 0:
                            prev_held = cur
                        else:
                            prev_held = None
                prev_aclk = val

    return handshakes, stability_errors


class TestRgb565AndAxis(unittest.TestCase):
    def test_rgb565_bijection_all_codes(self):
        for code in range(65536):
            r5, g6, b5 = rgb565.unpack565(code)
            r8, g8, b8 = rgb565.to888(code)
            self.assertEqual(r8, (r5 << 3) | (r5 >> 2))
            self.assertEqual(g8, (g6 << 2) | (g6 >> 4))
            self.assertEqual(b8, (b5 << 3) | (b5 >> 2))
            self.assertEqual(rgb565.pack565(r8, g8, b8), code)

        self.assertEqual(rgb565.gray8_to565(0), 0x0000)
        self.assertEqual(rgb565.gray8_to565(255), 0xFFFF)
        self.assertEqual(rgb565.gray8_to565(0x80), ((0x10 << 11) | (0x20 << 5) | 0x10))

        with self.assertRaises(ValueError):
            rgb565.pack565(256, 0, 0)
        with self.assertRaises(ValueError):
            rgb565.to888(65536)

    def test_check_video_stream_good_and_bad(self):
        frames = scenes.make_scene("color_ramp", width=8, height=4, frames=2)
        beats, info = bridge.frames_to_beats(frames)
        self.assertEqual(info, axis.StreamInfo(8, 4, 2, "RGB565"))
        self.assertEqual(axis.check_video_stream(beats, 8, 4), [])

        # Missing SOF on frame 1
        bad_sof = list(beats)
        f1 = bad_sof[32]
        bad_sof[32] = axis.Beat(f1.tdata, f1.tuser & ~axis.TUSER_SOF, f1.tlast)
        errs = axis.check_video_stream(bad_sof, 8, 4)
        self.assertTrue(any("SOF" in e for e in errs), errs)

        # Wrong TLAST inside a line
        bad_last = list(beats)
        mid = bad_last[3]
        bad_last[3] = axis.Beat(mid.tdata, mid.tuser, 1)
        errs = axis.check_video_stream(bad_last, 8, 4)
        self.assertTrue(any("TLAST" in e for e in errs), errs)

        # Wrong beat count
        errs = axis.check_video_stream(beats[:-1], 8, 4)
        self.assertTrue(any("multiple" in e for e in errs), errs)

        # Out-of-range field
        bad_range = list(beats)
        bad_range[1] = axis.Beat(0x10000, 0, 0)
        errs = axis.check_video_stream(bad_range, 8, 4)
        self.assertTrue(any("tdata" in e for e in errs), errs)

    def test_compare_beats(self):
        frames = scenes.make_scene("color_ramp", width=4, height=2, frames=2)
        beats, _info = bridge.frames_to_beats(frames)
        self.assertEqual(axis.compare_beats(beats, beats, width=4, height=2), [])

        modified = list(beats)
        b = modified[9]  # f=1, y=0, x=1
        modified[9] = axis.Beat(b.tdata ^ 0x00FF, b.tuser, b.tlast)
        mismatches = axis.compare_beats(beats, modified, width=4, height=2)
        self.assertEqual(len(mismatches), 1)
        self.assertIn("f=1 y=0 x=1", mismatches[0])

    def test_trace_and_memh_round_trip(self):
        tmpdir = tempfile.mkdtemp(prefix="tinyisp_axis_")
        try:
            beats = [
                axis.Beat(0xF81F, axis.TUSER_SOF | axis.TUSER_LEFT_RAW, 0),
                axis.Beat(0x07E0, 0, 0),
                axis.Beat(0x001F, 0, 1),
                axis.Beat(0xFFFF, axis.TUSER_LEFT_RAW, 0),
                axis.Beat(0x1234, 0, 0),
                axis.Beat(0x0000, 0, 1),
            ]
            info = axis.StreamInfo(3, 2, 1, "RGB565")

            plain_path = os.path.join(tmpdir, "plain.axis")
            axis.write_trace(plain_path, beats, info, comments=["unit test"], annotate=False)
            got_beats, got_info = axis.read_trace(plain_path)
            self.assertEqual(got_beats, beats)
            self.assertEqual(got_info, info)

            # Verify exact header and data formatting
            with open(plain_path, "r", encoding="utf-8") as fh:
                lines = [ln.rstrip("\n") for ln in fh]
            self.assertEqual(lines[0], "# tiny-isp AXI4-Stream Video trace v1")
            self.assertEqual(lines[1], "# width=3 height=2 frames=1 format=RGB565")
            self.assertEqual(lines[2], "# unit test")
            self.assertEqual(lines[3], "F81F 3 0")
            self.assertEqual(lines[5], "001F 0 1")

            ann_path = os.path.join(tmpdir, "ann.axis")
            axis.write_trace(ann_path, beats, info, annotate=True)
            got_beats2, got_info2 = axis.read_trace(ann_path)
            self.assertEqual(got_beats2, beats)
            self.assertEqual(got_info2, info)
            with open(ann_path, "r", encoding="utf-8") as fh:
                ann_lines = [ln.rstrip("\n") for ln in fh]
            self.assertEqual(ann_lines[2], "F81F 3 0  # f=0 y=0 x=0")
            self.assertEqual(ann_lines[7], "0000 0 1  # f=0 y=1 x=2")

            memh_path = os.path.join(tmpdir, "trace.memh")
            axis.write_memh(memh_path, beats)
            with open(memh_path, "r", encoding="utf-8") as fh:
                hex_lines = [ln.strip() for ln in fh if ln.strip()]
            self.assertEqual(hex_lines[0], "3F81F")  # tlast=0, tuser=3, tdata=F81F
            self.assertEqual(hex_lines[2], "4001F")  # tlast=1, tuser=0, tdata=001F
            self.assertEqual(len(hex_lines[0]), 5)
            self.assertEqual(axis.read_memh(memh_path), beats)
        finally:
            shutil.rmtree(tmpdir)

    def test_vcd_with_stalls_preserves_handshakes(self):
        tmpdir = tempfile.mkdtemp(prefix="tinyisp_vcd_")
        try:
            frames = scenes.make_scene("sunset_ball", width=8, height=4, frames=2)
            beats, _info = bridge.frames_to_beats(frames, split_x=4)
            vcd_path = os.path.join(tmpdir, "stalled.vcd")
            axis.write_vcd(vcd_path, beats, stall_prob=0.3, seed=7)

            hs_beats, stability_errors = _parse_vcd_handshakes(vcd_path)
            self.assertEqual(stability_errors, [])
            self.assertEqual(len(hs_beats), len(beats))
            self.assertEqual(hs_beats, beats)
        finally:
            shutil.rmtree(tmpdir)


class TestBridgeScenesVideoIOAndNibble(unittest.TestCase):
    def test_frames_beats_round_trip_equals_quantize(self):
        frames = scenes.make_scene("sunset_ball", width=32, height=24, frames=3)
        beats, info = bridge.frames_to_beats(frames)
        decoded = bridge.beats_to_frames(beats, info)
        ref = bridge.quantize_frames(frames)

        self.assertEqual(len(decoded), len(ref))
        for d, r in zip(decoded, ref):
            self.assertEqual(list(d.getdata()), list(r.getdata()))

    def test_split_x_sets_tuser_left_raw(self):
        frames = scenes.make_scene("color_ramp", width=10, height=4, frames=2)
        beats, _info = bridge.frames_to_beats(frames, split_x=4)
        self.assertEqual(axis.check_video_stream(beats, 10, 4), [])
        for f in range(2):
            for y in range(4):
                for x in range(10):
                    b = beats[f * 40 + y * 10 + x]
                    expected_raw = axis.TUSER_LEFT_RAW if x < 4 else 0
                    expected_sof = axis.TUSER_SOF if (y == 0 and x == 0) else 0
                    self.assertEqual(b.tuser, expected_raw | expected_sof)

    def test_scenes_deterministic_and_size(self):
        self.assertEqual(scenes.list_scenes(), ["night_street", "color_ramp", "sunset_ball"])
        for name in scenes.list_scenes():
            a = scenes.make_scene(name, width=64, height=48, frames=4)
            b = scenes.make_scene(name, width=64, height=48, frames=4)
            self.assertEqual(len(a), 4)
            for fa, fb in zip(a, b):
                self.assertEqual(fa.size, (64, 48))
                self.assertEqual(fa.mode, "RGB")
                self.assertEqual(fa.tobytes(), fb.tobytes())

        # Verify night_street is genuinely dark (mostly <25% brightness)
        night = scenes.make_scene("night_street", width=80, height=60, frames=2)[0]
        pixels = list(night.getdata())
        avg_luma = sum((r + g + b) / 3.0 for r, g, b in pixels) / float(len(pixels))
        self.assertLess(avg_luma, 64.0)

    def test_video_io_round_trips_and_errors(self):
        tmpdir = tempfile.mkdtemp(prefix="tinyisp_vio_")
        try:
            frames = scenes.make_scene("color_ramp", width=16, height=12, frames=3)

            # GIF round trip
            gif_path = os.path.join(tmpdir, "test.gif")
            video_io.save_gif(frames, gif_path, fps=10)
            gif_loaded = video_io.load_video(gif_path, width=16, height=12, max_frames=10)
            self.assertEqual(len(gif_loaded), 3)
            self.assertEqual(gif_loaded[0].size, (16, 12))

            # PNG directory lossless round trip
            png_dir = os.path.join(tmpdir, "pngs")
            video_io.save_png_frames(frames, png_dir)
            dir_loaded = video_io.load_video(png_dir, width=16, height=12, max_frames=10)
            self.assertEqual(len(dir_loaded), 3)
            for orig, loaded in zip(frames, dir_loaded):
                self.assertEqual(orig.tobytes(), loaded.tobytes())

            # Single still image
            still_path = os.path.join(png_dir, "frame_0000.png")
            still_loaded = video_io.load_video(still_path, width=20, height=14, max_frames=10)
            self.assertEqual(len(still_loaded), 1)
            self.assertEqual(still_loaded[0].size, (20, 14))

            # Y4M round trip (C444 and C420)
            for cs in ("C444", "C420"):
                y4m_path = os.path.join(tmpdir, "test_{}.y4m".format(cs))
                video_io.save_y4m(frames, y4m_path, fps=12, colorspace=cs)
                y4m_loaded = video_io.load_video(y4m_path, width=16, height=12, max_frames=10)
                self.assertEqual(len(y4m_loaded), 3)
                self.assertEqual(y4m_loaded[0].size, (16, 12))
                # Verify BT.601 round-trip error is small on C444
                if cs == "C444":
                    p0 = list(frames[0].getdata())
                    p1 = list(y4m_loaded[0].getdata())
                    mean_err = sum(
                        abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2])
                        for a, b in zip(p0, p1)
                    ) / float(len(p0) * 3)
                    self.assertLess(mean_err, 3.0)

            # Sprite vertical stack
            sprite_path = os.path.join(tmpdir, "sprite.png")
            video_io.save_sprite(frames, sprite_path)
            with Image.open(sprite_path) as sp:
                self.assertEqual(sp.size, (16, 36))
                self.assertEqual(sp.crop((0, 12, 16, 24)).tobytes(), frames[1].tobytes())

            # Unsupported .mp4 hint error
            fake_mp4 = os.path.join(tmpdir, "clip.mp4")
            with open(fake_mp4, "wb") as fh:
                fh.write(b"fake")
            with self.assertRaises(ValueError) as ctx:
                video_io.load_video(fake_mp4, width=160, height=120, max_frames=24)
            self.assertIn("ffmpeg", str(ctx.exception))
        finally:
            shutil.rmtree(tmpdir)

    def test_nibble_round_trip(self):
        tmpdir = tempfile.mkdtemp(prefix="tinyisp_nib_")
        try:
            frames = scenes.make_scene("color_ramp", width=8, height=4, frames=2)
            beats, _info = bridge.frames_to_beats(frames)
            # Clear LEFT_RAW since nibble wire carries only pixel data + href/vsync
            clean_beats = [axis.Beat(b.tdata, b.tuser & axis.TUSER_SOF, b.tlast) for b in beats]

            for lsb_first in (False, True):
                nibs = nibble.beats_to_nibbles(
                    clean_beats, 8, 4, fmt="RGB565", nibble_lsb_first=lsb_first
                )
                self.assertEqual(len(nibs), len(clean_beats) * 4)
                # vsync pulse strictly on first nibble of each frame
                vsync_indices = [i for i, (_n, _h, v) in enumerate(nibs) if v == 1]
                self.assertEqual(vsync_indices, [0, 8 * 4 * 4])
                back = nibble.nibbles_to_beats(
                    nibs, 8, 4, fmt="RGB565", nibble_lsb_first=lsb_first
                )
                self.assertEqual(back, clean_beats)

                # Text trace write/read
                npath = os.path.join(tmpdir, "rgb_{}.nib".format(int(lsb_first)))
                nibble.write_nibble_trace(npath, nibs)
                self.assertEqual(nibble.read_nibble_trace(npath), nibs)

            # Gray8 round trip (using pure gray input)
            gray_beats = [
                axis.Beat(rgb565.gray8_to565((i * 17) & 0xFF), 1 if i % 4 == 0 else 0, 1 if i % 2 == 1 else 0)
                for i in range(8)
            ]
            for lsb_first in (False, True):
                gnibs = nibble.beats_to_nibbles(
                    gray_beats, 2, 2, fmt="GRAY8", nibble_lsb_first=lsb_first
                )
                self.assertEqual(len(gnibs), len(gray_beats) * 2)
                gback = nibble.nibbles_to_beats(
                    gnibs, 2, 2, fmt="GRAY8", nibble_lsb_first=lsb_first
                )
                self.assertEqual(gback, gray_beats)
        finally:
            shutil.rmtree(tmpdir)

    def test_cli_end_to_end(self):
        tmpdir = tempfile.mkdtemp(prefix="tinyisp_cli_")
        try:
            self.assertEqual(cli.main(["scenes"]), 0)
            trace_path = os.path.join(tmpdir, "s.axis")
            memh_path = os.path.join(tmpdir, "s.memh")
            vcd_path = os.path.join(tmpdir, "s.vcd")
            gif_path = os.path.join(tmpdir, "s.gif")
            sprite_path = os.path.join(tmpdir, "sprite.png")

            rc = cli.main([
                "encode",
                "--scene", "night_street",
                "--out", trace_path,
                "--width", "16",
                "--height", "12",
                "--frames", "2",
                "--split-x", "8",
                "--memh", memh_path,
                "--vcd", vcd_path,
                "--vcd-max-beats", "32",
                "--vcd-stall-prob", "0.25",
                "--annotate",
            ])
            self.assertEqual(rc, 0)
            self.assertEqual(cli.main(["check", "--in", trace_path]), 0)
            self.assertEqual(
                cli.main(["decode", "--in", trace_path, "--out", gif_path, "--sprite", sprite_path]),
                0,
            )
            self.assertTrue(os.path.isfile(memh_path))
            self.assertTrue(os.path.isfile(vcd_path))
            self.assertTrue(os.path.isfile(gif_path))
            self.assertTrue(os.path.isfile(sprite_path))

            # Corrupt trace (drop SOF on beat 0) and confirm check returns 1
            bad_trace = os.path.join(tmpdir, "bad.axis")
            with open(trace_path, "r", encoding="utf-8") as src:
                text = src.read()
            lines = text.splitlines()
            for i, ln in enumerate(lines):
                if ln and not ln.startswith("#"):
                    parts = ln.split()
                    parts[1] = "2"  # clear SOF bit, keep LEFT_RAW
                    lines[i] = " ".join(parts)
                    break
            with open(bad_trace, "w", encoding="utf-8") as dst:
                dst.write("\n".join(lines) + "\n")
            self.assertEqual(cli.main(["check", "--in", bad_trace]), 1)
        finally:
            shutil.rmtree(tmpdir)


if __name__ == "__main__":
    unittest.main()
