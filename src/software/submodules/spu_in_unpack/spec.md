# `spu_in_unpack` Python Golden Model

[硬件设计规格](../../../hardware/00_spec/spu/spu_in_unpack.md)定义了 SPU Stage 0 的接口、拼接、分屏和握手时序。本文说明如何使用 [Python 接口](__init__.py)、[Golden 实现](in_unpack.py)、[命令行工具](__main__.py)、[向量生成器](vectors.py)和[软件测试](tests/)。文件格式见[公共协议](../../general/spec.md)。

### Python Golden 使用说明

从 `src/software/` 调用。返回新列表，每个元素是 [Beat(tdata, tuser, tlast)](../../general/axis.py)。引脚输入包含空拍，输出只保留完整像素。模型不预测 RTL 的流水线延迟、背压或摄像头时钟采样。每次调用可以处理多帧，所有帧使用相同设置。分屏参数按帧变化时，每帧单独调用一次。

```python
from submodules.spu_in_unpack import process_stream

# 4×4 是最小合法帧。第一个像素在 B 与 C 之间插入一个空拍。
pins = [(0, 0, 1), (0xA, 1, 0), (0xB, 1, 0), (0, 0, 0), (0xC, 1, 0), (0xD, 1, 0)]
pins += [(0, 1, 0)] * (15 * 4)
out = process_stream(pins, 4, 4, split_demo_en=1, split_x=1)
assert out[:4] == [(0xABCD, 3, 0), (0, 2, 0), (0, 0, 0), (0, 0, 1)]

# 用 16 位传输模拟 OTU 输出。入口按当前分屏配置重建 LEFT_RAW。
plain = process_stream(None, 4, 4, ov_mode=1, otu_beats=out)
assert plain[0] == (0xABCD, 1, 0)
```

| 参数 | 约定 |
| :--- | :--- |
| `nibbles` | 直连时为可迭代的 `(数据, HREF引脚, VSYNC引脚)` 序列，每拍一条。OTU 模式可传 `None` |
| `width, height` | 按像素计，均为 4～1020 的 4 的倍数。寄存器码需先乘 4 |
| `fmt_gray8=0` | 0 表示 RGB565，每像素 4 个有效半字节。1 表示 Gray8，每像素 2 个 |
| `nibble_lsb_first=0` | 0 高半字节先到，1 低半字节先到。每组 4 位内部顺序保持不变 |
| `split_demo_en=0, split_x=40` | 开关默认关。开启后以列号 `x < 2 * split_x` 标记原图。这里的 `split_x` 是 8 位寄存器码，公共函数 `bridge.frames_to_beats` 的同名参数则按像素计 |
| `ov_mode=0, otu_beats=None` | 仅限关键字。设为 1 时只读取已组装的 OTU RGB565 传输，检查帧首和行尾，即使摄像头来自灰度源也无需重复展开 |
| `href_pol=0, vsync_pol=0` | 仅限关键字。0 高有效，1 低有效。先用异或把引脚电平转换成有效标志 |

#### 从引脚到像素

VSYNC 从无效变有效表示新帧，持续多拍只计一次。HREF 有效时才接收一个半字节。空拍保留已经拼好的部分。以高位先行的 `0xABCD` 为例，四个有效半字节分别左移 12、8、4、0 位后按位或。低位先行时，同一像素的输入依次为 D、C、B、A。

列、行坐标只在收到完整像素时前进。第 `i` 个像素的列号为 `i % width`，行号为 `(i // width) % height`。每帧第一个像素置 SOF，每行最后一个像素置 EOL。分屏时左侧像素的数值保持原样，标志交给 [BLC/DPC](../spu_blc_dpc/spec.md) 和 [WB](../spu_wb_gain/spec.md) 控制旁路。首像素可以同时携带两个标志，此时 `tuser=3`。

| 数值 | 范围和保护方式 |
| :--- | :--- |
| 引脚数据和控制 | 无符号 4 位和 1 位，越界立即报错。直接掩掉高位会掩盖无效输入 |
| RGB565 / Gray8 拼接 | 分别为无符号 16 位和 8 位，最多左移 12 位和 4 位。拼满后清空累加值 |
| Gray8 展开 | 亮度 0～255，红蓝各取高 5 位，绿色取高 6 位。0 映射到 `0x0000`，255 映射到 `0xFFFF` |
| 行列与分屏 | 行列下标最大 1019，各需 10 位。分屏边界最大 510，需 9 位。边界等于或大于宽度时整行标为原图 |
| 帧内计数 | 每帧 16～1,040,400 个像素，完整计数需 20 位。Python 用整数，先校验范围再处理，不发生窄位回绕 |

模型要求至少一帧完整数据。首个 VSYNC 之前送数据、HREF 与 VSYNC 同时有效、帧过短、帧满后多送半字节、OTU 标记错位等均抛出 `ValueError`。这项校验用于定位输入错误，硬件侧的检测边界和故障恢复方案见[硬件规格 §5.5](../../../hardware/00_spec/spu/spu_in_unpack.md)。

#### 生成向量与复现

以下 Python 命令从 `src/software/` 运行。若要生成 RTL 回放数据并验证硬件，在仓库根目录运行 `python src/hardware/03_dv/spu/spu_in_unpack/run.py`。

单独运行下面的向量命令可以查看 4 × 4 样例。[RTL 仿真脚本](../../../hardware/03_dv/spu/spu_in_unpack/run.py)还会调用 [`rtl_vectors.py`](rtl_vectors.py)，把引脚逐拍打包为 6 位 `{data, href, vsync}`，将 OTU 和期望输出各打包为 19 位。RTL 专用文件单独写到 `out/unpack_rtl/`，详见[仿真与波形说明](../../../hardware/03_dv/spu/spu_in_unpack/README.md)。

```sh
python -m unittest discover -s submodules/spu_in_unpack/tests -t . -v
python -m submodules.spu_in_unpack.vectors
python -m submodules.spu_in_unpack run --in out/unpack/vectors/rgb565_msb.nib --out out/unpack/replay.axis --split-demo-en 1 --split-x 1 --memh
python -m submodules.spu_in_unpack run --in out/unpack/vectors/otu_input.axis --out out/unpack/otu.axis --split-demo-en 1 --split-x 1 --memh
python -m ui --scene sunset_ball --out out/unpack
```

- 在 `out/unpack/vectors/` 中，两种位序的 `rgb565_*.nib` 和 `otu_input.axis` 都应得到 `rgb565_expected.memh`。两种 `gray8_*.nib` 应得到 `gray8_expected.memh`。使用相同的分屏设置，首个 19 位字分别为 `3ABCD`、`3AD55`。位布局为 `{EOL, LEFT_RAW, SOF, RGB565}`。
- 命令行按扩展名选择输入，直连可用 `--width`、`--height`、`--fmt`、`--nibble-lsb-first`、`--href-pol`、`--vsync-pol` 覆盖引脚文件头。无尺寸信息时需补齐宽高。
- 打开 `out/unpack/tiny_isp_demo.html` 的 P 区。RGB565 模式下点击 `Jump First Pixel`，再点 `Jump Next Stall`。时钟 82 时 `HREF=0`，已收到的 `29` 保持不变。点两次 `+ 1 clk` 后完成 `292B`。切换 GRAY8，首像素 `2E` 对应亮度 46，展开为 `0x2965`。NIBBLES 和 GOLDEN RGB565 展示整组回看结果，ASSEMBLY 才是当前拍收齐的部分。
