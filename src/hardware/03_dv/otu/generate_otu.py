"""Seeded camera and AXI timing. Expected transactions come from the two OTU models."""
import random
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "software"))
from submodules.otu_dvp_rx.dvp_rx import _decode
from submodules.otu_motion_guard.motion_guard import _process_stream


def camera(rng, mode, w, h):
    """Place data at known edges, with setup/hold and randomized high/low lengths."""
    gray, lsb, vp, hp, neg, enable = [(mode >> b) & 1 for b in range(5, -1, -1)]
    raw, delivery = [], []
    nibbles = 2 if gray else 4

    def tick(x=0, active=0, vsync=0, last=False):
        sample = (x, hp ^ active, vp ^ vsync)
        if enable:
            raw.extend([sample + (neg,)] * rng.randint(2, 4))
        if last:
            delivery.append(len(raw) + 2 * enable)
        if enable:
            raw.extend([sample + (1-neg,)] * rng.randint(3, 7))
        else:
            raw.append(sample + (rng.getrandbits(1),))

    # In synchronous mode each tick is just one clk. With PCLK enabled
    # a tick spans at least five clocks, including the setup interval.
    min_level = 1 if enable else 2
    for unused in range(rng.randint(min_level, 4)):
        tick()
    # Relative to the first random frame: hold, change, hold, reverse.
    pixels = [rng.randrange(1 << (4*nibbles)) for _ in range(w*h)]
    changed = list(pixels)
    for k in range(w*h):
        if (k % w >= w//2) and (k // w < h//2):
            changed[k] = 0 if mode & 1 else (1 << (4*nibbles)) - 1
    for frame in (pixels, pixels, changed, changed, pixels):
        for unused in range(rng.randint(min_level, 3)):
            tick(vsync=1)
        for unused in range(rng.randint(1, 3)):
            tick()
        for k, word in enumerate(frame):
            for pos in range(nibbles):
                if rng.random() < .17:
                    for unused in range(rng.randint(1, 3)):
                        tick(rng.randrange(16))
                shift = 4 * (pos if lsb else nibbles-1-pos)
                tick((word >> shift) & 15, 1, last=pos == nibbles-1)
            if k % w == w-1:
                for unused in range(rng.randint(1, 5)):
                    tick()
        for unused in range(rng.randint(20 if enable else 96, 25 if enable else 110)):
            tick()
    beats = _decode(
        raw, w, h, gray, lsb, pclk_en=enable, pclk_pol=neg, href_pol=hp, vsync_pol=vp,
        strict_blanking=True)
    if len(beats) != len(delivery) or len(beats) != 5*w*h:
        raise AssertionError("Lost or gained input pixels")
    return raw, dict(zip(delivery, beats)), beats


def generate(path, seed, rounds):
    """Each word is {40-bit stimulus, 24-bit post-edge expectation, 48-bit signature}."""
    rng = random.Random(seed)
    stats = Counter()
    modes = list(range(64))
    with path.open("w", encoding="ascii") as output:
        for sweep in range(rounds):
            rng.shuffle(modes)
            for mode in modes:
                # Include non-power-of-two geometry and off-grid endpoints.
                # Larger cases use direct sampling to keep the vector file small.
                special = {0: (12, 4), 1: (4, 12), 4: (12, 12), 6: (16, 8),
                           16: (8, 20), 17: (4, 16), 24: (20, 12), 32: (4, 32),
                           36: (36, 24), 37: (12, 16), 48: (40, 4), 50: (16, 16),
                           56: (20, 28), 58: (16, 4)}
                w, h = special.get(mode, rng.choice([(4,4), (8,4), (4,8), (8,8)]))
                threshold = rng.choice((0, 1, 15, 16, 17, 255, rng.randint(0,255)))
                raw, by_cycle, beats = camera(rng, mode, w, h)
                reference = _process_stream(beats, w, h, threshold)
                config = (mode << 32) | ((w//4) << 24) | ((h//4) << 16) | (threshold << 8)
                for unused in range(2):
                    output.write("{:010x}000000000000000000\n".format(config))
                queued, accepted, age = None, 0, 0
                sig = 0
                stats['cases'] += 1
                for t, (n, href, vs, pclk) in enumerate(raw):
                    new = by_cycle.get(t)
                    ready = rng.randrange(10) < 5
                    # Force occasional drain+replace, bounded stalls otherwise.
                    if queued is not None and (new is not None or age >= 6):
                        ready = True
                    hit = eof = False
                    if queued is not None and ready:
                        accepted += 1
                        stats['beats'] += 1
                        stats['refill_on_handshake'] += int(new is not None)
                        if accepted % (w*h) == 0:
                            eof = True
                            values, hit = reference[accepted//(w*h) - 1]
                            sig = sum(code << (12*(3-i)) for i, code in enumerate(values))
                            stats['eof'] += 1
                            stats['hits'] += int(hit)
                        queued, age = None, 0
                    if queued is not None:
                        age += 1
                        stats['stall_cycles'] += 1
                        stats['stalled_sof'] += queued.tuser
                        stats['stalled_eol'] += queued.tlast
                    if new is not None:
                        queued = new
                    stim = ((1<<39) | (int(ready)<<38) | config | (n<<4) | (href<<3) |
                            (vs<<2) | (pclk<<1) | rng.getrandbits(1))
                    expect = (int(hit)<<23) | (int(eof)<<22)
                    if queued is not None:
                        expect |= (1<<20) | (queued.tlast<<18) | (queued.tuser<<16) | queued.tdata
                    output.write("{:010x}{:06x}{:012x}\n".format(stim,expect,sig))
                if queued is not None or accepted != len(beats):
                    raise AssertionError("Stimulus did not fully drain")
                stats['cycles'] += len(raw)+2
    if not (stats['cases'] == 64*rounds and stats['eof'] == 5*stats['cases']
            and 0 < stats['hits'] < stats['eof'] and stats['stalled_sof']
            and stats['stalled_eol'] and stats['refill_on_handshake']):
        raise AssertionError(stats)
    return dict(stats, seed=seed, register_combinations=64)
