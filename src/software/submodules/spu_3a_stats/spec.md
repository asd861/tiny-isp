# spu_3a_stats 软件 Golden

[算法实现](stats_3a.py)　·　[硬件规格](../../../hardware/00_spec/spu/spu_3a_stats.md)　·　[寄存器表](../../../../docs/register_map.md)　·　[逐拍输入格式](../../../hardware/03_dv/spu/spu_3a_stats/README.md)

## 1. 它在流水线里做什么

这个模块在白平衡增益之后、Gamma 曲线之前观察 RGB565 图像。像素继续流向 Gamma。3A 只读一份数据，每帧给出平均亮度、过亮与过暗比例、红绿蓝均值和下一帧的曝光偏置。这里的自动曝光通过 WB 数字增益调亮或调暗。RGB 均值供主机判断偏色，本模块不自动计算三路白平衡增益，也没有自动对焦算法。

```text
spu_in_unpack → spu_blc_dpc → spu_wb_gain → spu_gamma_tone
                                │  ↑
                        本帧像素 ↓  │ 下帧偏置
                              spu_3a_stats
```

在 `src/software/` 运行 `python -m submodules.spu_3a_stats.demo`，然后打开生成的 `out/stats/ae_demo.html`。左边显示输入，右边显示 WB 输出。曲线的每个点由右图算出。内置场景前 12 帧刻意调暗，从编号 12 开始调亮，便于观察响应。选到第 11 帧，按两次“下一帧”。

| 帧编号，从 0 开始 | 本帧偏置 | 本帧 WB 倍数 | 平均亮度 | 下一帧偏置 |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 0 | 1.00 | 45 | +1 |
| 5 | +5 | 2.25 | 100 | +5 |
| 11 | +5 | 2.25 | 101 | +5 |
| 12 | +5 | 2.25 | 240 | +4 |
| 13 | +4 | 2.00 | 235 | +3 |
| 18 | −1 | 0.75 | 121 | −1 |

[演示代码](demo.py)对三个颜色使用相同的基础增益码 4。每一帧先调用 WB，再把 3A 的决定交给下一帧。WB 开启自动曝光时，实际倍数为 `clamp(基础码 + 本帧偏置, 1, 15) / 4`。比如第 12 帧已经按 `(4 + 5) / 4` 处理完毕，只能从下一帧开始改用 `(4 + 4) / 4`。

## 2. 手算一张 4×4 小图

在 `src/software/` 运行 `python -m submodules.spu_3a_stats.vectors`，打开 `out/stats/vectors/` 下带坐标的输入 `post_wb.axis` 和预期结果 `expected.json`。第 0 帧有 16 个像素。横坐标 x 和纵坐标 y 从 0 开始，只有它们同时为偶数，且 `TUSER[1]` 为 0 时才采样。其余 12 个点设为蓝色，便于发现错误采样。

| y ＼ x | 0 | 1 | 2 | 3 |
| ---: | --- | --- | --- | --- |
| 0 | **黑 0** | 蓝 | **白 255** | 蓝 |
| 1 | 蓝 | 蓝 | 蓝 | 蓝 |
| 2 | **红 63** | 蓝 | **绿 127** | 蓝 |
| 3 | 蓝 | 蓝 | 蓝 | 蓝 |

先将 RGB565 拆成 R5、G6、B5，再用高位复制扩展到 8 位。每个点先算整数亮度，再累加。纯红的亮度为 `255 >> 2 = 63`。

```text
R8 = (R5 << 3) | (R5 >> 2)
G8 = (G6 << 2) | (G6 >> 4)
B8 = (B5 << 3) | (B5 >> 2)
Y  = (R8 + 2*G8 + B8) >> 2
```

四个亮度相加得到 445。整数除法丢掉余数，`445 // 4 = 111`。白色过亮，黑色过暗，各占 1/4，比例码均为 `1 × 256 // 4 = 64`。红、绿、蓝的均值分别是 127、127、63。

