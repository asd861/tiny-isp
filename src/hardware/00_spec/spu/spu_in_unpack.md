# `spu_in_unpack` Design Specification

> **模块级验证** · SPU Stage 0 · `PD_ISP` · 已实现 Python Golden、RTL 和 Icarus 单元仿真，已与 `spu_blc_dpc` 做两级联调。尚未接入芯片顶层。
>
> **目标**　两路输入共用一级输出寄存器，无乘法器、无行缓存。下游持续就绪时，从收齐像素到交付相隔 1 拍。摄像头路径最快每拍接收 1 个像素（`II = 1`）。直连路径受 4 位引脚限制，彩色、灰度分别需要 4、2 个有效拍。
>
> **评审范围**　输入格式与标记依据[总体架构 §1.2、§3.2](../../../full_info.md)、[寄存器表 §1.3、§2](../../../../docs/register_map.md)和[公共协议 D1～D3、D7](../../../software/general/spec.md)。§5 的暂存容量、异常停收与恢复是本稿的设计选择，需与顶层一起确认。

### File List

| File | Description |
| :--- | :--- |
| [`spu_in_unpack.v`](../../01_rtl/spu/spu_in_unpack/spu_in_unpack.v) | 选路、拼接、计数、标记、握手和故障保护 |
| [`tb_spu_in_unpack.sv`](../../03_dv/spu/spu_in_unpack/tb_spu_in_unpack.sv) · [仿真说明](../../03_dv/spu/spu_in_unpack/README.md) | 逐拍驱动引脚或摄像头流，核对每个 19 位输出字 |
| [协议与复位](../../03_dv/spu/spu_in_unpack/tb_unpack_protocol.sv) · [两级联调](../../03_dv/spu/spu_in_unpack/tb_unpack_blc.sv) | 异常停收、跨帧切换及下游窗口与背压测试 |
| [`in_unpack.py`](../../../software/submodules/spu_in_unpack/in_unpack.py) · [软件接口](../../../software/submodules/spu_in_unpack/spec.md) | Python Golden 及命令行用法 |
| [`vectors.py`](../../../software/submodules/spu_in_unpack/vectors.py) · [RTL 对照向量](../../../software/submodules/spu_in_unpack/rtl_vectors.py) · [软件测试](../../../software/submodules/spu_in_unpack/tests/) | 4 × 4 向量、位序、极值、异常流、视频和后级衔接 |
| [寄存器](../cru/csr/reglist/reglist.md) · [摄像头前端草案](../../../software/submodules/otu_dvp_rx/spec.md) · [下游黑电平与坏点校正](spu_blc_dpc.md) | 帧配置何时生效、输入来源和输出接收条件 |

### 1. Functional Description

这个模块把两种来源的画面整理成同一种像素流，交给后面的图像处理模块。

1. **把像素拼完整。** 外部主机每次送来 4 位。彩色像素要收四次，灰度像素要收两次。中间停一拍时，已经收到的部分会保留下来。摄像头前端送来的像素已经完整，可以直接使用。
2. **标出画面位置。** 每收齐并存下一个像素，就向右走一列。走到行尾再换行。这样后面的模块能识别一帧的第一个像素和每行的最后一个像素。
3. **标出原图区域。** 开启左右分屏时，给分割线左侧的每个像素加上“保留原图”的标记。后面的模块根据标记决定是否处理该像素。

### 2. Parameters and Interface Signals

#### 2.1 Parameters

以下是设计固定值，用于核对位宽。主机可以修改的配置列在 §2.2。

| Parameter | Default Value | Description |
| :--- | :---: | :--- |
| `NIBBLE_W` | 4 | 直连每个有效拍收到一个半字节（nibble） |
| `DATA_W` | 16 | 内部一个 RGB565 像素的位数 |
| `USER_W` | 2 | 原图、帧首两个标记 |
| `COORD_W` | 10 | 列号和行号各自的位数 |
| `BOUND_W` | 9 | 以像素计的分屏边界位数 |
| `OUT_DEPTH` | 1 | 暂存一个完整像素及其标记。另有最多 12 位用于拼接下一个像素 |

