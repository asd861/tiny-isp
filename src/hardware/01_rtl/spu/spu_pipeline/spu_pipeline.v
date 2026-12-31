// SPU stages 0 through 2, with frame statistics on the post-WB handshake.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module spu_pipeline (
    input  wire              clk,
    input  wire              rst_n,
    input  wire              cfg_ov_mode,
    input  wire              cfg_fmt_gray8,
    input  wire              cfg_href_pol,
    input  wire              cfg_vsync_pol,
    input  wire              cfg_nibble_lsb_first,
    input  wire        [7:0] cfg_frame_w_div4,
    input  wire        [7:0] cfg_frame_h_div4,
    input  wire              cfg_split_demo_en,
    input  wire        [7:0] cfg_split_x,
    input  wire              cfg_en_blc,
    input  wire              cfg_en_dpc,
    input  wire        [4:0] cfg_blc_offset,
    input  wire        [4:0] cfg_dpc_thresh,
    input  wire              cfg_en_wb,
    input  wire        [3:0] cfg_gain_r,
    input  wire        [3:0] cfg_gain_g,
    input  wire        [3:0] cfg_gain_b,
    input  wire              cfg_auto_ae_en,
    input  wire        [7:0] cfg_ae_target_lo,
    input  wire        [7:0] cfg_ae_target_hi,

    input  wire        [3:0] direct_pix_in,
    input  wire              href,
    input  wire              vsync,
    input  wire       [15:0] otu_axis_tdata,
    input  wire              otu_axis_tvalid,
    output wire              otu_axis_tready,
    input  wire        [1:0] otu_axis_tuser,
    input  wire              otu_axis_tlast,

    output wire       [15:0] m_axis_tdata,
    output wire              m_axis_tvalid,
    input  wire              m_axis_tready,
    output wire        [1:0] m_axis_tuser,  // {LEFT_RAW, SOF}
    output wire              m_axis_tlast,  // EOL

    input  wire              opu_frame_done,
    output wire              stats_done,
    output wire        [7:0] ae_mean,
    output wire        [7:0] clip_hi,
    output wire        [7:0] clip_lo,
    output wire        [7:0] awb_r_mean,
    output wire        [7:0] awb_g_mean,
    output wire        [7:0] awb_b_mean,
    output wire signed [3:0] ae_delta
);
    wire [15:0] unpack_tdata, blc_tdata;
    wire  [1:0] unpack_tuser, blc_tuser;
    wire unpack_tvalid, unpack_tready, unpack_tlast;
    wire blc_tvalid, blc_tready, blc_tlast;

    spu_in_unpack unpack (
        .clk(clk), .rst_n(rst_n),
        .cfg_ov_mode(cfg_ov_mode), .cfg_fmt_gray8(cfg_fmt_gray8),
        .cfg_href_pol(cfg_href_pol), .cfg_vsync_pol(cfg_vsync_pol),
        .cfg_nibble_lsb_first(cfg_nibble_lsb_first),
        .cfg_frame_w_div4(cfg_frame_w_div4), .cfg_frame_h_div4(cfg_frame_h_div4),
        .cfg_split_demo_en(cfg_split_demo_en), .cfg_split_x(cfg_split_x),
        .direct_pix_in(direct_pix_in), .href(href), .vsync(vsync),
        .otu_axis_tdata(otu_axis_tdata), .otu_axis_tvalid(otu_axis_tvalid),
        .otu_axis_tready(otu_axis_tready), .otu_axis_tuser(otu_axis_tuser),
        .otu_axis_tlast(otu_axis_tlast),
        .m_axis_tdata(unpack_tdata), .m_axis_tvalid(unpack_tvalid),
        .m_axis_tready(unpack_tready), .m_axis_tuser(unpack_tuser),
        .m_axis_tlast(unpack_tlast)
    );

    spu_blc_dpc blc (
        .clk(clk), .rst_n(rst_n),
        .cfg_en_blc(cfg_en_blc), .cfg_en_dpc(cfg_en_dpc),
        .cfg_blc_offset(cfg_blc_offset), .cfg_dpc_thresh(cfg_dpc_thresh),
        .s_axis_tdata(unpack_tdata), .s_axis_tvalid(unpack_tvalid),
        .s_axis_tready(unpack_tready), .s_axis_tuser(unpack_tuser),
        .s_axis_tlast(unpack_tlast),
        .m_axis_tdata(blc_tdata), .m_axis_tvalid(blc_tvalid),
        .m_axis_tready(blc_tready), .m_axis_tuser(blc_tuser),
        .m_axis_tlast(blc_tlast)
    );

    // The registered 3A bias is sampled by WB at the next input SOF.
    spu_wb_gain wb (
        .clk(clk), .rst_n(rst_n),
        .cfg_en_wb(cfg_en_wb), .cfg_auto_ae_en(cfg_auto_ae_en),
        .cfg_gain_r(cfg_gain_r), .cfg_gain_g(cfg_gain_g), .cfg_gain_b(cfg_gain_b),
        .ae_delta(ae_delta),
        .s_axis_tdata(blc_tdata), .s_axis_tvalid(blc_tvalid),
        .s_axis_tready(blc_tready), .s_axis_tuser(blc_tuser),
        .s_axis_tlast(blc_tlast),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(m_axis_tready), .m_axis_tuser(m_axis_tuser),
        .m_axis_tlast(m_axis_tlast)
    );

    // The output consumer alone drives ready. 3A observes accepted pixels.
    spu_3a_stats stats (
        .clk(clk), .rst_n(rst_n),
        .snoop_tdata(m_axis_tdata), .snoop_tvalid(m_axis_tvalid),
        .snoop_tready(m_axis_tready), .snoop_tuser(m_axis_tuser),
        .snoop_tlast(m_axis_tlast),
        .cfg_auto_ae_en(cfg_auto_ae_en),
        .cfg_ae_target_lo(cfg_ae_target_lo), .cfg_ae_target_hi(cfg_ae_target_hi),
        .opu_frame_done(opu_frame_done), .stats_done(stats_done),
        .ae_mean(ae_mean), .clip_hi(clip_hi), .clip_lo(clip_lo),
        .awb_r_mean(awb_r_mean), .awb_g_mean(awb_g_mean), .awb_b_mean(awb_b_mean),
        .ae_delta(ae_delta)
    );
endmodule

`default_nettype wire
