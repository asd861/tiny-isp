# `reglist` Design Specification

> **Block:** `CRU` (power domain `PD_AON`) · **Status:** spec draft, RTL planned
> **Register addresses, bit fields and reset values:** [`docs/register_map.md`](../../../../../../docs/register_map.md) (single source of truth, not repeated here)

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/cru/csr/reglist/reglist.v` | (planned) Register bank of `CRU`: configuration storage, frame-synchronous update, status and statistics readback |
| `03_dv/cru/csr/reglist/` | (planned) cocotb tests with a small register reference model |

### 1. Functional Description

This block is the control panel of the chip. The host writes settings into it and reads status from it; every other block takes its settings from here. It is always powered, so settings and the last measured results survive while the image-processing part is switched off.

- Function 1 — Settings storage: keeps every setting the host writes and drives it to the block that uses it.
- Function 2 — Tear-free picture updates: picture-quality settings written in the middle of a frame wait until the next frame starts, so one frame never mixes old and new settings. The host can also hold the update while it changes several settings that belong together.
- Function 3 — Status and results: remembers events (motion seen, frame finished) until the host clears them, raises an interrupt if enabled, and keeps the brightness and colour measurements of the last finished frame.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `ADDR_W` | `6` | Register address width |
| `DATA_W` | `8` | Register data width |
| `CHIP_ID` | `8'hA1` | Value returned at address `0x1F` |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| clk | input | 1 | Clock (`clk_opp`); must keep running in `SLEEP` |
| rst_n | input | 1 | Active-low reset (always-on domain) |
| psel / penable / pwrite | input | 1 / 1 / 1 | APB-Lite control from `cru_cdc_bridge`; no wait states, no error response |
| paddr | input | 6 | Register address |
| pwdata | input | 8 | Write data |
| prdata | output | 8 | Read data, combinational from `paddr` |
| frame_start | input | 1 | One-clock pulse on the active edge of `cam_vsync` (synchronized, polarity corrected, from `cru_in_mux`) |
| cur_state | input | 2 | `PMU` state; `00` = `SLEEP` |
| cur_vid | input | 2 | Voltage request currently driven by `PMU` |
| vdd_ready_sync / cap_ok_sync | input | 1 / 1 | Synchronized supply status from `PMU` |
| motion_hit | input | 1 | Event pulse from `OTU` (isolated to 0 when off) |
| stats_done | input | 1 | Pulse from `spu_3a_stats`: results valid (isolated to 0 when off) |
| ae_mean / clip_hi / clip_lo | input | 8 / 8 / 8 | Statistics from `spu_3a_stats` |
| awb_r_mean / awb_g_mean / awb_b_mean | input | 8 / 8 / 8 | Statistics from `spu_3a_stats` |
| ae_delta | input | 4 (signed) | Automatic-exposure offset from `spu_3a_stats` |
| cfg_* (immediate) | output | see register map | One output per field of `0x00`–`0x05`, `0x0E`, `0x0F`, e.g. `cfg_ov_mode`, `cfg_frame_w_div4[7:0]` |
| cfg_* (shadow) | output | see register map | Active copy of each field of `0x06`–`0x0D`, e.g. `cfg_gain_r[3:0]` |
| soft_rst_pulse | output | 1 | One-clock pulse to `PMU` when 1 is written to `SYS_CTRL[7]` |
| motion_irq | output | 1 | Interrupt level to pin `uo_out[3]` |

### 3. Input Data Layout

All inputs are synchronous to `clk`; `cru_cdc_bridge`, `cru_in_mux` and `PMU` synchronize them before they arrive, so this block contains no synchronizers.

- Input data:

  | Group | Signals | How the block takes it |
  | :---- | :---- | :---- |
  | Register writes and reads | `psel`, `penable`, `pwrite`, `paddr`, `pwdata` | Stored on the clock edge where `psel && penable && pwrite` |
  | Event pulses | `frame_start`, `motion_hit`, `stats_done` | High for exactly one clock per event; acted on at that clock edge |
  | Statistics | `ae_mean`, `clip_*`, `awb_*`, `ae_delta` | Sampled only on the clock edge where `stats_done = 1`; ignored otherwise |
  | Live status | `cur_state`, `cur_vid`, `vdd_ready_sync`, `cap_ok_sync` | Not stored; passed to the read select |

- Storage format (bit width, arrangement): 8-bit registers, fields as in `docs/register_map.md`.
- Transfer protocol: APB-Lite without wait states (no `pready`, no `pslverr`).
- Input data layout diagram:

```text
clock      :  0      1      2      3
psel       :  0      1      1      0
penable    :  0      0      1      0
pwrite     :  -      1      1      -
paddr      :  -     0x0A   0x0A    -
pwdata     :  -     0x06   0x06    -
register   : old    old    old    0x06     (stored at the edge that ends clock 2)

stats_done :  0      0      1      0
ae_mean    :  x      x     0x58    x
AE_MEAN_RO : old    old    old    0x58     (stored at the edge that ends clock 2)
```

### 4. Output Data Layout

