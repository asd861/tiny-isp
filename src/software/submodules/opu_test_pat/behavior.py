"""opu_test_pat 逐拍可执行规格。每次 step 对应一个时钟上升沿。"""

from typing import Optional

from general.axis import Beat, FRAME_DIM_MAX, FRAME_DIM_STEP, TUSER_SOF


_COLORS = (0xFFFF, 0xFFE0, 0x07FF, 0x07E0, 0xF81F, 0xF800, 0x001F, 0x0000)


class Pattern:
    """宽高按像素给出。零尺寸模拟非法寄存器值，禁止输出。"""

    def __init__(self, width=160, height=120, gray=False):
        for size in (width, height):
            if (not isinstance(size, int) or not 0 <= size <= FRAME_DIM_MAX
                    or size % FRAME_DIM_STEP):
                raise ValueError("宽高必须是 0 至 1020 范围内的 4 的倍数")
        self.width, self.height = width, height
        self.gray = gray
        self._clear()

    def _clear(self):
        self.x = self.y = self.gap = 0
        self.started = False

    def _pixel(self):
        i = 8 * self.x // self.width
        if not self.gray:
            return _COLORS[i]
        g = 63 - 9 * i
        return ((g >> 1) << 11) | (g << 5) | (g >> 1)

    def step(self, ready, *, enable=True, run=True, rst_n=True,
             force_sleep=False) -> Optional[Beat]:
        """返回沿前输出并更新状态。无效返回 None，受阻时继续给出同一像素。"""
        if not (rst_n and run and enable and self.width and self.height):
            self._clear()
            return None
        if self.gap:
            self.gap -= 1
            return None
        if force_sleep and not self.started:
            return None

        sof = self.x == 0 and self.y == 0
        eol = self.x == self.width - 1
        beat = Beat(self._pixel(), TUSER_SOF if sof else 0, int(eol))
        # 首像素一经声明，即使受阻也必须完成这一帧。
        self.started = True
        if not ready:
            return beat
        if not eol:
            self.x += 1
        elif self.y < self.height - 1:
            self.x = 0
            self.y += 1
        else:
            self._clear()
            # 末像素在 n 沿被接收，下一帧最早在 n + P + 96 沿握手。
            self.gap = (2 if self.gray else 4) + 96 - 1
        return beat
