# opu_sync_ctrl Design Specification

### File List

| File | Description |
| :---- | :---- |
| `src/hardware/00_spec/opu/opu_sync_ctrl.md` | 同步输出、行计数和帧完成时序 |
| `src/hardware/00_spec/opu/opu_top.md` | 片级统计接口、休眠和测试帧联调条件 |
| `src/software/submodules/opu_sync_ctrl/behavior.py` | 逐拍参考模型 |
| `src/software/submodules/opu_sync_ctrl/sync_ctrl.py` | 批量参考模型 |
| `src/hardware/01_rtl/opu/opu_sync_ctrl/opu_sync_ctrl.v` | RTL |
| `src/hardware/03_dv/opu/opu_sync_ctrl/` | 自检平台、逐拍验证与结果 |

### 1\. Functional Description

- 接收打包器拆好的 4 位数据，将数据、有效标志和帧首标志一起寄存输出。图像与测试图案使用同一套输出逻辑。
- 每行最后一段有效数据到达时累计一行。在最后一行的最后一段数据送到引脚时，通知统计模块开始计算整帧结果。
- 提供低四位引脚的输出使能请求。顶层常开电路负责断电、隔离和扫描期间的最终保护。

本模块只接收打包器提供的一路数据。由打包器选择正常图像或测试图案。同步控制器没有选源、格式或位序配置，两种来源的完成条件完全一致。

### 2\. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| 无可覆盖参数 | — | 每拍最多接收 4 位，行号为 10 位无符号数，输出流水一级 |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| `clk` | input | 1 | `clk_opp`，上升沿采样 |
| `rst_n` | input | 1 | 低电平屏蔽输出，上升沿同步清状态 |
| `run` | input | 1 | 片级提供的 `isp_active && !scan_en`，扫描信号已经测试模式译码 |
| `cfg_frame_h_div4` | input | 8 | CRU 地址 `0x05`，帧高除以 4，默认 `0x1E` |
| `nib_data` | input | 4 | 打包器输出的当前半字节 |
| `nib_valid` | input | 1 | 本拍半字节有效 |
| `nib_sof` | input | 1 | 第一行第一个像素的第一段 |
| `nib_eol` | input | 1 | 当前行最后一个像素的最后一段 |
| `pix_out` | output | 4 | 至 `uio_out[3:0]`，位序与 `nib_data` 一致 |
| `out_valid` | output | 1 | 至 `uo_out[7]`，接收端本拍应采样 4 位 |
| `out_sof` | output | 1 | 至 `uo_out[6]`，仅帧首有效段置 1 |
| `uio_oe` | output | 4 | 至顶层低四位输出使能，1 驱动，0 高阻 |
| `opu_frame_done` | output | 1 | 内部事件，随最后一行末段有效一拍，送 3A 和电源管理 |

### 3\. Input Data Layout

```text
opu_stream_pack ──► nib_data[3:0], nib_valid, nib_sof, nib_eol
CRU             ──► cfg_frame_h_div4[7:0]  →  H = {cfg_frame_h_div4, 2'b00}
```

接收端没有反压信号。运行时每个 `nib_valid=1` 的上升沿采样一次。前级已经按格式和位序拆分，每个 RGB565 像素有 4 段，Gray8 有 2 段。无效拍的标志一律忽略。`H` 合法范围为 4 至 1020，步长为 4，只允许在 `SLEEP` 改写。

上游保证每行有正确的像素数，每帧有 H 个行尾。此处仅数有效行尾，不重复统计像素或段数，不检查缺段、多段或每行宽度。行尾之后可立即接收下一行。正常源由系统保证帧间消隐，测试源自行安排消隐，本级不插入空拍。

### 4\. Output Data Layout

| 引脚采样拍 | `pix_out` | `out_valid` | `out_sof` | `opu_frame_done` | `uio_oe` |
| :---- | :---- | ----: | ----: | ----: | :---- |
| 停用或复位 | 0 | 0 | 0 | 0 | 0000 |
| 运行间隙或等待帧首 | 0 | 0 | 0 | 0 | 1111 |
| 帧首第一段 | 数据 | 1 | 1 | 0 | 1111 |
| 其余有效段，含非末行行尾 | 数据 | 1 | 0 | 0 | 1111 |
| 最后一行最后一段 | 数据 | 1 | 0 | 1 | 1111 |