| 输入帧 | 有效点数 N | 亮度总和 | 平均亮度 | 过亮 / 过暗码 | 偏置变化 |
| --- | ---: | ---: | ---: | --- | --- |
| 0 全图 | 4 | 445 | 111 | 64 / 64 | 0 → 0 |
| 1 左半标为原图 | 2 | 382 | 191 | 128 / 0 | 0 → −1 |
| 2 全标为原图 | 0 | 0 | 0 | 0 / 0 | −1 → −1 |
| 3 全黑 | 4 | 0 | 0 | 0 / 255 | −1 → 0 |
| 4 全白 | 4 | 1,020 | 255 | 255 / 0 | 0 → −1 |

帧 1 的左半仍占有坐标，只从累加器和分母中排除。剩下白、绿两点，`(255 + 127) // 2 = 191`。帧 2 没有有效样本，六个统计值清零，开启自动曝光时保持偏置。帧 3 有四个有效的黑点，偏置应上调。区分这两帧可以防止除零和误调曝光。

## 3. 配置、寄存器与位宽

按照硬件规格第 5 节逐点判断 `Y >= 240` 为过亮，`Y <= 15` 为过暗。`AE_TARGET_LO` 和 `AE_TARGET_HI` 决定整帧曝光，复位值分别是 `0x60` 和 `0xA0`。每帧只能走一步，低于 96 加 1，高于 160 减 1，等于边界或在区间内保持。

**开关约定**　独立 Python 接口、命令行回放和曝光演示默认开启 AE，便于观察反馈。芯片 `SYS_CTRL[5]` 复位为 0，通用 UI 同样显式关闭反馈。关闭时仍统计画面，偏置清零，此规则优先于零样本保持。软件拒绝低目标大于高目标的配置，允许二者相等。

WB 和 3A 的 `auto_ae_en` 参数都取本帧生效值。[CRU 寄存器](../../../hardware/01_rtl/cru/csr/reglist/reglist.v)将 `SYS_CTRL[5]` 写入后台，主机读回的也是后台值。`shadow_hold=0` 时，运行中的芯片在 `frame_start` 将后台配置复制到前台，休眠时持续复制。与复制同拍的写入要等下次复制才生效。

| 地址 | 输出字段 | 运算或编码 |
| --- | --- | --- |
| `0x11` | `ae_mean` | `sum_y // N` |
| `0x12`、`0x13` | `ae_clip_hi`、`ae_clip_lo` | `min(255, (过亮或过暗点数 << 8) // N)` |
| `0x14` 至 `0x16` | `awb_r_mean`、`awb_g_mean`、`awb_b_mean` | 各颜色总和分别整除 N |
| `0x17` | `next_ae_delta` | 有符号 4 位偏置，寄存器高 4 位清零，−1 编为 `0x0F` |

| 量 | 范围与位宽 | 保护方法 |
| --- | --- | --- |
| 宽、高 | 各 4～1020，4 的倍数 | 检查尺寸，输入像素限无符号 16 位 |
| R、G、B、Y，曝光目标 | 无符号 8 位，0～255 | 两倍绿色先扩位，亮度分子最大 1020，需 10 位 |
| 样本与分类计数 | 无符号 18 位，最大 510 × 510 = 260,100 | 计数只随有效采样点增加 |
| 亮度与颜色累加 | 最大 66,325,500，无符号 26 位可容纳，规格预留 28 位 | 保留完整和再除 |
| 比例分子与商 | 最大 66,585,600，需 26 位，商最大 256，需 9 位 | 商先限制到 255 再写 8 位，避免 100% 变成 0 |
| 曝光偏置 | 有符号 4 位，−8～+7 | 先用更宽的有符号数算 −9～+8，再饱和到 −8～+7，最后编码 |

## 4. Python 接口与回放

在 `src/software/` 的 Python 环境中使用。`beats` 是完整帧的已握手序列，每项为 `(tdata, tuser, tlast)`。每帧第一点有 `TUSER[0]=1`，每行最后一点有 `TLAST=1`。格式、尺寸、配置或帧界不合法会抛出 `ValueError`。

