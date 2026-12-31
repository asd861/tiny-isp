// Full-range 1020x1020 through both modules, Gray8 synchronous input.
`timescale 1ns/1ps
`default_nettype none
module tb_otu_extreme;
    localparam integer W=1020, N=W*W;
    reg clk=0, rst_n=0, active=0, sync=0;
    reg [3:0] pix=0;
    wire [15:0] data;
    wire [1:0] user;
    wire valid,last,hit;
    integer idx, frame;
    otu_dvp_rx rx(.clk(clk),.rst_n(rst_n),.pix_in(pix),.cam_href(active),.cam_vsync(sync),
       .cam_pclk(1'b0),.cfg_cam_if(5'd0),.cfg_fmt_gray8(1'b1),.cfg_frame_w_div4(8'hff),
       .m_axis_tdata(data),.m_axis_tvalid(valid),.m_axis_tready(1'b1),
       .m_axis_tuser(user),.m_axis_tlast(last));
    otu_motion_guard guard(.clk(clk),.rst_n(rst_n),.s_axis_tdata(data),
       .s_axis_tvalid(valid),.s_axis_tready(1'b1),.s_axis_tuser(user),.s_axis_tlast(last),
       .cfg_frame_w_div4(8'hff),.cfg_frame_h_div4(8'hff),
       .cfg_motion_thresh(8'hff),.motion_hit(hit));

    task automatic tick(input bit expect_valid, expect_hit);
        begin
            #5 clk=1; #1;
            if ({valid,hit} !== {expect_valid,expect_hit})
                $fatal(1,"invalid control frame=%d pixel=%d",frame,idx);
            if (valid && {last,user,data} !== {(idx%W==W-1),1'b0,(idx==0),{4{pix}}})
                $fatal(1,"invalid data/markers frame=%d pixel=%d",frame,idx);
            #4 clk=0;
        end
    endtask
    initial begin
        tick(0,0);
        rst_n=1;
        repeat(2) tick(0,0);
        for (frame=0; frame<2; frame=frame+1) begin
            sync=1; repeat(2) tick(0,0); sync=0;
            pix=frame==0 ? 4'hf : 4'h0;
            active=1;
            for (idx=0; idx<N; idx=idx+1) begin
                tick(0,0);
                tick(1,0);
            end
            active=0;
            tick(0,frame==1);
            if (!guard.prev_valid ||
               {guard.prev_tl,guard.prev_tr,guard.prev_bl,guard.prev_br} !==
               (frame==0 ? {4{12'd4080}} : 48'd0)) $fatal(1,"signature overflow frame=%d",frame);
            repeat(96) tick(0,0);
        end
        $display("PASS max size 1020x1020 gray white-to-black beats=%0d",2*N);
        $finish;
    end
endmodule
`default_nettype wire
