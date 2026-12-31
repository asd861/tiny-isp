// SPDX-License-Identifier: Apache-2.0
// PD_CAM_RX integration boundary. See 00_spec/otu/otu.md.
// Only wiring. The parent supplies the camera config bus and sink readiness.
`timescale 1ns/1ps
`default_nettype none
module otu (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [3:0]  pix_in,
    input  wire        cam_href,
    input  wire        cam_vsync,
    input  wire        cam_pclk,
    input  wire [4:0]  cfg_cam_if,
    input  wire        cfg_fmt_gray8,
    output wire [15:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire [1:0]  m_axis_tuser,
    output wire        m_axis_tlast,
    input  wire [7:0]  cfg_frame_w_div4,
    input  wire [7:0]  cfg_motion_thresh,
    input  wire [7:0]  cfg_frame_h_div4,
    output wire        motion_hit
);
    otu_dvp_rx rx (
        .clk(clk), .rst_n(rst_n), .pix_in(pix_in),
        .cam_href(cam_href), .cam_vsync(cam_vsync), .cam_pclk(cam_pclk),
        .cfg_cam_if(cfg_cam_if), .cfg_fmt_gray8(cfg_fmt_gray8),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(m_axis_tready), .m_axis_tuser(m_axis_tuser),
        .m_axis_tlast(m_axis_tlast), .cfg_frame_w_div4(cfg_frame_w_div4)
    );

    // Observe exactly the transfers accepted downstream, including READY.
    otu_motion_guard guard (
        .clk(clk), .rst_n(rst_n),
        .s_axis_tdata(m_axis_tdata), .s_axis_tvalid(m_axis_tvalid),
        .s_axis_tready(m_axis_tready), .s_axis_tuser(m_axis_tuser),
        .s_axis_tlast(m_axis_tlast), .cfg_motion_thresh(cfg_motion_thresh),
        .cfg_frame_w_div4(cfg_frame_w_div4), .cfg_frame_h_div4(cfg_frame_h_div4),
        .motion_hit(motion_hit)
    );
endmodule
`default_nettype wire
