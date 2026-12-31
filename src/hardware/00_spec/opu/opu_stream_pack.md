# opu_stream_pack Design Specification

### File List

| File | Description |
| :---- | :---- |
| `src/hardware/00_spec/opu/opu_stream_pack.md` | 双路选源、像素拆分、握手与逐拍时序 |
| `src/hardware/00_spec/opu/opu_top.md` | OPU 三个子模块的连接关系 |
| `src/software/submodules/opu_stream_pack/behavior.py` | 双输入选源和串行化逐拍参考模型 |
| `src/hardware/03_dv/opu/opu_stream_pack/` | 双路输入握手与输出的自检平台和逐位比对程序 |
| `src/hardware/01_rtl/opu/opu_stream_pack/opu_stream_pack.v` | 输出像素打包模块 |
| `src/software/submodules/opu_stream_pack/stream_pack.py` | Python 黄金模型 |

### 1\. Functional Description

- 本模块在处理图像和内部测试图案之间选择一路。只有被选中的一路能收到接收许可。即使所选路暂时没有数据，也不会穿插另一路的像素。
- 每次接收一个像素，按配置保留彩色数据或取绿色分量生成灰度值。每拍发送 4 位，用连续 4 拍或 2 拍送完一个像素。
- 两路共用一个像素寄存器和一套拆分电路。帧首标记跟随首像素的第一段，行尾标记跟随行末像素的最后一段。下级负责行计数、帧完成事件、引脚寄存和输出使能请求。

### 2\. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| 无可覆盖参数 | — | 两路 16 位输入共用 1 个像素槽，单路 4 位输出，选源不增加流水级 |

#### 2.2 Interface Signals

方向以本模块为准。全部信号属于同一时钟域。

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | 工作时钟 `clk_opp`，上升沿采样 |
| `rst_n` | input | 1 | 低电平屏蔽握手和输出，上升沿同步清状态 |
| `run` | input | 1 | 片级运行许可 `isp_active && !scan_en`，低电平停用 |
| `cfg_opu_test_pat` | input | 1 | `SYS_CTRL[6]`，地址 `0x00`，0 选正常图像，1 选测试图案 |
| `cfg_fmt_gray8` | input | 1 | `SYS_CTRL[1]`，地址 `0x00`，0 为 RGB565，1 为 Gray8 |
| `cfg_nibble_lsb_first` | input | 1 | `CAM_IF_CFG[4]`，地址 `0x02`，0 为高 4 位先出，1 为低 4 位先出 |
| `s_axis_tdata` | input | 16 | 来自 `spu_sharpen_fx` 的 RGB565 像素 |
| `s_axis_tvalid` | input | 1 | 正常源提供有效像素 |
| `s_axis_tready` | output | 1 | 正常源被选中且槽可用 |
| `s_axis_tuser` | input | 2 | `[1]` 分屏原图标记 LEFT_RAW，`[0]` 帧首 SOF |
| `s_axis_tlast` | input | 1 | 行尾 EOL |
| `pat_axis_tdata` | input | 16 | 来自 `opu_test_pat` 的 RGB565 像素，灰阶仍用 16 位传输 |
| `pat_axis_tvalid` | input | 1 | 测试源提供有效像素 |
| `pat_axis_tready` | output | 1 | 测试源被选中且槽可用，同时返回发生器并供 3A 旁听 |
| `pat_axis_tuser` | input | 2 | `[1]=0`，`[0]` 为测试帧 SOF |
| `pat_axis_tlast` | input | 1 | 测试行 EOL |
| `nib_data` | output | 4 | 当前发送的 4 位数据 |
| `nib_valid` | output | 1 | 当前段有效，下级在本上升沿采样 |
| `nib_sof` | output | 1 | 帧首像素第一段有效 |
| `nib_eol` | output | 1 | 行尾像素最后一段有效 |

三项配置均取自 CRU，复位值均为 0。软件仅可在系统进入 `SLEEP` 后修改，运行期间须保持稳定，包含像素末段发完前及帧间消隐期间。无需新增配置寄存器。不支持运行中切源或改格式。

### 3\. Input Data Layout

正常源 `s_axis_*` 和测试源 `pat_axis_*` 皆为项目的 AXI4-Stream 视频子集。两路输入的载荷布局相同。

```text
*_tdata    [15:11] R5    [10:5] G6    [4:0] B5
*_tuser    [1] LEFT_RAW  [0] SOF
*_tlast    [0] EOL
```

各路仅在其自身 `tvalid && tready` 成立的上升沿交付像素及其 SOF、EOL。运行中若有效但未就绪，上游必须保持有效、数据和标记，直至握手或复位。LEFT_RAW 不参与打包，也不向外传递。SOF 与 EOL 可同属一个像素。

| `cfg_opu_test_pat` | 装入槽的来源 | `s_axis_tready` | `pat_axis_tready` |
| :---- | :---- | :---- | :---- |
| 0 | `s_axis_*` | `slot_ready` | 0 |
| 1 | `pat_axis_*` | 0 | `slot_ready` |

两个就绪信号禁止同时为 1。复位或停用时二者均为 0。禁止把两路的有效信号直接相或。片级在测试期间还应暂停外部进流，以免未选中的正常路径积压数据。

### 4\. Output Data Layout

令 `W` 为已握手并存入槽的 16 位字，`G = W[10:5]`，`Y = {G[5:0], G[5:4]}`。灰度值由绿色分量的高两位补入低两位得到，范围为 0 至 255。低位先出只反转各段顺序，每段内部位序不变。

