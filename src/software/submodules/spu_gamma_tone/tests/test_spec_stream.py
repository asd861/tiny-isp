"""Check the Gamma stream contract using hand-computed pixels and a transfer scoreboard."""

import random
import unittest

from general.axis import Beat, check_video_stream
from submodules.spu_gamma_tone import GammaTone, process_stream


# RGB565 results in selector order 00, 01, 10, 11. Column 00 is the stimulus.
# No model function or generated trace is used to compute the expected payload.
PIXELS = (
    (0x2104, 0x632C, 0x8410, 0x1082),
    (0xCB26, 0xE54E, 0xF612, 0xE2A3),
    (0x1082, 0x4228, 0x4208, 0x0841),
    (0x06A0, 0x0740, 0x07C0, 0x0740),
    (0x06C0, 0x0740, 0x07E0, 0x0760),
)


def frame(index, enabled, mode, split):
    """An 8x4 frame with optional bypass of the left four columns."""
    for i in range(32):
        raw = split and i % 8 < 4
        user = int(i == 0) | (int(raw) << 1)
        last = int(i % 8 == 7)
        values = PIXELS[(i + index) % len(PIXELS)]
        result = values[mode] if enabled and not raw else values[0]
        yield Beat(values[0], user, last), Beat(result, user, last)


class TestGammaStream(unittest.TestCase):
    def test_split_line_with_stalled_first_and_last_outputs(self):
        # The first pixel bypasses, yet its Night setting governs the right side.
        a = Beat(0x2104, 3, 0)
        b = Beat(0x2104, 2, 0)
        c = Beat(0x2104, 0, 0)
        d = Beat(0x2104, 0, 1)
        out_c = Beat(0x8410, 0, 0)
        out_d = Beat(0x8410, 0, 1)
        # Input, downstream ready, expected upstream ready, output BEFORE the edge.
        trace = (
            (a, True, True, None),
            (b, False, False, a),
            (b, True, True, a),
            (c, True, True, b),
            (d, True, True, out_c),
            (None, False, False, out_d),
            (None, True, True, out_d),
            (None, True, True, None),
        )
        dut = GammaTone()
        for i, (beat, ready, expected_ready, expected_out) in enumerate(trace):
            observed = dut.step(beat, m_ready=ready, en_gamma=int(i == 0), gamma_sel=2)
            self.assertEqual(observed, (expected_ready, expected_out), "edge %d" % i)

    def test_reset_cancels_pending_and_clears_configuration(self):
        dut = GammaTone()
        first = Beat(0x2104, 1, 0)
        data = Beat(0xCB26, 0, 0)
        self.assertEqual(dut.step(first, gamma_sel=2, m_ready=False), (True, None))
        self.assertEqual(dut.step(m_ready=False), (False, Beat(0x8410, 1, 0)))
        # A reset edge cannot deliver the held item or accept another SOF.
        self.assertEqual(dut.step(first, rst_n=False), (False, None))
        self.assertEqual(dut.step(rst_n=False, m_ready=False), (False, None))
        self.assertEqual(dut.step(data, gamma_sel=2), (True, None))
        self.assertEqual(dut.step(first, gamma_sel=3), (True, data))
        self.assertEqual(dut.step(), (True, Beat(0x1082, 1, 0)))
        self.assertEqual(dut.step(), (True, None))

    def test_stalled_sof_configuration_probe(self):
        # Deliberate robustness probe outside the normal stable-config contract.
        # Only the accepted SOF may affect the first pixel and subsequent pixels.
        dut = GammaTone()
        first = Beat(0x2104, 1, 0)
        tail = Beat(0xCB26, 0, 1)
        self.assertEqual(dut.step(tail), (True, None))
        self.assertEqual(dut.step(first, m_ready=False, gamma_sel=2), (False, tail))
        self.assertEqual(dut.step(first, gamma_sel=1), (True, tail))
        self.assertEqual(dut.step(tail, gamma_sel=3), (True, Beat(0x632C, 1, 0)))
        self.assertEqual(dut.step(), (True, Beat(0xE54E, 0, 1)))

    def test_batch_stream_before_sof_and_two_frames(self):
        for en in (0, 1):
            for mode in range(4):
                with self.subTest(enable=en, mode=mode):
                    tail = Beat(0xCB26, 0, 1)
                    samples = [(tail, tail)]
                    samples.extend(frame(0, en, mode, False))
                    samples.extend(frame(1, en, mode, True))
                    inputs, expected = zip(*samples)
                    self.assertEqual(list(process_stream(inputs, en, mode)), list(expected))

    def _run_frames(self, random_stalls):
        # All 16 enable/mode/split combinations, each repeated four times.
        samples = []
        for f in range(64):
            en, mode, split = (f >> 2) & 1, f & 3, (f >> 3) & 1
            for beat, result in frame(f, en, mode, split):
                # Change both ports on every non-SOF pixel to challenge the frame latch.
                cfg = (en, mode) if beat.tuser & 1 else (1 - en, mode ^ 3)
                samples.append((beat, result, cfg))

        rng = random.Random(0x565)
        dut = GammaTone()
        accepted = 0
        delivered = []
        held = False
        stalls = sof_waits = eol_waits = bubbles = 0
        for cycle in range(16 * len(samples)):
            ready = not random_stalls or rng.random() >= 0.35
            current = None
            cfg = (1, 1)
            if accepted < len(samples):
                # A blocked source holds its payload and configuration until accepted.
                if held or not random_stalls or rng.random() >= 0.25:
                    current, _, cfg = samples[accepted]
                else:
                    bubbles += 1

            # Expected data comes from transfer order, independent of clock timing.
            pending = accepted - len(delivered)
            self.assertIn(pending, (0, 1))
            expected = samples[len(delivered)][1] if pending else None
            s_ready, out = dut.step(current, m_ready=ready, en_gamma=cfg[0], gamma_sel=cfg[1])
            self.assertEqual((s_ready, out), (not pending or ready, expected), "edge %d" % cycle)
            if out is not None:
                if ready:
                    delivered.append(out)
                else:
                    stalls += 1
                    eol_waits += out.tlast
            held = current is not None and not s_ready
            if held:
                sof_waits += current.tuser & 1
            elif current is not None:
                accepted += 1
            if len(delivered) == len(samples):
                break

        self.assertEqual(accepted, 2048)
        self.assertEqual(delivered, [sample[1] for sample in samples])
        self.assertEqual(check_video_stream(delivered, 8, 4), [])
        self.assertEqual(dut.step(), (True, None))
        if random_stalls:
            self.assertGreater(min(stalls, sof_waits, eol_waits, bubbles), 0)
        else:
            self.assertEqual(cycle + 1, len(samples) + 1)
        return cycle + 1, stalls, sof_waits, eol_waits, bubbles

    def test_back_to_back_frames_one_pixel_each_cycle(self):
        self._run_frames(random_stalls=False)

    def test_seeded_source_bubbles_and_sink_backpressure(self):
        self._run_frames(random_stalls=True)


if __name__ == "__main__":
    unittest.main()
