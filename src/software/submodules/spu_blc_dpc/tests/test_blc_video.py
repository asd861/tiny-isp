"""Frame-size extremes, saved verification vectors and decoded video."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from general import axis, bridge, video_io
from submodules.spu_blc_dpc import process_stream
from submodules.spu_blc_dpc.vectors import sensor_frames, write_rtl_vectors, write_vectors
from .test_blc_dpc import _reference


class TestBlcVideo(unittest.TestCase):
    def test_min_and_max_frame(self):
        # After offset 31, full white becomes (0,1,0). A dark spike between
        # white neighbors is therefore repaired to exactly 0x0020 at threshold 0.
        for size in (4, 1020):
            axis.check_frame_size(size, size)
            source = (axis.Beat(0 if i % 4 == 1 else 0xffff, int(i == 0),
                                int(i % size == size - 1)) for i in range(size * size))
            result = process_stream(source, size, blc_offset=31, dpc_thresh=0)
            self.assertEqual(len(result), size * size)
            self.assertEqual(axis.check_video_stream(result, size, size), [])
            self.assertTrue(all(b.tdata == 0x0020 for b in result))

    def test_directed_vector_files(self):
        with tempfile.TemporaryDirectory() as folder:
            write_vectors(folder)
            for mode in ("normal", "split"):
                pair = []
                for name in ("input", "expected"):
                    stem = str(Path(folder) / (mode + "_" + name))
                    beats, info = axis.read_trace(stem + ".axis")
                    self.assertEqual(info, axis.StreamInfo(16, 4, 1, "RGB565"))
                    self.assertEqual(axis.check_video_stream(beats, 16, 4), [])
                    self.assertEqual(axis.read_memh(stem + ".memh"), beats)
                    pair.append(beats)
                self.assertEqual(_reference(pair[0], 16, 1, 1, 2, 6), pair[1])
                self.assertEqual(pair[0][0].tuser, 3 if mode == "split" else 1)

    def test_rtl_vector_replay(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)
            count, frames = write_rtl_vectors(path)
            inputs = axis.read_memh(path / "input.memh")
            outputs = axis.read_memh(path / "expected.memh")
            configs = [int(word, 16) for word in (path / "config.memh").read_text().split()]
        starts = [i for i, beat in enumerate(inputs) if beat.tuser & axis.TUSER_SOF]
        self.assertEqual((len(inputs), len(outputs)), (count, count))
        self.assertEqual((len(configs), len(starts), starts[0]), (frames, frames, 0))
        self.assertEqual({c >> 10 for c in configs}, {0, 1, 2, 3})
        self.assertEqual({(c >> 5) & 31 for c in configs if c & 0x800}, set(range(32)))
        self.assertEqual({c & 31 for c in configs if c & 0x400}, set(range(32)))
        for start, stop, cfg in zip(starts, starts[1:] + [count], configs):
            src = inputs[start:stop]
            width = next(i + 1 for i, b in enumerate(src) if b.tlast)
            height = len(src) // width
            axis.check_frame_size(width, height)
            self.assertEqual(axis.check_video_stream(src, width, height), [])
            expected = _reference(src, width, cfg >> 11, (cfg >> 10) & 1,
                                  (cfg >> 5) & 31, cfg & 31)
            self.assertEqual(outputs[start:stop], expected)

    @unittest.skipUnless(video_io.find_ffmpeg() and video_io.find_ffprobe(video_io.find_ffmpeg()),
                         "FFmpeg and ffprobe required for MP4 test")
    def test_decoded_mp4(self):
        frames = sensor_frames(3)
        with tempfile.TemporaryDirectory() as folder:
            path = str(Path(folder) / "sensor.mp4")
            subprocess.run([video_io.find_ffmpeg(), "-v", "error", "-f", "rawvideo",
                            "-pix_fmt", "rgb24", "-s", "160x120", "-r", "12",
                            "-i", "pipe:0", "-c:v", "mpeg4", "-q:v", "2", path],
                           input=b"".join(frame.tobytes() for frame in frames), check=True)
            decoded = video_io.load_video(path)
        self.assertEqual(len(decoded), 3)
        source, info = bridge.frames_to_beats(decoded)
        result = process_stream(source, 160, blc_offset=3)
        self.assertEqual(result, _reference(source, 160, 1, 1, 3, 6))
        self.assertNotEqual(result, process_stream(source, 160, blc_offset=3, en_dpc=0))
        restored = bridge.beats_to_frames(result, info)
        self.assertEqual(bridge.frames_to_beats(restored)[0], result)