| 格式 | 低位先出 | 第 0 段 | 第 1 段 | 第 2 段 | 第 3 段 | 输入 `0xABCD` 的输出（十六进制） |
| :---- | :---- | :---- | :---- | :---- | :---- | :---- |
| RGB565 | 0 | `W[15:12]` | `W[11:8]` | `W[7:4]` | `W[3:0]` | A B C D |
| RGB565 | 1 | `W[3:0]` | `W[7:4]` | `W[11:8]` | `W[15:12]` | D C B A |
| Gray8 | 0 | `Y[7:4]` | `Y[3:0]` | — | — | 7 9 |
| Gray8 | 1 | `Y[3:0]` | `Y[7:4]` | — | — | 9 7 |

例中 `G = 01_1110₂`，补位后 `Y = 0111_1001₂ = 0x79`。每个有效段都由 `opu_sync_ctrl` 直接采样，无 `nib_ready`。空闲或停用时，四个 `nib_*` 输出均为 0。

### 5\. Computation Process

```text
                      opu_stream_pack
s_axis_*   ──┐
             ├──► 二选一 ──► S0 像素槽 ──► 取 4 位、标记首末段 ──► opu_sync_ctrl
pat_axis_* ──┘       ▲            │             ▲
                     │            └─► full, i ──┘
cfg_opu_test_pat ────┴──► 就绪分配 ◄── 空槽或当前段为末段
                         │       │
              s_axis_tready     pat_axis_tready
```

#### 5.1 组合选源和 S0 像素槽

选源电路位于本模块内部。数据、SOF、EOL 与有效位使用同一选择信号。`slot_ready` 只依赖运行许可、槽占用位和末段条件，不依赖上游 valid。每像素段数 `P` 在 RGB565 下为 4，在 Gray8 下为 2。RTL 直接用两位常数 `last_i=3` 或 `1` 比较，避免用两位变量存储数值 4。

```text
active          = rst_n && run
test            = cfg_opu_test_pat
last_i          = cfg_fmt_gray8 ? 2'd1 : 2'd3
slot_ready      = active && (!full || i == last_i)
s_axis_tready   = slot_ready && !test
pat_axis_tready = slot_ready &&  test
take_spu        = s_axis_tvalid   && s_axis_tready
take_pat        = pat_axis_tvalid && pat_axis_tready
accept          = take_spu || take_pat
selected        = test ? {pat_axis_tdata, pat_axis_tuser[0], pat_axis_tlast}
                       : {s_axis_tdata,   s_axis_tuser[0],   s_axis_tlast}
```

槽内寄存 `{W, saved_sof, saved_eol}` 共 18 位、`full` 1 位、`i` 2 位，共 21 位状态。两路不各自缓存。每个上升沿按下表从上到下匹配第一条成立的条件。

| 上升沿条件 | 边沿后状态 |
| :---- | :---- |
| `!active` | 清空槽、像素、标记与段号。取消未发段，恢复后从新握手开始 |
| `accept` | 装入 `selected`，置 `full=1`、`i=0` |
| `full && i < last_i` | 保持槽内容，段号加 1 |
| 其余 | 末段已送完或原本为空，置 `full=0`、`i=0` |

#### 5.2 组合拆分和标记对齐

```text
nib_valid = active && full
nib_sof   = nib_valid && saved_sof && i == 0
nib_eol   = nib_valid && saved_eol && i == last_i
```

`nib_valid=1` 时按第 4 节选取槽中第 `i` 段，其他拍 `nib_data=0`。只需固定位切片、拼接和多路选择器，无乘除法器。SOF 和 EOL 按发送次序生成，低位先发也保持首段 SOF、末段 EOL。所有输出取自沿前状态，末段与下一像素握手同拍时，不允许新数据或新标志穿透。

连续运行时，若上升沿 `n` 接收像素，下级在 `n+1` 至 `n+P` 采样各段。上升沿 `n+P` 可同时接收下一像素，两个像素之间无强制空拍。下级再寄存一拍，外部接收端在 `n+2` 至 `n+P+1` 采样对应引脚数据。

持续吞吐上限为每 4 拍 1 个彩色像素或每 2 拍 1 个灰度像素。本级无行缓存或帧缓存。上游突发须遵守反压，无法暂停的输入源需由系统保证速率和缓冲余量。

#### 5.3 选源与末段重装验收

测试模式，默认 RGB565 位序，正常源持续提供 `0x1234`，测试源第一点为 `0xFFE0` 且带 SOF，第二点为 `0x07FF`。下表为独立端口激励。整段期间 `s_axis_tready=0`。

| 上升沿 | 测试源提供 | `pat_axis_tready` | 下级采样数据 | `nib_sof` |
| :---- | :---- | ----: | :---- | ----: |
| 0 | 无效 | 1 | 无效 | 0 |
| 1 | FFE0 | 1 | 无效 | 0 |
| 2 | 07FF | 0 | F | 1 |
| 3 | 07FF | 0 | F | 0 |
| 4 | 07FF | 0 | E | 0 |
| 5 | 07FF | 1 | 0 | 0 |
| 6 | 无效 | 0 | 0 | 0 |

沿 0 不能接收正常源，沿 5 发出旧字末段且装入新字，沿 6 发出新字首段。正常模式需反向验证同一组互斥条件。

---
