#!/usr/bin/env python3
"""Write the scenario of one test and seed.  gen.py <test> <seed> <folder>

Each function below builds the data of one testpoint. Timing belongs to the UVM test of the
same name. The random generator is seeded with test name and seed, so a run is repeatable.
"""
import itertools
import random
import sys

import models as m
import spec_tables as t
from scenario import (Scenario, cfg, DEFAULT, ALL_OFF, NORMAL, OVERLAP, KILL, ERROR,
                      K_IDLE, K_HALF, K_MID, K_STALL, K_WAIT_DONE, K_CALC, K_PULSE,
                      E_VSYNC, E_OVERLAP, E_PRE, E_EXTRA, E_SOF, E_EOL, E_W0, E_H0, E_OVERFLOW,
                      E_HELD, H_VSYNC_RESET, H_DOUBLE_DONE, H_EARLY_NEXT, H_LOST, H_SAME_EDGE, H_AT_C56, H_TABLE)

WHITE, BLACK = 0xFFFF, 0x0000
ALL_ON = dict(DEFAULT)


# ---- images --------------------------------------------------------------------------------
def rnd(rng, n, bits=16):
    return [rng.getrandbits(bits) for _ in range(n)]


def natural(rng, w, h, level=1.0, bits=16, fault=0.01):
    """Smooth colour gradients, a bright disc, sensor noise and a few stuck pixels."""
    out = []
    cx, cy, rad = rng.uniform(0, w), rng.uniform(0, h), max(w, h) * rng.uniform(0.1, 0.3)
    k = [rng.uniform(0.2, 0.9) for _ in range(6)]
    for y in range(h):
        fy = y / float(h)
        for x in range(w):
            fx = x / float(w)
            disc = 0.5 if (x - cx) ** 2 + (y - cy) ** 2 < rad * rad else 0.0
            noise = rng.uniform(-0.05, 0.05)
            v = [min(1.0, max(0.0, level * (k[i] * fx + k[i + 3] * fy * 0.6 + disc + noise)))
                 for i in range(3)]
            if rng.random() < fault:
                v[rng.randrange(3)] = rng.choice((0.0, 1.0))
            if bits == 8:
                out.append(int(255 * (v[0] + 2 * v[1] + v[2]) / 4))
            else:
                out.append(m.pack(int(31 * v[0]), int(63 * v[1]), int(31 * v[2])))
    return out


def near(rng, w, h, step=6, bits=16):
    """Neighbouring pixels differ by little, so thresholds are hit exactly and narrowly."""
    out = []
    tops = (255,) if bits == 8 else (31, 63, 31)
    for _ in range(h):
        v = [rng.randint(0, x) for x in tops]
        for _ in range(w):
            base = [min(tops[i], max(0, v[i] + rng.randint(-step, step))) for i in range(len(tops))]
            out.append(base[0] if bits == 8 else m.pack(*base))
            if rng.random() < 0.2:
                v = base
    return out


def spikes(rng, w, h, th):
    """Repeat left/right neighbours and put a centre exactly below, at or above threshold."""
    out = []
    for _ in range(h):
        row = []
        while len(row) < w:
            px = [[0] * 3 for _ in range(3)]
            for c, top, tt in ((0, 31, th), (1, 63, 2 * th), (2, 31, th)):
                lo, hi = rng.randint(0, top), rng.randint(0, top)
                off = tt + rng.choice((-1, 0, 1, 2, 5))
                mid = (max(lo, hi) + off) if rng.random() < 0.5 else (min(lo, hi) - off)
                if rng.random() < 0.15:
                    mid = lo + off
                px[0][c], px[1][c], px[2][c] = lo, min(top, max(0, mid)), hi
            row += [m.pack(*p) for p in px[:rng.choice((2, 3, 3))]]
        out += row[:w]
    return out


def image(rng, s, kind=None, level=1.0):
    bits = 8 if s.y8_input else 16
    kind = kind or rng.choice(("rnd", "rnd", "near", "natural", "dark", "bright", "corner"))
    n = s.w * s.h
    if kind == "rnd":
        return rnd(rng, n, bits)
    if kind == "near":
        return near(rng, s.w, s.h, rng.choice((1, 3, 6, 12)), bits)
    if kind == "natural":
        return natural(rng, s.w, s.h, level, bits)
    if kind == "dark":
        return [p & (0x0F if bits == 8 else 0x18E3) for p in rnd(rng, n, bits)]
    if kind == "bright":
        return [p | (0xF0 if bits == 8 else 0xE71C) for p in rnd(rng, n, bits)]
    return [rng.choice((0, (1 << bits) - 1)) for _ in range(n)]


# ---- random settings -----------------------------------------------------------------------
def edge(rng, top):
    return rng.choice((0, top, rng.randint(0, top), rng.randint(0, top), rng.randint(0, top)))


