/*
 * reglist - register list of the CRU (power domain PD_AON)
 *
 * Holds the host settings, applies picture-quality settings at frame start,
 * and keeps event bits and the measurements of the last frame.
 * Spec: src/hardware/00_spec/cru/csr/reglist/reglist.md
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module reglist #(
    parameter [7:0] CHIP_ID = 8'hA1
) (
    input  wire       clk,
    input  wire       rst_n,

    // APB-Lite, no wait states
    input  wire       psel,
    input  wire       penable,
    input  wire       pwrite,
    input  wire [5:0] paddr,
    input  wire [7:0] pwdata,
    output reg  [7:0] prdata,

    // One-clock event pulses
    input  wire       frame_start,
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
    output reg        cfg_ov_mode,
    output reg        cfg_fmt_gray8,
    output reg        cfg_auto_wake_en,
    output reg        cfg_force_stream,
    output reg        cfg_force_sleep,
    output reg        cfg_auto_ae_en,        // shadow
    output reg        cfg_opu_test_pat,
    // 0x01 DVFS_CTRL
    output reg  [1:0] cfg_force_opp_sel,
    output reg        cfg_dvfs_auto_en,
    output reg  [4:0] cfg_watch_period_cfg,
    // 0x02 CAM_IF_CFG
    output reg        cfg_pclk_en,
    output reg        cfg_pclk_pol,
    output reg        cfg_href_pol,
    output reg        cfg_vsync_pol,
    output reg        cfg_nibble_lsb_first,
    output reg        cfg_wake_irq_en,
    output reg        cfg_cam_xclk_en,
    output reg        cfg_cam_xclk_sel,
    // 0x03 - 0x05
    output reg  [7:0] cfg_motion_thresh,
    output reg  [7:0] cfg_frame_w_div4,
    output reg  [7:0] cfg_frame_h_div4,
    // 0x06 ISP_EN (shadow)
    output reg        cfg_en_blc,
    output reg        cfg_en_dpc,
    output reg        cfg_en_wb,
    output reg        cfg_en_gamma,
    output reg        cfg_en_sharp,
    output reg        cfg_split_demo_en,
    output reg  [1:0] cfg_fx_mode,
    // 0x07 - 0x0C (shadow)
    output reg  [7:0] cfg_split_x,
    output reg  [4:0] cfg_blc_offset,
    output reg  [4:0] cfg_dpc_thresh,
    output reg  [3:0] cfg_gain_r,
    output reg  [3:0] cfg_gain_g,
    output reg  [3:0] cfg_gain_b,
    // 0x0D GAMMA_SHARP (shadow)
    output reg  [1:0] cfg_gamma_sel,
    output reg  [1:0] cfg_sharp_k,
    output reg  [1:0] cfg_sharp_coring,
    // 0x0E - 0x0F
    output reg  [7:0] cfg_ae_target_lo,
    output reg  [7:0] cfg_ae_target_hi,

    output reg        soft_rst_pulse,
    output wire       motion_irq
);

    localparam [5:0] ADDR_SYS_CTRL      = 6'h00,
                     ADDR_DVFS_CTRL     = 6'h01,
                     ADDR_CAM_IF_CFG    = 6'h02,
                     ADDR_MOTION_THRESH = 6'h03,
                     ADDR_FRAME_W_DIV4  = 6'h04,
                     ADDR_FRAME_H_DIV4  = 6'h05,
                     ADDR_ISP_EN        = 6'h06,
                     ADDR_SPLIT_X       = 6'h07,
                     ADDR_BLC_OFFSET    = 6'h08,
                     ADDR_DPC_THRESH    = 6'h09,
                     ADDR_GAIN_R        = 6'h0A,
                     ADDR_GAIN_G        = 6'h0B,
                     ADDR_GAIN_B        = 6'h0C,
                     ADDR_GAMMA_SHARP   = 6'h0D,
                     ADDR_AE_TARGET_LO  = 6'h0E,
                     ADDR_AE_TARGET_HI  = 6'h0F,
                     ADDR_PMU_STATUS    = 6'h10,
                     ADDR_AE_MEAN       = 6'h11,
                     ADDR_AE_CLIP_HI    = 6'h12,
                     ADDR_AE_CLIP_LO    = 6'h13,
                     ADDR_AWB_R_MEAN    = 6'h14,
                     ADDR_AWB_G_MEAN    = 6'h15,
                     ADDR_AWB_B_MEAN    = 6'h16,
                     ADDR_AE_GAIN_CUR   = 6'h17,
                     ADDR_IRQ_CTRL      = 6'h18,
                     ADDR_CHIP_ID       = 6'h1F;

    localparam [1:0] STATE_SLEEP = 2'b00;

    // Shadow fields reset both copies, so their values are defined once here.
    localparam       RST_AUTO_AE_EN  = 1'b0;
    localparam [7:0] RST_ISP_EN      = 8'h1F;
    localparam [7:0] RST_SPLIT_X     = 8'h28;
    localparam [4:0] RST_BLC_OFFSET  = 5'h00;
    localparam [4:0] RST_DPC_THRESH  = 5'h06;
    localparam [3:0] RST_GAIN        = 4'h4;
    localparam [5:0] RST_GAMMA_SHARP = 6'h05;

    wire wr_en = psel && penable && pwrite;

    // ------------------------------------------------------------------
    // RW fields: one copy, drives cfg_* directly
    // ------------------------------------------------------------------
    reg motion_irq_en;
    reg frame_irq_en;
    reg shadow_hold;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            {cfg_opu_test_pat, cfg_force_sleep, cfg_force_stream,
             cfg_auto_wake_en, cfg_fmt_gray8, cfg_ov_mode}       <= 6'b0_10000;
            {cfg_watch_period_cfg, cfg_dvfs_auto_en,
             cfg_force_opp_sel}                                  <= 8'h04;
            {cfg_cam_xclk_sel, cfg_cam_xclk_en, cfg_wake_irq_en,
             cfg_nibble_lsb_first, cfg_vsync_pol, cfg_href_pol,
             cfg_pclk_pol, cfg_pclk_en}                          <= 8'h01;
            cfg_motion_thresh                                    <= 8'h10;
            cfg_frame_w_div4                                     <= 8'h28;
            cfg_frame_h_div4                                     <= 8'h1E;
            cfg_ae_target_lo                                     <= 8'h60;
            cfg_ae_target_hi                                     <= 8'hA0;
            {shadow_hold, frame_irq_en, motion_irq_en}           <= 3'b000;
        end else if (wr_en) begin
            case (paddr)
                // Bit 5 is a shadow field and bit 7 is a pulse; see below.
                ADDR_SYS_CTRL:
                    {cfg_opu_test_pat, cfg_force_sleep, cfg_force_stream,
                     cfg_auto_wake_en, cfg_fmt_gray8, cfg_ov_mode}
                        <= {pwdata[6], pwdata[4:0]};
                ADDR_DVFS_CTRL:
                    {cfg_watch_period_cfg, cfg_dvfs_auto_en,
                     cfg_force_opp_sel} <= pwdata;
                ADDR_CAM_IF_CFG:
                    {cfg_cam_xclk_sel, cfg_cam_xclk_en, cfg_wake_irq_en,
                     cfg_nibble_lsb_first, cfg_vsync_pol, cfg_href_pol,
                     cfg_pclk_pol, cfg_pclk_en} <= pwdata;
                ADDR_MOTION_THRESH: cfg_motion_thresh <= pwdata;
                ADDR_FRAME_W_DIV4:  cfg_frame_w_div4  <= pwdata;
                ADDR_FRAME_H_DIV4:  cfg_frame_h_div4  <= pwdata;
                ADDR_AE_TARGET_LO:  cfg_ae_target_lo  <= pwdata;
                ADDR_AE_TARGET_HI:  cfg_ae_target_hi  <= pwdata;
                ADDR_IRQ_CTRL:
                    {shadow_hold, frame_irq_en, motion_irq_en} <= pwdata[2:0];
                default: ;
            endcase
        end
    end

    // Not stored: the pulse returns to 0 by itself one clock later.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            soft_rst_pulse <= 1'b0;
        else
            soft_rst_pulse <= wr_en && (paddr == ADDR_SYS_CTRL) && pwdata[7];
    end

    // ------------------------------------------------------------------
    // RW-S fields, first copy (wr_*): written and read back by the host
    // ------------------------------------------------------------------
    reg       wr_auto_ae_en;
    reg [7:0] wr_isp_en;
    reg [7:0] wr_split_x;
    reg [4:0] wr_blc_offset;
    reg [4:0] wr_dpc_thresh;
    reg [3:0] wr_gain_r;
    reg [3:0] wr_gain_g;
    reg [3:0] wr_gain_b;
    reg [5:0] wr_gamma_sharp;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_auto_ae_en  <= RST_AUTO_AE_EN;
            wr_isp_en      <= RST_ISP_EN;
            wr_split_x     <= RST_SPLIT_X;
            wr_blc_offset  <= RST_BLC_OFFSET;
            wr_dpc_thresh  <= RST_DPC_THRESH;
            wr_gain_r      <= RST_GAIN;
            wr_gain_g      <= RST_GAIN;
            wr_gain_b      <= RST_GAIN;
            wr_gamma_sharp <= RST_GAMMA_SHARP;
        end else if (wr_en) begin
            case (paddr)
                ADDR_SYS_CTRL:    wr_auto_ae_en  <= pwdata[5];
                ADDR_ISP_EN:      wr_isp_en      <= pwdata;
                ADDR_SPLIT_X:     wr_split_x     <= pwdata;
                ADDR_BLC_OFFSET:  wr_blc_offset  <= pwdata[4:0];
                ADDR_DPC_THRESH:  wr_dpc_thresh  <= pwdata[4:0];
                ADDR_GAIN_R:      wr_gain_r      <= pwdata[3:0];
                ADDR_GAIN_G:      wr_gain_g      <= pwdata[3:0];
                ADDR_GAIN_B:      wr_gain_b      <= pwdata[3:0];
                ADDR_GAMMA_SHARP: wr_gamma_sharp <= pwdata[5:0];
                default: ;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // RW-S fields, second copy: drives cfg_*
    // ------------------------------------------------------------------
    // SLEEP has no frames, so copy continuously there; the ISP then powers up
    // with its settings already in place.
    wire shadow_copy = !shadow_hold &&
                       (frame_start || (cur_state == STATE_SLEEP));

    // A write in the same clock as a copy is not included in that copy.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cfg_auto_ae_en                                   <= RST_AUTO_AE_EN;
            {cfg_fx_mode, cfg_split_demo_en, cfg_en_sharp,
             cfg_en_gamma, cfg_en_wb, cfg_en_dpc, cfg_en_blc} <= RST_ISP_EN;
            cfg_split_x                                      <= RST_SPLIT_X;
            cfg_blc_offset                                   <= RST_BLC_OFFSET;
            cfg_dpc_thresh                                   <= RST_DPC_THRESH;
            cfg_gain_r                                       <= RST_GAIN;
            cfg_gain_g                                       <= RST_GAIN;
            cfg_gain_b                                       <= RST_GAIN;
            {cfg_sharp_coring, cfg_sharp_k, cfg_gamma_sel}   <= RST_GAMMA_SHARP;
        end else if (shadow_copy) begin
            cfg_auto_ae_en                                   <= wr_auto_ae_en;
            {cfg_fx_mode, cfg_split_demo_en, cfg_en_sharp,
             cfg_en_gamma, cfg_en_wb, cfg_en_dpc, cfg_en_blc} <= wr_isp_en;
            cfg_split_x                                      <= wr_split_x;
            cfg_blc_offset                                   <= wr_blc_offset;
            cfg_dpc_thresh                                   <= wr_dpc_thresh;
            cfg_gain_r                                       <= wr_gain_r;
            cfg_gain_g                                       <= wr_gain_g;
            cfg_gain_b                                       <= wr_gain_b;
            {cfg_sharp_coring, cfg_sharp_k, cfg_gamma_sel}   <= wr_gamma_sharp;
        end
    end

    // ------------------------------------------------------------------
    // Event bits (write 1 to clear) and interrupt
    // ------------------------------------------------------------------
    reg motion_hit_sticky;
    reg frame_done_sticky;

    wire wr_status = wr_en && (paddr == ADDR_PMU_STATUS);

    // The event is ORed in last, so it wins over a clear in the same clock.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            motion_hit_sticky <= 1'b0;
            frame_done_sticky <= 1'b0;
        end else begin
            motion_hit_sticky <= (motion_hit_sticky && !(wr_status && pwdata[4]))
                                 || motion_hit;
            frame_done_sticky <= (frame_done_sticky && !(wr_status && pwdata[5]))
                                 || stats_done;
        end
    end

    assign motion_irq = (motion_hit_sticky && motion_irq_en) ||
                        (frame_done_sticky && frame_irq_en);

    // ------------------------------------------------------------------
    // Measurements of the last frame, kept after the ISP is powered off
    // ------------------------------------------------------------------
    reg [7:0] ae_mean_q;
    reg [7:0] clip_hi_q;
    reg [7:0] clip_lo_q;
    reg [7:0] awb_r_mean_q;
    reg [7:0] awb_g_mean_q;
    reg [7:0] awb_b_mean_q;
    reg [3:0] ae_delta_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ae_mean_q    <= 8'h00;
            clip_hi_q    <= 8'h00;
            clip_lo_q    <= 8'h00;
            awb_r_mean_q <= 8'h00;
            awb_g_mean_q <= 8'h00;
            awb_b_mean_q <= 8'h00;
            ae_delta_q   <= 4'h0;
        end else if (stats_done) begin
            ae_mean_q    <= ae_mean;
            clip_hi_q    <= clip_hi;
            clip_lo_q    <= clip_lo;
            awb_r_mean_q <= awb_r_mean;
            awb_g_mean_q <= awb_g_mean;
            awb_b_mean_q <= awb_b_mean;
            ae_delta_q   <= ae_delta;
        end
    end

    // ------------------------------------------------------------------
    // Read mux: depends on paddr only; shadow fields return the wr_* copy
    // ------------------------------------------------------------------
    always @(*) begin
        case (paddr)
            ADDR_SYS_CTRL:
                prdata = {1'b0, cfg_opu_test_pat, wr_auto_ae_en,
                          cfg_force_sleep, cfg_force_stream, cfg_auto_wake_en,
                          cfg_fmt_gray8, cfg_ov_mode};
            ADDR_DVFS_CTRL:
                prdata = {cfg_watch_period_cfg, cfg_dvfs_auto_en,
                          cfg_force_opp_sel};
            ADDR_CAM_IF_CFG:
                prdata = {cfg_cam_xclk_sel, cfg_cam_xclk_en, cfg_wake_irq_en,
                          cfg_nibble_lsb_first, cfg_vsync_pol, cfg_href_pol,
                          cfg_pclk_pol, cfg_pclk_en};
            ADDR_MOTION_THRESH: prdata = cfg_motion_thresh;
            ADDR_FRAME_W_DIV4:  prdata = cfg_frame_w_div4;
            ADDR_FRAME_H_DIV4:  prdata = cfg_frame_h_div4;
            ADDR_ISP_EN:        prdata = wr_isp_en;
            ADDR_SPLIT_X:       prdata = wr_split_x;
            ADDR_BLC_OFFSET:    prdata = {3'b000, wr_blc_offset};
            ADDR_DPC_THRESH:    prdata = {3'b000, wr_dpc_thresh};
            ADDR_GAIN_R:        prdata = {4'h0, wr_gain_r};
            ADDR_GAIN_G:        prdata = {4'h0, wr_gain_g};
            ADDR_GAIN_B:        prdata = {4'h0, wr_gain_b};
            ADDR_GAMMA_SHARP:   prdata = {2'b00, wr_gamma_sharp};
            ADDR_AE_TARGET_LO:  prdata = cfg_ae_target_lo;
            ADDR_AE_TARGET_HI:  prdata = cfg_ae_target_hi;
            ADDR_PMU_STATUS:
                prdata = {cap_ok_sync, vdd_ready_sync, frame_done_sticky,
                          motion_hit_sticky, cur_vid, cur_state};
            ADDR_AE_MEAN:       prdata = ae_mean_q;
            ADDR_AE_CLIP_HI:    prdata = clip_hi_q;
            ADDR_AE_CLIP_LO:    prdata = clip_lo_q;
            ADDR_AWB_R_MEAN:    prdata = awb_r_mean_q;
            ADDR_AWB_G_MEAN:    prdata = awb_g_mean_q;
            ADDR_AWB_B_MEAN:    prdata = awb_b_mean_q;
            ADDR_AE_GAIN_CUR:   prdata = {4'h0, ae_delta_q};
            ADDR_IRQ_CTRL:
                prdata = {5'b00000, shadow_hold, frame_irq_en, motion_irq_en};
            ADDR_CHIP_ID:       prdata = CHIP_ID;
            default:            prdata = 8'h00;
        endcase
    end

endmodule

`default_nettype wire
