# opu_top Design Specification

### File List

| File | Description |
| :---- | :---- |
| `src/hardware/00_spec/opu/opu_top.md` | OPU 集成边界、逐端口连线和片级 3A 接口约定 |
| `src/hardware/00_spec/opu/opu_test_pat.md` | 测试图案、握手及帧间消隐 |
| `src/hardware/00_spec/opu/opu_stream_pack.md` | 正常源与测试源的选择、反压和数据拆分 |
| `src/hardware/00_spec/opu/opu_sync_ctrl.md` | 引脚时序、行计数和帧完成 |

### 1\. Functional Description

输出处理单元接收正常图像，或用内部测试图案检查输出通路。两路共用打包和同步电路。每帧最后一段被送出时通知统计模块。测试期间另引出图案的握手和行帧标记，供片级统计接口观察。

本层仅实例化并连接三个子模块。源选择、就绪信号分配均在打包器内完成。运行许可由片级控制逻辑提供，统计观察源的选择由片级集成逻辑完成。该设计不增加寄存器地址或芯片外部引脚。

### 2\. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| 无可覆盖参数 | — | 本层没有寄存器、计数器、组合运算或额外流水延迟 |

#### 2.2 Interface Signals

方向以 `opu_top` 为准。同一行出现多个信号时列出各自位宽。工作时钟均为 `clk_opp`。

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk`, `rst_n`, `run` | input | 各 1 | 三个实例共用时钟、低有效域复位和运行许可 |
| `cfg_opu_test_pat` | input | 1 | `0x00[6]`，送测试源和打包器 |
| `cfg_force_sleep` | input | 1 | `0x00[4]`，送测试源，禁止启动新帧 |
| `cfg_fmt_gray8` | input | 1 | `0x00[1]`，送测试源和打包器 |
| `cfg_nibble_lsb_first` | input | 1 | `0x02[4]`，送打包器 |
| `cfg_frame_w_div4` | input | 8 | `0x04`，仅送测试源 |
| `cfg_frame_h_div4` | input | 8 | `0x05`，送测试源和同步控制器 |
| `s_axis_tdata`, `s_axis_tvalid`, `s_axis_tuser`, `s_axis_tlast` | input | 16、1、2、1 | 正常源，接 `spu_sharpen_fx.m_axis_*` |
| `s_axis_tready` | output | 1 | 从打包器直接返回正常源 |
| `pat_valid`, `pat_ready`, `pat_sof`, `pat_eol` | output | 各 1 | 片内观察线。`pat_ready` 是打包器反馈的副本，不允许观察者驱动 |
| `pix_out`, `out_valid`, `out_sof`, `uio_oe` | output | 4、1、1、4 | 同步控制器的引脚数据、有效、帧首和低四位使能请求 |
| `opu_frame_done` | output | 1 | 送 3A 和 PMU 的片内帧完成事件 |

### 3\. Input Data Layout

正常输入与内部测试流都采用 `tdata[15:0]={R5,G6,B5}`、`tuser[1:0]={LEFT_RAW,SOF}`、`tlast=EOL`。每个 `tvalid && tready` 的上升沿传送一个完整像素。Gray8 模式的内部数据仍为 RGB565。

测试源、格式、位序、宽高及输入模式只在确认进入 `SLEEP` 后更改。测试时建议使用直接视频模式 `cfg_ov_mode=0`，停止外部喂数，保持扫描测试 `test_mode=0`。片级提供 `run=isp_active && !scan_en`，其中 `scan_en` 必须经测试模式译码。正常视频中的 `ui_in[1]` 为数据位，不得直连扫描控制。`cfg_force_sleep` 与 `run` 相互独立。

### 4\. Output Data Layout

`pix_out[3:0]`、`out_valid`、`out_sof` 分别经隔离接 `uio_out[3:0]`、`uo_out[7]`、`uo_out[6]`。`uio_oe[3:0]` 由常开控制逻辑做最终隔离。运行时每个有效拍传 4 位，主机依据格式及宽高恢复图像。测试帧和正常帧使用同一组引脚及完成事件。

`pat_valid`、`pat_ready`、`pat_sof`、`pat_eol` 反映测试**像素**接口的当前值。它们比引脚的首段更早出现。观察方必须同时看到 `pat_valid && pat_ready` 才能计一次像素，禁止将被反压时保持多拍的 `pat_sof` 当成多次帧首。

### 5\. Computation Process

#### 5.1 实例与连线

```text
                           OPU 顶层
正常图像 s_axis_* ────────────────────► ┌───────────────────────────┐
                                       │ opu_stream_pack           │
opu_test_pat.m_axis_* ── pat_axis_* ──►│ 选一路 → 单像素槽 → 拆位  │
                         │             └─────────────┬─────────────┘
                         │                           │ nib_*
                         │                           ▼
                         │                     opu_sync_ctrl ──► 引脚请求
                         │                           └─────────► opu_frame_done
                         └─► 四根观察线 ──► 片级 3A 观察口适配