def split_code(rng, w):
    return rng.choice((0, 1, 40, 254, 255, min(255, w // 2), min(255, w // 2 - 1),
                       rng.randint(0, 255), rng.randint(0, min(255, w // 2)),
                       rng.randint(0, min(255, w // 2))))


def rnd_cfg(rng, w, **force):
    b = lambda p=0.75: int(rng.random() < p)                      # noqa: E731
    lo = rng.randint(0, 255)
    c = dict(split_en=b(0.4), split_x=split_code(rng, w), en_blc=b(), en_dpc=b(),
             blc=edge(rng, 31), dth=rng.choice((0, 1, 2, 4, 6, 10, 31, rng.randint(0, 31))),
             en_wb=b(), gr=edge(rng, 15), gg=edge(rng, 15), gb=edge(rng, 15),
             en_gam=b(), gsel=rng.getrandbits(2), en_shp=b(), fx=rng.choice((0, 0, 1, 2, 3)),
             k=rng.getrandbits(2), cor=rng.getrandbits(2), auto=b(0.6), lo=lo,
             hi=min(255, lo + rng.choice((0, 1, 30, 64, 128))))
    c.update(force)
    return c


def size(rng, lo=1, hi=8):
    return 4 * rng.randint(lo, hi), 4 * rng.randint(lo, hi)


def direct_seg(sc, rng, w, h, gray=None, **kw):
    pick = lambda v: rng.getrandbits(1) if v is None else v       # noqa: E731
    return sc.seg(ov=0, gray=pick(gray), hp=pick(kw.get("hp")), vp=pick(kw.get("vp")),
                  lsb=pick(kw.get("lsb")), w=w, h=h)


def any_seg(sc, rng, w, h):
    if rng.getrandbits(1):
        return sc.seg(ov=1, gray=rng.getrandbits(1), hp=rng.getrandbits(1),
                      vp=rng.getrandbits(1), lsb=rng.getrandbits(1), w=w, h=h)
    return direct_seg(sc, rng, w, h)


# ---- hand-typed examples (TP_003) ----------------------------------------------------------
def tag(vals, w, raw=0):
    """Add SOF, EOL and LEFT_RAW by position. raw is the number of raw columns."""
    return [v | (m.SOF if i == 0 else 0) | (m.EOL if i % w == w - 1 else 0)
            | (m.RAW if i % w < raw else 0) for i, v in enumerate(vals)]


def typed(before, after, stage, w, raw=0):
    """Stages in front of `stage` see the input, the stage itself and all later ones the output."""
    order = ("unp", "blc", "wb", "gam", "shp")
    a, b = tag(before, w, raw), tag(after, w, raw)
    return {k: (a if order.index(k) < order.index(stage) else b) for k in order}


def steer(sc, delta):
    """Walk ae_delta to a value with white or black frames. Expected values by hand:
    white stays white for every code from 7 to 15, black stays black."""
    white = delta < 0
    px = [WHITE if white else BLACK] * 16
    val = 255 if white else 0
    for i in range(abs(delta)):
        st = dict(n=4, mean=val, chi=val, clo=255 - val, r=val, g=val, b=val,
                  delta=-(i + 1) if white else i + 1)
        sc.frame(px, cfg(en_wb=1, gr=15, gg=15, gb=15, auto=1), typed=typed(px, px, "wb", 4),
                 typed_stats=st)


def tc_spec_examples(sc, rng):
    # BLC / DPC
    for en_blc, en_dpc, off, th, raw, inp, out in t.BLC_ROWS:
        sc.seg(ov=1, w=4, h=4)
        sc.frame(inp * 4, cfg(en_blc=en_blc, en_dpc=en_dpc, blc=off, dth=th,
                              split_en=int(raw > 0), split_x=raw // 2),
                 typed=typed(inp * 4, out * 4, "blc", 4, raw), check_stats=0)
    # BLC A.2: the whole vector is played, the five printed samples are checked against the spec
    for raw in (0, 8):
        sc.seg(ov=1, w=16, h=4)
        first = len(sc.px)
        sc.frame(t.BLC_A2_IMAGE, cfg(en_blc=1, en_dpc=1, blc=2, dth=6, split_en=int(raw > 0),
                                     split_x=raw // 2))
        for i, a, b, c, d in t.BLC_A2:
            row = sc.px[first + i]
            if (row[1], row[2]) != ((c, d) if raw else (a, b)):
                raise AssertionError("BLC A.2 sample %d: model %05X -> %05X" % (i, row[1], row[2]))
    # WB A.1, first row: every pixel value at 4/4/4 stays as it is
    sc.seg(ov=1, w=256, h=256)
    every = list(range(65536))
    sc.frame(every, cfg(en_wb=1, gr=4, gg=4, gb=4), typed=typed(every, every, "wb", 256), check_stats=0)
    # white balance, the offset comes from the real loop
    for inp, gains, auto, delta, out in t.WB_A1:
        sc.seg(ov=1, w=4, h=4)
        steer(sc, delta)
        sc.frame([inp] * 16, cfg(en_wb=1, gr=gains[0], gg=gains[1], gb=gains[2], auto=auto),
                 typed=typed([inp] * 16, [out] * 16, "wb", 4), check_stats=0)
    inp, gains, out = t.WB_A1_OFF
    sc.seg(ov=1, w=4, h=4)
    sc.frame([inp] * 16, cfg(en_wb=0, gr=gains[0], gg=gains[1], gb=gains[2], auto=1),
             typed=typed([inp] * 16, [out] * 16, "wb", 4), check_stats=0)
    sc.seg(ov=1, w=4, h=4)
    sc.frame([inp] * 16, cfg(en_wb=1, gr=gains[0], gg=gains[1], gb=gains[2], split_en=1, split_x=2),
             typed=typed([inp] * 16, [out] * 16, "wb", 4, 4), check_stats=0)
    # 3A, five frames of A.1
    sc.seg(ov=1, w=4, h=4)
    mix = [0x001F] * 16
    mix[0], mix[2], mix[8], mix[10] = 0x0000, 0xFFFF, 0xF800, 0x07E0
    for i, (img, raw) in enumerate(((mix, 0), (mix, 2), (mix, 4), ([0] * 16, 0), ([WHITE] * 16, 0))):
        e = t.STATS_A1[i]
        st = dict(n=(4, 2, 0, 4, 4)[i], mean=e[0], chi=e[1], clo=e[2], r=e[3], g=e[4], b=e[5],
                  delta=e[6])
        sc.frame(img, cfg(auto=1, split_en=int(raw > 0), split_x=raw // 2),
                 typed=typed(img, img, "shp", 4, raw), typed_stats=st)
    # unpack A.2, three sources
    for ov, gray, lsb in ((0, 0, 0), (0, 0, 1), (1, 0, 0), (0, 1, 0), (0, 1, 1)):
        sc.seg(ov=ov, gray=gray, lsb=lsb, w=4, h=4)
        row_in, row_out = (t.UNPACK_G8_IN, t.UNPACK_G8) if gray else (t.UNPACK_565_IN, t.UNPACK_565)
        words = []
        for y in range(4):
            words += [row_out[x] & ~(m.SOF if y else 0) for x in range(4)]
        sc.frame(row_in * 4, cfg(split_en=1, split_x=1),
                 typed={k: words for k in ("unp", "blc", "wb", "gam", "shp")}, check_stats=0)
    # gamma 5.5
    for sel in range(4):
        sc.seg(ov=1, w=4, h=4)
        a = [r[0] for r in t.GAMMA_55] + [0] * 4
        b = [r[sel] for r in t.GAMMA_55] + [0] * 4
        sc.frame(a, cfg(en_gam=1, gsel=sel), typed=typed(a, b, "gam", 4), check_stats=0)
    sc.seg(ov=1, w=4, h=4)
    a = [0x2104] * 4 + [0] * 12
    b = [0x2104, 0x2104, 0x8410, 0x8410] + [0] * 12
    sc.frame(a, cfg(en_gam=1, gsel=2, split_en=1, split_x=1), typed=typed(a, b, "gam", 4, 2),
             check_stats=0)
    # gamma 5.6, all 64 green codes and all 32 red / blue codes of each curve
    for sel in range(4):
        sc.seg(ov=1, w=8, h=8)
        tab = t.GAMMA_56[sel]
        a = [v << 5 for v in range(64)]
        b = [tab[v] << 5 for v in range(64)]
        sc.frame(a, cfg(en_gam=1, gsel=sel), typed=typed(a, b, "gam", 8), check_stats=0)
        rb = [v % 32 for v in range(64)]
        a = [(v << 11) | (31 - v) for v in rb]
        f = lambda v: tab[2 * v + (1 if v >= 16 else 0)] // 2     # noqa: E731
        b = [(f(v) << 11) | f(31 - v) for v in rb]
        sc.frame(a, cfg(en_gam=1, gsel=sel), typed=typed(a, b, "gam", 8), check_stats=0)
    # sharpening 5.4
    g = lambda *v: [x << 5 for x in v]                            # noqa: E731
    rows = [
        (0, 1, 1, g(20, 20, 21, 21), g(20, 19, 21, 21)),
        (0, 1, 2, g(20, 20, 21, 21), g(20, 20, 21, 21)),
        (0, 3, 0, [BLACK, WHITE, BLACK, WHITE], [BLACK, WHITE, BLACK, WHITE]),
        (1, 0, 0, [0xF800, 0x07E0, 0x001F, 0x001F], [0xF800, 0xF81F, 0x07FF, 0x001F]),
        (2, 0, 0, [0xFFFF, 0x07E0, 0xFFFF, 0x07E0], [0xFFDF, 0x7BEF, 0xFFDF, 0x7BEF]),
        (3, 0, 0, [0xFFFF, 0xF800, 0xFFFF, 0xF800], [0x07E0, 0x0000, 0x07E0, 0x0000]),
        (0, 1, 0, g(16, 24, 16, 16), g(16, 28, 14, 16)),
    ]
    for fx, k, cor, a, b in rows:
        sc.seg(ov=1, w=4, h=4)
        sc.frame(a * 4, cfg(en_shp=1, fx=fx, k=k, cor=cor), typed=typed(a * 4, b * 4, "shp", 4),
                 check_stats=0)
    for fx, out in ((0, t.SHARP_ROW_00), (1, t.SHARP_ROW_01)):
        sc.seg(ov=1, w=8, h=4)
        sc.frame(g(*t.SHARP_ROW_IN) * 4, cfg(en_shp=1, fx=fx, k=1, cor=0, split_en=1, split_x=1),
                 typed=typed(g(*t.SHARP_ROW_IN) * 4, g(*out) * 4, "shp", 8, 2), check_stats=0)


# ---- one function per testpoint ------------------------------------------------------------
def tc_smoke(sc, rng):
    sc.seg(ov=0, w=4, h=4)
    sc.frame(rnd(rng, 16), cfg())


def tc_reset_state(sc, rng):
    for _ in range(3):
        s = any_seg(sc, rng, 8, 4)
        sc.frame(image(rng, s), rnd_cfg(rng, 8))


def tc_default_config(sc, rng):
    s = sc.seg(ov=0, w=160, h=120)
    for _ in range(2):
        sc.frame(image(rng, s, "natural"), DEFAULT)


def tc_direct_format(sc, rng):
    for gray, lsb, hp, vp in itertools.product((0, 1), repeat=4):
        s = direct_seg(sc, rng, *size(rng, 2, 4), gray=gray, lsb=lsb, hp=hp, vp=vp)
        for _ in range(2):
            sc.frame(image(rng, s, "rnd"), rnd_cfg(rng, s.w, fx=0))


def tc_direct_gaps(sc, rng):
    for gray in (0, 0, 1):
        s = direct_seg(sc, rng, *size(rng, 2, 4), gray=gray)
        for _ in range(4):
            sc.frame(image(rng, s), rnd_cfg(rng, s.w))


def tc_otu_input(sc, rng):
    for _ in range(3):
        s = sc.seg(ov=1, gray=rng.getrandbits(1), w=4 * rng.randint(2, 12), h=4 * rng.randint(1, 4))
        for _ in range(4):
            sc.frame(image(rng, s), rnd_cfg(rng, s.w, split_en=int(rng.random() < 0.7)))


def tc_unselected_input(sc, rng):
    for ov in (0, 1, 0, 1):
        w, h = size(rng, 2, 4)
        s = sc.seg(ov=1, w=w, h=h) if ov else direct_seg(sc, rng, w, h)
        for _ in range(3):
            sc.frame(image(rng, s), rnd_cfg(rng, w))


def tc_frame_size(sc, rng):
    small = [(4, 4), (4, 1020), (1020, 4), (160, 120) if rng.getrandbits(1) else (120, 160),
             (160, 160), (4 * rng.randint(41, 254), 4), (4, 4 * rng.randint(41, 254)),
             (4 * rng.randint(2, 39), 4 * rng.randint(2, 10))]
    for w, h in small:
        for ov in (0, 1):
            s = sc.seg(ov=1, w=w, h=h) if ov else direct_seg(sc, rng, w, h)
            sc.frame(image(rng, s, "rnd"), rnd_cfg(rng, w, split_en=0))


def tc_frame_size_max(sc, rng):
    """1020 x 1020 through both inputs. All white with gain 15 gives the largest sums."""
    s = sc.seg(ov=0, gray=0, w=1020, h=1020)
    sc.frame(rnd(rng, 1020 * 1020), dict(DEFAULT, blc=2, auto=1))
    s = sc.seg(ov=1, w=1020, h=1020)
    sc.frame([WHITE] * (1020 * 1020), cfg(en_wb=1, gr=15, gg=15, gb=15, auto=1))
    return s


def tc_stats_max(sc, rng):
    """Largest frame with dark and bright parts (3A A.3). A uniform frame gives the full-scale
    code without a division, so only mixed frames need the upper bits of both clip counters."""
    sc.seg(ov=1, w=1020, h=1020)
    # By hand: rows 0..764 hold 383 of the 510 sampled rows. 256 * 383 / 510 = 192.2 and
    # 256 * 127 / 510 = 63.7, both rounded down. Half and half gives 128, a full frame 255.
    for head, rows, tail, dark, light in (
            (BLACK, 1020, BLACK, 255, 0), (BLACK, 510, WHITE, 128, 128),
            (WHITE, 765, BLACK, 63, 192), (BLACK, 765, WHITE, 192, 63)):
        st = sc.frame([head] * (1020 * rows) + [tail] * (1020 * (1020 - rows)), cfg(auto=1))
        assert (st["n"], st["clo"], st["chi"]) == (260100, dark, light), st
    # Nearly full scale: the count differs from N only in the upper bits. The first `odd`
    # samples are different. 256 * 251908 / 260100 = 247.9, 256 * 8192 / 260100 = 8.1,
    # 256 * 129028 / 260100 = 126.99.
    for odd, first, rest, dark, light in ((8192, WHITE, BLACK, 247, 8), (131072, 0x8410, WHITE, 0, 126)):
        rows, more = divmod(odd, 510)
        cut = 1020 * 2 * rows + 2 * more
        st = sc.frame([first] * cut + [rest] * (1020 * 1020 - cut), cfg(auto=1))
        assert (st["n"], st["clo"], st["chi"]) == (260100, dark, light), st


def tc_reset_vsync(sc, rng):
    """VSYNC is already active when the reset ends and must still open the frame (unpack 5.2)."""
    for gray, vp, hp in itertools.product((0, 1), repeat=3):
        s = direct_seg(sc, rng, *size(rng, 2, 4), gray=gray, vp=vp, hp=hp)
        sc.frame(image(rng, s), rnd_cfg(rng, s.w), hint=H_VSYNC_RESET)
        sc.frame(image(rng, s), rnd_cfg(rng, s.w), kind=KILL, sub=K_MID, at=rng.randint(8, s.w * s.h - 2))
        sc.frame(image(rng, s), rnd_cfg(rng, s.w), hint=H_VSYNC_RESET)


def tc_calc_disturb(sc, rng):
    """More frame_done pulses and a whole early frame during the 3A calculation (3A 5.8)."""
    s = sc.seg(ov=1, w=8, h=8)
    lit = dict(en_wb=1, gr=4, gg=4, gb=4)
    for _ in range(10):
        sc.frame(image(rng, s), rnd_cfg(rng, 8, auto=1, lo=120, hi=130), hint=H_DOUBLE_DONE)
        sc.frame(image(rng, s), rnd_cfg(rng, 8, auto=rng.getrandbits(1), **lit))
        sc.frame(image(rng, s), rnd_cfg(rng, 8, auto=1, lo=120, hi=130), hint=H_EARLY_NEXT)
        sc.frame(image(rng, s), rnd_cfg(rng, 8, auto=0), hint=H_LOST, lost=1)
        # The last pixel is at an odd position and never a sample, so the result is complete.
        sc.frame(image(rng, s), rnd_cfg(rng, 8, auto=1, lo=120, hi=130), hint=H_SAME_EDGE)
        sc.frame(image(rng, s), rnd_cfg(rng, 8, auto=1))


def tc_spec_timing(sc, rng):
    """Frames for the clock-by-clock tables. tests/spu_table_test.svh holds the tables."""
    def before(n, s, c):
        sc.frame(rnd(rng, s.w * s.h), c, kind=OVERLAP, hint=-(H_TABLE + n))

    words = []
    for y in range(4):
        words += [t.UNPACK_565[x] & ~(m.SOF if y else 0) for x in range(4)]
    same = {k: words for k in ("unp", "blc", "wb", "gam", "shp")}
    c = cfg(split_en=1, split_x=1)
    sc.seg(ov=0, w=4, h=4)                                          # unpack A.1
    sc.frame(t.UNPACK_565_IN * 4, c, typed=same, check_stats=0, hint=H_TABLE + 1)
    s = sc.seg(ov=1, w=4, h=4)                                      # unpack A.3
    before(2, s, c)
    sc.frame(t.UNPACK_565_IN * 4, c, typed=same, check_stats=0, hint=H_TABLE + 2)
    a, b = t.red(13, 31, 15, 15) * 4, t.red(10, 11, 12, 12) * 4
    for n in (3, 4):                                                # BLC 5.6, both tables
        sc.seg(ov=1, w=4, h=4)
        sc.frame(a, cfg(en_blc=1, en_dpc=1, blc=3, dth=6), typed=typed(a, b, "blc", 4),
                 check_stats=0, hint=H_TABLE + n)
    s = sc.seg(ov=1, w=8, h=4)                                      # WB 5.1
    c = cfg(en_wb=1, gr=7, gg=8, gb=3)
    before(5, s, c)
    a, b = [0x5D3D, 0x0000, 0x5D3D, 0xFFFF] * 8, [0x97F5, 0x0000, 0x97F5, 0xFFF6] * 8
    sc.frame(a, c, typed=typed(a, b, "wb", 8), check_stats=0, hint=H_TABLE + 5)
    s = sc.seg(ov=1, w=4, h=4)                                      # gamma 5.5
    c = cfg(en_gam=1, gsel=2, split_en=1, split_x=1)
    before(6, s, c)
    a, b = [0x2104] * 16, [0x2104, 0x2104, 0x8410, 0x8410] * 4
    sc.frame(a, c, typed=typed(a, b, "gam", 4, 2), check_stats=0, hint=H_TABLE + 6)
    sc.seg(ov=1, w=4, h=4)                                          # sharpen 5.4
    a, b = [v << 5 for v in (16, 24, 16, 16)] * 4, [v << 5 for v in (16, 28, 14, 16)] * 4
    sc.frame(a, cfg(en_shp=1, fx=0, k=1, cor=0), typed=typed(a, b, "shp", 4), check_stats=0,
             hint=H_TABLE + 7)


def tc_split(sc, rng):
    cases = [(8, 0), (8, 1), (160, 40), (1020, 254), (1020, 255), (508, 254), (80, 40), (8, 4),
            (8, 255), (64, 40), (512, 254)]
    for w, code in cases:
        s = any_seg(sc, rng, w, 4)
        for en in (1, 1, 0):
            x = code if en else split_code(rng, w)
            sc.frame(image(rng, s), rnd_cfg(rng, w, split_en=en, split_x=x, en_blc=1, en_dpc=1,
                                            en_wb=1, en_gam=1, en_shp=1))


def tc_blc(sc, rng):
    s = sc.seg(ov=1, w=16, h=8)
    for off in range(32):
        img = []
        for _ in range(s.w * s.h):
            pick = lambda o, top: min(top, max(0, rng.choice(         # noqa: E731
                (0, o - 1, o, o + 1, top, rng.randint(0, top)))))
            img.append(m.pack(pick(off, 31), pick(2 * off, 63), pick(off, 31)))
        sc.frame(img, rnd_cfg(rng, s.w, en_blc=1, blc=off, split_en=int(rng.random() < 0.2)))


def tc_dpc_threshold(sc, rng):
    s = sc.seg(ov=1, w=32, h=8)
    for th in range(32):
        sc.frame(spikes(rng, s.w, s.h, th),
                 rnd_cfg(rng, s.w, en_dpc=1, dth=th, blc=rng.choice((0, 0, 0, 1)),
                         split_en=int(rng.random() < 0.2)))


def tc_dpc_edge(sc, rng):
    """Faults in the first, second, last columns, at line joins and side by side."""
    s = sc.seg(ov=1, w=8, h=8)
    for bad, good in ((WHITE, BLACK), (BLACK, WHITE), (WHITE, 0x4208), (BLACK, 0x8410)):
        for raw in (0, 1, 2):
            img = [good] * 64
            for y, cols in enumerate(((0,), (7,), (0, 1), (6, 7), (3, 4), (2, 4), (1, 6), (7,))):
                for x in cols:
                    img[y * 8 + x] = bad
            sc.frame(img, cfg(en_blc=1, blc=rng.choice((0, 2)), en_dpc=1, dth=rng.randint(0, 10),
                              split_en=int(raw > 0), split_x=raw))
            img = [p if rng.random() < 0.7 else rng.choice((bad, good)) for p in img]
            sc.frame(img, rnd_cfg(rng, 8, en_dpc=1, split_en=int(raw > 0), split_x=raw))


def tc_dpc_split(sc, rng):
    s = sc.seg(ov=1, w=4, h=4)
    row = t.red(7, 7, 15, 7)
    for split, out, raw in ((0, t.red(5, 5, 5, 5), 0), (1, t.red(7, 7, 13, 5), 2)):
        sc.frame(row * 4, cfg(en_blc=1, en_dpc=1, blc=2, dth=6, split_en=split, split_x=1),
                 typed=typed(row * 4, out * 4, "blc", 4, raw), check_stats=0)
    s = sc.seg(ov=1, w=16, h=8)
    for _ in range(24):
        code, th, off = rng.randint(1, 7), rng.randint(0, 8), rng.randint(0, 6)
        img = spikes(rng, s.w, s.h, th)
        for y in range(s.h):            # fault on the first processed pixel, raw left neighbour
            x = y * s.w + 2 * code
            base = rng.randint(off, 20)
            img[x - 1] = m.pack(base, 2 * base, base)
            img[x] = m.pack(*[min(31 * f, max(0, base + th + rng.randint(-1, off + 2)) * f) for f in (1, 2, 1)])
            if 2 * code < 15:
                img[x + 1] = m.pack(base, 2 * base, base)
        sc.frame(img, rnd_cfg(rng, s.w, en_blc=1, en_dpc=1, blc=off, dth=th, split_en=1, split_x=code))


def tc_wb_gain(sc, rng):
    s = sc.seg(ov=1, w=8, h=8)
    for code in range(16):
        r, g, b = list(range(32)) * 2, list(range(64)), list(range(32)) * 2
        for x in (r, g, b):
            rng.shuffle(x)
        sc.frame([m.pack(*p) for p in zip(r, g, b)],
                 cfg(en_wb=1, gr=code, gg=(code + 5) % 16, gb=15 - code))
        sc.frame(rnd(rng, 64), rnd_cfg(rng, 8, en_wb=1, auto=0, split_en=int(rng.random() < 0.2)))


def tc_wb_ae_offset(sc, rng):
    """Walk to every offset, use it once with auto AE on and once with auto AE off."""
    s = sc.seg(ov=1, w=4, h=4)
    for d in range(-8, 8):
        up = d > 0
        for _ in range(abs(d)):
            c = cfg(en_wb=1, auto=1, gr=15, gg=15, gb=15, lo=255 if up else 0, hi=255 if up else 0)
            sc.frame([BLACK if up else WHITE] * 16, c)
        assert sc.delta == d
        gains = [rng.choice((0, 1, 15, 7, 8, rng.randint(0, 15))) for _ in range(3)]
        rng.shuffle(gains)
        for auto in (1, 0):
            sc.frame(image(rng, s, "rnd"), cfg(en_wb=1, auto=auto, gr=gains[0], gg=gains[1],
                                               gb=gains[2], lo=0, hi=255))


def stats_image(rng, n, hi, lo):
    """hi samples bright, lo samples dark, the rest mid grey, in random order."""
    px = [WHITE] * hi + [BLACK] * lo + [0x8410] * (n - hi - lo)
    rng.shuffle(px)
    return px


def sampled(rng, w, h, values):
    img = rnd(rng, w * h)
    it = iter(values)
    for y in range(0, h, 2):
        for x in range(0, w, 2):
            img[y * w + x] = next(it)
    return img


def tc_stats_values(sc, rng):
    for i in range(6):
        w, h = size(rng, 1, 10) if i else (160, 120)
        s = any_seg(sc, rng, w, h)
        for _ in range(1 if i == 0 else 4):
            sc.frame(image(rng, s), rnd_cfg(rng, w, split_en=rng.getrandbits(1) if i else 0))
    sc.seg(ov=1, w=32, h=32)            # 256 samples: clip codes 254, 255 and 1 together
    for hi, lo in ((255, 1), (1, 255), (255, 0), (0, 255), (0, 0), (128, 0), (0, 128), (3, 7), (256, 0)):
        sc.frame(sampled(rng, 32, 32, stats_image(rng, 256, hi, lo)), cfg(auto=rng.getrandbits(1)))


def tc_stats_boundary(sc, rng):
    sc.seg(ov=1, w=4, h=4)
    st0 = dict(n=0, mean=0, chi=0, clo=0, r=0, g=0, b=0, delta=0)
    img = rnd(rng, 16)
    sc.frame(img, cfg(split_en=1, split_x=2), typed=typed(img, img, "shp", 4, 4), typed_stats=st0)
    for p, y in [(BLACK, 0), (WHITE, 255)] + t.LUMA_A3:
        st = sc.frame([p] * 16, cfg())
        # hand-typed check of the golden model itself: luma and inclusive limits
        assert st["mean"] == y and st["chi"] == (255 if y >= 240 else 0) \
            and st["clo"] == (255 if y <= 15 else 0), (hex(p), st)
    for raw in (1, 2):
        sc.frame(rnd(rng, 16), cfg(split_en=1, split_x=raw, auto=1))
    s = sc.seg(ov=1, w=160, h=120)
    sc.frame([WHITE] * 19200, cfg(auto=1))
    sc.frame([BLACK] * 19200, cfg(auto=1))
    return s


def tc_stats_timing(sc, rng):
    for _ in range(4):
        s = any_seg(sc, rng, *size(rng, 1, 4))
        for _ in range(8):
            sc.frame(image(rng, s), rnd_cfg(rng, s.w, auto=rng.getrandbits(1)))


def tc_ae_loop(sc, rng):
    s = sc.seg(ov=1, w=16, h=12)
    base = dict(DEFAULT, auto=1, gr=8, gg=8, gb=8)
    for i in range(44):
        if i < 10:
            level, c = 0.05, base                       # dark, runs into +7
        elif i < 30:
            level, c = 1.0, dict(base, gr=15, gg=15, gb=15, lo=20, hi=60)   # runs into -8
        elif i < 32:
            level, c = 0.5, dict(base, auto=0)          # back to 0
        else:
            level, c = 0.45, base                       # settles inside the target
        sc.frame(image(rng, s, "natural", level), c)
        if i == 9:
            assert sc.delta == 7
        if i == 29:
            assert sc.delta == -8
        if i == 31:
            assert sc.delta == 0


def tc_ae_target(sc, rng):
    s = sc.seg(ov=1, w=8, h=8)
    clip = lambda v: min(255, max(0, v))                          # noqa: E731
    targets = [lambda y: (y, clip(y + 20)), lambda y: (clip(y - 20), y), lambda y: (y, y),
               lambda y: (clip(y + 1), 255), lambda y: (0, clip(y - 1)),
               lambda y: (clip(y - 5), clip(y + 5)), lambda y: (200, 100), lambda y: (255, 0),
               lambda y: (255, 255), lambda y: (0, 0), lambda y: (96, 160)]
    for _ in range(4):
        rng.shuffle(targets)
        for f in targets:
            sc.frame(image(rng, s, rng.choice(("near", "natural", "rnd"))),
                     cfg(en_wb=1, auto=int(rng.random() < 0.85), gr=6, gg=6, gb=6), target=f)


def tc_done_no_video(sc, rng):
    s = sc.seg(ov=1, w=4, h=4)
    sc.done_only(cfg(auto=0))
    sc.done_only(cfg(auto=1))
    for auto in (1, 0, 1):
        for _ in range(3):
            sc.frame([WHITE] * 16, cfg(auto=1))
        sc.done_only(cfg(auto=auto))
        sc.done_only(cfg(auto=auto))
        sc.frame(image(rng, s), cfg(auto=1))


def tc_gamma(sc, rng):
    sc.seg(ov=1, w=256, h=256)
    for sel in range(4):
        img = list(range(65536))
        rng.shuffle(img)
        sc.frame(img, cfg(en_gam=1, gsel=sel))


def tc_gamma_stats(sc, rng):
    """The same pictures with each curve. The UVM test also compares the results directly."""
    w, h = size(rng, 2, 4)
    imgs = [natural(rng, w, h, lv) for lv in (0.2, 0.6, 1.0)]
    for sel in range(4):
        sc.seg(ov=1, w=w, h=h)
        for img in imgs:
            sc.frame(img, dict(DEFAULT, auto=1, gsel=sel))


def tc_sharpen(sc, rng):
    s = sc.seg(ov=1, w=32, h=8)
    for k, cor in itertools.product(range(4), repeat=2):
        for kind in ("near", "corner", "rnd"):
            step = rng.choice((1, 2, 3))
            img = near(rng, s.w, s.h, step) if kind == "near" else image(rng, s, kind)
            sc.frame(img, cfg(en_shp=1, fx=0, k=k, cor=cor))


def tc_fx(sc, rng):
    s = sc.seg(ov=1, w=16, h=8)
    for fx in (1, 2, 3):
        for i in range(8):
            img = [(WHITE, BLACK, 0xF800, 0x07E0, 0x001F)[i]] * 128 if i < 5 else image(rng, s, "rnd")
            sc.frame(img, cfg(en_shp=1, fx=fx, k=rng.getrandbits(2), cor=rng.getrandbits(2)))


def tc_sharpen_edge(sc, rng):
    """Processed runs of 1 pixel do not exist (split is even), 2 and 3 or more do."""
    for w in (4, 8, 12):
        s = sc.seg(ov=1, w=w, h=4)
        for fx in range(4):
            for code in range(w // 2 + 1):
                sc.frame(image(rng, s, rng.choice(("rnd", "corner"))),
                         cfg(en_shp=1, fx=fx, k=rng.randint(1, 3), cor=0, split_en=int(code > 0),
                             split_x=code))


def tc_enable(sc, rng):
    s = sc.seg(ov=1, w=8, h=4)
    combos = list(itertools.product((0, 1), repeat=6))
    rng.shuffle(combos)
    for b, d, w, g, sh, a in combos:
        sc.frame(image(rng, s), rnd_cfg(rng, 8, en_blc=b, en_dpc=d, en_wb=w, en_gam=g, en_shp=sh, auto=a))


def tc_config_frame(sc, rng):
    """OVERLAP frames get no frame_done: the next SOF reaches the stages while the previous
    frame still drains, the only way to make a SOF wait inside the pipeline."""
    for ov in (1, 1, 1, 0):
        w, h = size(rng, 2, 3)
        s = sc.seg(ov=1, w=w, h=h) if ov else direct_seg(sc, rng, w, h)
        for i in range(12):
            kind = OVERLAP if ov and i % 6 != 5 else NORMAL
            sc.frame(image(rng, s), rnd_cfg(rng, w), kind=kind)


def tc_backpressure(sc, rng):
    for _ in range(3):
        s = sc.seg(ov=1, w=4 * rng.randint(2, 8), h=8)
        for _ in range(4):
            sc.frame(image(rng, s), rnd_cfg(rng, s.w))


def tc_direct_overflow(sc, rng):
    """hint 1 / 2 / 3: the sink resumes one clock early, just in time, one clock late.
    Seven pixels fit into the pipeline, so pixel `at` = stall point + 7 is the critical one."""
    for gray in (0, 1, 0, 1):
        for hint in (1, 2, 3):
            s = direct_seg(sc, rng, 8, 4, gray=gray)
            for _ in range(3 if hint < 3 else 1):
                at = rng.randint(7, 31)
                sc.frame(image(rng, s), rnd_cfg(rng, 8), kind=ERROR if hint == 3 else NORMAL,
                         sub=E_OVERFLOW, at=at, pend=1, hint=hint)
            if hint == 3:
                sc.frame(image(rng, s), rnd_cfg(rng, 8))


def tc_opu_rate(sc, rng):
    for gray in (0, 1):
        s = direct_seg(sc, rng, 64, 24, gray=gray)
        for _ in range(3):
            sc.frame(image(rng, s), rnd_cfg(rng, 64, auto=1))


def tc_drain(sc, rng):
    for ov, w in ((1, 4), (0, 8), (1, 12), (0, 4)):
        s = sc.seg(ov=1, w=w, h=4) if ov else direct_seg(sc, rng, w, 4)
        sc.frame(image(rng, s), rnd_cfg(rng, w))


def tc_frame_gap(sc, rng):
    for ov in (0, 1, 0):
        w, h = size(rng, 1, 4)
        s = sc.seg(ov=1, w=w, h=h) if ov else direct_seg(sc, rng, w, h)
        for i in range(10):
            sc.frame(image(rng, s), rnd_cfg(rng, w, auto=int(i % 4 != 3), gr=8, gg=8, gb=8, en_wb=1,
                                            lo=100, hi=120))
    # The new offset is used at the earliest legal clock, C56 (3A 5.8). It changes after every
    # frame, and grey 8/16/8 gives 2k/4k/2k for gain code k, so a late offset always shows.
    sc.seg(ov=1, w=4, h=4)
    old = 0
    for i in range(32):
        now = sc.delta
        up = i < 7 or i >= 22
        g = 9 if min(old, now) < 0 else 7
        if i:
            assert old != now and min(15, max(1, g + old)) != min(15, max(1, g + now))
        sc.frame([0x4208] * 16, cfg(en_wb=1, auto=1, gr=g, gg=g, gb=g, lo=255 if up else 0,
                                    hi=255 if up else 0), hint=H_AT_C56 if i else 0)
        old = now
        if sc.delta == now:
            break


def tc_protocol_error(sc, rng):
    errs = [(0, E_VSYNC), (0, E_OVERLAP), (0, E_HELD), (0, E_PRE), (0, E_EXTRA), (1, E_SOF), (1, E_EOL),
            (0, E_W0), (1, E_W0), (0, E_H0), (1, E_H0)]
    cases = [(ov, e, p) for ov, e in errs for p in (0, 1)
            if not (p and e in (E_HELD, E_PRE, E_W0, E_H0))]
    cases.append((0, E_OVERFLOW, 1))
    cases.append((0, E_OVERLAP, -1))    # -1: HREF together with the very first VSYNC
    rng.shuffle(cases)
    for ov, e, pend in cases:
        very_first, pend = pend < 0, max(pend, 0)
        w, h = 4 * rng.randint(2, 4), 4 * rng.randint(1, 3)
        kw = dict(w=w, h=h)
        if e == E_W0:
            kw["w_code"] = 0
        if e == E_H0:
            kw["h_code"] = 0
        gray = rng.getrandbits(1) if not ov else 0
        s = sc.seg(ov=ov, gray=gray, hp=rng.getrandbits(1), vp=rng.getrandbits(1),
                   lsb=rng.getrandbits(1), **kw)
        n = w * h
        at = rng.randint(8, n - 1)
        if very_first or e in (E_HELD, E_PRE, E_W0, E_H0):
            at = 0
        if e == E_EXTRA:
            at = n
        sc.frame(image(rng, s), rnd_cfg(rng, w), kind=ERROR, sub=e, at=at, pend=pend,
                 hint=3 if e == E_OVERFLOW else 0)
        if e in (E_W0, E_H0):
            s = sc.seg(ov=ov, gray=gray, hp=rng.getrandbits(1), vp=rng.getrandbits(1), w=w, h=h)
        sc.frame(image(rng, s), rnd_cfg(rng, w))


def tc_reset_traffic(sc, rng):
    kinds = [K_IDLE, K_HALF, K_MID, K_STALL, K_WAIT_DONE, K_CALC, K_CALC, K_PULSE]
    for ov in (0, 1):
        w, h = size(rng, 2, 4)
        s = sc.seg(ov=1, w=w, h=h) if ov else direct_seg(sc, rng, w, h)
        rng.shuffle(kinds)
        for k in kinds:
            if ov and k == K_HALF:
                continue
            for _ in range(rng.randint(0, 2)):
                sc.frame(image(rng, s), rnd_cfg(rng, w, auto=1))
            sc.frame(image(rng, s), rnd_cfg(rng, w, auto=1), kind=KILL, sub=k,
                     at=rng.randint(8, w * h - 2))
        sc.frame(image(rng, s), rnd_cfg(rng, w, auto=1, en_wb=1))


def tc_latency(sc, rng):
    s = sc.seg(ov=1, w=32, h=16)
    for _ in range(3):
        sc.frame(image(rng, s), rnd_cfg(rng, 32))


def tc_random(sc, rng):
    for _ in range(rng.randint(3, 5)):
        w, h = size(rng, 1, rng.choice((2, 6, 12)))
        s = any_seg(sc, rng, w, h)
        for _ in range(rng.randint(2, 7)):
            c = rnd_cfg(rng, w)
            x = rng.random()
            if x < 0.1:
                k = rng.choice((K_IDLE, K_MID, K_STALL, K_WAIT_DONE, K_CALC, K_PULSE)
                               if s.ov else (K_IDLE, K_HALF, K_MID, K_STALL, K_CALC))
                sc.frame(image(rng, s), c, kind=KILL, sub=k, at=rng.randint(1, w * h - 2))
            elif x < 0.17 and s.ov:
                sc.frame(image(rng, s), c, kind=OVERLAP)
                sc.frame(image(rng, s), rnd_cfg(rng, w))
            elif x < 0.22:
                sc.done_only(c)
            else:
                sc.frame(image(rng, s), c)


TESTS = {k[3:]: v for k, v in list(globals().items()) if k.startswith("tc_")}


def build(test, seed, folder):
    rng = random.Random("%s/%d" % (test, seed))
    sc = Scenario(rng)
    TESTS[test](sc, rng)
    sc.write(folder)
    return sc


if __name__ == "__main__":
    if len(sys.argv) != 4 or sys.argv[1] not in TESTS:
        sys.exit("usage: gen.py <test> <seed> <folder>\ntests: " + " ".join(sorted(TESTS)))
    done = build(sys.argv[1], int(sys.argv[2]), sys.argv[3])
    print("%s seed %s: %d segments, %d frames, %d pixels" % (
        sys.argv[1], sys.argv[2], len(done.segs), done.nframes, len(done.px)))