#### 2.2 Interface Signals

方向以本模块为参照。所有数据、计数值和配置码均无符号。配置来自 CRU，表中的默认值为寄存器复位值。

| Signal | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `clk` | input | 1 | ISP 域门控后的 `clk_opp`，上升沿采样 |
| `rst_n` | input | 1 | 低有效，接 `rst_isp_n` |
| `cfg_ov_mode` | input | 1 | `0x00 SYS_CTRL[0]`，默认 0 选直连，1 选 OTU |
| `cfg_fmt_gray8` | input | 1 | `0x00 SYS_CTRL[1]`，默认 0 为 RGB565，1 为 Gray8。本级仅直连使用 |
| `cfg_href_pol` | input | 1 | `0x02 CAM_IF_CFG[2]`，默认 0 高有效，1 低有效 |
| `cfg_vsync_pol` | input | 1 | `0x02 CAM_IF_CFG[3]`，默认 0 高有效，1 低有效 |
| `cfg_nibble_lsb_first` | input | 1 | `0x02 CAM_IF_CFG[4]`，默认 0 高半字节先到，1 低半字节先到 |
| `cfg_frame_w_div4` | input | 8 | `0x04 FRAME_W_DIV4`，默认 `0x28`，宽 160 像素 |
| `cfg_frame_h_div4` | input | 8 | `0x05 FRAME_H_DIV4`，默认 `0x1E`，高 120 行 |
| `cfg_split_demo_en` | input | 1 | `0x06 ISP_EN[5]` 前台值，默认 0 关闭分屏 |
| `cfg_split_x` | input | 8 | `0x07 SPLIT_X` 前台值，默认 `0x28`，开启后分界在第 80 列，列号从 0 起 |
| `direct_pix_in` | input | 4 | CRU 路由的 `ui_in[3:0]` |
| `href` | input | 1 | 来自 `ui_in[4]`，直连数据有效电平 |
| `vsync` | input | 1 | 来自 `ui_in[5]`，直连帧同步电平 |
| `otu_axis_tdata` | input | 16 | 摄像头前端 `otu_dvp_rx` 已拼好的 RGB565 |
| `otu_axis_tvalid` | input | 1 | OTU 有待交付像素 |
| `otu_axis_tready` | output | 1 | 本级能接收 OTU 像素 |
| `otu_axis_tuser` | input | 2 | `[0]` 帧首，`[1]` 上游约定为 0，本级忽略 |
| `otu_axis_tlast` | input | 1 | 输入行尾 |
| `m_axis_tdata` | output | 16 | 统一输出 RGB565 |
| `m_axis_tvalid` | output | 1 | 输出寄存器中有完整像素 |
| `m_axis_tready` | input | 1 | `spu_blc_dpc` 可以接收这个像素 |
| `m_axis_tuser` | output | 2 | `[1] LEFT_RAW` 保留原图，`[0] SOF` 帧首 |
| `m_axis_tlast` | output | 1 | `EOL` 行尾 |

### 3. Input Data Layout

#### 3.1 直连引脚 · `cfg_ov_mode = 0`

本稿约定 CRU 将同步的三组输入按同一拍对齐，`href` 和 `vsync` 保留引脚极性。每个 `clk` 上升沿取一次样。本级分别计算 `H = href XOR cfg_href_pol`、`V = vsync XOR cfg_vsync_pol`。极性只转换一次。直连忽略 `pclk_en` 和 `pclk_pol`，没有可让外部主机暂停的 `ready` 引脚。

```text
V        1   1   0   0   0   0   0   0   0
H        0   0   0   0   1   1   1   0   1
data     -   -   -   -   A   B   C   -   D
                         └─── 一个 RGB565 像素 ─┘
```

- `V` 无效转有效表示新帧。持续多拍只记一次。帧同步期间 `H` 必须无效。两者均无效时，保留当前拼接进度。
- 仅在帧内 `H=1` 且 `V=0` 时收 4 位。行内可以插空拍，行间也可以没有空拍。按已存入的完整像素数判断行尾，`H` 下降沿不触发换行。
- 下表从左到右按有效拍的先后排列。低位先到只颠倒半字节顺序，每个半字节内部位序不变。

