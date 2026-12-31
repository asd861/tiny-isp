"""Replay post-WB snoop handshakes and generate frame-level 3A expectations."""

from pathlib import Path
from random import Random

from general import axis
from .stats_3a import analyze_stream
from .vectors import write_results

VALID, READY, DONE = 1 << 19, 1 << 20, 1 << 21


def _clocks(beats, frame_size, rng):
    for i, beat in enumerate(beats, 1):
        data = (beat.tlast << 18) | (beat.tuser << 16) | beat.tdata
        if rng.randrange(4) == 0:
            for _ in range(rng.randint(1, 4)):
                yield rng.choice((0, READY))
        # The sink belongs to the video pipeline. The 3A tap never drives it.
        if beat.tuser & 1 or rng.randrange(4) == 0:
            for _ in range(rng.randint(1, 8)):
                yield VALID | data
        yield READY | VALID | data
        if i % frame_size == 0:
            for _ in range(rng.randint(1, 7)):
                yield READY
            yield READY | DONE
            for _ in range(96):
                yield READY


def _decode(path, width, height, *, generated=False):
    """Only the built-in generator promises a specific pulse delay and idle tail."""
    axis.check_frame_size(width, height)
    size = width * height
    beats = []
    pulses = stalls = gaps = clocks = 0
    held = last_pixel = last_done = None
    with Path(path).open(encoding="utf-8") as stream:
        for lineno, line in enumerate(stream, 1):
            token = line.split("//", 1)[0].split("#", 1)[0].strip()
            if not token:
                continue
            tick = clocks
            clocks += 1
            try:
                word = int(token, 16)
            except ValueError:
                raise ValueError(f"{path}:{lineno}: expected one hex snoop word") from None
            if not 0 <= word < 2 * DONE:
                raise ValueError(f"{path}:{lineno}: snoop word outside 22-bit range")
            valid, ready = word & VALID, word & READY
            data = word & (VALID - 1)
            if held is not None and (not valid or data != held):
                raise ValueError(f"Unstable snoop input at tick {tick}")
            if word & DONE:
                if valid or last_pixel is None:
                    raise ValueError(f"Unexpected opu_frame_done at tick {tick}")
                if generated and not 2 <= tick - last_pixel <= 8:
                    raise ValueError(f"Unexpected generated pulse delay at tick {tick}")
                pulses += 1
                last_pixel, last_done = None, tick
            if not valid:
                gaps += 1
                continue
            if last_pixel is not None:
                raise ValueError(f"Missing opu_frame_done before tick {tick}")
            if generated and last_done is not None and tick - last_done <= 96:
                raise ValueError(f"Short generated inter-frame gap at tick {tick}")
            if not ready:
                held = data
                stalls += 1
                continue
            held = None
            beats.append(axis.Beat(data & 0xffff, (data >> 16) & 3, data >> 18))
            if len(beats) % size == 0:
                last_pixel = tick
    if held is not None or not pulses or pulses * size != len(beats):
        raise ValueError("Incomplete 3A input trace or missing opu_frame_done")
    if generated and (not stalls or not gaps or clocks - last_done - 1 < 96):
        raise ValueError("Missing generated stalls or trailing idle clocks")
    errors = axis.check_video_stream(beats, width, height)
    if errors:
        raise ValueError(errors[0])
    counts = dict(accepted=len(beats), frame_pulses=pulses, stalls=stalls, idle=gaps)
    return beats, counts


def read_snoop(path, width, height):
    """Read {done, ready, valid, last, user[1:0], data[15:0]} once per clock.

    Require one opu_frame_done after each complete frame. A stalled payload
    must stay valid and stable until its handshake. Ignore idle payload bits.
    """
    return _decode(path, width, height)[0]


def write_inputs(directory, wb_expected, seeds):
    # The final two WB replay frames are the 160x120 sunset_ball video.
    size = 160 * 120
    beats = axis.read_memh(wb_expected)[-2 * size:]
    if len(beats) != 2 * size or axis.check_video_stream(beats, 160, 120):
        raise ValueError("Expected two complete 160x120 WB frames")
    config = dict(width=160, height=120, auto_ae_en=1, ae_target_lo=96,
                  ae_target_hi=160, prev_ae_delta=0)
    reference = analyze_stream(beats, **config)
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    results = []
    for seed in seeds:
        path = directory / f"snoop_{seed}.memh"
        with path.open("w", encoding="ascii", newline="\n") as stream:
            for word in _clocks(beats, size, Random(seed)):
                stream.write(f"{word:06X}\n")
        accepted, counts = _decode(path, 160, 120, generated=True)
        if accepted != beats:
            raise ValueError(f"Snoop input differs from WB for seed {seed}")
        frames = analyze_stream(accepted, **config)
        if frames != reference:
            raise ValueError(f"3A results changed with timing for seed {seed}")
        expected = path.with_name(path.stem + "_expected.json")
        write_results(expected, config, frames)
        results.append(dict(seed=seed, **counts))
    return results
