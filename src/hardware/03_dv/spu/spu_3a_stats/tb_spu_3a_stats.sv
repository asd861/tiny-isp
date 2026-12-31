// Replay 22-bit traces. The independent Python Golden packs one 235-bit
// {config, accumulators at C0, published results at C56} word per frame.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_spu_3a_stats;
    reg clk = 0, rst_n = 0;
    always #20.833 clk = !clk;

    reg [21:0] tick = 0;
    wire done_in = tick[21], ready = tick[20], valid = tick[19];
    wire eol = tick[18], sof = tick[16];
    reg [234:0] golden = 0;
    wire stats_done;
    wire [7:0] mean_y, hi, lo, red, green, blue;
    wire signed [3:0] delta;
    wire [51:0] result = {mean_y, hi, lo, red, green, blue, delta};

    spu_3a_stats dut (
        .clk(clk), .rst_n(rst_n),
        .snoop_tdata(tick[15:0]), .snoop_tvalid(valid), .snoop_tready(ready),
        .snoop_tuser(tick[17:16]), .snoop_tlast(eol), .opu_frame_done(done_in),
        .cfg_auto_ae_en(golden[234]), .cfg_ae_target_lo(golden[233:226]),
        .cfg_ae_target_hi(golden[225:218]), .stats_done(stats_done),
        .ae_mean(mean_y), .clip_hi(hi), .clip_lo(lo),
        .awb_r_mean(red), .awb_g_mean(green), .awb_b_mean(blue), .ae_delta(delta)
    );
    wire [165:0] totals = {dut.n, dut.sum_y, dut.sum_r, dut.sum_g, dut.sum_b,
                           dut.n_hi, dut.n_lo};

    string prefix;
    integer trace_fd, gold_fd, rc, pixels, frames, cycle = 0;
    integer accepted = 0, completed = 0, gaps = 0, stalls = 0;
    integer max_stall = 0, consecutive = 0, sof_stalls = 0, eol_stalls = 0;
    integer c0 = -100, age;
    reg [31:0] seed;
    reg [18:0] held;
    reg [51:0] previous = 0;
    reg active = 0;

`ifdef STATS_SWEEP
    `include "stats_sweep.svh"
`endif

    initial begin
        if (!$value$plusargs("prefix=%s", prefix)) $fatal(1, "Need +prefix=<input stem>");
`ifdef STATS_SWEEP
        $readmemh({prefix, "_sample.memh"}, contributions);
`endif
        if (!$value$plusargs("pixels=%d", pixels)) pixels = 38400;
        if (!$value$plusargs("frames=%d", frames)) frames = 2;
        if (!$value$plusargs("seed=%d", seed)) seed = 42;
        trace_fd = $fopen({prefix, ".memh"}, "r");
        gold_fd = $fopen({prefix, "_expected.memh"}, "r");
        if (trace_fd == 0 || gold_fd == 0) $fatal(1, "Failed to open %s", prefix);
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1;
        rc = $fscanf(trace_fd, "%h", tick);
        while (rc == 1) begin
            #1; // Let the decoded wires settle after the falling-edge drive.
            if (^tick === 1'bx) $fatal(1, "Unknown trace bit at %0d", cycle);
            if (consecutive && (!valid || tick[18:0] !== held))
                $fatal(1, "Payload changed in a stall at %0d", cycle);
            if (valid && !ready) begin
                held = tick[18:0];
                stalls = stalls + 1;
                consecutive = consecutive + 1;
                if (consecutive > max_stall) max_stall = consecutive;
                if (sof) sof_stalls = sof_stalls + 1;
                if (eol) eol_stalls = eol_stalls + 1;
            end else consecutive = 0;
            if (!valid) gaps = gaps + 1;
            if (valid && ready) begin
                if (sof == active || cycle - c0 <= 56)
                    $fatal(1, "Invalid frame start at %0d", cycle);
                if (sof) begin
                    if ($fscanf(gold_fd, "%h", golden) != 1 || ^golden === 1'bx)
                        $fatal(1, "Missing Golden frame %0d", completed);
                    active = 1;
                end
                accepted = accepted + 1;
            end
            if (done_in) begin
                if (valid || !active) $fatal(1, "Unexpected frame pulse at %0d", cycle);
                if (totals !== golden[217:52])
                    $fatal(1, "Frame %0d C0 totals %h expected %h", completed, totals, golden[217:52]);
                active = 0;
                c0 = cycle;
            end
            age = cycle - c0;
            // Sample like the CRU, before the nonblocking assignments.
            @(posedge clk);
            if (stats_done !== (age == 56) || result !== previous)
                $fatal(1, "Unstable result or wrong pulse before edge %0d C%0d", cycle, age);
            if (age == 56) begin
                if (result !== golden[51:0]) $fatal(1, "Bad CRU data at frame %0d", completed);
                completed = completed + 1;
            end
            if (dut.state == dut.STEP && !dut.bypass &&
                (dut.work_next[25:8] < dut.n) !== 1'b1)
                $fatal(1, "Remainder out of bounds at C%0d", age);
            #1;
            if (age == 55) previous = golden[51:0];
            if (stats_done !== (age == 55) || result !== previous)
                $fatal(1, "Frame %0d C%0d result %h expected %h done=%b",
                       completed, age, result, previous, stats_done);
            cycle = cycle + 1;
            @(negedge clk);
            rc = $fscanf(trace_fd, "%h", tick);
        end
        if (!$feof(trace_fd)) $fatal(1, "Malformed trace after clock %0d", cycle);
        rc = $fscanf(gold_fd, "%h", golden);
        if (rc == 1 || !$feof(gold_fd)) $fatal(1, "Leftover or malformed Golden record");
        $fclose(trace_fd);
        $fclose(gold_fd);
        if (active || consecutive || completed != frames || accepted != pixels || stats_done)
            $fatal(1, "Incomplete 3A replay: accepted=%0d frames=%0d", accepted, completed);
`ifdef STATS_SWEEP
        report_sweep();
`endif
        $display("PASS Golden replay: %0d frames, %0d pixels, C0 sums and C56 52-bit results", completed, accepted);
        $display("PASS random timing: seed=%0d accepted=%0d frames=%0d stalls=%0d gaps=%0d max_stall=%0d sof_stalls=%0d eol_stalls=%0d",
                 seed, accepted, completed, stalls, gaps, max_stall, sof_stalls, eol_stalls);
        // RGB565 expansion skips Y=15. Exercise just the equality point
        // in isolation, after the unmodified end-to-end trace has passed.
        if ($test$plusargs("comparator")) begin
            force dut.y8 = 8'd15;
            tick = 22'h190000;
            @(posedge clk);
            #1;
            if (dut.n !== 18'd1 || dut.sum_y !== 28'd15 ||
                dut.n_lo !== 18'd1 || dut.n_hi !== 18'd0)
                $fatal(1, "Y=15 was not classified as dark");
            release dut.y8;
            $display("PASS isolated comparator: Y=15 at internal luma input");
        end
        $finish;
    end
endmodule

`default_nettype wire
