"""Deterministic synthetic animated scenes showcasing tiny-isp tone curves."""

import math
import random

from PIL import Image, ImageDraw

_SCENE_NAMES = ["night_street", "color_ramp", "sunset_ball"]


def list_scenes():
    """Return the list of available built-in synthetic scene names."""
    return list(_SCENE_NAMES)


def _clamp8(v):
    if v < 0:
        return 0
    if v > 255:
        return 255
    return int(v)


def _lerp_color(c0, c1, t):
    return (
        int(c0[0] + (c1[0] - c0[0]) * t),
        int(c0[1] + (c1[1] - c0[1]) * t),
        int(c0[2] + (c1[2] - c0[2]) * t),
    )


def _add_noise(img, rng, amplitude):
    if amplitude <= 0:
        return img
    out = Image.new("RGB", img.size)
    randint = rng.randint
    neg = -amplitude
    data = []
    for r, g, b in img.getdata():
        n = randint(neg, amplitude)
        nr = r + n
        ng = g + n
        nb = b + n
        if nr < 0:
            nr = 0
        elif nr > 255:
            nr = 255
        if ng < 0:
            ng = 0
        elif ng > 255:
            ng = 255
        if nb < 0:
            nb = 0
        elif nb > 255:
            nb = 255
        data.append((nr, ng, nb))
    out.putdata(data)
    return out