| 输入格式 | 高位先到 | 低位先到 |
| :--- | :--- | :--- |
| RGB565 字 `D` | `D[15:12] → D[11:8] → D[7:4] → D[3:0]` | `D[3:0] → D[7:4] → D[11:8] → D[15:12]` |
| Gray8 亮度 `Y` | `Y[7:4] → Y[3:0]` | `Y[3:0] → Y[7:4]` |

```text
D[15:12]      D[11:8]        D[7:4]        D[3:0]
 R[4:1]       R[0] G[5:3]    G[2:0] B[4]    B[3:0]
```

#### 3.2 摄像头输入 · `cfg_ov_mode = 1`

`otu_dvp_rx` 负责摄像头时钟采样、半字节拼接和灰度展开。即使摄像头为 Gray8，本级也直接使用 OTU 的 16 位数据。每个 `otu_axis_tvalid && otu_axis_tready` 为真的上升沿接收一个字。等待握手期间，上游须保持有效信号和完整负载稳定。

```text
otu_axis_tdata    [15:11] R       [10:5] G       [4:0] B
otu_axis_tuser    [1] ignored     [0] SOF
otu_axis_tlast    [0] EOL
```

在接受该字的上升沿，用本级坐标校验输入 SOF 和 EOL。仅校验 `tuser[0]` 和 `tlast`。即使回放文件中有旧的 `tuser[1]`，输出也按本帧的分屏设置重建。

### 4. Output Data Layout

两路输入都按从左到右、从上到下的顺序输出。将 `m_axis_*` 逐项连接到 `spu_blc_dpc.s_axis_*`，`tready` 从下游返回。数据与三个标记一起寄存，一起交付。

```text
19-bit word   [18]   [17]       [16]   [15:11]   [10:5]   [4:0]
              EOL    LEFT_RAW   SOF     R[4:0]    G[5:0]   B[4:0]
              └last  └── tuser ───┘    └──────── tdata ─────────┘
```

- `SOF` 仅标记整帧左上角。`EOL` 标记每行的最后一个像素，最后一行也一样。总线上没有单独的帧尾位。
- `LEFT_RAW` 为 1 时后级保留原图。本级始终输出拼好的 RGB565。帧首可同时标原图，此时 `tuser=2'b11`。
- 只有 `m_axis_tvalid && m_axis_tready` 的上升沿才交付一次。有效但未就绪时，保持 `tvalid=1` 和全部 19 位不变，直到交付或复位。无效拍的负载忽略。
- Golden 的 `.memh` 每行用 5 个十六进制数位记录一个 19 位字，最高补 0。`3ABCD` 可以拆成 `EOL=0`、`LEFT_RAW=1`、`SOF=1` 和 `RGB565=0xABCD`。

### 5. Computation Process

```mermaid
flowchart LR
    PIN["直连 4 位和同步信号"] --> A["S0a 有效拍检测<br/>phase 和 partial"]
    A --> B["S0a 末拍拼接<br/>或灰度展开"]
    OTU["OTU 16 位和标记"] --> C["S0a 握手与标记校验"]
    B --> M["按 ov_mode 二选一"]
    C --> M
    XY["列号和行号"] --> C
    XY --> T["S0b 计算 SOF、EOL、LEFT_RAW"]
    CFG["本帧分屏边界"] --> T
    M --> Q["S0 输出寄存器<br/>19 位负载和 valid"]
    T --> Q
    Q --> D["spu_blc_dpc"]
    D -->|ready| F["计算可用空间 space"]
    Q -->|valid| F
    F -->|space| C
    F -->|space| WE["按模式决定是否写入"]
    B -->|direct_done| WE
    C -->|otu_fire 和 markers_ok| WE
    WE -->|push| Q
    WE -->|push| XY
```

图中 S0a 和 S0b 是同一级的两部分。S0a 准备像素，S0b 用当前坐标算标记。二者在同一个上升沿写入输出寄存器。`phase` 和 `partial` 只保存此前收到的半字节，末拍无需另等一个周期。

