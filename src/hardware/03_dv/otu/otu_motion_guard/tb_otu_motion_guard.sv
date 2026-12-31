// Self-checking directed vectors, no external files.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_otu_motion_guard;
    reg clk = 0;
    reg rst_n = 0;
    reg [15:0] s_axis_tdata = 0;
    reg s_axis_tvalid = 0;
    reg s_axis_tready = 0;
    reg [1:0] s_axis_tuser = 0;
    reg s_axis_tlast = 0;
    reg [7:0] cfg_motion_thresh = 8'd16;
    wire [7:0] cfg_frame_w_div4 = 8'd2;
    wire [7:0] cfg_frame_h_div4 = 8'd2;
    wire motion_hit;
    otu_motion_guard dut (.*);
    always #5 clk = ~clk;

    localparam [47:0] BLACK = 48'd0;
    localparam [47:0] WHITE = {4{12'd4080}};
    reg [47:0] expected_ref;
    reg have_ref;
    integer checked_frames = 0;
    integer checked_cycles = 0;

    task automatic check_outputs(input bit want_hit);
        begin
            if (motion_hit !== want_hit)
                $fatal(1, "t=%0t frame=%0d motion_hit=%b expected=%b",
                       $time, checked_frames, motion_hit, want_hit);
            if (dut.prev_valid !== have_ref ||
                {dut.prev_tl, dut.prev_tr, dut.prev_bl, dut.prev_br} !== expected_ref)
                $fatal(1, "t=%0t prev_valid=%b ref=%h expected %b/%h",
                       $time, dut.prev_valid,
                       {dut.prev_tl, dut.prev_tr, dut.prev_bl, dut.prev_br},
                       have_ref, expected_ref);
            checked_cycles = checked_cycles + 1;
        end
    endtask

    task automatic reset_guard;
        begin
            @(negedge clk);
            rst_n = 0;
            s_axis_tvalid = 0;
            s_axis_tready = 0;
            have_ref = 0;
            expected_ref = BLACK;
            #1;
            check_outputs(0);
            @(posedge clk); #1;
            check_outputs(0);
            rst_n = 1;
        end
    endtask

    // Check pulse width and reference stability on every clock, including stalls.
    task automatic tick(input bit v, input bit r, input bit sof, input bit eol,
                        input [15:0] pixel, input [7:0] threshold, input bit hit);
        begin
            @(negedge clk);
            s_axis_tvalid = v;
            s_axis_tready = r;
            s_axis_tuser = {1'b0, sof};
            s_axis_tlast = eol;
            s_axis_tdata = pixel;
            cfg_motion_thresh = threshold;
            @(posedge clk); #1;
            check_outputs(hit);
        end
    endtask

    // 8x8 -> 16 pixels/quadrant. The 8.4 code equals the sum of luma bytes.
    // Use independent, precomputed RGB565 words instead of duplicating DUT math.
    function automatic [15:0] stimulus(input [11:0] target, input integer rank);
        integer remaining;
        begin
            remaining = {20'd0, target} - rank * 255;
            if (remaining <= 0)
                stimulus = 16'h0000;
            else if (remaining >= 255)
                stimulus = 16'hffff;
            else begin
                case (remaining)
                    1:   stimulus = 16'h0002;
                    63:  stimulus = 16'h41e9;
                    64:  stimulus = 16'h4207;
                    65:  stimulus = 16'h4208;
                    254: stimulus = 16'hfffe;
                    default: stimulus = 16'hxxxx; // invalid test vector
                endcase
            end
        end
    endfunction

    task automatic send_frame(input [47:0] target, input [7:0] threshold,
                              input bit expected_hit);
        integer x, y, q, rank;
        reg [15:0] pixel;
        reg sof, eol, eof;
        begin
            for (y = 0; y < 8; y = y + 1) begin
                for (x = 0; x < 8; x = x + 1) begin
                    q = (y / 4) * 2 + (x / 4);
                    rank = (y % 4) * 4 + (x % 4);
                    // Place BR's first nonzero contribution on the very last beat.
                    if (q == 3)
                        rank = 15 - rank;
                    pixel = stimulus(target[47-12*q -: 12], rank);
                    if (^pixel === 1'bx) $fatal(1, "Unsupported vector %h", target);
                    sof = (x == 0 && y == 0);
                    eol = (x == 7);
                    eof = (eol && y == 7);
                    if (sof || eol)
                        tick(1, 0, sof, eol, pixel, 8'd16, 0);
                    if (eof) begin
                        // Change threshold on the accepting cycle only. The previous
                        // value during the stall must not decide the outcome.
                        tick(1, 0, sof, eol, pixel, 8'd16, 0);
                        expected_ref = target;
                        have_ref = 1;
                    end
                    tick(1, 1, sof, eol, pixel, eof ? threshold : 8'd16,
                         eof && expected_hit);
                end
            end
            checked_frames = checked_frames + 1;
            tick(0, 0, 0, 0, 16'hffff, threshold, 0);
        end
    endtask

    integer quadrant, delta;
    reg [47:0] target_sig;
    initial begin
        reset_guard();
        send_frame(BLACK, 8'd0, 0);    // first frame cannot wake, even at zero
        send_frame(BLACK, 8'd0, 1);
        send_frame(BLACK, 8'd16, 0);
        for (quadrant = 0; quadrant < 4; quadrant = quadrant + 1) begin
            for (delta = 63; delta <= 65; delta = delta + 1) begin
                target_sig = BLACK;
                target_sig[47-12*quadrant -: 12] = delta[11:0];
                send_frame(target_sig, 8'd16, delta >= 64);
                send_frame(BLACK, 8'd16, delta >= 64);
            end
        end

        // The threshold shift must retain both added high bits.
        send_frame({36'd0, 12'd1019}, 8'hff, 0);
        send_frame(BLACK, 8'hff, 0);
        send_frame({36'd0, 12'd1020}, 8'hff, 1);
        send_frame(BLACK, 8'hff, 1);
        send_frame({36'd0, 12'd1021}, 8'hff, 1);
        send_frame(BLACK, 8'hff, 1);
        send_frame(WHITE, 8'hff, 1);
        send_frame(WHITE, 8'hff, 0);

        // A partial black picture is abandoned. Last complete white survives.
        tick(1, 1, 1, 0, 16'h0000, 8'd16, 0);
        repeat (3) tick(1, 1, 0, 0, 16'h0000, 8'd16, 0);
        tick(0, 1, 1, 1, 16'hffff, 8'd16, 0);
        send_frame(BLACK, 8'd16, 1);
        tick(1, 1, 1, 0, 16'hffff, 8'd16, 0);
        reset_guard();
        // Ignore old traffic until the next accepted SOF.
        tick(1, 1, 0, 1, 16'hffff, 8'd16, 0);
        send_frame(WHITE, 8'd16, 0);
        send_frame(BLACK, 8'd16, 1);
        $display("PASS otu_motion_guard frames=%0d checks=%0d", checked_frames, checked_cycles);
        $finish;
    end
endmodule

`default_nettype wire
