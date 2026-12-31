"""Generate deterministic RGB565 input and expected transfers for WB RTL."""

from pathlib import Path

from general import axis, bridge, scenes
from .wb_gain import process_stream


def write_vectors(directory):
    """Write a pair of 19-bit traces and one configuration per accepted SOF."""
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    inputs, expected, configs = [], [], []

    def add_frame(beats, gains, auto=0, delta=0, enable=1):
        r, g, b = gains
        inputs.extend(beats)
        expected.extend(process_stream(beats, enable, r, g, b, delta, auto))
        # {en_wb, auto_ae_en, gain_r, gain_g, gain_b, signed ae_delta}
        configs.append((enable << 17) | (auto << 16) | (r << 12) |
                       (g << 8) | (b << 4) | (delta & 15))

    # Each of the 512 frames sweeps all native values on all three channels.
    ramp = [axis.Beat(((i % 32) << 11) | (i << 5) | (31 - i % 32),
                      int(i == 0), int(i % 8 == 7)) for i in range(64)]
    for auto in (0, 1):
        for code in range(16):
            for delta in range(-8, 8):
                add_frame(ramp, (code, (code + 5) % 16, 15 - code), auto, delta)

    # A full 256 x 256 identity frame exercises every RGB565 word.
    add_frame([axis.Beat(i, int(i == 0), int(i % 256 == 255))
               for i in range(65536)], (4, 4, 4))

    # Same two-frame scene and register codes as the hardware spec, Appendix A.2.
    for image in scenes.make_scene("sunset_ball", frames=2):
        beats, _ = bridge.frames_to_beats([image])
        add_frame(beats, (3, 4, 6))

    axis.write_memh(str(directory / "input.memh"), inputs)
    axis.write_memh(str(directory / "expected.memh"), expected)
    with (directory / "config.memh").open("w", encoding="ascii") as fp:
        for value in configs:
            fp.write("{:05X}\n".format(value))
    return len(inputs), len(configs)