#### 5.1 时钟、复位与配置生效

- 低电平异步复位，域级逻辑同步释放。复位优先于所有传输。`otu_axis_tready`、`m_axis_tvalid`、`stream_fault`、`frame_open`、`V_prev`、`phase`、`partial`、行列计数和本地分屏边界均清零。输出无效时允许数据寄存器不复位。复位释放后从完整新帧开始。
- 主机先等待旧帧排空并确认 `SLEEP`，再改模式、格式、`CAM_IF_CFG` 或尺寸。这些字段即时生效，工作时须保持稳定。直连时 `otu_axis_tready=0`，忽略 OTU 数据和标记。选 OTU 时忽略直连引脚，直连拼接状态清零。
- CRU 在同步、纠正极性后的帧同步有效沿产生单拍 `frame_start`。若 `shadow_hold=0`，该沿复制后台配置，下一拍可用新的前台值。与复制同沿的写入留到下一次复制。`SLEEP` 中允许在未保持时复制。该脉冲由 CRU 内部使用，本级不用它直接产生 SOF。
- 顶层保证帧首像素写入前，分屏前台值已生效，并保持至该像素被本级接收。若 OTU 帧首等待握手，等待期间不锁存配置。第一个像素直接使用新值，并在写入时锁存本帧边界（§5.3）。后级同样需要在自己的 SOF 握手时取得对应帧的配置。

#### 5.2 S0a · 直连拼接与摄像头选路

直连用 `frame_open` 区分「等新帧」和「正在收帧」。`V_prev` 保存上一个直连采样沿的 `V`，包括空拍，复位后视前一拍无效。`V && !V_prev` 在等新帧时打开一帧，清零行列和拼接状态。最后一个像素写入时关闭该帧。帧未收满就再次出现有效沿属于错误，见 §5.5。

`phase` 表示当前像素**已经收下**的半字节数。每收到一组非末组数据，就把 `partial` 中已有内容左移 4 位，最新一组放在最低 4 位。设本拍 `n = direct_pix_in[3:0]`。以下表达式右侧均取上升沿前的值。

```text
last_phase = cfg_fmt_gray8 ? 2'd1 : 2'd3
收到非末组时
    partial_next = {partial[7:0], n}
    phase_next   = phase + 2'd1

收到末组时
    RGB565 高位先到   D = {partial[11:0], n}
    RGB565 低位先到   D = {n, partial[3:0], partial[7:4], partial[11:8]}
    Gray8  高位先到   Y = {partial[3:0], n}
    Gray8  低位先到   Y = {n, partial[3:0]}
    pixel = cfg_fmt_gray8 ? {Y[7:3], Y[7:2], Y[7:3]} : D
    partial_next = 12'd0
    phase_next   = 2'd0
```

仅 `phase < last_phase` 时移入非末组。等于末组编号时，直接用旧 `partial` 和当前 `n` 合成完整像素。空拍保持 `phase` 和 `partial`，禁止对空拍补零。Gray8 的亮度已在外部给出，本级只取高位接线，不需要计算亮度或做乘法。

OTU 路径跳过拼接。`pixel = otu_axis_tdata`，仅当握手且 SOF、EOL 都与 §5.3 一致时写入。两条路径使用同一套坐标和输出寄存器。

#### 5.3 S0b · 用写入前的坐标生成标记

`x = col_cnt`、`y = row_cnt` 表示**下一个要写入的像素**所处的位置，复位后为 `(0,0)`。两个尺寸码都非零时，才使用以下尺寸减法。

```text
size_ok       = (cfg_frame_w_div4 != 0) && (cfg_frame_h_div4 != 0)
W             = {cfg_frame_w_div4, 2'b00}
H_rows        = {cfg_frame_h_div4, 2'b00}
x_last        = size_ok ? W      - 10'd1 : 10'd0
y_last        = size_ok ? H_rows - 10'd1 : 10'd0
sof           = (x == 0) && (y == 0)
eol           = (x == x_last)
end_of_frame  = eol && (y == y_last)
new_boundary  = cfg_split_demo_en ? {cfg_split_x, 1'b0} : 9'd0
boundary      = sof ? new_boundary : frame_boundary
is_left_raw   = (x < {1'b0, boundary})
payload       = {eol, is_left_raw, sof, pixel}
```

