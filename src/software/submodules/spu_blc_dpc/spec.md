# `spu_blc_dpc` Python Golden Model

[硬件设计规格](../../../hardware/00_spec/spu/spu_blc_dpc.md)定义了 SPU Stage 1 的接口、计算规则和行尾时序。这里说明如何调用 [Golden](blc_dpc.py)、使用[命令行工具](__main__.py)、[生成测试向量](vectors.py)和运行[软件测试](tests/)。

### Python API

从 [`submodules.spu_blc_dpc`](__init__.py) 导入以下函数。

```python
process_stream(beats, width, en_blc=1, en_dpc=1, blc_offset=0, dpc_thresh=6)
```

| 参数 | 类型和取值 |
| :--- | :--- |
| `beats` | 按行排列的 [Beat](../../general/axis.py) 序列。16 位 RGB565，`tuser[0]` 为 SOF，`tuser[1]` 为 LEFT_RAW，`tlast` 为 EOL |
| `width` | 正整数。每行末像素须置 EOL，SOF 只能出现在行首。项目帧宽为 4 到 1020 的 4 的倍数 |
| `en_blc`、`en_dpc` | 分别控制黑电平校正和坏点修复，取整数 0 或 1 |
| `blc_offset`、`dpc_thresh` | 偏置和门限均取整数 0 到 31。绿色通道在函数内翻倍 |

### Python Golden 使用说明

从 `src/software/` 运行。输入为完整行组成的 `Beat(tdata, tuser, tlast)` 序列，可传列表或迭代器。返回新列表，输入不变。每次调用使用固定参数。需要逐帧修改参数时，每帧调用一次。这里只处理已被接收的像素。时钟和背压由 [RTL 仿真](../../../hardware/03_dv/spu/spu_blc_dpc/README.md)检查。仿真脚本调用 `vectors.write_rtl_vectors(directory)`，在 `out/blc_rtl/` 生成输入、期望结果和每帧配置，返回像素数和帧数。

```python
from general.axis import Beat
from submodules.spu_blc_dpc import process_stream

row = [Beat(r << 11, int(i == 0), int(i == 3))
       for i, r in enumerate([13, 31, 15, 15])]
out = process_stream(row, width=4, en_blc=1, en_dpc=1, blc_offset=3, dpc_thresh=6)
assert [beat.tdata >> 11 for beat in out] == [10, 11, 12, 12]
```

1. 红色通道减去 3，得到 `[10, 28, 12, 12]`。负值取 0。
2. 中心值 28 比左右两边分别高 18 和 16，均严格大于门限 6。输出为 `(10 + 12) >> 1 = 11`。只要一边的差值刚好等于门限，就保留原值。
3. 下一个窗口用 `[28, 12, 12]`。前一步修好的 11 只写到输出，不能反馈给邻居。每行第一个和最后一个像素仍做 BLC，跳过 DPC。

分屏左侧 `LEFT_RAW` 像素直接输出原值，同时以原值参与相邻窗口。因此分屏右侧第一列的输出可能与整幅处理不同。之后的列没有这个差异。

| 运算 | R/B 范围 | G 范围 | 位宽与保护 |
| :--- | :--- | :--- | :--- |
| 像素减偏置 | −31 到 31 | −62 到 63 | 分别用 6/7 位有符号差或先比较再减，负值钳到 0 |
| 像素加门限 | 0 到 62 | 0 到 125 | 分别用 6/7 位无符号数比较，避免窄位回绕 |
| 左右邻居之和 | 0 到 62 | 0 到 126 | 分别用 6/7 位无符号数求和，再右移 1 位舍去余数 |

Golden 和独立 CLI 默认开启两项校正，偏置为 0，门限为 6，取自寄存器复位值。通用 UI 默认旁路这两项校正。在 `src/software/` 运行以下命令可显式启用它们。

```sh
python -m unittest discover -s submodules/spu_blc_dpc/tests -t . -v
python -m submodules.spu_blc_dpc.vectors
python -m ui --input out/blc_dpc/input/sensor_faults --en-blc 1 --en-dpc 1 --blc-offset 3 --dpc-thresh 6 --out out/blc_dpc
python -m submodules.spu_blc_dpc run --in out/blc_dpc/sensor_faults/stage0_bridge_out.axis --out out/blc_dpc/check.axis --blc-offset 3 --dpc-thresh 6 --memh
```

- `out/blc_dpc/vectors/` 含普通与分屏两套 16×4 输入和期望结果，格式为 `.axis` 与 `.memh`。偏置 2、门限 6，涵盖平坦区域、亮点、暗点、正常边缘、行首行尾及下溢。
- `out/blc_dpc/input/sensor_faults/` 含 24 帧合成视频。每帧预留亮度空间后增加 RGB565 偏置 `(3,6,3)`，再注入 239 个固定亮点或暗点。偏置 3 用于抵消这次注入，真实传感器需要单独标定。
- 打开 `out/blc_dpc/tiny_isp_demo.html`，选择 `0 Linear` 和 `Tap 4`。点击 `Next DPC repair` 查看首帧修正位置。第一个位于 `(12,0)`，从 `0xFFFF` 变成 `0x18E9`。首帧共 250 个位置至少有一个通道被 DPC 改动，其中 235 个是注入位置，另有 4 个注入位置未改动、15 个未注入位置被改动。该统计只表示数值是否改变。
- 对比 `check.memh` 与 `sensor_faults/stage1_blc_dpc.memh` 可验证独立入口与 UI 的结果一致。UI 默认只保存前两帧的数值文件，使用 `--trace-frames all` 可导出全部帧。
- [联合与穷举向量](extended_vectors.py)由[增强仿真入口](../../../hardware/03_dv/spu/spu_blc_dpc/run_extended.py)生成到 `out/blc_extended/`。`input.memh`、`expected.memh` 与 `config.memh` 对应 1,024 对配置 × 两种分屏状态的 2,048 帧。`channel_5.bin` 和 `channel_6.bin` 按门限码、左、右、中心依次递增，每个结果占一字节。中心值变化最快。两份二进制参考合计 9 MiB。详见[检查方法与实测计数](../../../hardware/03_dv/spu/spu_blc_dpc/README.md)。
