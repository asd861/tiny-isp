"""SPU Stage 3: Piecewise-linear gamma / night-vision tone curve golden model."""

from .gamma_tone import (
    GAMMA_LINEAR,
    GAMMA_SRGB,
    GAMMA_NIGHT,
    GAMMA_SCURVE,
    CURVE_NAMES,
    tone_curve6,
    build_lut6,
    process_pixel,
    build_lut16,
    process_stream,
)

__all__ = [
    'GAMMA_LINEAR',
    'GAMMA_SRGB',
    'GAMMA_NIGHT',
    'GAMMA_SCURVE',
    'CURVE_NAMES',
    'tone_curve6',
    'build_lut6',
    'process_pixel',
    'build_lut16',
    'process_stream',
]
