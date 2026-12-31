// Self-checking SPU Stage 1 timing, limits and optional Python Golden replay.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_spu_blc_dpc #(
    parameter integer PIXELS = 0,
    parameter integer FRAMES = 0
);
    reg clk = 0, rst_n = 1;
    always #20.833 clk = ~clk;

    // Configuration = {en_blc, en_dpc, offset, threshold}.
    // Transfer = {EOL, LEFT_RAW, SOF, RGB565}.
    reg [11:0] cfg = 12'hc06;
    reg [18:0] src = 0;
    wire [18:0] dst;
    reg s_valid = 0, m_ready = 0;
    wire s_ready, m_valid;

    spu_blc_dpc dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_en_blc(cfg[11]), .cfg_en_dpc(cfg[10]),
        .cfg_blc_offset(cfg[9:5]), .cfg_dpc_thresh(cfg[4:0]),
        .s_axis_tdata(src[15:0]), .s_axis_tuser(src[17:16]), .s_axis_tlast(src[18]),
        .s_axis_tvalid(s_valid), .s_axis_tready(s_ready),
        .m_axis_tdata(dst[15:0]), .m_axis_tuser(dst[17:16]), .m_axis_tlast(dst[18]),
        .m_axis_tvalid(m_valid), .m_axis_tready(m_ready)
    );

    // Two-entry queue of expected transfers. The head becomes visible only
    // after a right neighbor arrives or an EOL gets a chance to drain.
    reg [18:0] head, tail;
    reg visible = 0, blocked = 0, row_start = 1, left_valid = 0;
    reg [11:0] active_cfg;
    integer depth = 0, accepted = 0, delivered = 0, dropped = 0;
    integer stalls = 0, gaps = 0;
    integer stall_run = 0, max_stall = 0, sof_stalls = 0, eol_stalls = 0;

    // +combined uses 8x8 frames with both corrections on, once per split mode.
    // Count accepted words only, independent of how often the source waits.
    reg combined = 0, raw_prefix;
    reg [2047:0] seen = 0;
    integer words = 0, clamped = 0, all_spikes = 0, green_only = 0, no_spike = 0;
    task automatic check_combined(input [18:0] word);
        integer x, y, offset, sum;
        reg [2:0] mask;
        begin
            x = words % 8;
            y = (words / 8) % 8;
            if (x == 0 && y == 0) begin
                raw_prefix = word[17];
                if (cfg[11:10] !== 2'b11 || seen[{raw_prefix,cfg[9:0]}])
                    $fatal(1, "Repeated or disabled combined configuration %h", cfg);
                seen[{raw_prefix,cfg[9:0]}] = 1;
            end
            if (word[18:16] !== {x==7, raw_prefix && (x<2), x==0 && y==0})
                $fatal(1, "Bad combined input markers at transfer %0d", words);
            offset = cfg[9:5];
            sum = offset + cfg[4:0];
            // At x=5, the x=4 center must see the original post-BLC x=3.
            // y=0..3 probe below/equal. At +1, some spikes are unreachable
            // after clipping the stimulus to RGB565. G has one extra step.
            if (x == 5 && y < 6) begin
                mask = {sum < 31, sum <= 31, sum < 31};
                if ({dut.emit,dut.apply_dpc} !== 2'b11 ||
                    {dut.red.hot,dut.green.hot,dut.blue.hot} !== (y==4 ? mask : 3'b0) ||
                    {dut.red.dead,dut.green.dead,dut.blue.dead} !== (y==5 ? mask : 3'b0))
                    $fatal(1, "Incorrect combined decision at index %0d cfg=%h", words, cfg);
                if (y >= 4) begin
                    if (mask == 7) all_spikes = all_spikes + 1;
                    else if (mask == 2) green_only = green_only + 1;
                    else no_spike = no_spike + 1;
                end
            end
            if (y == 6 && x >= 3 && x <= 5) begin
                if (dut.p2 !== (x < 5 ? 16'd0 : (offset==31 ? 16'h0020 : 16'h0821)))
                    $fatal(1, "BLC clamp mismatch at index %0d cfg=%h", words, cfg);
                if (x == 3 && offset > 0) clamped = clamped + 1;
            end
            words = words + 1;
        end
    endtask

    task automatic reset_dut;
        begin
            @(negedge clk);
            rst_n = 0;
            s_valid = 0;
            active_cfg = {2'b11, 5'd0, 5'd6};
            #1;
            if ({s_ready, m_valid, dut.p1_valid, dut.p0_valid} !== 4'b0 ||
                dut.frame_cfg !== active_cfg)
                $fatal(1, "Asynchronous reset failed");
            dropped = dropped + depth;
            depth = 0;
            visible = 0;
            blocked = 0;
            row_start = 1;
            left_valid = 0;
            @(posedge clk);
            #1 rst_n = 1;
        end
    endtask

    task automatic step(input bit valid, input [18:0] stimulus,
                        input [18:0] answer, input bit ready);
        reg push;
        begin
            @(negedge clk);
            if (blocked && (!valid || stimulus !== src))
                $fatal(1, "Source changed a blocked transfer");
            s_valid = valid;
            src = stimulus;
            m_ready = ready;
            @(posedge clk);
            if (s_ready !== (depth < 2 || ready) || m_valid !== visible)
                $fatal(1, "Handshake mismatch at input %0d depth=%0d", accepted, depth);
            if (visible && dst !== head)
                $fatal(1, "Output %0d changed: got %05h expected %05h", delivered, dst, head);
            blocked = valid && !s_ready;
            push = valid && s_ready;
            if (!valid) gaps = gaps + 1;
            if (visible && !ready) begin
                stalls = stalls + 1;
                stall_run = stall_run + 1;
                if (stall_run > max_stall) max_stall = stall_run;
                if (head[16]) sof_stalls = sof_stalls + 1;
                if (head[18]) eol_stalls = eol_stalls + 1;
            end else stall_run = 0;
            if (visible && ready) begin
                delivered = delivered + 1;
                head = tail;
                depth = depth - 1;
                visible = 0;
            end
            // Pop the old output before making the next result visible.
            if (depth != 0 && (head[18] || push)) visible = 1;
            if (push) begin
                if (^({stimulus, answer, cfg}) === 1'bx || stimulus[18:16] !== answer[18:16])
                    $fatal(1, "Missing or invalid vector at input %0d", accepted);
                if (combined) check_combined(stimulus);
                if (stimulus[16]) active_cfg = cfg;
                left_valid = !row_start;
                row_start = stimulus[18];
                if (depth == 0) head = answer;
                else tail = answer;
                depth = depth + 1;
                accepted = accepted + 1;
            end
            if (depth == visible) left_valid = 0;
            #1; // Sample the new registers after all nonblocking updates.
            if (m_valid !== visible || (visible && dst !== head))
                $fatal(1, "Output %0d cfg=%03h got=%05h valid=%b expected=%05h valid=%b",
                       delivered, active_cfg, dst, m_valid, head, visible);
            if (dut.frame_cfg !== active_cfg || dut.p0_valid !== left_valid ||
                dut.p1_valid !== (depth > visible))
                $fatal(1, "Unexpected frame or window state after input %0d", accepted);
        end
    endtask

    task automatic drain;
        begin
            repeat (2) step(0, 0, 0, 1);
            if (depth != 0) $fatal(1, "EOL did not drain in two clocks");
        end
    endtask

    // Spec 5.6. A..D are red values [13,31,15,15]. E is deliberately
    // darker than D and F so using a left neighbor across rows would fail.
    task automatic timing(input bit pause_at_eol);
        integer pair;
        begin
            cfg = {2'b11, 5'd3, 5'd6};
            for (pair = 0; pair < 2; pair = pair + 1) begin
                step(1, {2'b00, pair==0, 16'h6800}, {2'b00, pair==0, 16'h5000}, 1); // A
                step(1, 19'h0f800, 19'h05800, 1); // B
                step(1, 19'h07800, 19'h06000, 1); // C
                step(1, 19'h47800, 19'h46000, 1); // D
                if (pause_at_eol) begin
                    step(0, 0, 0, 0);             // C' stalled, D waiting
                    step(0, 0, 0, 1);             // C' delivered, D' registered
                    step(1, 19'h01800, 19'h00000, 0); // E accepted while D' stalls
                    step(1, 19'h06800, 19'h05000, 0); // F blocked
                end else
                    step(1, 19'h01800, 19'h00000, 1); // E
                step(1, 19'h06800, 19'h05000, 1); // F
                if (pause_at_eol) step(0, 0, 0, 1);
                step(1, 19'h07000, 19'h05800, 1); // G
                step(1, 19'h47800, 19'h46000, 1); // H
                drain();
            end
        end
    endtask

    // Each group of four hex digits describes one pixel, left to right.
    task automatic frame4(input [11:0] controls, input [63:0] row, input [63:0] result);
        integer i;
        reg [2:0] flags;
        begin
            cfg = controls;
            for (i = 0; i < 16; i = i + 1) begin
                flags = {i%4 == 3, 1'b0, i == 0};
                step(1, {flags, row[63-16*(i%4) -: 16]},
                        {flags, result[63-16*(i%4) -: 16]}, 1);
            end
            // Keep the tail pending to exercise back-to-back frames.
        end
    endtask

    task automatic limits;
        begin
            frame4({2'b10,5'd31,5'd0}, 64'h0000_ffff_0000_ffff, 64'h0000_0020_0000_0020);
            frame4({2'b01,5'd0,5'd31}, 64'hffff_0000_ffff_0000, 64'hffff_07e0_f81f_0000);
            frame4({2'b01,5'd0,5'd0},  64'hffff_0000_ffff_0000, 64'hffff_ffff_0000_0000);
            frame4({2'b01,5'd0,5'd6},  64'h0000_f800_0000_f800, 64'h0000_0000_f800_f800);
            frame4({2'b01,5'd0,5'd6},  64'h5000_9000_6000_6000, 64'h5000_9000_6000_6000);
            frame4({2'b01,5'd0,5'd6},  64'h5000_9800_6000_6000, 64'h5000_5800_6000_6000);
            frame4({2'b01,5'd0,5'd6},  64'h0000_f800_0800_0800, 64'h0000_0000_0800_0800);
            frame4({2'b00,5'd31,5'd0}, 64'h0000_ffff_0000_0020, 64'h0000_ffff_0000_0020);
            $display("PASS 4x4 BLC underflow, DPC limits, equality, odd sum, no feedback and bypass");
        end
    endtask

    task automatic split_and_reset;
        integer y;
        begin
            // Stalled SOF must not update frame_cfg. LEFT_RAW still commits it.
            cfg = {2'b11, 5'd2, 5'd6};
            repeat (2) step(1, 19'h33800, 19'h33800, 0);
            for (y = 0; y < 4; y = y + 1) begin
                step(1, {2'b01, y==0, 16'h3800}, {2'b01, y==0, 16'h3800}, 1);
                cfg = 0; // Mid-frame changes must have no effect.
                step(1, 19'h23800, 19'h23800, 1);
                step(1, 19'h07800, 19'h06800, 1); // 13 - raw 7 == threshold
                step(1, 19'h43800, 19'h42800, 1);
            end
            drain();
            step(1, 19'h1ffff, 19'h1ffff, 1);
            step(1, 19'h00000, 19'h00000, 1);
            step(0, 0, 0, 0);
            reset_dut(); // discard two pixels, including a stalled output
            frame4({2'b11,5'd31,5'd31}, 64'hffff_ffff_ffff_ffff, 64'h0020_0020_0020_0020);
            drain();
            $display("PASS timing tables, EOL drain, stalled SOF, split, frame settings and reset");
        end
    endtask

    reg [18:0] stim [0:(PIXELS > 0 ? PIXELS-1 : 0)];
    reg [18:0] gold [0:(PIXELS > 0 ? PIXELS-1 : 0)];
    reg [11:0] settings [0:(FRAMES > 0 ? FRAMES-1 : 0)];
    task automatic replay;
        integer i, frame, start_count, start_accepted, start_gaps, start_stalls, replay_gaps;
        reg [63:0] seed_arg;
        reg [31:0] seed, prng;
        string base;
        begin
            if (!$value$plusargs("vectors=%s", base)) $fatal(1, "Missing +vectors");
            $readmemh({base, "/input.memh"}, stim);
            $readmemh({base, "/expected.memh"}, gold);
            $readmemh({base, "/config.memh"}, settings);
            combined = $test$plusargs("combined");
            // Keep the original sequence when replaying without a seed.
            seed = 32'hb1c0d0c0;
            if ($test$plusargs("seed=")) begin
                if (!$value$plusargs("seed=%d", seed_arg) || ^seed_arg === 1'bx ||
                    seed_arg == 0 || seed_arg > 64'hffff_ffff)
                    $fatal(1, "Expected +seed=1..4294967295");
                seed = seed_arg[31:0];
            end
            prng = seed;
            frame = 0;
            start_count = delivered;
            start_accepted = accepted;
            start_stalls = stalls;
            start_gaps = gaps;
            stall_run = 0;
            max_stall = 0;
            sof_stalls = 0;
            eol_stalls = 0;
            for (i = 0; i < PIXELS; i = i + 1) begin
                if (stim[i][16]) begin
                    if (frame >= FRAMES) $fatal(1, "Unexpected SOF at %0d", i);
                    cfg = settings[frame];
                    frame = frame + 1;
                end
                // A successful push often required [31:30] != 0. Use other
                // bits for gaps and drive unknown payloads on invalid cycles.
                if (prng[28:26] == 0) step(0, 19'bx, 19'bx, prng[25]);
                do begin
                    prng = prng * 1664525 + 1013904223;
                    step(1, stim[i], gold[i], prng[31:30] != 0);
                end while (blocked);
            end
            replay_gaps = gaps - start_gaps; // Exclude the final two drain clocks.
            if (replay_gaps == 0 || max_stall < 2 || sof_stalls == 0 || eol_stalls == 0)
                $fatal(1, "Seed %0d missed gaps, multi-cycle stalls or SOF/EOL stalls", seed);
            $display("Golden flow control: input gaps=%0d output stalls=%0d",
                     replay_gaps, stalls - start_stalls);
            drain();
            if (frame != FRAMES || accepted - start_accepted != PIXELS ||
                delivered - start_count != PIXELS)
                $fatal(1, "Golden replay count mismatch");
            $display("PASS random timing: seed=%0d accepted=%0d delivered=%0d gaps=%0d stalls=%0d max_stall=%0d sof_stalls=%0d eol_stalls=%0d",
                     seed, accepted - start_accepted, delivered - start_count,
                     replay_gaps, stalls - start_stalls, max_stall, sof_stalls, eol_stalls);
            $display("PASS Golden replay: %0d frames, %0d 19-bit transfers", frame, PIXELS);
            if (combined) begin
                if (!(&seen) || words != 2048*64 || clamped != 31*32*2 ||
                    all_spikes != 496*4 || green_only != 32*4 || no_spike != 496*4)
                    $fatal(1, "Incomplete BLC/DPC cross coverage");
                $display("PASS combined: configs=1024 split_modes=2 frames=%0d words=%0d clamps=%0d rgb=%0d green_only=%0d none=%0d",
                         frame, words, clamped, all_spikes, green_only, no_spike);
                combined = 0;
            end
        end
    endtask

    task automatic maximum_frame;
        integer x, y;
        reg [2:0] flags;
        reg white, expected_white;
        begin
            // Black/white checkerboard. Every interior pixel is a spike.
            // The white level after BLC is (30,61,30) = 16'hf7be.
            cfg = {2'b11, 5'd1, 5'd6};
            for (y = 0; y < 1020; y = y + 1)
                for (x = 0; x < 1020; x = x + 1) begin
                    flags = {x == 1019, 1'b0, x == 0 && y == 0};
                    white = x[0] ^ y[0];
                    expected_white = white ^ (x > 0 && x < 1019);
                    step(1, {flags, white ? 16'hffff : 16'h0000},
                            {flags, expected_white ? 16'hf7be : 16'h0000}, 1);
                end
            drain();
            $display("PASS 1020x1020 checkerboard: 1040400 consecutive transfers");
        end
    endtask

    initial begin
        if ($test$plusargs("waves")) begin
            $dumpfile("blc_limits.vcd");
            $dumpvars(0, dut);
        end
        reset_dut();
        timing(0);
        timing(1);
        limits();
        split_and_reset();
        if ($test$plusargs("waves")) $dumpoff;
        if (PIXELS > 0) replay();
        if ($test$plusargs("max_frame")) maximum_frame();
        if (depth || delivered + dropped != accepted || dropped != 2)
            $fatal(1, "Transfer count mismatch or untested reset");
        $display("PASS spu_blc_dpc: accepted=%0d delivered=%0d reset_flush=%0d stalls=%0d gaps=%0d",
                 accepted, delivered, dropped, stalls, gaps);
        $finish;
    end
endmodule

`default_nettype wire
