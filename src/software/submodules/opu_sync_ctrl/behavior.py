"""opu_sync_ctrl 逐拍参考模型。step 返回接收端在该上升沿采到的引脚和帧完成事件。"""

from typing import NamedTuple, Optional

from general.axis import FRAME_DIM_MAX, FRAME_DIM_STEP
from ..opu_stream_pack.behavior import Nibble


class Pins(NamedTuple):
    pix_out: int = 0
    out_valid: bool = False
    out_sof: bool = False
    uio_oe: int = 0xF
    opu_frame_done: bool = False  # 内部信号，无独立输出引脚


class Sync:
    """height 为实际行数。一个输出寄存级，忽略帧首前的残段。"""

    def __init__(self, height=120):
        if (not isinstance(height, int) or not 0 <= height <= FRAME_DIM_MAX
                or height % FRAME_DIM_STEP):
            raise ValueError("高度必须是 0 至 1020 范围内的 4 的倍数")
        self.height = height
        self._row = None  # 等待帧首
        self._pins = Pins()

    def step(self, nibble: Optional[Nibble], *, run=True, rst_n=True) -> Pins:
        if not (run and rst_n):
            self._row = None
            self._pins = Pins()
            return Pins(uio_oe=0)

        sampled = self._pins
        self._pins = Pins()
        if nibble is None or not self.height:
            return sampled
        if nibble.sof:
            self._row = 0
        if self._row is None:
            return sampled
        last = nibble.eol and self._row == self.height - 1
        self._pins = Pins(nibble.data, True, nibble.sof, 0xF, last)
        if nibble.eol:
            self._row = None if last else self._row + 1
        return sampled
