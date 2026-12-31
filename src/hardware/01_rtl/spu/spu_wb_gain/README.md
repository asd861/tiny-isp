# `spu_wb_gain` — RTL

[`spu_wb_gain.v`](spu_wb_gain.v) implements one registered RGB565 stage. The
6-bit signed exposure sum is clamped before reducing it to a 4-bit gain.
An 8-bit unsigned shift-and-add result saturates before packing each channel.

See the [hardware specification](../../../00_spec/spu/spu_wb_gain.md) and
[module simulation](../../../03_dv/spu/spu_wb_gain/README.md). Integration
with the chip top level is pending.
