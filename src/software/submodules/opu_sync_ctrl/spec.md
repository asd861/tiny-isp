# opu_sync_ctrl Golden Model Design Specification

### File List

| File | Description |
| :---- | :---- |
| `src/hardware/00_spec/opu/opu_sync_ctrl.md` | 行计数、输出寄存和帧完成时序 |
| `src/hardware/00_spec/opu/opu_top.md` | 测试标记旁听与 3A 结算接口 |
| `behavior.py` | `Sync` 和 `Pins` 逐拍参考模型 |
| `sync_ctrl.py` | `sync_stream` 批量参考计算 |
| `__init__.py`, `__main__.py` | 模块 API 和图像视频入口 |
| `vectors/four_lines.txt`, `tests/test_sync_ctrl.py` | 四行定向用例、批量与逐拍对照、回读图像 |
| `tests/test_behavior.py` | 帧首恢复、行数范围和复位边界检查 |

### 1\. Functional Description

为正常像素和测试像素提供一致的逐拍输出时序。模型覆盖引脚请求和内部完成事件，3A 统计与片级隔离由集成环境负责。

### 2\. Parameters and Interface Signals

#### 2.1 Parameters

`Sync(height=120)` 接收实际行数。正常高度为 4 至 1020 的 4 的倍数，0 用于测试非法配置。

#### 2.2 Interface Signals

`step(nibble, *, run=True, rst_n=True)` 每次推进一拍。停用或复位当拍屏蔽待交付数据并清空帧状态。

`sync_stream(nibbles, height=120)` 接收连续运行时逐拍的半字节或 `None` 序列。输出包含一个初始空拍以及最后一段寄存输出，长度为输入长度加一。批量接口按剩余行数递减，逐拍接口按已接收行数递增。

### 3\. Input Data Layout

`nibble` 是 `submodules.opu_stream_pack.behavior.Nibble(data, sof, eol)` 或无效拍 `None`。无反压。有效首段开始一帧，有效行尾累计一行。

### 4\. Output Data Layout

返回 `Pins(pix_out, out_valid, out_sof, uio_oe, opu_frame_done)`。前四项表示出域隔离之前的引脚请求，最后一项是给 3A 和 PMU 的内部事件。运行时即使输出无效也保持 `uio_oe=15`，停用或复位时为 0。

### 5\. Computation Process

返回沿前的输出，当前输入从下一拍可见。末行末段送入后仍需再调用一次 `step`，以采到末段和同时有效的 `opu_frame_done`。测试帧和正常帧共用这一路径。`stats_done` 由 3A 在结算结束后另行产生。

在 `src/software` 运行 `python -m submodules.opu_sync_ctrl --gray --lsb` 可查看 Gray8 低位先发的回读图像和视频。预览入口使用打包模型产生各段，检查整帧仅一次完成且与末段对齐。

---
