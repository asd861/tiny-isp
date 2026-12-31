# `reglist` Design Specification

> **Block:** `CRU` / `csr` (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS
> Host-side protocol and usage notes: [`docs/register_map.md`](../../../../../../docs/register_map.md). The two register tables must always match.

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/cru/csr/reglist/reglist.v` | Register list, submodule of `CRU` |
| `03_dv/cru/csr/reglist/` | `tb_reglist.sv` (min and max sets), `run_vcs.sh` |

### 1. Functional Description

This block is the control panel of the chip: the host writes settings into it and reads status from it, and every other block takes its settings from here. It is always powered.

- Function 1: store the settings and drive them to the other blocks.
- Function 2: apply picture-quality settings only when a new frame starts, so one frame never mixes old and new settings.
- Function 3: remember events and the measurements of the last frame, and raise an interrupt if enabled.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `CHIP_ID` | `8'hA1` | Value read at address `0x1F` |

Address width (6) and data width (8) are fixed by the host protocol.

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| clk | input | 1 | Clock (`clk_opp`) |
| rst_n | input | 1 | Active-low reset |
| psel, penable, pwrite | input | 1 each | Register access control, from `cdc_bridge` |
| paddr | input | 6 | Register address |
| pwdata | input | 8 | Write data |
| prdata | output | 8 | Read data |
| frame_start | input | 1 | New-frame pulse, from `in_mux` |
| motion_hit | input | 1 | Motion event pulse, from `OTU` |
| stats_done | input | 1 | Measurements-valid pulse, from `spu_3a_stats` |
| ae_mean, clip_hi, clip_lo, awb_r_mean, awb_g_mean, awb_b_mean | input | 8 each | Measurements, from `spu_3a_stats` |
| ae_delta | input | 4 | Signed exposure offset, from `spu_3a_stats` |
| cur_state, cur_vid | input | 2 each | Live status, from `PMU` |
| vdd_ready_sync, cap_ok_sync | input | 1 each | Live supply status, from `PMU` |
| cfg_\<field\> | output | field width | One output per field marked "cfg" in the table below, e.g. `cfg_gain_r[3:0]` |
| soft_rst_pulse | output | 1 | Soft-reset pulse, to `PMU` |
| motion_irq | output | 1 | Interrupt level, to pin `uo_out[3]` |

#### 2.3 Register Address Table

Types: **RW** = takes effect one clock after the write. **RW-S** (shadow) = takes effect at the next frame start. **RO** = read-only. **W1C** = event bit, cleared by writing 1.

| Address | Name | Type | Reset | Bits | Output |
| :---: | :---- | :---: | :---: | :---- | :---: |
| `0x00` | `SYS_CTRL` | RW (`[5]` RW-S) | `0x10` | `[0]` ov_mode, `[1]` fmt_gray8, `[2]` auto_wake_en, `[3]` force_stream, `[4]` force_sleep, `[5]` auto_ae_en (RW-S), `[6]` opu_test_pat, `[7]` soft_rst (reads 0, drives `soft_rst_pulse`) | cfg |
| `0x01` | `DVFS_CTRL` | RW | `0x04` | `[1:0]` force_opp_sel, `[2]` dvfs_auto_en, `[7:3]` watch_period_cfg | cfg |
| `0x02` | `CAM_IF_CFG` | RW | `0x01` | `[0]` pclk_en, `[1]` pclk_pol, `[2]` href_pol, `[3]` vsync_pol, `[4]` nibble_lsb_first, `[5]` wake_irq_en, `[6]` cam_xclk_en, `[7]` cam_xclk_sel | cfg |
| `0x03` | `MOTION_THRESH` | RW | `0x10` | `[7:0]` motion_thresh | cfg |
| `0x04` | `FRAME_W_DIV4` | RW | `0x28` | `[7:0]` frame_w_div4 | cfg |
| `0x05` | `FRAME_H_DIV4` | RW | `0x1E` | `[7:0]` frame_h_div4 | cfg |
| `0x06` | `ISP_EN` | RW-S | `0x1F` | `[0]` en_blc, `[1]` en_dpc, `[2]` en_wb, `[3]` en_gamma, `[4]` en_sharp, `[5]` split_demo_en, `[7:6]` fx_mode | cfg |
| `0x07` | `SPLIT_X` | RW-S | `0x28` | `[7:0]` split_x | cfg |
| `0x08` | `BLC_OFFSET` | RW-S | `0x00` | `[4:0]` blc_offset | cfg |
| `0x09` | `DPC_THRESH` | RW-S | `0x06` | `[4:0]` dpc_thresh | cfg |
| `0x0A` | `GAIN_R` | RW-S | `0x04` | `[3:0]` gain_r | cfg |
| `0x0B` | `GAIN_G` | RW-S | `0x04` | `[3:0]` gain_g | cfg |
| `0x0C` | `GAIN_B` | RW-S | `0x04` | `[3:0]` gain_b | cfg |
| `0x0D` | `GAMMA_SHARP` | RW-S | `0x05` | `[1:0]` gamma_sel, `[3:2]` sharp_k, `[5:4]` sharp_coring | cfg |
| `0x0E` | `AE_TARGET_LO` | RW | `0x60` | `[7:0]` ae_target_lo | cfg |
| `0x0F` | `AE_TARGET_HI` | RW | `0xA0` | `[7:0]` ae_target_hi | cfg |
| `0x10` | `PMU_STATUS` | RO / W1C | live | `[1:0]` cur_state, `[3:2]` cur_vid, `[4]` motion_hit_sticky (W1C, reset 0), `[5]` frame_done_sticky (W1C, reset 0), `[6]` vdd_ready_sync, `[7]` cap_ok_sync | — |
| `0x11` | `AE_MEAN_RO` | RO | `0x00` | `[7:0]` ae_mean | — |
| `0x12` | `AE_CLIP_HI_RO` | RO | `0x00` | `[7:0]` clip_hi | — |
| `0x13` | `AE_CLIP_LO_RO` | RO | `0x00` | `[7:0]` clip_lo | — |
| `0x14` | `AWB_R_MEAN_RO` | RO | `0x00` | `[7:0]` awb_r_mean | — |
| `0x15` | `AWB_G_MEAN_RO` | RO | `0x00` | `[7:0]` awb_g_mean | — |
| `0x16` | `AWB_B_MEAN_RO` | RO | `0x00` | `[7:0]` awb_b_mean | — |
| `0x17` | `AE_GAIN_CUR_RO` | RO | `0x00` | `[3:0]` ae_delta (signed; `[7:4]` read 0, not sign-extended) | — |
| `0x18` | `IRQ_CTRL` | RW | `0x00` | `[0]` motion_irq_en, `[1]` frame_irq_en, `[2]` shadow_hold | internal |
| `0x1F` | `CHIP_ID` | RO | `0xA1` | `[7:0]` chip ID | — |

Bits and addresses not listed read 0 and ignore writes.

### 3. Input Data Layout

- Input data and storage format:

| Input | Format | When it is taken |
| :---- | :---- | :---- |
| Register write | 6-bit address, 8-bit data | Clock edge where `psel && penable && pwrite` |
| `frame_start`, `motion_hit`, `stats_done` | One-clock pulses | Every clock edge |
| Measurements | 8-bit unsigned; `ae_delta` 4-bit signed | Only when `stats_done = 1` |
| Live status | Levels | Not stored, read directly |

- Transfer protocol: APB-Lite without wait states. All inputs are already synchronous to `clk`.
- Input data layout diagram:

```text
clock    :  0     1     2     3
psel     :  0     1     1     0
penable  :  0     0     1     0
pwrite   :  -     1     1     -
paddr    :  -    0x0A  0x0A   -
pwdata   :  -    0x06  0x06   -
register : old   old   old   0x06
```

### 4. Output Data Layout

- Output data and storage format:

| Output | Format | When it changes |
| :---- | :---- | :---- |
| `cfg_*` of RW fields | Level, one output per field | One clock after the write |
| `cfg_*` of RW-S fields | Level, one output per field | One clock after `frame_start` |
| `prdata` | 8-bit, unused bits 0 | Combinational from `paddr`, not gated by `psel` or `penable` |
| `soft_rst_pulse` | One-clock pulse | One clock after writing 1 to `SYS_CTRL[7]` |
| `motion_irq` | Level | Follows the event and enable bits |

- Transfer protocol: plain levels, no handshake.
- Output data layout diagram (write `GAIN_R = 6` in the middle of a frame):

```text
clock        :  0    1    2    3    4    5
write        :  0    1    0    0    0    0
written copy :  4    4    6    6    6    6     (also what a read returns)
frame_start  :  0    0    0    1    0    0
cfg_gain_r   :  4    4    4    4    6    6
```

### 5. Computation Process

- No arithmetic and no pipeline. Behaviour rules:
  - **RW-S fields** (`0x06`–`0x0D` and `auto_ae_en`) have two copies. They are the settings that affect every pixel and may change while video is running. The host writes and reads the first; the second drives `cfg_*`. All fields copy together when `shadow_hold = 0` and (`frame_start = 1` or `cur_state` is `SLEEP`, `00`).
  - **Copy timing**: a write in the same clock as a copy waits for the next copy. A change of `shadow_hold` acts from the next clock, so the old value decides a `frame_start` in the same clock. In `SLEEP`, a write reaches `cfg_*` after two clocks.
  - **Soft reset**: writing 1 to `SYS_CTRL[7]` also writes the other bits of the same byte, so the host must send their current values. It does not reset this block.
  - **Event bits**: `motion_hit` sets `motion_hit_sticky`, `stats_done` sets `frame_done_sticky`. If an event and a host clear meet in the same clock, the bit stays set.
  - **Interrupt**: `motion_irq = (motion_hit_sticky && motion_irq_en) || (frame_done_sticky && frame_irq_en)`.
  - **Settings that must change only in `SLEEP`** (`ov_mode`, `fmt_gray8`, `opu_test_pat`, `0x02`, `0x04`, `0x05`) are not protected by hardware; the host must follow the rule.
