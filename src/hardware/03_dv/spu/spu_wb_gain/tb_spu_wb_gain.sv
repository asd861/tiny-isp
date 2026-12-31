// Self-checking standalone limits and optional Python Golden replay.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_spu_wb_gain #(
    parameter integer PIXELS = 0,
    parameter integer FRAMES = 0
);
    reg clk = 0;
    reg rst_n = 1;
    always #20.833 clk = ~clk;

    // Configuration = {enable, auto, R, G, B, signed delta}.
    // Each 19-bit transfer = {EOL, LEFT_RAW, SOF, RGB565}.
    reg [17:0] cfg = {2'b10, 12'h444, 4'h0};
    reg [18:0] src = 0;
    wire [18:0] dst;
    reg s_valid = 0, m_ready = 0;
    wire s_ready, m_valid;

    spu_wb_gain dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_en_wb(cfg[17]), .cfg_auto_ae_en(cfg[16]),
        .cfg_gain_r(cfg[15:12]), .cfg_gain_g(cfg[11:8]), .cfg_gain_b(cfg[7:4]),
        .ae_delta(cfg[3:0]),
        .s_axis_tdata(src[15:0]), .s_axis_tuser(src[17:16]), .s_axis_tlast(src[18]),
        .s_axis_tvalid(s_valid), .s_axis_tready(s_ready),
        .m_axis_tdata(dst[15:0]), .m_axis_tuser(dst[17:16]), .m_axis_tlast(dst[18]),
        .m_axis_tvalid(m_valid), .m_axis_tready(m_ready)
    );

    reg pending = 0;
    reg [18:0] wanted;
    integer received = 0, sent = 0, dropped = 0, stalls = 0, gaps = 0;
    integer stall_run = 0, max_stall = 0, sof_stalls = 0, eol_stalls = 0;
    reg source_held = 0;
    reg [18:0] held_src;

    task automatic reset_dut;
        begin
            @(negedge clk);
            s_valid = 0;
            rst_n = 0;
            #1;
            if (m_valid !== 0 || s_ready !== 0 || dut.frame_cfg !== 13'h1444)
                $fatal(1, "Asynchronous reset failed");
            if (pending) dropped = dropped + 1;
            pending = 0;
            source_held = 0;
            stall_run = 0;
            @(posedge clk);
            #1 rst_n = 1;
        end
    endtask

    // Compare the old output at the handshake edge, then the new register
    // contents after nonblocking updates. A stalled beat must stay intact.
    task automatic step(input bit valid, input [18:0] stimulus,
                        input [18:0] answer, input bit ready);
        reg can_load;
        reg [12:0] old_cfg;
        begin
            @(negedge clk);
            s_valid = valid;
            src = stimulus;
            m_ready = ready;
            @(posedge clk);
            can_load = !pending || ready;
            old_cfg = dut.frame_cfg;
            if (s_ready !== can_load || m_valid !== pending)
                $fatal(1, "Handshake mismatch at input %0d", received);
            if (source_held && (!valid || src !== held_src))
                $fatal(1, "Source changed a blocked input at %0d", received);
            source_held = valid && !can_load;
            if (source_held) held_src = src;
            if (pending && dst !== wanted)
                $fatal(1, "Output %0d changed: got %05h expected %05h", sent, dst, wanted);
            if (pending && ready) sent = sent + 1;
            if (pending && !ready) begin
                stalls = stalls + 1;
                stall_run = stall_run + 1;
                if (stall_run > max_stall) max_stall = stall_run;
                if (dst[16]) sof_stalls = sof_stalls + 1;
                if (dst[18]) eol_stalls = eol_stalls + 1;
            end else stall_run = 0;
            if (!valid) gaps = gaps + 1;
            if (can_load) begin
                pending = valid;
                if (valid) begin
                    if ((^stimulus === 1'bx) || (^answer === 1'bx) || (^cfg === 1'bx))
                        $fatal(1, "Missing or unknown vector at input %0d", received);
                    received = received + 1;
                    wanted = answer;
                end
            end
            #1;
            if (m_valid !== pending || (pending && dst !== wanted))
                $fatal(1, "Input %0d cfg=%05h in=%05h got=%05h valid=%b expected=%05h valid=%b",
                       received, cfg, src, dst, m_valid, wanted, pending);
            if (!(valid && can_load && stimulus[16]) && dut.frame_cfg !== old_cfg)
                $fatal(1, "Configuration changed without accepting SOF");
        end
    endtask

    // Check both hand-calculated extremes and full-frame throughput.
    task automatic solid_frame(input integer side, input [17:0] controls,
                               input [15:0] pixel, input [15:0] result);
        integer x, y;
        reg [2:0] flags;
        begin
            cfg = controls;
            for (y = 0; y < side; y = y + 1)
                for (x = 0; x < side; x = x + 1) begin
                    flags = {x == side-1, 1'b0, x == 0 && y == 0};
                    step(1, {flags, pixel}, {flags, result}, 1);
                end
            $display("PASS %0dx%0d WB=%b AE=%b gains=%0d/%0d/%0d delta=%0d in=%04h out=%04h",
                     side, side, cfg[17], cfg[16], cfg[15:12], cfg[11:8], cfg[7:4],
                     $signed(cfg[3:0]), pixel, dst[15:0]);
        end
    endtask

    // All boundary cases run even with no external files.
    task automatic limits;
        begin
            solid_frame(4, {2'b10, 12'h000, 4'h0}, 16'h0000, 16'h0000);
            solid_frame(4, {2'b10, 12'hfff, 4'h0}, 16'h0000, 16'h0000);
            solid_frame(4, {2'b10, 12'h000, 4'h7}, 16'hffff, 16'h0000);
            solid_frame(4, {2'b10, 12'hfff, 4'h0}, 16'hffff, 16'hffff);
            // All three components land just below, at, and above the maximum.
            solid_frame(4, {2'b10, 12'h888, 4'h0}, 16'h7bef, 16'hf7de);
            solid_frame(4, {2'b10, 12'h444, 4'h0}, 16'hffff, 16'hffff);
            solid_frame(4, {2'b10, 12'h888, 4'h0}, 16'h8410, 16'hffff);
            // RGB=(4,4,4) exposes the effective gain codes directly.
            solid_frame(4, {2'b11, 12'h000, 4'h8}, 16'h2084, 16'h0821);
            solid_frame(4, {2'b11, 12'h89a, 4'h8}, 16'h2084, 16'h0822);
            solid_frame(4, {2'b11, 12'h789, 4'h7}, 16'h2084, 16'h71ef);
            solid_frame(4, {2'b11, 12'hfff, 4'h7}, 16'h2084, 16'h79ef);
            solid_frame(4, {2'b11, 12'h444, 4'hf}, 16'h2084, 16'h1863);
            solid_frame(4, {2'b11, 12'h000, 4'h8}, 16'h0000, 16'h0000);
            solid_frame(4, {2'b11, 12'hfff, 4'h7}, 16'hffff, 16'hffff);
            solid_frame(4, {2'b10, 12'h783, 4'h0}, 16'h5d3d, 16'h97f5);
            solid_frame(4, {2'b10, 12'h07c, 4'h7}, 16'h2104, 16'h01cc);
            solid_frame(4, {2'b11, 12'h07c, 4'h8}, 16'h2104, 16'h0844);
            solid_frame(4, {2'b11, 12'h07c, 4'h7}, 16'h2104, 16'h3b8f);
            solid_frame(4, {2'b01, 12'h783, 4'h7}, 16'h5d3d, 16'h5d3d);
        end
    endtask

    task automatic flow_control;
        begin
            // The last pixel of the previous frame blocks the next SOF twice.
            cfg = {2'b10, 12'h783, 4'h0};
            repeat (2) step(1, 19'h35d3d, 19'h35d3d, 0);
            step(1, 19'h35d3d, 19'h35d3d, 1); // RAW+SOF still commits 7/8/3
            cfg = {2'b00, 12'h000, 4'h0};     // must not affect this frame
            step(1, 19'h25d3d, 19'h25d3d, 1);
            step(1, 19'h05d3d, 19'h097f5, 0);
            step(1, 19'h05d3d, 19'h097f5, 1);
            step(1, 19'h45d3d, 19'h497f5, 1);
            step(0, 0, 0, 0);                  // hold EOL
            step(0, 0, 0, 1);                  // drain
            repeat (3) begin
                repeat (2) step(1, 19'h25d3d, 19'h25d3d, 1);
                step(1, 19'h05d3d, 19'h097f5, 1);
                step(1, 19'h45d3d, 19'h497f5, 1);
            end
            step(0, 0, 0, 1);
            // Reproduce the five edges in spec section 5.1.
            step(1, 19'h10001, 19'h10001, 1);
            step(1, 19'h00002, 19'h00002, 0);
            step(1, 19'h00002, 19'h00002, 1);
            step(1, 19'h00003, 19'h00003, 1);
            step(0, 0, 0, 1);
            step(1, 19'h40004, 19'h40004, 0); // empty slot accepts one beat
            step(0, 0, 0, 0);
            reset_dut();
            solid_frame(4, {2'b11, 12'h000, 4'h8}, 16'h2084, 16'h0821);
            step(0, 0, 0, 1);
            $display("PASS stalled SOF, split, mid-frame config, EOL, bubbles and reset");
        end
    endtask

    // The Python runner sets both parameters and supplies the vector directory.
    reg [18:0] stim [0:(PIXELS > 0 ? PIXELS-1 : 0)];
    reg [18:0] gold [0:(PIXELS > 0 ? PIXELS-1 : 0)];
    reg [17:0] settings [0:(FRAMES > 0 ? FRAMES-1 : 0)];
    task automatic replay;
        integer i, frame;
        integer accepted0, delivered0, stalls0, gaps0, random_gaps;
        reg [63:0] seed_arg;
        reg [31:0] seed, prng;
        bit seeded;
        string base;
        begin
            if (!$value$plusargs("vectors=%s", base)) $fatal(1, "Missing +vectors");
            $readmemh({base, "/input.memh"}, stim);
            $readmemh({base, "/expected.memh"}, gold);
            $readmemh({base, "/config.memh"}, settings);
            seeded = $test$plusargs("seed=");
            seed = 32'hb1c0ffee;
            if (seeded) begin
                if (!$value$plusargs("seed=%d", seed_arg) || (^seed_arg === 1'bx) ||
                    seed_arg == 0 || seed_arg > 64'hffff_ffff)
                    $fatal(1, "Use +seed=1..4294967295 (decimal)");
                seed = seed_arg[31:0];
            end
            prng = seed;
            accepted0 = received; delivered0 = sent; stalls0 = stalls; gaps0 = gaps;
            stall_run = 0; max_stall = 0; sof_stalls = 0; eol_stalls = 0;
            frame = 0;
            for (i = 0; i < PIXELS; i = i + 1) begin
                if (stim[i][16]) begin
                    if (frame >= FRAMES) $fatal(1, "Unexpected SOF at %0d", i);
                    cfg = settings[frame];
                    frame = frame + 1;
                end
                // LCG modulo 2^32. Advance once per pixel so changing the
                // duration of a wait never changes the next input word.
                prng = prng * 32'd1664525 + 32'd1013904223;
                if (prng[31:29] == 0)
                    repeat (seeded ? 1 + prng[22:21] : 1) step(0, 0, 0, prng[28]);
                if (pending && prng[27:26] == 0)
                    repeat (seeded ? 1 + prng[25:23] : 1 + prng[25:24])
                        step(1, stim[i], gold[i], 0);
                // An empty slot can accept even when the sink is paused.
                step(1, stim[i], gold[i], pending || !seeded || prng[20]);
            end
            random_gaps = gaps - gaps0;
            step(0, 0, 0, 1);
            if (frame != FRAMES) $fatal(1, "Read %0d of %0d frames", frame, FRAMES);
            if (received - accepted0 != PIXELS || sent - delivered0 != PIXELS || pending)
                $fatal(1, "Golden replay count mismatch seed=%0d", seed);
            if (random_gaps == 0 || max_stall < 2 || sof_stalls == 0 || eol_stalls == 0)
                $fatal(1, "Missing random timing coverage seed=%0d", seed);
            $display("PASS random timing: seed=%0d accepted=%0d delivered=%0d gaps=%0d stalls=%0d max_stall=%0d sof_stalls=%0d eol_stalls=%0d",
                     seed, received - accepted0, sent - delivered0, random_gaps, stalls - stalls0,
                     max_stall, sof_stalls, eol_stalls);
            $display("PASS Golden replay: %0d frames, %0d 19-bit transfers", frame, PIXELS);
        end
    endtask

    initial begin
        if ($test$plusargs("waves")) begin
            $dumpfile("wb_limits.vcd");
            $dumpvars(0, dut);
        end
        reset_dut();
        limits();
        flow_control();
        if ($test$plusargs("waves")) $dumpoff;
        if (PIXELS > 0) replay();
        if ($test$plusargs("max_frame")) begin
            solid_frame(1020, {2'b11, 12'hfff, 4'h7}, 16'hffff, 16'hffff);
            step(0, 0, 0, 1);
        end
        if (pending || sent + dropped != received || dropped != 1)
            $fatal(1, "Transfer count mismatch or untested reset");
        $display("PASS spu_wb_gain: accepted=%0d delivered=%0d reset_flush=%0d stalls=%0d gaps=%0d",
                 received, sent, dropped, stalls, gaps);
        $finish;
    end
endmodule

`default_nettype wire
