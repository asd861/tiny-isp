# SPU 视频流处理与统计验证

本目录验证从输入解包到白平衡的像素流。3A 观察白平衡实际交付的像素，计算帧统计和下一帧曝光偏置。[验证结果](VERIFICATION.md)按模块列出实测范围、接口假设和待联调项。

| 模块 | 验证重点 | 在仓库根目录执行 |
| --- | --- | --- |
| [spu_in_unpack](spu_in_unpack/) | 两种直连格式、OTU、标记和解包到校正的握手 | `python -B src/hardware/03_dv/spu/spu_in_unpack/run.py` |
| [spu_blc_dpc](spu_blc_dpc/) | 减法下限、坏点修复、行边界和分屏 | `python -B src/hardware/03_dv/spu/spu_blc_dpc/run.py` |
| [spu_wb_gain](spu_wb_gain/) | 通道增益、偏置、饱和、帧首等待 | `python -B src/hardware/03_dv/spu/spu_wb_gain/run.py` |
| [spu_3a_stats](spu_3a_stats/) | 采样、帧尾计算和 WB 反馈 | `python -B src/hardware/03_dv/spu/spu_3a_stats/run.py` |
| [spu_pipeline](spu_pipeline/) | 四模块回放、各级 19 位数据与标记、帧统计 | `python -B src/hardware/03_dv/spu/spu_pipeline/run.py` |

## 环境和复现

本次使用 Python 3.12、Pillow 13、Icarus Verilog 13.0 和 pyslang 12.3.0。请使用同一个 Python 环境，确保 `iverilog` 和 `vvp` 在 PATH 中。四个单模块基础仿真不依赖 pyslang。流水线、补测和专项检查会用到它。视频文件解码与相应软件测试还会使用 FFmpeg 和 ffprobe。

在仓库根目录执行下面的命令，分别运行[扩展回放](extended.py)和[随机时序、Lint 与覆盖率检查](QUALITY.md)。

```sh
python -B src/hardware/03_dv/spu/extended.py
python -B src/hardware/03_dv/spu/quality.py
```

在 `src/software/` 运行 `python -B -m unittest discover` 做[软件自测](../../../software/README.md)，运行 `python -B -m ui --quick` 生成演示。使用 Windows 时，仓库原有 Gamma 向量按字节比对，检出文件的换行符应与本机 Python 文本输出一致。

每个模块的 `run.py` 调用对应的 Python Golden 生成向量，然后运行自检 Testbench。逐位比较在测试平台中进行，流水线脚本还会复读文件进行独立检查。脚本在异常、比对不一致或缺少通过标记时返回非零退出码。

- 模块的 `work/` 保存仿真日志、编译产物和定向波形。`src/hardware/03_dv/spu/` 下的 `work/extended.log` 和 `work/quality.md` 汇总跨模块检查。
- `src/software/out/` 保存向量和可视化结果。流水线回放完成后可按[查看指南](../../../software/submodules/spu_pipeline/spec.md)逐级追踪像素。
- 需要波形时，可以用 VCD 查看器打开文件。`first_pixels.sucl` 是可选的 Surfer 显示预设。

这里的 `spu_pipeline` 接到 Gamma 之前。替代输入源、输出端和配置驱动仅用于仿真，顶层接口和真实寄存器传输仍需联合验证。
