"""Reference models of spu_gamma_tone and spu_sharpen_fx, written from the specs.

The golden models of these two blocks on main are older than their specs, so the
environment carries its own. test_models.py proves them against every example and table
in spu_gamma_tone.md 5.5 / 5.6 and spu_sharpen_fx.md 5.4.
A word is 19 bits: {EOL, LEFT_RAW, SOF, RGB565}.
"""

SOF = 1 << 16
RAW = 1 << 17
EOL = 1 << 18


def unpack(p):
    return (p >> 11) & 31, (p >> 5) & 63, p & 31


def pack(r, g, b):
    return (r << 11) | (g << 5) | b


def tone(sel, v):
    """spu_gamma_tone 5.3, integer column of the segment table. v and result are 6 bits."""
    if sel == 0:
        z = v
    elif sel == 1:
        if v == 0:
            z = 0
        elif v <= 7:
            z = (v << 1) + 7 + (v >> 1)
        elif v <= 28:
            z = v + 17
        else:
            z = 32 + ((v - 1) >> 1)
    elif sel == 2:
        if v <= 7:
            z = v << 2
        elif v <= 23:
            z = 32 + (v - 8)
        else:
            z = 48 + ((v - 24) >> 1)
    else:
        if v <= 15:
            z = v >> 1
        elif v <= 47:
            d = v - 16
            z = 8 + d + (d >> 1)
        else:
            z = 56 + ((v - 48) >> 1)
    return min(63, max(0, z))


TONE = [[tone(s, v) for v in range(64)] for s in range(4)]


def gamma_pixel(p, sel):
    r, g, b = unpack(p)
    t = TONE[sel]
    return pack(t[(r << 1) | (r >> 4)] >> 1, t[g], t[(b << 1) | (b >> 4)] >> 1)


def gamma_stream(words, en, sel):
    """One frame, one configuration (latched at SOF, spec 5.2)."""
    if not en:
        return list(words)
    return [w if w & RAW else (w & 0x70000) | gamma_pixel(w & 0xFFFF, sel) for w in words]


THRESH = (0, 1, 2, 4)


def sharp_channel(l, c, r, top, k, coring):
    """spu_sharpen_fx 5.2 mode 00 for one channel."""
    h = 2 * c - l - r
    if abs(h) < THRESH[coring]:
        h = 0
    delta = (0, h >> 2, h >> 1, h)[k]      # Python >> floors, same as >>> in the spec
    return min(top, max(0, c + delta))


def sharp_pixel(left, center, right, mode, k, coring):
    """left / right are RGB565 or None when spec 5.1 gives no valid neighbour."""
    r, g, b = unpack(center)
    if mode == 2:
        y6 = (2 * r + 2 * g + 2 * b) >> 2
        return pack(y6 >> 1, y6, y6 >> 1)
    if mode == 3:
        return pack(0, g, 0)
    if left is None or right is None:
        return center
    lc, rc = unpack(left), unpack(right)
    if mode == 1:
        return pack(*[abs(rc[i] - lc[i]) for i in range(3)])
    return pack(*[sharp_channel(lc[i], (r, g, b)[i], rc[i], (31, 63, 31)[i], k, coring)
                  for i in range(3)])


def sharpen_stream(words, en, mode, k, coring):
    """One frame. Neighbours never cross EOL, SOF or a LEFT_RAW pixel (spec 5.1)."""
    if not en:
        return list(words)
    out = []
    last = len(words) - 1
    for i, w in enumerate(words):
        if w & RAW:
            out.append(w)
            continue
        left = right = None
        if i > 0 and not (w & SOF) and not (words[i - 1] & (EOL | RAW)):
            left = words[i - 1] & 0xFFFF
        if i < last and not (w & EOL) and not (words[i + 1] & (SOF | RAW)):
            right = words[i + 1] & 0xFFFF
        out.append((w & 0x70000) | sharp_pixel(left, w & 0xFFFF, right, mode, k, coring))
    return out
