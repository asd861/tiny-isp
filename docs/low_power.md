# `tiny-isp` 低功耗设计规格 (`low_power.md`)

> **返回汇总**：[summary.md](./summary.md) ｜ **全局手册**：[full_info.md](../src/full_info.md)  
> **说明**：本文档记录 `tiny-isp` 的多电源域划分、DVFS 工作点与系统工作模式；DVFS 具体电压/频率待后端时序与功耗评估后定稿。

---

## 1. 大模块 Power Domain 划分

| 名字 | 包含模块 | 描述 |
| :--- | :--- | :--- |
| `PD_AON` | `PMU`, `CRU` | 常开控制与能源管理域（Always-On），采用低漏电 HVT 单元；负责异步 2 线配置、输入模式路由、电源域上下电与 Isolation 时序控制、DVFS 握手、时钟/复位管理以及常开 3A 只读统计缓存 |
| `PD_CAM_RX` | `OTU` | 独立可断电域 1，专用于 OV 摄像头前端 DVP 接收解包与 48-bit 四象限运动守门；在深度休眠（`SLEEP`）及直接视频流模式（`VIDEO_DIRECT_STREAM`）下可彻底断电实现零静态功耗 |
| `PD_ISP` | `SPU`, `OPU` | 独立可断电域 2，主视频流处理与输出域（RVT 单元）；负责全套 Mini-ISP 实时算法、3A 统计及 4-bit 实时视频流打包输出；休眠与静止巡检态下断电，跨界输出经 Isolation 统一钳位为 `0`（双向 IO 呈高阻）；断电前须等 `stats_done`，保证 3A 结果已锁存入 `CRU` |

---

## 2. DVFS 工作点（电压 / 频率）

> *注：具体电压与频率组合先留空，待后续综合与多角 STA 评估后确定。*

| 工作点 | 电压 | 频率 |
| :--- | :---: | :---: |
| `OPP0` | | |
| `OPP1` | | |
| `OPP2` | | |
| `OPP3` | | |

---

## 3. 系统工作模式与各 Domain 上电状态

| 名字 | 各 Domain 上电状态 | 描述 |
| :--- | :--- | :--- |
| `SLEEP` | `PD_AON`: ON<br>`PD_CAM_RX`: OFF<br>`PD_ISP`: OFF | 深度休眠模式；仅常开域保持供电，关断 `cam_xclk` 及后端时钟，仅监听外部唤醒中断（`wake_irq`）、异步配置口（`cfg_sck`）或内部巡检唤醒定时器。复位后默认停在此态（`force_sleep = 1`），此时只有主机清零 `force_sleep` 才能离开 |
| `OV_WATCH_LP` | `PD_AON`: ON<br>`PD_CAM_RX`: ON<br>`PD_ISP`: OFF | OV 模式低功耗巡检态；仅上电 `OTU` 接收摄像头图像并计算 48-bit 四象限亮度签名，画面静止时保持 `PD_ISP` 断电，仅在运动命中时唤醒后端 |
| `OV_CAPTURE_HP` | `PD_AON`: ON<br>`PD_CAM_RX`: ON<br>`PD_ISP`: ON | OV 模式全速处理输出态；由运动命中或 `force_stream=1` 触发，三域全开，摄像头视频流经 `OTU → SPU → OPU` 实时完成 ISP 算法处理并输出视频流 |
| `VIDEO_DIRECT_STREAM` | `PD_AON`: ON<br>`PD_CAM_RX`: OFF<br>`PD_ISP`: ON | 直接视频流模式；`OTU` 所在 `PD_CAM_RX` 彻底物理断电零功耗，外部视频流经 `CRU` 直通 `SPU → OPU` 完成实时 ISP 处理（含左右分屏对比）并输出视频流 |
