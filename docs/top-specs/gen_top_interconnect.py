#!/usr/bin/env python3
"""Generate a clean, minimalist vector top-level interconnect diagram for tiny-isp."""

from pathlib import Path
import html

OUT_DIR = Path(__file__).resolve().parent
SVG_PATH = OUT_DIR / "tiny_isp_top_interconnect.svg"
PNG_PATH = OUT_DIR / "tiny_isp_top_interconnect.png"

W, H = 1360, 700
FONT_SANS = "Noto Sans CJK SC, DejaVu Sans, sans-serif"
FONT_MONO = "DejaVu Sans Mono, monospace"


def esc(s: str) -> str:
    return html.escape(s, quote=True)


def build_svg() -> str:
    els = []
    add = els.append

    # Header + SVG 1.1 compatible start/end markers (works in all browsers & librsvg)
    add('<?xml version="1.0" encoding="UTF-8"?>')
    add(f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">')
    add("<defs>")
    for name, color in [
        ("data", "#0F172A"),
        ("ctrl", "#64748B"),
        ("pwr", "#2563EB"),
    ]:
        add(
            f'  <marker id="end_{name}" viewBox="0 0 10 10" refX="8.5" refY="5" '
            f'markerWidth="7" markerHeight="7" orient="auto">'
            f'<path d="M 1 1.5 L 9 5 L 1 8.5 z" fill="{color}"/></marker>'
        )
        add(
            f'  <marker id="start_{name}" viewBox="0 0 10 10" refX="1.5" refY="5" '
            f'markerWidth="7" markerHeight="7" orient="auto">'
            f'<path d="M 9 1.5 L 1 5 L 9 8.5 z" fill="{color}"/></marker>'
        )
    add("</defs>")

    # Pure white background
    add(f'<rect x="0" y="0" width="{W}" height="{H}" fill="#FFFFFF"/>')

    # Minimal Title
    add(
        f'<text x="{W/2}" y="42" text-anchor="middle" font-family="{FONT_SANS}" '
        f'font-size="22" font-weight="700" fill="#0F172A">tiny-isp 顶层互连框图</text>'
    )
    add(
        f'<text x="{W/2}" y="66" text-anchor="middle" font-family="{FONT_SANS}" '
        f'font-size="13" fill="#64748B">纯视频流双模式（OV 摄像头 / 直接视频流） · 5 大功能模块（CRU / PMU / OTU / SPU / OPU）</text>'
    )

    # Outer Chip Frame
    add(
        '<rect x="220" y="92" width="920" height="528" rx="14" ry="14" '
        'fill="#FAFCFF" stroke="#CBD5E1" stroke-width="1.6"/>'
    )
    add(
        f'<text x="238" y="114" font-family="{FONT_MONO}" font-size="12" '
        f'font-weight="600" fill="#64748B">tt_um_&lt;user&gt;_tiny_isp</text>'
    )

    # Helper for clean module cards
    def box(x, y, w, h, fill, stroke, title, subtitle, lines):
        add(
            f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="10" ry="10" '
            f'fill="{fill}" stroke="{stroke}" stroke-width="1.8"/>'
        )
        cx = x + w / 2
        add(
            f'<text x="{cx}" y="{y + 34}" text-anchor="middle" font-family="{FONT_SANS}" '
            f'font-size="18" font-weight="700" fill="#0F172A">{esc(title)}</text>'
        )
        add(
            f'<text x="{cx}" y="{y + 56}" text-anchor="middle" font-family="{FONT_SANS}" '
            f'font-size="13" font-weight="600" fill="{stroke}">{esc(subtitle)}</text>'
        )
        add(
            f'<line x1="{x + 18}" y1="{y + 68}" x2="{x + w - 18}" y2="{y + 68}" '
            f'stroke="{stroke}" stroke-opacity="0.25" stroke-width="1"/>'
        )
        for i, line in enumerate(lines):
            add(
                f'<text x="{cx}" y="{y + 92 + i * 22}" text-anchor="middle" '
                f'font-family="{FONT_MONO}" font-size="11.5" fill="#475569">{esc(line)}</text>'
            )

    # Top Row: CRU & PMU
    box(
        260, 134, 395, 132,
        fill="#EFF6FF", stroke="#3B82F6",
        title="CRU", subtitle="控制及寄存器模块",
        lines=["cru_cfg_if · cru_cdc_bridge", "cru_csr_bank (Shadow/3A) · cru_in_mux"],
    )
    box(
        725, 134, 375, 132,
        fill="#F1F5F9", stroke="#64748B",
        title="PMU", subtitle="能源管理模块",
        lines=["pmu_fsm_dvfs · pmu_clk_gen", "pmu_dft_clamp"],
    )

    # Bottom Row: OTU -> SPU -> OPU
    box(
        260, 412, 215, 168,
        fill="#FFFBEB", stroke="#D97706",
        title="OTU", subtitle="OV 转换视频流",
        lines=["otu_dvp_rx", "otu_motion_guard", "(48-bit 4-Quad)"],
    )
    box(
        535, 412, 315, 168,
        fill="#F0FDFA", stroke="#0D9488",
        title="SPU", subtitle="视频流处理（Mini-ISP）",
        lines=["unpack → BLC/DPC → WB/AE", "→ Gamma → Sharp/FX/分屏", "+ spu_3a_stats (Auto-AE)"],
    )
    box(
        910, 412, 190, 168,
        fill="#F0F9FF", stroke="#0284C7",
        title="OPU", subtitle="输出处理",
        lines=["opu_stream_pack", "opu_sync_ctrl", "(+ 彩条自检)"],
    )

    def poly(pts, color, width=1.8, dash=None, start_m=None, end_m=None):
        pstr = " ".join(f"{x},{y}" for x, y in pts)
        attrs = [
            f'points="{pstr}"',
            'fill="none"',
            f'stroke="{color}"',
            f'stroke-width="{width}"',
            'stroke-linejoin="round"',
        ]
        if dash:
            attrs.append(f'stroke-dasharray="{dash}"')
        if start_m:
            attrs.append(f'marker-start="url(#{start_m})"')
        if end_m:
            attrs.append(f'marker-end="url(#{end_m})"')
        add(f"<polyline {' '.join(attrs)}/>")

    def label(x, y, text, color="#334155", size=11.5, anchor="middle", mono=False):
        fam = FONT_MONO if mono else FONT_SANS
        add(
            f'<text x="{x}" y="{y}" text-anchor="{anchor}" '
            f'font-family="{fam}" font-size="{size}" fill="{color}">{esc(text)}</text>'
        )

    # ------------------------------------------------------------------
    # 1. External I/O Stubs (Left & Right)
    # ------------------------------------------------------------------
    # Left top: 2-wire async cfg <-> CRU
    poly([(186, 174), (258, 174)], "#64748B", 1.7, dash="5,4", start_m="start_ctrl", end_m="end_ctrl")
    label(172, 170, "cfg_sck / cfg_sio", "#334155", 12, "end", mono=True)
    label(172, 188, "2 线异步配置口", "#64748B", 11, "end")

    # Left mid: 4-bit video/camera input -> CRU
    poly([(186, 232), (258, 232)], "#0F172A", 2.2, end_m="end_data")
    label(172, 226, "pix_in[3:0], href,", "#0F172A", 12, "end", mono=True)
    label(172, 243, "vsync, cam_pclk", "#0F172A", 12, "end", mono=True)
    label(172, 260, "摄像头 / 视频流输入", "#64748B", 11, "end")

    # Right top: System / PMU Inputs -> PMU
    poly([(1174, 174), (1102, 174)], "#2563EB", 1.6, dash="3,3", end_m="end_pwr")
    label(1186, 168, "clk, rst_n, test_mode", "#1E40AF", 11.5, "start", mono=True)
    label(1186, 185, "vdd_ready, cap_ok", "#1E40AF", 11.5, "start", mono=True)

    # Right mid: PMU Outputs <- PMU
    poly([(1100, 232), (1174, 232)], "#2563EB", 1.6, dash="3,3", end_m="end_pwr")
    label(1186, 226, "cam_xclk, vid[1:0]", "#1E40AF", 11.5, "start", mono=True)
    label(1186, 243, "motion_irq, sys_active", "#1E40AF", 11.5, "start", mono=True)

    # Right bottom: Video Stream Out <- OPU
    poly([(1100, 496), (1174, 496)], "#0F172A", 2.2, end_m="end_data")
    label(1186, 490, "pix_out[3:0]", "#0F172A", 12, "start", mono=True)
    label(1186, 507, "out_valid, out_sof", "#0F172A", 12, "start", mono=True)
    label(1186, 524, "4-bit 实时视频流输出", "#64748B", 11, "start")

    # ------------------------------------------------------------------
    # 2. Internal CRU <-> PMU
    # ------------------------------------------------------------------
    poly([(657, 200), (723, 200)], "#64748B", 1.7, dash="5,4", start_m="start_ctrl", end_m="end_ctrl")
    label(690, 188, "配置 / 状态", "#475569", 11)

    # ------------------------------------------------------------------
    # 3. Internal Power / Clock / Reset / Wake Bus (Dotted Blue)
    # ------------------------------------------------------------------
    # PMU trunk down at x=780 into SPU (y=266..410)
    poly([(780, 266), (780, 410)], "#2563EB", 1.6, dash="3,3", end_m="end_pwr")
    # Horizontal distribution bus at y=316: left to OTU (x=405), right to OPU (x=960)
    poly([(405, 410), (405, 316), (960, 316), (960, 410)], "#2563EB", 1.6, dash="3,3", start_m="start_pwr", end_m="end_pwr")
    # Junction dot on PMU trunk
    add('<circle cx="780" cy="316" r="3.2" fill="#2563EB"/>')

    # Clean direct feedback arrows (no corner clutter!)
    # OPU frame_done straight up into PMU at x=1030
    poly([(1030, 412), (1030, 268)], "#2563EB", 1.6, dash="3,3", end_m="end_pwr")
    # OTU motion_hit up to PMU at x=440 -> y=292 -> x=752 -> PMU (clean separate return track!)
    poly([(440, 412), (440, 294), (752, 294), (752, 268)], "#2563EB", 1.5, dash="3,3", end_m="end_pwr")

    # Crisp non-overlapping labels for blue signals
    label(870, 308, "clk / rst / pwr / iso", "#2563EB", 11, mono=True)
    label(450, 396, "motion_hit ↑", "#2563EB", 10.5, "start", mono=True)
    label(1038, 360, "frame_done ↑", "#2563EB", 10.5, "start", mono=True)

    # ------------------------------------------------------------------
    # 4. Internal Control / Shadow CSR & 3A Stats (Dashed Gray)
    # ------------------------------------------------------------------
    poly([(630, 268), (630, 410)], "#64748B", 1.6, dash="5,4", start_m="start_ctrl", end_m="end_ctrl")
    label(639, 360, "Shadow CSR ↓", "#475569", 10.5, "start")
    label(639, 376, "3A Stats ↑", "#475569", 10.5, "start")

    # ------------------------------------------------------------------
    # 5. Internal Video Data Paths (Bold Solid Dark)
    # ------------------------------------------------------------------
    # Mode 1: CRU -> OTU (ov_mode=1)
    poly([(330, 266), (330, 410)], "#0F172A", 2.2, end_m="end_data")
    label(320, 354, "ov_mode = 1", "#0F172A", 11, "end", mono=True)
    label(320, 370, "DVP 原始流", "#475569", 10.5, "end")

    # Mode 2: CRU -> SPU (ov_mode=0, Video-Direct bypass OTU)
    poly([(565, 266), (565, 410)], "#0F172A", 2.2, end_m="end_data")
    label(555, 344, "ov_mode = 0", "#0F172A", 11, "end", mono=True)
    label(555, 360, "直接视频流", "#475569", 10.5, "end")

    # OTU -> SPU (AXI4-Stream)
    poly([(475, 496), (533, 496)], "#0F172A", 2.2, end_m="end_data")
    label(505, 485, "AXI4-S", "#0F172A", 10.5, mono=True)

    # SPU -> OPU (AXI4-Stream)
    poly([(850, 496), (908, 496)], "#0F172A", 2.2, end_m="end_data")
    label(880, 485, "AXI4-S", "#0F172A", 10.5, mono=True)

    # ------------------------------------------------------------------
    # 6. Minimal Bottom Legend
    # ------------------------------------------------------------------
    ly = 656
    poly([(360, ly), (402, ly)], "#0F172A", 2.2, end_m="end_data")
    label(412, ly + 4, "视频数据流（4-bit / AXI4-Stream）", "#334155", 12, "start")

    poly([(660, ly), (702, ly)], "#64748B", 1.6, dash="5,4", end_m="end_ctrl")
    label(712, ly + 4, "控制 / CSR / 3A 统计", "#334155", 12, "start")

    poly([(895, ly), (937, ly)], "#2563EB", 1.6, dash="3,3", end_m="end_pwr")
    label(947, ly + 4, "时钟 / 复位 / 电源与唤醒信号", "#334155", 12, "start")

    add("</svg>")
    return "\n".join(els)


def main():
    svg_text = build_svg()
    SVG_PATH.write_text(svg_text, encoding="utf-8")
    print(f"Wrote {SVG_PATH} ({len(svg_text)} bytes)")

    import gi
    gi.require_version("Rsvg", "2.0")
    from gi.repository import Rsvg
    import cairo

    scale = 2.0
    handle = Rsvg.Handle.new_from_file(str(SVG_PATH))
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, int(W * scale), int(H * scale))
    ctx = cairo.Context(surface)
    ctx.scale(scale, scale)
    if hasattr(handle, "render_document") and hasattr(Rsvg, "Rectangle"):
        vp = Rsvg.Rectangle()
        vp.x, vp.y, vp.width, vp.height = 0, 0, W, H
        handle.render_document(ctx, vp)
    else:
        handle.render_cairo(ctx)
    surface.write_to_png(str(PNG_PATH))
    print(f"Wrote {PNG_PATH}")


if __name__ == "__main__":
    main()
