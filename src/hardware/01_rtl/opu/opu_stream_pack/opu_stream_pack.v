// SPDX-License-Identifier: Apache-2.0
// OPU pixel-source mux and single-slot RGB565 / Gray8 serializer.
`timescale 1ns/1ps
`default_nettype none

module opu_stream_pack (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        run,
    input  wire        cfg_opu_test_pat,
    input  wire        cfg_fmt_gray8,
    input  wire        cfg_nibble_lsb_first,

    input  wire [15:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire [1:0]  s_axis_tuser,
    input  wire        s_axis_tlast,

    input  wire [15:0] pat_axis_tdata,
    input  wire        pat_axis_tvalid,
    output wire        pat_axis_tready,
    input  wire [1:0]  pat_axis_tuser,
    input  wire        pat_axis_tlast,

    output wire [3:0]  nib_data,
    output wire        nib_valid,
    output wire        nib_sof,
    output wire        nib_eol
);

    reg [15:0] pixel;
    reg        saved_sof, saved_eol, full;
    reg [1:0]  i;

    // Configuration is stable while running. At most one source sees ready.
    wire active = rst_n && run;
    wire [1:0] last_i = cfg_fmt_gray8 ? 2'd1 : 2'd3;
    wire slot_ready = active && (!full || i == last_i);
    assign s_axis_tready   = slot_ready && !cfg_opu_test_pat;
    assign pat_axis_tready = slot_ready &&  cfg_opu_test_pat;

    wire accept = (s_axis_tvalid   && s_axis_tready) ||
                  (pat_axis_tvalid && pat_axis_tready);
    // TUSER[1] is the split-screen flag. Only TUSER[0] (SOF) travels to sync.
    wire [17:0] selected = cfg_opu_test_pat
        ? {pat_axis_tdata, pat_axis_tuser[0], pat_axis_tlast}
        : {s_axis_tdata,   s_axis_tuser[0],   s_axis_tlast};

    // The old last nibble is sampled on the same edge that reloads the slot.
    always @(posedge clk) begin
        if (!active) begin
            {pixel, saved_sof, saved_eol} <= 18'd0;
            full <= 1'b0;
            i    <= 2'd0;
        end else if (accept) begin
            {pixel, saved_sof, saved_eol} <= selected;
            full <= 1'b1;
            i    <= 2'd0;
        end else if (full && i < last_i) begin
            i    <= i + 2'd1;
        end else begin
            full <= 1'b0;
            i    <= 2'd0;
        end
    end

    // idx counts from the least significant nibble of the selected format.
    // XOR with 1 or 3 reverses the order for two or four nibbles respectively.
    wire [1:0] idx = cfg_nibble_lsb_first ? i : (i ^ last_i);
    wire [3:0] rgb_hi = idx[0] ? pixel[15:12] : pixel[11:8];
    wire [3:0] rgb_lo = idx[0] ? pixel[7:4]   : pixel[3:0];
    wire [3:0] rgb = idx[1] ? rgb_hi : rgb_lo;
    // G = pixel[10:5]. Gray8 replicates G[5:4] into its bottom two bits.
    wire [3:0] gray = idx[0] ? pixel[10:7] : {pixel[6:5], pixel[10:9]};

    assign nib_valid = active && full;
    assign nib_data  = nib_valid ? (cfg_fmt_gray8 ? gray : rgb) : 4'd0;
    assign nib_sof   = nib_valid && saved_sof && i == 2'd0;
    assign nib_eol   = nib_valid && saved_eol && i == last_i;

endmodule

`default_nettype wire