表中运行间隙的输出使能保持为 1。`opu_frame_done` 只在芯片内部可见。引脚没有 EOL、LEFT_RAW、帧尾或 ready。外部设备从 `out_sof && out_valid` 当拍开始，按配置的段数拼像素、按已知宽高分行和分帧。`out_valid` 低表示本拍没有数据，不能用下降沿判断行尾。

### 5\. Computation Process

```text
nib_sof, nib_eol, nib_valid ─► 帧内判定、行号更新 ──┐
cfg_frame_h_div4 ───────────────────────────────► 末行末段判定 ─┐
nib_data, nib_sof, 有效段 ────────────────────────────────────► S0 输出寄存
                                                               │
rst_n && run ──► 屏蔽控制与使能请求 ────────────────────────────► 顶层隔离、引脚和帧完成
```

#### 5.1 行计数和帧内状态

| 寄存器 | 位数 | 保留的信息 |
| :---- | ----: | :---- |
| `in_frame` | 1 | 0 等待首段，1 正在接收一帧 |
| `row` | 10 | 当前行号，首行为 0，最高合法行号为 1019 |
| `data_q` | 4 | 下个采样沿送到引脚的数据 |
| `valid_q`, `sof_q`, `done_q` | 3 | 随 `data_q` 一起寄存的有效、帧首及内部帧完成位 |

共 18 位逻辑状态。帧高由配置直接拼接两个低位 0 得到。行号只需一个 10 位加一器和相等比较器，无乘除法器、像素计数器或额外行缓存。用 `next_y == H` 判断当前行是否是末行，行号仅在有效行尾推进。所有表达式使用沿前状态。

```text
active = rst_n && run
accept = active && (H != 0) && nib_valid && (in_frame || nib_sof)
y      = nib_sof ? 10'd0 : row
next_y = y + 10'd1
finish = accept && nib_eol && (next_y == H)
```

1. 当 `!active` 或 `H=0` 时，同步清空 `in_frame`、`row` 和输出寄存器。高度 0 不合法，此时不输出有效数据。
2. 否则，若 `!accept`，保持计数状态。等待首帧期间和每次帧完成后，忽略不带帧首的段。若帧中遇到新的有效帧首，则放弃未完成帧，从新帧第 0 行重新计数，不补发完成事件。
3. 若 `finish`，清零 `in_frame` 和 `row`。其他被接收的段令 `in_frame=1`，有行尾则 `row=next_y`，无行尾则 `row=y`。

#### 5.2 S0 输出寄存与隔离

每个上升沿同时更新 `{data_q, valid_q, sof_q, done_q}`，下一状态为 `{accept ? nib_data : 4'h0, accept, accept && nib_sof, finish}`。有效运行时四个寄存器直接驱动 `{pix_out, out_valid, out_sof, opu_frame_done}`。空拍保持行计数但清除输出，防止完成脉冲被拉长。

`active` 为低时立即屏蔽上述四项及输出使能，丢弃在途段。`uio_oe = active ? 4'hF : 4'h0`。释放停用前须保证停用或复位被时钟采到，或重新执行域复位。域断电时由片级常开逻辑独立保证钳位。

#### 5.3 时序和统计握手

若打包器在上升沿 `n` 收到帧首像素 `0xABCD`，默认彩色高位先发，本级在 `n+1…n+4` 采样 A、B、C、D。下表采用同频接收端的上升沿采样视角。

| 采样沿 | `n+2` | `n+3` | `n+4` | `n+5` |
| :---- | :---- | :---- | :---- | :---- |
| `pix_out` | A | B | C | D |
| `out_valid` | 1 | 1 | 1 | 1 |
| `out_sof` | 1 | 0 | 0 | 0 |

若该字是末行末像素，`out_sof` 四拍全低，`n+4` 接收 D 和 EOL，`n+5` 由接收端采样 D，同时 3A 采样到唯一的 `opu_frame_done`。在 Gray8 下，末像素握手后的 `n+2` 接收末段和 EOL，`n+3` 引脚末段与完成脉冲同时被采样。普通行尾不产生帧完成事件。

测试模式下，片级观察口使用测试源已握手的 SOF、EOL 并屏蔽样本。即使没有有效样本，同步控制器仍按实际发送的行数产生完成事件。该事件只启动 3A 结算。CRU 在 3A 返回 `stats_done` 时才锁存结果。正常休眠请求期间必须排空数据，电源管理须等到 `stats_done` 后才能关断图像域。`cfg_force_sleep` 不直接接 `run`。复位或强制停用打断输出时不产生额外完成事件。

---
