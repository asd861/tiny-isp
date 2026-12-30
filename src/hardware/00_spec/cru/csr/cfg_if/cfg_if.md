# `cfg_if` Design Specification

> **Block:** `CRU` / `csr` (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS
> Host-side protocol: [`docs/register_map.md`](../../../../../../docs/register_map.md) §1

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/cru/csr/cfg_if/cfg_if.v` | Two-wire serial interface, submodule of `CRU` |
| `03_dv/cru/csr/cfg_if/` | `tb_cfg_if.sv` (min and max sets), `run_vcs.sh` |

### 1. Functional Description

This block is the chip's configuration port. The host talks to the chip over two wires, a clock and a shared data line. This block collects the bits of a request and passes the complete request on; for a read, it sends the answer back on the same data line.

- Function 1: receive a write request (address and data) and pass it on only if its end marker is correct.
- Function 2: receive a read request (address), then send back the eight data bits.
- Function 3: drive the shared data line only while sending read data.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

None. The frame format is fixed.

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| cfg_sck | input | 1 | Serial clock from the host (`uio_in[4]`); the only clock of this block, may stop at any time |
| rst_n | input | 1 | Active-low asynchronous reset; `cfg_sck` must be low when it is released. `cdc_bridge` must be reset together with this block |
| sio_in | input | 1 | Serial data in (`uio_in[5]`) |
| sio_out | output | 1 | Serial data out (`uio_out[5]`); 0 whenever `sio_oe` = 0 |
| sio_oe | output | 1 | 1 = the chip drives the data line (`uio_oe[5]`) |
| wr_req_tog | output | 1 | Changes level once for each accepted write, to `cdc_bridge` |
| rd_req_tog | output | 1 | Changes level once for each read, to `cdc_bridge` |
| req_addr | output | 6 | Register address of the request |
| req_wdata | output | 8 | Write data of the request |
| rd_data | input | 8 | Read data from `cdc_bridge` (`clk_opp` domain) |

### 3. Input Data Layout

- Input data: serial write and read frames on `sio_in`; parallel `rd_data`.
- Storage format: one bit per `cfg_sck` period, most significant bit first. Frame format in section 6.
- Transfer protocol:
  - `sio_in` is sampled on the **rising** edge of `cfg_sck`. Its value has no effect in bits 8 to 18 of a read frame.
  - `rd_data` is sampled on the **falling** edges after bits 9 to 16 of a read frame, and ignored at all other times. It is not synchronized here; `cdc_bridge` must keep it stable from before the first to after the last of these edges.
- Input data layout diagram: see section 6.

### 4. Output Data Layout

- Output data and storage format:

| Output | Format | When it changes |
| :---- | :---- | :---- |
| `wr_req_tog` | Toggle | Rising edge of bit 16, only if STOP = 1 |
| `rd_req_tog` | Toggle | Rising edge of bit 7 of a read frame |
| `req_addr` | 6 bits, parallel | Shifts at the rising edges of bits 2 to 7 of every frame |
| `req_wdata` | 8 bits, parallel | Shifts at the rising edges of bits 8 to 15 of a write frame; unchanged in a read frame |
| `sio_oe` | Level | Read frame only: 1 at the **falling** edge after bit 9; 0 at the falling edge after bit 17 |
| `sio_out` | Serial, `rd_data[7]` first | Falling edges after bits 9 to 16; 0 at the falling edge after bit 17 |

- Transfer protocol: toggle request, no answer signal; the frame timing guarantees enough time (section 7.3).
  - Shifting is `{old[MSB-1:0], sio_in}`, so the partly shifted values are visible on the outputs. Between shifts both registers hold their value.
  - Write: address and data are complete at least one period before `wr_req_tog` changes. The earliest later change of `req_addr` is bit 2 of the next frame, three rising edges (at least 24 `clk_opp` clocks) after the toggle.
  - Read: the last address bit and `rd_req_tog` change at the same rising edge. `req_addr` then holds until bit 2 of the next frame.
  - A discarded write still leaves its address and data on `req_addr` and `req_wdata`; only the toggle is missing.
- Output data layout diagram: see section 6.

### 5. Computation Process

No arithmetic and no pipeline. Serial bits are shifted into address and data registers under control of the state machine in section 7.

### 6. Serial Protocol

#### 6.1 Electrical and Timing Rules

- Two wires: `cfg_sck` (host to chip) and `cfg_sio` (shared). Idle level: `cfg_sck` = 0, `cfg_sio` = 1.
- The sender changes data on the falling edge; the receiver samples on the rising edge. This holds in both directions.
- "Rising edge of bit n" is the edge that samples bit n. "Falling edge after bit n" is the next falling edge.
- `cfg_sck` is at most `clk_opp / 8`. It may be slower or pause at any point, high or low; all outputs hold during a pause.
- While idle, bits with value 1 are ignored; the first 0 is START. A new frame may follow directly after the last bit (bit 16 or 18). The last bit itself is never taken as START, even if it is 0.

#### 6.2 Frame Format

| Bit | Write frame (17 bits) | Read frame (19 bits) |
| :---: | :---- | :---- |
| 0 | START = 0 | START = 0 |
| 1 | 0 (write) | 1 (read) |
| 2–7 | ADDR[5:0] | ADDR[5:0] |
| 8–9 | WDATA[7:6] | turnaround: nobody drives |
| 10–15 | WDATA[5:0] | RDATA[7:2], driven by the chip |
| 16 | STOP: 1 = accept, 0 = discard | RDATA[1], driven by the chip |
| 17 | — | RDATA[0], driven by the chip |
| 18 | — | STOP = 1, value not checked |

#### 6.3 Examples

```text
Write 0x06 to GAIN_R (0x0A):
bit   : 0      1   2 3 4 5 6 7   8 9 10 11 12 13 14 15   16
value : 0      0   0 0 1 0 1 0   0 0 0  0  0  1  1  0    1
        START  WR  ADDR = 0x0A   WDATA = 0x06            STOP
                                                         ^ wr_req_tog changes

Read CHIP_ID (0x1F), answer 0xA1:
bit   : 0      1   2 3 4 5 6 7   8 9    10 11 12 13 14 15 16 17   18
value : 0      1   0 1 1 1 1 1   Z Z    1  0  1  0  0  0  0  1    1
        START  RD  ADDR = 0x1F   TURN   RDATA = 0xA1              STOP
                             ^ rd_req_tog changes
driver: host ................ |  none | chip .................... | host
```

#### 6.4 Loss of Synchronization

If noise makes host and chip disagree about the bit position, the host sends at least 20 clocks with the line at 1. Any frame ends within 18 clocks, so the chip is then idle. If the chip was in a read frame, or takes the ones as a read command, it still drives the line for up to 8 of these clocks.

If the lost frame looked like a write, the ones are taken as data and as a valid STOP, so **one wrong register write is possible** during the recovery. After a recovery the host must write all its settings again.

### 7. State Machine

#### 7.1 States

The state is held in a 5-bit counter `cnt` (number of bits received in this frame, so bit n is sampled while `cnt` = n) and the stored read/write bit `is_read`. There is no separate state register.

| State | `cnt` | `is_read` | Action on the rising edge | Next |
| :---- | :---: | :---: | :---- | :---- |
| IDLE | 0 | – | Wait | `sio_in` = 0: CMD; otherwise stay |
| CMD | 1 | – | Store `sio_in` in `is_read` | ADDR |
| ADDR | 2–7 | – | Shift `sio_in` into `req_addr`; at 7 and `is_read` = 1, toggle `rd_req_tog` | After 7: WDATA or TURN |
| WDATA | 8–15 | 0 | Shift `sio_in` into `req_wdata` | After 15: WSTOP |
| WSTOP | 16 | 0 | If `sio_in` = 1, toggle `wr_req_tog` | IDLE |
| TURN | 8–9 | 1 | None | After 9: RDATA |
| RDATA | 10–17 | 1 | None (the host samples) | After 17: RSTOP |
| RSTOP | 18 | 1 | None | IDLE |

`cnt` goes up by 1 on every rising edge of a frame and returns to 0 after the last bit. All other combinations (`cnt` 17–18 with `is_read` = 0, `cnt` 19–31) cannot occur; from them the next rising edge sets `cnt` to 0 and changes nothing else.

`is_read` changes only in CMD, so it keeps the last frame's value while idle.

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> IDLE: sio = 1
    IDLE --> CMD: sio = 0
    CMD --> ADDR
    ADDR --> WDATA: 6 bits, write
    ADDR --> TURN: 6 bits, read
    WDATA --> WSTOP: 8 bits
    WSTOP --> IDLE
    TURN --> RDATA: 2 bits
    RDATA --> RSTOP: 8 bits
    RSTOP --> IDLE
```

#### 7.2 Data Line Control (falling edge)

`sio_out` and `sio_oe` are the only falling-edge flops. On each falling edge, using the value of `cnt` after the last rising edge:

- `is_read` = 1 and `cnt` = 10 to 17: `sio_oe` = 1, `sio_out` = `rd_data[17 - cnt]`.
- Otherwise: `sio_oe` = 0, `sio_out` = 0.

```text
bit sampled (rising edge)  :  8   9    10   11  ...  16   17   18
cnt after that edge        :  9   10   11   12  ...  17   18   0
sio_oe after next falling  :  0   1    1    1   ...  1    0    0
sio_out after next falling :  0   D7   D6   D5  ...  D0   0    0
```

The host samples D7 at the rising edge of bit 10 and D0 at the rising edge of bit 17.

#### 7.3 Reset and Timing

- Reset puts `cnt`, `is_read`, both toggles, `req_addr`, `req_wdata`, `sio_oe` and `sio_out` to 0 at once, without a clock, so the block is idle and the line is released. A frame cut by reset is lost: the next 0 sampled after reset is a START.
- Because the toggles return to 0, `cdc_bridge` would see a false request if it were not reset too.
- From the rising edge of bit 7 to the falling edge after bit 9 there are 2.5 periods (50 % duty), i.e. at least 20 `clk_opp` clocks, for `cdc_bridge` to return the read data.
