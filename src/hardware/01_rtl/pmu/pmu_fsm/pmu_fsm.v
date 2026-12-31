/*
 * pmu_fsm - operating-state machine and speed/voltage control (PD_AON)
 *
 * Chooses the operating state, requests power for the camera (OTU) and
 * image (ISP) domains, and changes speed and voltage in a safe order.
 * Spec: src/hardware/00_spec/pmu/pmu_fsm/pmu_fsm.md
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module pmu_fsm #(
    parameter WATCH_SCALE_W = 20,   // one watch period step = 2^W clocks
    parameter VDD_SETTLE_W  = 8,    // wait after a voltage request, 2^W clocks
    parameter QUIET_FRAMES  = 16    // 4 to 31
) (
    input  wire       clk,          // clk_opp, runs in every state
    input  wire       rst_n,

    // Settings and pulses, synchronous to clk
    input  wire       cfg_ov_mode,
    input  wire       cfg_force_sleep,
    input  wire       cfg_force_stream,
    input  wire       cfg_auto_wake_en,
    input  wire       cfg_wake_irq_en,
    input  wire [4:0] cfg_watch_period_cfg,
    input  wire       cfg_dvfs_auto_en,
    input  wire [1:0] cfg_force_opp_sel,
    input  wire       soft_rst_pulse,
    input  wire       frame_start,
    input  wire       motion_hit,
    input  wire       stats_done,

    // Pins, asynchronous
    input  wire       vdd_ready,
    input  wire       cap_energy_ok,
    input  wire       wake_irq,

    // To and from pmu_pwr_seq
    input  wire       otu_on,
    input  wire       isp_on,
    input  wire       otu_off,
    input  wire       isp_off,
    output wire       otu_req,
    output wire       isp_req,

    output reg  [1:0] cur_state,
    output reg  [1:0] cur_vid,
    output reg  [1:0] cur_opp,
    output wire       vdd_ready_sync,
    output wire       cap_ok_sync
);

    localparam [4:0] QUIET_MIN = QUIET_FRAMES;    // sized for the comparison

    localparam [1:0] SLEEP               = 2'b00;
    localparam [1:0] OV_WATCH_LP         = 2'b01;
    localparam [1:0] OV_CAPTURE_HP       = 2'b10;
    localparam [1:0] VIDEO_DIRECT_STREAM = 2'b11;

    localparam [1:0] OPP0 = 2'b00;
    localparam [1:0] OPP1 = 2'b01;
    localparam [1:0] OPP3 = 2'b11;

    // ------------------------------------------------------------------
    // Pins: synchronize; rising edge of wake_irq
    // ------------------------------------------------------------------
    wire wake_irq_sync;
    reg  wake_irq_prev;

    sync_2ff u_sync_vdd_ready (
        .clk   (clk),
        .rst_n (rst_n),
        .d     (vdd_ready),
        .q     (vdd_ready_sync)
    );

    sync_2ff u_sync_cap_energy_ok (
        .clk   (clk),
        .rst_n (rst_n),
        .d     (cap_energy_ok),
        .q     (cap_ok_sync)
    );

    sync_2ff u_sync_wake_irq (
        .clk   (clk),
        .rst_n (rst_n),
        .d     (wake_irq),
        .q     (wake_irq_sync)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            wake_irq_prev <= 1'b0;
        else
            wake_irq_prev <= wake_irq_sync;
    end

    wire wake_irq_rise = wake_irq_sync && !wake_irq_prev;

    // ------------------------------------------------------------------
    // Sleep timer
    // ------------------------------------------------------------------
    reg  [WATCH_SCALE_W+4:0] sleep_timer;

    // (period + 1) * 2^W - 1 is the period followed by W ones: no overflow.
    wire [WATCH_SCALE_W+4:0] timer_last =
        {cfg_watch_period_cfg, {WATCH_SCALE_W{1'b1}}};

    wire timer_done = (sleep_timer >= timer_last);
    wire timer_run  = (cur_state == SLEEP) && !cfg_force_sleep &&
                      cfg_ov_mode && cfg_auto_wake_en;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            sleep_timer <= {(WATCH_SCALE_W+5){1'b0}};
        else if (!timer_run)
            sleep_timer <= {(WATCH_SCALE_W+5){1'b0}};
        else if (!timer_done)
            sleep_timer <= sleep_timer + 1'b1;
    end

    // ------------------------------------------------------------------
    // Operating state; the first true condition wins (spec section 6.2)
    // ------------------------------------------------------------------
    reg  [1:0] next_state;
    reg  [4:0] frame_cnt;           // frames since state change, motion or OTU start
    reg        frame_busy;          // the image part is inside a frame

    wire all_off = otu_off && isp_off;
    // Also not in the clock in which a new frame starts, so no frame is cut.
    wire frame_idle = !frame_busy && !frame_start;
    wire patrol  = cfg_auto_wake_en || cfg_wake_irq_en;
    wire wake    = (cfg_auto_wake_en && timer_done) ||
                   (cfg_wake_irq_en  && wake_irq_rise);

    always @* begin
        next_state = cur_state;
        case (cur_state)
            SLEEP:
                if (cfg_force_sleep || !all_off)
                    next_state = SLEEP;
                else if (!cfg_ov_mode)
                    next_state = VIDEO_DIRECT_STREAM;
                else if (cfg_force_stream)
                    next_state = OV_CAPTURE_HP;
                else if (!patrol || wake)
                    next_state = OV_WATCH_LP;

            OV_WATCH_LP:
                if (cfg_force_sleep)
                    next_state = SLEEP;
                else if (cfg_force_stream || motion_hit)
                    next_state = OV_CAPTURE_HP;
                else if (patrol && frame_start && otu_on && (frame_cnt >= 5'd2))
                    next_state = SLEEP;     // third frame_start, no motion

            OV_CAPTURE_HP:
                if (cfg_force_sleep && frame_idle)
                    next_state = SLEEP;
                else if (!cfg_force_stream && !motion_hit &&
                         (frame_cnt >= QUIET_MIN) && frame_idle)
                    next_state = OV_WATCH_LP;

            VIDEO_DIRECT_STREAM:
                if (cfg_force_sleep && frame_idle)
                    next_state = SLEEP;

            default:
                next_state = SLEEP;
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            cur_state <= SLEEP;
        else
            cur_state <= next_state;
    end

    assign otu_req = (cur_state == OV_WATCH_LP) || (cur_state == OV_CAPTURE_HP);
    assign isp_req = (cur_state == OV_CAPTURE_HP) ||
                     (cur_state == VIDEO_DIRECT_STREAM);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            frame_cnt <= 5'd0;
        else if ((next_state != cur_state) || motion_hit || !otu_on)
            frame_cnt <= 5'd0;
        else if (frame_start && (frame_cnt != 5'd31))
            frame_cnt <= frame_cnt + 5'd1;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            frame_busy <= 1'b0;
        else if (!isp_on || soft_rst_pulse)
            frame_busy <= 1'b0;
        else if (frame_start)
            frame_busy <= 1'b1;
        else if (stats_done)
            frame_busy <= 1'b0;
    end

    // ------------------------------------------------------------------
    // Speed and voltage: up = voltage first, down = speed first
    // ------------------------------------------------------------------
    reg  [1:0] auto_opp;
    reg  [VDD_SETTLE_W-1:0] settle_cnt;

    always @* begin
        case (cur_state)
            SLEEP:       auto_opp = OPP0;
            OV_WATCH_LP: auto_opp = OPP1;
            default:     auto_opp = OPP3;
        endcase
    end

    wire [1:0] want_opp = cfg_dvfs_auto_en ? auto_opp : cfg_force_opp_sel;
    wire [1:0] target   = (!cap_ok_sync && (want_opp > OPP1)) ? OPP1 : want_opp;

    // The first true row applies (spec section 7).
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cur_opp    <= OPP0;
            cur_vid    <= OPP0;
            settle_cnt <= {VDD_SETTLE_W{1'b0}};
        end else if (target < cur_opp) begin
            cur_opp    <= target;
            settle_cnt <= {VDD_SETTLE_W{1'b0}};
        end else if (target == cur_opp) begin
            cur_vid    <= cur_opp;
            settle_cnt <= {VDD_SETTLE_W{1'b0}};
        end else if (cur_vid != target) begin
            cur_vid    <= target;
            settle_cnt <= {VDD_SETTLE_W{1'b0}};
        end else if (!(&settle_cnt)) begin
            settle_cnt <= settle_cnt + 1'b1;
        end else if (vdd_ready_sync) begin
            cur_opp    <= target;
            settle_cnt <= {VDD_SETTLE_W{1'b0}};
        end
    end

endmodule

`default_nettype wire