- Output data:

  | Group | Signals | How the block drives it |
  | :---- | :---- | :---- |
  | Immediate settings | `cfg_*` of `0x00`-`0x05`, `0x0E`, `0x0F` | Directly from the register; new value one clock after the write |
  | Frame-synchronous settings | `cfg_*` of `0x06`-`0x0D` | Directly from the active copy; new value one clock after `frame_start` |
  | Read data | `prdata` | Combinational select from `paddr`; `cru_cdc_bridge` captures it when `psel && penable && !pwrite` |
  | Soft reset | `soft_rst_pulse` | Registered, high for one clock |
  | Interrupt | `motion_irq` | Level; AND-OR of sticky bits and enable bits |

- Storage format (bit width, arrangement): each setting is its own output, not a packed byte. `prdata` is a full byte with reserved bits 0.
- Transfer protocol: settings are plain levels without handshake; receivers run on the same `clk_opp` source and use them directly. Outputs into a powered-down domain need no isolation because this block is always on.
- Output data layout diagram:

```text
clock          :  0    1    2    3    4    5    6
write GAIN_R=6 :  0    1    0    0    0    0    0
pending GAIN_R :  4    4    6    6    6    6    6
frame_start    :  0    0    0    0    1    0    0
cfg_gain_r     :  4    4    4    4    4    6    6     (to spu_wb_gain)
prdata @0x0A   :  4    4    6    6    6    6    6     (returns pending)
```

### 5. Computation Process

- Complete module block diagram:

```mermaid
flowchart LR
    APB["APB-Lite"] --> DEC["Write decode"]
    DEC --> IMM["Immediate registers"] --> CFG["cfg_* outputs"]
    DEC --> PEND["Pending registers<br/>0x06-0x0D"]
    PEND -->|"frame_start or SLEEP,<br/>shadow_hold = 0"| ACT["Active registers"] --> CFG
    EVT["motion_hit / stats_done"] --> STK["Sticky bits"] --> IRQ["motion_irq"]
    STAT["3A results"] -->|"stats_done"| RO["Result registers"]
    IMM --> RD["Read select"]
    PEND --> RD
    STK --> RD
    RO --> RD
    RD --> PR["prdata"]
```

- Stage 1 (Step S0) — Write decode:
  - Input data: APB-Lite write.
  - Computation: update the addressed register; ignore reserved bits, read-only registers and unused addresses. Writing 1 to `SYS_CTRL[7]` stores nothing and pulses `soft_rst_pulse` for one clock.
  - Output data: immediate registers, pending registers, `soft_rst_pulse`.
  - Hardware diagram: see block diagram (Write decode).
- Stage 2 (Step S1) — Shadow update:
  - Input data: pending registers, `frame_start`, `cur_state`, `shadow_hold`.
  - Computation: `if (!shadow_hold && (frame_start || cur_state == SLEEP)) active <= pending`, all fields in the same clock. If a write lands in the same clock as the copy, the old pending value is copied and the new one waits for the next copy.
  - Output data: active registers.
  - Hardware diagram: see block diagram (Pending registers, Active registers).
- Stage 3 (Step S2) — Events and results:
  - Input data: `motion_hit`, `stats_done`, statistics.
  - Computation:
    ```text
    motion_hit_sticky <= motion_hit | (motion_hit_sticky & ~clear[4])     set wins over clear
    frame_done_sticky <= stats_done | (frame_done_sticky & ~clear[5])
    clear[i] = write to 0x10 with pwdata[i] = 1
    motion_irq = (motion_hit_sticky & motion_irq_en) | (frame_done_sticky & frame_irq_en)
    if (stats_done) result registers <= statistics
    ```
    Statistics are sampled only while `stats_done` is 1, so the zeros forced on these wires at power-down are never stored.
  - Output data: sticky bits, `motion_irq`, result registers.
  - Hardware diagram: see block diagram (Sticky bits, Result registers).
- Stage 4 (Step S3) — Read select:
  - Input data: `paddr`, all registers, live status.
  - Computation: select one byte. `0x06`–`0x0D` return the pending value; `0x10` combines live status and sticky bits; unused addresses and reserved bits return 0. Reading has no side effects.
  - Output data: `prdata`, captured by `cru_cdc_bridge`.
  - Hardware diagram: see block diagram (Read select).

---

### Appendix: Size Estimate and Checks

| Group | Flip-flops |
| :--- | :---: |
| Immediate settings `0x00`–`0x05` + soft-reset pulse | 46 + 1 |
| Pending + active copies `0x06`–`0x0D` | 44 + 44 |
| `AE_TARGET_LO/HI`, `IRQ_CTRL` | 16 + 3 |
| Sticky bits | 2 |
| 3A results `0x11`–`0x17` | 52 |
| **Total** | **208** |

Checks to cover: reset value of every register; random write/read against the reference model; shadow copy on `frame_start`, in `SLEEP` and with `shadow_hold`; write in the same clock as the copy; sticky set and clear in the same clock; statistics ignored without `stats_done`; unused addresses.
