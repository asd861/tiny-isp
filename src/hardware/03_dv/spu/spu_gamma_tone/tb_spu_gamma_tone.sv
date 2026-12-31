// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// SystemVerilog simulation top for Vivado xsim. No external data files.
module tb_spu_gamma_tone;
    reg clk = 1, rst_n = 0;
    reg cfg_en_gamma, s_axis_tvalid, s_axis_tlast, m_axis_tready;
    reg [1:0] cfg_gamma_sel, s_axis_tuser;
    reg [15:0] s_axis_tdata;
    wire s_axis_tready, m_axis_tvalid, m_axis_tlast;
    wire [1:0] m_axis_tuser;
    wire [15:0] m_axis_tdata;
    spu_gamma_tone dut (.*);
    always #20.833 clk = !clk;  // Approximately 24 MHz

    // Python build_lut6(sel), packed as sum(y << (6*v) for v,y in enumerate(lut)).
    // These constants are test data only. No DUT arithmetic is repeated here.
    localparam [383:0] GOLD0 = 384'hFFEF7CEFAE78DF6D74CF2C70BEEB6CAEAA689E69648E28607DE75C6DA6585D65544D24503CE34C2CA2481C61440C2040;
    localparam [383:0] GOLD1 = 384'hFFEFBDF7CF3BEFAEB9E78E37DF6DB5D74D33CF2CB1C70C2FBEEBADB2BAA9A279A59238A181F79D71B6996164D138C240;
    localparam [383:0] GOLD2 = 384'hFFFFFFFFFFFFFFFFBEF7DF3CEFBEBAE79E38DF7DB6D75D34CF3CB2C71C30BEEB6CAEAA689E69648E2860718510308100;
    localparam [383:0] GOLD3 = 384'hFFFFBEF7DF3CEFBEBAE79E38DB5CF2C2FB6CAA99E692386079D6DA6175544913CE30B2481C71861451040C3082041000;

    function automatic [15:0] golden(input [15:0] p, input [1:0] mode);
        reg [383:0] lut;
        reg [5:0] r, g, b;
        begin
            case (mode)
                0: lut = GOLD0;
                1: lut = GOLD1;
                2: lut = GOLD2;
                3: lut = GOLD3;
            endcase
            // Normalize 5-bit codes to 6 bits by nearest-integer scaling.
            r = lut[6*((p[15:11]*63+15)/31) +: 6];
            g = lut[6*p[10:5] +: 6];
            b = lut[6*((p[4:0]*63+15)/31) +: 6];
            golden = {r[5:1], g, b[5:1]};
        end
    endfunction

    integer cycles = 0, accepted = 0, delivered = 0, dropped = 0;
    integer trace_fd;
    reg exhaustive;
    integer stalls = 0, sof_waits = 0, eol_stalls = 0;
    reg [63:0] seen_g [0:3];
    reg [31:0] seen_r [0:3], seen_b [0:3];
    reg [2:0] frame_cfg;
    reg [18:0] pending;
    reg full = 0;

    // Sample all non-clock module ports (46 bits) and named internal signals
    // (46 bits). Exclude parameters, function temporaries and X transitions.
    wire [91:0] probe = {
        rst_n, cfg_en_gamma, cfg_gamma_sel,
        s_axis_tdata, s_axis_tvalid, s_axis_tready, s_axis_tuser, s_axis_tlast,
        m_axis_tdata, m_axis_tvalid, m_axis_tready, m_axis_tuser, m_axis_tlast,
        dut.frame_cfg, dut.full, dut.sof, dut.left_raw, dut.take_in, dut.cfg,
        dut.mode, dut.r, dut.g, dut.b, dut.pixel
    };
    reg [91:0] prev_probe, rose = 0, fell = 0;
    reg prev_known = 0;

    // Drive at falling edges. Check the previous result at the rising edge
    // before DUT nonblocking assignments take effect, even when stalled.
    task automatic tick(input reset_n, input valid, input [18:0] payload,
                        input [2:0] cfg, input sink);
        reg ready_expected, valid_expected;
        reg [1:0] sel;
        begin
            @(negedge clk);
            rst_n = reset_n;
            s_axis_tvalid = valid;
            {s_axis_tlast, s_axis_tuser, s_axis_tdata} = payload;
            {cfg_en_gamma, cfg_gamma_sel} = cfg;
            m_axis_tready = sink;
            @(posedge clk);
            cycles = cycles + 1;
            if (prev_known && (^probe !== 1'bx)) begin
                rose = rose | (~prev_probe & probe);
                fell = fell | (prev_probe & ~probe);
            end
            prev_known = (^probe !== 1'bx);
            prev_probe = probe;
            // Record only pins. Replay the same edges through GammaTone.step
            // outside XSim, independently of the scoreboard below.
            $fdisplay(trace_fd, "%02h %05h %01h %05h",
                      {rst_n,cfg_en_gamma,cfg_gamma_sel,s_axis_tvalid,m_axis_tready},
                      {s_axis_tlast,s_axis_tuser,s_axis_tdata},
                      {s_axis_tready,m_axis_tvalid},
                      {m_axis_tlast,m_axis_tuser,m_axis_tdata});
            ready_expected = reset_n && (!full || sink);
            valid_expected = reset_n && full;
            if ({s_axis_tready,m_axis_tvalid} !== {ready_expected,valid_expected})
                $fatal(1, "FAIL cycle %0d ready/valid expected %b%b got %b%b",
                    cycles, ready_expected, valid_expected, s_axis_tready, m_axis_tvalid);
            if (valid_expected && {m_axis_tlast,m_axis_tuser,m_axis_tdata} !== pending)
                $fatal(1, "FAIL cycle %0d last/user/data expected %05h got %05h",
                    cycles, pending, {m_axis_tlast,m_axis_tuser,m_axis_tdata});

            if (!reset_n) begin
                if (full) dropped = dropped + 1;
                full = 0;
                frame_cfg = 0;
            end else if (!ready_expected) begin
                stalls = stalls + 1;
                if (valid && payload[16]) sof_waits = sof_waits + 1;
                if (pending[18]) eol_stalls = eol_stalls + 1;
            end else begin
                if (full) delivered = delivered + 1;
                full = valid;
                if (valid) begin
                    accepted = accepted + 1;
                    if (payload[16]) frame_cfg = cfg;
                    sel = frame_cfg[1:0];
                    pending = payload;
                    if (frame_cfg[2] && !payload[17]) begin
                        pending[15:0] = golden(payload[15:0], sel);
                        seen_r[sel][payload[15:11]] = 1;
                        seen_g[sel][payload[10:5]] = 1;
                        seen_b[sel][payload[4:0]] = 1;
                    end
                end
            end
        end
    endtask

    // Explicit 32-bit PRNG so all simulators produce the same pin trace.
    function automatic [31:0] xorshift32(input [31:0] state);
        reg [31:0] a, b;
        begin
            a = state ^ (state << 13);
            b = a ^ (a >> 17);
            xorshift32 = b ^ (b << 5);
        end
    endfunction

    // 4100 edges per seed. Start empty, try 4096 random cycles, accept any
    // waiting input, drain the output, then check that nothing is duplicated.
    task automatic random_stream(input [31:0] seed);
        reg [31:0] control, data;
        reg [5:0] pos;   // 16 x 4 frame, advanced only on an input handshake
        reg split, valid, sink, waiting;
        reg [18:0] payload;
        reg [2:0] cfg;
        integer n, pause_left, streak, longest, bubbles, simultaneous;
        integer start_in, start_out, start_drop;
        begin
            start_in = accepted;
            start_out = delivered;
            start_drop = dropped;
            data = seed;
            pos = 0;
            split = 0;
            waiting = 0;
            pause_left = 0;
            streak = 0;
            longest = 0;
            bubbles = 0;
            simultaneous = 0;
            tick(0,0,0,0,0);
            for (n=0; n<4096; n=n+1) begin
                // Consume exactly two words per edge, independent of handshakes.
                control = xorshift32(data);
                data = xorshift32(control);
                if (control[31:24] == 8'h00) begin
                    // Reset cancels both buffered output and any waiting source.
                    tick(0,0,0,0,control[20]);
                    pos = 0;
                    waiting = 0;
                    pause_left = 0;
                    streak = 0;
                end else begin
                    // Occasional bursts of 8..23 low-ready cycles plus short stalls.
                    if (pause_left == 0 && control[19:14] == 0)
                        pause_left = 8 + control[13:10];
                    sink = (pause_left == 0) && (|control[21:20]);
                    if (pause_left > 0) pause_left = pause_left - 1;

                    // Hold *all* source fields until accepted, including SOF config.
                    if (!waiting) begin
                        valid = |control[23:22];
                        cfg = data[18:16];  // also perturb the pins mid-frame
                        if (pos == 0) split = data[19];
                        payload = {&pos[3:0], split && !pos[3], pos == 0, data[15:0]};
                    end
                    tick(1,valid,payload,cfg,sink);
                    waiting = valid && !s_axis_tready;
                    if (!valid) bubbles = bubbles + 1;
                    if (valid && s_axis_tready) begin
                        pos = pos + 6'd1;
                        if (m_axis_tvalid && sink) simultaneous = simultaneous + 1;
                    end
                    if (m_axis_tvalid && !sink) begin
                        streak = streak + 1;
                        if (streak > longest) longest = streak;
                    end else streak = 0;
                end
            end
            tick(1,waiting,payload,cfg,1);
            tick(1,0,0,0,1);
            tick(1,0,0,0,1);
            if (full || accepted != delivered + dropped || dropped == start_drop ||
                !bubbles || !simultaneous || longest < 8)
                $fatal(1, "FAIL random seed=%08h check drain/reset/bubbles/replace/stall", seed);
            $display("PASS random seed=%08h in=%0d out=%0d canceled=%0d bubbles=%0d simultaneous=%0d longest_stall=%0d",
                     seed, accepted-start_in, delivered-start_out, dropped-start_drop,
                     bubbles, simultaneous, longest);
        end
    endtask

    integer f, i, delay_count;
    reg [15:0] pixel;
    reg [2:0] pins;
    reg [18:0] item;
    initial begin
        #50000000;
        $fatal(1, "FAIL timeout after %0d cycles", cycles);
    end

    initial begin
        exhaustive = $test$plusargs("full");
        trace_fd = $fopen("gamma_cycles.txt", "w");
        if (!trace_fd) $fatal(1, "Cannot open gamma_cycles.txt");
        for (i=0; i<4; i=i+1) begin
            seen_r[i] = 0;
            seen_g[i] = 0;
            seen_b[i] = 0;
        end

        // tick(reset_n, valid, {EOL, LEFT_RAW, SOF, RGB565}, {en,sel}, m_ready)
        tick(0,0,0,0,0);
        // Accept into an empty slot with downstream paused, then cancel it.
        tick(1,1,19'h12104,3'b110,0);
        tick(1,0,0,0,0);
        tick(0,1,19'h1CB26,3'b111,1);
        tick(1,1,19'h0CB26,3'b110,1);  // Before SOF, must bypass
        tick(1,0,0,0,1);

        // Spec 5.5. A is bypassed but latches Night for C and D.
        tick(1,1,19'h32104,3'b110,1);
        tick(1,1,19'h22104,0,0);
        tick(1,1,19'h22104,0,1);
        tick(1,1,19'h02104,0,1);
        tick(1,1,19'h42104,0,1);
        tick(1,0,0,0,0);
        tick(1,0,0,0,1);
        tick(1,0,0,0,1);

        // 16 frames of 64 x 4. Bits of f select enable, split and curve.
        // First four run at full rate. Later frames insert bubbles and stalls.
        for (f=0; f<16; f=f+1) begin
            for (i=0; i<256; i=i+1) begin
                pixel = {i[4:0], i[5:0], i[4:0] ^ 5'h0B};
                case (i)
                    64: pixel = 16'hFFFF;
                    65: pixel = 16'h0000;
                    66: pixel = 16'hCB26;
                endcase
                item = {i[5:0]==63, f[2] && !i[5], i==0, pixel};
                // Invert the config after SOF. Mid-frame changes must be ignored.
                pins = {!f[3], f[1:0]} ^ ((i == 0) ? 3'b000 : 3'b111);
                if (f>=4 && i%17==5) tick(1,0,19'h7FFFF,3'b111,1);
                delay_count = (f>=4 && (i%19==0 || i%64==0)) ? 2 : 0;
                do begin
                    tick(1,1,item,pins,delay_count==0);
                    delay_count = delay_count - 1;
                end while (!s_axis_tready);
            end
        end
        if (exhaustive) begin
            // Eight 512x256 frames. Both halves of each row carry the same
            // 256 pixels. The left half bypasses. Each half spans all RGB565.
            for (f=0; f<8; f=f+1) begin
                for (i=0; i<131072; i=i+1) begin
                    pixel = {i[16:9], i[7:0]};
                    item = {&i[8:0], !i[8], i==0, pixel};
                    tick(1,1,item,f[2:0],1);
                end
            end
        end
        tick(1,0,0,0,1);  // Drain
        tick(1,0,0,0,1);  // No duplicate
        for (i=0; i<4; i=i+1)
            if ({seen_r[i],seen_g[i],seen_b[i]} !== {128{1'b1}})
                $fatal(1, "FAIL incomplete channel coverage for mode %0d", i);
        if (accepted != 4102 + (exhaustive ? 1048576 : 0) ||
            delivered != accepted - 1 || dropped!=1 || !sof_waits || !eol_stalls)
            $fatal(1, "FAIL count in=%0d out=%0d canceled=%0d", accepted, delivered, dropped);

        random_stream(32'h1A2B3C4D);
        random_stream(32'hDEADBEEF);
        random_stream(32'hC0FFEE01);
        $fclose(trace_fd);
        if ((&rose) !== 1'b1 || (&fell) !== 1'b1)
            $fatal(1, "FAIL sampled toggle missing rise=%h fall=%h", ~rose, ~fell);
        $display("PASS sampled toggle rise=%h fall=%h", rose, fell);
        $display("PASS spu_gamma_tone cycles=%0d accepted=%0d delivered=%0d reset_canceled=%0d",
                 cycles, accepted, delivered, dropped);
        $display("PASS 4 modes R/G/B=32/64/32 each, stalls=%0d SOF_wait=%0d EOL_stall=%0d",
                 stalls, sof_waits, eol_stalls);
        $finish;
    end
endmodule
`default_nettype wire
