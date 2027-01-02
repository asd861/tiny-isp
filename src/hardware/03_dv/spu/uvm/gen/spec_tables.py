"""Numbers copied by hand from the SPU specs. Nothing in this file is computed by a model."""

# spu_gamma_tone.md 5.5: input (= curve 00), 01, 10, 11
GAMMA_55 = [
    (0x0000, 0x0000, 0x0000, 0x0000),
    (0x1082, 0x4228, 0x4208, 0x0841),
    (0x2104, 0x632C, 0x8410, 0x1082),
    (0x4208, 0x8430, 0xA514, 0x2104),
    (0x8410, 0xC5F8, 0xD69A, 0x8410),
    (0xCB26, 0xE54E, 0xF612, 0xE2A3),
    (0x07C0, 0x07C0, 0x07E0, 0x07E0),
    (0x06A0, 0x0740, 0x07C0, 0x0740),
    (0x06C0, 0x0740, 0x07E0, 0x0760),
    (0x7800, 0xB800, 0xC800, 0x7000),
    (0x8000, 0xC000, 0xD000, 0x8000),
    (0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF),
]

# spu_gamma_tone.md 5.6: 64 six-bit outputs per curve
GAMMA_56 = [
    [int(x) for x in """
     0 1 2 3 4 5 6 7  8 9 10 11 12 13 14 15  16 17 18 19 20 21 22 23  24 25 26 27 28 29 30 31
     32 33 34 35 36 37 38 39  40 41 42 43 44 45 46 47  48 49 50 51 52 53 54 55
     56 57 58 59 60 61 62 63""".split()],
    [int(x) for x in """
     0 9 12 14 17 19 22 24  25 26 27 28 29 30 31 32  33 34 35 36 37 38 39 40
     41 42 43 44 45 46 46 47  47 48 48 49 49 50 50 51  51 52 52 53 53 54 54 55
     55 56 56 57 57 58 58 59  59 60 60 61 61 62 62 63""".split()],
    [int(x) for x in """
     0 4 8 12 16 20 24 28  32 33 34 35 36 37 38 39  40 41 42 43 44 45 46 47
     48 48 49 49 50 50 51 51  52 52 53 53 54 54 55 55  56 56 57 57 58 58 59 59
     60 60 61 61 62 62 63 63  63 63 63 63 63 63 63 63""".split()],
    [int(x) for x in """
     0 0 1 1 2 2 3 3  4 4 5 5 6 6 7 7  8 9 11 12 14 15 17 18  20 21 23 24 26 27 29 30
     32 33 35 36 38 39 41 42  44 45 47 48 50 51 53 54  56 56 57 57 58 58 59 59
     60 60 61 61 62 62 63 63""".split()],
]

# spu_sharpen_fx.md 5.4, single channel: top, (l, c, r), k code, coring code, output
SHARP_SINGLE = [
    (63, (16, 24, 16), 1, 0, 28),
    (63, (20, 20, 21), 1, 1, 19),
    (63, (20, 20, 21), 1, 2, 20),
    (63, (0, 63, 0), 3, 0, 63),
    (63, (63, 0, 63), 3, 0, 0),
    (31, (0, 31, 0), 3, 0, 31),
    (31, (31, 0, 31), 3, 0, 0),
]
# spu_sharpen_fx.md 5.4, split row, green values, first two pixels LEFT_RAW
SHARP_ROW_IN = [0, 0, 16, 24, 16, 16, 16, 16]
SHARP_ROW_00 = [0, 0, 16, 28, 14, 16, 16, 16]      # k = 1/4, T = 0
SHARP_ROW_01 = [0, 0, 16, 0, 8, 0, 0, 16]

# spu_wb_gain.md A.1: input, (r, g, b) codes, auto_ae, ae_delta needed, expected
WB_A1 = [
    (0x0000, (0, 0, 0), 1, -8, 0x0000),
    (0xFFFF, (0, 0, 0), 0, 7, 0x0000),
    (0x7BEF, (8, 8, 8), 0, 0, 0xF7DE),
    (0x8410, (8, 8, 8), 0, 0, 0xFFFF),
    (0x2084, (0, 0, 0), 1, -8, 0x0821),
    (0x2084, (8, 9, 10), 1, -8, 0x0822),
    (0x2084, (7, 8, 9), 1, 7, 0x71EF),
    (0x2084, (15, 15, 15), 1, 7, 0x79EF),
    (0x5D3D, (7, 8, 3), 0, 0, 0x97F5),
    (0xFFFF, (15, 15, 15), 0, 0, 0xFFFF),
    (0x2104, (0, 7, 12), 0, 7, 0x01CC),
    (0x2104, (0, 7, 12), 1, -8, 0x0844),
    (0x2104, (0, 7, 12), 1, 7, 0x3B8F),
    (0x292B, (3, 4, 6), 0, 0, 0x1930),          # A.2, first pixel of the video vector
]
# last two rows of the same table: WB off with auto AE on, and LEFT_RAW
WB_A1_OFF = (0x5D3D, (7, 8, 3), 0x5D3D)

