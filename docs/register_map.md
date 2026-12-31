# `tiny-isp` 配置协议与寄存器映射表 (`register_map.md`)

> **归属模块**：`CRU`（控制及寄存器模块，位于常开域）  
> **物理引脚**：`uio[4]` = `cfg_sck`（输入，异步配置时钟 `clk_cfg`），`uio[5]` = `cfg_sio`（半双工双向数据）  
> **地址/数据位宽**：6-bit 地址空间（`0x00`–`0x3F`，当前使用 `0x00`–`0x18` 与 `0x1F`），8-bit 数据

---

## 1. 外部 2 线异步配置接口协议（`cfg_sck` / `cfg_sio`）

为保证 **JasperGold CDC / RDC 零违例** 且避免传统 I²C 使用数据线异步边沿做 START/STOP 带来的毛刺与复位检查隐患，本芯片采用**纯 `cfg_sck` 同步帧头半双工协议**：

### 1.1 基本电气与时序约定
- **空闲态（IDLE）**：主机保持 `cfg_sck = 0`、`cfg_sio = 1`；芯片侧 `uio_oe[5] = 0`（高阻输入）。
- **防失步强制复位**：在 IDLE 状态下，芯片忽略所有 `cfg_sio == 1` 的时钟周期；若因噪声发生协议失步，主机只需连续发送 **≥ 20 个 `cfg_sio = 1` 的 `cfg_sck` 时钟**，协议状态机必然确定性地回到 IDLE。恢复期间芯片可能正在发送读数据，主机应释放数据线、由上拉电阻提供 `1`（或串联电阻），避免双方同时驱动。若丢失的是半个写帧，恢复过程**可能误写一个寄存器**，因此恢复后主机必须重写全部配置。
- **采样边沿**：主机在 `cfg_sck` 下降沿更新写数据、芯片在 `cfg_sck` **上升沿**采样；读阶段芯片在 `cfg_sck` **下降沿**更新读数据、主机在 `cfg_sck` 上升沿采样。
- **时钟频率约束（CDC 安全）**：`cfg_sck` 与片内主工作时钟 `clk_opp` 完全异步，通过 `cdc_bridge`（2-FF 同步器 + 单向 Toggle 请求，无应答，靠下述频率约束保证时间）跨时钟域通信；为保证读操作在 2 拍 Turnaround 内完成跨时钟取数，要求：
  $$f_{\text{cfg\_sck}} \le \frac{f_{\text{clk\_opp}}}{8}$$
  `clk_opp` 降频时该约束同样适用，主机应按可能用到的最低 `clk_opp` 选择 `cfg_sck`；`clk_opp` 在 `SLEEP` 态不得停止。

### 1.2 帧格式定义（MSB 先行）

#### 写事务（Write — 共 17 个 `cfg_sck` 周期）
```text
Cycle:    0       1      2 .. 7        8 .. 15        16
       +-------+-----+------------+---------------+--------+
cfg_sio| START |  0  | ADDR[5:0]  |  WDATA[7:0]   |  STOP  |
       |  (0)  |(WR) | (MSB->LSB) |  (MSB->LSB)   |  (1)   |
       +-------+-----+------------+---------------+--------+
Dir:   | <---------------- Host Drives ------------------> |
```
- 仅当第 16 拍采样到 `STOP == 1` 时，`cfg_if` 才翻转 `wr_req_tog` 经 `cdc_bridge` 提交写入 `reglist`（若 `STOP == 0` 则丢弃本次误码写操作）。