```python
from general.axis import read_trace
from submodules.spu_3a_stats import analyze_stream

beats, info = read_trace("out/stats/vectors/post_wb.axis")
rows = analyze_stream(beats, info.width, info.height, auto_ae_en=1)
print(rows[0]["accumulators"])    # n = 4, sum_y = 445
print(rows[0]["stats"])           # ae_mean = 111
print(rows[1]["registers"])       # 0x17 = 15, 即偏置 −1
```

- `compute_frame_stats(beats, width, height, ae_target_lo=96, ae_target_hi=160, prev_ae_delta=0, auto_ae_en=1)` 要求恰好一帧，返回上表中的七个字段。
- `analyze_frame` 参数相同，另带输入偏置、累加器、帧号和寄存器值。`analyze_stream` 返回按帧排列的列表，各帧自动传递偏置。回放文件中的像素已经过 WB，不再重复乘增益。
- `next_ae_delta` 可单独验证曝光策略。`demo.feedback` 把结果实际用于下一帧 WB，演示闭环。

```powershell
python -B -m submodules.spu_3a_stats.vectors
python -B -m submodules.spu_3a_stats run --in out/stats/vectors/post_wb.axis --out out/stats/vectors/replay.json
python -B -m submodules.spu_3a_stats run --in out/stats/vectors/post_wb.memh --width 4 --height 4 --out out/stats/vectors/from_memh.json
python -B -m submodules.spu_3a_stats.demo
```

[命令行](__main__.py)读取 `.axis` 头或采用 `.memh` 的显式宽高。19 位 `.memh` 一行表示一次传输。使用 `--snoop` 时读取 22 位逐拍文件，只在 `TVALID && TREADY` 时接收数据，并检查停顿期间的稳定性及帧完成脉冲。可选 `--ae-target-lo`、`--ae-target-hi`、`--prev-ae-delta`、`--auto-ae-en`。

## 5. 验证边界

在 `src/software/` 使用 `python -m unittest discover -s submodules/spu_3a_stats/tests -t . -v` 运行[软件测试](tests/)。测试包括 4×4 和 1020×1020 全黑全白、非方形帧、全部 65,536 种 RGB565 输入、目标区间边界、偏置上下限、分屏、跨帧反馈、格式错误和握手回放。位复制后恰好 15 的亮度不可达，因此实际像素检查 14、16，比较器单独遍历 0～255。

在仓库根目录运行 `python src/hardware/03_dv/spu/quality.py`，生成[带随机等待的输入](timing_vectors.py)和对应寄存器预期。软件按完整帧给出结果。[硬件平台](../../../hardware/03_dv/spu/spu_3a_stats/README.md)独立验证复位、`opu_frame_done` 后第 56 拍接收一次 `stats_done` 和下一帧的偏置生效时刻。真实常开域寄存器的锁存仍需系统联调。

## 6. 单样本贡献表与黑白比例序列

在仓库根目录运行 `python src/hardware/03_dv/spu/spu_3a_stats/run.py --sweep`，生成下述参考数据并运行仿真。以下 `out/` 路径相对于 `src/software/`。

[扩展向量生成器](sweep_vectors.py)让每个 RGB565 码在 4 × 4 参考帧中只贡献一个有效样本。`analyze_frame` 算出的四个总和此时就是该点的 Y、R、G、B，过亮与过暗计数各占一位。`out/stats_rtl/sweep/replay_sample.memh` 以 16 位颜色为地址，每行 34 位无符号数据，从高到低依次为 4 个 8 位值和 2 个分类位。仿真端用 32 位整数累计，再与 RTL 的 18 位计数和 28 位总和比较。

黑白序列以 252、256、260 为样本数 N。白点数 k 从 0 到 N，黑点数为 N−k。生成器额外按整数公式核对四个均值 `255*k // N` 和两个比例码 `min(255, 256*计数 // N)`。例如 260 点里有 259 个白点时，过亮比例码为 255，过暗比例码为 0。N 取 256 且全部过亮时，原始商 256 必须先饱和再写 8 位输出。[单测](tests/test_sweep_vectors.py)还覆盖贡献表位序、非整数截断和停顿期间的载荷保持。