仅在 `push`（本级成功写入完整像素）时执行下表。`push && sof` 同时把 `new_boundary` 存入 `frame_boundary`。行列在产生标记**之后**推进，输出暂停、单独取走旧字和不完整像素都不会重复计数。

| 当前写入位置 | 写入后的 `(x,y)` | 直连帧状态 |
| :--- | :--- | :--- |
| 行内，`eol=0` | `(x + 10'd1, y)` | 保持打开 |
| 行尾，还有下一行 | `(0, y + 10'd1)` | 保持打开 |
| 末行行尾 | `(0, 0)` | 关闭，等待下一次帧同步。OTU 下一笔应携带 SOF |

`SPLIT_X` 的单位是两个像素。以宽 4、分屏开启、`SPLIT_X=1` 为例，每行第 0、1 列标原图，第 2、3 列交给后级处理。边界为 0 则没有原图区，边界大于等于宽度则整行标原图。最大码 255 对应 510，宽 1020 时第 509 列仍是原图，第 510 列开始处理。

#### 5.4 输出寄存器与背压

**背压**指下游暂时不能接收数据，把 `m_axis_tready` 拉低。`space` 表示当前槽为空，或旧像素能在本沿被取走。`push` 写新字，`out_fire` 交付旧字，二者可以同时发生。

```text
out_valid        = m_axis_tvalid
out_fire         = rst_n && out_valid && m_axis_tready
space            = !out_valid || m_axis_tready
run              = rst_n && size_ok && !stream_fault
otu_axis_tready  = run && cfg_ov_mode && space
otu_fire         = otu_axis_tvalid && otu_axis_tready
markers_ok       = (otu_axis_tuser[0] == sof) && (otu_axis_tlast == eol)
direct_take      = run && !cfg_ov_mode && frame_open && H && !V
direct_done      = direct_take && (phase == last_phase)
push             = cfg_ov_mode ? (otu_fire && markers_ok) : (direct_done && space)
out_valid_next   = rst_n && (push || (out_valid && !out_fire))
```

| `push` | `out_fire` | 上升沿后的输出状态 |
| :---: | :---: | :--- |
| 0 | 0 | 保持原状态，包括被阻塞的旧字 |
| 0 | 1 | 旧字交付，槽变空 |
| 1 | 0 | 原来为空，装入新字 |
| 1 | 1 | 下游取旧字，同沿换成新字，`valid` 仍为 1 |

当第 N 沿 `push=1`，这笔新数据最早在第 N+1 沿交付。最后一个像素同样独立排出，无需下一帧来触发。OTU 连续有数据且下游就绪时可每拍换字。直连的 `H` 空拍与下游背压是两个独立事件，前者只影响拼接，后者只影响完整字的交付和可用空间。

**直连无损条件。** 每次 `direct_done` 都必须满足 `space=1`。旧像素阻塞时，仍可暂存下一像素的前 3 组 RGB565 或前 1 组 Gray8。连续输入时，若第 N 沿刚写一个 RGB565 像素，最迟须在 N+4 沿取走它，Gray8 则是 N+2 沿。更早取走也可以。有输入空拍时以实际收齐沿为准。整机必须验证此条件，平均输入输出速率相等无法保证每次写入都有位置。

#### 5.5 异常保护和恢复 · 本稿方案

`stream_fault` 是本级内部的粘滞故障位，一旦置 1 就保持到复位。仅在所选路径检查协议。上电配置必须在复位释放前有效。下表各项在复位释放后按上升沿检测。

直连输入状态的更新优先级从高到低为 **复位 → 已有故障或本沿异常 → 合法开帧 → 收半字节 → 保持**。例如第一次 V 有效沿与 H 有效重叠时，进入故障状态。输出是否交付旧字由 §5.4 独立决定。

