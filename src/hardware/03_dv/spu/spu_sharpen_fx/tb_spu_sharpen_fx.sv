// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_spu_sharpen_fx;
    wire clk;
    wire [127:0] stim, actual;
    wire [15:0] data;
    wire [1:0] user_bits;
    wire last, valid, ready;

    vector_driver #(.NAME("spu_sharpen_fx")) driver(.clk(clk), .stim(stim), .actual(actual));
    spu_sharpen_fx dut (
        .clk(clk), .rst_n(stim[21]),
        .cfg_en_sharp(stim[22]), .cfg_fx_mode(stim[24:23]),
        .cfg_sharp_k(stim[26:25]), .cfg_sharp_coring(stim[28:27]),
        .s_axis_tdata(stim[15:0]), .s_axis_tuser(stim[17:16]), .s_axis_tlast(stim[18]),
        .s_axis_tvalid(stim[19]), .s_axis_tready(ready),
        .m_axis_tdata(data), .m_axis_tuser(user_bits), .m_axis_tlast(last),
        .m_axis_tvalid(valid), .m_axis_tready(stim[20])
    );

    assign actual = {107'b0, ready, valid, last, user_bits, data};
endmodule

`default_nettype wire
