# SPDX-FileCopyrightText: © 2026 Chongxiang Zhao (NCSU)
# SPDX-License-Identifier: Apache-2.0

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge


@cocotb.test()
async def test_project(dut):
    dut._log.info("Start tiny-isp bring-up test")

    # 24 MHz nominal clock (~42 ns period; use 40 ns integer period in simulation)
    clock = Clock(dut.clk, 40, unit="ns")
    cocotb.start_soon(clock.start())

    # Assert reset
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    await FallingEdge(dut.clk)

    assert int(dut.uo_out.value) == 0
    assert int(dut.uio_out.value) == 0
    assert int(dut.uio_oe.value) == 0

    # Cycle 1 after reset release (cnt_reg = 0 before posedge)
    dut.rst_n.value = 1
    dut.ui_in.value = 0x3A
    dut.uio_in.value = 0x56
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)

    assert int(dut.uio_oe.value) == 0x0F
    assert int(dut.uio_out.value) == 0x6A
    assert int(dut.uo_out.value) == ((0x3A ^ 0x56) + 0) & 0xFF

    # Cycle 2 (cnt_reg = 1 before posedge)
    dut.ui_in.value = 0x15
    dut.uio_in.value = 0x24
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)

    assert int(dut.uio_oe.value) == 0x0F
    assert int(dut.uio_out.value) == 0x45
    assert int(dut.uo_out.value) == ((0x15 ^ 0x24) + 1) & 0xFF

    # When ena == 0, registered outputs hold state
    dut.ena.value = 0
    dut.ui_in.value = 0xFF
    dut.uio_in.value = 0xFF
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)

    assert int(dut.uio_oe.value) == 0x0F
    assert int(dut.uio_out.value) == 0x45
    assert int(dut.uo_out.value) == ((0x15 ^ 0x24) + 1) & 0xFF
