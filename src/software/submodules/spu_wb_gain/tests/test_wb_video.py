"""Integration checks for real MP4 input and split-screen white balance."""

import os
import subprocess
import tempfile
import unittest

from general import axis, bridge, video_io
from submodules.spu_wb_gain import process_stream


@unittest.skipUnless(video_io.find_ffmpeg() and video_io.find_ffprobe(video_io.find_ffmpeg()),
                     'real ffmpeg/ffprobe not installed')
class TestWbVideo(unittest.TestCase):
    def test_mp4_split_rgb565_and_reconstructed_frames(self):
        width, height = 32, 24
        with tempfile.TemporaryDirectory() as folder:
            clip = os.path.join(folder, 'wb test.mp4')
            subprocess.check_call([
                video_io.find_ffmpeg(), '-v', 'error', '-f', 'lavfi',
                '-i', 'testsrc=size=96x72:rate=12', '-frames:v', '4',
                '-c:v', 'mpeg4', '-q:v', '2', clip,
            ])
            frames = video_io.load_video(clip, width=width, height=height, max_frames=None)

        self.assertEqual(len(frames), 4)
        self.assertNotEqual(frames[0].tobytes(), frames[-1].tobytes())
        beats, info = bridge.frames_to_beats(frames, split_x=width // 2)
        result = process_stream(beats, gain_r=3, gain_g=4, gain_b=6)
        self.assertEqual(len(result), len(frames) * width * height)
        self.assertEqual(axis.check_video_stream(result, width, height), [])
        rendered = bridge.beats_to_frames(result, info)
        self.assertEqual(len(rendered), len(frames))

        # MP4 is lossy. Derive the reference from the actual decoded RGB bytes.
        for f, frame in enumerate(frames):
            for y in range(height):
                for x in range(width):
                    r8, g8, b8 = frame.getpixel((x, y))
                    r, g, b = r8 // 8, g8 // 4, b8 // 8
                    raw = x < width // 2
                    if not raw:
                        r = r // 2 + r // 4
                        b = min(31, b + b // 2)
                    user = int(x == y == 0) | (axis.TUSER_LEFT_RAW if raw else 0)
                    expected = axis.Beat(r * 2048 + g * 32 + b, user, int(x == width - 1))
                    pos = (f, x, y)
                    self.assertEqual(result[(f * height + y) * width + x], expected, pos)
                    rgb = (8 * r + r // 4, 4 * g + g // 16, 8 * b + b // 4)
                    self.assertEqual(rendered[f].getpixel((x, y)), rgb, pos)

    def test_invalid_mp4_rejected_before_processing(self):
        with tempfile.TemporaryDirectory() as folder:
            clip = os.path.join(folder, 'invalid.mp4')
            with open(clip, 'wb') as stream:
                stream.write(b'invalid media')
            with self.assertRaisesRegex(ValueError, 'ffprobe'):
                video_io.load_video(clip)
