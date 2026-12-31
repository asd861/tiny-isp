# `spu_wb_gain` Design Specification

> **模块级验证** · SPU Stage 2 · 电源域 `PD_ISP` · 已实现 Python Golden、RTL 和 Icarus 单元仿真。尚未集成到芯片顶层。
>
> **设计目标** · 单级流水线，无阻塞时延迟 1 拍、每拍可接收 1 个像素（`II = 1`）。不使用乘法器或行缓存。
>
> 系统约束见 [总体架构 §1.2、§3](../../../full_info.md)，地址及复位值以[寄存器表](../../../../docs/register_map.md)为准。本稿选用独立的输出寄存器和帧参数寄存器。

### File List

| File | Description |
| :--- | :--- |
| [`spu_wb_gain.v`](../../01_rtl/spu/spu_wb_gain/spu_wb_gain.v) | 单级流水线，含双向增益限幅及像素饱和 |
| [`tb_spu_wb_gain.sv`](../../03_dv/spu/spu_wb_gain/tb_spu_wb_gain.sv) · [仿真说明](../../03_dv/spu/spu_wb_gain/README.md) | 自检测试平台，检查边界、握手、复位，并逐像素对比 Golden |
| [`vectors.py`](../../../software/submodules/spu_wb_gain/vectors.py) | 生成仿真输入、逐帧配置和期望输出 |
| [`wb_gain.py`](../../../software/submodules/spu_wb_gain/wb_gain.py) · [软件接口](../../../software/submodules/spu_wb_gain/spec.md) | 整数参考模型及命令行用法 |
| [`test_wb_gain.py`](../../../software/submodules/spu_wb_gain/tests/test_wb_gain.py) · [`test_wb_video.py`](../../../software/submodules/spu_wb_gain/tests/test_wb_video.py) | 像素、帧、分屏及视频测试 |
| [`reglist.md`](../cru/csr/reglist/reglist.md) · [`spu_3a_stats.md`](spu_3a_stats.md) | 配置来源与自动曝光反馈约定 |

### 1. Functional Description

这个模块逐个接收像素，分别调整其中红、绿、蓝三种颜色的强度，再按原来的顺序送出。例如，画面偏黄时可以适当提高蓝色分量。过亮的颜色会停在可表示的最大值，避免亮处突然变暗。

1. 主机通过分别设定三种颜色的增益来调整**白平衡**。三路有效增益都为 1 倍时画面保持原样。
2. 启用**自动曝光**后，统计模块根据上一帧的亮度决定调整量，本模块将它加到下一帧的三个增益码上。
3. 关闭白平衡时，本级**原样送出上游传来的整帧像素**。开启分屏时，标为原图的像素保留原值。两条路径的延迟相同，分界线两侧的像素按原顺序输出。

### 2. Parameters and Interface Signals

#### 2.1 Parameters

以下位宽由当前像素格式和寄存器表确定。它们是硬件设计常量。运行中可以修改的是下一节中的增益码等配置值。

| Parameter | Default Value | Description |
| :--- | :---: | :--- |
| `DATA_W` | 16 | 每个 RGB565 像素占 16 位 |
| `USER_W` | 2 | 每个像素携带原图标记和帧首标记 |
| `GAIN_W` | 4 | 各通道独立的无符号 Q2.2 增益码，码值 0 到 15 对应 0 到 3.75 倍，步进 0.25 倍 |

#### 2.2 Interface Signals

方向均以本模块为参照。`s_axis_*` 连接上游 `spu_blc_dpc`，`m_axis_*` 连接下游 `spu_gamma_tone`。两侧都在时钟上升沿传输。

| Signal | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `clk` | input | 1 | 由 `clk_opp` 经 ISP 域门控得到的时钟 |
| `rst_n` | input | 1 | 低有效域复位，接 `rst_isp_n`，复位约定见 §5.1 |
| `cfg_en_wb` | input | 1 | `ISP_EN[2]`，`0x06`，默认 1。0 时旁路整个增益计算 |
| `cfg_auto_ae_en` | input | 1 | `SYS_CTRL[5]` 的前台值，`0x00`，默认 0。1 时在帧首计入曝光偏置 |
| `cfg_gain_r` | input | 4 | `GAIN_R[3:0]`，`0x0A`，默认 4 |
| `cfg_gain_g` | input | 4 | `GAIN_G[3:0]`，`0x0B`，默认 4 |
| `cfg_gain_b` | input | 4 | `GAIN_B[3:0]`，`0x0C`，默认 4 |
| `ae_delta` | input | 4 signed | 来自 `spu_3a_stats` 的补码偏置，范围 −8 到 +7，初始为 0。`0x17` 供主机观测 |
| `s_axis_tdata` | input | 16 | 输入像素 |
| `s_axis_tvalid` | input | 1 | 上游提供有效像素 |
| `s_axis_tready` | output | 1 | 本级可以接收像素 |
| `s_axis_tuser` | input | 2 | `{LEFT_RAW, SOF}` |
| `s_axis_tlast` | input | 1 | 行尾标记 EOL |
| `m_axis_tdata` | output | 16 | 增益处理或直通后的像素 |
| `m_axis_tvalid` | output | 1 | 输出寄存器中有待传输的像素 |
| `m_axis_tready` | input | 1 | 下游可以接收像素 |
| `m_axis_tuser` | output | 2 | 与输出像素对应的 `{LEFT_RAW, SOF}` |
| `m_axis_tlast` | output | 1 | 与输出像素对应的 EOL |

