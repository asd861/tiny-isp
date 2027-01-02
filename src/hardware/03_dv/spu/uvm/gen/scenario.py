"""Scenario builder: runs the reference models frame by frame and writes the files UVM plays.

Output files in the run folder
  scen.txt  text, one line per segment (S) and per frame (F), see Scenario.write
  px.bin    six big-endian 32-bit words per pixel: input, then the expected 19-bit word
            after unpack, BLC/DPC, white balance, gamma and sharpening
The pixel values and statistics never depend on timing, so no timing is stored here.
"""
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SOFTWARE = os.path.normpath(os.path.join(HERE, "../../../../../software"))
sys.path.insert(0, SOFTWARE)

from general.axis import Beat                                          # noqa: E402
from submodules.spu_in_unpack import in_unpack                         # noqa: E402
from submodules.spu_blc_dpc import blc_dpc                             # noqa: E402
from submodules.spu_wb_gain import wb_gain                             # noqa: E402
from submodules.spu_3a_stats import stats_3a                           # noqa: E402
import models                                                          # noqa: E402

# Frame kinds, must match spu_types.svh
NORMAL, OVERLAP, DONE_ONLY, KILL, ERROR = range(5)
K_IDLE, K_HALF, K_MID, K_STALL, K_WAIT_DONE, K_CALC, K_PULSE = range(7)
(E_VSYNC, E_OVERLAP, E_PRE, E_EXTRA, E_SOF, E_EOL, E_W0, E_H0, E_OVERFLOW, E_HELD) = range(10)

# Values of `hint` that the UVM side acts on. 1..3 belong to direct_overflow.
H_VSYNC_RESET = 4       # VSYNC is active while the reset before this frame is released
H_DOUBLE_DONE = 5       # more frame_done pulses during the 3A calculation
H_EARLY_NEXT = 6        # the next frame enters while 3A calculates
H_LOST = 7              # that next frame: 3A misses its SOF
H_SAME_EDGE = 8         # frame_done together with the last pixel at the 3A input
H_AT_C56 = 9            # the first pixel enters white balance at C56 of the frame before
H_TABLE = 10            # H_TABLE + n: clock-by-clock table n, negative: the frame before it

# Register reset values, docs/register_map.md section 2
DEFAULT = dict(split_en=0, split_x=40, en_blc=1, en_dpc=1, blc=0, dth=6, en_wb=1,
               gr=4, gg=4, gb=4, en_gam=1, gsel=1, en_shp=1, fx=0, k=1, cor=0,
               auto=0, lo=96, hi=160)
ALL_OFF = dict(DEFAULT, en_blc=0, en_dpc=0, en_wb=0, en_gam=0, en_shp=0)
CFG_ORDER = ("split_en split_x en_blc en_dpc blc dth en_wb gr gg gb en_gam gsel "
             "en_shp fx k cor auto lo hi").split()


def to_words(beats):
    return [(b[2] << 18) | (b[1] << 16) | b[0] for b in beats]


def to_beats(words):
    return [Beat(w & 0xFFFF, (w >> 16) & 3, w >> 18) for w in words]


def cfg(base=None, **kw):
    c = dict(base or ALL_OFF)
    for key, v in kw.items():
        if key not in c:
            raise KeyError(key)
        c[key] = v
    return c


class Segment(object):
    """Settings that may only change while the block is in reset (spec unpack 5.1)."""

    def __init__(self, ov=1, gray=0, hp=0, vp=0, lsb=0, w=4, h=4, w_code=None, h_code=None):
        self.ov, self.gray, self.hp, self.vp, self.lsb = ov, gray, hp, vp, lsb
        self.w, self.h = w, h
        self.w_code = w // 4 if w_code is None else w_code
        self.h_code = h // 4 if h_code is None else h_code
        self.frames = []

    @property
    def y8_input(self):
        return self.gray and not self.ov


