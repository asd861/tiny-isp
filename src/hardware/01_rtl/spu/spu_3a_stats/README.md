# `spu_3a_stats` RTL

[`spu_3a_stats.v`](spu_3a_stats.v) 实现[硬件规格](../../../00_spec/spu/spu_3a_stats.md)中的统计旁路。将 `snoop_*` 接到白平衡输出和 Gamma 输入之间的五根总线及控制信号，`ae_delta` 接回白平衡的同名有符号输入。下游独立驱动 `ready`。

- `take` 控制坐标推进，`count_sample` 控制采样。有效首点先取零作为累加基数，同沿计入首点。`LEFT_RAW` 只排除该点的统计贡献。
- `opu_frame_done` 启动帧尾运算。每个结果占用 1 拍装载和 8 拍试减。`n` 始终保留为除数。其他六个分子在用完后复用低 8 位保存各自结果。
- `PUBLISH` 在 C55 沿后同时更新统计值和 `ae_delta`，`ACK` 在 C56 沿后撤销 `stats_done`。WB 最早可以在 C56 接收下一帧 SOF。3A 在 C56 之后才能接收新帧旁路数据。

[仿真说明](../../../03_dv/spu/spu_3a_stats/README.md)包含定向、[Golden](../../../../software/submodules/spu_3a_stats/spec.md) 回放及 WB 联调。尚未接入芯片顶层。
