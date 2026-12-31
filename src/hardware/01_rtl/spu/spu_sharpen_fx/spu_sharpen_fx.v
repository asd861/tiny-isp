// SPDX-License-Identifier: Apache-2.0
// SPU stage 4. One pending center and one elastic output register.
`timescale 1ns/1ps
`default_nettype none

module spu_sharpen_fx (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        cfg_en_sharp,
    input  wire [1:0]  cfg_fx_mode,
    input  wire [1:0]  cfg_sharp_k,
    input  wire [1:0]  cfg_sharp_coring,

    input  wire [15:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire [1:0]  s_axis_tuser,    // {LEFT_RAW, SOF}
    input  wire        s_axis_tlast,    // EOL

    output reg  [15:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output reg  [1:0]  m_axis_tuser,
    output reg         m_axis_tlast
);
    localparam [1:0] SHARP = 2'd0, EDGE_FX = 2'd1, GRAY = 2'd2;

    reg        enabled;
    reg [1:0]  mode, gain, coring;
    reg [15:0] left_data, center;
    reg [1:0]  center_user;
    reg        center_last, left_valid, center_valid, out_valid;

    wire out_free = !out_valid || m_axis_tready;
    assign m_axis_tvalid = rst_n && out_valid;
    assign s_axis_tready = rst_n && (!center_valid || out_free);
    wire take_in = s_axis_tvalid && s_axis_tready;
    wire advance = rst_n && center_valid && out_free && (center_last || take_in);
    // Adjacent links both ways: old center's right and incoming pixel's left.
    wire adjacent = take_in && center_valid && !center_last && !center_user[1]
                    && !s_axis_tuser[1] && !s_axis_tuser[0];

    // One combinational instance per component. R and B are zero extended.
    function automatic [5:0] channel;
        input [5:0] a, b, c, maximum;
        input [1:0] k;
        input [7:0] limit;
        input       edge_mode;
        reg signed [6:0] diff;
        reg        [6:0] magnitude, sum_lr;
        reg signed [7:0] hp, h, delta;
        reg signed [8:0] total;
        begin
            diff = $signed({1'b0, c}) - $signed({1'b0, a});
            magnitude = diff[6] ? $unsigned(-diff) : $unsigned(diff);
            sum_lr = {1'b0, a} + {1'b0, c};
            hp = $signed({1'b0, b, 1'b0}) - $signed({1'b0, sum_lr});
            h = hp;
            if ((hp[7] ? $unsigned(-hp) : $unsigned(hp)) < limit)
                h = 8'sd0;
            case (k)
                2'd0: delta = 8'sd0;
                2'd1: delta = h >>> 2;
                2'd2: delta = h >>> 1;
                default: delta = h;  // 11: unity gain
            endcase
            total = $signed({3'b000, b}) + $signed({delta[7], delta});
            if (edge_mode)
                channel = magnitude[5:0];
            else if (total[8])
                channel = 6'd0;
            else if (total > $signed({3'b000, maximum}))
                channel = maximum;
            else
                channel = total[5:0];
        end
    endfunction

    wire [7:0] threshold = (coring == 2'd3) ? 8'd4 : {6'd0, coring};
    wire outline = mode == EDGE_FX;
    wire [5:0] red = channel({1'b0, left_data[15:11]}, {1'b0, center[15:11]},
                              {1'b0, s_axis_tdata[15:11]}, 6'd31, gain, threshold, outline);
    wire [5:0] grn = channel(left_data[10:5], center[10:5], s_axis_tdata[10:5],
                              6'd63, gain, threshold, outline);
    wire [5:0] blu = channel({1'b0, left_data[4:0]}, {1'b0, center[4:0]},
                              {1'b0, s_axis_tdata[4:0]}, 6'd31, gain, threshold, outline);
    wire [7:0] gray_sum = {2'd0, center[15:11], 1'b0} + {1'b0, center[10:5], 1'b0}
                        + {2'd0, center[4:0], 1'b0};
    reg [15:0] result;
    always @* begin
        result = center;
        if (enabled && !center_user[1]) begin
            case (mode)
                SHARP, EDGE_FX: if (left_valid && adjacent) result = {red[4:0], grn, blu[4:0]};
                GRAY: result = {gray_sum[7:3], gray_sum[7:2], gray_sum[7:3]};
                default: result = {5'd0, center[10:5], 5'd0};  // 11: green
            endcase
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            {enabled, mode, gain, coring} <= 7'd0;
            left_valid <= 1'b0;
            center_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            if (take_in) begin
                if (s_axis_tuser[0])
                    {enabled, mode, gain, coring} <= {cfg_en_sharp, cfg_fx_mode,
                                                      cfg_sharp_k, cfg_sharp_coring};
                left_valid <= adjacent;
                if (adjacent)
                    left_data <= center;
                center_valid <= 1'b1;
                {center, center_user, center_last} <= {s_axis_tdata, s_axis_tuser, s_axis_tlast};
            end else if (advance) begin
                center_valid <= 1'b0;
                left_valid <= 1'b0;
            end

            // EOL advances even when the input becomes permanently idle.
            if (out_free) begin
                out_valid <= advance;
                if (advance)
                    {m_axis_tdata, m_axis_tuser, m_axis_tlast} <= {result, center_user, center_last};
            end
        end
    end
endmodule

`default_nettype wire
