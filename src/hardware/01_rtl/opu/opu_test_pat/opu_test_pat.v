// SPDX-License-Identifier: Apache-2.0
// Test pixel source. The packer selects this stream or the normal SPU stream.
`timescale 1ns/1ps
`default_nettype none

module opu_test_pat (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        run,
    input  wire        cfg_opu_test_pat,
    input  wire [7:0]  cfg_frame_w_div4,
    input  wire [7:0]  cfg_frame_h_div4,
    input  wire        cfg_fmt_gray8,
    input  wire        cfg_force_sleep,

    output wire [15:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire [1:0]  m_axis_tuser,
    output wire        m_axis_tlast
);
    reg [9:0] col;
    reg [9:0] row;
    reg       started;

    wire [9:0] width   = {cfg_frame_w_div4, 2'b00};
    wire [9:0] height  = {cfg_frame_h_div4, 2'b00};
    wire [9:0] col_inc = col + 10'd1;
    wire [9:0] row_inc = row + 10'd1;
    wire       eol     = col_inc == width;
    wire       last_row = row_inc == height;
    wire       active  = rst_n && run && cfg_opu_test_pat &&
                         (width != 10'd0) && (height != 10'd0);
    wire       waiting = !started && (col != 10'd0);
    wire       valid   = active && !waiting && (started || !cfg_force_sleep);

    // Crossing boundary k means 2*col >= k*(width/4). All terms fit in 11 bits.
    wire [10:0] x2 = {col, 1'b0};
    wire [10:0] b1 = {3'b000, cfg_frame_w_div4};
    wire [10:0] b2 = b1 << 1;
    wire [10:0] b3 = b2 + b1;
    wire [10:0] b4 = b1 << 2;
    wire [10:0] b5 = b4 + b1;
    wire [10:0] b6 = b3 << 1;
    wire [10:0] b7 = (b1 << 3) - b1;
    wire [7:1] hit = {(x2 >= b7), (x2 >= b6), (x2 >= b5), (x2 >= b4),
                      (x2 >= b3), (x2 >= b2), (x2 >= b1)};
    wire [2:0] bar;
    assign bar[2] = hit[4];
    assign bar[1] = (hit[2] && !hit[4]) || hit[6];
    assign bar[0] = (hit[1] && !hit[2]) || (hit[3] && !hit[4]) ||
                    (hit[5] && !hit[6]) || hit[7];

    // Gray G6 = 9*(7-bar). Both patterns are wiring and inversions only.
    wire [2:0]  inv_bar = ~bar;
    wire [5:0]  gray_g  = {inv_bar, inv_bar};
    wire [15:0] gray    = {gray_g[5:1], gray_g, gray_g[5:1]};
    wire [15:0] color   = {{5{inv_bar[1]}}, {6{inv_bar[2]}}, {5{inv_bar[0]}}};

    assign m_axis_tvalid = valid;
    assign m_axis_tdata  = valid ? (cfg_fmt_gray8 ? gray : color) : 16'd0;
    assign m_axis_tuser  = {1'b0, valid && (col == 10'd0) && (row == 10'd0)};
    assign m_axis_tlast  = valid && eol;

    always @(posedge clk) begin
        if (!active) begin
            col     <= 10'd0;
            row     <= 10'd0;
            started <= 1'b0;
        end else if (waiting) begin
            // During blanking, count to the 10-bit wrap even if ready is low.
            col <= col_inc;
        end else if (valid) begin
            if (!m_axis_tready) begin
                // Once SOF is offered, a sleep request cannot withdraw it.
                started <= 1'b1;
            end else if (eol && last_row) begin
                // 1024 - (P + 95), P = 2 for Gray8 or 4 for RGB565.
                col     <= cfg_fmt_gray8 ? 10'd927 : 10'd925;
                row     <= 10'd0;
                started <= 1'b0;
            end else begin
                col     <= eol ? 10'd0 : col_inc;
                row     <= eol ? row_inc : row;
                started <= 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
