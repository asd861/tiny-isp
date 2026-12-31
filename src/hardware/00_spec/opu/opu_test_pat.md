# opu_test_pat Design Specification

### File List

| File | Description |
| :---- | :---- |
| `src/hardware/00_spec/opu/opu_test_pat.md` | 图案、接口与逐拍行为 |
| `src/software/submodules/opu_test_pat/behavior.py` | 逐拍参考模型 |
| `src/hardware/01_rtl/opu/opu_test_pat/opu_test_pat.v` | 测试图像发生器 |
| `src/software/submodules/opu_test_pat/test_pat.py` | Python 参考模型 |
| `src/hardware/03_dv/opu/opu_test_pat/tb_opu_test_pat.sv` | 自检测试平台 |
| `src/hardware/03_dv/opu/opu_test_pat/compare_golden.py` | 逐拍模型比对脚本 |

### 1\. Functional Description

测试模式下，芯片自行逐行生成一幅已知图案。彩色模式从左到右显示八种颜色，灰度模式从白到黑逐级变暗。每行重复相同的条带，最小宽度只能显示其中四条。

像素打包器从测试图案和正常图像中选择一路。两路共用后续的像素打包、同步和引脚输出电路。这样即使没有摄像头，也能检查输出的颜色、位序、行长和帧长。图案正确只能说明这条测试路径在所测条件下正常，摄像头和上游图像处理仍需单独验证。

### 2\. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| 无 | — | 无需实例化参数。条带数固定为 8，连续两帧之间预留 96 个输出空拍 |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | 接 OPU 域的 `clk_opp`，所有状态在上升沿更新，模块内不门控时钟 |
| `rst_n` | input | 1 | 低有效同步复位，低电平期间禁止握手 |
| `run` | input | 1 | 片级控制提供的运行许可，等于 `isp_active && !scan_en` |
| `cfg_opu_test_pat` | input | 1 | `SYS_CTRL[6]`，1 选择测试源，0 选择正常图像 |
| `cfg_frame_w_div4` | input | 8 | `FRAME_W_DIV4`，帧宽除以 4，默认 `0x28` |
| `cfg_frame_h_div4` | input | 8 | `FRAME_H_DIV4`，帧高除以 4，默认 `0x1E` |
| `cfg_fmt_gray8` | input | 1 | `SYS_CTRL[1]`，0 彩条，1 灰阶 |
| `cfg_force_sleep` | input | 1 | `SYS_CTRL[4]`，1 禁止启动下一帧 |
| `m_axis_tdata` | output | 16 | 当前像素的 RGB565 编码 |
| `m_axis_tvalid` | output | 1 | 当前像素及标记有效 |
| `m_axis_tready` | input | 1 | 接 `opu_stream_pack.pat_axis_tready`，打包器仅向选中源返回接收许可 |
| `m_axis_tuser` | output | 2 | `[1]` 原图区标志固定为 0，`[0]` 为帧首标志 |
| `m_axis_tlast` | output | 1 | 行尾标志 |

### 3\. Input Data Layout

本模块无输入像素流。控制寄存器单元提供同一时钟域下的配置值。测试模式、宽高和格式只在 `SLEEP` 修改，运行期间保持不变。休眠请求可以在运行期间改变。

```text
0x00 SYS_CTRL      [6] cfg_opu_test_pat   [4] cfg_force_sleep   [1] cfg_fmt_gray8
0x04 FRAME_W_DIV4  [7:0] cfg_frame_w_div4  -> W = {cfg_frame_w_div4, 2'b00}
0x05 FRAME_H_DIV4  [7:0] cfg_frame_h_div4  -> H = {cfg_frame_h_div4, 2'b00}
```

宽高配置均为无符号数，合法值为 1 至 255。实际尺寸为 4 至 1020，步长 4，默认 160 × 120。任一配置为 0 时禁止产生测试流。

### 4\. Output Data Layout

```text
m_axis_tdata   [15:11] R5  [10:5] G6  [4:0] B5
m_axis_tuser   [1] LEFT_RAW = 0       [0] SOF = (x == 0 && y == 0)
m_axis_tlast   EOL = (x == W - 1)
```

以上布局用于有效拍。左上角为 `(0,0)`，逐行从左向右、从上向下传输。每个上升沿若 `fire = m_axis_tvalid && m_axis_tready` 成立，打包器接收一个像素。整帧恰有 `W × H` 次握手，帧首标志随第一个像素传送一次，行尾标志随每行最后一个像素传送一次。无效拍数据和标记均置零。

