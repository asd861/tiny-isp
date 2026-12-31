// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_opu_test_pat;
    wire clk;
    wire [127:0] stim;
    wire [127:0] actual;
    wire [15:0] data;
    wire [1:0] user;
    wire valid, last;

    vector_driver #(.NAME("opu_test_pat")) driver (
        .clk(clk), .stim(stim), .actual(actual)
    );

    opu_test_pat dut (
        .clk(clk),
        .rst_n(stim[20]),
        .run(stim[19]),
        .cfg_opu_test_pat(stim[18]),
        .cfg_frame_w_div4(stim[7:0]),
        .cfg_frame_h_div4(stim[15:8]),
        .cfg_fmt_gray8(stim[16]),
        .cfg_force_sleep(stim[17]),
        .m_axis_tdata(data),
        .m_axis_tvalid(valid),
        .m_axis_tready(stim[21]),
        .m_axis_tuser(user),
        .m_axis_tlast(last)
    );

    assign actual = {108'd0, valid, last, user, data};
endmodule

`default_nettype wire