```

| 驱动端 | 连接端 |
| :---- | :---- |
| `opu_top.s_axis_tdata/tvalid/tuser/tlast` | `opu_stream_pack.s_axis_tdata/tvalid/tuser/tlast` |
| `opu_stream_pack.s_axis_tready` | `opu_top.s_axis_tready` |
| `opu_test_pat.m_axis_tdata/tvalid/tuser/tlast` | `opu_stream_pack.pat_axis_tdata/tvalid/tuser/tlast` |
| `opu_stream_pack.pat_axis_tready` | `opu_test_pat.m_axis_tready` 和 `opu_top.pat_ready` |
| `opu_test_pat.m_axis_tvalid/tuser[0]/tlast` | `opu_top.pat_valid/pat_sof/pat_eol` |
| `opu_stream_pack.nib_data/nib_valid/nib_sof/nib_eol` | `opu_sync_ctrl` 的同名输入，不设 ready |
| `opu_sync_ctrl.pix_out/out_valid/out_sof/uio_oe/opu_frame_done` | `opu_top` 的同名输出 |

配置、时钟及复位按第 2 节直接分发。所有握手反馈均为单一驱动。选源不会增加时钟周期。若打包器在沿 n 接收像素，外部同步接收端在沿 n+2 开始采样。

按逻辑状态位宽估算，测试源 21 位，打包器 21 位，同步控制器 18 位，顶层 0 位，OPU 共 60 位。此数仅用于设计预算，不包含片级控制和隔离电路，最终触发器数量与面积以综合为准。三个实例均不使用乘除法器或行帧缓存。

#### 5.2 片级 3A 观察口约定

在 OPU 边界外，将正常白平衡输出或测试观察线接到 `spu_3a_stats` 的被动观察口。只切换 3A 的输入，不能用 3A 改写握手或驱动上游 ready。

| 3A 输入 | 正常模式 | 测试模式 |
| :---- | :---- | :---- |
| `snoop_tdata` | `wb_tdata` | `16'h0000` |
| `snoop_tvalid` | `wb_tvalid` | `pat_valid` |
| `snoop_tready` | `wb_tready` | `pat_ready` |
| `snoop_tuser` | `wb_tuser` | `{1'b1, pat_sof}` |
| `snoop_tlast` | `wb_tlast` | `pat_eol` |
| `opu_frame_done` | 同步控制器的完成脉冲 | 同一根完成线 |

测试时仅把 3A 看到的 `LEFT_RAW` 固定为 1。实际送入打包器的 `pat_axis_tuser[1]` 固定为 0。单独把数据置零仍会把样本计作全黑图，因此必须同时屏蔽统计资格。

1. 3A 在观察口握手时处理 SOF 与 EOL。有效 SOF 清除上一帧的样本数、分量和、亮度和及过曝欠曝计数。清零不受采样资格限制。位置按握手更新，样本仅在横纵坐标均为偶数且 `LEFT_RAW=0` 时计入。因此测试帧的样本数 N 始终为 0。
2. 最后一个像素握手只代表打包器收到像素。同步控制器在引脚末段有效时产生 `opu_frame_done`。3A 据此启动结算，零样本也须在 64 个 `clk_opp` 周期内返回一次 `stats_done`。OPU 不生成或代替 `stats_done`。
3. 零样本时六项测量结果为 0，不根据零亮度增加增益。自动曝光使能时保持 `ae_delta`。本地集成采用关闭自动曝光时强制为 0 的优先级，该组合须与 3A 负责人核对。CRU 在 `stats_done` 时锁存结果并置位帧完成状态，测试帧会覆盖旧测量值，可能触发已使能的完成中断。
4. 休眠请求期间须排空已启动的帧，保持统计时钟和供电，直到 PMU 收到该帧的 `stats_done`。若帧已结算且没有新帧在途，不应额外等待下一次脉冲。测试源的 SOF 不驱动 CRU 的 `frame_start`。进入测试前应在休眠态准备好配置。

#### 5.3 联调验收条件

- 输入 8×4 测试帧，每帧观察到 32 次像素握手、1 次有效 SOF、4 次有效 EOL、0 个统计样本。正常源 ready 全程为 0。RGB565 输出 128 个有效拍，Gray8 输出 64 个，均只有一次帧首和一次帧完成。
- 首像素受阻时保持数据与标记，握手前不能清零统计。预置非零旧累加值，确认带屏蔽标记的首像素握手仍可清空旧值。重复两帧，逐帧核对 `opu_frame_done`、`stats_done` 和 CRU 更新顺序。
- 对相同 RGB565 序列选择正常源和测试源，比较相同握手序列对应的引脚数据、帧首和帧完成。恢复正常模式后，3A 必须重新观察 WB，第一帧的合格像素须正常参与统计。
- 复位打断当前帧时清空本域状态，不为残帧补发完成事件。普通休眠与复位打断应分别测试。

---
