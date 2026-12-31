// SPU Stage 0. Direct video pins or OTU stream to framed RGB565.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module spu_in_unpack (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        cfg_ov_mode,
    input  wire        cfg_fmt_gray8,
    input  wire        cfg_href_pol,
    input  wire        cfg_vsync_pol,
    input  wire        cfg_nibble_lsb_first,
    input  wire  [7:0] cfg_frame_w_div4,
    input  wire  [7:0] cfg_frame_h_div4,
    input  wire        cfg_split_demo_en,
    input  wire  [7:0] cfg_split_x,

    input  wire  [3:0] direct_pix_in,
    input  wire        href,
    input  wire        vsync,

    input  wire [15:0] otu_axis_tdata,
    input  wire        otu_axis_tvalid,
    output wire        otu_axis_tready,
    input  wire  [1:0] otu_axis_tuser,
    input  wire        otu_axis_tlast,

    output reg  [15:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    input  wire        m_axis_tready,
    output reg   [1:0] m_axis_tuser,   // {LEFT_RAW, SOF}
    output reg         m_axis_tlast    // EOL
);
    // Coordinates refer to the next complete pixel to store. Widen before
    // scaling and guard zero sizes so the last index cannot underflow.
    reg [9:0] col_cnt, row_cnt;
    reg [8:0] frame_boundary;
    wire size_ok = (cfg_frame_w_div4 != 0) && (cfg_frame_h_div4 != 0);
    wire [9:0] x_last = size_ok ? {cfg_frame_w_div4, 2'b00} - 10'd1 : 10'd0;
    wire [9:0] y_last = size_ok ? {cfg_frame_h_div4, 2'b00} - 10'd1 : 10'd0;
    wire sof = (col_cnt == 0) && (row_cnt == 0);
    wire eol = (col_cnt == x_last);
    wire end_of_frame = eol && (row_cnt == y_last);

    // A stalled output may drain even after an input fault. No new pixels
    // are accepted until the whole pixel pipeline is reset.
    reg stream_fault;
    wire run = rst_n && size_ok && !stream_fault;
    wire space = !m_axis_tvalid || m_axis_tready;
    wire out_fire = rst_n && m_axis_tvalid && m_axis_tready;
    assign otu_axis_tready = run && cfg_ov_mode && space;
    wire otu_fire = otu_axis_tvalid && otu_axis_tready;
    wire markers_ok = (otu_axis_tuser[0] == sof) && (otu_axis_tlast == eol);

    // S0a. Only active HREF samples count. The newest previous nibble is
    // always in partial[3:0]. The final nibble feeds the output directly.
    reg v_prev, frame_open;
    reg [1:0] phase;
    reg [11:0] partial;
    wire h_active = href ^ cfg_href_pol;
    wire v_active = vsync ^ cfg_vsync_pol;
    wire v_rise = v_active && !v_prev;
    wire direct_take = run && !cfg_ov_mode && frame_open && h_active && !v_active;
    wire [1:0] last_phase = cfg_fmt_gray8 ? 2'd1 : 2'd3;
    wire direct_done = direct_take && (phase == last_phase);
    wire [15:0] rgb = cfg_nibble_lsb_first
        ? {direct_pix_in, partial[3:0], partial[7:4], partial[11:8]}
        : {partial, direct_pix_in};
    wire [7:0] gray = cfg_nibble_lsb_first
        ? {direct_pix_in, partial[3:0]} : {partial[3:0], direct_pix_in};
    wire [15:0] direct_pixel = cfg_fmt_gray8 ? {gray[7:3], gray[7:2], gray[7:3]} : rgb;
    wire [15:0] pixel = cfg_ov_mode ? otu_axis_tdata : direct_pixel;

    // The direct source has no ready pin. Never overwrite a pending word
    // or append a new frame to a truncated row in the downstream window.
    wire direct_error = (h_active && (v_active || !frame_open)) ||
                        (v_rise && frame_open) || (direct_done && !space);
    wire fault_now = !size_ok || (cfg_ov_mode ? (otu_fire && !markers_ok) : direct_error);
    wire push = cfg_ov_mode ? (otu_fire && markers_ok) : (direct_done && space);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            stream_fault <= 1'b0;
        else if (fault_now)
            stream_fault <= 1'b1;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            v_prev     <= 1'b0;
            frame_open <= 1'b0;
            phase      <= 2'd0;
            partial    <= 12'd0;
        end else if (cfg_ov_mode || stream_fault || fault_now) begin
            v_prev     <= 1'b0;
            frame_open <= 1'b0;
            phase      <= 2'd0;
            partial    <= 12'd0;
        end else begin
            v_prev <= v_active;
            if (v_rise) begin
                frame_open <= 1'b1;
            end else if (direct_done) begin
                frame_open <= !end_of_frame;
                phase      <= 2'd0;
                partial    <= 12'd0;
            end else if (direct_take) begin
                phase   <= phase + 2'd1;
                partial <= {partial[7:0], direct_pix_in};
            end
        end
    end

    // S0b. The first pixel uses the current active split configuration.
    // Copy it on push, even when the new output has to wait for ready.
    wire [8:0] new_boundary = cfg_split_demo_en ? {cfg_split_x, 1'b0} : 9'd0;
    wire [8:0] boundary = sof ? new_boundary : frame_boundary;
    wire is_left_raw = col_cnt < {1'b0, boundary};

    // A legal direct frame starts only after reset or the last pixel of
    // the previous frame. Both leave the next coordinate at (0, 0).
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            col_cnt        <= 10'd0;
            row_cnt        <= 10'd0;
            frame_boundary <= 9'd0;
        end else if (push) begin
            if (sof)
                frame_boundary <= new_boundary;
            col_cnt <= eol ? 10'd0 : col_cnt + 10'd1;
            if (eol)
                row_cnt <= end_of_frame ? 10'd0 : row_cnt + 10'd1;
        end
    end

    // Single registered output. Simultaneous push and out_fire replaces
    // the delivered word without a bubble. Invalid payload needs no reset.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            m_axis_tvalid <= 1'b0;
        else if (push || out_fire)
            m_axis_tvalid <= push;
    end

    always @(posedge clk) begin
        if (push) begin
            m_axis_tdata <= pixel;
            m_axis_tuser <= {is_left_raw, sof};
            m_axis_tlast <= eol;
        end
    end
endmodule

`default_nettype wire
