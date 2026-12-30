/*
 * in_mux - video input routing and frame-start detection of the CRU (PD_AON)
 *
 * Sends the video pins to the camera receiver or to the image pipeline,
 * keeps the other one quiet, and gives one pulse at the start of each frame.
 * Spec: src/hardware/00_spec/cru/in_mux/in_mux.md
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module in_mux (
    input  wire       clk,              // clk_opp
    input  wire       rst_n,

    // Video pins
    input  wire [3:0] pix_in,
    input  wire       href,
    input  wire       vsync,
    input  wire       cam_pclk,         // used as data, never as a clock

    // Settings, change only in SLEEP
    input  wire       cfg_ov_mode,      // 1 = camera, 0 = direct video
    input  wire       cfg_vsync_pol,    // 1 = vsync is active-low

    // Camera mode, to otu_dvp_rx (not registered)
    output wire [3:0] otu_pix,
    output wire       otu_href,
    output wire       otu_vsync,
    output wire       otu_pclk,

    // Direct mode, to spu_in_unpack
    output reg  [3:0] spu_pix,
    output reg        spu_href,
    output reg        spu_vsync,

    output wire       frame_start       // one-clock pulse, to reglist
);

    // ------------------------------------------------------------------
    // Routing; the receivers apply the polarity settings themselves
    // ------------------------------------------------------------------
    assign otu_pix   = pix_in & {4{cfg_ov_mode}};
    assign otu_href  = href     & cfg_ov_mode;
    assign otu_vsync = vsync    & cfg_ov_mode;
    assign otu_pclk  = cam_pclk & cfg_ov_mode;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            spu_pix   <= 4'h0;
            spu_href  <= 1'b0;
            spu_vsync <= 1'b0;
        end else begin
            spu_pix   <= pix_in & {4{~cfg_ov_mode}};
            spu_href  <= href   & ~cfg_ov_mode;
            spu_vsync <= vsync  & ~cfg_ov_mode;
        end
    end

    // ------------------------------------------------------------------
    // Frame start: active edge of vsync, same path in both modes
    // ------------------------------------------------------------------
    wire vsync_q2;
    reg  vsync_q3;

    sync_2ff u_sync_vsync (
        .clk   (clk),
        .rst_n (rst_n),
        .d     (vsync),
        .q     (vsync_q2)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            vsync_q3 <= 1'b0;
        else
            vsync_q3 <= vsync_q2;
    end

    // Polarity is applied after the flops, so a change of cfg_vsync_pol
    // gives no false pulse while vsync is steady.
    assign frame_start = (vsync_q2 ^ cfg_vsync_pol) & ~(vsync_q3 ^ cfg_vsync_pol);

endmodule

`default_nettype wire
