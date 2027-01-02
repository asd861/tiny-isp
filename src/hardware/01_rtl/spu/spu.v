// SPDX-License-Identifier: Apache-2.0
// SPU top level (power domain PD_ISP): instances and wires only, no logic.
//
//   spu_pipeline (unpack, BLC/DPC, white balance, 3A) -> spu_gamma_tone
//   -> spu_sharpen_fx -> OPU
//
// Spec: src/hardware/00_spec/spu/spu.md
`timescale 1ns/1ps
`default_nettype none

module spu (
    // clk_isp and isp_rst_n from pmu
    input  wire                clk,
    input  wire                rst_n,

    // Settings from cru
    input  wire                cfg_ov_mode,
    input  wire                cfg_fmt_gray8,
    input  wire                cfg_href_pol,
    input  wire                cfg_vsync_pol,
    input  wire                cfg_nibble_lsb_first,
    input  wire          [7:0] cfg_frame_w_div4,
    input  wire          [7:0] cfg_frame_h_div4,
    input  wire                cfg_split_demo_en,
    input  wire          [7:0] cfg_split_x,
    input  wire                cfg_en_blc,
    input  wire                cfg_en_dpc,
    input  wire          [4:0] cfg_blc_offset,
    input  wire          [4:0] cfg_dpc_thresh,
    input  wire                cfg_en_wb,
    input  wire          [3:0] cfg_gain_r,
    input  wire          [3:0] cfg_gain_g,
    input  wire          [3:0] cfg_gain_b,
    input  wire                cfg_auto_ae_en,
    input  wire          [7:0] cfg_ae_target_lo,
    input  wire          [7:0] cfg_ae_target_hi,
    input  wire                cfg_en_gamma,
    input  wire          [1:0] cfg_gamma_sel,
    input  wire                cfg_en_sharp,
    input  wire          [1:0] cfg_fx_mode,
    input  wire          [1:0] cfg_sharp_k,
    input  wire          [1:0] cfg_sharp_coring,

    // Direct video from cru (in_mux)
    input  wire          [3:0] direct_pix_in,
    input  wire                href,
    input  wire                vsync,

    // Camera video from otu
    input  wire         [15:0] otu_axis_tdata,
    input  wire                otu_axis_tvalid,
    output wire                otu_axis_tready,
    input  wire          [1:0] otu_axis_tuser,
    input  wire                otu_axis_tlast,

    // Processed video to opu_top
    output wire         [15:0] m_axis_tdata,
    output wire                m_axis_tvalid,
    input  wire                m_axis_tready,
    output wire          [1:0] m_axis_tuser,
    output wire                m_axis_tlast,

    // End of frame from opu_top; starts the 3A calculation
    input  wire                opu_frame_done,

    // Measurements to cru; stats_done also to pmu
    output wire                stats_done,
    output wire          [7:0] ae_mean,
    output wire          [7:0] clip_hi,
    output wire          [7:0] clip_lo,
    output wire          [7:0] awb_r_mean,
    output wire          [7:0] awb_g_mean,
    output wire          [7:0] awb_b_mean,
    output wire signed   [3:0] ae_delta
);

    // Linear video: white balance output, also measured by 3A
    wire [15:0] lin_tdata;
    wire        lin_tvalid;
    wire        lin_tready;
    wire  [1:0] lin_tuser;
    wire        lin_tlast;

    // Video after the tone curve
    wire [15:0] gam_tdata;
    wire        gam_tvalid;
    wire        gam_tready;
    wire  [1:0] gam_tuser;
    wire        gam_tlast;

    spu_pipeline u_pipeline (
        .clk                  (clk),
        .rst_n                (rst_n),
        .cfg_ov_mode          (cfg_ov_mode),
        .cfg_fmt_gray8        (cfg_fmt_gray8),
        .cfg_href_pol         (cfg_href_pol),
        .cfg_vsync_pol        (cfg_vsync_pol),
        .cfg_nibble_lsb_first (cfg_nibble_lsb_first),
        .cfg_frame_w_div4     (cfg_frame_w_div4),
        .cfg_frame_h_div4     (cfg_frame_h_div4),
        .cfg_split_demo_en    (cfg_split_demo_en),
        .cfg_split_x          (cfg_split_x),
        .cfg_en_blc           (cfg_en_blc),
        .cfg_en_dpc           (cfg_en_dpc),
        .cfg_blc_offset       (cfg_blc_offset),
        .cfg_dpc_thresh       (cfg_dpc_thresh),
        .cfg_en_wb            (cfg_en_wb),
        .cfg_gain_r           (cfg_gain_r),
        .cfg_gain_g           (cfg_gain_g),
        .cfg_gain_b           (cfg_gain_b),
        .cfg_auto_ae_en       (cfg_auto_ae_en),
        .cfg_ae_target_lo     (cfg_ae_target_lo),
        .cfg_ae_target_hi     (cfg_ae_target_hi),
        .direct_pix_in        (direct_pix_in),
        .href                 (href),
        .vsync                (vsync),
        .otu_axis_tdata       (otu_axis_tdata),
        .otu_axis_tvalid      (otu_axis_tvalid),
        .otu_axis_tready      (otu_axis_tready),
        .otu_axis_tuser       (otu_axis_tuser),
        .otu_axis_tlast       (otu_axis_tlast),
        .m_axis_tdata         (lin_tdata),
        .m_axis_tvalid        (lin_tvalid),
        .m_axis_tready        (lin_tready),
        .m_axis_tuser         (lin_tuser),
        .m_axis_tlast         (lin_tlast),
        .opu_frame_done       (opu_frame_done),
        .stats_done           (stats_done),
        .ae_mean              (ae_mean),
        .clip_hi              (clip_hi),
        .clip_lo              (clip_lo),
        .awb_r_mean           (awb_r_mean),
        .awb_g_mean           (awb_g_mean),
        .awb_b_mean           (awb_b_mean),
        .ae_delta             (ae_delta)
    );

    spu_gamma_tone u_gamma_tone (
        .clk           (clk),
        .rst_n         (rst_n),
        .cfg_en_gamma  (cfg_en_gamma),
        .cfg_gamma_sel (cfg_gamma_sel),
        .s_axis_tdata  (lin_tdata),
        .s_axis_tvalid (lin_tvalid),
        .s_axis_tready (lin_tready),
        .s_axis_tuser  (lin_tuser),
        .s_axis_tlast  (lin_tlast),
        .m_axis_tdata  (gam_tdata),
        .m_axis_tvalid (gam_tvalid),
        .m_axis_tready (gam_tready),
        .m_axis_tuser  (gam_tuser),
        .m_axis_tlast  (gam_tlast)
    );

    spu_sharpen_fx u_sharpen_fx (
        .clk              (clk),
        .rst_n            (rst_n),
        .cfg_en_sharp     (cfg_en_sharp),
        .cfg_fx_mode      (cfg_fx_mode),
        .cfg_sharp_k      (cfg_sharp_k),
        .cfg_sharp_coring (cfg_sharp_coring),
        .s_axis_tdata     (gam_tdata),
        .s_axis_tvalid    (gam_tvalid),
        .s_axis_tready    (gam_tready),
        .s_axis_tuser     (gam_tuser),
        .s_axis_tlast     (gam_tlast),
        .m_axis_tdata     (m_axis_tdata),
        .m_axis_tvalid    (m_axis_tvalid),
        .m_axis_tready    (m_axis_tready),
        .m_axis_tuser     (m_axis_tuser),
        .m_axis_tlast     (m_axis_tlast)
    );

endmodule

`default_nettype wire