#### 读事务（Read — 共 19 个 `cfg_sck` 周期）
```text
Cycle:    0       1      2 .. 7      8      9      10 .. 17       18
       +-------+-----+------------+------+------+--------------+------+
cfg_sio| START |  1  | ADDR[5:0]  |  Z   |  Z   |  RDATA[7:0]  | STOP |
       |  (0)  |(RD) | (MSB->LSB) | TURN | TURN |  (MSB->LSB)  | (1)  |
       +-------+-----+------------+------+------+--------------+------+
Dir:   | <---- Host Drives -----> | <-- Hi-Z -> | Chip Drives  | Host |
uio_oe5:            0                0      0*         1          0
```
- 第 7 拍采完 `ADDR[0]` 后立即翻转 `rd_req_tog` 通知 `clk_opp` 域读取目标寄存器并锁存到读缓冲。
- **Turnaround（第 8–9 拍）**：主机释放 `cfg_sio` 为高阻，等待 CDC 取数完成；芯片在 **第 9 拍 `cfg_sck` 下降沿** 拉高 `uio_oe[5] = 1` 并驱动 `RDATA[7]`，彻底消除总线竞争（Bus Contention）。
- 第 17 拍 `RDATA[0]` 送出后的下降沿，芯片自动拉低 `uio_oe[5] = 0` 释放总线；第 18 拍芯片不检查电平，主机应保持高阻、由上拉电阻给出 `1`，待第 18 拍 `cfg_sck` 下降沿之后再驱动，避免与芯片释放总线的瞬间重叠。

### 1.3 Shadow 双缓冲与常开只读回传机制
- **Shadow 寄存器（地址 `0x06`–`0x0D`，以及 `SYS_CTRL[5] auto_ae_en`）**：主机可随时通过 2 线接口修改 ISP 画质参数，新值先写入后台寄存器，等到下一次 **`frame_start`** 时整组拷贝至前台生效寄存器，彻底杜绝画面上下撕裂。
  - **`frame_start` 定义**：`CRU` 内对 `cam_vsync`（`ui_in[5]`，按 `vsync_pol` 处理极性并同步后）检测到的**有效沿**，两种模式同源；它早于该帧第一个像素，因此新参数对整帧生效。它不是像素流中的 SOF 标记（`tuser[0]`）。
  - **`SLEEP` 态**：没有帧，后台值直接拷贝至前台（`shadow_hold = 0` 时），保证 `PD_ISP` 上电时参数已就绪。
  - **多寄存器成组更新**：每次写事务只写 1 字节，`frame_start` 可能落在两次写之间。需要同帧生效的一组参数（如 `GAIN_R/G/B`），先写 `shadow_hold = 1`，写完全部参数后再写 `shadow_hold = 0`；期间不做拷贝。
  - **读回**：读 Shadow 寄存器（含 `auto_ae_en`）返回后台值（最近一次写入的值），不是当前生效值。
- **常开只读 3A 缓存（地址 `0x11`–`0x17`）**：每帧结束时 `opu_frame_done` 启动 `spu_3a_stats` 的帧尾除法，结果算完后由 `spu_3a_stats` 发出 **`stats_done`** 脉冲（`opu_frame_done` 之后 ≤ 64 个 `clk_opp` 周期），`CRU` 仅在该脉冲有效时采样锁存；`PMU` 必须等到 `stats_done` 之后才能关断 `PD_ISP`。即使随后 `SPU`/`OPU` 断电回睡，主机依然可以随时读回上一帧完整统计值。
- **只能在 `SLEEP` 下修改的配置**：`ov_mode`、`fmt_gray8`、`opu_test_pat`、`CAM_IF_CFG`（`0x02`）、`FRAME_W_DIV4`（`0x04`）、`FRAME_H_DIV4`（`0x05`）为即时生效且无 Shadow，帧中改写会破坏当前帧。主机应先置 `force_sleep = 1`，确认 `PMU_STATUS.cur_state = SLEEP` 后再改。硬件不做拦截。
- **上电启动流程**：复位后 `force_sleep = 1`，芯片停在 `SLEEP`；主机写好配置后再写 `force_sleep = 0` 启动。
- **内部总线**：`cdc_bridge` 在片内 `clk_opp` 域通过极简 **APB-Lite** 寄存器总线访问 `reglist`。

---

## 2. 寄存器总表（`0x00` – `0x1F`）