本模块始终提供 16 位像素。打包器在 Gray8 模式下从 `G6` 生成 `Y8 = {G6[5:0], G6[5:4]}`，并负责外部半字节顺序。

OPU 顶层只例化和连线。测试源与打包器直接相连，四个观察输出直接取自这组连线，无寄存、无握手反馈。

| 测试源端口 | 方向 | 打包器端口 | OPU 顶层观察输出 |
| :---- | :---- | :---- | :---- |
| `m_axis_tdata` | → | `pat_axis_tdata` | — |
| `m_axis_tvalid` | → | `pat_axis_tvalid` | `pat_valid` |
| `m_axis_tready` | ← | `pat_axis_tready` | `pat_ready` |
| `m_axis_tuser[1:0]` | → | `pat_axis_tuser[1:0]` | `pat_sof` 取第 0 位 |
| `m_axis_tlast` | → | `pat_axis_tlast` | `pat_eol` |

片级顶层仅在 `pat_valid && pat_ready` 时采纳观察到的帧首和行尾，负责适配测试帧事件、3A 统计与休眠控制。标记在受阻期间可能保持多拍。测试源不产生 `stats_done` 或引脚侧帧完成信号。

### 5\. Computation Process

```text
 S0  状态寄存器与组合输出
 [col, row, started] ─┬─► col、帧宽、格式 ───────► 分界点比较、图案译码 ─► tdata
          ▲           ├─► col、row、帧宽 ────────► 帧首和行尾判断 ──────► tuser,tlast
          │           └─► col、started、控制输入 ─► 有效条件 ───────────► tvalid
          └── 下一状态选择 ◄── 行尾、末行、等待、运行许可、tvalid、tready

 测试像素 m_axis_* ──► pat_axis_* ─┐
                                   ├─► opu_stream_pack 内选路、打包 ─► opu_sync_ctrl
 SPU 正常像素 ───────► s_axis_* ───┘
```

#### 5.1 单级微架构与状态编码

S0 由沿前状态直接给出像素和有效标记，上升沿提交状态更新。无额外输出流水级。三个无符号寄存器在复位时均清零。

| 寄存器 | 位数 | 用途 |
| :---- | ----: | :---- |
| `col` | 10 | 送像素时为列号 `x`，帧间复用其递增器计时 |
| `row` | 10 | 行号 `y`，帧间为 0 |
| `started` | 1 | 本帧首像素已声明有效，且末像素尚未被接收 |

状态共 **21 位**，比独立使用 7 位帧间倒计数器的 28 位实现少 7 个状态位。图案和配置均不另存，等待状态由现有寄存器组合译码。面积还包括组合逻辑，实际单元面积以综合结果为准。

| 逻辑状态 | 编码 | 对应参考模型 |
| :---- | :---- | :---- |
| 待开帧 | `!started && col == 0` | `x=y=gap=0`，可以声明首像素 |
| 送帧 | `started` | `x=col, y=row, gap=0`，含首像素受阻 |
| 帧间等待 | `!started && col != 0` | `x=y=0, gap=1024−col`，其中 `gap` 仅用于说明等价关系 |

复用两个 10 位加一器，令 `col_inc`、`row_inc` 分别为列、行寄存器加一的低 10 位。有效像素的行尾判据为 `col_inc == W`，末行判据为 `row_inc == H`。最大有效坐标为 1019，只有在帧间等待结束时才使用列计数器的自然回绕。

#### 5.2 有效条件和仲裁

```text
active = rst_n && run && cfg_opu_test_pat && (W != 0) && (H != 0)
waiting = !started && (col != 0)
m_axis_tvalid = active && !waiting && (started || !cfg_force_sleep)
fire = m_axis_tvalid && m_axis_tready
```

`active=0` 优先级最高，立即禁止握手，在该上升沿清零全部状态。恢复运行时从左上角开始。正常模式下测试源始终无效。测试模式下，打包器将正常源的接收许可置零。测试源的有效信号独立于接收许可。

当本帧首像素第一次在上升沿声明有效时，即使下游未接收也置 `started=1`。保持至整帧最后一次握手。只要 `active=1`，有效但未握手时保持有效、坐标、像素和标记不变。此时即使收到休眠请求也要送完整帧。若帧尚未声明且请求为高，保持无效，等请求解除且帧间等待结束后再开始。片级控制需保持运行许可直到输出排空。