### 3. Input Data Layout

内部 AXI4-Stream Video 接口每次传输一个线性域 RGB565 像素，按从左到右、从上到下的顺序输入。只有 `s_axis_tvalid` 和 `s_axis_tready` 同时为 1 的上升沿才算接收成功。等待期间上游须保持有效信号、数据和标记不变。

```text
s_axis_tdata     15          11 10             5 4            0
                 +-------------+----------------+--------------+
                 |   R[4:0]    |     G[5:0]     |    B[4:0]    |
                 +-------------+----------------+--------------+
                    0 .. 31         0 .. 63         0 .. 31

s_axis_tuser      [1] LEFT_RAW      [0] SOF
s_axis_tlast      [0] EOL
```

- `SOF` 只随一帧的第一个像素传输。`EOL` 随每一行的最后一个像素传输，一帧有多次 EOL。
- `LEFT_RAW` 由 `spu_in_unpack` 产生，可以与 SOF 同时为 1。本模块无需列计数器，也不读取 `SPLIT_X`。
- 默认一帧为 160 × 120，共 19,200 次输入传输。模块按标记处理，处理逻辑与宽高无关。

### 4. Output Data Layout

每个输入像素对应一个输出像素。颜色分量可变，标记和顺序保持不变。关闭增益或选择原图时也经过同一个输出寄存器。

```text
m_axis_tdata     [15:11] R_out    [10:5] G_out    [4:0] B_out
m_axis_tuser     [1] LEFT_RAW     [0] SOF
m_axis_tlast     [0] EOL

                           +--> spu_gamma_tone  (drives m_axis_tready)
spu_wb_gain -- m_axis_* ---+
                           +--> spu_3a_stats    (passive observation)
```

上升沿同时满足 `m_axis_tvalid && m_axis_tready` 才交付一次像素。统计模块只观察这些传输，按自身规则排除原图像素并抽样。下游暂停时，同一个像素即使在输出端停留多拍，也只交付一次。

### 5. Computation Process

在整条 SPU 流水线中，白平衡位于 Stage 2。模块内部只有一级流水线 S0。下图中，拆分颜色、三路移位相加、饱和以及旁路选择均为组合逻辑。它们在同一拍内完成计算，结果一起写入输出寄存器。

```mermaid
flowchart TB
    CFG["CRU 配置与 3A 偏置"] --> EFF["计算本帧使能和三个有效增益码"]
    EFF -->|"接收 SOF 时保存"| SNAP["帧参数寄存器 13 位"]
    EFF -->|"首像素"| SEL["选择当前像素的参数"]
    SNAP -->|"其余像素"| SEL
    subgraph S0["S0 · 单级像素流水线"]
        IN["输入 RGB565"] --> UNPACK["拆分 R / G / B"]
        UNPACK --> GAIN["三路并行移位相加"]
        GAIN --> SAT["各自饱和后拼回 RGB565"]
        SAT --> MUX["选择处理值或原值"]
        IN -->|"原值"| MUX
        MUX --> REG["输出寄存器 20 位"]
        TAG["TUSER / TLAST"] --> REG
        TAG -->|"LEFT_RAW"| MUX
    end
    SEL -->|"三个增益码"| GAIN
    SEL -->|"使能"| MUX
    CTL["握手控制"] -->|"写入、保持或清空"| REG
    REG --> OUT["Gamma 输入与 3A 观察点"]
```

#### 5.1 时钟、复位和像素传输

本稿采用低有效异步复位，由域级复位逻辑保证释放与 `clk` 同步。复位优先于传输，清除 `m_axis_tvalid`，将帧参数恢复为使能 1、有效增益码 `(4,4,4)`。复位时 `s_axis_tready = 0`，未交付的像素作废。输出无效时不要求数据和标记为零。复位或重新上电后，上游从带 SOF 的新帧开始发送。数据通路软复位保留 CRU 内的配置。

