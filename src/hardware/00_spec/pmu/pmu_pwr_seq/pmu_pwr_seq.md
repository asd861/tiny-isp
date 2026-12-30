# `pmu_pwr_seq` Design Specification

> **Block:** `PMU` (power domain `PD_AON`) · **Status:** RTL implemented, simulated in VCS
> Used twice: once for the camera part (`PD_CAM_RX`), once for the image part (`PD_ISP`).

### File List

| File | Description |
| :---- | :---- |
| `01_rtl/pmu/pmu_pwr_seq/pmu_pwr_seq.v` | Power-up and power-down sequence of one power domain, submodule of `PMU` |
| `03_dv/pmu/pmu_pwr_seq/` | `tb_pmu_pwr_seq.sv` (alone and with `pmu_fsm`; min and max sets), `run_vcs.sh` |

### 1. Functional Description

Part of the chip can be switched off to save energy. Switching must follow a fixed order, otherwise undefined signals reach the parts that stay on, or the switched part starts in a random condition. This block performs that order for one part of the chip.

- Function 1: switch the part on step by step and report when it is ready.
- Function 2: switch the part off step by step and report when it is completely off.
- Function 3: restart the part (reset only, power stays on) when the host asks for it.

### 2. Parameters and Interface Signals

#### 2.1 Parameters

| Parameter | Default Value | Description |
| :---- | :---- | :---- |
| `PWR_WAIT` | `15` | Clocks between closing the power switch and starting the clock (1 to 15) |

#### 2.2 Interface Signals

| Signal | Direction | Width | Description |
| :---- | :---- | :---- | :---- |
| clk | input | 1 | `clk_opp`; runs in every state |
| rst_n | input | 1 | Active-low asynchronous reset |
| req | input | 1 | 1 = the domain shall be on (`otu_req` or `isp_req` of `pmu_fsm`) |
| soft_rst_pulse | input | 1 | From `reglist`: restart the domain |
| on | output | 1 | 1 = domain ready for use |
| off | output | 1 | 1 = domain completely off |
| pwr_en | output | 1 | 1 = power switch closed |
| iso_en | output | 1 | 1 = outputs of the domain are held at 0 |
| clk_en | output | 1 | 1 = clock of the domain runs, to `pmu_clk_gen` |
| dom_rst_n | output | 1 | Reset of the domain, active-low |

### 3. Input Data Layout

- `req` is a level and may change at any time, also in the middle of a sequence. `soft_rst_pulse` is a one-clock pulse. Both are synchronous to `clk`.

### 4. Output Data Layout

- `pwr_en`, `clk_en`, `dom_rst_n` and `iso_en` are levels straight from flops, so they have no glitches. `off` is `NOT pwr_en` and `on` is `NOT iso_en`.

| Step | State | `pwr_en` | `clk_en` | `dom_rst_n` | `iso_en` | `on` | `off` |
| :---: | :---- | :---: | :---: | :---: | :---: | :---: | :---: |
| 0 | `OFF` | 0 | 0 | 0 | 1 | 0 | 1 |
| 1 | `PWR` | **1** | 0 | 0 | 1 | 0 | 0 |
| 2 | `CLK` | 1 | **1** | 0 | 1 | 0 | 0 |
| 3 | `RUN` | 1 | 1 | **1** | 1 | 0 | 0 |
| 4 | `ON` | 1 | 1 | 1 | **0** | 1 | 0 |

### 5. Computation Process

No arithmetic and no pipeline. See section 6.

### 6. State Machine

#### 6.1 Principle

The states form a ladder. While `req` = 1 the block climbs one step at a time; while `req` = 0 it goes down one step at a time. Each step changes exactly one output, so the order is always correct, also when `req` changes half way.

```text
req = 1 :  OFF → PWR → CLK → RUN → ON
req = 0 :  OFF ← PWR ← CLK ← RUN ← ON
```

| Step | Going up | Going down |
| :---- | :---- | :---- |
| `OFF` – `PWR` | Close the power switch, then wait until the voltage is stable | Open the power switch last |
| `PWR` – `CLK` | Start the clock while the reset is active | Stop the clock |
| `CLK` – `RUN` | Release the reset; the outputs have their reset values | Activate the reset |
| `RUN` – `ON` | Only now connect the outputs to the rest of the chip | Disconnect the outputs first |

#### 6.2 Transitions

The four output flops are the state; there is no separate state register. `wait_cnt` has 4 bits. In each clock the first true condition decides the next state:

| From | Condition | To |
| :---- | :---- | :---- |
| `OFF` | `req` = 1 | `PWR` |
| `PWR` | `req` = 0 | `OFF` |
| | `wait_cnt` = `PWR_WAIT` − 1 | `CLK` |
| `CLK` | `req` = 0 | `PWR` |
| | otherwise | `RUN` |
| `RUN` | `req` = 0, or `soft_rst_pulse` = 1 | `CLK` |
| | otherwise | `ON` |
| `ON` | `soft_rst_pulse` = 1 | `CLK` |
| | `req` = 0 | `RUN` |

- `wait_cnt` adds 1 per clock in `PWR` while `req` = 1 and is 0 otherwise, so a climbing block stays in `PWR` for exactly `PWR_WAIT` clocks.
- `soft_rst_pulse` in `ON` activates the reset and the isolation in the same clock (the only transition that changes two outputs). The block then climbs again by itself. In `OFF`, `PWR` and `CLK` the reset is active anyway, so the pulse has no effect.
- Any other combination of the four flops cannot occur; from it the next state is `OFF`, whatever the inputs are.
- `wait_cnt` is 0 at every entry into `PWR`, also when coming down from `CLK`; if `req` returns there, the full wait applies again.

#### 6.3 Timing

| Event | Clock edges |
| :---- | :---: |
| `req` rises in `OFF` until `on` = 1 | `PWR_WAIT` + 3 |
| `req` falls in `ON` until `off` = 1 | 4 |
| `soft_rst_pulse` in `ON` until `on` = 1 again | 3 |

If `soft_rst_pulse` and `req` = 0 come together in `ON`, the pulse wins and `off` = 1 follows after 3 edges instead of 4.

#### 6.4 Rules for the Neighbours

- `pmu_fsm` drops `req` of the image part only when no frame is in progress, so no data is lost.
- `dom_rst_n` changes synchronous to `clk`, the source of the domain clock, so no extra reset synchronizer is needed in the domain.
- If the chip is built without real power switches, `pwr_en` stays unconnected and everything else works the same.
- If real power switches are built later, their staged turn-on and an acknowledge input will be added in this block only; the fixed wait of `PWR_WAIT` clocks is used until then.
- There is no state retention: settings and measurements are kept in `CRU`, which is always on.

### 7. Reset and Size

- Reset puts the block in `OFF`: `pwr_en`, `clk_en`, `dom_rst_n` and `wait_cnt` 0, `iso_en` 1.
- Expected size: 8 flops (4 outputs, `wait_cnt` 4) for each of the two instances.
