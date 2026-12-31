# `spu_wb_gain` — Verification

本目录使用 Icarus 对 [WB RTL](../../../01_rtl/spu/spu_wb_gain/spu_wb_gain.v) 进行模块级仿真。测试依据为[硬件规格](../../../00_spec/spu/spu_wb_gain.md)和 [Python Golden](../../../../software/submodules/spu_wb_gain/wb_gain.py)。

## 运行

在本目录运行下列命令。需要 Python、Pillow，以及 PATH 中的 `iverilog` 和 `vvp`。

```sh
python -B run.py
```

[`run.py`](run.py) 调用软件目录中的 [`vectors.py`](../../../../software/submodules/spu_wb_gain/vectors.py) 重新生成 `src/software/out/wb_rtl/` 下的向量，然后编译并运行 [`tb_spu_wb_gain.sv`](tb_spu_wb_gain.sv)。仿真产物位于本目录的 `work/`，由仓库现有规则忽略。

## 更换随机时序

先运行上面的脚本生成 `work/sim.vvp` 和 Golden 数据，再从本目录执行下列命令。种子可以换成 1～4294967295 的十进制整数。重复使用同一组向量和相同的 `+seed` 可以重现每拍的停顿。

```sh
vvp work/sim.vvp +vectors=../../../../software/out/wb_rtl +seed=7
vvp work/sim.vvp +vectors=../../../../software/out/wb_rtl +seed=42
vvp work/sim.vvp +vectors=../../../../software/out/wb_rtl +seed=2026
```

不传 `+seed` 时保留原有固定序列。传入种子后，在像素间随机插入 1～4 个输入空拍和 1～8 拍下游等待。空拍时下游也可能暂停，两个区间连在一起时同一输出最多会被阻塞 12 拍。有空槽时还检查下游暂停期间仍可接收第一个像素。握手前，上游和下游都须保持各自的有效数据及全部标记。

`PASS random timing` 只统计 Golden 回放。输入、输出计数 `accepted` 和 `delivered` 均应等于 136,704。`gaps` 统计输入空拍，排除最后的排空拍。`stalls` 为有效输出等待的拍数，`max_stall` 是最长连续等待拍数。`sof_stalls`、`eol_stalls` 分别统计帧首和行尾输出等待的拍数。缺少输入空拍、连续等待、帧首或行尾等待中的任一场景时，回放报错。追加 `+max_frame` 可单独复测最大帧。

## 检查内容

| 场景 | 验收方法 |
| :--- | :--- |
| 边界和临界值 | 用手算期望值独立验证 4 × 4 帧。输入 `0x2084` 的三路分量都为 4，输出值可直接读出有效增益码。输入 `0x8410` 翻倍应饱和为白色 |
| 时序 | 检查首像素参数生效、原图旁路、行尾暂停、同拍收发、连续停顿、复位和恢复。每拍对照输出寄存器状态 |
| 512 帧通道扫描 | 每个 8 × 8 帧遍历 R/B 的 32 种取值和 G 的 64 种取值。每通道覆盖 16 种增益码 × 16 种偏置 × 2 种模式 |
| 1 帧恒等测试 | 256 × 256 帧以 1 倍增益遍历全部 65,536 个 RGB565 字 |
| 2 帧视频 | 160 × 120 的 `sunset_ball`，手动增益码 3/4/6 |
| 最大帧 | 1020 × 1020，输入全白，三路增益 15，自动偏置 +7。连续传输 1,040,400 个像素，输出应始终为白色 |

中间三组共 515 帧、136,704 个像素，逐笔核对 `input.memh` 和 `expected.memh` 对应的 19 位传输。两者格式均为 `{EOL, LEFT_RAW, SOF, RGB565}`。`config.memh` 每帧一行，18 位依次为 `{en_wb, auto_ae_en, gain_r, gain_g, gain_b, ae_delta}`，最低四位是有符号补码。定向测试和最大帧另行计数。

## 读取结果

[四模块配置补测](../spu_pipeline/README.md)使用真实 3A 偏置，交叉覆盖增益、偏置、使能、原图和帧首停顿，并检查主机在 WB 与 3A 两次帧首握手间改写使能的风险。

- 在 `work/sim.log` 中查看每组极值的输入、输出和最终计数。`accepted = delivered + reset_flush`。阻塞复位用例特意清空 1 个待交付像素。
- `work/wb_limits.vcd` 记录定向用例和握手测试。对照 `green`、`g_sat` 和 `m_axis_tdata` 可以看到限幅前、限幅后和寄存后的数值。长帧和遍历阶段关闭波形记录以节省空间。
- 仅测试边界与时序时，可将 RTL 和测试平台一起编译，指定顶层 `tb_spu_wb_gain`，保留默认参数即可。完整回归请使用 `run.py`。
