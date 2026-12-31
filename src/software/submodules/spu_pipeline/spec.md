# 四模块流水线的 Golden 与视频回放

按[硬件测试平台](../../../hardware/03_dv/spu/spu_pipeline/README.md)准备仿真环境，在仓库根目录运行以下命令。

```sh
python src/hardware/03_dv/spu/spu_pipeline/run.py
```

打开生成的 `src/software/out/pipeline/rgb565/pipeline.html`。网页里前三幅图来自仿真时实际交付的像素，第四幅是 Python 计算的白平衡参考图。坐标和帧号均从 0 开始。

## 先看一个像素，再看前后两帧

1. 停在第 0 帧，点“定位校正最明显的点”。坐标 `(154, 74)` 的输入为 `0xFFFF`。经过黑电平校正和坏点修复后变为 `0x1083`，白平衡输出和 Golden 都是 `0x1083`。第一帧偏置为 0，三路基础增益码都是 4，对应 1 倍。这就解释了为什么后两级的颜色相同。
2. 随意点任意一幅图。四幅图一起跟踪这个坐标。页面显示该点是否参与 3A 统计。只有非原图区内、横纵坐标均为偶数的像素参与采样，160 × 120 全幅每帧采样 4,800 次。
3. 点“跳到突亮帧”。第 12 帧沿用 +5，三路增益是 `(4 + 5) / 4 = 2.25` 倍。平均亮度 240 已超过上限 160，3A 给下一帧算出 +4。点“下一帧”，第 13 帧增益降到 2 倍，亮度 235 仍偏高，继续下调。点击曲线回看第 11 帧，平均亮度 100 在目标范围内，偏置保持 +5。

## 数据怎样产生

[向量生成器](vectors.py)对同一份输入分别调用四个已有 Golden。每帧的 `reference` 返回解包像素、校正像素、白平衡像素和统计字典。它只模拟已交付的数据，具体哪一拍交付由[硬件测试平台](../../../hardware/03_dv/spu/spu_pipeline/README.md)独立验证。

| 步骤 | 输入和输出 |
| --- | --- |
| [解包](../spu_in_unpack/spec.md) | 直连输入为 4 位数据、HREF、VSYNC，OTU 输入为 19 位像素字。输出统一为 RGB565 和 3 位标记。分屏边界由解包模块重新生成 |
| [黑电平与坏点修复](../spu_blc_dpc/spec.md) | 先减去暗电平，负值归零，再用同行左右邻居判定并修复异常点。分屏原图侧保留原值 |
| [白平衡](../spu_wb_gain/spec.md) | 采用上一帧的有符号偏置。自动模式把有效增益码限制在 1～15，再分别对三路颜色做移位、加法与饱和 |
| [3A](../spu_3a_stats/spec.md) | 从白平衡输出采样，计算亮度、过亮过暗比例码及 RGB 均值，偏置步进后饱和到 −8～+7。无样本时自动模式保持偏置，关闭自动模式则清零 |

演示用 `sunset_ball` 生成 24 帧，前 12 帧通道值减半，后 12 帧翻倍。每通道先限到 231 再加 24，模拟传感器黑电平。每帧在相同的 239 个位置写入黑点或白点。RGB565 量化后 24 对应红蓝的 3 和绿色的 6，因此默认黑电平码为 3。坏点门限码取 6，曝光目标取 96～160。这些数值用于演示，没有做实物传感器标定。

## 输入本地素材

在仓库根目录运行以下示例，将 `my_clip.mp4` 换成自己的图片或视频路径。读取 MP4 需要 FFmpeg 和 ffprobe。输入文件要放在 `src/software/out/pipeline_input/` 之外。

```sh
python src/hardware/03_dv/spu/spu_pipeline/run.py --input my_clip.mp4
```

本地素材缩放为 160 × 120，最多取前 24 帧，仅跑 RGB565 直连。保留坏点修复和自动曝光，黑电平码改为 0，不人为加亮、加暗或注入坏点。打开生成的 `src/software/out/pipeline_input/rgb565/pipeline.html`。它与内置演示分目录保存。

## 结果索引

不带 `--input` 的仿真命令在 `src/software/out/pipeline/` 下生成以下文件。

- `rgb565/config.json` 记录输入尺寸、每帧配置、上帧偏置、Golden 累加值和寄存器。
- `rgb565/timing.csv` 记录 RTL 握手时刻和测得的亮度、偏置。`results.json` 汇总四组 Golden 回放。
- [viewer.py](viewer.py) 把逐级像素编码为无损 PNG 嵌入网页。`rgb565/rtl_wb.gif` 供快速预览。数值比对直接使用原始传输字。

在 `src/software/` 运行 `python -m unittest discover -s submodules/spu_pipeline/tests -t . -v`，可单独检查[不同输入路径、分屏和反馈边界](tests/test_pipeline.py)，以及[逐帧配置向量](tests/test_config_vectors.py)。
