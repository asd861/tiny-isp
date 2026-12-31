"""Stage 0 command-line inputs, metadata and output files."""

import contextlib
import io
from pathlib import Path
import tempfile
import unittest

from general import axis, nibble
from submodules.spu_in_unpack import __main__ as cli


class TestUnpackCli(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.pins = self.root / 'direct.nib'
        self.otu = self.root / 'otu.axis'
        self.out = self.root / 'stage0.axis'
        self.memh = self.out.with_suffix('.memh')
        self.info = axis.StreamInfo(4, 4, 2, 'RGB565')
        self.beats = [axis.Beat(i, int(i % 16 == 0), int(i % 4 == 3)) for i in range(32)]

    def _run(self, source, *options):
        return cli.main(['run', '--in', str(source), '--out', str(self.out), '--memh', *options])

    def _invalid(self, source, *options):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
            self._run(source, *options)
        self.assertEqual(error.exception.code, 2)
        self.assertFalse(self.out.exists())
        self.assertFalse(self.memh.exists())

    def test_gray8_ui_header(self):
        # Active-low HREF and VSYNC, 0xAB low nibble first, two frames.
        pins = [(0, 1, 0)] * 2 + [(11, 0, 1), (10, 0, 1)] * 16
        nibble.write_nibble_trace(self.pins, pins * 2, comments=(
            'width=4 height=4 frames=2 format=GRAY8', 'nibble_lsb_first=1',
            'timing: gap_prob=0.0 href_pol=1 seed=1 vsync_pol=1'))
        self.assertEqual(self._run(self.pins, '--split-demo-en', '1', '--split-x', '1'), 0)
        expected = [axis.Beat(0xad55, b.tuser | (2 if i % 4 < 2 else 0), b.tlast)
                    for i, b in enumerate(self.beats)]
        self.assertEqual(axis.read_trace(self.out), (expected, self.info))
        self.assertEqual(axis.read_memh(self.memh), expected)

    def test_rgb565_without_header_and_explicit_overrides(self):
        pins = nibble.beats_to_nibbles(self.beats, 4, 4)
        nibble.write_nibble_trace(self.pins, pins)
        self._invalid(self.pins)
        size = ['--width', '4', '--height', '4']
        self.assertEqual(self._run(self.pins, *size), 0)
        self.assertEqual(axis.read_trace(self.out), (self.beats, self.info))
        nibble.write_nibble_trace(self.pins, pins, comments=(
            'width=8 height=8 frames=2 format=GRAY8 nibble_lsb_first=1 href_pol=1 vsync_pol=1',))
        self.assertEqual(self._run(self.pins, *size, '--fmt', 'rgb565', '--nibble-lsb-first',
                                   '0', '--href-pol', '0', '--vsync-pol', '0'), 0)
        self.assertEqual(axis.read_memh(self.memh), self.beats)

    def test_otu_retags_and_preserves_source(self):
        axis.write_trace(self.otu, self.beats, self.info)
        original = self.otu.read_bytes()
        self.assertEqual(self._run(self.otu, '--split-demo-en', '1', '--split-x', '255'), 0)
        expected = [b._replace(tuser=b.tuser | 2) for b in self.beats]
        self.assertEqual(axis.read_trace(self.out), (expected, self.info))
        self.assertEqual(axis.read_memh(self.memh), expected)
        self.assertEqual(self.otu.read_bytes(), original)

    def test_invalid_traces_and_options(self):
        pins = nibble.beats_to_nibbles(self.beats, 4, 4)
        for config, data in [('frames=1', pins), ('frames=2', pins + [(1, 1, 0)]),
                             ('format=BAD', pins), ('href_pol=2', pins), ('frames=0', [])]:
            with self.subTest(config=config):
                nibble.write_nibble_trace(self.pins, data, comments=('width=4 height=4 ' + config,))
                self._invalid(self.pins)
        for info in (self.info._replace(frames=3), self.info._replace(fmt='GRAY8')):
            axis.write_trace(self.otu, self.beats, info)
            self._invalid(self.otu)
        axis.write_trace(self.otu, self.beats, self.info)
        for opt in (['--split-x', '256'], ['--split-x', '-1'], ['--fmt', 'RGB565']):
            self._invalid(self.otu, *opt)

    def test_protect_input_and_preflight_memh_destination(self):
        axis.write_trace(self.out, self.beats, self.info)
        initial = self.out.read_bytes()
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            self._run(self.out)
        self.assertEqual(self.out.read_bytes(), initial)
        self.assertFalse(self.memh.exists())
        self.memh.mkdir()
        axis.write_trace(self.otu, self.beats, self.info)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            self._run(self.otu, '--split-demo-en', '1')
        self.assertEqual(self.out.read_bytes(), initial)
