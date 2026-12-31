// Frame handling, saturation, interrupted work and timing. Check the full
// accumulators as well as the ports on maximum-size and overlong frames.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_stats_limits;
    reg clk = 0, rst_n = 1;
    always #20.833 clk = !clk;

    // The drive word matches the 22-bit snoop trace format.
    localparam [21:0] IDLE = 22'h100000, DONE = 22'h300000;
    localparam [47:0] BLACK = 48'h00_00_ff_00_00_00, WHITE = 48'hff_ff_00_ff_ff_ff;
    reg [21:0] drive = 0;
    reg [16:0] cfg = {1'b1, 8'd96, 8'd160};
    reg write_same_edge = 0;
    wire stats_done;
    wire [7:0] ae_mean, clip_hi, clip_lo, awb_r_mean, awb_g_mean, awb_b_mean;
    wire signed [3:0] ae_delta;
    wire [51:0] result = {ae_mean, clip_hi, clip_lo,
                          awb_r_mean, awb_g_mean, awb_b_mean, ae_delta};

    spu_3a_stats dut (
        .clk(clk), .rst_n(rst_n),
        .snoop_tdata(drive[15:0]), .snoop_tuser(drive[17:16]), .snoop_tlast(drive[18]),
        .snoop_tvalid(drive[19]), .snoop_tready(drive[20]), .opu_frame_done(drive[21]),
        .cfg_auto_ae_en(cfg[16]), .cfg_ae_target_lo(cfg[15:8]), .cfg_ae_target_hi(cfg[7:0]),
        .stats_done(stats_done), .ae_mean(ae_mean), .clip_hi(clip_hi), .clip_lo(clip_lo),
        .awb_r_mean(awb_r_mean), .awb_g_mean(awb_g_mean), .awb_b_mean(awb_b_mean),
        .ae_delta(ae_delta)
    );

    // Model a registered CRU write on the same edge as a snoop transfer.
    always @(posedge clk)
        if (write_same_edge) cfg <= {1'b1, 8'd0, 8'd0};

    reg [51:0] committed = 0, answer = 0;
    reg due = 0;
    integer received = 0, resets = 0;

    // C56 is the only edge at which a synchronous CRU may latch the new result.
    always @(posedge clk) if (rst_n && resets != 0) begin
        if ({stats_done, result} !== {due, committed})
            $fatal(1, "At edge %t expected done=%b %013h, got %b %013h",
                   $time, due, committed, stats_done, result);
        if (stats_done) received = received + 1;
    end

    task automatic step(input [21:0] word, input bit publish = 0);
        begin
            @(negedge clk);
            drive = word;
            @(posedge clk);
            #1;
            due = publish;
            if (publish) committed = answer;
            if ({stats_done, result} !== {due, committed})
                $fatal(1, "After edge %t frame=%0d expected done=%b %013h, got %b %013h",
                       $time, received, due, committed, stats_done, result);
        end
    endtask

    task automatic reset_dut;
        begin
            @(negedge clk);
            drive = 0;
            rst_n = 0;
            committed = 0;
            due = 0;
            resets = resets + 1;
            #1;
            if ({stats_done, result} !== 53'd0)
                $fatal(1, "Asynchronous reset did not clear all outputs at %t", $time);
            @(posedge clk);
            #1 rst_n = 1;
        end
    endtask

    // Every pixel is accepted. Check the previous result throughout long runs.
    task automatic solid(input integer width, height, input [15:0] color);
        integer x, y;
        begin
            for (y=0; y<height; y=y+1)
                for (x=0; x<width; x=x+1) begin
                    @(negedge clk);
                    drive = {3'b011, x==width-1, 1'b0, x==0 && y==0, color};
                end
            @(posedge clk);
            #1;
        end
    endtask

    // C0 samples the frame-complete event. The output must remain stable
    // through C54, update atomically on C55, then drop only done on C56.
    task automatic finish_frame(input [51:0] expected, input bit collide = 0);
        integer k;
        begin
            answer = expected;
            step(collide ? {6'b111001,16'hffff} : DONE);
            for (k=1; k<=56; k=k+1) begin
                if (collide && (k==1 || k==27 || k==54 || k==56))
                    step({6'b011001,16'hffff});
                else if (collide && (k==4 || k==28 || k==55))
                    step(DONE, k==55);
                else
                    step(IDLE, k==55);
            end
        end
    endtask

    task automatic check_solid(input [15:0] color, input [47:0] stats,
                               input integer delta);
        begin
            solid(4, 4, color);
            finish_frame({stats, delta[3:0]});
        end
    endtask

    task automatic check_sampling;
        integer i;
        reg [15:0] color;
        reg [18:0] payload;
        begin
            // Orphan data in WAIT_SOF, followed by Appendix A.1 with stalls.
            step({6'b011000,16'hffff});
            for (i=0; i<16; i=i+1) begin
                case (i)
                    0:  color = 16'h0000;
                    2:  color = 16'hffff;
                    8:  color = 16'hf800;
                    10: color = 16'h07e0;
                    default: color = 16'h001f;
                endcase
                payload = {i%4==3, 1'b0, i==0, color};
                if (i==0 || i==2 || i%4==3)
                    repeat (3) step({3'b001, payload});
                step({3'b011, payload});
                // Inactive cycles may carry arbitrary SOF, EOL and pixel data.
                step(22'h17ffff);
            end
            repeat (66) step(IDLE);   // EOL alone never starts the divider.
            finish_frame(52'h6f_40_40_7f_7f_3f_0);

            // Abandon a partial row. Only (2,2) of the replacement frame
            // is eligible. Even a raw SOF must capture the new AE targets.
            step({6'b011001,16'hffff});
            cfg = {1'b1, 8'd0, 8'd255};
            repeat (2) step({6'b001011,16'hffff});
            cfg = {1'b1, 8'd96, 8'd160};
            write_same_edge = 1;
            step({6'b011011,16'hffff});
            write_same_edge = 0;
            for (i=1; i<16; i=i+1) begin
                if (i==8) cfg = {1'b0, 8'd0, 8'd0};
                step({3'b011, i%4==3, i!=10, 1'b0, i==10 ? 16'hf800 : 16'hffff});
            end
            finish_frame(52'h3f_00_00_ff_00_00_1);

            // The next frame uses the disabled setting; writes in STEP wait.
            solid(4, 4, 16'hffff);
            answer = {WHITE, 4'h0};
            step(DONE);
            repeat (25) step(IDLE);
            cfg = {1'b1, 8'd96, 8'd160};
            repeat (29) step(IDLE);
            step(IDLE, 1);
            step(IDLE);

            // Deliberate protocol violations must not restart an active division.
            solid(4, 4, 16'h0000);
            finish_frame({BLACK, 4'h1}, 1);
            repeat (64) step(IDLE);
            // A standalone OPU event in WAIT_SOF means no WB samples.
            finish_frame(52'h1);
            cfg[16] = 0;
            finish_frame(52'h0);
            cfg[16] = 1;
            $display("PASS stats timing: SOF/EOL stalls, raw SOF, config snapshot, restart, busy, no WB");
        end
    endtask

    task automatic check_limits;
        integer i;
        begin
            // Inputs just outside, on and just inside the AE window.
            check_solid(16'h5b0c, 48'h5f_00_00_5a_61_63, 1); // 95
            check_solid(16'h62ec, 48'h60_00_00_63_5d_63, 1);
            check_solid(16'h5b2c, 48'h61_00_00_5a_65_63, 1);
            check_solid(16'h9d13, 48'h9f_00_00_9c_a2_9c, 1);
            check_solid(16'h7db3, 48'ha0_00_00_7b_b6_9c, 1);
            check_solid(16'ha4f4, 48'ha1_00_00_a5_9e_a5, 0); // 161
            // RGB565 cannot produce Y=15. Use the two nearest levels.
            check_solid(16'h1062, 48'h0e_00_ff_10_0c_10, 1);
            check_solid(16'h1082, 48'h10_00_00_10_10_10, 2);
            check_solid(16'hef7d, 48'hef_00_00_ef_ef_ef, 1);
            check_solid(16'hdf9f, 48'hf0_ff_00_de_f3_ff, 0);
            cfg = {1'b1, 8'd255, 8'd255};
            check_solid(16'hffff, WHITE, 0);
            check_solid(16'h0000, BLACK, 1);
            cfg = {1'b1, 8'd255, 8'd0}; // Invalid targets must hold a nonzero bias.
            check_solid(16'h0000, BLACK, 1);
            check_solid(16'hffff, WHITE, 1);
            cfg = {1'b1, 8'd0, 8'd0};
            check_solid(16'h0000, BLACK, 1);
            check_solid(16'hffff, WHITE, 0);
            cfg = {1'b1, 8'd96, 8'd160};
            for (i=1; i<=9; i=i+1) check_solid(16'h0000, BLACK, i>7 ? 7 : i);
            for (i=6; i>=-10; i=i-1) check_solid(16'hffff, WHITE, i< -8 ? -8 : i);
            for (i=0; i<16; i=i+1)
                step({3'b011, i%4==3, 1'b1, i==0, 16'h0000});
            finish_frame(52'h8); // Full LEFT_RAW holds -8.
            cfg[16] = 0;
            for (i=0; i<16; i=i+1)
                step({3'b011, i%4==3, 1'b1, i==0, 16'hffff});
            finish_frame(52'h0); // Disabled AE has priority over N=0.
            cfg[16] = 1;
            $display("PASS stats boundaries: clip, AE targets, invalid range, +7/-8 saturation, empty frames");
        end
    endtask

    task automatic interrupt_frame(input integer edge_number);
        integer k;
        begin
            if (edge_number < 0) begin
                step({6'b011001,16'h0000});
                step({6'b011000,16'h0000});
            end else begin
                solid(4, 4, 16'hffff);
                answer = {WHITE, 4'h0}; // previous result was one dark frame
                step(DONE);
                for (k=1; k<=edge_number; k=k+1) step(IDLE, k==55);
            end
            reset_dut();
            repeat (66) step(IDLE);
            check_solid(16'h0000, BLACK, 1);
        end
    endtask

    task automatic large_frames;
        begin
            solid(1020, 4, 16'h0000);
            finish_frame({BLACK, 4'h1});
            solid(4, 1020, 16'hffff);
            finish_frame({WHITE, 4'h0});
            solid(1020, 1020, 16'hffff);
            check_max_sums(1);
            finish_frame({WHITE, 4'hf});
            solid(1020, 1020, 16'h0000);
            check_max_sums(0);
            finish_frame({BLACK, 4'h0});
            $display("PASS 1020x1020 stats: black and white, 1040400 transfers each, 1020x4 and 4x1020");
        end
    endtask

    task automatic check_max_sums(input bit white);
        reg [27:0] total;
        begin
            total = white ? 28'd66325500 : 28'd0;
            if (dut.n !== 18'd260100 ||
                dut.n_hi !== (white ? 18'd260100 : 18'd0) ||
                dut.n_lo !== (white ? 18'd0 : 18'd260100) ||
                {dut.sum_y, dut.sum_r, dut.sum_g, dut.sum_b} !== {4{total}})
                $fatal(1, "Wrong accumulator values before C0 on max frame (white=%b)", white);
        end
    endtask

    task automatic overflow_frame;
        begin
            // Single illegally long row: 260100 white samples then a black one.
            // Including even one extra sample drops each mean from 255 to 254.
            solid(520200, 1, 16'hffff);
            // The last EOL ended row zero. Skip one odd row, then present
            // candidate 260101 at x=0, y=2. It must not change the result.
            step({6'b011100,16'h0000});
            step({6'b011100,16'h0000});
            check_max_sums(1);
            finish_frame({WHITE, 4'hf});
            $display("PASS stats overflow: held maximum statistics on candidate 260101");
        end
    endtask

    initial begin
        if ($test$plusargs("waves")) begin
            $dumpfile("stats_limits.vcd");
            $dumpvars(0, tb_stats_limits);
        end
        reset_dut();
        check_sampling();
        check_limits();
        check_solid(16'h0000, BLACK, 1);
        interrupt_frame(-1);
        interrupt_frame(25);
        interrupt_frame(53);
        interrupt_frame(54);
        interrupt_frame(55);
        interrupt_frame(56);
        $display("PASS stats reset: collection, STEP, last STEP, PUBLISH, before and after C56");
        if ($test$plusargs("waves")) $dumpoff;
        reset_dut();
        if ($test$plusargs("max_frame")) large_frames();
        if ($test$plusargs("overflow")) overflow_frame();
        repeat (64) step(IDLE);
        $display("PASS stats limits: received=%0d resets=%0d CRU_edge=56", received, resets);
        $finish;
    end
endmodule

`default_nettype wire
