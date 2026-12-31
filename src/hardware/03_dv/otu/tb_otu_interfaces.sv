// SPDX-License-Identifier: Apache-2.0
// The two real OTU blocks share a stream. The bench drives downstream READY.
`timescale 1ns/1ps
`default_nettype none

module tb_otu_interfaces;
    localparam integer NORMAL = 0, DROP = 1;
    reg clk=0, rst_n=0, href=0, vsync=0, ready=0;
    reg [3:0] pix=0;
    reg [7:0] threshold=32;
    wire [15:0] data;
    wire [1:0] user;
    wire valid, last, hit;

    otu dut (
        .clk(clk), .rst_n(rst_n),
        .pix_in(pix), .cam_href(href), .cam_vsync(vsync), .cam_pclk(1'b0),
        .cfg_cam_if(5'b0), .cfg_fmt_gray8(1'b1),
        .m_axis_tdata(data), .m_axis_tvalid(valid), .m_axis_tready(ready),
        .m_axis_tuser(user), .m_axis_tlast(last), .cfg_frame_w_div4(8'd1),
        .cfg_motion_thresh(threshold), .cfg_frame_h_div4(8'd1), .motion_hit(hit)
    );

    // A slot describes a predicted pixel, independent of DUT valid and ready.
    // A complete 4x4 frame is uniform. Its reference signature is precomputed.
    reg want_hit=0, slot=0, final_slot=0, have_reference=0;
    reg [18:0] word_expected=0;
    reg [15:0] rgb_expected=0;
    reg [11:0] frame_q=0, reference_q=0;
    integer cycles=0, accepted=0, completions=0;
    integer pulses=0, stalls=0, starts=0, ends=0;
    wire [47:0] signatures = {dut.guard.prev_tl, dut.guard.prev_tr,
                              dut.guard.prev_bl, dut.guard.prev_br};

    task automatic check_bus;
        begin
            if (valid !== slot)
                $fatal(1,"cycle=%0d unexpected valid=%b slot=%b",cycles,valid,slot);
            if (slot && {last,user,data} !== word_expected)
                $fatal(1,"cycle=%0d bad RX word or unstable held beat",cycles);
        end
    endtask

    // offer=-1 means no new pixel is expected to enter the output register.
    // Compare held data and markers before AND after each rising edge.
    task automatic step(input bit sink, sync, active, input [3:0] nib,
                        input integer offer);
        reg completing;
        begin
            #3; ready=sink; vsync=sync; href=active; pix=nib;
            #2;
            if (rst_n) check_bus();
            completing=0;
            if (slot && ready) begin
                accepted=accepted+1;
                if (user[0]) starts=starts+1;
                if (last) ends=ends+1;
                completing=final_slot;
                slot=0;
                if (completing) begin
                    completions=completions+1;
                    reference_q=frame_q;
                    have_reference=1;
                end
            end else if (slot) stalls=stalls+1;
            if (offer>=0) begin
                if (slot) $fatal(1,"test schedule overwrote held beat");
                slot=1;
                final_slot=(offer==15);
                word_expected={(offer%4==3),1'b0,(offer==0),rgb_expected};
            end
            clk=1; #1;
            check_bus();
            if (hit !== (completing && want_hit))
                $fatal(1,"cycle=%0d unexpected motion hit=%b",cycles,hit);
            if (dut.guard.prev_valid !== have_reference ||
                (have_reference && signatures !== {4{reference_q}}))
                $fatal(1,"cycle=%0d incomplete or stale reference %h",cycles,signatures);
            if (hit) pulses=pulses+1;
            cycles=cycles+1;
            #4 clk=0;
        end
    endtask

    task automatic frame(input bit add_stalls, input integer scenario,
                         input [7:0] gray, input [7:0] early, late,
                         input bit expect_hit);
        integer i, before_frame;
        reg request;
        begin
            before_frame=accepted;
            threshold=early;
            want_hit=expect_hit;
            case (gray)
                8'h00: begin rgb_expected=16'h0000; frame_q=0; end
                8'h08: begin rgb_expected=16'h0841; frame_q=128; end
                8'hff: begin rgb_expected=16'hffff; frame_q=4080; end
                default: $fatal(1,"unsupported stimulus");
            endcase
            repeat (2) step(0,1,0,0,-1);
            for (i=0; i<16; i=i+1) begin
                // Stall at EOL. Pixel 4 cannot replace pixel 3 and is lost.
                request=!(scenario==DROP && i==4);
                step(request,0,1,gray[7:4],-1);
                step(request,0,1,gray[3:0],(scenario==DROP && i>=4) ? -1 : i);
                if (add_stalls && i==0) repeat (2) step(0,0,0,0,-1);
            end
            if (add_stalls && scenario!=DROP) begin
                // A blocked final pixel must not trigger early or sample the
                // old threshold. Exercise both directions across equality.
                repeat (3) step(0,0,0,0,-1);
            end
            threshold=late;
            step(1,0,0,0,-1);
            // READY going low after acceptance must not prolong a hit pulse.
            repeat (96) step(0,0,0,0,-1);
            // Count transfers at the sink. Only the first row survives DROP.
            if (accepted-before_frame != (scenario==DROP ? 4 : 16))
                $fatal(1,"scenario=%0d transfers=%0d",scenario,accepted-before_frame);
        end
    endtask

    initial begin
        step(0,0,0,0,-1);
        rst_n=1;
        repeat (2) step(0,0,0,0,-1);
        frame(0, NORMAL, 8'h00,32,32,0); // First frame seeds the four references.
        frame(0, NORMAL, 8'h08,32,32,1); // At threshold.
        frame(1, DROP,   8'hff,32,32,0); // Only the first row transfers.
        frame(1, NORMAL, 8'h08,32,32,0); // Partial frame did not update the reference.
        frame(1, NORMAL, 8'h00,33,32,1); // Threshold sampled on final handshake.
        frame(1, NORMAL, 8'h08,32,33,0);
        frame(0, NORMAL, 8'h00,32,32,1);
        if (accepted!=100 || starts!=7 || ends!=25 || stalls!=19 || completions!=6 || pulses!=3)
            $fatal(1,"counts beats=%0d sof=%0d eol=%0d stalls=%0d frames=%0d hits=%0d",
                   accepted,starts,ends,stalls,completions,pulses);
        $display("PASS OTU interfaces cycles=%0d beats=%0d stalls=%0d frames=%0d hits=%0d",
                 cycles,accepted,stalls,completions,pulses);
        $finish;
    end
endmodule
`default_nettype wire

// OTU -> actual SPU stages 0, 1, 2 and 3A. The output sink models frame_done.
// Test two complete frames, then intentionally exceed the camera stall budget.
`default_nettype none
module tb_otu_spu;
    reg clk=0, rst_n=0, sync=0, active=0, sink=1, done=0, gray=1;
    reg [3:0] nib=0;
    wire [15:0] data, out_data;
    wire [1:0] user, out_user;
    wire valid, ready, last, hit, out_valid, out_last, stats_done;
    wire [7:0] mean;
    otu camera (
        .clk(clk), .rst_n(rst_n), .pix_in(nib), .cam_href(active),
        .cam_vsync(sync), .cam_pclk(1'b0), .cfg_cam_if(5'd0), .cfg_fmt_gray8(gray),
        .m_axis_tdata(data), .m_axis_tvalid(valid), .m_axis_tready(ready),
        .m_axis_tuser(user), .m_axis_tlast(last), .cfg_frame_w_div4(8'd1),
        .cfg_motion_thresh(8'd16), .cfg_frame_h_div4(8'd1), .motion_hit(hit)
    );
    spu_pipeline isp (
        .clk(clk), .rst_n(rst_n), .cfg_ov_mode(1'b1), .cfg_fmt_gray8(gray),
        .cfg_href_pol(1'b0), .cfg_vsync_pol(1'b0), .cfg_nibble_lsb_first(1'b0),
        .cfg_frame_w_div4(8'd1), .cfg_frame_h_div4(8'd1),
        .cfg_split_demo_en(1'b0), .cfg_split_x(8'd0),
        .cfg_en_blc(1'b0), .cfg_en_dpc(1'b0), .cfg_blc_offset(5'd0),
        .cfg_dpc_thresh(5'd0), .cfg_en_wb(1'b0), .cfg_gain_r(4'd4),
        .cfg_gain_g(4'd4), .cfg_gain_b(4'd4), .cfg_auto_ae_en(1'b0),
        .cfg_ae_target_lo(8'd96), .cfg_ae_target_hi(8'd160),
        .direct_pix_in(4'd0), .href(1'b0), .vsync(1'b0),
        .otu_axis_tdata(data), .otu_axis_tvalid(valid), .otu_axis_tready(ready),
        .otu_axis_tuser(user), .otu_axis_tlast(last), .m_axis_tdata(out_data),
        .m_axis_tvalid(out_valid), .m_axis_tready(sink), .m_axis_tuser(out_user),
        .m_axis_tlast(out_last), .opu_frame_done(done), .stats_done(stats_done),
        .ae_mean(mean)
    );

    integer words=0, hits=0, stats=0, total_words=0, total_hits=0, total_stats=0;
    reg normal=1;
    task automatic tick;
        reg end_beat;
        begin
            #4; end_beat=0;
            if (rst_n && normal) begin
                if (isp.unpack.stream_fault!==0) $fatal(1,"unexpected SPU fault");
                if (out_valid && sink) begin
                    if (words>=32 || {out_user,out_last,out_data}!==
                        {1'b0,(words%16==0),(words%4==3),{16{words>=16}}})
                        $fatal(1,"SPU mismatch at word %0d",words);
                    words=words+1; total_words=total_words+1;
                    end_beat=(words%16==0);
                end
            end
            #1 clk=1; #1;
            done=end_beat; // signal completion on the clock after the final transfer
            if (rst_n && normal) begin
                if (hit) begin hits=hits+1; total_hits=total_hits+1; end
                if (stats_done) begin
                    if (mean!=={8{stats==1}}) $fatal(1,"SPU 3A mean=%d",mean);
                    stats=stats+1; total_stats=total_stats+1;
                end
            end
            #4 clk=0;
        end
    endtask

    task automatic frame(input bit white);
        begin
            sync=1; repeat(2) tick(); sync=0; repeat(2) tick();
            nib={4{white}}; active=1; repeat(gray ? 32 : 64) tick();
            active=0;
            // Last sampled nibble to the next VSYNC rising edge = exactly 96 clocks.
            repeat(95) tick();
        end
    endtask
    task automatic reset_path(input bit gray_mode);
        begin
            rst_n=0; sink=1; gray=gray_mode; repeat(3) tick();
            rst_n=1; normal=1; words=0; hits=0; stats=0; repeat(3) tick();
        end
    endtask
    integer fmt;
    initial begin
        for (fmt=0;fmt<2;fmt=fmt+1) begin
            reset_path(fmt[0]);
            frame(0);
            if (words!=16 || hits!=0 || stats!=1) $fatal(1,"first frame or 3A late");
            frame(1);
            if (words!=32 || hits!=1 || stats!=2) $fatal(1,"second frame or 3A late");
        end
        // Negative case. Hold the SPU output long enough to truncate an input frame.
        normal=0; sink=0; frame(0);
        if (isp.unpack.stream_fault!==1'b0 || ready!==1'b0 || valid!==1'b1)
            $fatal(1,"expected a stalled OTU beat before the new SOF");
        sink=1; frame(0);
        if (isp.unpack.stream_fault!==1 || ready!==0)
            $fatal(1,"partial frame must lock the receiver until reset");
        reset_path(1);
        frame(0);
        if (words!=16 || hits!=0 || stats!=1 || ready!==1)
            $fatal(1,"reset did not restore a full reference frame");
        $display("PASS OTU SPU pixels=%0d hits=%0d stats=%0d gap=96 fault=1 recovery=1",
                 total_words,total_hits,total_stats);
        $finish;
    end
endmodule
`default_nettype wire
