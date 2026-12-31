# `spu_pipeline` 四模块联调

[`spu_pipeline.v`](spu_pipeline.v) 将四个已有模块接到同一个时钟和低有效域复位。连线本身不增加寄存器。视频输出停在白平衡之后、Gamma 之前。

```text
4 位直连引脚 ─┐
              ├─ unpack ──→ blc ──→ wb ──┬─→ m_axis_* 线性 RGB565
OTU 像素流 ───┘                     ↑    │
                             ae_delta    ↓ 同一次输出握手
                                    └─ stats ← opu_frame_done
                                         └─→ stats_done 与 52 位读数
```

## 沿着一个像素检查

| 观察位置 | 检查方法 |
| --- | --- |
| [解包](../../../00_spec/spu/spu_in_unpack.md)后的 `unpack_*` | 对照解包后的 RGB565、帧首 SOF、行尾 EOL 和原图标记 LEFT_RAW |
| [黑电平与坏点修复](../../../00_spec/spu/spu_blc_dpc.md)后的 `blc_*` | 按握手顺序跟踪同一像素。修复需要右邻，行尾会单独排出 |
| [白平衡](../../../00_spec/spu/spu_wb_gain.md)后的 `m_axis_*` | 核对增益、饱和和分屏旁路，确认所有标记仍随原像素传递 |
| [3A](../../../00_spec/spu/spu_3a_stats.md)的 `stats_done` | 在脉冲有效的上升沿读取六个 8 位无符号统计值和有符号 4 位偏置 `ae_delta`，范围为 −8～+7 |

前三处只有 `tvalid && tready` 在上升沿同时成立才计一个像素。每次比对 19 位 `{tlast, tuser[1:0], tdata[15:0]}`。下游独立驱动 `m_axis_tready`。3A 只旁路观察，等待多拍的同一像素只统计一次。

## 连接条件

- `cfg_ov_mode=0` 时使用直连引脚。RGB565 每个像素需要 4 次有效的半字节输入，Gray8 需要 2 次。直连没有就绪引脚，下一像素拼完时解包输出必须有空位，否则 `unpack.stream_fault` 锁定，复位整条流水线后从新帧恢复。选用 OTU 时，发送方等待 `otu_axis_tready` 并保持未接收的数据和标记。
- 帧宽、高配置各为 1～255，实际像素数为对应字段乘 4。工作中保持输入模式、格式和尺寸稳定。WB 输入与 WB 输出的 SOF 握手可能相隔多拍。WB 和 3A 应共用 [CRU](../../cru/csr/reglist/reglist.v) 影子寄存器的前台输出 `cfg_auto_ae_en`。顶层须保证两次握手之间没有下一次配置复制。
- 外部在本帧所有输出像素交付后发出一次 `opu_frame_done`，采样沿记为 C0。3A 在 C55 沿后更新结果，接收端在 C56 采样。下一帧 WB 输入 SOF 最早在 C56 握手，WB 输出须晚于 C56。下一帧 `cam_vsync` 有效沿须比上一帧最后一个半字节的采样沿晚至少 96 拍，这段时间还要容纳旧帧排空。这里未接入实际的输出打包、寄存器和电源控制模块。

## 单独编译

在 `src/hardware/01_rtl/` 执行下面的命令，从[全局源文件清单](../../filelist.f)选择 `spu_pipeline` 作为顶层并检查端口连接。

```sh
iverilog -g2005 -s spu_pipeline -t null -f filelist.f
```

全局清单还包含公共同步器、CRU 和 PMU 的源码。部分文件没有显式时间单位，SPU 的五个文件使用 `1ns/1ps`。对全清单执行 `iverilog -Wall` 会提示时间单位不统一。对全清单运行 slang 时请指定默认时间单位 `--timescale 1ns/1ps`。

[流水线验证](../../../03_dv/spu/spu_pipeline/README.md)从同一份清单选择本封装及其四个子模块，单独运行严格的 Icarus 和 pyslang 检查，并对照 Golden 验证像素、标记和统计结果。