> **类型说明**：`RW` = 可读可写（即时生效）；`RW (Shadow)` = 可读可写（下一次 `frame_start` 生效）；`RO` = 只读；`RO / W1C` = 只读状态位与写 `1` 清零锁存位混合。  
> **亮度/通道均值统一量纲**：`AE_TARGET_LO/HI`、`AE_MEAN_RO`、`AWB_R/G/B_MEAN_RO` 均归一化至 **8-bit 无符号数（`0`–`255`）**，便于软件与 Python 黄金模型直接比对。  
> **未用地址与保留位**：`0x19`–`0x1E`、`0x20`–`0x3F` 及所有保留位读回 `0`，写入忽略。写 `RO` 寄存器同样忽略。

| 名称 | 地址 | 类型 | 功能描述 |
| :--- | :---: | :---: | :--- |
| `SYS_CTRL` | `0x00` | `RW`（`[5]` 为 Shadow） | 系统主控（复位默认 `0x10`，即上电停在 `SLEEP`）。`[0] ov_mode`：`1`=OV 摄像头模式（经 `OTU`），`0`=直接视频流模式（绕过 `OTU`）；`[1] fmt_gray8`：`0`=RGB565（4 拍/像素），`1`=Gray8（2 拍/像素）；`[2] auto_wake_en`：开启定时巡检自动唤醒；`[3] force_stream`：OV 模式下 `1`=强制持续输出视频流，`0`=运动命中再唤醒；`[4] force_sleep`：**电平位**，`1`=当前帧结束后进入并保持 `SLEEP`（优先级最高，定时巡检与 `wake_irq` 均不能唤醒），`0`=允许运行；`[5] auto_ae_en`（**Shadow**，下一次 `frame_start` 生效，避免关闭时帧内增益突变）：开启 `SPU` 片内 Auto-AE 闭环；`[6] opu_test_pat`：`1`=`OPU` 输出硬件测试彩条自检；`[7] soft_rst`：写 1 产生单次软复位脉冲并自清零，读回恒为 0（只复位 `OTU`/`SPU`/`OPU` 数据通路，不复位 `CRU` 寄存器；同一字节的其他位照常写入，主机须带上当前值） |
| `DVFS_CTRL` | `0x01` | `RW` | DVFS 与巡检周期控制（默认 `0x04`）。`[1:0] force_opp_sel`：手动工作点选择（`00`=OPP0，`01`=OPP1，`10`=OPP2，`11`=OPP3，具体电压/频率见 [low_power.md](./low_power.md)）；`[2] dvfs_auto_en`：`1`=自动策略，`0`=手动锁定 `force_opp_sel`；`[7:3] watch_period_cfg`：`SLEEP ↔ OV_WATCH_LP` 巡检唤醒定时器分频配置（单位及 `0` 的含义**待 `PMU` 规格定稿**） |
| `CAM_IF_CFG` | `0x02` | `RW` | 摄像头与视频接口配置（默认 `0x01`）。`[0] pclk_en`（仅 `ov_mode = 1` 有效，直接视频流模式忽略、固定同步于片内时钟）：`1`=用 `cam_pclk` 2-FF 过采样边沿采数，`0`=直接同步于片内时钟；`[1] pclk_pol`：`0`=上升沿，`1`=下降沿；`[2] href_pol`：`0`=高有效，`1`=低有效；`[3] vsync_pol`：`0`=高有效，`1`=低有效；`[4] nibble_lsb_first`：`0`=高 4-bit 先行，`1`=低 4-bit 先行（输入输出对称）；`[5] wake_irq_en`：`1`=允许 `SLEEP` 态 `uio[7]` 上升沿唤醒；`[6] cam_xclk_en`：`1`=使能 `cam_xclk` 输出给摄像头；`[7] cam_xclk_sel`：`0`=3 MHz（HM01B0，适用全部自动档位），`1`=12 MHz（OV7670 或高帧率；主机须用 `DVFS_CTRL` 锁定 OPP3，否则巡检时 `cam_pclk` 过快会漏采） |
| `MOTION_THRESH` | `0x03` | `RW` | 运动唤醒阈值（默认 `0x10`）。`[7:0]` `OTU` 四象限亮度签名差异门限。签名为每象限 12-bit（8.4 定点平均亮度），任一象限 `abs(cur - prev) ≥ (MOTION_THRESH << 2)` 即触发 `motion_hit`；即 1 LSB = 1/4 灰阶，默认值 = 4 灰阶，最大约 64 灰阶。`OTU` 上电后的第一帧只建立参考，不触发 |
| `FRAME_W_DIV4` | `0x04` | `RW` | 图像宽度配置（默认 `0x28` = 160 px）。`[7:0]` 帧宽 ÷ 4（支持 4–1020 像素；`0` 非法，行为未定义，主机不得写入），用于 `OTU` 左右象限划分、`SPU` 行尾边界保护与 `OPU` 彩条列宽 |
| `FRAME_H_DIV4` | `0x05` | `RW` | 图像高度配置（默认 `0x1E` = 120 px）。`[7:0]` 帧高 ÷ 4（支持 4–1020 像素；`0` 非法，行为未定义，主机不得写入），用于 `OTU` 上下象限划分、`SPU` 帧尾判断与 `OPU` 彩条帧高 |
| `ISP_EN` | `0x06` | `RW (Shadow)` | ISP 各级开关与特效选择（默认 `0x1F`）。`[0] en_blc`：黑电平校正；`[1] en_dpc`：1×3 坏点去噪；`[2] en_wb`：白平衡/曝光增益；`[3] en_gamma`：分段 Gamma/夜视；`[4] en_sharp`：1×3 锐化与特效；`[5] split_demo_en`：硬件左右分屏（左原图 / 右精修）；`[7:6] fx_mode`：`00`=正常锐化，`01`=边缘轮廓提取，`10`=硬件灰度，`11`=夜视荧光绿 |
| `SPLIT_X` | `0x07` | `RW (Shadow)` | 硬件左右分屏分割线坐标（默认 `0x28` = 第 80 列）。`[7:0]` 实际分屏列号 = `SPLIT_X × 2`（覆盖 0–510 列）；`col_cnt < SPLIT_X × 2` 区域透明直通原图 |
| `BLC_OFFSET` | `0x08` | `RW (Shadow)` | 黑电平校正偏置（默认 `0x00`）。`[4:0]` R/B 通道减去的黑电平值（G 通道等比例减 `BLC_OFFSET << 1`，下溢钳位至 0）；`[7:5]` 保留 |
| `DPC_THRESH` | `0x09` | `RW (Shadow)` | 1×3 坏点/椒盐检测阈值（默认 `0x06`）。`[4:0]` 同向尖峰门限（R/B 用 `th`，G 用 `th << 1`）；`[7:5]` 保留 |
| `GAIN_R` | `0x0A` | `RW (Shadow)` | R 通道增益系数（默认 `0x04` = `1.00×`）。`[3:0]` Q2.2 移位加增益（实际倍率 = `GAIN_R / 4`，范围 `0.00×`–`3.75×`，步进 `0.25×`）；`[7:4]` 保留 |
| `GAIN_G` | `0x0B` | `RW (Shadow)` | G 通道增益系数（默认 `0x04` = `1.00×`）。`[3:0]` Q2.2 移位加增益（实际倍率 = `GAIN_G / 4`）；`[7:4]` 保留 |
| `GAIN_B` | `0x0C` | `RW (Shadow)` | B 通道增益系数（默认 `0x04` = `1.00×`）。`[3:0]` Q2.2 移位加增益（实际倍率 = `GAIN_B / 4`）；`[7:4]` 保留 |
| `GAMMA_SHARP` | `0x0D` | `RW (Shadow)` | Gamma 曲线与锐化强度配置（默认 `0x05`）。`[1:0] gamma_sel`：`00`=Linear，`01`=sRGB Gamma，`10`=Night Vision 夜视，`11`=High Contrast S 曲线；`[3:2] sharp_k`：锐化系数（`00`=0，`01`=1/4，`10`=1/2，`11`=1×）；`[5:4] sharp_coring`：锐化防噪门限（`00`=0，`01`=1，`10`=2，`11`=4）；`[7:6]` 保留 |
| `AE_TARGET_LO` | `0x0E` | `RW` | Auto-AE 目标亮度下限（默认 `0x60` ≈ 38%）。`[7:0]` 帧均亮度低于此值时，下一帧 Auto-AE 增益偏置 +1 |
| `AE_TARGET_HI` | `0x0F` | `RW` | Auto-AE 目标亮度上限（默认 `0xA0` ≈ 63%）。`[7:0]` 帧均亮度高于此值时，下一帧 Auto-AE 增益偏置 -1（与下限构成迟滞区间防闪烁） |
| `PMU_STATUS` | `0x10` | `RO / W1C` | 系统与电源状态（锁存位复位为 `0`；`cur_vid`、`vdd_ready_sync`、`cap_ok_sync` 为实时状态，复位后读值取决于实际电平）。`[1:0] cur_state`（RO：`00`=SLEEP，`01`=OV_WATCH_LP，`10`=OV_CAPTURE_HP，`11`=VIDEO_DIRECT）；`[3:2] cur_vid`（RO：当前 `vid[1:0]`）；`[4] motion_hit_sticky`（W1C：运动命中锁存）；`[5] frame_done_sticky`（W1C：整帧输出完成且 3A 统计已更新，由 `stats_done` 置位）；`[6] vdd_ready_sync`（RO）；`[7] cap_ok_sync`（RO）。W1C 位同拍置位与清零时**置位优先** |
| `AE_MEAN_RO` | `0x11` | `RO` | 上一帧平均亮度（`0`–`255`，帧尾锁存入常开 `CRU`） |
| `AE_CLIP_HI_RO` | `0x12` | `RO` | 上一帧过曝像素占比：`min(255, n_hi × 256 / N)` 向下取整，`n_hi` 为 `Y8 ≥ 240` 的抽样数，`N` 为抽样总数 |
| `AE_CLIP_LO_RO` | `0x13` | `RO` | 上一帧欠曝像素占比：`min(255, n_lo × 256 / N)` 向下取整，`n_lo` 为 `Y8 ≤ 15` 的抽样数 |
| `AWB_R_MEAN_RO` | `0x14` | `RO` | 上一帧 R 通道均值（`0`–`255`，供主机算灰世界 AWB 回写 `GAIN_R/G/B`） |
| `AWB_G_MEAN_RO` | `0x15` | `RO` | 上一帧 G 通道均值（`0`–`255`） |
| `AWB_B_MEAN_RO` | `0x16` | `RO` | 上一帧 B 通道均值（`0`–`255`） |
| `AE_GAIN_CUR_RO` | `0x17` | `RO` | `[3:0]` 当前片内 Auto-AE 闭环累积生效的增益偏置值（有符号 4-bit 补码 `-8`–`+7`，用于观测收敛）；`[7:4]` 保留 |
| `IRQ_CTRL` | `0x18` | `RW` | 中断使能与 Shadow 更新控制（默认 `0x00`）。`[0] motion_irq_en`、`[1] frame_irq_en`：引脚 `motion_irq` = `(motion_hit_sticky & motion_irq_en) \| (frame_done_sticky & frame_irq_en)`，电平有效，主机清除对应 sticky 位后撤销；`[2] shadow_hold`：`1`=暂停 Shadow 拷贝，用于多寄存器成组更新；`[7:3]` 保留 |
| `CHIP_ID` | `0x1F` | `RO` | 芯片只读签名，固定返回 **`8'hA1`**（用于上电通信自检） |
