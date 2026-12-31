// Closed-loop WB + 3A. The WB bias comes only from the statistics RTL.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_wb_stats #(
    parameter integer PIXELS = 460800,
    parameter integer FRAMES = 24
);
    localparam integer FRAME_SIZE = PIXELS / FRAMES;
    localparam integer VIDEO = -1;
    reg clk = 0, rst_n = 0;
    always #20.833 clk = ~clk;

    reg [18:0] words_in [0:PIXELS-1];
    reg [18:0] expected_wb [0:PIXELS-1];
    reg [51:0] expected_stats [0:FRAMES-1];
    reg [18:0] src = 0;
    reg s_valid = 0, m_ready = 0, opu_frame_done = 0;
    wire [18:0] dst;
    wire s_ready, m_valid, stats_done;
    wire signed [3:0] ae_delta;
    wire [7:0] mean_y, clip_hi, clip_lo, mean_r, mean_g, mean_b;
    wire [51:0] result = {mean_y, clip_hi, clip_lo, mean_r, mean_g, mean_b, ae_delta};

    spu_wb_gain wb (
        .clk(clk), .rst_n(rst_n), .cfg_en_wb(1'b1), .cfg_auto_ae_en(1'b1),
        .cfg_gain_r(4'd4), .cfg_gain_g(4'd4), .cfg_gain_b(4'd4), .ae_delta(ae_delta),
        .s_axis_tvalid(s_valid), .s_axis_tready(s_ready), .s_axis_tdata(src[15:0]),
        .s_axis_tuser(src[17:16]), .s_axis_tlast(src[18]),
        .m_axis_tvalid(m_valid), .m_axis_tready(m_ready), .m_axis_tdata(dst[15:0]),
        .m_axis_tuser(dst[17:16]), .m_axis_tlast(dst[18])
    );

    spu_3a_stats stats (
        .clk(clk), .rst_n(rst_n), .cfg_auto_ae_en(1'b1),
        .cfg_ae_target_lo(8'd96), .cfg_ae_target_hi(8'd160),
        .snoop_tvalid(m_valid), .snoop_tready(m_ready), .snoop_tdata(dst[15:0]),
        .snoop_tuser(dst[17:16]), .snoop_tlast(dst[18]),
        .opu_frame_done(opu_frame_done), .stats_done(stats_done),
        .ae_mean(mean_y), .clip_hi(clip_hi), .clip_lo(clip_lo),
        .awb_r_mean(mean_r), .awb_g_mean(mean_g), .awb_b_mean(mean_b),
        .ae_delta(ae_delta)
    );

    integer sent = 0, received = 0, published = 0, next_sofs = 0;
    integer stalls = 0, gaps = 0, cycles = 0;
    integer frame, limit, age;
    reg [31:0] seed, rng;
    reg source_blocked = 0;
    reg [51:0] last_result = 0;
    string directory;

    // C0 starts division. C55 updates the outputs after the edge.
    // At C56 the CRU samples the result and WB can accept the next SOF.
    task automatic tick(input bit offer, input bit ready, input integer phase);
        begin
            @(negedge clk);
            opu_frame_done = phase == 0;
            s_valid = offer;
            src = offer ? words_in[sent] : 19'b0;
            m_ready = ready;
            @(posedge clk);
            cycles = cycles + 1;
            if (cycles > 5 * PIXELS + 100 * FRAMES)
                $fatal(1, "WB+3A timeout at pixel %0d", received);
            if (stats_done !== (phase == 56) || result !== last_result)
                $fatal(1, "WB+3A premature/late result at cycle %0d C%0d", cycles, phase);
            if (phase == 56) begin
                published = published + 1;
                if (offer) begin
                    if (!s_ready || src[16] !== 1'b1)
                        $fatal(1, "WB did not take frame %0d SOF at C56", frame);
                    next_sofs = next_sofs + 1;
                end
            end

            // The one-deep WB stage must preserve the whole 19-bit word while stalled.
            if (m_valid !== (sent != received) || s_ready !== (!m_valid || m_ready))
                $fatal(1, "WB+3A handshake error at pixel %0d", received);
            if (m_valid) begin
                if ((^dst === 1'bx) || dst !== expected_wb[received])
                    $fatal(1, "WB pixel %0d got %05h expected %05h, bias %0d",
                           received, dst, expected_wb[received], ae_delta);
                if (m_ready) received = received + 1;
                else stalls = stalls + 1;
            end
            if (source_blocked && !s_valid)
                $fatal(1, "Invalid source gap while WB blocked");
            source_blocked = s_valid && !s_ready;
            if (s_valid && s_ready) sent = sent + 1;
            if (!s_valid && phase == VIDEO) gaps = gaps + 1;

            #1;
            if (phase == 55) begin
                if ((^result === 1'bx) || result !== expected_stats[frame])
                    $fatal(1, "3A frame %0d got %013h expected %013h",
                           frame, result, expected_stats[frame]);
                if (frame == 0 || frame == 11 || frame == 12 || frame == 13 || frame == 18)
                    $display("WB+3A frame=%0d bias=%0d mean=%0d next_bias=%0d",
                             frame, $signed(last_result[3:0]), mean_y, ae_delta);
                last_result = expected_stats[frame];
            end
            if (stats_done !== (phase == 55) || result !== last_result)
                $fatal(1, "WB+3A wrong update after cycle %0d C%0d", cycles, phase);
        end
    endtask

    initial begin
        if (!$value$plusargs("vectors=%s", directory))
            $fatal(1, "Missing +vectors=<directory>");
        if (!$value$plusargs("seed=%d", seed)) seed = 42;
        if (seed == 0 || PIXELS != FRAME_SIZE * FRAMES || FRAME_SIZE < 2)
            $fatal(1, "Invalid WB+3A test parameters");
        rng = seed;
        $readmemh({directory, "/feedback_in.memh"}, words_in);
        $readmemh({directory, "/feedback_wb.memh"}, expected_wb);
        $readmemh({directory, "/feedback_stats.memh"}, expected_stats);
        repeat (3) @(posedge clk);
        #1 rst_n = 1;

        for (frame = 0; frame < FRAMES; frame = frame + 1) begin
            limit = (frame + 1) * FRAME_SIZE;
            // Start at the first possible edge and stall that SOF at the tap.
            tick(1, 0, frame == 0 ? VIDEO : 56);
            tick(1, 0, VIDEO);
            while (received < limit) begin
                rng = rng ^ (rng << 13);
                rng = rng ^ (rng >> 17);
                rng = rng ^ (rng << 5);
                tick(sent < limit && (source_blocked || rng[1:0] != 0),
                     rng[3:2] != 0, VIDEO);
            end
            if (sent != limit)
                $fatal(1, "WB frame boundary mismatch");
            // Model the OPU drain time before its one-cycle completion pulse.
            repeat (1 + (rng[7:4] % 7)) tick(0, 1, VIDEO);
            for (age = 0; age <= 55; age = age + 1)
                tick(0, 1, age);
        end
        tick(0, 1, 56);
        tick(0, 1, VIDEO);
        if (received != PIXELS || published != FRAMES || next_sofs != FRAMES-1 ||
            stalls < FRAMES || gaps == 0)
            $fatal(1, "Incomplete WB+3A test");
        $display("PASS WB+3A feedback: frames=%0d pixels=%0d C56_sof=%0d seed=%0d stalls=%0d gaps=%0d",
                 published, received, next_sofs, seed, stalls, gaps);
        $finish;
    end
endmodule

`default_nettype wire