def _make_night_street(width, height, num_frames, seed):
    """Very dark low-light street (mostly <25% brightness) for Night Vision."""
    rng = random.Random(seed)
    horizon_y = int(height * 0.58)
    road_bottom_y = height - 1

    # Pre-generate stars in upper sky (subtle so shadows stay dark)
    stars = [
        (rng.randint(0, width - 1), rng.randint(0, max(1, horizon_y - 18)), rng.randint(24, 56))
        for _ in range(max(12, (width * height) // 700))
    ]

    # Pre-generate building silhouettes on left and right + background skyline
    buildings = []
    x = 0
    while x < width:
        bw = rng.randint(max(10, width // 12), max(16, width // 6))
        bh = rng.randint(int(height * 0.16), int(height * 0.44))
        tone = rng.randint(10, 26)
        b_col = (tone, tone + 2, tone + 6)
        # Subtle architectural detail windows (some faintly lit, a few warmly lit)
        wins = []
        wx0 = x + 3
        while wx0 + 4 < x + bw - 2:
            wy0 = horizon_y - bh + 5
            while wy0 + 5 < horizon_y - 4:
                roll = rng.random()
                if roll < 0.22:
                    w_col = (rng.randint(52, 92), rng.randint(44, 72), rng.randint(22, 42))
                elif roll < 0.62:
                    # Very faint dim window visible mainly after Night Vision boost
                    w_col = (rng.randint(18, 32), rng.randint(20, 34), rng.randint(24, 40))
                else:
                    w_col = None
                if w_col is not None:
                    wins.append((wx0, wy0, wx0 + 3, wy0 + 4, w_col))
                wy0 += 8
            wx0 += 7
        buildings.append((x, horizon_y - bh, x + bw, horizon_y, b_col, wins))
        x += bw - rng.randint(0, 2)

    # Pre-generate subtle street background base image
    base = Image.new("RGB", (width, height))
    draw = ImageDraw.Draw(base)

    # Very dark indigo sky gradient (all < 18% brightness)
    for y in range(horizon_y):
        t = float(y) / float(max(1, horizon_y - 1))
        col = _lerp_color((4, 6, 14), (14, 18, 32), t)
        draw.line([(0, y), (width - 1, y)], fill=col)

    # Faint stars
    for sx, sy, sb in stars:
        draw.point((sx, sy), fill=(sb, sb, min(70, sb + 10)))

    # Faint crescent moon
    mx, my, mr = int(width * 0.78), int(height * 0.16), max(4, int(min(width, height) * 0.06))
    draw.ellipse([mx - mr, my - mr, mx + mr, my + mr], fill=(42, 44, 54))
    draw.ellipse([mx - mr + 3, my - mr - 1, mx + mr + 3, my + mr - 1], fill=(7, 9, 18))

    # Buildings with faint shadow details (brick ledges, doors, windows)
    for x0, y0, x1, y1, b_col, wins in buildings:
        draw.rectangle([x0, y0, x1, y1], fill=b_col)
        # Roof trim highlight in deep shadow
        trim = (b_col[0] + 8, b_col[1] + 9, b_col[2] + 10)
        draw.line([(x0, y0), (x1, y0)], fill=trim)
        draw.line([(x0, y0), (x0, y1)], fill=(b_col[0] + 5, b_col[1] + 5, b_col[2] + 6))
        for wx0, wy0, wx1, wy1, w_col in wins:
            draw.rectangle([wx0, wy0, wx1, wy1], fill=w_col)
        # Dim doorway/storefront at street level
        dx = x0 + (x1 - x0) // 2 - 3
        if dx + 6 < x1:
            draw.rectangle([dx, y1 - 8, dx + 6, y1], fill=(b_col[0] + 10, b_col[1] + 8, b_col[2] + 6))

    # Dark sidewalk and asphalt road (deep shadow details)
    sidewalk_y = horizon_y + int(height * 0.06)
    for y in range(horizon_y, sidewalk_y):
        t = float(y - horizon_y) / float(max(1, sidewalk_y - horizon_y))
        draw.line([(0, y), (width - 1, y)], fill=_lerp_color((18, 20, 24), (24, 24, 28), t))
    draw.line([(0, sidewalk_y), (width - 1, sidewalk_y)], fill=(30, 30, 34))

    for y in range(sidewalk_y + 1, height):
        t = float(y - sidewalk_y) / float(max(1, road_bottom_y - sidewalk_y))
        draw.line([(0, y), (width - 1, y)], fill=_lerp_color((12, 13, 17), (20, 20, 24), t))

    # Subtle streetlamp posts and soft faint light pools
    lamp_xs = [int(width * 0.18), int(width * 0.52), int(width * 0.86)]
    for lx in lamp_xs:
        top_y = max(4, horizon_y - int(height * 0.24))
        # Very soft glow pool on pavement
        for r_step in range(3, 0, -1):
            rx = int(width * 0.055 * r_step)
            ry = max(3, int(height * 0.025 * r_step))
            g_col = (18 + (3 - r_step) * 8, 17 + (3 - r_step) * 7, 13 + (3 - r_step) * 4)
            draw.ellipse([lx - rx, sidewalk_y + 4 - ry, lx + rx, sidewalk_y + 4 + ry], fill=g_col)
        # Pole and arm
        draw.line([(lx, sidewalk_y), (lx, top_y)], fill=(28, 30, 36))
        draw.line([(lx, top_y), (lx + 5, top_y)], fill=(32, 34, 40))
        # Lamp bulb (warm but restrained so average stays dark)
        draw.ellipse([lx + 3, top_y - 1, lx + 7, top_y + 3], fill=(120, 102, 62))

    # Faint trash can / bollard silhouettes in shadows
    for ox in [int(width * 0.34), int(width * 0.69)]:
        draw.rectangle([ox, sidewalk_y - 6, ox + 5, sidewalk_y + 1], fill=(22, 26, 24))
        draw.line([(ox, sidewalk_y - 6), (ox + 5, sidewalk_y - 6)], fill=(34, 38, 36))

    # Faint crosswalk stripes near right side (classic shadow test detail)
    cw_y = int(height * 0.78)
    for cx in range(0, width, max(8, width // 10)):
        draw.line([(cx, cw_y), (cx + 4, cw_y + 5)], fill=(26, 26, 30), width=2)

    # Generate animated frames with moving car, headlights, lane dashes, and shadow pedestrian
    frames = []
    car_w = max(22, int(width * 0.22))
    car_h = max(11, int(height * 0.12))
    road_y = int(height * 0.77)

    for f in range(num_frames):
        frame = base.copy()
        d = ImageDraw.Draw(frame)

        # Dashed center lane markings (subtle shadow contrast)
        lane_y = int(height * 0.84)
        dash_w = max(8, width // 14)
        period = dash_w * 2
        offset = int((f * 2) % period)
        for dx in range(-period + offset, width, period):
            d.line([(dx, lane_y), (dx + dash_w, lane_y)], fill=(34, 34, 30), width=1)

        # Distant pedestrian walking along sidewalk (very subtle shadow figure)
        ped_t = float(f) / float(max(1, num_frames - 1))
        ped_x = int(width * 0.12 + ped_t * width * 0.28)
        ped_y = sidewalk_y - 2
        bob = 1 if (f % 4) < 2 else 0
        d.ellipse([ped_x - 2, ped_y - 12 - bob, ped_x + 2, ped_y - 8 - bob], fill=(32, 28, 26))
        d.rectangle([ped_x - 2, ped_y - 8 - bob, ped_x + 2, ped_y - 2], fill=(24, 30, 38))
        stride = 2 if (f % 4) < 2 else -2
        d.line([(ped_x - 1, ped_y - 2), (ped_x - 1 + stride, ped_y + 2)], fill=(20, 22, 28))
        d.line([(ped_x + 1, ped_y - 2), (ped_x + 1 - stride, ped_y + 2)], fill=(20, 22, 28))

        # Moving car crossing from left to right
        progress = float(f) / float(max(1, num_frames))
        car_x = int(-car_w + progress * (width + car_w * 1.4))
        car_y = road_y - car_h

        # Soft headlight cone illuminating road ahead
        hx = car_x + car_w
        hy = car_y + car_h - 4
        beam_len = int(width * 0.34)
        d.polygon(
            [(hx, hy - 2), (hx + beam_len, hy - 14), (hx + beam_len, hy + 12), (hx, hy + 3)],
            fill=(38, 36, 24),
        )
        d.polygon(
            [(hx, hy - 1), (hx + beam_len // 2, hy - 6), (hx + beam_len // 2, hy + 6), (hx, hy + 2)],
            fill=(62, 56, 34),
        )

        # Car body shadow
        d.ellipse([car_x - 2, road_y - 2, car_x + car_w + 2, road_y + 3], fill=(6, 6, 8))
        # Lower body (dark blue-slate so Night Vision reveals shape)
        d.rectangle([car_x, car_y + car_h // 2, car_x + car_w, road_y], fill=(28, 34, 48))
        # Cabin roof
        d.polygon(
            [
                (car_x + int(car_w * 0.16), car_y + car_h // 2),
                (car_x + int(car_w * 0.30), car_y),
                (car_x + int(car_w * 0.68), car_y),
                (car_x + int(car_w * 0.84), car_y + car_h // 2),
            ],
            fill=(24, 30, 44),
        )
        # Windshield / windows (subtle cyan-gray)
        d.polygon(
            [
                (car_x + int(car_w * 0.22), car_y + car_h // 2),
                (car_x + int(car_w * 0.32), car_y + 2),
                (car_x + int(car_w * 0.65), car_y + 2),
                (car_x + int(car_w * 0.77), car_y + car_h // 2),
            ],
            fill=(36, 46, 60),
        )
        # Wheels
        wr = max(3, car_h // 4)
        for wx in (car_x + int(car_w * 0.22), car_x + int(car_w * 0.78)):
            d.ellipse([wx - wr, road_y - wr, wx + wr, road_y + wr], fill=(10, 10, 12))
            d.ellipse([wx - wr // 2, road_y - wr // 2, wx + wr // 2, road_y + wr // 2], fill=(38, 40, 44))
        # Bright headlights & red taillights
        d.ellipse([car_x + car_w - 3, car_y + car_h // 2 + 1, car_x + car_w + 2, car_y + car_h // 2 + 6], fill=(235, 225, 165))
        d.rectangle([car_x - 1, car_y + car_h // 2 + 2, car_x + 2, car_y + car_h // 2 + 6], fill=(175, 28, 24))

        frame = _add_noise(frame, rng, 2)
        frames.append(frame)

    return frames


def _make_color_ramp(width, height, num_frames, seed):
    """Color bars + gray staircase + smooth R/G/B/gray/dark ramps, gently scrolling."""
    # Ensure deterministic seed usage even if unused directly
    _ = random.Random(seed)
    bars = [
        (235, 235, 235),  # white
        (235, 235, 16),   # yellow
        (16, 235, 235),   # cyan
        (16, 235, 16),    # green
        (235, 16, 235),   # magenta
        (235, 16, 16),    # red
        (16, 16, 235),    # blue
        (16, 16, 16),     # black
    ]
    n_bars = len(bars)
    n_steps = 16

    # Band vertical boundaries
    y_bars_end = int(height * 0.28)
    y_stair_end = int(height * 0.44)
    y_r_end = int(height * 0.56)
    y_g_end = int(height * 0.68)
    y_b_end = int(height * 0.80)
    y_gray_end = int(height * 0.90)

    # Build one seamless tileable base frame
    base_rows = []
    for y in range(height):
        row = []
        if y < y_bars_end:
            for x in range(width):
                row.append(bars[(x * n_bars) // width])
        elif y < y_stair_end:
            for x in range(width):
                step = (x * n_steps) // width
                v = (step * 255) // (n_steps - 1)
                row.append((v, v, v))
        elif y < y_r_end:
            for x in range(width):
                v = (x * 255) // max(1, width - 1)
                row.append((v, 0, 0))
        elif y < y_g_end:
            for x in range(width):
                v = (x * 255) // max(1, width - 1)
                row.append((0, v, 0))
        elif y < y_b_end:
            for x in range(width):
                v = (x * 255) // max(1, width - 1)
                row.append((0, 0, v))
        elif y < y_gray_end:
            for x in range(width):
                v = (x * 255) // max(1, width - 1)
                row.append((v, v, v))
        else:
            # Dark shadow ramp 0..63 stretched across width to highlight curve knees
            for x in range(width):
                v = (x * 63) // max(1, width - 1)
                row.append((v, v, v))
        base_rows.append(row)

    # Clean 1px separator lines between bands
    separators = (y_bars_end, y_stair_end, y_r_end, y_g_end, y_b_end, y_gray_end)
    for sy in separators:
        if 0 <= sy < height:
            base_rows[sy] = [(40, 40, 40)] * width

    frames = []
    for f in range(num_frames):
        # Gentle horizontal scroll across frames (1-2 px per frame depending on width)
        shift = (f * max(1, width // max(1, num_frames * 2))) % width
        data = []
        for y in range(height):
            row = base_rows[y]
            if y in separators:
                data.extend(row)
            else:
                data.extend(row[shift:])
                data.extend(row[:shift])
        img = Image.new("RGB", (width, height))
        img.putdata(data)
        frames.append(img)

    return frames


def _make_sunset_ball(width, height, num_frames, seed):
    """Colorful mid-tone sunset with bouncing ball and mild seeded sensor noise."""
    rng = random.Random(seed)
    horizon_y = int(height * 0.66)
    sun_x = int(width * 0.50)
    sun_y = int(horizon_y - height * 0.08)
    sun_r = max(10, int(min(width, height) * 0.16))

    # Multi-stop sunset sky
    stops = [
        (0.00, (38, 34, 88)),    # deep indigo-violet
        (0.32, (112, 54, 110)),  # muted magenta-plum
        (0.62, (196, 86, 78)),   # warm coral
        (0.86, (236, 148, 72)),  # amber-orange
        (1.00, (244, 198, 108)), # golden horizon
    ]

    def sky_color(t):
        for i in range(len(stops) - 1):
            t0, c0 = stops[i]
            t1, c1 = stops[i + 1]
            if t <= t1:
                local = (t - t0) / max(1e-6, t1 - t0)
                return _lerp_color(c0, c1, local)
        return stops[-1][1]

    base = Image.new("RGB", (width, height))
    draw = ImageDraw.Draw(base)

    for y in range(horizon_y):
        t = float(y) / float(max(1, horizon_y - 1))
        draw.line([(0, y), (width - 1, y)], fill=sky_color(t))

    # Glowing sun halos
    draw.ellipse(
        [sun_x - sun_r * 2, sun_y - sun_r * 2, sun_x + sun_r * 2, sun_y + sun_r * 2],
        fill=(228, 134, 74),
    )
    draw.ellipse(
        [sun_x - int(sun_r * 1.35), sun_y - int(sun_r * 1.35), sun_x + int(sun_r * 1.35), sun_y + int(sun_r * 1.35)],
        fill=(242, 178, 86),
    )
    draw.ellipse([sun_x - sun_r, sun_y - sun_r, sun_x + sun_r, sun_y + sun_r], fill=(252, 224, 148))

    # Layered mid-tone mountain ridges
    far_ridge = []
    for x in range(0, width + 1, max(1, width // 16)):
        h = int(height * 0.08 * math.sin(x * 0.055 + 0.4) + height * 0.05 * math.cos(x * 0.11))
        far_ridge.append((x, horizon_y - max(2, int(height * 0.06) + h)))
    far_ridge.append((width, horizon_y))
    far_ridge.append((0, horizon_y))
    draw.polygon(far_ridge, fill=(84, 52, 76))

    near_ridge = []
    for x in range(0, width + 1, max(1, width // 16)):
        h = int(height * 0.06 * math.sin(x * 0.08 + 2.2) + height * 0.03 * math.cos(x * 0.16))
        near_ridge.append((x, horizon_y - max(1, int(height * 0.03) + h)))
    near_ridge.append((width, horizon_y))
    near_ridge.append((0, horizon_y))
    draw.polygon(near_ridge, fill=(46, 36, 56))

    # Calm sunset lake water gradient
    for y in range(horizon_y, height):
        t = float(y - horizon_y) / float(max(1, height - 1 - horizon_y))
        col = _lerp_color((148, 86, 86), (36, 40, 74), t)
        draw.line([(0, y), (width - 1, y)], fill=col)

    # Pre-generate drifting cloud specs
    clouds = [
        (int(width * 0.18), int(height * 0.22), max(14, width // 6), max(4, height // 18)),
        (int(width * 0.68), int(height * 0.17), max(18, width // 5), max(5, height // 16)),
        (int(width * 0.42), int(height * 0.34), max(12, width // 7), max(3, height // 20)),
    ]

    ball_r = max(7, int(min(width, height) * 0.105))
    ground_y = int(height * 0.88)
    frames = []

    for f in range(num_frames):
        frame = base.copy()
        d = ImageDraw.Draw(frame)

        # Drifting sunlit clouds
        for cx0, cy0, cw, ch in clouds:
            cx = (cx0 + f) % (width + cw * 2) - cw
            d.ellipse([cx - cw, cy0 - ch, cx + cw, cy0 + ch], fill=(168, 92, 102))
            d.ellipse([cx - int(cw * 0.85), cy0, cx + int(cw * 0.85), cy0 + ch], fill=(232, 152, 92))

        # Shimmering sun reflection ripples on the water
        for ry in range(horizon_y + 2, height - 2, 3):
            t = float(ry - horizon_y) / float(max(1, height - horizon_y))
            span = int(sun_r * (0.6 + 0.9 * t) + 4 * math.sin(f * 0.7 + ry * 0.6))
            sway = int(3 * math.sin(f * 0.55 + ry * 0.4))
            ref_col = _lerp_color((248, 200, 122), (186, 114, 92), t)
            d.line([(sun_x - span + sway, ry), (sun_x + span + sway, ry)], fill=ref_col, width=1)

        # Bouncing ball physics (2 smooth parabolic bounces over sequence)
        phase = (float(f) / float(max(1, num_frames))) * 2.0
        bx = int(width * 0.16 + (float(f) / float(max(1, num_frames - 1))) * width * 0.68)
        u = phase - math.floor(phase)  # 0..1 within one bounce
        bounce_arc = 4.0 * u * (1.0 - u)
        bounce_h = int(height * 0.46)
        by = int(ground_y - ball_r - bounce_arc * bounce_h)

        # Slight squash right near the ground
        squash = 1.0
        if bounce_arc < 0.10:
            squash = 1.18 - bounce_arc * 1.8
        rx = int(round(ball_r * squash))
        ry = max(4, int(round(ball_r / squash)))

        # Ground contact shadow (shrinks & softens as ball rises)
        sh_w = max(4, int(ball_r * (1.15 - 0.55 * bounce_arc)))
        sh_h = max(2, int(ball_r * 0.25))
        d.ellipse([bx - sh_w, ground_y - sh_h, bx + sh_w, ground_y + sh_h], fill=(24, 24, 46))

        # 3D-shaded ball (teal-cyan contrasting with warm sunset tones)
        d.ellipse([bx - rx, by - ry, bx + rx, by + ry], fill=(28, 112, 128))
        d.ellipse(
            [bx - int(rx * 0.85), by - int(ry * 0.90), bx + int(rx * 0.68), by + int(ry * 0.65)],
            fill=(56, 168, 176),
        )
        d.ellipse(
            [bx - int(rx * 0.58), by - int(ry * 0.68), bx + int(rx * 0.15), by + int(ry * 0.05)],
            fill=(152, 224, 226),
        )
        # Warm rim bounce from sunset
        d.arc([bx - rx, by - ry, bx + rx, by + ry], start=10, end=100, fill=(242, 164, 96))
        # Crisp specular highlight
        hr = max(2, ball_r // 4)
        d.ellipse(
            [bx - rx // 2 - hr // 2, by - ry // 2 - hr // 2, bx - rx // 2 + hr, by - ry // 2 + hr],
            fill=(248, 250, 252),
        )

        # Mild seeded sensor noise
        frame = _add_noise(frame, rng, 5)
        frames.append(frame)

    return frames


def make_scene(name, width=160, height=120, frames=24, seed=42):
    """Generate a deterministic list of PIL RGB Images for a named scene."""
    if width <= 0 or height <= 0:
        raise ValueError("invalid scene dimensions: {}x{}".format(width, height))
    if frames <= 0:
        raise ValueError("frames must be positive, got {}".format(frames))

    if name == "night_street":
        return _make_night_street(width, height, frames, seed)
    if name == "color_ramp":
        return _make_color_ramp(width, height, frames, seed)
    if name == "sunset_ball":
        return _make_sunset_ball(width, height, frames, seed)
    raise ValueError(
        "unknown scene {!r}; available scenes: {}".format(name, ", ".join(_SCENE_NAMES))
    )
