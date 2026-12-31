// SPU Stage 2. One registered RGB565 beat, no multiplier or line storage.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module spu_wb_gain (
    input  wire              clk,
    input  wire              rst_n,
    input  wire              cfg_en_wb,
    input  wire              cfg_auto_ae_en,
    input  wire        [3:0] cfg_gain_r,
    input  wire        [3:0] cfg_gain_g,
    input  wire        [3:0] cfg_gain_b,
    input  wire signed [3:0] ae_delta,

    input  wire [15:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire  [1:0] s_axis_tuser,   // {LEFT_RAW, SOF}
    input  wire        s_axis_tlast,   // EOL
    output reg  [15:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    input  wire        m_axis_tready,
    output reg   [1:0] m_axis_tuser,
    output reg         m_axis_tlast
);

    // A 4-bit unsigned gain plus a 4-bit signed offset spans -8..22.
    // Extend both operands before adding. Only manual mode permits code 0.
    function [3:0] effective_gain;
        input        [3:0] base;
        input signed [3:0] delta;
        input              auto_en;
        reg signed   [5:0] sum;
        begin
            sum = $signed({2'b00, base}) + $signed({{2{delta[3]}}, delta});
            if (!auto_en)
                effective_gain = base;
            else if (sum < 6'sd1)
                effective_gain = 4'd1;
            else if (sum > 6'sd15)
                effective_gain = 4'd15;
            else
                effective_gain = sum[3:0];
        end
    endfunction

    // Non-negative Q2.2 products. Truncate each fraction independently.
    // Extend before shifting and keep all eight bits until saturation.
    function [7:0] scale_q22;
        input [5:0] x;
        input [3:0] gain;
        reg   [7:0] u, whole, fraction;
        begin
            u = {2'b00, x};
            whole    = (gain[3] ? (u << 1) : 8'd0) + (gain[2] ? u        : 8'd0);
            fraction = (gain[1] ? (u >> 1) : 8'd0) + (gain[0] ? (u >> 2) : 8'd0);
            scale_q22 = whole + fraction;
        end
    endfunction

    assign s_axis_tready = rst_n && (!m_axis_tvalid || m_axis_tready);
    wire in_fire  = s_axis_tvalid && s_axis_tready;
    wire take_sof = in_fire && s_axis_tuser[0];

    // Use the incoming configuration on the very first accepted pixel.
    // A LEFT_RAW first pixel still captures settings for the rest of the frame.
    wire [12:0] new_cfg = {cfg_en_wb,
                           effective_gain(cfg_gain_r, ae_delta, cfg_auto_ae_en),
                           effective_gain(cfg_gain_g, ae_delta, cfg_auto_ae_en),
                           effective_gain(cfg_gain_b, ae_delta, cfg_auto_ae_en)};
    reg  [12:0] frame_cfg;
    wire        en_wb;
    wire [3:0]  gain_r, gain_g, gain_b;
    assign {en_wb, gain_r, gain_g, gain_b} = take_sof ? new_cfg : frame_cfg;

    wire [7:0] red   = scale_q22({1'b0, s_axis_tdata[15:11]}, gain_r);
    wire [7:0] green = scale_q22(       s_axis_tdata[10:5],   gain_g);
    wire [7:0] blue  = scale_q22({1'b0, s_axis_tdata[4:0]},   gain_b);
    wire [4:0] r_sat = (red   > 8'd31) ? 5'd31 : red[4:0];
    wire [5:0] g_sat = (green > 8'd63) ? 6'd63 : green[5:0];
    wire [4:0] b_sat = (blue  > 8'd31) ? 5'd31 : blue[4:0];
    wire bypass = !en_wb || s_axis_tuser[1];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            frame_cfg     <= {1'b1, 4'd4, 4'd4, 4'd4};
            m_axis_tvalid <= 1'b0;
        end else begin
            if (take_sof)
                frame_cfg <= new_cfg;
            if (s_axis_tready)
                m_axis_tvalid <= s_axis_tvalid;
        end
    end

    // The payload is meaningful only while valid. Hold it during a stall.
    always @(posedge clk) begin
        if (in_fire) begin
            m_axis_tdata <= bypass ? s_axis_tdata : {r_sat, g_sat, b_sat};
            m_axis_tuser <= s_axis_tuser;
            m_axis_tlast <= s_axis_tlast;
        end
    end
endmodule

`default_nettype wire