class Scenario(object):
    def __init__(self, rng):
        self.rng = rng
        self.segs = []
        self.px = []            # rows of six words
        self.delta = 0
        self.nframes = 0

    def seg(self, **kw):
        self.segs.append(Segment(**kw))
        self.delta = 0          # every segment starts with a reset
        return self.segs[-1]

    # ---- reference chain -------------------------------------------------------------------
    def unpack(self, s, img, c):
        kw = dict(split_demo_en=c["split_en"], split_x=c["split_x"])
        if s.ov:
            n = len(img)
            beats = [Beat(p, int(i == 0), int(i % s.w == s.w - 1)) for i, p in enumerate(img)]
            return to_words(in_unpack.process_stream(None, s.w, n // s.w, ov_mode=1,
                                                     otu_beats=beats, **kw))

        def pins():
            idle_h, idle_v = s.hp, s.vp
            yield (0, idle_h, 1 ^ s.vp)
            yield (0, idle_h, idle_v)
            shifts = (4, 0) if s.gray else (12, 8, 4, 0)
            if s.lsb:
                shifts = shifts[::-1]
            for p in img:
                for sh in shifts:
                    yield ((p >> sh) & 15, 1 ^ s.hp, idle_v)
        return to_words(in_unpack.process_stream(pins(), s.w, s.h, fmt_gray8=s.gray,
                                                 nibble_lsb_first=s.lsb, href_pol=s.hp,
                                                 vsync_pol=s.vp, **kw))

    def statistics(self, s, wb, c, prev):
        """Golden 3A. lo > hi is refused by the golden model, spec 3A 5.7 row 3 is added here."""
        bad = c["lo"] > c["hi"]
        r = stats_3a.analyze_frame(to_beats(wb), s.w, s.h, 0 if bad else c["lo"],
                                   255 if bad else c["hi"], prev, c["auto"])
        st = r["stats"]
        return dict(n=r["accumulators"]["n"], mean=st["ae_mean"], chi=st["ae_clip_hi"],
                    clo=st["ae_clip_lo"], r=st["awb_r_mean"], g=st["awb_g_mean"],
                    b=st["awb_b_mean"], delta=st["next_ae_delta"])

    def frame(self, img, c, kind=NORMAL, sub=0, at=0, pend=0, hint=0, typed=None,
              typed_stats=None, check_stats=1, target=None, lost=0):
        """Add one frame.

        img     RGB565 words, or 8-bit luma for a direct Gray8 segment
        sub/at  kill or error type and the pixel index where it happens
        typed   {stage: words} copied from a spec, used instead of every model
        lost    the SOF arrives while 3A calculates, so its frame_done finds no frame: N = 0,
                switch taken at C0 (spec 3A 5.8). auto must be 0, see tc_calc_disturb
        target  function(mean) -> (lo, hi), to place the AE target relative to the result
        """
        s = self.segs[-1]
        c = dict(c)
        if len(img) != s.w * s.h:
            raise ValueError("image has %d pixels, frame needs %d" % (len(img), s.w * s.h))
        prev = self.delta
        if typed is not None:
            unp, blc, wb, gam, shp = [typed[k] for k in ("unp", "blc", "wb", "gam", "shp")]
            st = typed_stats or dict(n=0, mean=0, chi=0, clo=0, r=0, g=0, b=0, delta=0)
        else:
            unp = self.unpack(s, img, c)
            blc = to_words(blc_dpc.process_stream(to_beats(unp), s.w, c["en_blc"], c["en_dpc"],
                                                  c["blc"], c["dth"]))
            wb = to_words(wb_gain.process_stream(to_beats(blc), c["en_wb"], c["gr"], c["gg"],
                                                 c["gb"], prev, c["auto"]))
            gam = models.gamma_stream(wb, c["en_gam"], c["gsel"])
            shp = models.sharpen_stream(gam, c["en_shp"], c["fx"], c["k"], c["cor"])
            st = self.statistics(s, wb, c, prev)
            if target is not None:
                c["lo"], c["hi"] = target(st["mean"])
                st = self.statistics(s, wb, c, prev)
        if lost:
            assert not c["auto"]
            st = dict(n=0, mean=0, chi=0, clo=0, r=0, g=0, b=0, delta=0)
        for stream in (unp, blc, wb, gam, shp):
            if len(stream) != len(img):
                raise AssertionError("stage changed the number of pixels")
        base = len(self.px)
        for i in range(len(img)):
            word = img[i]
            if s.ov:            # tuser[1] is ignored by the spec, so it is random
                word |= ((i == 0) << 16) | (self.rng.getrandbits(1) << 17) \
                        | ((i % s.w == s.w - 1) << 18)
            self.px.append((word, unp[i], blc[i], wb[i], gam[i], shp[i]))
        self._add(s, kind, sub, at, pend, hint, base, len(img), c, st, prev, check_stats)
        if kind == NORMAL:
            self.delta = st["delta"]
        elif kind in (KILL, ERROR):
            self.delta = 0      # the environment applies a reset afterwards
        return st

    def done_only(self, c):
        """frame_done without video: N = 0, switch taken at C0 (spec 3A 5.8)."""
        s = self.segs[-1]
        prev = self.delta
        st = dict(n=0, mean=0, chi=0, clo=0, r=0, g=0, b=0, delta=prev if c["auto"] else 0)
        self._add(s, DONE_ONLY, 0, 0, 0, 0, len(self.px), 0, c, st, prev, 1)
        self.delta = st["delta"]
        return st

    def _add(self, s, kind, sub, at, pend, hint, base, n, c, st, prev, chk):
        s.frames.append([kind, sub, at, pend, hint, base, n] + [c[k] for k in CFG_ORDER]
                        + [chk, st["n"], st["mean"], st["chi"], st["clo"], st["r"], st["g"],
                           st["b"], st["delta"], prev])
        self.nframes += 1

    def write(self, folder):
        if not os.path.isdir(folder):
            os.makedirs(folder)
        with open(os.path.join(folder, "scen.txt"), "w") as f:
            f.write("%d %d\n" % (len(self.segs), len(self.px)))
            for s in self.segs:
                f.write("%d %d %d %d %d %d %d %d %d %d\n" % (
                    s.ov, s.gray, s.hp, s.vp, s.lsb, s.w, s.h, s.w_code, s.h_code, len(s.frames)))
                for fr in s.frames:
                    f.write(" ".join(str(v) for v in fr) + "\n")
        pack = struct.Struct(">6I").pack
        with open(os.path.join(folder, "px.bin"), "wb") as f:
            buf = []
            for row in self.px:
                buf.append(pack(*row))
            f.write(b"".join(buf))
