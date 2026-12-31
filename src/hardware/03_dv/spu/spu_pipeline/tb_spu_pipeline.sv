// Full SPU chain. Only the external source, output sink and OPU/CRU timing are modeled.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_spu_pipeline #(
    parameter integer WIDTH=160, HEIGHT=120, FRAMES=24, SAMPLES=1,
    parameter bit OTU=0, GRAY=0, CONFIG_SWEEP=0
);
    localparam integer AREA = WIDTH*HEIGHT, PIXELS = AREA*FRAMES;
    localparam [7:0] W4 = WIDTH/4, H4 = HEIGHT/4;
    reg clk=0, rst_n=0;
    always #20.833 clk = !clk;

    reg [18:0] source [0:SAMPLES-1];
    reg [18:0] ref_unpack [0:PIXELS-1], ref_blc [0:PIXELS-1], ref_wb [0:PIXELS-1];
    reg [268:0] records [0:FRAMES-1];
    reg [268:0] record = 0;
    wire [50:0] cfg;
    wire pause_sof;
    reg [18:0] otu = 0;
    reg [5:0] pins = {4'd0, GRAY, GRAY};
    reg otu_valid=0, ready=0, opu_done=0;
    wire otu_ready, valid, stats_done;
    wire [18:0] wb;
    wire [7:0] mean_y, clip_hi, clip_lo, red, green, blue;
    wire signed [3:0] delta;
    wire [51:0] results = {mean_y, clip_hi, clip_lo, red, green, blue, delta};

    // 51 configuration bits. No reference word or testbench signal drives ae_delta.
    spu_pipeline dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_ov_mode(OTU), .cfg_fmt_gray8(GRAY), .cfg_nibble_lsb_first(GRAY),
        .cfg_href_pol(GRAY), .cfg_vsync_pol(GRAY),
        .cfg_frame_w_div4(W4), .cfg_frame_h_div4(H4),
        .cfg_split_demo_en(cfg[50]), .cfg_split_x(cfg[49:42]),
        .cfg_en_blc(cfg[41]), .cfg_en_dpc(cfg[40]),
        .cfg_blc_offset(cfg[39:35]), .cfg_dpc_thresh(cfg[34:30]),
        .cfg_en_wb(cfg[29]), .cfg_gain_r(cfg[28:25]),
        .cfg_gain_g(cfg[24:21]), .cfg_gain_b(cfg[20:17]),
        .cfg_auto_ae_en(cfg[16]), .cfg_ae_target_lo(cfg[15:8]), .cfg_ae_target_hi(cfg[7:0]),
        .direct_pix_in(pins[5:2]), .href(pins[1]), .vsync(pins[0]),
        .otu_axis_tvalid(otu_valid), .otu_axis_tready(otu_ready),
        .otu_axis_tdata(otu[15:0]), .otu_axis_tuser(otu[17:16]), .otu_axis_tlast(otu[18]),
        .m_axis_tvalid(valid), .m_axis_tready(ready),
        .m_axis_tdata(wb[15:0]), .m_axis_tuser(wb[17:16]), .m_axis_tlast(wb[18]),
        .opu_frame_done(opu_done), .stats_done(stats_done), .ae_mean(mean_y),
        .clip_hi(clip_hi), .clip_lo(clip_lo), .awb_r_mean(red), .awb_g_mean(green),
        .awb_b_mean(blue), .ae_delta(delta)
    );

    wire [18:0] unpack_word = {dut.unpack_tlast, dut.unpack_tuser, dut.unpack_tdata};
    wire [18:0] blc_word = {dut.blc_tlast, dut.blc_tuser, dut.blc_tdata};
    wire wb_first = dut.blc_tvalid && dut.blc_tready && blc_word[16];
    wire tap_first = valid && ready && wb[16];
    wire [165:0] totals = {dut.stats.n, dut.stats.sum_y, dut.stats.sum_r, dut.stats.sum_g,
                            dut.stats.sum_b, dut.stats.n_hi, dut.stats.n_lo};
    string dir;
    integer fu, fb, fw, fs, ft;
    integer cycle=0, source_pos=0, phase=0, sent=0, unpacked=0, corrected=0, delivered=0;
    integer published=0, stalls=0, upstream=0, gaps=0, held_sof=0, held_eol=0;
    integer f, goal, t, c0, last_in=-1, last_out, last_commit=-1, first_wb, min_margin=999;
    reg [31:0] seed, rng;
    reg [51:0] previous = 0;
    reg wait_u=0, wait_b=0, wait_w=0, wait_src=0;
    reg [18:0] held_src;
    reg first_input;
    reg wb_ae, pending_sof=0;
    reg check_sof;
    integer ae_pairs=0;

    generate
        if (CONFIG_SWEEP) begin : sweep
            tb_frame_config #(.FRAMES(FRAMES)) driver (
                .clk(clk), .rst_n(rst_n), .frame_id(f), .plan(record[268:218]),
                .input_sof(wb_first), .input_raw(blc_word[17]), .delta(delta),
                .output_sof(tap_first), .output_wait(valid && !ready && wb[16]),
                .live(cfg), .pause_sof(pause_sof)
            );
        end else begin : normal
            assign cfg = record[268:218];
            assign pause_sof = 1'b0;
        end
    endgenerate

    task automatic tick(input bit feeding);
        begin
            @(negedge clk);
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 17);
            rng = rng ^ (rng << 5);
            pins = {4'd0, GRAY, GRAY};
            otu_valid = 0;
            otu = 0;
            if (feeding) begin
                if (source_pos >= SAMPLES) $fatal(1, "Input underrun frame=%0d", f);
                if (OTU) begin
                    otu_valid = first_input || wait_src || (rng[1:0] != 0);
                    otu = source[source_pos];
                end else begin
                    // The direct pins advance every clock regardless of internal ready.
                    pins = source[source_pos][5:0];
                    source_pos = source_pos + 1;
                end
            end
            // OTU can wait indefinitely. In direct mode never stall two clocks
            // in succession: even Gray8 has only two input clocks per pixel.
            ready = (rng[5:4] != 0) || (!OTU && !ready);
            if (valid && !wait_w && (wb[16] || wb[18]) && OTU)
                ready = 0;
            if (CONFIG_SWEEP && valid && wb[16]) ready = !pause_sof;
            opu_done = (cycle == c0);

            @(posedge clk);
            if (cycle > SAMPLES*10 + FRAMES*200) $fatal(1, "Timeout frame=%0d", f);
            if ((^{valid,ready,otu_ready,dut.unpack_tvalid,dut.unpack_tready,
                   dut.blc_tvalid,dut.blc_tready,stats_done}) === 1'bx ||
                dut.unpack.stream_fault !== 1'b0)
                $fatal(1, "Unknown control or input fault at frame=%0d cycle=%0d", f, cycle);
            if ((wait_w && !valid) || (wait_b && !dut.blc_tvalid) ||
                (wait_u && !dut.unpack_tvalid) ||
                (wait_src && (!otu_valid || otu !== held_src)))
                $fatal(1, "Dropped pending transfer at cycle %0d", cycle);
            if (stats_done !== (c0 >= 0 && cycle == c0+56) || results !== previous)
                $fatal(1, "Unexpected 3A update before cycle=%0d C0=%0d", cycle, c0);
            // Capture WB's actual input at acceptance, then check what the
            // tap stored after the corresponding output handshake, even if delayed.
            check_sof = tap_first;
            if (wb_first) begin
                assert (!pending_sof && !tap_first && dut.wb.cfg_auto_ae_en === record[234])
                    else $fatal(1, "WB SOF/config sequencing frame=%0d", f);
                wb_ae = dut.wb.cfg_auto_ae_en;
                pending_sof = 1;
            end
            if (tap_first) begin
                assert (pending_sof && dut.stats.start === 1'b1)
                    else $fatal(1, "Unpaired 3A SOF frame=%0d", f);
                pending_sof = 0;
            end
            if (opu_done) begin
                if (delivered != goal || totals !== record[217:52])
                    $fatal(1, "Frame %0d C0 accumulators %h expected %h", f, totals, record[217:52]);
            end
            if (stats_done) begin
                if (results !== record[51:0]) $fatal(1, "C56 result mismatch frame=%0d", f);
                $fdisplay(fs, "%013h", results);
                $fdisplay(ft, "%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                          f, first_wb, last_in, last_out, c0, cycle, mean_y, delta);
                published = published + 1;
                last_commit = cycle;
            end
            // Compare held beats too. Advance each independent index on handshake only.
            wait_w = valid && !ready;
            wait_b = dut.blc_tvalid && !dut.blc_tready;
            wait_u = dut.unpack_tvalid && !dut.unpack_tready;
            if (valid) begin
                if (delivered >= corrected || delivered >= goal || wb !== ref_wb[delivered])
                    $fatal(1, "WB f=%0d i=%0d got=%h want=%h", f, delivered, wb, ref_wb[delivered]);
                if (ready) begin
                    $fdisplay(fw, "%05h", wb);
                    delivered = delivered + 1;
                    // Emulate a short OPU drain, independently of the 3A timer.
                    if (delivered == goal) begin
                        last_out = cycle;
                        c0 = cycle + 2 + (rng[11:8] % 7);
                    end
                end else begin
                    stalls = stalls + 1;
                    if (wb[16]) held_sof = held_sof + 1;
                    if (wb[18]) held_eol = held_eol + 1;
                end
            end
            if (dut.blc_tvalid) begin
                if (corrected >= unpacked || corrected >= goal || blc_word !== ref_blc[corrected])
                    $fatal(1, "BLC f=%0d i=%0d got=%h want=%h", f, corrected, blc_word, ref_blc[corrected]);
                if (dut.blc_tready) begin
                    if (blc_word[16]) begin
                        first_wb = cycle;
                        if (published != f || delta !== previous[3:0])
                            $fatal(1, "WB SOF before feedback frame=%0d", f);
                    end
                    $fdisplay(fb, "%05h", blc_word);
                    corrected = corrected + 1;
                end
            end
            if (dut.unpack_tvalid) begin
                if (unpacked >= sent || unpacked >= goal || unpack_word !== ref_unpack[unpacked])
                    $fatal(1, "Unpack f=%0d i=%0d got=%h want=%h", f, unpacked, unpack_word, ref_unpack[unpacked]);
                if (dut.unpack_tready) begin
                    $fdisplay(fu, "%05h", unpack_word);
                    unpacked = unpacked + 1;
                end
            end

            wait_src = otu_valid && !otu_ready;
            held_src = otu;
            if (wait_src) upstream = upstream + 1;
            if (feeding) begin
                if (OTU ? (otu_valid && otu_ready) : (pins[1] ^ GRAY)) begin
                    if (first_input) begin
                        if (f && cycle - last_in - 1 != 96)
                            $fatal(1, "Incorrect inter-frame idle length at frame %0d", f);
                        first_input = 0;
                    end
                    if (OTU) begin
                        source_pos = source_pos + 1;
                        sent = sent + 1;
                    end else begin
                        phase = phase + 1;
                        if (phase == (GRAY ? 2 : 4)) begin
                            phase = 0;
                            sent = sent + 1;
                        end
                    end
                    if (sent == goal) last_in = cycle;
                end else if (!wait_src) gaps = gaps + 1;
            end
            #1;
            if (check_sof) begin
                assert (dut.stats.auto_en === wb_ae)
                    else $fatal(1, "AE_FRAME_MISMATCH wb=%b stats=%b frame=%0d cycle=%0d",
                                wb_ae, dut.stats.auto_en, f, cycle);
                ae_pairs = ae_pairs + 1;
            end
            if (CONFIG_SWEEP && ae_pairs == f+1 && published == f)
                assert (dut.stats.auto_en === wb_ae)
                    else $fatal(1, "Mid-frame AE mutation f=%0d", f);
            if (c0 >= 0 && cycle == c0+55) previous = record[51:0];
            if (stats_done !== (c0 >= 0 && cycle == c0+55) || results !== previous)
                $fatal(1, "Frame %0d cycle=%0d C0=%0d got=%h want=%h",
                       f, cycle, c0, results, previous);
            cycle = cycle + 1;
        end
    endtask

    initial begin
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "Missing +dir");
        if (!$value$plusargs("seed=%d", seed)) seed = 42;
        if (seed == 0 || FRAMES < 1 || WIDTH != W4*4 || HEIGHT != H4*4)
            $fatal(1, "Invalid simulation parameters");
        rng = seed;
        $readmemh({dir, "/source.memh"}, source);
        $readmemh({dir, "/unpack.memh"}, ref_unpack);
        $readmemh({dir, "/blc.memh"}, ref_blc);
        $readmemh({dir, "/wb.memh"}, ref_wb);
        $readmemh({dir, "/frames.memh"}, records);
        fu = $fopen({dir, "/rtl_unpack.memh"}, "w");
        fb = $fopen({dir, "/rtl_blc.memh"}, "w");
        fw = $fopen({dir, "/rtl_wb.memh"}, "w");
        fs = $fopen({dir, "/rtl_stats.memh"}, "w");
        ft = $fopen({dir, "/timing.csv"}, "w");
        if (!fu || !fb || !fw || !fs || !ft) $fatal(1, "Cannot open capture files");
        $fdisplay(ft, "frame,wb_input_sof,last_source,last_wb,c0,c56,mean_y,next_delta");
        repeat (3) @(posedge clk);
        #1 rst_n = 1;
        for (f=0; f<FRAMES; f=f+1) begin
            record = records[f];
            if (^record === 1'bx) $fatal(1, "Unknown register record at frame %0d", f);
            first_input = 1;
            c0 = -1;
            goal = (f+1)*AREA;
            while (sent < goal) tick(1);
            // Direct VSYNC occupies the 96th blank clock. OTU has no VSYNC.
            // Neither path waits for stats_done to begin supplying a new frame.
            for (t=0; t<(OTU ? 96 : 95); t=t+1) tick(0);
            if (unpacked != goal || corrected != goal || delivered != goal ||
                published != f+1 || phase != 0 || c0 < 0 || last_commit != c0+56)
                $fatal(1, "Frame %0d missed deadline or transfers %0d/%0d/%0d, C0=%0d, C56=%0d",
                       f, unpacked, corrected, delivered, c0, last_commit);
            if (last_in + 97 - last_commit < min_margin)
                min_margin = last_in + 97 - last_commit;
        end
        repeat (12) tick(0);
        if (pending_sof || ae_pairs != FRAMES || source_pos != SAMPLES || published != FRAMES || sent != PIXELS ||
            delivered != sent || !stalls || (OTU && (!held_sof || !held_eol || !upstream)))
            $fatal(1, "Incomplete run or missing input/output stalls");
        $fclose(fu); $fclose(fb); $fclose(fw); $fclose(fs); $fclose(ft);
        $display("PASS WB/3A SOF assertions: pairs=%0d", ae_pairs);
        $display("PASS pipeline replay: otu=%0d gray=%0d seed=%0d frames=%0d input=%0d unpack=%0d blc=%0d wb=%0d stats=%0d",
                 OTU, GRAY, seed, FRAMES, sent, unpacked, corrected, delivered, published);
        $display("PASS pipeline timing: cycles=%0d gaps=%0d stalls=%0d held_sof=%0d held_eol=%0d upstream=%0d min_margin=%0d",
                 cycle, gaps, stalls, held_sof, held_eol, upstream, min_margin);
        $finish;
    end
endmodule

`default_nettype wire
