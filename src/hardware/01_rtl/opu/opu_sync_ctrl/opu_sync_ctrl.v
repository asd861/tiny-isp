// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
module opu_sync_ctrl (
    input wire clk, rst_n, run,
    input wire [7:0] cfg_frame_h_div4,
    input wire [3:0] nib_data,
    input wire nib_valid, nib_sof, nib_eol,
    output wire [3:0] pix_out,
    output wire out_valid, out_sof,
    output wire [3:0] uio_oe,
    output wire opu_frame_done
);
    reg in_frame;
    reg [9:0] row;
    reg [3:0] data_q;
    reg valid_q, sof_q, done_q;
    wire active = rst_n && run;
    wire [9:0] height = {cfg_frame_h_div4, 2'b00};
    wire accept = active && (height != 10'd0) && nib_valid && (in_frame || nib_sof);
    wire [9:0] y = nib_sof ? 10'd0 : row;
    wire [9:0] next_y = y + 10'd1;
    wire finish = accept && nib_eol && (next_y == height);

    always @(posedge clk) begin
        if (!active || (height == 10'd0)) begin
            in_frame <= 1'b0;
            row <= 10'd0;
        end else if (accept) begin
            in_frame <= !finish;
            row <= finish ? 10'd0 : (nib_eol ? next_y : y);
        end
        // accept and finish are false on reset. Never hold a pulse over an idle cycle.
        data_q <= accept ? nib_data : 4'd0;
        valid_q <= accept;
        sof_q <= accept && nib_sof;
        done_q <= finish;
    end

    assign pix_out = active ? data_q : 4'd0;
    assign out_valid = active && valid_q;
    assign out_sof = active && sof_q;
    assign opu_frame_done = active && done_q;
    assign uio_oe = {4{active}};
endmodule
`default_nettype wire
