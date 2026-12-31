# `otu` Design Specification

> **模块范围**　摄像头电源域 `PD_CAM_RX`。在 [上游 ee4c63b](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/hardware/01_rtl/otu/README.md) 中，OTU 列有两个子模块，尚无顶层 RTL 端口声明。本文描述本地集成方案。

### File List

| File | Description |
| :---- | :---- |
| [otu.v](../../01_rtl/otu/otu.v) | 纯连线顶层，包含一个接收器和一个运动检测器 |
| [otu_dvp_rx.v](../../01_rtl/otu/otu_dvp_rx/otu_dvp_rx.v) | 接收摄像头数据并组装像素，见[接收器规格](otu_dvp_rx.md) |
| [otu_motion_guard.v](../../01_rtl/otu/otu_motion_guard/otu_motion_guard.v) | 观察像素并发出运动请求，见[运动检测规格](otu_motion_guard.md) |
| [tb_otu_interfaces.sv](../../03_dv/otu/tb_otu_interfaces.sv) | 检查顶层握手、运动命中、SPU 流水线和 3A 统计 |
| [tb_otu_csr.sv](../../03_dv/otu/tb_otu_csr.sv) | 检查 APB 配置和时序边界，再通过真实 CRU 顶层验证相机路由、运动事件回传与中断 |

### 1. Functional Description

摄像头每次送来四位数据。接收器将这些数据拼成彩色像素，标出每幅图的第一个像素和每行的最后一个像素。后级处理器接收这些像素时，运动检测器同时观察它们，比较相邻两幅图中四个区域的亮度。第一幅完整图只建立参考，之后任一区域的变化达到门限，就发出一个时钟周期的唤醒请求。

### 2. Parameters and Interface Signals

#### 2.1 Parameters

无编译期参数。帧宽、帧高、相机格式、采样方式和运动门限取自 [CRU 寄存器](../cru/csr/reglist/reglist.md)。

#### 2.2 Interface Signals

