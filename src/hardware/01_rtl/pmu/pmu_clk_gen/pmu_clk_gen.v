/*
 * pmu_clk_gen - clock speed, clock gating, camera clock, reset (PD_AON)
 *
 * The three chip clocks are clk with some pulses left out; use only their
 * rising edges. The gates sit side by side on clk, never in series.
 * Spec: src/hardware/00_spec/pmu/pmu_clk_gen/pmu_clk_gen.md
 *
 * For SDC and DFT: clock gates u_gate_opp, u_gate_otu, u_gate_isp (output
 * gclk), reset synchronizer u_rst_sync, camera clock flop cam_xclk.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module pmu_clk_gen (
    input  wire       clk,              // chip clock from the pin, 24 MHz
    input  wire       rst_n,            // reset pin, asynchronous
    input  wire [1:0] cur_opp,          // speed level, 3 = full speed
    input  wire       otu_clk_en,
    input  wire       isp_clk_en,
    input  wire       otu_req,          // camera part is wanted
    input  wire       cfg_cam_xclk_en,
    input  wire       cfg_cam_xclk_sel, // 0 = 3 MHz, 1 = 12 MHz
    output wire       clk_opp,          // CRU and PMU
    output wire       clk_otu,          // OTU
    output wire       clk_isp,          // SPU and OPU
    output reg        cam_xclk,         // clk / 2, to the pin
    output wire       rst_sync_n        // for every flop of CRU and PMU
);

    // Tied to 0 until DFT is added; then driven by the scan enable.
    wire gate_te = 1'b0;

    // ------------------------------------------------------------------
    // Reset: active at once, released at the second clk edge
    // ------------------------------------------------------------------
    // The asynchronous signal is rst_n here, not d: only the flops of this
    // instance are reset by the pin itself.
    sync_2ff u_rst_sync (
        .clk   (clk),
        .rst_n (rst_n),
        .d     (1'b1),
        .q     (rst_sync_n)
    );

    // ------------------------------------------------------------------
    // Speed: which clk edges pass
    // ------------------------------------------------------------------
    reg [2:0] div_cnt;
    reg       pulse_en;

    // Reset value 1: no edge passes in reset, the first one 8 edges later.
    always @(posedge clk or negedge rst_sync_n) begin
        if (!rst_sync_n)
            div_cnt <= 3'd1;
        else
            div_cnt <= div_cnt + 3'd1;
    end

    always @* begin
        case (cur_opp)
            2'b11:   pulse_en = 1'b1;
            2'b10:   pulse_en = (div_cnt[0]   == 1'b0);
            2'b01:   pulse_en = (div_cnt[1:0] == 2'd0);
            default: pulse_en = (div_cnt      == 3'd0);
        endcase
    end

    // ------------------------------------------------------------------
    // Clock gates
    // ------------------------------------------------------------------
    clk_gate u_gate_opp (
        .clk  (clk),
        .en   (pulse_en),
        .te   (gate_te),
        .gclk (clk_opp)
    );

    clk_gate u_gate_otu (
        .clk  (clk),
        .en   (pulse_en & otu_clk_en),
        .te   (gate_te),
        .gclk (clk_otu)
    );

    clk_gate u_gate_isp (
        .clk  (clk),
        .en   (pulse_en & isp_clk_en),
        .te   (gate_te),
        .gclk (clk_isp)
    );

    // ------------------------------------------------------------------
    // Camera clock, straight from the flop: clk / 8 or clk / 2
    // ------------------------------------------------------------------
    // Changes only at ticks, so the last high phase is complete as well.
    wire cam_tick = cfg_cam_xclk_sel || (div_cnt[1:0] == 2'd3);

    always @(posedge clk or negedge rst_sync_n) begin
        if (!rst_sync_n)
            cam_xclk <= 1'b0;
        else if (cam_tick)
            cam_xclk <= otu_req && cfg_cam_xclk_en && !cam_xclk;
    end

endmodule

`default_nettype wire
