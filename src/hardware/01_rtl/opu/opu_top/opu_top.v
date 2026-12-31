// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
module opu_top (
    input wire clk, rst_n, run,
    input wire cfg_opu_test_pat, cfg_force_sleep, cfg_fmt_gray8, cfg_nibble_lsb_first,
    input wire [7:0] cfg_frame_w_div4, cfg_frame_h_div4,
    input wire [15:0] s_axis_tdata,
    input wire s_axis_tvalid,
    output wire s_axis_tready,
    input wire [1:0] s_axis_tuser,
    input wire s_axis_tlast,
    output wire pat_valid, pat_ready, pat_sof, pat_eol,
    output wire [3:0] pix_out,
    output wire out_valid, out_sof,
    output wire [3:0] uio_oe,
    output wire opu_frame_done
);
    wire [15:0] pat_data;
    wire [1:0] pat_user;
    wire [3:0] nib_data;
    wire nib_valid, nib_sof, nib_eol;
    assign pat_sof = pat_user[0];

    opu_test_pat pattern (
        .clk(clk), .rst_n(rst_n), .run(run), .cfg_opu_test_pat(cfg_opu_test_pat),
        .cfg_force_sleep(cfg_force_sleep), .cfg_fmt_gray8(cfg_fmt_gray8),
        .cfg_frame_w_div4(cfg_frame_w_div4), .cfg_frame_h_div4(cfg_frame_h_div4),
        .m_axis_tdata(pat_data), .m_axis_tvalid(pat_valid), .m_axis_tready(pat_ready),
        .m_axis_tuser(pat_user), .m_axis_tlast(pat_eol)
    );
    opu_stream_pack packer (
        .clk(clk), .rst_n(rst_n), .run(run), .cfg_opu_test_pat(cfg_opu_test_pat),
        .cfg_fmt_gray8(cfg_fmt_gray8), .cfg_nibble_lsb_first(cfg_nibble_lsb_first),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tready(s_axis_tready), .s_axis_tuser(s_axis_tuser), .s_axis_tlast(s_axis_tlast),
        .pat_axis_tdata(pat_data), .pat_axis_tvalid(pat_valid), .pat_axis_tready(pat_ready),
        .pat_axis_tuser(pat_user), .pat_axis_tlast(pat_eol),
        .nib_data(nib_data), .nib_valid(nib_valid), .nib_sof(nib_sof), .nib_eol(nib_eol)
    );
    opu_sync_ctrl sync (
        .clk(clk), .rst_n(rst_n), .run(run), .cfg_frame_h_div4(cfg_frame_h_div4),
        .nib_data(nib_data), .nib_valid(nib_valid), .nib_sof(nib_sof), .nib_eol(nib_eol),
        .pix_out(pix_out), .out_valid(out_valid), .out_sof(out_sof),
        .uio_oe(uio_oe), .opu_frame_done(opu_frame_done)
    );
endmodule
`default_nettype wire
