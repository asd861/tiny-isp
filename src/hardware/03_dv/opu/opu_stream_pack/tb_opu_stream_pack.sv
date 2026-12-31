// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_opu_stream_pack;
    wire clk;
    wire [127:0] stim;
    wire [127:0] actual;
    wire s_ready, pat_ready, nib_valid, nib_sof, nib_eol;
    wire [3:0] nib_data;

    vector_driver #(.NAME("opu_stream_pack")) driver (
        .clk(clk), .stim(stim), .actual(actual)
    );

    opu_stream_pack dut (
        .clk(clk),
        .rst_n(stim[40]),
        .run(stim[41]),
        .cfg_opu_test_pat(stim[42]),
        .cfg_fmt_gray8(stim[43]),
        .cfg_nibble_lsb_first(stim[44]),
        .s_axis_tdata(stim[15:0]),
        .s_axis_tvalid(stim[19]),
        .s_axis_tready(s_ready),
        .s_axis_tuser(stim[17:16]),
        .s_axis_tlast(stim[18]),
        .pat_axis_tdata(stim[35:20]),
        .pat_axis_tvalid(stim[39]),
        .pat_axis_tready(pat_ready),
        .pat_axis_tuser(stim[37:36]),
        .pat_axis_tlast(stim[38]),
        .nib_data(nib_data),
        .nib_valid(nib_valid),
        .nib_sof(nib_sof),
        .nib_eol(nib_eol)
    );

    assign actual = {119'd0, pat_ready, s_ready, nib_eol, nib_sof, nib_valid, nib_data};
endmodule

`default_nettype wire
