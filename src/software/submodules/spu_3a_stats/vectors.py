"""Small post-WB frames for hand calculation and later RTL comparison."""

import argparse
import json
from pathlib import Path

from general import axis
from .stats_3a import analyze_stream


DEFAULT_OUT = Path(__file__).resolve().parents[2] / "out/stats/vectors"


def write_results(path, config, frames):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(dict(config, frames=frames), indent=2) + "\n",
                    encoding="utf-8")


def write_vectors(directory=DEFAULT_OUT):
    root = Path(directory)
    cases = ("full", "split", "all_raw", "black", "white")
    samples = {0: 0, 2: 0xffff, 8: 0xf800, 10: 0x07e0}
    beats = []
    for case in cases:
        for i in range(16):
            # The twelve blue distractors must never enter the sums.
            pixel = samples.get(i, 0x001f)
            if case in ("black", "white"):
                pixel = 0 if case == "black" else 0xffff
            raw = case == "all_raw" or (case == "split" and i % 4 < 2)
            user = int(i == 0) | (axis.TUSER_LEFT_RAW if raw else 0)
            beats.append(axis.Beat(pixel, user, int(i % 4 == 3)))

    info = axis.StreamInfo(4, 4, len(cases), "RGB565")
    axis.write_trace(root / "post_wb.axis", beats, info, annotate=True,
                     comments=["Frame order: " + ", ".join(cases)])
    axis.write_memh(root / "post_wb.memh", beats)
    config = dict(width=4, height=4, ae_target_lo=96, ae_target_hi=160,
                  prev_ae_delta=0, auto_ae_en=1)
    write_results(root / "expected.json", config, analyze_stream(beats, **config))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = parser.parse_args(argv)
    write_vectors(args.out)
    print(f"5 frames (4x4) -> {args.out / 'expected.json'}")


if __name__ == "__main__":
    main()
