// SPDX-License-Identifier: Apache-2.0
// Standalone grid checks. All multiplication and division here are testbench
// arithmetic. The reference uses integer intervals, not the DUT's tap logic.
`timescale 1ns/1ps
`default_nettype none
module tb_otu_grid;
    reg clk=0, rst_n=0;
    reg [15:0] s_axis_tdata=0;
    reg s_axis_tvalid=0, s_axis_tready=0, s_axis_tlast=0;
    reg [1:0] s_axis_tuser=0;
    reg [7:0] cfg_motion_thresh=0, cfg_frame_w_div4=1, cfg_frame_h_div4=1;
    wire motion_hit;
    otu_motion_guard dut (.*);

    localparam integer BLACK=0, TEXTURE=1, WHITE=2, BETWEEN=3, TAP=4, FINAL_ONLY=5;
    integer axes=0, coordinates=0, shapes=0, frames=0, partials=0, cycles=0;
    integer stalls=0, hits=0, final_used=0, final_ignored=0, width, height;
    reg have_ref=0;
    reg [47:0] reference_q=0;
    wire [47:0] observed_q={dut.prev_tl,dut.prev_tr,dut.prev_bl,dut.prev_br};

    function automatic integer axis_count(input integer d);
        axis_count=(d==1) ? 2 : (d<=3) ? 4 : 8;
    endfunction

    function automatic bit selected(input integer u, d);
        integer j, m;
        begin
            // Reflect into the left half. A tap belongs to the interval
            // [8*m,8*(m+1)) exactly when its rounded-down coordinate is m.
            m=(u<d) ? u : 2*d-1-u;
            selected=0;
            if (d<=2)
                selected=1;
            else if (d==3)
                selected=(m!=1);
            else
                for (j=1; j<=7; j=j+2)
                    if (8*m<=j*d && j*d<8*(m+1)) selected=1;
        end
    endfunction

    task automatic sweep_axes;
        integer d, u, n;
        reg want, got;
        begin
            for (d=1; d<=255; d=d+1) begin
                n=0;
                for (u=0; u<2*d; u=u+1) begin
                    want=selected(u,d);
                    got=dut.sample_axis(u[8:0],d[7:0]);
                    if (got!==want)
                        $fatal(1,"grid axis d=%0d pos=%0d got=%b expected=%b",d,u,got,want);
                    if (got) n=n+1;
                    coordinates=coordinates+1;
                end
                if (n!=axis_count(d)) $fatal(1,"axis d=%0d count=%0d",d,n);
                axes=axes+1;
            end
        end
    endtask

    function automatic integer brightness(input [15:0] c);
        integer r, g, b;
        begin
            r=$signed({27'd0,c[15:11]});
            g=$signed({26'd0,c[10:5]});
            b=$signed({27'd0,c[4:0]});
            r=r*8+r/4; g=g*4+g/16; b=b*8+b/4;
            brightness=(77*r+150*g+29*b)/256;
        end
    endfunction

    // Driven on a low clock. Check every post-edge result, including stalls.
    task automatic tick(input bit valid, ready, sof, eol, input [15:0] pixel,
                        input [7:0] threshold, input bit want_hit);
        begin
            s_axis_tvalid=valid; s_axis_tready=ready;
            s_axis_tuser={1'b0,sof}; s_axis_tlast=eol;
            s_axis_tdata=pixel; cfg_motion_thresh=threshold;
            #5 clk=1; #1;
            if (dut.prev_valid!==have_ref || (have_ref && observed_q!==reference_q)
                || motion_hit!==want_hit)
                $fatal(1,"grid %0dx%0d cycle=%0d ref=%h/%h prev_valid=%b/%b hit=%b/%b",
                    width,height,cycles,observed_q,reference_q,dut.prev_valid,
                    have_ref,motion_hit,want_hit);
            if (valid && !ready) stalls=stalls+1;
            if (want_hit) hits=hits+1;
            cycles=cycles+1;
            #4 clk=0;
        end
    endtask

    task automatic picture(input integer pattern, input [7:0] threshold,
                           input bit abandon);
        integer x, y, q, n, delta, rows, hx, hy, count_wanted;
        integer texture_bits;
        integer sums[0:3];
        integer counts[0:3];
        reg [15:0] pixel;
        reg [47:0] current_q;
        reg sample_here, sof, eol, eof, pulse;
        begin
            for (q=0; q<4; q=q+1) begin
                sums[q]=0;
                counts[q]=0;
            end
            hx=width/2; hy=height/2;
            count_wanted=axis_count(width/4)*axis_count(height/4);
            // Abrupt SOF after one row of the lower half stresses reuse of
            // the two active accumulators while the old reference is live.
            rows=abandon ? hy+1 : height;
            for (y=0; y<rows; y=y+1) begin
                for (x=0; x<width; x=x+1) begin
                    q=2*(y/hy)+(x/hx);
                    sof=(x==0 && y==0);
                    eol=(x==width-1);
                    eof=(eol && y==height-1);
                    sample_here=selected(x%hx,width/4) && selected(y%hy,height/4);
                    case (pattern)
                        BLACK: pixel=16'h0000;
                        TEXTURE: begin
                            texture_bits=((x+11)*4051) ^ ((y+3)*9377) ^ (q*3571);
                            pixel=texture_bits[15:0];
                        end
                        WHITE: pixel=16'hffff;
                        BETWEEN: pixel=sample_here ? 16'h0000 : 16'hffff;
                        // Only BR's first sampled pixel is white.
                        TAP: pixel=(x==hx+width/32 && y==hy+height/32) ? 16'hffff : 0;
                        FINAL_ONLY: pixel=eof ? 16'hffff : 0;
                        default: $fatal(1,"unknown pattern");
                    endcase
                    // Stall at SOF, half-row and half-frame transitions, and
                    // EOF. The offered beat is unchanged until accepted.
                    if (sof || eof || ((x==hx-1 || x==hx || eol) && (y==hy-1 || y==hy)))
                        tick(1,0,sof,eol,pixel,8'hff,0);
                    if (eof) tick(1,0,sof,eol,pixel,8'd0,0);
                    if (sample_here) begin
                        sums[q]=sums[q]+brightness(pixel);
                        counts[q]=counts[q]+1;
                    end
                    pulse=0;
                    if (eof) begin
                        if (sample_here) final_used=final_used+1;
                        else final_ignored=final_ignored+1;
                        for (q=0; q<4; q=q+1) begin
                            if (counts[q]!=count_wanted)
                                $fatal(1,"quadrant %0d has %0d samples",q,counts[q]);
                            n=16*sums[q]/counts[q];
                            if (n>4080) $fatal(1,"out-of-range signature");
                            current_q[47-12*q -: 12]=n[11:0];
                            delta=$signed({20'd0,reference_q[47-12*q -: 12]});
                            delta=n-delta;
                            if (delta<0) delta=-delta;
                            if (have_ref && delta>=$signed({24'd0,threshold})*4) pulse=1;
                        end
                        if (pattern==BETWEEN && current_q!==48'd0)
                            $fatal(1,"unsampled pixels polluted reference oracle");
                        if (pattern==TAP && current_q[11:0]==0)
                            $fatal(1,"single-tap stimulus missed grid");
                        have_ref=1;
                        reference_q=current_q;
                        frames=frames+1;
                    end
                    tick(1,1,sof,eol,pixel,threshold,pulse);
                end
            end
            if (abandon) partials=partials+1;
            tick(0,0,0,0,16'hffff,threshold,0);
        end
    endtask

    task automatic shape(input integer w, h);
        begin
            width=w; height=h;
            rst_n=0; have_ref=0; reference_q=0;
            cfg_frame_w_div4=w[9:2]; cfg_frame_h_div4=h[9:2];
            tick(0,0,0,0,0,0,0);
            rst_n=1;
            picture(TEXTURE,0,0); // No reference yet, even with threshold zero.
            picture(WHITE,16,1);  // Abandon after the bank swap.
            picture(TEXTURE,1,0); // Compare to the last complete texture.
            picture(BETWEEN,1,0);
            picture(TAP,1,0);
            picture(BLACK,1,0);
            picture(FINAL_ONLY,1,0);
            picture(WHITE,255,0); // Maximum count must fit before normalization.
            shapes=shapes+1;
        end
    endtask

    initial begin
        sweep_axes();
        shape(4,4); shape(4,8); shape(8,4); shape(8,8);
        shape(12,12); shape(12,16); shape(16,12); shape(16,16);
        shape(20,20); shape(4,20); shape(20,4); shape(8,20); shape(20,8);
        shape(20,32); shape(32,20); shape(12,36); shape(160,120);
        shape(1020,4); shape(4,1020);
        if (coordinates!=65280 || axes!=255 || final_used==0 || final_ignored==0
            || partials!=shapes || frames!=7*shapes || hits==0 || stalls==0)
            $fatal(1,"incomplete grid coverage");
        $display("PASS OTU grid axes=%0d coordinates=%0d shapes=%0d frames=%0d partials=%0d hits=%0d stalls=%0d cycles=%0d",
            axes,coordinates,shapes,frames,partials,hits,stalls,cycles);
        $finish;
    end
endmodule
`default_nettype wire