```text
s_axis_tready = rst_n && (!m_axis_tvalid || m_axis_tready)
in_fire       = s_axis_tvalid && s_axis_tready
out_fire      = m_axis_tvalid && m_axis_tready
take_sof      = in_fire && s_axis_tuser[0]
```

下表给出复位释放后每个上升沿的动作。输出端有一个存储位置。即使下游暂时不能接收，只要位置为空，仍可先收一个像素。

| in_fire | out_fire | 上升沿的动作 | 沿后 `m_axis_tvalid` |
| :---: | :---: | :--- | :---: |
| 0 | 0 | 保持原状态。若输出有效，数据和所有标记必须保持稳定 | 保持 |
| 1 | 0 | 把新像素的处理结果及标记写入空位 | 1 |
| 0 | 1 | 下游取走原像素，输出变空 | 0 |
| 1 | 1 | 下游取走原像素，同时写入新像素的结果及标记 | 1 |

下面用三个相邻的输入像素 A、B、C 和对应结果 A′、B′、C′ 演示**下游暂停一拍**的情况。表中信号取自上升沿到来前，最后一列表示该沿之后的状态。`s_ready`、`m_ready` 分别简写两端的 `tready`，空位用 `–` 表示。

| 上升沿 | 输入有效像素 | `s_ready` | 输出有效像素 | `m_ready` | 本沿接收 | 本沿交付 | 沿后存储 |
| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| 1 | A（SOF） | 1 | – | 1 | A（SOF） | – | A′（SOF） |
| 2 | B | 0 | A′（SOF） | 0 | – | – | A′（SOF） |
| 3 | B | 1 | A′（SOF） | 1 | B | A′（SOF） | B′ |
| 4 | C | 1 | B′ | 1 | C | B′ | C′ |
| 5 | – | 1 | C′ | 1 | – | C′ | – |

第 2 拍下游暂停，上游保持 B。第 3 拍同时送走 A′ 并接收 B。无阻塞时，在第 N 个上升沿接收的像素最早于第 N+1 个上升沿交付，之后可以每拍交付一个像素。

#### 5.2 帧首参数更新

控制模块准备好配置和像素到达白平衡模块是两个不同的事件。

| 事件 | 执行位置 | 数据变化 |
| :--- | :--- | :--- |
| `frame_start` | CRU | 在同步后的有效场同步沿，若 `shadow_hold = 0`，将待生效的 `ISP_EN`、`GAIN_R/G/B` 和 `SYS_CTRL[5]` 一起复制到前台。休眠时也可复制。WB 直接接收前台值 |
| `take_sof = 1` | WB | 在接收第一个像素的上升沿保存 `cfg_en_wb` 和三路有效增益码。首像素直接使用刚算出的值，同帧后续像素使用保存值 |

`cfg_auto_ae_en` 来自 [CRU 的影子寄存器](../../01_rtl/cru/csr/reglist/reglist.v)。主机读写的是后台值。与复制同沿写入的新开关要到下次复制才生效。WB 在接收 SOF 时使用前台开关与 `ae_delta` 计算本帧增益。3A 在 WB 输出同一个 SOF 的握手沿读取前台开关，两处必须采到相同的值。

若 SOF 尚未握手，帧参数保持不变。若 SOF 同时带有 `LEFT_RAW`，仍须更新帧参数，供本帧后续需要处理的像素使用。

对 R、G、B 分别执行下列运算。`g` 为通道的 4 位无符号增益码。

```text
sum       = signed(zero_extend_to_6(g)) + signed(sign_extend_to_6(ae_delta))
new_gain  = cfg_auto_ae_en ? clamp(sum, 1, 15) : g
new_cfg   = {cfg_en_wb, new_gain_r, new_gain_g, new_gain_b}
pixel_cfg = take_sof ? new_cfg : frame_cfg
if take_sof: frame_cfg_next = new_cfg
else:        frame_cfg_next = frame_cfg
```

两个加数扩展后均按 **6 位有符号数** 相加和比较。和的范围为 −8 到 22，5 位有符号数最大只能表示 15。自动模式将和限制到 1 到 15，手动模式允许 0 并忽略偏置。例如偏置 `4'b1111` 表示 −1，增益码 4 变成 3。

