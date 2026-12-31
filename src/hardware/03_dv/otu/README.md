# OTU 验证与复跑

[总接口表](../../00_spec/otu/otu.md) · [OTU 实现](../../01_rtl/otu/otu.v) · [Lint 脚本](../../04_lint/scripts/otu_lint.py) · [公共演示](../../../software/ui/spec.md)

## 从仓库根目录运行

使用 Python 3.12，在独立环境安装下列验证依赖。先确保 Icarus Verilog 的 `iverilog` 和 `vvp` 位于 PATH。本地使用 Icarus 13、PySlang 12.3 和 YoWASP Yosys 0.72。已有 Windows 便携工具的环境可设置 `OTU_TOOL_DIR`，其中可含 `ucrt64`、`otu-dv` 与 `synth`。常规安装无需该变量。

```sh
python -m pip install -r src/hardware/03_dv/otu/requirements.txt
python -B src/hardware/03_dv/otu/run.py --full
```

快速回归用 `python -B src/hardware/03_dv/otu/run.py --seed 1234 --rounds 1`。运行中如果任一检查失败，脚本以非零状态退出。只有全流程成功才会输出 `PASS OTU regression`。原始日志、向量、波形和覆盖率网页位于本目录的 `work/` 下。Lint 脚本在 `src/hardware/04_lint/reports/` 中生成本地汇总。

## 验证范围和实测结果

基线为 [tiny-isp ee4c63b](https://github.com/asd861/tiny-isp/tree/ee4c63b5c486fba52c72f614f78f466772c7d9a5)。[寄存器测试台](tb_otu_csr.sv) 包含两个仿真顶层。`tb_otu_csr` 直接驱动 `reglist` 的 APB 接口以覆盖配置、行宽和时序边界。`tb_otu_cru` 通过串行接口配置真实 [CRU](../../01_rtl/cru/cru.v)，将 `in_mux` 的四路相机信号接到 OTU 并验证运动中断。直接视频模式下，测试台保持 OTU 复位，避免把未选中通路的零误解为低有效控制信号。物理 CDC、供电切换以及 PMU 和后端的整机行为仍需系统验证。

按 [CRU 的视频源规则](../../00_spec/cru/in_mux/in_mux.md)，每次 VSYNC 有效和无效均至少持续 2 个内部时钟。以上一帧最后一个有效半字节的采样拍为起点，到下一次原始 VSYNC 有效沿须间隔至少 96 拍。VSYNC 有效后的空闲拍不计入这段间隔。PCLK 模式只在选定的边沿计数据，VSYNC 电平则逐个内部时钟检查。

| 检查 | 本次实测 |
|---|---|
| [CRU 顶层与 OTU](tb_otu_csr.sv) | 经串行写入配置，使用下降沿 PCLK 和低有效 HREF、VSYNC。两帧 4×4 Gray8 黑白图共 32 个像素，4 拍反压，1 次命中。检查帧行标记、运动中断锁存与清除、直接视频模式下未选中通路保持复位 |
| [reglist 与 OTU](tb_otu_csr.sv) | 64 种配置，128 个 8×4 帧，4,096 像素，64 次命中。所有 64 种配置均核对 96 拍的精确边界。另通过 APB 写入并读回 `0x04` 的全部 255 个合法宽度配置。每种宽度输入一帧 4 行灰度图，在像素拼接中间插入 HREF 停顿，逐拍核对共 522,240 个像素的数据与 SOF、TLAST。验证宽高、位序、极性、帧行标记、事件锁存、IRQ、写 1 清除、同拍置位优先和数据通路复位 |
| [OTU 与 SPU 流水线](tb_otu_interfaces.sv) | `tb_otu_spu` 连接真实 SPU 第 0 至 2 级和 3A 统计。同步采样，颜色处理旁路，RGB565 和 Gray8 黑白帧间隔恰为 96 拍。核对 80 个像素、2 次命中、5 次统计完成及均值。另用持续反压制造残帧，检查下一个异常 SOF 触发故障锁定，并在数据通路复位后验证完整帧。`opu_frame_done` 由测试台模拟 |
| [顶层握手与运动检测](tb_otu_interfaces.sv) | 100 个握手像素，6 个完整帧、1 个残帧、19 个阻塞周期、3 次命中。检查数据和帧行标记保持、残帧不更新参考、帧尾阈值及命中脉宽 |
| [Yosys 双拍检查](otu_stream_check.v) | 复位保持释放，检查任意已定义输入与初始状态下，阻塞后下一拍仍保持有效、像素和标志不变，保留位恒为 0。未证明整个系统无丢帧 |
| [随机与定向](run_otu_dv.py) | 主种子 0x51A7，128 组、640 帧、715,062 拍、39,101 个反压周期。两个子模块的过程语句 84/84、if 结果 38/38、三目结果 34/34、显式 case 项 5/5 |
| [采样网格](otu_motion_guard/tb_otu_grid.sv) | 255 种单轴长度、65,280 个局部坐标，19 种画幅、133 个完整帧、19 个被放弃的残帧、1,330 拍停顿。检查样本选择、半帧交换、帧尾更新及漏检情形 |
| [额外挑战](challenge_otu.py) | 种子 0xBEEF 的 320 帧对照通过，8 个故障副本均在逐拍比对时触发预期 FATAL。最大 1020×1020 同步灰度白帧接黑帧共 2,080,800 像素通过 |
| [寄存器翻转](otu_toggle.py) | 两个子模块的寄存器共 365/366 个方向命中。唯一未命中为 prev_valid 从 1 到 0，该状态仅复位时清零 |
| [Golden](../../../software/submodules/otu_dvp_rx/tests/test_dvp_rx.py) | 31 项 OTU 测试通过。检查 95、96、97 拍的边界以及过窄的 VSYNC 脉冲。两个 Python 核心文件语句 176/176，分支 72/72。软件专项 HTML 在 work/golden_html/index.html |

**接口检查**　[OTU Lint](../../04_lint/scripts/otu_lint.py) 对照 ee4c63b 的两份接口表检查接收器 13+1 个端口和运动检测器 11 个端口，核对名称、顺序、方向、位宽与位序。另查本地 17 端口顶层的两个例化及所有连线。联调时 PCLK 非采样沿给出反码和无效控制信号，用于检出极性接反。

**资源与覆盖率**　接收器 60 位、运动检测器 123 位、顶层 0 位，合计 183 位寄存器。工艺映射前未检出锁存器、乘法器或除法器。覆盖率仅统计两个子模块。翻转统计排除复位，复位清除参考有效位另由测试台检查。面积、时序和功耗仍需工艺映射与实际约束。

## 采样限制

默认 160×120 的每个象限原有 4,800 个像素，本版从中固定选取 64 个。接收器仍处理全部像素。采样改变了非均匀画面的检测灵敏度，可能漏检细线或放大采样点处的变化。参见[采样局限](../../00_spec/otu/otu_motion_guard.md)。
