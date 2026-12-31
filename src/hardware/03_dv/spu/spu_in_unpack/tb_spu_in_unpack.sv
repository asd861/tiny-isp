// SPDX-License-Identifier: Apache-2.0
// Direct pins follow the source clock schedule. OTU words advance on handshake.
`timescale 1ns/1ps
`default_nettype none

module tb_spu_in_unpack #(
    parameter integer SAMPLES = 94, PIXELS = 16,
    parameter integer WIDTH = 4, HEIGHT = 4,
    parameter bit OTU = 0, GRAY = 0, LSB = 0, HPOL = 0, VPOL = 0, SPLIT = 1,
    parameter [7:0] CODE = 1,
    parameter bit SWEEP_SPLIT = 0
);
    reg clk = 0, rst_n = 0;
    always #20.833 clk = !clk;

    // 6-bit pin samples use {data, href, vsync}. OTU and Golden words use
    // {EOL, LEFT_RAW, SOF, RGB565}. Keep unselected inputs unknown.
    reg [(OTU ? 19 : 6)-1:0] source [0:SAMPLES-1];
    reg [18:0] expected [0:PIXELS-1];
    reg [18:0] otu_word;
    reg [3:0] nibble;
    reg href, vsync, otu_valid, ready;
    wire otu_ready, valid;
    wire [18:0] output_word;
    localparam [7:0] W_CODE = WIDTH / 4, H_CODE = HEIGHT / 4;
    localparam integer GROUPS = GRAY ? 2 : 4;
    reg [7:0] split_code;
    reg [255:0] observed_splits;

    spu_in_unpack dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_ov_mode(OTU), .cfg_fmt_gray8(GRAY), .cfg_nibble_lsb_first(LSB),
        .cfg_href_pol(HPOL), .cfg_vsync_pol(VPOL),
        .cfg_frame_w_div4(W_CODE), .cfg_frame_h_div4(H_CODE),
        .cfg_split_demo_en(SPLIT), .cfg_split_x(split_code),
        .direct_pix_in(nibble), .href(href), .vsync(vsync),
        .otu_axis_tdata(otu_word[15:0]), .otu_axis_tuser(otu_word[17:16]),
        .otu_axis_tlast(otu_word[18]), .otu_axis_tvalid(otu_valid),
        .otu_axis_tready(otu_ready),
        .m_axis_tdata(output_word[15:0]), .m_axis_tuser(output_word[17:16]),
        .m_axis_tlast(output_word[18]), .m_axis_tvalid(valid), .m_axis_tready(ready)
    );

    string prefix;
    integer sample_no, stored, delivered, groups;
    longint unsigned tick, stalls, bubbles, stall_run, max_stall;
    longint unsigned sof_stalls, eol_stalls, forced_ready, seed;
    reg [31:0] rng, gap_rng;
    bit offer, take_input, take_output, table_ready, random_ready, hold_otu;
    bit seeded;

    // Separate the gap generator from the sink's LFSR. Keep the legacy
    // unseeded OTU schedule reproducible for the standard Golden regression.
    function automatic [31:0] next_gap(input [31:0] x);
        begin
            x = x ^ (x << 13);
            x = x ^ (x >> 17);
            next_gap = x ^ (x << 5);
        end
    endfunction

    initial begin
        if (!$value$plusargs("prefix=%s", prefix)) $fatal(1, "Missing vector prefix");
        $readmemh({prefix, "_in.memh"}, source);
        $readmemh({prefix, "_out.memh"}, expected);
        if ($test$plusargs("waves")) begin
            $dumpfile("unpack_limits.vcd");
            $dumpvars(0, dut);
            $dumpvars(0, tick, stored, delivered);
        end

        table_ready = $test$plusargs("otu_table");
        random_ready = $test$plusargs("random_ready");
        seeded = $test$plusargs("seed=");
        seed = 32'h10a5_b123;
        if (seeded) begin
            if (!$value$plusargs("seed=%d", seed) || seed == 0 || seed > 64'hffff_ffff)
                $fatal(1, "Expected +seed=1..4294967295");
        end
        rng = seed[31:0];
        gap_rng = seed[31:0] * 32'h9e37_79b9;
        tick = 0;
        sample_no = 0; stored = 0; delivered = 0; groups = 0;
        stalls = 0; bubbles = 0; hold_otu = 0;
        stall_run = 0; max_stall = 0;
        sof_stalls = 0; eol_stalls = 0; forced_ready = 0;
        ready = 0;
        split_code = CODE;
        observed_splits = '0;
        repeat (2) @(negedge clk);
        rst_n = 1;
        // The loop includes an independent timeout and a final drain clock.
        while (sample_no < SAMPLES || delivered < PIXELS) begin
            // The SOF byte is the frame number. Alter it after the first
            // acceptance to make accidental mid-frame re-sampling visible.
            if (SWEEP_SPLIT)
                split_code = (stored % (WIDTH*HEIGHT) == 0) ?
                    stored/(WIDTH*HEIGHT) : (255 - stored/(WIDTH*HEIGHT));
            if (tick > 8*SAMPLES + 100)
                $fatal(1, "Timeout at sample %0d, delivered %0d/%0d", sample_no, delivered, PIXELS);
            rng = {rng[30:0], rng[31] ^ rng[21] ^ rng[1] ^ rng[0]};
            if (random_ready) gap_rng = next_gap(gap_rng);
            ready = (!table_ready || tick >= 2) && (!random_ready || |rng[3:2]);
            // Only two SOFs in a typical video. Make the first one wait at
            // least one cycle in seeded stress runs, then resume random ready.
            if (random_ready && seeded && stored == 1 && delivered == 0 && !stall_run)
                ready = 0;
            offer = sample_no < SAMPLES && (!random_ready ||
                    (OTU && !seeded ? |rng[7:6] : |gap_rng[7:6]));
            if (OTU) begin
                // A previously presented word must stay valid until accepted.
                offer = offer || hold_otu;
                otu_valid = offer;
                otu_word = offer ? source[sample_no] : 19'bx;
            end else begin
                // Never split a VSYNC pulse. Synthetic idle samples obey both
                // polarities and are independent of the downstream ready signal.
                if (sample_no < SAMPLES && source[sample_no][0] != VPOL) offer = 1;
                {nibble, href, vsync} = offer ? source[sample_no] :
                    {random_ready ? gap_rng[3:0] : 4'd0, HPOL, VPOL};
                // At the next pixel deadline, an occupied slot must drain.
                // Late-ready fault injection belongs to tb_unpack_protocol.
                if (random_ready && !ready && stored != delivered &&
                    (href ^ HPOL) && groups == GROUPS-1) begin
                    ready = 1;
                    forced_ready = forced_ready + 1;
                end
            end
            if (!offer && sample_no < SAMPLES) bubbles = bubbles + 1;

            @(posedge clk);
            if (dut.stream_fault !== 0 || dut.fault_now !== 0)
                $fatal(1, "Unexpected input fault at tick %0d sample %0d", tick, sample_no);
            if (otu_ready !== (OTU && (stored == delivered || ready)))
                $fatal(1, "Wrong OTU ready at tick %0d", tick);
            if (valid !== (stored != delivered))
                $fatal(1, "Output occupancy mismatch at tick %0d", tick);
            if (valid && (delivered >= PIXELS || output_word !== expected[delivered] ||
                          (^output_word) === 1'bx))
                $fatal(1, "Word %0d at tick %0d got %h expected %h",
                       delivered, tick, output_word, expected[delivered]);
            // Check the OLD payload first, including every cycle of a stall.
            take_output = valid && ready;
            if (take_output) begin
                if (SWEEP_SPLIT) begin
                    assert (output_word[17] === (delivered % WIDTH < 2*(delivered/(WIDTH*HEIGHT))) &&
                            output_word[15:0] === delivered[15:0])
                        else $fatal(1, "Incorrect OTU split/payload at %0d", delivered);
                    if (delivered % (WIDTH*HEIGHT) == WIDTH*HEIGHT-1)
                        observed_splits[delivered/(WIDTH*HEIGHT)] = 1'b1;
                end
                delivered = delivered + 1;
            end
            if (valid && !ready) begin
                stalls = stalls + 1;
                stall_run = stall_run + 1;
                if (stall_run > max_stall) max_stall = stall_run;
                if (output_word[16]) sof_stalls = sof_stalls + 1;
                if (output_word[18]) eol_stalls = eol_stalls + 1;
            end else stall_run = 0;

            if (OTU) begin
                take_input = offer && otu_ready;
                hold_otu = offer && !otu_ready;
                if (take_input) sample_no = sample_no + 1;
            end else begin
                if (href ^ HPOL) groups = groups + 1;
                take_input = (groups == GROUPS);
                if (take_input) groups = 0;
                if (offer) sample_no = sample_no + 1;
            end
            if (dut.push !== take_input || dut.out_fire !== take_output)
                $fatal(1, "Incorrect push/out_fire at tick %0d", tick);
            if (take_input) stored = stored + 1;

            @(negedge clk);
            if (stored > PIXELS || stored - delivered > 1 ||
                valid !== (stored != delivered) || dut.phase !== groups[1:0])
                $fatal(1, "Wrong count, latency or phase after tick %0d", tick);
            if (take_input && output_word !== expected[stored-1])
                $fatal(1, "New word %0d got %h expected %h", stored-1, output_word, expected[stored-1]);
            if (take_input && (dut.col_cnt !== stored % WIDTH ||
                               dut.row_cnt !== (stored / WIDTH) % HEIGHT))
                $fatal(1, "Coordinate mismatch after word %0d", stored-1);
            tick = tick + 1;
        end
        repeat (2) begin
            ready = 1;
            if (OTU) otu_valid = 0;
            else {href, vsync} = {HPOL, VPOL};
            @(negedge clk);
            if (valid !== 0 || dut.stream_fault !== 0 || dut.frame_open !== 0 ||
                dut.partial !== 0 || dut.phase !== 0 || stored != PIXELS || delivered != PIXELS)
                $fatal(1, "Incomplete frame or extra output");
        end
        if (random_ready) begin
            if (!stalls || !bubbles) $fatal(1, "Missing random stall coverage");
            if (seeded && !sof_stalls) $fatal(1, "Missing SOF stall");
            if (PIXELS >= 1024 && (max_stall < 2 || !eol_stalls))
                $fatal(1, "Missing multi-cycle or EOL stalls");
            $display("PASS random timing: seed=%0d accepted=%0d delivered=%0d gaps=%0d stalls=%0d max_stall=%0d sof_stalls=%0d eol_stalls=%0d forced_ready=%0d",
                     seed, stored, delivered, bubbles, stalls, max_stall, sof_stalls, eol_stalls, forced_ready);
        end
        if (SWEEP_SPLIT) begin
            assert (&observed_splits && delivered == 524288)
                else $fatal(1, "Missing OTU split bins");
            $display("PASS OTU sweep: split_codes=256 colors=65536 transfers=%0d", delivered);
        end
        $display("PASS Golden replay: %0dx%0d words=%0d samples=%0d ticks=%0d stalls=%0d bubbles=%0d",
                 WIDTH, HEIGHT, delivered, sample_no, tick, stalls, bubbles);
        $finish;
    end
endmodule

`default_nettype wire
