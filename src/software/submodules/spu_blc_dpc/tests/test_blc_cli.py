"""Round-trip and failure handling for the BLC/DPC trace CLI."""

import contextlib
import io
from pathlib import Path
import tempfile
import unittest

from general import axis
from submodules.spu_blc_dpc import __main__ as cli


class TestBlcDpcCli(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.src = self.root / 'input.axis'
        self.dst = self.root / 'output.axis'
        self.info = axis.StreamInfo(4, 4, 2, 'RGB565')
        # One bright spike per row. The first column is on the raw side.
        self.beats = [axis.Beat(0xffff if i % 4 == 2 else 0,
                                int(i % 16 == 0) | (2 if i % 4 < 2 else 0),
                                int(i % 4 == 3)) for i in range(32)]

    def test_trace_and_memh(self):
        axis.write_trace(str(self.src), self.beats, self.info)
        for options, peak in [
            ([], 0),
            (['--en-dpc', '0', '--blc-offset', '31'], 0x0020),
            # R/B match the threshold (31), only G exceeds it (63 > 62).
            (['--en-blc', '0', '--blc-offset', '31', '--dpc-thresh', '31'], 0xf81f),
        ]:
            with self.subTest(options=options):
                args = ['run', '--in', str(self.src), '--out', str(self.dst), '--memh']
                self.assertEqual(cli.main(args + options), 0)
                expected = [b._replace(tdata=peak if b.tdata else 0) for b in self.beats]
                self.assertEqual(axis.read_trace(str(self.dst)), (expected, self.info))
                self.assertEqual(axis.read_memh(str(self.dst.with_suffix('.memh'))), expected)
                self.assertEqual(axis.read_trace(str(self.src)), (self.beats, self.info))

    def test_invalid_input_never_writes_outputs(self):
        bad_sof = self.beats[:16] + [self.beats[16]._replace(tuser=2)] + self.beats[17:]
        for info, beats, options in [
            (self.info, self.beats, ['--blc-offset', '-1']),
            (self.info, self.beats, ['--dpc-thresh', '32']),
            (self.info, self.beats, ['--en-dpc', '2']),
            (self.info, bad_sof, []),
            (self.info, self.beats[:-1] + [self.beats[-1]._replace(tlast=0)], []),
            (self.info, self.beats[:-1], []),
            (self.info._replace(fmt='GRAY8'), self.beats, []),
            (self.info._replace(frames=0), [], []),
            (self.info._replace(width=2, height=8), self.beats, []),
        ]:
            with self.subTest(info=info, options=options, length=len(beats)):
                axis.write_trace(str(self.src), beats, info)
                args = ['run', '--in', str(self.src), '--out', str(self.dst), '--memh']
                with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as exc:
                    cli.main(args + options)
                self.assertEqual(exc.exception.code, 2)
                self.assertEqual(list(self.root.iterdir()), [self.src])

    def test_protect_input_from_both_output_paths(self):
        for source in (self.dst.with_suffix('.memh'), self.dst):
            with self.subTest(source=source):
                axis.write_trace(str(source), self.beats, self.info)
                original = source.read_bytes()
                with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as exc:
                    cli.main(['run', '--in', str(source), '--out', str(self.dst), '--memh'])
                self.assertEqual(exc.exception.code, 2)
                self.assertEqual(source.read_bytes(), original)
                self.assertEqual(list(self.root.iterdir()), [source])
                source.unlink()


if __name__ == '__main__':
    unittest.main()
