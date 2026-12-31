"""opu_stream_pack 逐拍可执行规格。None 表示本拍输入或输出无效。"""

from collections import deque
from typing import Optional, Tuple

from general.axis import Beat

from .stream_pack import Nibble, _check, _segments


class Pack:
    """单像素打包器。每个实例使用固定的输出格式和位序。"""

    def __init__(self, gray=False, lsb_first=False):
        _check(gray, 1, "gray")
        _check(lsb_first, 1, "lsb_first")
        self._gray = gray
        self._lsb_first = lsb_first
        self._pending = deque()  # 仅保存当前像素尚未发送的段

    @property
    def ready(self) -> bool:
        """空槽或正在发末段时可接收新像素，未计入 run 和 rst_n。"""
        return len(self._pending) <= 1

    def step(self, pixel: Optional[Beat], *, run=True, rst_n=True) -> Tuple[bool, Optional[Nibble]]:
        """接收已选中的一路。返回沿前 (slot_ready, nibble)，并更新状态。"""
        if not (rst_n and run):
            self._pending.clear()
            return False, None

        # 先采样旧像素的输出，再装入同一上升沿握手的新像素。
        s_ready = self.ready
        nibble = self._pending.popleft() if self._pending else None
        if s_ready and pixel is not None:
            self._pending.extend(_segments(pixel, self._gray, self._lsb_first))
        return s_ready, nibble

    def step_dual(self, spu: Optional[Beat], pat: Optional[Beat], *, test=False,
                  run=True, rst_n=True) -> Tuple[bool, bool, Optional[Nibble]]:
        """双路接口。返回 (s_axis_tready, pat_axis_tready, nibble)。"""
        _check(test, 1, "test")
        ready, nib = self.step(pat if test else spu, run=run, rst_n=rst_n)
        return ready and not test, ready and bool(test), nib
