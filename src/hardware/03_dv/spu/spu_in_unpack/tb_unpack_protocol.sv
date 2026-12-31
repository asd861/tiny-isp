// SPU Stage 0 directed faults, reset, frame configuration and stall deadlines.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_unpack_protocol;
    reg clk = 0, rst_n = 1;
    always #20.833 clk = ~clk;

    reg ov, gray, split_en;
    reg [7:0] width_code, height_code, split_x;
    reg [5:0] pins;
    reg [18:0] src;
    reg s_valid, m_ready;
    wire [18:0] dst;
    wire s_ready, m_valid;
    spu_in_unpack dut (
        .clk(clk), .rst_n(rst_n), .cfg_ov_mode(ov), .cfg_fmt_gray8(gray),
        .cfg_href_pol(1'b0), .cfg_vsync_pol(1'b0), .cfg_nibble_lsb_first(1'b0),
        .cfg_frame_w_div4(width_code), .cfg_frame_h_div4(height_code),
        .cfg_split_demo_en(split_en), .cfg_split_x(split_x),
        .direct_pix_in(pins[3:0]), .href(pins[4]), .vsync(pins[5]),
        .otu_axis_tvalid(s_valid), .otu_axis_tready(s_ready),
        .otu_axis_tlast(src[18]), .otu_axis_tuser(src[17:16]), .otu_axis_tdata(src[15:0]),
        .m_axis_tvalid(m_valid), .m_axis_tready(m_ready),
        .m_axis_tlast(dst[18]), .m_axis_tuser(dst[17:16]), .m_axis_tdata(dst[15:0])
    );

    localparam integer NO_PUSH = -1, TRIP = -2, OTU_IDLE = -1;
    localparam [5:0] V = 6'h20, H = 6'h10;
    integer ticks = 0, trips = 0, pushed = 0, taken = 0, flushed = 0;
    integer index_in_frame, boundary;
    reg pending = 0, fault, opened;
    reg [18:0] head;

    task automatic reset_dut(input bit camera, input bit mono,
                             input [7:0] w = 1, input [7:0] h = 1);
        begin
            @(negedge clk);
            rst_n = 0;
            ov = camera; gray = mono;
            width_code = w; height_code = h;
            split_en = 1; split_x = 1;
            pins = 0; s_valid = 0; m_ready = 0;
            flushed = flushed + pending;
            pending = 0; fault = 0; opened = 0;
            index_in_frame = 0; boundary = 0;
            #1;
            if ({s_ready, m_valid, dut.stream_fault, dut.frame_open, dut.phase,
                 dut.partial, dut.col_cnt, dut.row_cnt, dut.frame_boundary} !== '0)
                $fatal(1, "Async reset did not clear state after step %0d", ticks);
            @(posedge clk);
            #1 rst_n = 1;
        end
    endtask

    // The caller specifies each *new* complete word, or NO_PUSH / TRIP.
    // Check the old word before replacing it, including on fault edges.
    task automatic step(input integer sample, input bit ready, input integer result);
        reg can_take;
        begin
            @(negedge clk);
            pins = ov ? 6'bx : sample[5:0];
            src = ov ? sample[18:0] : 19'bx;
            s_valid = ov ? (sample != OTU_IDLE) : 1'bx;
            m_ready = ready;
            ticks = ticks + 1;
            @(posedge clk);
            can_take = ov && width_code != 0 && height_code != 0 &&
                       !fault && (!pending || ready);
            if (s_ready !== can_take || dut.push !== (result >= 0) ||
                dut.out_fire !== (pending && ready))
                $fatal(1, "Step %0d handshake mismatch sample=%05h ready=%b", ticks, sample, ready);
            if (dut.push && {dut.stream_fault, dut.fault_now} !== 2'b00)
                $fatal(1, "Step %0d wrote a pixel during a fault", ticks);
            if (m_valid !== pending || (pending && dst !== head))
                $fatal(1, "Step %0d old output changed", ticks);
            if (pending && ready) begin
                pending = 0;
                taken = taken + 1;
            end
            if (result == TRIP) begin
                trips = trips + 1;
                fault = 1;
                opened = 0;
            end else if (result >= 0) begin
                if (pending || fault) $fatal(1, "Illegal test sequence at step %0d", ticks);
                pending = 1;
                head = result[18:0];
                pushed = pushed + 1;
                if (index_in_frame == 0) boundary = split_en ? 2 * split_x : 0;
                index_in_frame = (index_in_frame + 1) % 16;
                if (index_in_frame == 0) opened = 0;
            end else if (!fault && !ov && pins[5]) opened = 1;
            #1;
            if (m_valid !== pending || (pending && dst !== head) ||
                pushed - taken - flushed != pending)
                $fatal(1, "Step %0d output %b/%05h expected %b/%05h", ticks, m_valid, dst, pending, head);
            if (dut.stream_fault !== fault || dut.frame_open !== opened ||
                dut.col_cnt !== index_in_frame % 4 || dut.row_cnt !== index_in_frame / 4 ||
                dut.frame_boundary !== boundary)
                $fatal(1, "Step %0d bad fault, frame state, coordinate or split boundary", ticks);
            if (fault && {s_ready, dut.phase, dut.partial} !== '0)
                $fatal(1, "Fault failed to stop intake at step %0d", ticks);
        end
    endtask

    task automatic first_pixel;
        begin
            step(V, 0, NO_PUSH);
            step(V, 0, NO_PUSH);
            step(6'h1a, 0, NO_PUSH);
            if (gray) step(6'h1b, 0, 19'h3ad55);
            else begin
                step(6'h1b, 0, NO_PUSH);
                step(6'h1c, 0, NO_PUSH);
                step(6'h1d, 0, 19'h3abcd);
            end
        end
    endtask

    // Vary the first ready edge relative to completion of pixel two.
    task automatic deadline(input bit mono, input integer delta);
        integer i, count;
        begin
            reset_dut(0, mono);
            first_pixel();
            count = mono ? 2 : 4;
            for (i = 1; i < count; i = i + 1)
                step(H, i >= count + delta, NO_PUSH);
            if (delta > 0) step(H, 0, TRIP);
            else step(H, 1, 19'h20000);
            step(0, 1, NO_PUSH);
            if (delta > 0) begin
                step(V, 1, NO_PUSH);  // A new VSYNC alone cannot repair a broken row.
                step(H, 1, NO_PUSH);
            end
        end
    endtask

    // Five 4x4 frames. Change the pins after SOF to stress the local snapshot.
    // The second OTU SOF waits behind the final EOL of the first frame.
    task automatic split_frames(input bit camera);
        integer f, i;
        reg [18:0] word_in, expected;
        reg raw;
        begin
            reset_dut(camera, 1);
            for (f = 0; f < 5; f = f + 1) begin
                // Re-enable at the zero boundary, then move it past the
                // right edge. The first pixel must use the new boundary.
                if (f == 3) begin
                    split_en = 1;
                    split_x = 0;
                end
                if (f == 4) split_x = 255;
                if (!ov) step(V, 1, NO_PUSH);
                for (i = 0; i < 16; i = i + 1) begin
                    if (i == 1 && f < 2) begin
                        split_x = 255;
                        split_en = f == 0;
                    end
                    raw = f == 1 || f == 4 || (f == 0 && i % 4 < 2);
                    expected = {i % 4 == 3, raw, i == 0, 16'hffff};
                    word_in = {i % 4 == 3, !raw, i == 0, 16'hffff};
                    if (ov) begin
                        if (f == 1 && i == 0) repeat (2) step(word_in, 0, NO_PUSH);
                        step(word_in, 1, expected);
                    end else begin
                        step(6'h1f, 1, NO_PUSH);
                        step(6'h1f, 1, expected);
                    end
                end
            end
            if (ov) step(OTU_IDLE, 0, NO_PUSH); // Leave final EOL pending for reset.
            else step(H, 1, TRIP);  // Data after frame end, previous EOL drains.
        end
    endtask

    integer d;
    initial begin
        for (d = -1; d <= 1; d = d + 1) begin
            deadline(0, d);
            deadline(1, d);
        end
        reset_dut(0, 0, 0, 1);
        step(V, 1, TRIP);
        reset_dut(1, 0, 1, 0);
        step(19'h10000, 1, TRIP);
        reset_dut(0, 0);
        step(H, 1, TRIP);        // Data before first VSYNC.
        reset_dut(0, 0);
        step(H | V, 1, TRIP);    // Overlap wins over opening a frame.
        reset_dut(0, 1);
        step(V, 1, NO_PUSH);
        step(H | V, 1, TRIP);    // Overlap without a second VSYNC edge.
        reset_dut(0, 1);
        step(V, 1, NO_PUSH);
        step(0, 1, NO_PUSH);
        step(V, 1, TRIP);        // Interrupted empty frame.
        reset_dut(0, 1);
        first_pixel();
        // Cross a row boundary. The fault must freeze both x and y at 1.
        for (d = 1; d <= 4; d = d + 1) begin
            step(H, 1, NO_PUSH);
            step(H, 0, {d == 3, d % 4 < 2, 1'b0, 16'h0000});
        end
        step(6'h1f, 0, NO_PUSH);
        step(V, 0, TRIP);        // Interrupted partial pixel, old word blocked.
        step(0, 0, NO_PUSH);
        step(0, 1, NO_PUSH);

        reset_dut(1, 0);
        step(19'h00000, 1, TRIP);  // Missing SOF.
        step(19'h10000, 1, NO_PUSH);
        reset_dut(1, 0);
        step(19'h50000, 1, TRIP);  // Early EOL.
        reset_dut(1, 0);
        step(19'h10000, 1, 19'h30000);
        step(19'h00001, 1, 19'h20001);
        step(19'h00002, 1, 19'h00002);
        step(19'h00003, 1, TRIP);  // Missing EOL.
        reset_dut(1, 1);
        step(19'h1abcd, 0, 19'h3abcd);
        repeat (3) step(19'h11234, 0, NO_PUSH);
        step(19'h11234, 1, TRIP);  // Unexpected SOF, checked only at handshake.

        reset_dut(0, 0);
        first_pixel();
        step(6'h1a, 0, NO_PUSH);
        step(6'h1b, 0, NO_PUSH);
        step(6'h1c, 0, NO_PUSH);
        repeat (100) step(0, 0, NO_PUSH);
        if ({dut.phase, dut.partial} !== {2'd3, 12'habc})
            $fatal(1, "The incomplete pixel was not held across the gap");
        split_frames(0); // Reset with both a pending and a partial pixel.
        split_frames(1); // Recover from the extra direct nibble.
        reset_dut(1, 0); // Flush the stalled final EOL before a fresh SOF.
        step(19'h1abcd, 1, 19'h3abcd);
        step(OTU_IDLE, 1, NO_PUSH);

        if (pending || flushed != 2 || trips != 14 || pushed != taken + flushed)
            $fatal(1, "Protocol coverage/count mismatch");
        $display("PASS unpack protocol: steps=%0d faults=%0d pushed=%0d delivered=%0d reset_flush=%0d",
                 ticks, trips, pushed, taken, flushed);
        $finish;
    end
endmodule

`default_nettype wire
