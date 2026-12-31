"""SPU statistics tap on the linear RGB565 stream after white balance."""

from .stats_3a import analyze_frame, analyze_stream, compute_frame_stats, next_ae_delta

STATUS = "implemented"

__all__ = ["STATUS", "compute_frame_stats", "analyze_frame", "analyze_stream",
           "next_ae_delta"]
