"""Check the handshake boundary between the WB stream and 3A statistics."""

import json
from pathlib import Path
import tempfile
import unittest

from general import axis
from submodules.spu_3a_stats.timing_vectors import read_snoop, write_inputs


def _frame(value, width=4, height=4):
    return [axis.Beat(value, int(i == 0), int(i % width == width - 1))
            for i in range(width * height)]


def _transfers(beats):
    # 0x18 in the top byte means both valid and ready.
    return [0x180000 | (b.tlast << 18) | (b.tuser << 16) | b.tdata for b in beats]


class TestStatsTiming(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.trace = self.root / "input.memh"
        self.beats = _frame(0xabcd)
        self.words = _transfers(self.beats)

    def read(self, words):
        self.trace.write_text("# one word per clock\n\n" +
                              "".join(f"{w:06X} // {i}\n" for i, w in enumerate(words)),
                              encoding="ascii")
        return read_snoop(str(self.trace), 4, 4)

    def test_one_transfer_after_stall_and_arbitrary_idle(self):
        # The first SOF and the first EOL are each held for many cycles.
        # A delayed OPU pulse and a file ending right at DONE are valid.
        words = list(self.words)
        words[0] |= 1 << 17
        trace = [0x07ffff] + [words[0] ^ 0x100000] * 120 + words[:3]
        trace += [words[3] ^ 0x100000] * 19 + words[3:] + [0] * 210 + [0x200000]
        trace += self.words + [0x300000]
        self.assertEqual(self.read(trace),
                         [axis.Beat(0xabcd, 3, 0)] + self.beats[1:] + self.beats)

    def test_reject_changed_or_dropped_payload(self):
        held = self.words[0] ^ 0x100000
        for changed in (0, held ^ 1, held ^ 0x10000, held ^ 0x20000,
                        held ^ 0x40000, self.words[0] ^ 1):
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                self.read([held, changed] + self.words + [0x200000])

    def test_reject_invalid_words_dimensions_and_frame_markers(self):
        done = [0x200000]
        frame = self.words + done
        for prefix in (-1, 0x400000):
            with self.subTest(prefix=prefix), self.assertRaises(ValueError):
                self.read([prefix] + frame)
        for pos, bit in ((0, 16), (1, 16), (2, 18), (3, 18)):
            invalid = list(frame)
            invalid[pos] ^= 1 << bit
            with self.subTest(pos=pos), self.assertRaises(ValueError):
                self.read(invalid)
        for words in ([], done, self.words, frame + done, self.words[:3] + done,
                      self.words + frame, self.words + [0x380000], frame + [0x090000]):
            with self.subTest(words=words), self.assertRaises(ValueError):
                self.read(words)
        self.trace.write_text("xxxxxx\n", encoding="ascii")
        with self.assertRaises(ValueError):
            read_snoop(self.trace, 4, 4)
        self.read(frame)
        with self.assertRaises(ValueError):
            read_snoop(self.trace, 1024, 4)

    def test_seeded_trace_outputs_match_post_wb_frame_results(self):
        source = self.root / "wb.memh"
        axis.write_memh(source, _frame(0xffff, 160, 120) + _frame(0, 160, 120))
        rows = write_inputs(self.root, source, [7, 42])
        self.assertEqual([r["seed"] for r in rows], [7, 42])
        for row in rows:
            self.assertEqual((row["accepted"], row["frame_pulses"]), (38400, 2))
            self.assertGreater(row["stalls"], 0)
            self.assertGreater(row["idle"], 0)
        first = self.root / "snoop_7_expected.json"
        self.assertEqual(first.read_bytes(), (self.root / "snoop_42_expected.json").read_bytes())
        white, black = json.loads(first.read_text(encoding="utf-8"))["frames"]
        self.assertEqual(white["accumulators"]["n"], 4800)
        self.assertEqual(white["stats"]["ae_clip_hi"], 255)
        self.assertEqual(white["stats"]["next_ae_delta"], -1)
        self.assertEqual(white["registers"]["0x17"], 15)
        self.assertEqual(black["prev_ae_delta"], -1)
        self.assertEqual(black["stats"]["ae_clip_lo"], 255)
        self.assertEqual(black["stats"]["next_ae_delta"], 0)
