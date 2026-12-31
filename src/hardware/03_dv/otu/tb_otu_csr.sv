// SPDX-License-Identifier: Apache-2.0
// Real reglist <-> OTU. The APB master, power controller and ISP sink are
// testbench models. No serial CDC or physical power switch is simulated.
`timescale 1ns/1ps
`default_nettype none
module tb_otu_csr;
    reg clk=0, rst_n=0, rx_reset_n=0;
    reg [1:0] state=0;
    reg [5:0] addr=0;
    reg [7:0] wdata=0;
    reg psel=0, penable=0, wr=0;
    wire [7:0] rdata;
    wire p_en,p_pol,h_pol,v_pol,lsb,gray,ov,sleep,irq,soft_reset;
    wire [7:0] thresh, wd, hd;
    wire valid,last,hit;
    wire [15:0] data;
    wire [1:0] user;
    reg pclk=0, href=0, vsync=0;
    reg [3:0] nib=0;

    reglist csr (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable),
        .pwrite(wr), .paddr(addr), .pwdata(wdata), .prdata(rdata),
        .frame_start(1'b0), .motion_hit(hit), .stats_done(1'b0),
        .ae_mean(8'd0), .clip_hi(8'd0), .clip_lo(8'd0),
        .awb_r_mean(8'd0), .awb_g_mean(8'd0), .awb_b_mean(8'd0),
        .ae_delta(4'd0), .cur_state(state), .cur_vid(2'd0),
        .vdd_ready_sync(1'b1), .cap_ok_sync(1'b1),
        .cfg_ov_mode(ov), .cfg_force_sleep(sleep), .cfg_fmt_gray8(gray),
        .cfg_pclk_en(p_en), .cfg_pclk_pol(p_pol), .cfg_href_pol(h_pol),
        .cfg_vsync_pol(v_pol), .cfg_nibble_lsb_first(lsb),
        .cfg_motion_thresh(thresh), .cfg_frame_w_div4(wd), .cfg_frame_h_div4(hd),
        .motion_irq(irq), .soft_rst_pulse(soft_reset)
    );
    // Map the real CRU outputs to the receiver bus at the integration boundary.
    wire [4:0] cfg_cam_if = {lsb, v_pol, h_pol, p_pol, p_en};
    otu dut (
        .clk(clk), .rst_n(rx_reset_n),
        .pix_in(nib), .cam_href(href), .cam_vsync(vsync), .cam_pclk(pclk),
        .cfg_cam_if(cfg_cam_if), .cfg_fmt_gray8(gray),
        .m_axis_tdata(data), .m_axis_tvalid(valid), .m_axis_tready(1'b1),
        .m_axis_tuser(user), .m_axis_tlast(last), .cfg_frame_w_div4(wd),
        .cfg_motion_thresh(thresh), .cfg_frame_h_div4(hd), .motion_hit(hit)
    );

    integer mode, beats=0, hits=0, cycles=0, i, k;
    integer line_width=0, width_pixels=0;
    reg [15:0] payload;
    reg check_write=0;
    function automatic [15:0] word_at(input integer number);
        reg [7:0] y;
        begin
            y=number[7:0]+8'h23;
            if (number>=32) word_at=16'hffff;
            else if (mode[5]) word_at={y[7:3],y[7:2],y[7:3]};
            else word_at=16'h1023+number[15:0];
        end
    endfunction

    // Measure pin timing before the receiver's synchronizers. VSYNC is
    // observed every clk, but a data piece counts only on its selected edge.
    integer last_piece=-1, last_transition=-1, boundary_pairs=0;
    reg prev_sync=0, prev_pclk=0;
    task automatic check_camera;
        reg sync_now, selected;
        begin
            sync_now = vsync ^ v_pol;
            selected = !p_en || ((pclk ^ p_pol) && !(prev_pclk ^ p_pol));
            if (sync_now != prev_sync) begin
                if (cycles-last_transition < 2) $fatal(1,"short VSYNC level");
                last_transition=cycles;
                if (sync_now && last_piece>=0) begin
                    if (cycles-last_piece != 96)
                        $fatal(1,"mode=%0d VSYNC gap=%0d, expected 96 clocks",mode,cycles-last_piece);
                    boundary_pairs=boundary_pairs+1;
                end
            end
            if (selected && (href ^ h_pol))
                last_piece=cycles;
            prev_sync=sync_now;
            prev_pclk=pclk;
        end
    endtask

    task automatic tick;
        reg expect_hit;
        begin
            #4;
            expect_hit=0;
            if (!rx_reset_n) begin
                last_piece=-1; last_transition=cycles+1;
                prev_sync=0; prev_pclk=p_pol;
            end else begin
                check_camera();
                if (valid!==1'b0 && valid!==1'b1) $fatal(1,"unknown valid");
                if (valid) begin
                    if (line_width!=0) begin
                        // The reference uses the programmed pixel count, independent of DUT counters.
                        if ({user,last,data} !== {1'b0,(beats==0),(beats%line_width==line_width-1),16'hffff})
                            $fatal(1,"width=%0d beat=%0d user=%b TLAST=%b data=%h",
                                   line_width,beats,user,last,data);
                    end else begin
                        if (beats>=64 || {user,last,data} !==
                            {1'b0,(beats%32==0),(beats%8==7),word_at(beats)})
                            $fatal(1,"mode=%0d beat=%0d word=%h",mode,beats,data);
                        expect_hit=(beats==63);
                    end
                    beats=beats+1;
                end
            end
            // APB setup on the final handshake. In the next access phase
            // W1C collides with the registered hit; setting it must win.
            if (expect_hit) begin
                if (psel || irq!==0) $fatal(1,"early IRQ");
                addr=6'h10; wdata=8'h10; psel=1; wr=1; penable=0;
            end
            #1 clk=1; #1;
            if (hit !== expect_hit) $fatal(1,"unexpected hit mode=%0d",mode);
            if (check_write) begin
                if (irq!==1 || rdata[4]!==1) $fatal(1,"lost simultaneous hit/W1C");
                psel=0; wr=0; penable=0; check_write=0;
            end
            if (expect_hit) begin
                if (irq!==0) $fatal(1,"IRQ too early");
                hits=hits+1;
                penable=1; check_write=1;
            end
            cycles=cycles+1;
            #4 clk=0;
        end
    endtask

    task automatic apb(input [5:0] a, input bit write, input [7:0] value);
        begin
            addr=a; psel=1; wr=write; wdata=value; penable=0; tick();
            penable=1; tick();
            if (!write && rdata!==value)
                $fatal(1,"CSR addr=%h expected=%h read=%h",a,value,rdata);
            psel=0; wr=0; penable=0;
        end
    endtask

    task automatic sample(input bit sync, active, input [3:0] d);
        begin
            if (mode[0]) begin
                // A receiver using the opposite PCLK edge must not see the same sample.
                pclk=mode[1]; nib=~d; vsync=mode[3]; href=mode[2]; tick();
            end
            nib=d; vsync=sync^mode[3]; href=active^mode[2];
            if (mode[0]) begin
                tick(); // one clock of setup before the selected edge
                pclk=!mode[1]; repeat(3) tick();
            end else begin
                pclk=0; tick();
            end
        end
    endtask

    // All 64 modes target the minimum gap from the last sampled nibble
    // to the raw VSYNC edge. With PCLK, sample() idles for one clock
    // before asserting VSYNC, one clock ahead of the selected PCLK edge.
    task automatic start_frame(input bit second);
        begin
            if (second) begin
                while (cycles < last_piece + 96 - (mode[0] ? 1 : 0)) tick();
            end else begin
                repeat (2) sample(0,0,0);
            end
            if (mode[0]) sample(1,0,0); // VSYNC held for four clk cycles
            else repeat (2) sample(1,0,0);
            sample(0,0,0);
        end
    endtask

    initial begin
        tick(); rst_n=1;
        if ({sleep,ov,gray,p_en,thresh,wd,hd} !== {4'b1001,8'h10,8'h28,8'h1e})
            $fatal(1,"unexpected register defaults");
        for (mode=0; mode<64; mode=mode+1) begin
            rx_reset_n=0; state=0; tick(); beats=0;
            apb(0,1,{3'b000,1'b1,2'b00,mode[5],1'b1});
            apb(2,1,{3'b000,mode[4:0]});
            apb(3,1,8'h11); apb(4,1,2); apb(5,1,1);
            apb(6'h18,1,1);
            apb(0,1,{6'b000000,mode[5],1'b1});
            if ({sleep,ov,gray,cfg_cam_if,wd,hd,thresh} !==
                {2'b01,mode[5:0],8'd2,8'd1,8'h11})
                $fatal(1,"config packing mode=%0d",mode);
            state=2'b10; rx_reset_n=1;
            for (i=0; i<64; i=i+1) begin
                if (i%32==0) start_frame(i==32);
                payload=mode[5] ? {8'd0,(i>=32 ? 8'hff : 8'h23+i[7:0])} : word_at(i);
                for(k=0;k<(mode[5]?2:4);k=k+1)
                    sample(0,1,payload[4*(mode[4]?k:((mode[5]?1:3)-k)) +: 4]);
                if (i%32==31) begin
                    sample(0,0,0);
                    if (i==63) repeat(96) tick();
                    if (beats!==i+1 || irq!==(i==63)) $fatal(1,"frame count or IRQ");
                end
            end
            apb(6'h10,0,8'hd2); // ready, cap_ok, motion sticky, capture
            apb(6'h10,1,8'h10);
            apb(6'h10,0,8'hc2);
            if (irq!==0 || check_write) $fatal(1,"W1C not serviced");
            // PMU stub applies the request to the datapath only.
            apb(0,1,{6'b100000,mode[5],1'b1});
            if (soft_reset!==1) $fatal(1,"no soft reset");
            rx_reset_n=0; tick();
            if (valid!==0 || dut.guard.prev_valid!==0 || soft_reset!==0 ||
                {wd,hd,thresh}!==24'h020111) $fatal(1,"reset scope");
        end
        if (hits!=64 || boundary_pairs!=64) $fatal(1,"motion event or timing coverage");
        // Exercise each legal FRAME_W_DIV4 value through the actual CRU register.
        // Reset the camera domain and configure in SLEEP before each four-row frame.
        mode=32; // Gray8, high nibble first, synchronous pins
        for (line_width=4; line_width<=1020; line_width=line_width+4) begin
            rx_reset_n=0; state=0; tick(); beats=0;
            apb(0,1,8'h13); apb(2,1,0); apb(5,1,1);
            apb(4,1,line_width[9:2]);
            apb(4,0,line_width[9:2]);
            apb(0,1,8'h03);
            state=2'b10; rx_reset_n=1;
            start_frame(0);
            for (i=0; i<(line_width<<2); i=i+1) begin
                sample(0,1,4'hf);
                if (i%line_width==line_width-2) sample(0,0,0); // mid-pixel HREF gap
                sample(0,1,4'hf);
            end
            sample(0,0,0); repeat(96) tick();
            if (beats!=(line_width<<2))
                $fatal(1,"width=%0d wrong transfer count %0d",line_width,beats);
            width_pixels=width_pixels+beats;
        end
        if (width_pixels!=522240) $fatal(1,"width sweep incomplete");
        $display("PASS OTU CSR modes=64 mode_frames=128 mode_beats=4096 hits=%0d widths=255 width_beats=%0d cycles=%0d timing_pairs=%0d",
                 hits,width_pixels,cycles,boundary_pairs);
        $finish;
    end
endmodule
`default_nettype wire

// Serial host -> real CRU -> OTU -> CRU sticky event / IRQ.
// The bench models only the power controller, camera and video sink.
`default_nettype none
module tb_otu_cru;
    reg clk=0, rst_n=1, sck=0, sio=1, href=1, vsync=1, pclk=1, ready=1;
    reg [3:0] pix=0;
    reg [1:0] state=0;
    wire oe, ov, sleep, gray, irq, hit, valid, last;
    wire [3:0] cam_pix;
    wire cam_h, cam_v, cam_p;
    wire [4:0] cam_if;
    wire [7:0] wd, hd, threshold;
    wire [15:0] data;
    wire [1:0] user;
    // A deselected in_mux drives zero, which can look active at low polarity.
    wire camera_reset_n = rst_n && ov && !sleep && (state==2'b10);

    cru control (
        .clk(clk), .rst_n(rst_n), .cfg_sck(sck), .sio_in(sio), .sio_oe(oe),
        .pix_in(pix), .href(href), .vsync(vsync), .cam_pclk(pclk),
        .otu_pix(cam_pix), .otu_href(cam_h), .otu_vsync(cam_v), .otu_pclk(cam_p),
        .motion_hit(hit), .stats_done(1'b0), .ae_mean(8'd0), .ae_delta(4'd0),
        .clip_hi(8'd0), .clip_lo(8'd0), .awb_r_mean(8'd0), .awb_g_mean(8'd0),
        .awb_b_mean(8'd0), .cur_state(state), .cur_vid(2'd0),
        .vdd_ready_sync(1'b1), .cap_ok_sync(1'b1), .cfg_force_sleep(sleep),
        .cfg_ov_mode(ov), .cfg_fmt_gray8(gray), .cfg_pclk_en(cam_if[0]),
        .cfg_pclk_pol(cam_if[1]), .cfg_href_pol(cam_if[2]), .cfg_vsync_pol(cam_if[3]),
        .cfg_nibble_lsb_first(cam_if[4]), .cfg_motion_thresh(threshold),
        .cfg_frame_w_div4(wd), .cfg_frame_h_div4(hd), .motion_irq(irq)
    );
    otu camera (
        .clk(clk), .rst_n(camera_reset_n), .pix_in(cam_pix), .cam_href(cam_h),
        .cam_vsync(cam_v), .cam_pclk(cam_p), .cfg_cam_if(cam_if), .cfg_fmt_gray8(gray),
        .m_axis_tdata(data), .m_axis_tvalid(valid), .m_axis_tready(ready),
        .m_axis_tuser(user), .m_axis_tlast(last), .cfg_frame_w_div4(wd),
        .cfg_frame_h_div4(hd), .cfg_motion_thresh(threshold), .motion_hit(hit)
    );

    integer beats=0, stalls=0, i, frame;
    task automatic tick;
        reg expect_hit;
        begin
            #4; expect_hit=0;
            if (state==2'b11 && {cam_pix,cam_h,cam_v,cam_p,camera_reset_n,valid,hit,irq}!==11'd0)
                $fatal(1,"deselected camera activity");
            if (camera_reset_n && {cam_pix,cam_h,cam_v,cam_p}!=={pix,href,vsync,pclk})
                $fatal(1,"CRU camera routing");
            if (valid) begin
                if (beats>=32 || {user,last,data}!==
                    {1'b0,(beats%16==0),(beats%4==3),{16{beats>=16}}})
                    $fatal(1,"CRU beat=%0d data=%h",beats,data);
                if (ready) begin
                    beats=beats+1;
                    expect_hit=(beats==32);
                end else stalls=stalls+1;
            end
            #1 clk=1; #1;
            if (hit!==expect_hit) $fatal(1,"CRU motion event timing");
            #4 clk=0;
        end
    endtask

    // START=0, write=0, 6 address bits, 8 data bits, STOP=1, MSB first.
    task automatic wr(input [5:0] addr, input [7:0] value);
        reg [16:0] bits;
        integer b;
        begin
            bits={2'b00,addr,value,1'b1};
            for (b=16; b>=0; b=b-1) begin
                sio=bits[b]; repeat(4) tick();
                if (oe!==0) $fatal(1,"SIO contention during write");
                sck=1; repeat(4) tick(); sck=0;
            end
            repeat(4) tick(); // allow the last toggle to reach reglist
        end
    endtask

    task automatic piece(input bit sync, active, input [3:0] nib);
        begin
            vsync=!sync; href=!active; pix=nib;
            pclk=1; repeat(2) tick();
            pclk=0; repeat(3) tick();
        end
    endtask

    initial begin
        #1 rst_n=0; repeat(2) tick(); rst_n=1;
        wr(0,8'h13); wr(2,8'h0f); // OV, Gray8, falling PCLK, HREF/VSYNC active low
        wr(3,8'h11); wr(4,1); wr(5,1); wr(6'h18,1);
        wr(0,8'h03);
        if ({ov,sleep,gray,cam_if,threshold,wd,hd,irq}!=={8'haf,24'h110101,1'b0})
            $fatal(1,"CRU serial configuration");
        state=2'b10; repeat(2) tick();
        for (frame=0; frame<2; frame=frame+1) begin
            piece(1,0,0); piece(0,0,0);
            for (i=0; i<16; i=i+1) begin
                piece(0,1,{4{frame[0]}}); piece(0,1,{4{frame[0]}});
                if (i==0) begin
                    ready=0; repeat(2) tick(); ready=1;
                end
            end
            href=1; repeat(96) tick();
            if (beats!=(frame+1)*16 || irq!==frame[0]) $fatal(1,"CRU frame or IRQ");
        end
        wr(6'h10,8'h10);
        if (irq!==0 || stalls!=4) $fatal(1,"IRQ clear or handshake");
        wr(0,8'h13); state=0; wr(0,8'h12); wr(0,8'h02);
        if ({ov,sleep,cam_if}!==7'h0f) $fatal(1,"direct mode setup");
        state=2'b11;
        piece(1,0,0); piece(0,1,4'ha); piece(0,1,4'hb); piece(0,0,0);
        $display("PASS OTU CRU serial=1 frames=2 beats=%0d stalls=%0d hits=1 irq_clear=1 direct_reset=1",beats,stalls);
        $finish;
    end
endmodule
`default_nettype wire
