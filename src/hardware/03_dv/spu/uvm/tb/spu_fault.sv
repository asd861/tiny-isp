// Proves that the checks can fail. +SPU_FAULT=<n> forces one wrong value on a net that spu.md
// names; without the argument this module does nothing. ./run.py faults runs all of them and
// expects every simulation to fail with the listed message.
module spu_fault;
  int unsigned n = 0;
  int unsigned seen = 0;
  initial void'($value$plusargs("SPU_FAULT=%d", n));

  // Wait for the 40th transfer on the final output, then act between two clock edges.
  task at_pixel(int unsigned count);
    while (seen < count) @(negedge tb_top.clk);
  endtask
  always @(posedge tb_top.clk)
    if (tb_top.out.tvalid === 1'b1 && tb_top.out.tready === 1'b1) seen <= seen + 1;

  initial begin
    #1ps;
    case (n)
      0: ;
      1: begin at_pixel(40); force tb_top.u_dut.m_axis_tdata[3] = 1'b1; end      // PIXEL L_SHP
      2: begin at_pixel(40); force tb_top.u_dut.lin_tdata[12] = 1'b0; end        // PIXEL L_WB
      3: begin at_pixel(40); force tb_top.u_dut.gam_tdata[5] = 1'b0; end         // wire behind gamma: L_SHP
      4: begin at_pixel(40); force tb_top.u_dut.lin_tlast = 1'b0; end            // missing EOL
      5: begin at_pixel(40); force tb_top.u_dut.m_axis_tuser[0] = 1'b1; end      // extra SOF
      6: begin                                                                   // valid withdrawn
        at_pixel(40);
        while (!(tb_top.out.tvalid && !tb_top.out.tready)) @(negedge tb_top.clk);
        @(negedge tb_top.clk);
        force tb_top.u_dut.m_axis_tvalid = 1'b0;
        @(negedge tb_top.clk);
        release tb_top.u_dut.m_axis_tvalid;
      end
      7: force tb_top.u_dut.stats_done = 1'b0;                                   // no result, hang
      8: begin                                                                   // stray stats_done
        at_pixel(40);
        force tb_top.u_dut.stats_done = 1'b1;
        @(negedge tb_top.clk);
        release tb_top.u_dut.stats_done;
      end
      9:  force tb_top.u_dut.ae_mean[0] = 1'b1;                                  // wrong number
      10: force tb_top.u_dut.otu_axis_tready = 1'b1;                             // ready in direct mode
      11: force tb_top.u_dut.cfg_gamma_sel = 2'b00;                              // setting not connected
      12: force tb_top.u_dut.cfg_auto_ae_en = 1'b0;                              // loop open
      13: begin at_pixel(40); force tb_top.u_dut.m_axis_tdata[0] = 1'bx; end     // X on the output
      14: forever begin            // DUT never sees HREF while VSYNC is active (audit U24)
        @(negedge tb_top.clk);
        if (tb_top.direct.vsync !== tb_top.cfg.st.vp) force tb_top.u_dut.href = tb_top.cfg.st.hp;
        else release tb_top.u_dut.href;
      end
      15: forever begin            // VSYNC that is active at the end of a reset is not seen (U25)
        @(negedge tb_top.cfg.rst_n or negedge tb_top.clk);
        if (!tb_top.cfg.rst_n) begin
          force tb_top.u_dut.vsync = tb_top.cfg.st.vp;
          wait (tb_top.cfg.rst_n);
          while (tb_top.direct.vsync !== tb_top.cfg.st.vp) @(negedge tb_top.clk);
          release tb_top.u_dut.vsync;
        end
      end
      // 16: handled in spu_fault_wb below
      16: ;
      default: $fatal(1, "unknown SPU_FAULT");
    endcase
  end
endmodule

// +SPU_FAULT=16: white balance still sees the old AE offset when a SOF enters at C56 (audit
// N27). The simulator joins the port with its net, so the reported offset is wrong as well;
// the expected message is the wrong pixel.
module spu_fault_wb (input logic clk, input logic sof, input logic signed [3:0] ae_delta);
  int unsigned n = 0;
  logic signed [3:0] old;
  initial begin
    void'($value$plusargs("SPU_FAULT=%d", n));
    if (n == 16)
      forever begin
        @(negedge clk);
        if (tb_top.stats.stats_done === 1'b1 && sof === 1'b1) begin
          force spu_wb_gain.ae_delta = old;
          @(negedge clk);
          release spu_wb_gain.ae_delta;
        end else old = ae_delta;
      end
  end
endmodule
bind spu_wb_gain spu_fault_wb u_fault (.clk(clk), .sof(s_axis_tvalid && s_axis_tuser[0]), .ae_delta(ae_delta));
