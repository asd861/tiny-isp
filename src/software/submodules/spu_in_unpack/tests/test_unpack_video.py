"""File round-trips, video decoding, and the split boundary at Stage 1."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from general import axis, bridge, nibble, scenes, video_io
from submodules import spu_blc_dpc, spu_in_unpack, spu_wb_gain
from submodules.spu_in_unpack.vectors import write_vectors


class TestUnpackVideo(unittest.TestCase):
    def test_directed_files_and_downstream_tags(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            write_vectors(root)
            otu = axis.read_memh(root / "otu_input.memh")
            self.assertEqual(axis.read_trace(root / "otu_input.axis")[0], otu)
            for fmt, first in (("RGB565", 0xabcd), ("GRAY8", 0xad55)):
                expected = axis.read_memh(root / (fmt.lower() + "_expected.memh"))
                self.assertEqual(expected[0], axis.Beat(first, 3, 0))
                self.assertEqual([b.tuser for b in expected[:4]], [3, 2, 0, 0])
                for low, suffix in enumerate(("msb", "lsb")):
                    pins = nibble.read_nibble_trace(root / (fmt.lower() + "_" + suffix + ".nib"))
                    ref = nibble.nibbles_to_beats(pins, 4, 4, fmt, low)
                    self.assertEqual(expected, [b._replace(tuser=b.tuser | (2 if i % 4 < 2 else 0))
                                                for i, b in enumerate(ref)])
                if fmt == "RGB565":
                    self.assertEqual([b.tdata for b in expected], [b.tdata for b in otu])
                    # Row 2 is the split example from the BLC/DPC spec.
                    corrected = spu_blc_dpc.process_stream(expected, 4, blc_offset=2)
                    gained = spu_wb_gain.process_stream(corrected, gain_r=8)
                    self.assertEqual([b.tdata >> 11 for b in gained[8:12]], [7, 7, 26, 10])
                    self.assertEqual([b[1:] for b in gained], [b[1:] for b in expected])

    @unittest.skipUnless(video_io.find_ffmpeg() and video_io.find_ffprobe(video_io.find_ffmpeg()),
                         "FFmpeg and ffprobe required for MP4 test")
    def test_decoded_mp4_with_gaps(self):
        clip = scenes.make_scene("sunset_ball", width=32, height=24, frames=3)
        with tempfile.TemporaryDirectory() as folder:
            path = str(Path(folder) / "source.mp4")
            subprocess.run([video_io.find_ffmpeg(), "-v", "error", "-nostdin", "-f", "rawvideo",
                            "-pix_fmt", "rgb24", "-s", "32x24", "-r", "12", "-i", "pipe:0",
                            "-an", "-c:v", "mpeg4", "-q:v", "2", path],
                           input=b"".join(image.tobytes() for image in clip), check=True)
            frames = video_io.load_video(path, width=32, height=24)
        self.assertEqual(len(frames), 3)
        timing = nibble.PinTiming(href_pol=1, vsync_pol=1, gap_prob=0.2, seed=8)
        for fmt in ("RGB565", "GRAY8"):
            pins = nibble.frames_to_nibbles(frames, fmt, nibble_lsb_first=True, timing=timing)
            unpacked = spu_in_unpack.process_stream(pins, 32, 24, fmt_gray8=int(fmt == "GRAY8"),
                                                    nibble_lsb_first=1, href_pol=1, vsync_pol=1)
            reference = (bridge.frames_to_beats(frames)[0] if fmt == "RGB565"
                         else nibble.frames_to_gray8_beats(frames))
            self.assertEqual(unpacked, reference)
            self.assertEqual(spu_in_unpack.process_stream(None, 32, 24, ov_mode=1,
                                                         otu_beats=reference), unpacked)
