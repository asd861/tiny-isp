// Directed recovery and real backpressure beyond the one-entry output register.
`timescale 1ns/1ps
`default_nettype none
module tb_otu_dvp_rx;
    reg clk=0, rst_n=0, ready=0, href=0, vsync=0;
    reg [3:0] pix=0;
    wire [15:0] data;
    wire valid, last;
    wire [1:0] user;
    integer checks=0;
    otu_dvp_rx dut(.clk(clk),.rst_n(rst_n),.pix_in(pix),.cam_href(href),
        .cam_vsync(vsync),.cam_pclk(1'b0),.cfg_cam_if(5'd0),.cfg_fmt_gray8(1'b1),
        .cfg_frame_w_div4(8'd1),.m_axis_tdata(data),.m_axis_tvalid(valid),
        .m_axis_tready(ready),.m_axis_tuser(user),.m_axis_tlast(last));

    task automatic step(input bit r, h, v, input [3:0] n,
                        input bit exp_valid, input [18:0] beat);
        begin
            #4; ready=r; href=h; vsync=v; pix=n;
            #1 clk=1; #1;
            if (valid !== exp_valid ||
                (exp_valid && {last,user,data} !== beat))
                $fatal(1,"RX check %0d valid=%b word=%h",checks,valid,{last,user,data});
            checks=checks+1;
            #4 clk=0;
        end
    endtask

    localparam [18:0] OLD=19'h1ad55;
    initial begin
        step(0,0,0,0,0,0);
        rst_n=1;
        step(1,1,0,3,0,0); // malformed pre-frame traffic must be ignored
        repeat(96) step(1,0,0,0,0,0);
        repeat(2) step(1,0,1,0,0,0);
        step(1,1,0,4'hc,0,0);
        repeat(96) step(1,0,0,0,0,0);
        repeat(2) step(1,0,1,0,0,0); // cancel a partial pixel
        step(0,1,0,4'ha,0,0);
        step(0,1,0,4'hb,1,OLD);
        step(0,1,0,4'hf,1,OLD);
        step(0,1,0,4'hf,1,OLD); // no slot for incoming white
        repeat(5) step(0,1,0,0,1,OLD); // preserve the stalled pixel
        step(1,1,0,0,0,0); // held beat accepted, current frame still discarded
        repeat(4) step(1,1,0,4'hf,0,0);
        repeat(96) step(1,0,0,0,0,0);
        repeat(2) step(1,0,1,0,0,0);
        step(1,1,0,4'ha,0,0);
        step(1,1,0,4'hb,1,OLD); // new SOF after resynchronization
        repeat(96) step(0,0,0,0,1,OLD);
        repeat(2) step(0,0,1,0,1,OLD);
        step(0,1,0,8,1,OLD);
        step(1,1,0,0,1,19'h18410); // accept old and replace it with the new SOF
        step(1,0,0,0,0,0);
        step(1,1,0,4'hf,0,0);
        #2; rst_n=0; #1;
        if (valid !== 1'b0) $fatal(1,"async reset failed");
        step(0,0,0,0,0,0);
        rst_n=1;
        repeat(2) step(1,0,0,0,0,0);
        repeat(2) step(1,0,1,0,0,0);
        step(1,1,0,0,0,0);
        step(1,1,0,0,1,19'h10000);
        #2; rst_n=0; #1;
        if (valid !== 1'b0) $fatal(1,"reset did not clear held word");
        $display("PASS RX frame discard, hold, SOF recovery and reset checks=%0d",checks);
        $finish;
    end
endmodule
`default_nettype wire