| 触发条件 | 当拍处理 |
| :--- | :--- |
| 任一尺寸码为 0 | 禁止接收和写入，避免零减一。寄存器表已禁止主机写 0 |
| 直连 `H && V`、未开帧就有 `H`（含帧满后多送）、`frame_open && V && !V_prev` | 拒绝错误输入，不拼接新旧帧 |
| 直连 `direct_done && !space` | 新像素无法存入，丢弃该像素，保留正在等待交付的旧字 |
| OTU `otu_fire && !markers_ok` | 这一笔已经与上游握手，丢弃错误字，禁止写入输出寄存器 |

任一项触发都置位 `stream_fault`，清除 `phase`、`partial` 和 `frame_open`，冻结行列和本地分屏边界。此后 `otu_axis_tready=0`，忽略直连输入。输出寄存器仍按 §5.4 排出已有的旧字。故障沿若同时有 `out_fire`，这次交付仍然有效。禁止覆盖被阻塞的字、伪造行尾或仅靠下一个 VSYNC 恢复。

若半行已经交付，`spu_blc_dpc` 可能还在等待该行的右邻。直接续送新帧会把两帧像素放进同一个窗口。恢复时，系统应停止送流、丢弃残帧，通过 `SYS_CTRL[7] soft_rst` 复位 OTU、SPU、OPU 数据通路，保留 CRU 配置，再从新的 VSYNC 或 OTU SOF 启动。复位可撤销尚未交付的字。

**检测边界。** 现有寄存器表未给解包故障分配状态位或中断，本稿未增加引脚、寄存器或自动复位。仿真可观察 `stream_fault`，整机如何发现停流并触发恢复待顶层评审。若流在帧中永久静止，硬件无法区分长空拍和截断。没有后续帧同步或错误标记时不自行超时。Golden 在文件结束时可直接报告空输入或残帧，测试平台应另设超时。

#### 5.6 位宽和上下界

| 对象 | 无符号范围与位宽 | 边界处理 |
| :--- | :--- | :--- |
| `n`、`phase` | 0～15，4 位。RGB565 相位 0～3，Gray8 相位 0～1，寄存器 2 位 | 末组直接清零，避免把 3 加到 4 后再判断 |
| `partial`、`D`、`Y` | 0～4095，12 位。0～65535，16 位。0～255，8 位 | 最多暂存三组，最后一组直接参与拼接。低位先到不改变每组内的比特顺序 |
| RGB565 的 R、G、B | 0～31、0～63、0～31，各 5、6、5 位 | 灰度取高位，`0x00 → 0x0000`，`0xFF → 0xFFFF`。无带符号运算或饱和加减 |
| 尺寸码及尺寸 | 码 1～255，8 位。宽高 4～1020，10 位 | 低端拼两个 0 扩成 10 位，避免在 8 位内移位丢掉高位 |
| `x`、`y` | 0～1019，各 10 位 | 只在未到末列或末行时递增，到边界显式归零 |
| 分屏码及边界 | 码 0～255，8 位。边界 0～510，9 位 | 低端拼一个 0，再从高端补 0 到 10 位比较，严格使用小于号 |
| 测试平台计数 | 每帧 16～1,040,400 像素，20 位。最大帧 RGB565 有效拍 4,161,600，22 位，Gray8 有效拍 2,080,800，21 位 | 帧内总数只用于验算。RTL 用末行末列判断，省去乘法器。含空拍或跨帧的仿真计数用 64 位 |

超出端口位宽的整数由 Golden 和测试平台在驱动前拒绝，例如半字节 `-1` 或 `16`。送到 4 位端口后高位已经丢失，RTL 无法追溯原值。可检测的同步错误和非法尺寸码按 §5.5 处理。

#### 5.7 顶层集成条件

