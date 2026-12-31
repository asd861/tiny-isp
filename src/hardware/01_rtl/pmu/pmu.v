/*
 * pmu - power management unit, top level (power domain PD_AON)
 *
 * Instances and wires only, no logic at this level.
 * Spec: src/hardware/00_spec/pmu/pmu.md
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module pmu #(
    parameter WATCH_SCALE_W = 20,
    parameter VDD_SETTLE_W  = 8,
    parameter QUIET_FRAMES  = 16,
    parameter PWR_WAIT      = 15
) (
    // Pins, used only by pmu_clk_gen
    input  wire       clk,
    input  wire       rst_n,

    // Settings from cru
    input  wire       cfg_ov_mode,
    input  wire       cfg_force_sleep,
    input  wire       cfg_force_stream,
    input  wire       cfg_auto_wake_en,
    input  wire       cfg_wake_irq_en,
    input  wire       cfg_dvfs_auto_en,
    input  wire [4:0] cfg_watch_period_cfg,
    input  wire [1:0] cfg_force_opp_sel,
    input  wire       cfg_cam_xclk_en,
    input  wire       cfg_cam_xclk_sel,

    // One-clock events
    input  wire       soft_rst_pulse,
    input  wire       frame_start,
    input  wire       motion_hit,
    input  wire       stats_done,

    // Pins, asynchronous
    input  wire       vdd_ready,
    input  wire       cap_energy_ok,
    input  wire       wake_irq,

    // Status to cru; cur_vid also to pins
    output wire [1:0] cur_state,
    output wire [1:0] cur_vid,
    output wire       vdd_ready_sync,
    output wire       cap_ok_sync,

    // Clocks and reset
    output wire       clk_opp,
    output wire       rst_sync_n,
    output wire       clk_otu,
    output wire       clk_isp,
    output wire       cam_xclk,

    // Power domain of the camera part
    output wire       otu_pwr_en,
    output wire       otu_rst_n,
    output wire       otu_iso_en,

    // Power domain of the image part
    output wire       isp_pwr_en,
    output wire       isp_rst_n,
    output wire       isp_iso_en,
    output wire       sys_active        // image part ready, pin
);

    wire [1:0] cur_opp;
    wire       otu_req;
    wire       isp_req;
    wire       otu_clk_en;
    wire       isp_clk_en;
    wire       otu_on;
    wire       otu_off;
    wire       isp_off;

    pmu_fsm #(
        .WATCH_SCALE_W (WATCH_SCALE_W),
        .VDD_SETTLE_W  (VDD_SETTLE_W),
        .QUIET_FRAMES  (QUIET_FRAMES)
    ) u_fsm (
        .clk                  (clk_opp),
        .rst_n                (rst_sync_n),
        .cfg_ov_mode          (cfg_ov_mode),
        .cfg_force_sleep      (cfg_force_sleep),
        .cfg_force_stream     (cfg_force_stream),
        .cfg_auto_wake_en     (cfg_auto_wake_en),
        .cfg_wake_irq_en      (cfg_wake_irq_en),
        .cfg_watch_period_cfg (cfg_watch_period_cfg),
        .cfg_dvfs_auto_en     (cfg_dvfs_auto_en),
        .cfg_force_opp_sel    (cfg_force_opp_sel),
        .soft_rst_pulse       (soft_rst_pulse),
        .frame_start          (frame_start),
        .motion_hit           (motion_hit),
        .stats_done           (stats_done),
        .vdd_ready            (vdd_ready),
        .cap_energy_ok        (cap_energy_ok),
        .wake_irq             (wake_irq),
        .otu_on               (otu_on),
        .isp_on               (sys_active),
        .otu_off              (otu_off),
        .isp_off              (isp_off),
        .otu_req              (otu_req),
        .isp_req              (isp_req),
        .cur_state            (cur_state),
        .cur_vid              (cur_vid),
        .cur_opp              (cur_opp),
        .vdd_ready_sync       (vdd_ready_sync),
        .cap_ok_sync          (cap_ok_sync)
    );

    pmu_pwr_seq #(
        .PWR_WAIT (PWR_WAIT)
    ) u_seq_otu (
        .clk            (clk_opp),
        .rst_n          (rst_sync_n),
        .req            (otu_req),
        .soft_rst_pulse (soft_rst_pulse),
        .on             (otu_on),
        .off            (otu_off),
        .pwr_en         (otu_pwr_en),
        .iso_en         (otu_iso_en),
        .clk_en         (otu_clk_en),
        .dom_rst_n      (otu_rst_n)
    );

    pmu_pwr_seq #(
        .PWR_WAIT (PWR_WAIT)
    ) u_seq_isp (
        .clk            (clk_opp),
        .rst_n          (rst_sync_n),
        .req            (isp_req),
        .soft_rst_pulse (soft_rst_pulse),
        .on             (sys_active),
        .off            (isp_off),
        .pwr_en         (isp_pwr_en),
        .iso_en         (isp_iso_en),
        .clk_en         (isp_clk_en),
        .dom_rst_n      (isp_rst_n)
    );

    pmu_clk_gen u_clk_gen (
        .clk              (clk),
        .rst_n            (rst_n),
        .cur_opp          (cur_opp),
        .otu_clk_en       (otu_clk_en),
        .isp_clk_en       (isp_clk_en),
        .otu_req          (otu_req),
        .cfg_cam_xclk_en  (cfg_cam_xclk_en),
        .cfg_cam_xclk_sel (cfg_cam_xclk_sel),
        .clk_opp          (clk_opp),
        .clk_otu          (clk_otu),
        .clk_isp          (clk_isp),
        .cam_xclk         (cam_xclk),
        .rst_sync_n       (rst_sync_n)
    );

endmodule

`default_nettype wire
