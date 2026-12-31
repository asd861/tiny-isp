// SPDX-License-Identifier: Apache-2.0
// Stage 0 -> Stage 1. Replay the same 4x4 image over both physical interfaces.
`timescale 1ns/1ps
`default_nettype none

module tb_unpack_blc;
    reg clk = 0, rst_n = 0, camera = 0;
    always #20.833 clk = !clk;

    reg [18:0] source [0:15], expected [0:15];
    reg [18:0] otu;
    reg otu_valid, href, vsync, sink_ready;
    reg [3:0] nibble;
    wire otu_ready, mid_valid, mid_ready, sink_valid;
    wire [18:0] mid, sink; // {EOL, LEFT_RAW, SOF, RGB565}

    spu_in_unpack unpack (
        .clk(clk), .rst_n(rst_n), .cfg_ov_mode(camera), .cfg_fmt_gray8(1'b0),
        .cfg_href_pol(1'b0), .cfg_vsync_pol(1'b0), .cfg_nibble_lsb_first(1'b0),
        .cfg_frame_w_div4(8'd1), .cfg_frame_h_div4(8'd1),
        .cfg_split_demo_en(1'b1), .cfg_split_x(8'd1),
        .direct_pix_in(nibble), .href(href), .vsync(vsync),
        .otu_axis_tvalid(otu_valid), .otu_axis_tready(otu_ready),
        .otu_axis_tdata(otu[15:0]), .otu_axis_tuser(otu[17:16]), .otu_axis_tlast(otu[18]),
        .m_axis_tvalid(mid_valid), .m_axis_tready(mid_ready),
        .m_axis_tdata(mid[15:0]), .m_axis_tuser(mid[17:16]), .m_axis_tlast(mid[18])
    );

    spu_blc_dpc blc (
        .clk(clk), .rst_n(rst_n), .cfg_en_blc(1'b1), .cfg_en_dpc(1'b1),
        .cfg_blc_offset(5'd3), .cfg_dpc_thresh(5'd6),
        .s_axis_tvalid(mid_valid), .s_axis_tready(mid_ready),
        .s_axis_tdata(mid[15:0]), .s_axis_tuser(mid[17:16]), .s_axis_tlast(mid[18]),
        .m_axis_tvalid(sink_valid), .m_axis_tready(sink_ready),
        .m_axis_tdata(sink[15:0]), .m_axis_tuser(sink[17:16]), .m_axis_tlast(sink[18])
    );

    task automatic replay(input bit ov);
        integer tick, sent, phase, crossed, delivered, pauses, upstream_pauses;
        reg mid_wait, sink_wait;
        reg [18:0] tagged_pixel;
        begin
            @(negedge clk);
            rst_n = 0;
            camera = ov;
            sent = 0; phase = 0; crossed = 0; delivered = 0;
            pauses = 0; upstream_pauses = 0;
            mid_wait = 0; sink_wait = 0;
            // Fixed duration includes a long idle tail to catch extra outputs.
            for (tick = 0; tick < 80; tick = tick + 1) begin
                @(negedge clk);
                rst_n = 1;
                otu_valid = ov && sent < 16;
                otu = otu_valid ? source[sent] : 19'd0;
                vsync = !ov && tick == 0;
                href = !ov && !vsync && sent < 16;
                nibble = href ? source[sent][15 - 4*phase -: 4] : 4'd0;
                // Hold the first processed pixel and EOL for one cycle per row.
                sink_ready = !(ov && sink_valid && delivered[1] && !sink_wait);

                @(posedge clk);
                if ((^{mid_valid, mid_ready, sink_valid, otu_ready}) === 1'bx ||
                    unpack.stream_fault !== 1'b0)
                    $fatal(1, "Chain control/fault error ov=%b tick=%0d", ov, tick);
                if ((mid_wait && !mid_valid) || (sink_wait && !sink_valid))
                    $fatal(1, "Dropped valid during stall ov=%b tick=%0d", ov, tick);
                mid_wait = mid_valid && !mid_ready;
                sink_wait = sink_valid && !sink_ready;

                // Compare every valid cycle, including holds. Only handshakes
                // advance the corresponding reference index.
                if (sink_valid) begin
                    if (delivered >= crossed || sink !== expected[delivered])
                        $fatal(1, "BLC ov=%b i=%0d got=%h want=%h",
                               ov, delivered, sink, expected[delivered]);
                    if (sink_ready) delivered = delivered + 1;
                    else pauses = pauses + 1;
                end
                if (mid_valid) begin
                    tagged_pixel = {crossed[1:0] == 3, !crossed[1], crossed == 0,
                                    source[crossed][15:0]};
                    if (crossed >= sent || mid !== tagged_pixel)
                        $fatal(1, "Unpack ov=%b i=%0d got=%h want=%h",
                               ov, crossed, mid, tagged_pixel);
                    if (mid_ready) crossed = crossed + 1;
                end
                if (otu_valid) begin
                    if (otu_ready) sent = sent + 1;
                    else upstream_pauses = upstream_pauses + 1;
                end
                if (href) begin
                    if (phase == 3) sent = sent + 1;
                    phase = (phase + 1) % 4;
                end
            end
            if (sent != 16 || crossed != 16 || delivered != 16 ||
                (ov && (pauses != 8 || upstream_pauses == 0)))
                $fatal(1, "Chain ov=%b sent=%0d crossed=%0d delivered=%0d stalls=%0d/%0d",
                       ov, sent, crossed, delivered, pauses, upstream_pauses);
            $display("Chain ov=%b sent=%0d crossed=%0d delivered=%0d sink_stalls=%0d otu_stalls=%0d",
                     ov, sent, crossed, delivered, pauses, upstream_pauses);
        end
    endtask

    string vectors;
    integer i;
    initial begin
        if (!$value$plusargs("vectors=%s", vectors)) $fatal(1, "Missing +vectors=directory");
        $readmemh({vectors, "/otu_input.memh"}, source);
        $readmemh({vectors, "/blc_expected.memh"}, expected);
        for (i = 0; i < 16; i = i + 1)
            if ((^{source[i], expected[i]}) === 1'bx) $fatal(1, "Missing vector %0d", i);
        replay(1'b1);
        replay(1'b0);
        $display("PASS unpack + blc: 2 paths, 32 pixels");
        $finish;
    end
endmodule

`default_nettype wire
