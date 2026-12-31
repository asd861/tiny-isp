// One generated word per clk. Check post-NBA AXI state including hold and refill,
// signature updates and the exact cycle of every motion request.
`timescale 1ns/1ps
`default_nettype none
module tb_otu_random;
    reg clk=0, rst_n=0, ready=0, gray=0, href=0, vsync=0, pclk=0, jitter=0;
    reg [3:0] pix=0;
    reg [4:0] cfg=0;
    reg [7:0] wd=1, hd=1, threshold=16;
    wire valid, last, hit;
    wire [15:0] data;
    wire [1:0] user;
    otu_dvp_rx rx (.clk(clk),.rst_n(rst_n),.pix_in(pix),.cam_href(href),.cam_vsync(vsync),
        .cam_pclk(pclk),.cfg_cam_if(cfg),.cfg_fmt_gray8(gray),.cfg_frame_w_div4(wd),
        .m_axis_tdata(data),.m_axis_tvalid(valid),.m_axis_tready(ready),
        .m_axis_tuser(user),.m_axis_tlast(last));
    otu_motion_guard guard (.clk(clk),.rst_n(rst_n),.s_axis_tdata(data),
        .s_axis_tvalid(valid),.s_axis_tready(ready),.s_axis_tuser(user),.s_axis_tlast(last),
        .cfg_frame_w_div4(wd),.cfg_frame_h_div4(hd),.cfg_motion_thresh(threshold),.motion_hit(hit));

    integer fd, rc, cycle=0, beats=0, frames=0, hits=0, expected_cycles, expected_beats;
    integer cases=0;
    reg prev_reset=0;
    reg [111:0] row;
    reg [23:0] exp;
    reg [47:0] signature;
    reg ref_valid=0;
    wire [47:0] actual_sig = {guard.prev_tl,guard.prev_tr,guard.prev_bl,guard.prev_br};
    initial begin
        if (!$value$plusargs("cycles=%d",expected_cycles) ||
            !$value$plusargs("beats=%d",expected_beats)) $fatal(1,"Missing expected counts");
        fd=$fopen("random.memh","r");
        if (fd==0) $fatal(1,"Could not open random.memh");
        if ($test$plusargs("waves")) begin
            $dumpfile("random.vcd");
            $dumpvars(0,tb_otu_random);
        end
        while (cycle<expected_cycles) begin
            rc=$fscanf(fd,"%h",row);
            if (rc!=1 || ^row===1'bx) $fatal(1,"Missing or corrupt vector %0d",cycle);
            // Drive 2 ns or 4 ns before the rising edge, never in its active region.
            if (row[72]) #3; else #1;
            {rst_n,ready,gray,cfg,wd,hd,threshold,pix,href,vsync,pclk,jitter,exp,signature}=row;
            if (jitter) #2; else #4;
            if (rst_n && !prev_reset) cases=cases+1;
            prev_reset=rst_n;
            if (rst_n && valid && ready) beats=beats+1;
            if (!rst_n) ref_valid=0;
            if (exp[22]) begin
                frames=frames+1;
                ref_valid=1;
            end
            clk=1; #1;
            if ({exp[21],exp[19]} !== 2'b00) $fatal(1,"reserved vector bits set");
            if ({hit,valid} !== {exp[23],exp[20]})
                $fatal(1,"case=%0d cycle=%0d hit/valid %b vs %b",cases,cycle,
                        {hit,valid},{exp[23],exp[20]});
            if (valid && {last,user,data} !== exp[18:0])
                $fatal(1,"case=%0d cycle=%0d bus=%h expected=%h",cases,cycle,{last,user,data},exp[18:0]);
            if (guard.prev_valid !== ref_valid || (ref_valid && actual_sig !== signature))
                $fatal(1,"case=%0d cycle=%0d signature=%h expected=%h",cases,cycle,actual_sig,signature);
            if (hit) hits=hits+1;
            cycle=cycle+1;
            if (cycle==6000 && $test$plusargs("waves")) $dumpoff;
            #4 clk=0;
        end
        if ($fscanf(fd,"%h",row)==1 || beats!=expected_beats || frames!=cases*5 || cases==0)
            $fatal(1,"Counts disagree cases=%0d frames=%0d beats=%0d",cases,frames,beats);
        $fclose(fd);
        $display("PASS OTU cycles=%0d cases=%0d beats=%0d frames=%0d hits=%0d",cycle,cases,beats,frames,hits);
        $finish;
    end
endmodule
`default_nettype wire
