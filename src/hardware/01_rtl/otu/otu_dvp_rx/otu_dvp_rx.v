/*
 * OTU camera input: 4-bit camera samples to registered RGB565 video.
 * Interface and stall recovery: 00_spec/otu/otu_dvp_rx.md.
 * SPDX-License-Identifier: Apache-2.0
 */

`timescale 1ns/1ps
`default_nettype none

module otu_dvp_rx (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [3:0]  pix_in,
    input  wire        cam_href,
    input  wire        cam_vsync,
    input  wire        cam_pclk,
    input  wire [4:0]  cfg_cam_if,
    input  wire        cfg_fmt_gray8,
    output reg  [15:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire [1:0]  m_axis_tuser,
    output reg         m_axis_tlast,
    input  wire [7:0]  cfg_frame_w_div4
);

    // Normalize the configured edge before synchronization. The configuration
    // must stay fixed while this domain is active. Only clk clocks state.
    (* ASYNC_REG = "TRUE" *) reg pclk_meta, pclk_sync;
    reg pclk_prev;
    reg [5:0] pins_d1, pins_d2;
    wire [5:0] pins = {cam_vsync, cam_href, pix_in};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pclk_meta <= 1'b0;
            pclk_sync <= 1'b0;
            pclk_prev <= 1'b0;
            pins_d1   <= 6'd0;
            pins_d2   <= 6'd0;
        end else begin
            pclk_meta <= cam_pclk ^ cfg_cam_if[1];
            pclk_sync <= pclk_meta;
            pclk_prev <= pclk_sync;
            pins_d1   <= pins;
            pins_d2   <= pins_d1;
        end
    end

    // A transition captured at t qualifies the data from t at edge t+2.
    wire sample_en = !cfg_cam_if[0] || (pclk_sync && !pclk_prev);
    wire [5:0] sample_pins = cfg_cam_if[0] ? pins_d2 : pins;
    wire sync_active = sample_pins[5] ^ cfg_cam_if[3];
    wire line_active = sample_pins[4] ^ cfg_cam_if[2];
    wire [3:0] nib = sample_pins[3:0];

    reg receiving;
    reg first_pixel;
    reg [9:0] column;
    reg [1:0] phase;
    reg [11:0] history;
    reg out_sof;

    wire last_nib = phase == (cfg_fmt_gray8 ? 2'd1 : 2'd3);
    wire last_col = column == ({cfg_frame_w_div4, 2'b00} - 10'd1);
    wire slot_free = !m_axis_tvalid || m_axis_tready;
    wire [15:0] color = cfg_cam_if[4]
                       ? {nib, history[3:0], history[7:4], history[11:8]}
                       : {history, nib};
    wire [5:0] gray = cfg_cam_if[4] ? {nib, history[3:2]}
                                   : {history[3:0], nib[3:2]};
    wire [15:0] pixel = cfg_fmt_gray8 ? {gray[5:1], gray, gray[5:1]} : color;

    assign m_axis_tuser = {1'b0, out_sof};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            receiving     <= 1'b0;
            first_pixel   <= 1'b0;
            column        <= 10'd0;
            phase         <= 2'd0;
            history       <= 12'd0;
            m_axis_tvalid <= 1'b0;
            m_axis_tdata  <= 16'd0;
            out_sof       <= 1'b0;
            m_axis_tlast  <= 1'b0;
        end else begin
            // Drain independently of the camera. A simultaneous refill wins.
            if (m_axis_tready)
                m_axis_tvalid <= 1'b0;

            if (sample_en) begin
                if (sync_active) begin
                    // Preserve a previously offered AXI beat across VSYNC.
                    receiving   <= 1'b1;
                    first_pixel <= 1'b1;
                    column      <= 10'd0;
                    phase       <= 2'd0;
                    history     <= 12'd0;
                end else if (receiving && line_active) begin
                    if (!last_nib) begin
                        history <= {history[7:0], nib};
                        phase   <= phase + 2'd1;
                    end else begin
                        phase <= 2'd0;
                        if (slot_free) begin
                            m_axis_tdata  <= pixel;
                            m_axis_tvalid <= 1'b1;
                            out_sof       <= first_pixel;
                            m_axis_tlast  <= last_col;
                            first_pixel   <= 1'b0;
                            column        <= last_col ? 10'd0 : column + 10'd1;
                        end else begin
                            // Keep the stalled beat. Ignore input until the next VSYNC.
                            receiving <= 1'b0;
                        end
                    end
                end
            end
        end
    end
endmodule

`default_nettype wire
