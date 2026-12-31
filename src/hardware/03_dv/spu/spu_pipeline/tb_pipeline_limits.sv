// Four-stage integration limits, with an unstoppable 1-pixel/clock OTU burst.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_pipeline_limits;
    reg clk = 0, rst_n = 1;
    always #20.833 clk = !clk;

    reg [7:0] units = 1, split = 0;
    reg [4:0] offset = 0, threshold = 31;
    reg [3:0] gain = 4;
    reg [7:0] low_target = 96, high_target = 160;
    reg auto_en = 1;
    reg [18:0] src = 0;
    reg s_valid = 0, m_ready = 1, frame_done = 0;
    wire [18:0] dst;
    wire s_ready, m_valid, stats_done;
    wire [7:0] mean_y, hi, lo, red, green, blue;
    wire signed [3:0] delta;
    wire [51:0] result = {mean_y, hi, lo, red, green, blue, delta};
    localparam [47:0] WHITE = 48'hff_ff_00_ff_ff_ff, BLACK = 48'h00_00_ff_00_00_00;
    reg [51:0] previous = 0;
    integer completed = 0, resets = 0;

    spu_pipeline dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_ov_mode(1'b1), .cfg_fmt_gray8(1'b0), .cfg_href_pol(1'b0),
        .cfg_vsync_pol(1'b0), .cfg_nibble_lsb_first(1'b0),
        .cfg_frame_w_div4(units), .cfg_frame_h_div4(units),
        .cfg_split_demo_en(split != 0), .cfg_split_x(split),
        .cfg_en_blc(1'b1), .cfg_en_dpc(1'b1),
        .cfg_blc_offset(offset), .cfg_dpc_thresh(threshold),
        .cfg_en_wb(1'b1), .cfg_gain_r(gain), .cfg_gain_g(gain), .cfg_gain_b(gain),
        .cfg_auto_ae_en(auto_en), .cfg_ae_target_lo(low_target),
        .cfg_ae_target_hi(high_target),
        .direct_pix_in(4'd0), .href(1'b0), .vsync(1'b0),
        .otu_axis_tdata(src[15:0]), .otu_axis_tuser(src[17:16]),
        .otu_axis_tlast(src[18]), .otu_axis_tvalid(s_valid), .otu_axis_tready(s_ready),
        .m_axis_tdata(dst[15:0]), .m_axis_tuser(dst[17:16]),
        .m_axis_tlast(dst[18]), .m_axis_tvalid(m_valid), .m_axis_tready(m_ready),
        .opu_frame_done(frame_done), .stats_done(stats_done), .ae_delta(delta),
        .ae_mean(mean_y), .clip_hi(hi), .clip_lo(lo),
        .awb_r_mean(red), .awb_g_mean(green), .awb_b_mean(blue)
    );

    // Wait past any abandoned divider deadline, checking every edge.
    task automatic reset_chain;
        begin
            @(negedge clk);
            rst_n = 0;
            frame_done = 0;
            s_valid = 0;
            src = 0;
            m_ready = 1;
            previous = 0;
            resets = resets + 1;
            #1;
            if ({s_ready, dut.unpack_tvalid, dut.blc.p1_valid, dut.blc_tvalid,
                 m_valid, stats_done, result, dut.stats.n, dut.unpack.stream_fault} !== '0)
                $fatal(1, "Pipeline asynchronous reset failed");
            repeat (2) @(posedge clk);
            #1 rst_n = 1;
            repeat (66) begin
                @(posedge clk);
                if (s_ready !== 1'b1 ||
                    {dut.unpack_tvalid, dut.blc_tvalid, m_valid, stats_done, result} !== '0)
                    $fatal(1, "Stale data or feedback after pipeline reset");
            end
        end
    endtask

    // All retained samples in these directed frames have identical channels.
    // Check every numerator before the divider reuses its source registers.
    task automatic check_totals(input integer samples, input [47:0] stats);
        reg [27:0] sy, sr, sg, sb;
        reg [17:0] nh, nl;
        begin
            sy = samples * stats[47:40];
            sr = samples * stats[23:16];
            sg = samples * stats[15:8];
            sb = samples * stats[7:0];
            nh = stats[39:32] == 255 ? samples : 0;
            nl = stats[31:24] == 255 ? samples : 0;
            if ({dut.stats.n, dut.stats.sum_y, dut.stats.sum_r, dut.stats.sum_g,
                 dut.stats.sum_b, dut.stats.n_hi, dut.stats.n_lo} !==
                {samples[17:0], sy, sr, sg, sb, nh, nl})
                $fatal(1, "C0 accumulators frame %0d: N=%0d sumY=%0d expected %0d and %0d",
                       completed, dut.stats.n, dut.stats.sum_y, samples, sy);
        end
    endtask

    // The output packer is modeled here. Let the last WB transfer retire
    // before its pulse. A reset at C25 abandons the entire pending result.
    task automatic finish_frame(input integer samples, input [51:0] expected,
                                input bit interrupt);
        integer age;
        begin
            for (age=-1; age<=(interrupt ? 25 : 56); age=age+1) begin
                @(negedge clk);
                frame_done = (age == 0);
                @(posedge clk);
                if (m_valid !== 1'b0 || stats_done !== (age == 56) ||
                    result !== previous || dut.unpack.stream_fault !== 1'b0)
                    $fatal(1, "Unexpected data or stats at frame %0d C%0d", completed, age);
                if (age == 0) check_totals(samples, expected[51:4]);
                #1;
                if (age == 55) previous = expected;
                if (stats_done !== (age == 55) || result !== previous)
                    $fatal(1, "Frame %0d after C%0d got %h expected %h",
                           completed, age, result, previous);
            end
            if (interrupt) reset_chain();
            else completed = completed + 1;
        end
    endtask

    // At continuous input, latency is one unpack + two BLC/DPC + one WB.
    // A deliberate wrong LEFT_RAW from OTU must be replaced by unpack.
    task automatic run_frame(input [15:0] pixel, corrected, input [47:0] stats,
                             input integer bias, input bit hot = 0, input bit interrupt = 0);
        integer side, total, boundary, t, x;
        reg [18:0] expected;
        begin
            side = units * 4;
            total = side * side;
            boundary = split * 2;
            if (boundary > side) boundary = side;
            for (t=0; t<total+4; t=t+1) begin
                @(negedge clk);
                s_valid = t < total;
                x = t % side;
                src = {x==side-1, x>=boundary, t==0, (hot && x==2) ? 16'hffff : pixel};
                @(posedge clk);
                if (s_ready !== 1'b1 || m_valid !== (t >= 4) ||
                    dut.unpack.stream_fault !== 1'b0 || {stats_done,result} !== {1'b0,previous})
                    $fatal(1, "Pipeline timing at %0dx%0d frame=%0d clock=%0d", side, side, completed, t);
                if (t >= 4) begin
                    x = (t - 4) % side;
                    expected = {x==side-1, x<boundary, t==4, x<boundary ? pixel : corrected};
                    if (dst !== expected)
                        $fatal(1, "Frame %0d pixel %0d got %05h expected %05h",
                               completed, t-4, dst, expected);
                end
            end
            finish_frame(((side-boundary)/2) * (side/2), {stats,bias[3:0]}, interrupt);
        end
    endtask

    task automatic interrupt_stalled;
        integer sent, t;
        reg [18:0] held;
        begin
            sent = 0;
            for (t=0; t<14; t=t+1) begin
                @(negedge clk);
                // Let the first WB transfer reach the tap, then fill every stage.
                m_ready = t <= 4;
                s_valid = 1;
                src = {sent%4==3, 1'b0, sent==0, 16'hffff};
                @(posedge clk);
                if (s_ready) sent = sent + 1;
                if (t == 5) held = dst;
                if (t >= 5 && ({m_valid,s_ready} !== 2'b10 || dst !== held ||
                               dut.stats.n !== 18'd1 || {stats_done,result} !== {1'b0,previous}))
                    $fatal(1, "Stall changed data, counts or feedback at %0d", t);
            end
            if ({dut.unpack_tvalid, dut.blc.p1_valid, dut.blc_tvalid, m_valid} !== 4'b1111 ||
                delta !== 4'sd1 || sent != 5)
                $fatal(1, "Did not reach full pipeline with nonzero prior AE");
            reset_chain();
        end
    endtask

    task automatic bad_markers;
        begin
            @(negedge clk);
            s_valid = 1;
            src = {1'b1, 1'b0, 1'b1, 16'hffff}; // premature EOL
            @(posedge clk);
            if (s_ready !== 1'b1) $fatal(1, "Bad OTU marker not presented");
            @(negedge clk);
            src[18] = 0;
            repeat (8) begin
                @(posedge clk);
                if ({dut.unpack.stream_fault, s_ready, dut.unpack_tvalid, dut.blc_tvalid,
                     m_valid, stats_done, result} !== {1'b1,5'd0,previous})
                    $fatal(1, "Bad framing was not isolated until reset");
            end
            reset_chain();
        end
    endtask

    integer d;
    initial begin
        if ($test$plusargs("waves")) begin
            $dumpfile("pipeline_limits.vcd");
            $dumpvars(0, tb_pipeline_limits);
        end
        reset_chain();
        run_frame(0, 0, BLACK, 1);
        interrupt_stalled();
        run_frame(16'hffff, 16'hffff, WHITE, -1);
        run_frame(0, 0, BLACK, 0, 0, 1);
        run_frame(0, 0, BLACK, 1);
        bad_markers();
        run_frame(16'hffff, 16'hffff, WHITE, -1);
        $display("PASS pipeline recovery: full stall, reset during division, bad EOL lockout");

        // All raw holds the bias. With half raw, only the right half is dark.
        split = 255; offset = 31; gain = 0; threshold = 0;
        run_frame(16'hf800, 0, 48'd0, -1);
        split = 1;
        run_frame(16'h0841, 0, BLACK, 0);
        split = 0; auto_en = 0; offset = 0;
        run_frame(16'hffff, 0, BLACK, 0); // manual zero gain
        auto_en = 1;
        for (d=1; d<=9; d=d+1) run_frame(0, 0, BLACK, d>7 ? 7 : d);
        // BLC maps (6,12,6) to (4,8,4). DPC restores the spike in column 2.
        // Gain 15+7 saturates to 15, giving (15,30,15) and luma 122.
        gain = 15; offset = 2;
        run_frame(16'h3186, 16'h7bcf, 48'h7a_00_00_7b_79_7b, 7, 1);
        threshold = 31; offset = 0; low_target = 0; high_target = 0;
        for (d=6; d>=-10; d=d-1)
            run_frame(16'hffff, 16'hffff, WHITE, d< -8 ? -8 : d);
        gain = 0; low_target = 255; high_target = 255;
        run_frame(16'hffff, 16'h39e7, 48'h3a_00_00_39_3c_39, -7);
        $display("PASS 4x4 pipeline: split, BLC underflow, DPC repair, gain and AE saturation");

        if ($test$plusargs("waves")) $dumpoff;
        if ($test$plusargs("max_frame")) begin
            units = 255; gain = 15; low_target = 96; high_target = 160;
            reset_chain();
            run_frame(16'hffff, 16'hffff, WHITE, -1);
            run_frame(0, 0, BLACK, 0);
            $display("PASS 1020x1020 pipeline: two frames, 2080800 pixels, N=260100, max sum=66325500");
        end
        $display("PASS pipeline limits: frames=%0d resets=%0d C56 checked", completed, resets);
        $finish;
    end
endmodule

`default_nettype wire
