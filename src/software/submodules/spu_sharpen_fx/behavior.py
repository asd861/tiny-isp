"""spu_sharpen_fx 本地规格的逐拍模型。输入和输出均以 None 表示无效拍。"""

from general.axis import Beat, TUSER_LEFT_RAW, TUSER_SOF
from general.rgb565 import unpack565


def _render(left, center, right, config):
    """左右邻只在同一行的连续处理段内有效。输出始终携带中心的标志。"""
    enabled, mode, gain, coring = config
    if not enabled or center.tuser & TUSER_LEFT_RAW:
        return center

    red, green, blue = unpack565(center.tdata)
    if mode == 2:
        y = (2 * red + 2 * green + 2 * blue) >> 2
        red, green, blue = y >> 1, y, y >> 1
    elif mode == 3:
        red = blue = 0
    elif left is None or right is None:
        return center
    else:
        threshold = (0, 1, 2, 4)[coring]

        def channel(a, b, c, maximum):
            if mode == 1:
                return abs(c - a)
            hp = 2 * b - a - c
            if abs(hp) < threshold:
                return b
            # Python 带符号右移向负无穷取整。先限幅，再重组 RGB565。
            delta = (0, hp >> 2, hp >> 1, hp)[gain]
            return min(maximum, max(0, b + delta))

        lr, lg, lb = unpack565(left.tdata)
        rr, rg, rb = unpack565(right.tdata)
        red = channel(lr, red, rr, 31)
        green = channel(lg, green, rg, 63)
        blue = channel(lb, blue, rb, 31)
    return Beat((red << 11) | (green << 5) | blue, center.tuser, center.tlast)


class Sharpen:
    """一个待定中心槽和一个输出槽。左邻只保存历史，不单独输出。"""

    def __init__(self):
        self.left = self.center = self.output = None
        self.config = (0, 0, 0, 0)

    def step(self, pixel, ready, *, en_sharp=1, fx_mode=0, sharp_k=1,
             sharp_coring=0, rst_n=True):
        """返回沿前 (s_ready, output)，同时推进一拍。仅在 ready 时交付有效输出。"""
        if not rst_n:
            self.__init__()
            return False, None

        center, output = self.center, self.output
        out_free = output is None or bool(ready)
        s_ready = center is None or out_free
        take_in = s_ready and pixel is not None
        advance = center is not None and out_free and (center.tlast or take_in)

        # 旧中心的右邻与新中心的左邻必须同时有效，RAW、行尾和帧首切断邻域。
        adjacent = (
            take_in and center is not None and not center.tlast
            and not (center.tuser & TUSER_LEFT_RAW)
            and not (pixel.tuser & (TUSER_SOF | TUSER_LEFT_RAW))
        )
        if advance:
            self.output = _render(self.left, center, pixel if adjacent else None, self.config)
        elif out_free:
            self.output = None

        if take_in:
            self.left = center if adjacent else None
            self.center = pixel
            if pixel.tuser & TUSER_SOF:
                self.config = (en_sharp, fx_mode, sharp_k, sharp_coring)
        elif advance:  # 行尾无需等待下一个输入。
            self.left = self.center = None
        return s_ready, output