#### 5.3 条带与像素生成

条带索引的数学定义为 `i = floor(8 × x / W)`，从 0 到 7。令 `q = cfg_frame_w_div4`，则 `W = 4 × q`。因此第 `k` 条分界线的跨越条件等价于 `2 × x ≥ k × q`。硬件采用固定移位布线、两次加法、一次减法、七个并行比较和组合编码，不使用乘除法器。

先将 `q` 和 `col` 零扩展到 11 位再移位。以下分界值及比较量均为 11 位无符号数。最大中间值 `q << 3` 为 2040，列寄存器在帧间的移位值最大为 2046，均能容纳。

```text
b1 = q           b2 = q << 1       b3 = b2 + q
b4 = q << 2      b5 = b4 + q       b6 = b3 << 1      b7 = (q << 3) - q
h[k] = ((col << 1) >= b[k])   k = 1…7
i[2] = h[4]
i[1] = (h[2] && !h[4]) || h[6]
i[0] = (h[1] && !h[2]) || (h[3] && !h[4]) || (h[5] && !h[6]) || h[7]
```

宽度为 4 时索引依次为 0、2、4、6，宽度为 160 时每条占 20 列。彩条的红、绿、蓝各通道分别将 `i[1]`、`i[2]`、`i[0]` 取反后复制到该通道的所有位。

彩条的绿色分量只有两个取值。为覆盖中间灰阶，灰度测试采用 `G6 = 63 − 9 × i`。将三位索引逐位取反后得到 `u = 7 − i`，再拼接 `G6 = {u,u}`、`R5 = B5 = G6[5:1]` 即得到相同结果。两种图案均由组合布线产生，无需存储表。下表中的 16 位字和 8 位码均为十六进制，末列为打包器应恢复的码值。

| i | 彩条 | 彩条 RGB565 | 灰阶 G6（十进制） | 灰阶 RGB565 | Gray8 |
| :---- | :---- | :---- | :---- | :---- | :---- |
| 0 | 白 | FFFF | 63 | FFFF | FF |
| 1 | 黄 | FFE0 | 54 | DEDB | DB |
| 2 | 青 | 07FF | 45 | B5B6 | B6 |
| 3 | 绿 | 07E0 | 36 | 9492 | 92 |
| 4 | 品红 | F81F | 27 | 6B6D | 6D |
| 5 | 红 | F800 | 18 | 4A49 | 49 |
| 6 | 蓝 | 001F | 9 | 2124 | 24 |
| 7 | 黑 | 0000 | 0 | 0000 | 00 |

#### 5.4 状态更新与帧间等待

每像素输出拍数 `P` 在 RGB565 下为 4，在 Gray8 下为 2。每个上升沿依次匹配下表，执行首个成立条件。表中 `保持` 指沿前寄存器值。

| 条件 | 下一拍 `col` | 下一拍 `row` | 下一拍 `started` |
| :---- | :---- | :---- | :---- |
| `!active` | 0 | 0 | 0 |
| `waiting` | `col_inc` | 0 | 0 |
| `!m_axis_tvalid`，休眠请求阻止开帧 | 0 | 0 | 0 |
| 有效且 `!m_axis_tready` | 保持 | 保持 | 1 |
| 握手且非行尾 | `col_inc` | 保持 | 1 |
| 握手且为行尾，但未到末行 | 0 | `row_inc` | 1 |
| 末行行尾握手 | RGB565 取 925，Gray8 取 927 | 0 | 0 |

相邻行间无主动空拍。末像素握手后装载的常数等于 `1024 − (P + 95)`。等待期间每拍递增一次，不受接收许可或休眠请求影响。列值从 1023 回绕到 0 时等待结束。若此时休眠请求仍为高，停在待开帧状态。

设最后一个像素在第 `n` 个上升沿被接收。从 `n+1` 到 `n+P+95` 均无效。若无休眠请求和下游阻塞，下帧首像素在 `n+P+96` 握手，即 RGB565 为 `n+100`，Gray8 为 `n+98`。其中 `P` 拍用于串行发送最后一个像素。前后两帧经相同的固定输出延迟后，引脚处恰有 96 拍 `out_valid=0`。

---