顶层共 17 个端口，按 RTL 声明顺序排列。接收器在[上游接口](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/software/submodules/otu_dvp_rx/spec.md#2-parameters-and-interface-signals)的 13 个端口之后追加 8 位输入 `cfg_frame_w_div4`，与运动检测器共用同一帧宽配置。运动检测器沿用[上游接口](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/software/submodules/otu_motion_guard/spec.md#2-parameters-and-interface-signals)的 11 个端口。所有多位信号均为无符号，最低位编号为 0。

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | 摄像头域的 `clk_opp`，两个子模块共用 |
| `rst_n` | input | 1 | 低有效异步复位，由系统同步释放 |
| `pix_in` | input | 4 | 接 CRU 的 `otu_pix[3:0]` |
| `cam_href` | input | 1 | 接 CRU 的 `otu_href`，指示数据有效 |
| `cam_vsync` | input | 1 | 接 CRU 的 `otu_vsync`，指示帧同步 |
| `cam_pclk` | input | 1 | 接 CRU 的 `otu_pclk`，作为数据采样 |
| `cfg_cam_if` | input | 5 | `CAM_IF_CFG[4:0]`，按第 3 节在 OTU 外拼接 |
| `cfg_fmt_gray8` | input | 1 | CRU 同名输出，`SYS_CTRL[1]` 为 0 选择 RGB565，为 1 选择 Gray8 |
| `m_axis_tdata` | output | 16 | RGB565 像素 |
| `m_axis_tvalid` | output | 1 | 当前像素有效 |
| `m_axis_tready` | input | 1 | 下游就绪，接收器和运动检测器共用 |
| `m_axis_tuser` | output | 2 | bit 0 标记帧首，bit 1 恒为 0 |
| `m_axis_tlast` | output | 1 | 标记每行最后一个像素 |
| `cfg_frame_w_div4` | input | 8 | CRU 同名输出，`0x04`，宽度除以 4 |
| `cfg_motion_thresh` | input | 8 | CRU 同名输出，`0x03`，运动阈值 |
| `cfg_frame_h_div4` | input | 8 | CRU 同名输出，`0x05`，高度除以 4，仅运动检测器使用 |
| `motion_hit` | output | 1 | 帧尾命中脉冲，接至 PMU 和 CRU 的 `motion_hit` 输入 |

### 3. Input Data Layout

[CRU 顶层](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/hardware/00_spec/cru/cru.md)的 [in_mux](https://github.com/asd861/tiny-isp/blob/ee4c63b5c486fba52c72f614f78f466772c7d9a5/src/hardware/00_spec/cru/in_mux/in_mux.md) 在摄像头模式组合直通四位数据和三个控制信号，保留原始极性。直接视频模式下，CRU 将 `otu_*` 输出置零，视频绕过 OTU。`cfg_ov_mode` 控制 CRU 内部路由，`frame_start` 由 CRU 送给寄存器模块。两者均不接入 OTU。

在低有效配置下，未选中通路上的零可能被解释为有效同步或有效数据。系统在直接视频模式下应关断 OTU 或保持其复位，不能仅靠数据置零来屏蔽输入。联调测试台使用现有的 `rst_n` 模拟这一条件。

按[寄存器表](../../../../docs/register_map.md)，系统在 OTU 外将五个独立配置输出拼成 `cfg_cam_if[4:0]`。

```verilog
wire [4:0] cfg_cam_if = {cfg_nibble_lsb_first, cfg_vsync_pol,
                         cfg_href_pol, cfg_pclk_pol, cfg_pclk_en};
```

相机配置和几何尺寸只在 `SLEEP` 时修改。宽高配置各为 1～255，对应 4～1020 个像素。RGB565 每像素由四个半字节组成，Gray8 每像素由两个半字节组成。`cam_href` 暂停时保留拼接进度。

以下是视频源应满足的输入时序，均以 `clk_opp` 为单位。

| 约束 | 最小周期数 |
|---|---:|
| VSYNC 每段有效电平和每段无效电平 | 各 2 |
| 上一帧最后一个有效半字节的采样拍至本帧原始 VSYNC 有效沿 | 96 |
| 启用 PCLK 时相邻两个选定采样沿 | 5 |

若第 0 拍采到上一帧最后一个有效半字节，视频源最早应在第 96 拍拉动下一帧的 VSYNC 有效沿，给流水线排空与 3A 统计留出时间。按引脚原始电平计时，VSYNC 之后的空闲拍不能补足这段间隔。OTU 内部不另加延时。启用 PCLK 时，VSYNC 有效区必须覆盖至少一个选定采样沿。

### 4. Output Data Layout

每次传输的 `m_axis_tdata[15:0]` 由红 5 位、绿 6 位、蓝 5 位组成。`m_axis_tuser[0]` 与整帧第一个像素一起传输，`m_axis_tlast` 与每行最后一个像素一起传输。例如帧宽配置为 40 时，每行第 160 个像素携带行尾标志。

`m_axis_tvalid` 和 `m_axis_tready` 同时为高的时钟上升沿完成一次传输。阻塞时，已提供的像素和标志保持不变。摄像头不能接受反压，如果输出仍阻塞且下一像素已经拼完，接收器保留待传像素，丢弃输入直到下一次采到有效 VSYNC。下游可能只收到部分帧。若[SPU 输入级](../spu/spu_in_unpack.md)在残帧后检测到帧行标记错位，会锁存 `stream_fault` 并保持 READY 为低。系统须保证下游吞吐，发生此故障时应复位视频通路，仅等待下一帧无法解除锁定。

运动检测器只观察成功传输的像素。在完整帧末尾，任一象限的 Q8.4 特征绝对差达到 `cfg_motion_thresh << 2` 即发出 `motion_hit`，首帧除外。CRU 负责事件锁存和中断。

### 5. Computation Process

```text
CRU otu_* ──> otu_dvp_rx ── data, valid, user, last ──> active sink
                  ^                     │                   │
                  └────── ready ────────┼───────────────────┘
                            │           │
                            └─────┬─────┘
                                  v
                          otu_motion_guard ── motion_hit ──> PMU, CRU
```

1. 接收器完成输入对齐、像素拼接和输出寄存。顶层将接收器的 `m_axis_*` 直接接到同名端口，同时接到运动检测器对应的 `s_axis_*` 端口。
2. 运动检测器观察数据、帧行标志和握手，更新象限统计。`s_axis_tready` 为输入，运动检测器不驱动就绪信号。
3. 顶层不增加流水级、寄存器或模式切换逻辑。[低功耗模式](../../../../docs/low_power.md)下，系统负责供电、隔离及模式切换。巡检时若 SPU 断电，系统仍需提供有效的 `m_axis_tready`。切换至采集时，系统负责让后端从完整帧开始接收。

[验证方法](../../03_dv/otu/README.md) · [接口和连线检查](../../04_lint/scripts/otu_lint.py)