- [总体架构](../../../full_info.md)要求下一帧 `cam_vsync` 有效沿比上一帧最后一个半字节的采样沿晚至少 96 个 `clk_opp` 周期，供流水线排空和 3A 计算。由视频源满足，整机仿真检查。本级不插入消隐。软件的短间隔样例可用于单元测试，不能据此验收整机帧间隔。
- 按[低功耗方案](../../../../docs/low_power.md)，直连时 OTU 可断电，顶层负责跨域隔离。摄像头巡检期间 SPU 可断电，OTU 巡检不能依赖本级返回 `ready`。唤醒后顶层应从完整新帧开始转交数据。直连工作中不得因输出等待而停掉接收引脚的时钟。
- 评审时核对 CRU 到本级的数据与同步电平延迟、极性处理位置、前台配置建立时间，以及 OTU 和下游可承受的最长暂停。`otu_axis_tready` 只约束片内发送端，摄像头引脚侧的持续采集能力由 OTU 验证。

---

### Appendix A. Verification

#### A.1 跟着 4 × 4 向量看第一个像素

从 `src/software/` 执行 `python -m submodules.spu_in_unpack.vectors`，读取 `out/unpack/vectors/`。配置为宽高码都等于 1、`split_demo_en=1`、`split_x=1`、同步信号高有效。`.nib` 去掉注释后从第 0 拍开始，每行是数据、HREF、VSYNC。下表用 `rgb565_msb.nib`，假设复位已释放，下游一直就绪。

| 采样沿 | V | H | 有效数据 | 沿后 `phase` | 沿后 `partial` | 本沿动作 |
| ---: | :---: | :---: | :---: | ---: | :---: | :--- |
| 0 | 1 | 0 | — | 0 | `000` | 打开新帧，列、行都是 0 |
| 1 | 1 | 0 | — | 0 | `000` | V 持续有效，只开一次帧 |
| 2～3 | 0 | 0 | — | 0 | `000` | 等待数据 |
| 4 | 0 | 1 | `A` | 1 | `00A` | 已收一组 |
| 5 | 0 | 1 | `B` | 2 | `0AB` | 已收两组 |
| 6 | 0 | 1 | `C` | 3 | `ABC` | 还差一组 |
| 7 | 0 | 0 | — | 3 | `ABC` | 空拍，已有内容保持 |
| 8 | 0 | 1 | `D` | 0 | `000` | 写入 `3ABCD`，列号从 0 变 1 |
| 9 | 0 | 1 | `0` | 1 | `000` | 下游取走 `3ABCD`，同时开始收第二个像素 |

`partial=000` 既可能表示尚未收数据，也可能表示收到了 0。判断进度要看 `phase`。如果第 9～15 沿下游暂停，第 16 沿恢复，则第 16 沿恰好可以交付 `3ABCD` 并换入 `20000`。若第 16 沿仍未就绪，必须触发 §5.5 的直连溢出保护。

#### A.2 参考文件与手算

| 输入文件 | 期望文件 | 首行四个 19 位字 | 首行写入沿（直连） |
| :--- | :--- | :--- | :--- |
| `rgb565_msb.nib` 或 `rgb565_lsb.nib` | `rgb565_expected.memh` | `3ABCD 20000 0FFFF 41234` | 8、16、20、24 |
| `gray8_msb.nib` 或 `gray8_lsb.nib` | `gray8_expected.memh` | `3AD55 20000 0FFFF 41082` | 5、8、11、16 |
| `otu_input.memh`（同名 `.axis` 可查坐标） | `rgb565_expected.memh` | `3ABCD 20000 0FFFF 41234` | 由输入握手决定 |

- RGB565 低位先到时依次收到 `D、C、B、A`，仍应拼出 `0xABCD`。OTU 首字为 `1ABCD`，本级补上原图标记得到 `3ABCD`。
- Gray8 的 `0xAB` 等于十进制 171。红蓝各取高 5 位得到 21，绿取高 6 位得到 42。`(21 << 11) + (42 << 5) + 21 = 0xAD55`。第一个像素再带两个标记，得到 `3AD55`。
- 视频复查可用[演示生成命令](../../../software/submodules/spu_in_unpack/spec.md)和 `out/unpack/sunset_ball/`。关闭分屏，分别用 `pins_in_rgb565.nib`、`pins_in_gray8.nib` 对照 `stage0_in_unpack_rgb565.memh`、`stage0_in_unpack_gray8.memh`。默认各保存前两帧，共 38,400 个像素。彩色模式第 80～84 拍为 `2、9、空、2、B`。第 82 拍保留 `phase=2` 和 `partial=029`，第 84 拍在 `(19,0)` 写入 `0292B`，下游就绪时第 85 拍交付。

