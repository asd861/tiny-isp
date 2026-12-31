"""Independently verify the generated data, including file byte and word order."""

from pathlib import Path
import tempfile
import unittest

from general import axis
from submodules.spu_blc_dpc.extended_vectors import write_channel, write_combined
from .test_blc_dpc import _reference


class TestExtendedVectors(unittest.TestCase):
    def test_combined_configuration_and_split_cross(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            self.assertEqual(write_combined(root), (131072, 2048))
            inputs = axis.read_memh(root / "input.memh")
            expected = axis.read_memh(root / "expected.memh")
            cfg = [int(w, 16) for w in (root / "config.memh").read_text().split()]
        self.assertEqual((len(inputs), len(expected), len(cfg)), (131072, 131072, 2048))
        for index, word in enumerate(cfg):
            offset, threshold = divmod(index % 1024, 32)
            self.assertEqual(word, 0xc00 | index % 1024)
            span = slice(index * 64, (index + 1) * 64)
            source = inputs[span]
            self.assertEqual(axis.check_video_stream(source, 8, 8), [])
            self.assertEqual([bool(p.tuser & axis.TUSER_LEFT_RAW) for p in source],
                             [index >= 1024 and i % 8 < 2 for i in range(64)])
            self.assertEqual(expected[span], _reference(source, 8, 1, 1, offset, threshold))

    def test_binary_channel_reference_layout(self):
        with tempfile.TemporaryDirectory() as folder:
            for bits in (5, 6):
                path = Path(folder) / "channel.bin"
                write_channel(path, bits)
                levels = 1 << bits
                self.assertEqual(path.stat().st_size, 32 * levels**3)
                with path.open("rb") as stream:
                    for code in range(32):
                        threshold = code * (levels // 32)
                        for left, right in [(0, 0), (1, 2), (levels-1, levels-1), (levels-2, 0)]:
                            stream.seek(((code * levels + left) * levels + right) * levels)
                            lo = min(left, right) - threshold
                            hi = max(left, right) + threshold
                            row = bytes(c if lo <= c <= hi else (left + right) // 2
                                        for c in range(levels))
                            self.assertEqual(stream.read(levels), row)
