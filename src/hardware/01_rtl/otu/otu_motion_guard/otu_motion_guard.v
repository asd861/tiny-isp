/*
 * Camera motion guard, PD_CAM_RX. Cycle-accurate functional reference.
 * Symmetric sampling grid, two reusable accumulators, fixed-point shifts.
 * SPDX-License-Identifier: Apache-2.0
 */
`timescale 1ns/1ps
`default_nettype none

module otu_motion_guard (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [15:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tready,
    input  wire [1:0]  s_axis_tuser,
    input  wire        s_axis_tlast,
    input  wire [7:0]  cfg_motion_thresh,
    input  wire [7:0]  cfg_frame_w_div4,
    input  wire [7:0]  cfg_frame_h_div4,
    output reg         motion_hit
);

    // Constant shift-add operations implement (77R + 150G + 29B) >> 8.
    // Keep all 16 bits until after adding the three weighted channels.
    wire [15:0] r = {8'd0, s_axis_tdata[15:11], s_axis_tdata[15:13]};
    wire [15:0] g = {8'd0, s_axis_tdata[10:5],  s_axis_tdata[10:9]};
    wire [15:0] b = {8'd0, s_axis_tdata[4:0],   s_axis_tdata[4:2]};
    wire [15:0] weighted = ((r << 6) + (r << 3) + (r << 2) + r)
                         + ((g << 7) + (g << 4) + (g << 2) + (g << 1))
                         + ((b << 4) + (b << 3) + (b << 2) + b);

    // Sample 2, 4 or 8 distinct positions along an axis of one quadrant.
    // d is a quarter of the full frame span. Fold the far half for symmetry.
    // Four fixed bin centers use only constant shifts, adds and a subtraction.
    function sample_axis;
        input [8:0] pos;
        input [7:0] d;
        reg [8:0] folded;
        reg [10:0] span;
        begin
            span = {3'd0, d};
            folded = pos < {1'b0, d} ? pos : ({d, 1'b0} - 9'd1 - pos);
            if (d <= 8'd2)
                sample_axis = 1'b1;
            else if (d == 8'd3)
                sample_axis = folded != 9'd1;
            else
                sample_axis = ({2'd0, folded} == (span >> 3))
                           || ({2'd0, folded} == ((span + (span << 1)) >> 3))
                           || ({2'd0, folded} == ((span + (span << 2)) >> 3))
                           || ({2'd0, folded} == (((span << 3) - span) >> 3));
        end
    endfunction

    function [2:0] sample_log;
        input [7:0] d;
        begin
            sample_log = d == 8'd1 ? 3'd1 : (d < 8'd4 ? 3'd2 : 3'd3);
        end
    endfunction

    // Legal counts are exactly 4, 8, 16, 32 or 64 samples. Scale to Q8.4
    // before rounding. Keep the widened result until the defensive clamp.
    function [11:0] grid_q4;
        input [13:0] total;
        input [2:0] count_log;
        reg [15:0] scaled;
        begin
            case (count_log)
                3'd2: scaled = {total, 2'b00};
                3'd3: scaled = {1'b0, total, 1'b0};
                3'd4: scaled = {2'b00, total};
                3'd5: scaled = {3'b000, total[13:1]};
                3'd6: scaled = {4'b0000, total[13:2]};
                default: scaled = 16'd0;
            endcase
            grid_q4 = scaled > 16'd4080 ? 12'd4080 : scaled[11:0];
        end
    endfunction

    function [11:0] distance;
        input [11:0] a;
        input [11:0] b;
        begin
            distance = (a >= b) ? (a - b) : (b - a);
        end
    endfunction

    reg [9:0] x, y;
    reg in_frame;
    reg [13:0] sum_left, sum_right;
    reg [11:0] top_left, top_right;
    reg [11:0] prev_tl, prev_tr, prev_bl, prev_br;
    reg prev_valid;

    wire take = s_axis_tvalid && s_axis_tready && !s_axis_tuser[1];
    wire sof = s_axis_tuser[0];
    wire [9:0] half_w = {1'b0, cfg_frame_w_div4, 1'b0};
    wire [9:0] half_h = {1'b0, cfg_frame_h_div4, 1'b0};
    wire [9:0] col = sof ? 10'd0 : x;
    wire [9:0] row = sof ? 10'd0 : y;
    wire right_half = col >= half_w;
    wire [9:0] local_x = right_half ? col - half_w : col;
    wire [9:0] local_y = row >= half_h ? row - half_h : row;
    wire last_col = col == ({cfg_frame_w_div4, 2'b00} - 10'd1);
    wire last_row = row == ({cfg_frame_h_div4, 2'b00} - 10'd1);
    wire half_end = (row == half_h - 10'd1) && last_col && s_axis_tlast;
    wire eof = last_row && last_col && s_axis_tlast;
    wire selected = !local_x[9] && !local_y[9]
                 && sample_axis(local_x[8:0], cfg_frame_w_div4)
                 && sample_axis(local_y[8:0], cfg_frame_h_div4);
    wire [13:0] contribution = selected ? {6'd0, weighted[15:8]} : 14'd0;
    // One adder shared by the two sides. The half-end beat is on the right.
    // Legal accumulated values never exceed 64 samples of 255 (16320).
    wire [13:0] sum_updated = (right_half ? sum_right : sum_left) + contribution;
    wire [2:0] count_log = sample_log(cfg_frame_w_div4) + sample_log(cfg_frame_h_div4);
    wire [11:0] left_q = grid_q4(sum_left, count_log);
    wire [11:0] right_q = grid_q4(sum_updated, count_log);
    wire [11:0] limit = {2'b00, cfg_motion_thresh, 2'b00};
    wire changed = (distance(top_left, prev_tl) >= limit)
                 || (distance(top_right, prev_tr) >= limit)
                 || (distance(left_q, prev_bl) >= limit)
                 || (distance(right_q, prev_br) >= limit);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x <= 10'd0;
            y <= 10'd0;
            in_frame <= 1'b0;
            sum_left <= 14'd0;
            sum_right <= 14'd0;
            top_left <= 12'd0;
            top_right <= 12'd0;
            prev_tl <= 12'd0;
            prev_tr <= 12'd0;
            prev_bl <= 12'd0;
            prev_br <= 12'd0;
            prev_valid <= 1'b0;
            motion_hit <= 1'b0;
        end else begin
            motion_hit <= 1'b0;
            if (take) begin
                if (sof) begin
                    // Restart even after an abandoned lower half. Preserve
                    // the last complete reference until a new EOF commits.
                    x <= 10'd1;
                    y <= 10'd0;
                    in_frame <= 1'b1;
                    sum_left <= contribution;
                    sum_right <= 14'd0;
                end else if (in_frame) begin
                    if (eof) begin
                        motion_hit <= prev_valid && changed;
                        prev_tl <= top_left;
                        prev_tr <= top_right;
                        prev_bl <= left_q;
                        prev_br <= right_q;
                        prev_valid <= 1'b1;
                        in_frame <= 1'b0;
                    end else begin
                        if (s_axis_tlast) begin
                            x <= 10'd0;
                            y <= y + 10'd1;
                        end else begin
                            x <= x + 10'd1;
                        end
                        if (half_end) begin
                            top_left <= left_q;
                            top_right <= right_q;
                            sum_left <= 14'd0;
                            sum_right <= 14'd0;
                        end else if (selected) begin
                            if (right_half)
                                sum_right <= sum_updated;
                            else
                                sum_left <= sum_updated;
                        end
                    end
                end
            end
        end
    end
endmodule

`default_nettype wire