#### A.3 OTU 暂停与恢复

单独从第 0 沿开始回放上表的 OTU 向量，初始输出槽为空。下表中的输入字均有效。即使下游暂时没准备好，本级仍能先接收一个完整像素。

| 采样沿 | OTU 正在发送的字 | 下游 `m_axis_tready` | 返回的 `otu_axis_tready` | 本沿交付旧字 | 沿后输出槽 | 沿后列号 |
| ---: | :---: | :---: | :---: | :---: | :---: | ---: |
| 0 | `1ABCD` | 0 | 1 | — | `3ABCD` | 1 |
| 1 | `00000` | 0 | 0 | — | `3ABCD` | 1 |
| 2 | `00000` | 1 | 1 | `3ABCD` | `20000` | 2 |
| 3 | `0FFFF` | 1 | 1 | `20000` | `0FFFF` | 3 |
| 4 | `41234` | 1 | 1 | `0FFFF` | `41234` | 0 |

第 1 沿上游没有完成握手，因此第 2 沿还在发送同一个字。第 4 沿已经把行尾存进输出槽，内部坐标已指向下一行的第 0 列。此时输出仍须保留旧行的 EOL，直到下游取走。

#### A.4 RTL 仿真验收清单

Golden 提供有序的完整像素和标记，延迟、背压及故障保护由测试平台单独验证。[仿真说明](../../03_dv/spu/spu_in_unpack/README.md)列出了已覆盖的模块级测试和需在顶层验证的项目。

| 项目 | 激励与通过条件 |
| :--- | :--- |
| 逐字对照 | 直连逐拍驱动 `.nib`，不得按下游 `ready` 暂停文件读取。OTU 仅握手后换字。独立按输入统计应收齐的像素数，只在 `out_fire` 比较下一条 Golden 的全部 19 位。正常流排空后数量相等，无遗漏、重复或额外输出 |
| 逐拍时序 | 复现 A.1～A.3。每次 `push` 后检查寄存结果，`out_fire` 比较沿前旧字。复位以来，沿后累计 `push` 次数减去累计 `out_fire` 次数应等于 `out_valid`。阻塞时检查有效信号和负载稳定 |
| 数值极值 | 两种位序各遍历 65,536 个 RGB565 和 256 个亮度码。检查 `0、1、最大值减一、最大值`，灰度 3/4、7/8 的截位边界，各通道满量程，半字节 0 和 15。检查组内位序和末拍参与拼接 |
| 尺寸与分屏 | 两路输入覆盖 4 × 4、160 × 120、1020 × 1020，并检查 4 × 1020 和 1020 × 4。分屏关、开及码 0、1、40、254、255。覆盖边界等于或超过行宽，检查列 0、1、2、79、80、509、510、1019 和末行回零。最大帧核对 1,040,400 字 |
| 直连协议 | 四种 HREF/VSYNC 极性组合，单拍及多拍 VSYNC，每个相位插空拍，行间无缝和长空拍。检查 SOF 只出现一次、每行一个 EOL。注入帧前数据、同步重叠、帧中重启、帧末多半字节及文件提前结束 |
| 暂停边界 | 两种格式分别在下一个收齐沿前一拍、同拍、晚一拍才就绪。前两种逐字一致，最后一种触发故障且旧字不变。OTU 连续每拍输入、随机暂停、长暂停、SOF/EOL 等待握手及标记错误，核对重打 `LEFT_RAW` |
| 复位与隔离 | 半个像素、输出被阻塞、末行末列及故障时分别复位。检测尺寸码为 0 的保护。对未选输入注入变化及未知值，已选路径输出不能受影响。复位后新帧不混入旧字 |
| 跨帧与联调 | 连续两帧更改分屏，含 `shadow_hold`、同沿写入与首像素等待，逐帧调用 Golden 对照。连接 `spu_blc_dpc` 检查原图边界与行尾。整机测试另核对 96 拍消隐、无直连溢出和异常后的整链恢复 |
