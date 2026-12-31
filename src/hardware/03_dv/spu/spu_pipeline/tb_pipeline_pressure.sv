// SPDX-License-Identifier: Apache-2.0
// Sweep an isolated pause through every nibble of two consecutive lines.
// A direct source never waits. An OTU source holds the current word when blocked.
`timescale 1ns/1ps
`default_nettype none

module tb_pipeline_pressure;
    reg clk=0, rst_n=0;
    always #20.833 clk = !clk;
    reg otu, gray, href, vsync, src_valid, ready, frame_done;
    reg [7:0] width4;
    reg [3:0] pins;
    reg [18:0] src;
    wire src_ready, valid, done;
    wire [18:0] dst;
    wire [7:0] y, hi, lo, r, g, b;
    wire signed [3:0] delta;
    wire [51:0] result = {y, hi, lo, r, g, b, delta};

    spu_pipeline dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_ov_mode(otu), .cfg_fmt_gray8(gray), .cfg_href_pol(1'b0),
        .cfg_vsync_pol(1'b0), .cfg_nibble_lsb_first(1'b0),
        .cfg_frame_w_div4(width4), .cfg_frame_h_div4(8'd1),
        .cfg_split_demo_en(1'b1), .cfg_split_x(8'd1),
        .cfg_en_blc(1'b1), .cfg_en_dpc(1'b1),
        .cfg_blc_offset(5'd1), .cfg_dpc_thresh(5'd6),
        .cfg_en_wb(1'b1), .cfg_gain_r(4'd4), .cfg_gain_g(4'd4), .cfg_gain_b(4'd8),
        .cfg_auto_ae_en(1'b1), .cfg_ae_target_lo(8'd96), .cfg_ae_target_hi(8'd160),
        .direct_pix_in(pins), .href(href), .vsync(vsync),
        .otu_axis_tdata(src[15:0]), .otu_axis_tlast(src[18]),
        .otu_axis_tuser(src[17:16]), .otu_axis_tvalid(src_valid),
        .otu_axis_tready(src_ready),
        .m_axis_tdata(dst[15:0]), .m_axis_tlast(dst[18]), .m_axis_tuser(dst[17:16]),
        .m_axis_tvalid(valid), .m_axis_tready(ready),
        .opu_frame_done(frame_done), .stats_done(done),
        .ae_mean(y), .clip_hi(hi), .clip_lo(lo),
        .awb_r_mean(r), .awb_g_mean(g), .awb_b_mean(b), .ae_delta(delta)
    );

    wire [18:0] unpack = {dut.unpack_tlast, dut.unpack_tuser, dut.unpack_tdata};
    wire [18:0] blc = {dut.blc_tlast, dut.blc_tuser, dut.blc_tdata};
    wire [165:0] totals = {dut.stats.n, dut.stats.sum_y, dut.stats.sum_r,
                           dut.stats.sum_g, dut.stats.sum_b, dut.stats.n_hi, dut.stats.n_lo};

    // These two small deterministic ramps have a closed-form answer.
    // In the 8x4 image replace x=4 in rows 0 and 2 by white and black.
    // In 4x4 the white pixel is in the raw prefix of row 1 instead.
    function automatic [7:0] level(input integer i);
        level = (i == 4 || i == 31) ? 255 : (i == 20) ? 0 : 8*i;
    endfunction

    // Independent of readiness, window implementation and register timing.
    // The marked spikes are restored to the linear ramp by their two neighbors.
    function automatic [18:0] expected(input integer i, width, stage);
        reg [7:0] v;
        integer red, green, blue;
        reg raw;
        begin
            raw = (i % width < 2);
            v = level(i);
            red = v / 8;
            green = v / 4;
            blue = red;
            if (stage > 0 && !raw) begin
                red = i-1;
                green = i == 31 ? 61 : 2*(i-1);
                blue = stage == 1 ? red : (red > 15 ? 31 : 2*red);
            end
            expected = {i%width==width-1, raw, i==0, red[4:0], green[5:0], blue[4:0]};
        end
    endfunction

    // For an unstalled sink, a normal center needs its right neighbor.
    // EOL emits on the next edge with no neighbor. t=0 is the first nibble.
    function automatic integer due(input integer i, width, period);
        due = (i%width==width-1) ? (i+1)*period + 3 : (i+2)*period + 2;
    endfunction

    integer checked=0, good=0, faults=0, recoveries=0, otu_cases=0;
    integer sof_holds=0, eol_holds=0, split_holds=0, sample_holds=0;
    integer otu_wait=0, fault_holds=0, exact_release=0;
    integer phase_mask, min_safe, max_safe, sof_safe, eol_safe;
    integer mode, pause_at, length, period, before_pause, safe, trials;
    localparam integer LONG_HOLD=1024;

    // Each run starts from a domain reset. Keep incomplete frames out of
    // the divider. Every good frame checks the C0 totals and C56 result.
    task automatic run_frame(input integer w, start_at, hold_for, fault_at);
        integer t, size, sent, un, bc, delivered, picked, blocked, d, idx;
        reg hold_src, hold_u, hold_b, hold_w, faulted;
        reg [18:0] word_in, pending;
        reg [7:0] mono;
        reg [51:0] answer;
        reg [165:0] sums;
        begin
            size = 4*w;
            sums = w==8 ?
                {18'd6,28'd628,28'd542,28'd534,28'd912,18'd0,18'd1} :
                {18'd2,28'd102,28'd82,28'd81,28'd164,18'd0,18'd1};
            answer = w==8 ? 52'h68_00_2a_5a_59_98_0 : 52'h33_00_80_29_28_52_1;
            sent=0; un=0; bc=0; delivered=0; picked=0; blocked=0;
            hold_src=0; hold_u=0; hold_b=0; hold_w=0; faulted=0;
            @(negedge clk);
            rst_n=0; frame_done=0; src=0; src_valid=0; ready=1;
            width4=w/4; href=0; pins=0; vsync=0;
            @(posedge clk);
            #1;
            if ({dut.unpack.stream_fault,dut.unpack_tvalid,dut.blc.p1_valid,
                 dut.blc_tvalid,valid,totals,done,result} !== '0)
                $fatal(1,"Failed reset after pressure");
            @(negedge clk);
            rst_n=1;
            vsync=!otu;

            // Fixed drive interval also supplies guard clocks after the tail.
            for (t=0; t<size*period + (otu ? hold_for : 0) + 10; t=t+1) begin
                @(negedge clk);
                vsync=0;
                // A negative start requests periodic pauses throughout the
                // input burst, with one ready edge every hold_for+1 clocks.
                if (start_at<0)
                    ready=t>=size*period || t%(hold_for+1)==hold_for;
                else
                    ready=t<start_at || t>=start_at+hold_for;
                href=!otu && t<size*period;
                src_valid=otu && sent<size;
                src=src_valid ? expected(sent,w,0) : 0;
                // Force a stale incoming raw bit: only unpack may set the tag.
                if (src_valid) src[17] = !src[17];
                pins=0;
                if (href) begin
                    idx=t/period;
                    word_in=expected(idx,w,0);
                    mono=level(idx);
                    pins=(gray ? {8'd0,mono} : word_in[15:0]) >> (4*(period-1-t%period));
                end

                @(posedge clk);
                if ((^{src_ready,valid,dut.blc_tvalid,dut.blc_tready,
                      dut.unpack_tvalid,dut.unpack_tready}) === 1'bx ||
                    {done,result,dut.unpack.stream_fault} !== {53'd0,faulted})
                    $fatal(1,"Bad control mode=%0d start=%0d hold=%0d t=%0d",
                           mode,start_at,hold_for,t);
                if ((hold_src && (!src_valid || src !== pending)) ||
                    (hold_u && !dut.unpack_tvalid) || (hold_b && !dut.blc_tvalid) ||
                    (hold_w && !valid))
                    $fatal(1,"Lost held beat at t=%0d",t);
                if (valid && (delivered >= bc || dst !== expected(delivered,w,2)))
                    $fatal(1,"WB index %0d got %05h",delivered,dst);
                if (dut.blc_tvalid && (bc >= un || blc !== expected(bc,w,1)))
                    $fatal(1,"BLC index %0d got %05h",bc,blc);
                if (dut.unpack_tvalid && (un >= sent || unpack !== expected(un,w,0)))
                    $fatal(1,"Unpack index %0d got %05h",un,unpack);
                if (!otu && (t<=start_at || hold_for==0) &&
                    valid !== (delivered<size && t==due(delivered,w,period)))
                    $fatal(1,"Unexpected direct sequence t=%0d i=%0d",t,delivered);
                if (otu && (valid !== (t>=4 && delivered<size) ||
                            src_ready !== (t<4 || ready)))
                    $fatal(1,"OTU burst or propagation error at t=%0d",t);
                hold_src=src_valid && !src_ready;
                hold_u=dut.unpack_tvalid && !dut.unpack_tready;
                hold_b=dut.blc_tvalid && !dut.blc_tready;
                hold_w=valid && !ready;
                pending=src;
                if (hold_src) blocked=blocked+1;
                if (hold_w) begin
                    if (dst[16]) sof_holds=sof_holds+1;
                    if (dst[18]) eol_holds=eol_holds+1;
                    if (delivered%w==2) split_holds=split_holds+1;
                    if (!dst[17] && delivered%2==0 && (delivered/w)%2==0)
                        sample_holds=sample_holds+1;
                end
                if (valid && ready) begin
                    if (!dst[17] && delivered%2==0 && (delivered/w)%2==0)
                        picked=picked+1;
                    delivered=delivered+1;
                    checked=checked+1;
                end
                if (dut.blc_tvalid && dut.blc_tready) bc=bc+1;
                if (dut.unpack_tvalid && dut.unpack_tready) un=un+1;
                if (t==fault_at) begin
                    if (!hold_w || !hold_u || ready || !href || t%period!=period-1 ||
                        sent-delivered!=4 || dut.unpack.push !== 1'b0)
                        $fatal(1,"Fault not at full buffer, t=%0d",t);
                    faulted=1;
                end
                if (faulted) begin
                    if (dut.unpack.push !== 1'b0 || src_ready)
                        $fatal(1,"Input accepted while faulted");
                    fault_holds=fault_holds+1;
                end else if ((src_valid && src_ready) || (href && t%period==period-1)) begin
                    if (!otu && start_at>=0 && sent-delivered==3 && ready && valid &&
                        t==start_at+hold_for)
                        exact_release=exact_release+1;
                    sent=sent+1;
                end
                #1;
                if (dut.unpack.stream_fault !== faulted || dut.stats.n !== picked[17:0] ||
                    dut.unpack_tvalid !== (sent-un==1) || valid !== (bc-delivered==1) ||
                    un-bc !== (0+dut.blc.p1_valid+dut.blc_tvalid) ||
                    sent-un<0 || sent-un>1 || bc-delivered<0 || bc-delivered>1)
                    $fatal(1,"Accounting mode=%0d start=%0d hold=%0d t=%0d sent=%0d un=%0d blc=%0d dst=%0d",
                           mode,start_at,hold_for,t,sent,un,bc,delivered);
            end
            if (faulted) begin
                // The final non-EOL center can still be waiting for a right
                // neighbor. Neither a new VSYNC nor a new pixel may restart it.
                if (delivered!=sent-(sent%w==0 ? 0 : 1))
                    $fatal(1,"Damaged valid prefix, got %0d of %0d",delivered,sent);
                for (d=0; d<=period+2; d=d+1) begin
                    @(negedge clk);
                    vsync=d==0; href=d>0 && d<=period;
                    @(posedge clk);
                    if ({dut.unpack.stream_fault,dut.unpack.push,dut.unpack_tvalid,
                         dut.blc_tvalid,valid,done,result} !== {1'b1,57'd0})
                        $fatal(1,"Fault lockout did not persist until reset");
                end
                faults=faults+1;
            end else begin
                if (sent!=size || un!=size || bc!=size || delivered!=size ||
                    blocked!=(otu ? hold_for : 0))
                    $fatal(1,"Unexpected totals sent=%0d dst=%0d blocked=%0d",sent,delivered,blocked);
                for (d=0; d<=57; d=d+1) begin
                    @(negedge clk);
                    frame_done=d==0;
                    @(posedge clk);
                    if (d==0 && totals !== sums) $fatal(1,"C0 sums %h want %h",totals,sums);
                    if ({valid,dut.blc_tvalid,dut.unpack_tvalid,dut.unpack.stream_fault} !== 4'd0 ||
                        done !== (d==56) || result !== (d<56 ? 52'd0 : answer))
                        $fatal(1,"End of frame at C%0d got %h expected %h",d,result,answer);
                end
                good=good+1;
                otu_wait=otu_wait+blocked;
            end
        end
    endtask

    // Outstanding pixels occupy unpack, BLC center, BLC output and WB output.
    // With d delivered before the pause, word d+5 (1-based) overflows unless
    // ready rises by t=(d+5)*period-1. Check both sides of that predicted edge.
    initial begin
        for (mode=0; mode<2; mode=mode+1) begin
            otu=0; gray=mode==1; period=gray ? 2 : 4;
            phase_mask=0; min_safe=999; max_safe=0; trials=0;
            sof_safe=-1; eol_safe=-1;
            for (pause_at=0; pause_at<16*period; pause_at=pause_at+1) begin
                before_pause=0;
                while (due(before_pause,8,period)<pause_at) before_pause=before_pause+1;
                safe=(before_pause+5)*period-1-pause_at;
                for (length=0; length<=safe+1; length=length+1) begin
                    // Keep the optional wave small: only Gray8 SOF paused
                    // through the last legal edge, then one edge too late.
                    if ($test$plusargs("waves") && gray &&
                        pause_at==due(0,8,period) && length==safe) begin
                        $dumpfile("pressure.vcd");
                        $dumpvars(0,tb_pipeline_pressure);
                    end
                    run_frame(8,pause_at,length,length>safe ? pause_at+safe : -1);
                    trials=trials+1;
                end
                run_frame(4,0,0,-1);
                if ($test$plusargs("waves") && gray && pause_at==due(0,8,period))
                    $dumpoff;
                recoveries=recoveries+1;
                phase_mask=phase_mask | (1<<(pause_at%period));
                if (safe<min_safe) min_safe=safe;
                if (safe>max_safe) max_safe=safe;
                if (pause_at==due(0,8,period)) sof_safe=safe;
                if (pause_at==due(7,8,period)) eol_safe=safe;
            end
            if (phase_mask!=(1<<period)-1 || sof_safe<0 || eol_safe<0)
                $fatal(1,"Missing direct bin");
            $display("PASS direct pressure: gray=%0d starts=%0d phases=%0d trials=%0d min_safe=%0d max_safe=%0d sof_safe=%0d eol_safe=%0d",
                     gray,16*period,period,trials,min_safe,max_safe,sof_safe,eol_safe);
            // Period-matched service drains one pixel per input. One clock
            // slower eventually overflows, even though no individual pause
            // exceeds min_safe. At RGB t=43 there were ten prior inputs and
            // six deliveries. At Gray t=13 there were six and two.
            run_frame(8,-1,period-1,-1);
            run_frame(8,-1,period,gray ? 13 : 43);
            run_frame(4,0,0,-1);
            recoveries=recoveries+1;
            $display("PASS periodic pressure: gray=%0d matched_period=%0d overloaded_period=%0d first_fault_t=%0d",
                     gray,period,period+1,gray ? 13 : 43);
        end
        otu=1; gray=0; period=1;
        // Frame start, split, spike/3A sample, EOL and first word of next row.
        for (pause_at=4; pause_at<=12; pause_at=pause_at+1) begin
            if (pause_at==4 || pause_at==6 || pause_at==8 || pause_at>=11) begin
                run_frame(8,pause_at,LONG_HOLD,-1);
                otu_cases=otu_cases+1;
            end
        end
        if (faults!=98 || recoveries!=faults || exact_release!=96 ||
            otu_cases!=5 || otu_wait!=5*LONG_HOLD ||
            !sof_holds || !eol_holds || !sample_holds || !split_holds || !fault_holds)
            $fatal(1,"Incomplete functional coverage faults=%0d recovery=%0d exact=%0d",
                   faults,recoveries,exact_release);
        $display("PASS pressure coverage: exact_release=%0d sof=%0d eol=%0d split=%0d sampled=%0d locked=%0d",
                 exact_release,sof_holds,eol_holds,split_holds,sample_holds,fault_holds);
        $display("PASS pipeline pressure: good=%0d faults=%0d recoveries=%0d otu_cases=%0d otu_wait=%0d checked=%0d",
                 good,faults,recoveries,otu_cases,otu_wait,checked);
        $finish;
    end
endmodule

`default_nettype wire
