// SPU Stage 1. RGB565 black-level correction and horizontal 1x3 spike repair.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module spu_blc_dpc (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        cfg_en_blc,
    input  wire        cfg_en_dpc,
    input  wire  [4:0] cfg_blc_offset,
    input  wire  [4:0] cfg_dpc_thresh,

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
    // p0 is history. Only p1 and the output register owe a beat downstream.
    reg [15:0] p0, p1;
    reg        p0_valid, p1_valid;
    reg  [1:0] p1_user;
    reg        p1_eol;
    wire [15:0] p2, repaired;

    // A normal center needs a new right neighbor. EOL drains on its own.
    wire space = !m_axis_tvalid || m_axis_tready;
    assign s_axis_tready = rst_n && (!p1_valid || space);
    wire in_fire = s_axis_tvalid && s_axis_tready;
    wire emit = rst_n && p1_valid && space && (p1_eol || in_fire);

    // S0 uses the incoming configuration even for the first accepted pixel.
    // S1 still belongs to the frame of the stored center on that edge.
    reg [11:0] frame_cfg;
    wire [11:0] new_cfg = {cfg_en_blc, cfg_en_dpc, cfg_blc_offset, cfg_dpc_thresh};
    wire take_sof = in_fire && s_axis_tuser[0];
    // Select from SOF alone to keep ready out of the arithmetic path.
    // Only in_fire samples p2, and only take_sof commits new_cfg.
    wire en_blc = s_axis_tuser[0] ? cfg_en_blc : frame_cfg[11];
    wire [4:0] blc = s_axis_tuser[0] ? cfg_blc_offset : frame_cfg[9:5];
    wire [4:0] offset = (en_blc && !s_axis_tuser[1]) ? blc : 5'd0;
    wire [4:0] threshold = frame_cfg[4:0];
    wire apply_dpc = frame_cfg[10] && p0_valid && !p1_eol && !p1_user[1];

    // The new S0 sample p2 feeds the window and the current S1 calculation.
    // Green has one more bit, so both of its configuration codes are doubled.
    spu_blc_dpc_channel #(.W(5)) red (
        .pixel(s_axis_tdata[15:11]), .offset(offset), .threshold(threshold),
        .left(p0[15:11]), .center(p1[15:11]),
        .right(p2[15:11]), .result(repaired[15:11])
    );
    spu_blc_dpc_channel #(.W(6)) green (
        .pixel(s_axis_tdata[10:5]), .offset({offset, 1'b0}), .threshold({threshold, 1'b0}),
        .left(p0[10:5]), .center(p1[10:5]),
        .right(p2[10:5]), .result(repaired[10:5])
    );
    spu_blc_dpc_channel #(.W(5)) blue (
        .pixel(s_axis_tdata[4:0]), .offset(offset), .threshold(threshold),
        .left(p0[4:0]), .center(p1[4:0]),
        .right(p2[4:0]), .result(repaired[4:0])
    );

    // Reset discards pending transfers. Invalid payload registers need no reset.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            frame_cfg     <= {2'b11, 5'd0, 5'd6};
            p0_valid      <= 1'b0;
            p1_valid      <= 1'b0;
            m_axis_tvalid <= 1'b0;
        end else begin
            if (take_sof)
                frame_cfg <= new_cfg;
            if (space)
                m_axis_tvalid <= emit;

            if (in_fire) begin
                p0_valid <= p1_valid && !p1_eol;
                p1_valid <= 1'b1;
            end else if (emit) begin
                // Flushed the last pixel without receiving the next row.
                p0_valid <= 1'b0;
                p1_valid <= 1'b0;
            end
        end
    end

    // Nonblocking assignments read the old center. A repaired result never
    // becomes the left neighbor, and each center keeps its own framing bits.
    always @(posedge clk) begin
        if (in_fire) begin
            if (p1_valid && !p1_eol)
                p0 <= p1;
            p1      <= p2;
            p1_user <= s_axis_tuser;
            p1_eol  <= s_axis_tlast;
        end
        if (emit) begin
            m_axis_tdata <= apply_dpc ? repaired : p1;
            m_axis_tuser <= p1_user;
            m_axis_tlast <= p1_eol;
        end
    end
endmodule

// Combinational datapath for one native 5-bit or 6-bit component.
module spu_blc_dpc_channel #(parameter integer W = 5) (
    input  wire [W-1:0] pixel,
    input  wire [W-1:0] offset,
    input  wire [W-1:0] threshold,
    input  wire [W-1:0] left,
    input  wire [W-1:0] center,
    output wire [W-1:0] right,
    output wire [W-1:0] result
);
    // Signed difference: -31..31 for R/B, -62..63 for G. Clamp before slicing.
    wire signed [W:0] diff = $signed({1'b0, pixel}) - $signed({1'b0, offset});
    assign right = diff[W] ? {W{1'b0}} : diff[W-1:0];

    // All threshold comparisons are unsigned and strict. Maximum green
    // sample + threshold = 125, maximum neighbor sum = 126 (seven bits).
    wire [W:0] left_t   = {1'b0, left}   + {1'b0, threshold};
    wire [W:0] right_t  = {1'b0, right}  + {1'b0, threshold};
    wire [W:0] center_t = {1'b0, center} + {1'b0, threshold};
    wire [W:0] sum      = {1'b0, left}   + {1'b0, right};
    wire hot  = ({1'b0, center} > left_t) && ({1'b0, center} > right_t);
    wire dead = (center_t < {1'b0, left}) && (center_t < {1'b0, right});
    assign result = (hot || dead) ? sum[W:1] : center;
endmodule

`default_nettype wire