| 运算位置 | 原始范围 | 下限保护 | 上限保护 |
| :--- | :--- | :--- | :--- |
| 自动曝光增益码 | −8 到 22 | 小于 1 时取 1 | 大于 15 时取 15 |
| 手动增益码 | 0 到 15 | 允许 0 | 4 位无符号输入最大为 15 |
| R、B 像素分量 | 0 到 115 | 无符号移位和加法保证最低为 0 | 超过 31 时取 31 |
| G 像素分量 | 0 到 235 | 同上，黑色分量保持为 0 | 超过 63 时取 63 |

增益码的下限和像素的下限各自生效。即使自动曝光把增益码限制到 1，纯黑输入仍然输出纯黑。任何限幅都在缩窄位宽前完成，禁止用低位截取代替饱和。

系统应在下一帧 SOF 被接收前提供稳定的曝光偏置。[3A 规格](spu_3a_stats.md)规定 `opu_frame_done` 后至多 64 个时钟周期给出结果，下一帧 `cam_vsync` 有效沿须比上一帧最后一个半字节的采样沿晚至少 96 个 `clk_opp` 周期。WB 直接采样 3A 输出，不额外等待 `stats_done`。

#### 5.3 三通道移位相加与饱和

令 `x` 为一个输入颜色分量，`k` 为 §5.2 选出的该通道有效增益码。Q2.2 的四个位分别控制 2 倍、1 倍、1/2 倍、1/4 倍四项。先把 `x` 零扩展到 8 位，再做无符号移位。每个右移项独立舍去低位。

```text
u = zero_extend_to_8(x)
p3 = k[3] ? (u << 1) : 0
p2 = k[2] ?  u       : 0
p1 = k[1] ? (u >> 1) : 0
p0 = k[0] ? (u >> 2) : 0
total = (p3 + p2) + (p1 + p0)
out   = min(total, channel_max)
```

| 通道 | 输入范围 | `k = 15` 时最大的未饱和结果 | 输出上限 |
| :--- | :--- | :--- | :---: |
| R、B | 0 到 31 | 62 + 31 + 15 + 7 = 115 | 31 |
| G | 0 到 63 | 126 + 63 + 31 + 15 = 235 | 63 |

8 位无符号数最大能表示 255，足以保存三路各自的中间结果。先比较上限，再缩窄到 5 或 6 位。若把绿色的 82 先截到 6 位，会变成 18，正确的饱和值是 63。

以像素 **`0x5D3D`** 为例，将它拆成 `(11,41,29)`，启用 WB 并使用手动增益码 `(7,8,3)`。

| 通道 | 增益码 | 选中的项 | 输出 |
| :--- | :--- | :--- | :--- |
| R | `0111` | 11 + 5 + 2 | 18 |
| G | `1000` | 82 | 63 |
| B | `0011` | 14 + 7 | 21 |

红色的两个右移项分别取整，结果为 18。如果把 `11 × 1.75` 只在最后取整，会得到 19，与 Golden 相差 1。

#### 5.4 旁路选择、打包和存储

```text
adjusted = {R_out[4:0], G_out[5:0], B_out[4:0]}
bypass   = !pixel_cfg.en_wb || s_axis_tuser[1]
data_in  = bypass ? s_axis_tdata : adjusted
payload  = {s_axis_tlast, s_axis_tuser, data_in}
```

仅在 `in_fire` 时写入整个 `payload`。上例处理后拼成 `0x97F5`，若选择原图则输出 `0x5D3D`。两个结果都按 §5.1 的规则传输。

本稿预计用 20 位输出寄存器（16 位数据、2 位 TUSER、1 位 TLAST、1 位 TVALID）和 13 位帧参数寄存器（1 位使能和三个 4 位有效增益码），共 33 位。这是设计估算，实际资源和时序由后续综合确认。

总体架构允许后期评估与 Gamma 共用一级寄存器。本稿按独立一级验收。若合并，须保留两级独立开关和 Gamma 之前的 3A 观察点，并重新约定模块边界及延迟。

---

### Appendix A. Verification

#### A.1 逐像素参考值

下表中的增益是主机写入的码值。除最后两行外，`cfg_en_wb = 1` 且 `LEFT_RAW = 0`。所有用例均需核对 TUSER 与 TLAST。