# spu_blc_dpc.md A.1, 5.3, 5.6: (en_blc, en_dpc, offset, threshold, split pixels, row in, row out)
# Rows are padded to a frame width by hand. The padding never meets a repair condition.


def red(*v):
    return [x << 11 for x in v]


BLC_ROWS = [
    (0, 0, 31, 0, 0, [0xFFFF, 0x0000, 0xABCD, 0x1234], [0xFFFF, 0x0000, 0xABCD, 0x1234]),  # both off
    (1, 0, 31, 6, 0, [0x0000, 0xFFFF, 0x0000, 0xFFFF], [0x0000, 0x0020, 0x0000, 0x0020]),
    (0, 1, 0, 31, 0, [0x0000, 0xFFFF, 0x0000, 0x0000], [0x0000, 0xF81F, 0x0000, 0x0000]),
    (0, 1, 0, 31, 0, [0xFFFF, 0x0000, 0xFFFF, 0xFFFF], [0xFFFF, 0x07E0, 0xFFFF, 0xFFFF]),
    (0, 1, 0, 0, 0, [0xFFFF, 0x0000, 0xFFFF, 0xFFFF], [0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF]),
    (0, 1, 0, 6, 0, red(0, 31, 0, 31), red(0, 0, 31, 31)),
    (1, 1, 3, 6, 0, red(13, 31, 15, 15), red(10, 11, 12, 12)),
    (0, 1, 0, 6, 0, red(10, 18, 12, 12), red(10, 18, 12, 12)),          # 5.3: equal, kept
    (0, 1, 0, 6, 0, red(10, 19, 12, 12), red(10, 11, 12, 12)),          # 5.3: one more, repaired
    (1, 1, 2, 6, 0, red(7, 7, 15, 7), red(5, 5, 5, 5)),                 # 5.3 full frame
    (1, 1, 2, 6, 2, red(7, 7, 15, 7), red(7, 7, 13, 5)),                # 5.3 split after 2
    (1, 1, 3, 6, 0,                                                     # A.1 text, (x=12,y=0)
     [(7 << 11) | (14 << 5) | 13, 0xFFFF, (6 << 11) | (12 << 5) | 12, (6 << 11) | (12 << 5) | 12],
     [(4 << 11) | (8 << 5) | 10, 0x18E9, (3 << 11) | (6 << 5) | 9, (3 << 11) | (6 << 5) | 9]),
]

# spu_3a_stats.md A.1: registers 0x11..0x17 of five frames, target 96..160, auto AE on
STATS_A1 = [
    (0x6F, 0x40, 0x40, 0x7F, 0x7F, 0x3F, 0),
    (0xBF, 0x80, 0x00, 0x7F, 0xFF, 0x7F, -1),
    (0x00, 0x00, 0x00, 0x00, 0x00, 0x00, -1),
    (0x00, 0x00, 0xFF, 0x00, 0x00, 0x00, 0),
    (0xFF, 0xFF, 0x00, 0xFF, 0xFF, 0xFF, -1),
]
# spu_3a_stats.md A.3: solid colours and their luma
LUMA_A3 = [(0x1062, 14), (0x1082, 16), (0xEF7D, 239), (0xDF9F, 240)]

# spu_in_unpack.md A.2: first row of the 4 x 4 vector with split_x = 1
UNPACK_565_IN = [0xABCD, 0x0000, 0xFFFF, 0x1234]
UNPACK_565 = [0x3ABCD, 0x20000, 0x0FFFF, 0x41234]
# The spec gives only the output of the fourth grey pixel. 0x1082 is {2, 4, 2}, so any
# luma 0x10..0x13 produces it (Y[7:3] = 2, Y[7:2] = 4).
UNPACK_G8_IN = [0xAB, 0x00, 0xFF, 0x10]
UNPACK_G8 = [0x3AD55, 0x20000, 0x0FFFF, 0x41082]

# spu_blc_dpc.md A.2: index, full-frame input -> output, split input -> output (19-bit words)
BLC_A2 = [
    (0, 0x1528A, 0x14208, 0x3528A, 0x3528A),
    (20, 0x0FFDF, 0x04208, 0x2FFDF, 0x2FFDF),
    (27, 0x00000, 0x04208, 0x00000, 0x04208),
    (49, 0x00841, 0x00000, 0x20841, 0x20841),
    (63, 0x4FFDF, 0x4EF5D, 0x4FFDF, 0x4EF5D),
]
# The 16 x 4 picture of that vector: one 5-bit level per pixel, G = 2 * level
BLC_A2_IMAGE = [(v << 11) | (2 * v << 5) | v for v in
                [10] * 16
                + [10] * 4 + [31] + [10] * 6 + [0] + [10] * 4
                + [4] * 8 + [28] * 8
                + [31] + [1] * 14 + [31]]
