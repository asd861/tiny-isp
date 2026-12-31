// Post-WB 3A tap. One accepted pixel per clock, one shared frame-end divider.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module spu_3a_stats (
    input  wire              clk,
    input  wire              rst_n,
    input  wire       [15:0] snoop_tdata,
    input  wire              snoop_tvalid,
    input  wire              snoop_tready,
    input  wire        [1:0] snoop_tuser,    // {LEFT_RAW, SOF}
    input  wire              snoop_tlast,    // EOL
    input  wire              cfg_auto_ae_en,
    input  wire        [7:0] cfg_ae_target_lo,
    input  wire        [7:0] cfg_ae_target_hi,
    input  wire              opu_frame_done,

    output reg               stats_done,
    output reg         [7:0] ae_mean,
    output reg         [7:0] clip_hi,
    output reg         [7:0] clip_lo,
    output reg         [7:0] awb_r_mean,
    output reg         [7:0] awb_g_mean,
    output reg         [7:0] awb_b_mean,
    output reg signed  [3:0] ae_delta
);
    localparam [7:0] CLIP_HI_Y8 = 8'd240, CLIP_LO_Y8 = 8'd15;
    localparam [17:0] MAX_SAMPLES = 18'd260100;  // 510 x 510
    localparam [2:0] WAIT_SOF = 3'd0, COLLECT = 3'd1, LOAD = 3'd2,
                     STEP = 3'd3, PUBLISH = 3'd4, ACK = 3'd5;
    localparam [2:0] MEAN_Y = 3'd0, HIGH = 3'd1, LOW = 3'd2,
                     MEAN_R = 3'd3, MEAN_G = 3'd4, MEAN_B = 3'd5;

    reg [2:0] state, item, bit_index;
    reg x_odd, y_odd, auto_en;
    reg [7:0] target_lo, target_hi;
    reg [17:0] n, n_hi, n_lo;
    reg [27:0] sum_y, sum_r, sum_g, sum_b;

    // S0. An unaccepted SOF must not clear the old frame. A raw pixel
    // still advances the sampling grid. Frame completion takes priority.
    wire receiving = (state == WAIT_SOF) || (state == COLLECT);
    wire finish = receiving && opu_frame_done;
    wire fire = snoop_tvalid && snoop_tready;
    wire take = receiving && !opu_frame_done && fire &&
                (snoop_tuser[0] || (state == COLLECT));
    wire start = take && snoop_tuser[0];
    wire x = !start && x_odd;
    wire y = !start && y_odd;
    wire pick = take && !x && !y && !snoop_tuser[1];
    wire count_sample = pick && (start || (n < MAX_SAMPLES));

    wire [7:0] r8 = {snoop_tdata[15:11], snoop_tdata[15:13]};
    wire [7:0] g8 = {snoop_tdata[10:5],  snoop_tdata[10:9]};
    wire [7:0] b8 = {snoop_tdata[4:0],   snoop_tdata[4:2]};
    wire [9:0] light = {2'b00, r8} + {1'b0, g8, 1'b0} + {2'b00, b8};
    wire [7:0] y8 = light[9:2];

    // No snooped frame (e.g. standalone OPU bars) still needs a DONE
    // response. Use an empty frame and the live enable at C0 in that case.
    wire empty_event = finish && (state == WAIT_SOF);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_odd     <= 1'b0;
            y_odd     <= 1'b0;
            auto_en   <= 1'b0;
            target_lo <= 8'd96;
            target_hi <= 8'd160;
        end else begin
            if (take) begin
                x_odd <= !snoop_tlast && !x;
                y_odd <= snoop_tlast ? !y : y;
            end
            if (start || empty_event) begin
                auto_en   <= cfg_auto_ae_en;
                target_lo <= cfg_ae_target_lo;
                target_hi <= cfg_ae_target_hi;
            end
        end
    end

    // S2. The six numerators fit in 26 bits. For M < 256*N the high
    // 18 bits of M are already a remainder < N. Bring down one of the
    // eight remaining bits per clock, appending one quotient bit.
    reg [25:0] work;
    wire [25:0] numerator = (item == MEAN_Y) ? sum_y[25:0] :
                            (item == HIGH)   ? {n_hi, 8'b0} :
                            (item == LOW)    ? {n_lo, 8'b0} :
                            (item == MEAN_R) ? sum_r[25:0] :
                            (item == MEAN_G) ? sum_g[25:0] : sum_b[25:0];
    wire [18:0] trial = work[25:7];
    wire [19:0] diff = {1'b0, trial} - {2'b00, n};
    wire [17:0] remainder = diff[19] ? trial[17:0] : diff[17:0];
    wire [25:0] work_next = {remainder, work[6:0], !diff[19]};

    // N=0 has priority over a full clip count. The only quotient of 256
    // is the full clip ratio. Saturate that result before narrowing.
    wire no_samples = (n == 18'd0);
    wire full_clip = ((item == HIGH) && (n_hi == n)) ||
                     ((item == LOW)  && (n_lo == n));
    wire bypass = no_samples || full_clip;
    wire [7:0] quotient = no_samples ? 8'd0 :
                          full_clip  ? 8'd255 : work_next[7:0];
    wire save = (state == STEP) && (bit_index == 3'd7);

    // S1 and result scratch storage. The first sample contributes on
    // the same edge as the clear. With LEFT_RAW at SOF the base is zero.
    // At frame end each numerator is retired only after its last use.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            n     <= 18'd0;
            n_hi  <= 18'd0;
            n_lo  <= 18'd0;
            sum_y <= 28'd0;
            sum_r <= 28'd0;
            sum_g <= 28'd0;
            sum_b <= 28'd0;
        end else if (count_sample) begin
            n     <= (start ? 18'd0 : n)     + 18'd1;
            n_hi  <= (start ? 18'd0 : n_hi)  + {17'd0, (y8 >= CLIP_HI_Y8)};
            n_lo  <= (start ? 18'd0 : n_lo)  + {17'd0, (y8 <= CLIP_LO_Y8)};
            sum_y <= (start ? 28'd0 : sum_y) + {20'd0, y8};
            sum_r <= (start ? 28'd0 : sum_r) + {20'd0, r8};
            sum_g <= (start ? 28'd0 : sum_g) + {20'd0, g8};
            sum_b <= (start ? 28'd0 : sum_b) + {20'd0, b8};
        end else if (start || empty_event) begin
            n     <= 18'd0;
            n_hi  <= 18'd0;
            n_lo  <= 18'd0;
            sum_y <= 28'd0;
            sum_r <= 28'd0;
            sum_g <= 28'd0;
            sum_b <= 28'd0;
        end else if (save) begin
            if (item == MEAN_Y) sum_y[7:0] <= quotient;
            if (item == HIGH)   n_hi[7:0]  <= quotient;
            if (item == LOW)    n_lo[7:0]  <= quotient;
            if (item == MEAN_R) sum_r[7:0] <= quotient;
            if (item == MEAN_G) sum_g[7:0] <= quotient;
            if (item == MEAN_B) sum_b[7:0] <= quotient;
        end
    end

    // C0 ends collection. Six slots of 1 load + 8 iterations always take
    // 54 clocks, including empty frames and saturated ratios.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= WAIT_SOF;
            item      <= MEAN_Y;
            bit_index <= 3'd0;
            work      <= 26'd0;
        end else if (receiving) begin
            if (finish) begin
                item  <= MEAN_Y;
                state <= LOAD;
            end else if (start) begin
                state <= COLLECT;
            end
        end else if (state == LOAD) begin
            work      <= numerator;
            bit_index <= 3'd0;
            state     <= STEP;
        end else if (state == STEP) begin
            if (!bypass)
                work <= work_next;
            if (save) begin
                if (item == MEAN_B) begin
                    state <= PUBLISH;
                end else begin
                    item  <= item + 3'd1;
                    state <= LOAD;
                end
            end else begin
                bit_index <= bit_index + 3'd1;
            end
        end else if (state == PUBLISH) begin
            state <= ACK;
        end else begin
            state <= WAIT_SOF;
        end
    end

    // S3. Unsigned brightness comparison, signed offset arithmetic.
    // The 5-bit intermediate can represent both -9 and +8.
    wire [7:0] mean_y = sum_y[7:0];
    wire signed [4:0] prev = $signed({ae_delta[3], ae_delta});
    wire signed [4:0] step = (mean_y < target_lo) ?  5'sd1 :
                             (mean_y > target_hi) ? -5'sd1 : 5'sd0;
    wire signed [4:0] candidate = prev + step;
    wire signed [3:0] saturated = (candidate >  5'sd7) ? 4'sd7 :
                                  (candidate < -5'sd8) ? 4'sb1000 :
                                  $signed(candidate[3:0]);

    // Issue one coherent result at C55. At C56 the CRU samples it
    // while stats_done is high and WB can use the new offset at SOF.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stats_done <= 1'b0;
            ae_mean    <= 8'd0;
            clip_hi    <= 8'd0;
            clip_lo    <= 8'd0;
            awb_r_mean <= 8'd0;
            awb_g_mean <= 8'd0;
            awb_b_mean <= 8'd0;
            ae_delta   <= 4'sd0;
        end else begin
            stats_done <= (state == PUBLISH);
            if (state == PUBLISH) begin
                ae_mean    <= mean_y;
                clip_hi    <= n_hi[7:0];
                clip_lo    <= n_lo[7:0];
                awb_r_mean <= sum_r[7:0];
                awb_g_mean <= sum_g[7:0];
                awb_b_mean <= sum_b[7:0];
                if (!auto_en)
                    ae_delta <= 4'sd0;
                else if (!no_samples && (target_lo <= target_hi))
                    ae_delta <= saturated;
            end
        end
    end
endmodule

`default_nettype wire