| 输入 RGB565 | 增益码 R/G/B | 模式 | 期望 RGB565 | 检查目标 |
| :--- | :--- | :--- | :--- | :--- |
| 任意 16 位值 | 4/4/4 | 手动 | 原值 | 遍历 65,536 种像素 |
| `0x0000` | 0/0/0 | 自动，偏置 −8 | `0x0000` | 最小像素，最低增益码不会抬高黑位 |
| `0xFFFF` | 0/0/0 | 手动，偏置 +7 | `0x0000` | 最大输入配零增益 |
| `0x7BEF` | 8/8/8 | 手动 | `0xF7DE` | 三个分量均比输出上限小 1 |
| `0x8410` | 8/8/8 | 手动 | `0xFFFF` | 三个分量均刚好超过上限 1，防止回绕为 0 |
| `0x2084` | 0/0/0 | 自动，偏置 −8 | `0x0821` | 三路原始和均为 −8，有效码均为 1 |
| `0x2084` | 8/9/10 | 自动，偏置 −8 | `0x0822` | 原始和 0/1/2 限到 1/1/2 |
| `0x2084` | 7/8/9 | 自动，偏置 +7 | `0x71EF` | 原始和 14/15/16 限到 14/15/15 |
| `0x2084` | 15/15/15 | 自动，偏置 +7 | `0x79EF` | 三路原始和均为 22，有效码均为 15 |
| `0x5D3D` | 7/8/3 | 手动 | `0x97F5` | 逐项截断和绿色饱和 |
| `0xFFFF` | 15/15/15 | 手动 | `0xFFFF` | 三通道饱和，无回绕 |
| `0x2104` | 0/7/12 | 手动，偏置 +7 | `0x01CC` | 允许零增益，忽略偏置 |
| `0x2104` | 0/7/12 | 自动，偏置 −8 | `0x0844` | 有效码为 1/1/4 |
| `0x2104` | 0/7/12 | 自动，偏置 +7 | `0x3B8F` | 有效码为 7/14/15 |
| `0x5D3D` | 7/8/3 | 关闭 WB，自动曝光开启 | `0x5D3D` | 关闭优先 |
| `0x5D3D` | 7/8/3 | 手动，`LEFT_RAW = 1` | `0x5D3D` | 逐像素旁路 |

#### A.2 仿真输入和期望输出

从 `src/software/` 运行以下命令，即可单独生成一组两帧测试向量。

```sh
python -m ui --scene sunset_ball --frames 2 --trace-frames all --wb-gain 3 4 6 --out out/wb_spec
```

在 `out/wb_spec/sunset_ball/` 中取以下文件。本例未启用 [BLC/DPC](spu_blc_dpc.md)，因此可直接使用桥接输出。若启用任一校正，应取 `stage1_blc_dpc.memh` 作为 WB 输入。

| 文件 | 用途 |
| :--- | :--- |
| `stage0_bridge_out.memh` | 驱动输入，共 2 × 160 × 120 = 38,400 个像素 |
| `stage2_wb_gain.memh` | 期望输出，WB 开启，手动增益码 3/4/6 |
| 同名 `.axis` 文件 | 查看分辨率、帧数、标记和处理参数 |

根据[公共格式](../../../software/general/spec.md)，每行 5 个十六进制数字表示一个 19 位字。高 3 位是标记，低 16 位是图像数据。

```text
bit       18      17        16         15 .. 0
field     TLAST   LEFT_RAW  SOF        RGB565
input     0       0         1          0x292B    -> 1292B
expected  0       0         1          0x1930    -> 11930
```

第一行表示帧首像素 `(5,9,11)` 变为 `(3,9,16)`，SOF 仍为 1。向量不含等待周期。分屏测试应另外提供带 `LEFT_RAW` 的输入，直接用 `process_stream` 生成对应期望值。

#### A.3 RTL 验收条件

Python Golden 只处理已接收的像素，按每帧调用一次提供不同配置。以下时序行为需在 RTL 仿真中单独检查。

- **数据与顺序**　每次 `in_fire` 将对应期望字加入队列，每次 `out_fire` 取出最早的期望字并比较全部 19 位。同拍收发时先核对旧字。排空后队列为空，输出无效，除复位丢弃的像素外收发数量相等。
- **暂停与连续传输**　复现 §5.1 的五拍示例，再随机插入输入空拍和下游暂停。输出阻塞期间检查 TVALID、TDATA、TUSER、TLAST 全部稳定。无阻塞时检查延迟 1 拍，连续输入无空拍。
- **帧切换**　让 SOF 在输入端等待多拍，确认参数只更新一次。覆盖首像素直接处理、首像素原图直通、帧中改参数和下一帧切换增益。另在行尾和分屏交界处暂停，核对标记位置。
- **复位**　在输出阻塞时施加复位，同步清空期望队列。恢复后第一笔输出必须对应新帧首像素，不能送出复位前的残留像素。
- **极值**　对每个颜色通道遍历原生像素值、16 个增益码、16 个有符号偏置以及手动和自动两种模式。用最小 4 × 4 帧检查上述定向用例，用最大 1020 × 1020 全白帧在增益 15、偏置 +7 下验证连续吞吐和饱和。
