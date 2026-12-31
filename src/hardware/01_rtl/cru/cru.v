/*
 * cru - top level of the CRU, the always-on control part (PD_AON)
 *
 * Module instances and wires only; there is no logic at this level.
 * Spec: src/hardware/00_spec/cru/cru.md
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module cru #(
    parameter [7:0] CHIP_ID = 8'hA1
) (
    input  wire       clk,              // clk_opp
    input  wire       rst_n,

    // Two-wire serial configuration port
    input  wire       cfg_sck,
    input  wire       sio_in,
    output wire       sio_out,
    output wire       sio_oe,

    // Video pins
    input  wire [3:0] pix_in,
    input  wire       href,
    input  wire       vsync,
    input  wire       cam_pclk,

    // Video to otu_dvp_rx (camera mode)
    output wire [3:0] otu_pix,
    output wire       otu_href,
    output wire       otu_vsync,
    output wire       otu_pclk,

    // Video to spu_in_unpack (direct mode)
    output wire [3:0] spu_pix,
    output wire       spu_href,
    output wire       spu_vsync,

    // One-clock pulse per frame, to pmu_fsm (also used by reglist)
    output wire       frame_start,

    // One-clock event pulses
    input  wire       motion_hit,
    input  wire       stats_done,

    // Measurements, valid when stats_done = 1
    input  wire [7:0] ae_mean,
    input  wire [7:0] clip_hi,
    input  wire [7:0] clip_lo,
    input  wire [7:0] awb_r_mean,
    input  wire [7:0] awb_g_mean,
    input  wire [7:0] awb_b_mean,
    input  wire [3:0] ae_delta,

    // Live status
    input  wire [1:0] cur_state,
    input  wire [1:0] cur_vid,
    input  wire       vdd_ready_sync,
    input  wire       cap_ok_sync,

    // 0x00 SYS_CTRL
    output wire       cfg_ov_mode,
    output wire       cfg_fmt_gray8,
    output wire       cfg_auto_wake_en,
    output wire       cfg_force_stream,
    output wire       cfg_force_sleep,
    output wire       cfg_auto_ae_en,        // shadow
    output wire       cfg_opu_test_pat,
    // 0x01 DVFS_CTRL
    output wire [1:0] cfg_force_opp_sel,
    output wire       cfg_dvfs_auto_en,
    output wire [4:0] cfg_watch_period_cfg,
    // 0x02 CAM_IF_CFG
    output wire       cfg_pclk_en,
    output wire       cfg_pclk_pol,
    output wire       cfg_href_pol,
    output wire       cfg_vsync_pol,
    output wire       cfg_nibble_lsb_first,
    output wire       cfg_wake_irq_en,
    output wire       cfg_cam_xclk_en,
    output wire       cfg_cam_xclk_sel,
    // 0x03 - 0x05
    output wire [7:0] cfg_motion_thresh,
    output wire [7:0] cfg_frame_w_div4,
    output wire [7:0] cfg_frame_h_div4,
    // 0x06 ISP_EN (shadow)
    output wire       cfg_en_blc,
    output wire       cfg_en_dpc,
    output wire       cfg_en_wb,
    output wire       cfg_en_gamma,
    output wire       cfg_en_sharp,
    output wire       cfg_split_demo_en,
    output wire [1:0] cfg_fx_mode,
    // 0x07 - 0x0C (shadow)
    output wire [7:0] cfg_split_x,
    output wire [4:0] cfg_blc_offset,
    output wire [4:0] cfg_dpc_thresh,
    output wire [3:0] cfg_gain_r,
    output wire [3:0] cfg_gain_g,
    output wire [3:0] cfg_gain_b,
    // 0x0D GAMMA_SHARP (shadow)
    output wire [1:0] cfg_gamma_sel,
    output wire [1:0] cfg_sharp_k,
    output wire [1:0] cfg_sharp_coring,
    // 0x0E - 0x0F
    output wire [7:0] cfg_ae_target_lo,
    output wire [7:0] cfg_ae_target_hi,

    output wire       soft_rst_pulse,
    output wire       motion_irq
);

    // cfg_if <-> cdc_bridge
    wire       wr_req_tog;
    wire       rd_req_tog;
    wire [5:0] req_addr;
    wire [7:0] req_wdata;
    wire [7:0] rd_data;

    // cdc_bridge <-> reglist
    wire       psel;
    wire       penable;
    wire       pwrite;
    wire [5:0] paddr;
    wire [7:0] pwdata;
    wire [7:0] prdata;

    cfg_if u_cfg_if (
        .cfg_sck    (cfg_sck),
        .rst_n      (rst_n),
        .sio_in     (sio_in),
        .sio_out    (sio_out),
        .sio_oe     (sio_oe),
        .wr_req_tog (wr_req_tog),
        .rd_req_tog (rd_req_tog),
        .req_addr   (req_addr),
        .req_wdata  (req_wdata),
        .rd_data    (rd_data)
    );

    cdc_bridge u_cdc_bridge (
        .clk        (clk),
        .rst_n      (rst_n),
        .wr_req_tog (wr_req_tog),
        .rd_req_tog (rd_req_tog),
        .req_addr   (req_addr),
        .req_wdata  (req_wdata),
        .rd_data    (rd_data),
        .psel       (psel),
        .penable    (penable),
        .pwrite     (pwrite),
        .paddr      (paddr),
        .pwdata     (pwdata),
        .prdata     (prdata)
    );

    reglist #(
        .CHIP_ID (CHIP_ID)
    ) u_reglist (
        .clk                  (clk),
        .rst_n                (rst_n),
        .psel                 (psel),
        .penable              (penable),
        .pwrite               (pwrite),
        .paddr                (paddr),
        .pwdata               (pwdata),
        .prdata               (prdata),
        .frame_start          (frame_start),
        .motion_hit           (motion_hit),
        .stats_done           (stats_done),
        .ae_mean              (ae_mean),
        .clip_hi              (clip_hi),
        .clip_lo              (clip_lo),
        .awb_r_mean           (awb_r_mean),
        .awb_g_mean           (awb_g_mean),
        .awb_b_mean           (awb_b_mean),
        .ae_delta             (ae_delta),
        .cur_state            (cur_state),
        .cur_vid              (cur_vid),
        .vdd_ready_sync       (vdd_ready_sync),
        .cap_ok_sync          (cap_ok_sync),
        .cfg_ov_mode          (cfg_ov_mode),
        .cfg_fmt_gray8        (cfg_fmt_gray8),
        .cfg_auto_wake_en     (cfg_auto_wake_en),
        .cfg_force_stream     (cfg_force_stream),
        .cfg_force_sleep      (cfg_force_sleep),
        .cfg_auto_ae_en       (cfg_auto_ae_en),
        .cfg_opu_test_pat     (cfg_opu_test_pat),
        .cfg_force_opp_sel    (cfg_force_opp_sel),
        .cfg_dvfs_auto_en     (cfg_dvfs_auto_en),
        .cfg_watch_period_cfg (cfg_watch_period_cfg),
        .cfg_pclk_en          (cfg_pclk_en),
        .cfg_pclk_pol         (cfg_pclk_pol),
        .cfg_href_pol         (cfg_href_pol),
        .cfg_vsync_pol        (cfg_vsync_pol),
        .cfg_nibble_lsb_first (cfg_nibble_lsb_first),
        .cfg_wake_irq_en      (cfg_wake_irq_en),
        .cfg_cam_xclk_en      (cfg_cam_xclk_en),
        .cfg_cam_xclk_sel     (cfg_cam_xclk_sel),
        .cfg_motion_thresh    (cfg_motion_thresh),
        .cfg_frame_w_div4     (cfg_frame_w_div4),
        .cfg_frame_h_div4     (cfg_frame_h_div4),
        .cfg_en_blc           (cfg_en_blc),
        .cfg_en_dpc           (cfg_en_dpc),
        .cfg_en_wb            (cfg_en_wb),
        .cfg_en_gamma         (cfg_en_gamma),
        .cfg_en_sharp         (cfg_en_sharp),
        .cfg_split_demo_en    (cfg_split_demo_en),
        .cfg_fx_mode          (cfg_fx_mode),
        .cfg_split_x          (cfg_split_x),
        .cfg_blc_offset       (cfg_blc_offset),
        .cfg_dpc_thresh       (cfg_dpc_thresh),
        .cfg_gain_r           (cfg_gain_r),
        .cfg_gain_g           (cfg_gain_g),
        .cfg_gain_b           (cfg_gain_b),
        .cfg_gamma_sel        (cfg_gamma_sel),
        .cfg_sharp_k          (cfg_sharp_k),
        .cfg_sharp_coring     (cfg_sharp_coring),
        .cfg_ae_target_lo     (cfg_ae_target_lo),
        .cfg_ae_target_hi     (cfg_ae_target_hi),
        .soft_rst_pulse       (soft_rst_pulse),
        .motion_irq           (motion_irq)
    );

    in_mux u_in_mux (
        .clk           (clk),
        .rst_n         (rst_n),
        .pix_in        (pix_in),
        .href          (href),
        .vsync         (vsync),
        .cam_pclk      (cam_pclk),
        .cfg_ov_mode   (cfg_ov_mode),
        .cfg_vsync_pol (cfg_vsync_pol),
        .otu_pix       (otu_pix),
        .otu_href      (otu_href),
        .otu_vsync     (otu_vsync),
        .otu_pclk      (otu_pclk),
        .spu_pix       (spu_pix),
        .spu_href      (spu_href),
        .spu_vsync     (spu_vsync),
        .frame_start   (frame_start)
    );

endmodule

`default_nettype wire
