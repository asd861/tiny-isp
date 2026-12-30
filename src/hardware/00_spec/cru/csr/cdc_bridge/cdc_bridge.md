# `cdc_bridge` Design Specification

> **Block:** `CRU` / `csr` (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS
> Neighbours: [`cfg_if`](../cfg_if/cfg_if.md) (requests), [`reglist`](../reglist/reglist.md) (registers)

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/cru/csr/cdc_bridge/cdc_bridge.v` | Clock crossing and register access, submodule of `CRU` |
| `01_rtl/common/sync_2ff.v` | Two-flop synchronizer, used twice |
| `03_dv/cru/csr/cdc_bridge/` | `tb_cdc_bridge.sv` (min and max sets), `run_vcs.sh` |
| `03_dv/cru/csr/chain/` | Test of `cfg_if`, `cdc_bridge` and `reglist` connected together, through the host pins |

### 1. Functional Description

The host interface and the registers run on two unrelated clocks. This block carries each host request safely from one clock to the other, performs the register access, and keeps the answer of a read ready for the host interface.

- Function 1: notice a new write or read request from the other clock.
- Function 2: perform one register access for each request.
- Function 3: hold the data of the last read until the next read.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

None.

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| clk | input | 1 | `clk_opp`; the only clock of this block, must keep running in `SLEEP` |
| rst_n | input | 1 | Active-low asynchronous reset, shared with `cfg_if` |
| wr_req_tog, rd_req_tog | input | 1 each | Request toggles from `cfg_if` (`cfg_sck` domain) |
| req_addr | input | 6 | Request address from `cfg_if` (`cfg_sck` domain) |
| req_wdata | input | 8 | Write data from `cfg_if` (`cfg_sck` domain) |
| rd_data | output | 8 | Data of the last read, to `cfg_if` |
| psel, penable, pwrite | output | 1 each | Register access control, to `reglist` |
| paddr | output | 6 | Register address |
| pwdata | output | 8 | Write data |
| prdata | input | 8 | Read data from `reglist` |

### 3. Input Data Layout

- Input data and storage format: a request is a level change on `wr_req_tog` or `rd_req_tog`, with `req_addr` (and `req_wdata` for a write) in parallel.
- Transfer protocol: `req_addr` and `req_wdata` are already stable when the toggle changes, or change at the same `cfg_sck` edge (last address bit of a read). They then hold for at least 24 clocks.
- Request spacing: at least 64 clocks (8 `cfg_sck` periods), reached by a write followed at once by a read. Write–write is 17 periods, read–write 28, read–read 19.
- Input data layout diagram: see section 7.2.

### 4. Output Data Layout

- Output data and storage format:

| Output | Format | When it changes |
| :---- | :---- | :---- |
| `psel`, `penable` | Level | One two-clock access per request |
| `pwrite`, `paddr`, `pwdata` | Level | At the start of an access; hold until the next one. For a read, `pwdata` is also loaded from `req_wdata`, and `reglist` ignores it |
| `rd_data` | 8 bits | At the end of a read access; holds until the end of the next read; writes never change it |

- Transfer protocol: APB-Lite without wait states towards `reglist`. All outputs come straight from flops. `prdata` does not depend on `psel` or `penable`, so after a new `paddr` it has two clocks to settle; its value at the end of the access counts.
- Output data layout diagram: see section 7.2.

### 5. Computation Process

No arithmetic and no pipeline. See section 6 for the clock crossing and section 7 for the access sequence.

Expected size: 31 flops (2 × 3 toggle, `psel`, `penable`, `pwrite`, 6 `paddr`, 8 `pwdata`, 8 `rd_data`).

### 6. Clock Domain Crossing

| Signal | Direction | Method |
| :---- | :---- | :---- |
| `wr_req_tog`, `rd_req_tog` | `cfg_sck` → `clk` | Two flops in series on `clk`, then a third flop to detect the change |
| `req_addr`, `req_wdata` | `cfg_sck` → `clk` | Not synchronized bit by bit; captured straight into `paddr` and `pwdata` when a change is detected. By then they have been stable for about one clock or more, even if the last address bit arrives one clock later than `rd_req_tog` |
| `rd_data` | `clk` → `cfg_sck` | Not synchronized; stable from before the first to after the last sample of `cfg_if` |

Rules this depends on:

1. `cfg_sck` is at most `clk / 8`, also when `clk` is slowed down.
2. `rd_data` must reach `cfg_if` within 16 clocks (2 `cfg_sck` periods, the worst case for any duty cycle) after `rd_req_tog` changes. It needs about 7: up to 1 for the toggle path, 5 in this block (section 7.2), up to 1 for the `rd_data` path.
3. `cfg_if` and this block are reset together, for at least two clocks, so that a toggle returning to 0 arrives before the reset ends.
4. Static timing: the paths from `cfg_sck` flops to the first synchronizer flops and to the capture flops, and from `rd_data` to `cfg_if`, are limited to one `clk` period of delay (maximum-delay constraint).
5. Both flops of each synchronizer are placed next to each other, with no logic between them.

There is no FIFO and no acknowledge: only one request can be in progress, and each is finished long before the next can arrive.

### 7. State Machine

#### 7.1 States

`psel` and `penable` are the state; there is no separate state register.

The three flops of each toggle shift on every clock, in every state. A change is detected during the one clock in which flops 2 and 3 differ. Any output not named in the action column holds its value.

| State | `psel` | `penable` | Action at the next clock edge | Next |
| :---- | :---: | :---: | :---- | :---- |
| IDLE | 0 | 0 | If a change is detected: load `paddr` from `req_addr` and `pwdata` from `req_wdata`, set `pwrite` = 1 for a write or 0 for a read | SETUP if detected, otherwise IDLE |
| SETUP | 1 | 0 | None | ACCESS |
| ACCESS | 1 | 1 | `pwrite` = 1: `reglist` performs the write. `pwrite` = 0: store `prdata` in `rd_data` | IDLE |

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> SETUP: change detected
    SETUP --> ACCESS
    ACCESS --> IDLE
```

Cases that cannot occur when the rules in section 6 are met, but are still defined: if both changes are detected in the same clock, the write is performed and the read is dropped; a change detected in SETUP or ACCESS is dropped; `psel` = 0 with `penable` = 1 goes to IDLE, all other outputs hold, and a change detected in that clock is dropped. A dropped request is never performed later.

#### 7.2 Timing

Read of `0x1F` after a write; edge 1 is the first edge that sees the new toggle level:

```text
clock edge   :    1     2     3     4     5     6
rd_req_tog   : ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~    (changed before edge 1)
sync flop 1  : ___|~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
sync flop 2  : _________|~~~~~~~~~~~~~~~~~~~~~~~~~
sync flop 3  : _______________|~~~~~~~~~~~~~~~~~~~    (2 and 3 differ from edge 2 to 3: change detected)
psel         : _______________|~~~~~~~~~~~|_______
penable      : _____________________|~~~~~|_______
pwrite       : ~~~~~~~~~~~~~~~|___________________
paddr        :  old           | 0x1F
rd_data      :  old                       | 0xA1
```

A write has the same timing, with `pwrite` = 1 and `pwdata` loaded at edge 3; the register changes at edge 5 and `rd_data` holds.

The access ends at edge 5, at most 5 clocks after the new level reaches flop 1. If the level arrives too close to a clock edge, flop 1 may see it at that edge or only at the next one; both are correct, and the whole sequence starts from the edge that saw it. In simulation without such timing effects, the outputs change exactly at the edges shown.

#### 7.3 Reset

- Reset puts all flops, and so all outputs, to 0 at once, without a clock. `rd_data` stays `0x00` until the first read.
- An access cut by reset is lost and not repeated.
- Both toggles of `cfg_if` are 0 after reset too, so no false request appears; the first request after reset is a change from 0 to 1.
- `rst_n` may be released at any time relative to `clk`: no flop changes until the first request, which comes at least 7 `cfg_sck` periods later.
