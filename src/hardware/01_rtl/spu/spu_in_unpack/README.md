# `spu_in_unpack` — RTL

[`spu_in_unpack.v`](spu_in_unpack.v) 实现 SPU 入口。已通过模块仿真和与 [BLC/DPC](../spu_blc_dpc/) 的两级联调。顶层集成待完成。

## 读代码时先看这三个信号

1. `direct_take` 表示本拍接收直连引脚上的 4 位。只有这时才会推进拼接进度。遇到空拍，`partial` 和 `phase` 保持原值。
2. `push` 表示一个完整像素及其三个标记写入输出寄存器。列号和行号跟随写入推进。OTU 路径直接使用已拼好的 RGB565，校验帧首和行尾，再重建分屏标记。
3. `out_fire` 表示下游在这个上升沿取走旧字。`push` 和 `out_fire` 可以同时成立。

本级只能暂存一个完整像素。直连路径没有返回主机的 `ready`。下一个像素收齐时若旧字仍然阻塞，内部 `stream_fault` 置位，停收直至整条数据通路复位。原先等待交付的字保持有效。

[硬件规格](../../../00_spec/spu/spu_in_unpack.md) · [Python Golden](../../../../software/submodules/spu_in_unpack/spec.md) · [仿真与波形](../../../03_dv/spu/spu_in_unpack/README.md)
