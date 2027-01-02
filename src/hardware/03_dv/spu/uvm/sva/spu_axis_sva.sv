// Checks of one AXI4-Stream Video link, bound to the output of every pixel stage.
// Sources: unpack 4 and 5.4, blc 4, wb 3 and 5.1, gamma 3 and 4, sharpen 3 and 4.
module spu_axis_sva #(parameter string NAME = "link") (
  input logic        clk,
  input logic        rst_n,
  input logic [15:0] tdata,
  input logic [1:0]  tuser,
  input logic        tlast,
  input logic        tvalid,
  input logic        tready
);
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // Position of the next transfer, counted from the frame size in the settings (TP_011).
  logic [9:0] x, y;
  wire  [9:0] w = {tb_top.cfg.st.w_code, 2'b00};
  wire  [9:0] h = {tb_top.cfg.st.h_code, 2'b00};
  wire        fire = tvalid && tready;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      x <= '0;
      y <= '0;
    end else if (fire) begin
      if (x == w - 10'd1) begin
        x <= '0;
        y <= (y == h - 10'd1) ? 10'd0 : y + 10'd1;
      end else x <= x + 10'd1;
    end

  `define SPU_ERR(TXT) `uvm_error("SVA", $sformatf("%s: %s", NAME, TXT))

  a_hold: assert property (@(posedge clk) disable iff (!rst_n)
    tvalid && !tready |=> tvalid && $stable({tlast, tuser, tdata}))
    else `SPU_ERR("valid, data or marks changed while waiting")
  a_sof: assert property (@(posedge clk) disable iff (!rst_n)
    fire |-> tuser[0] == (x == 0 && y == 0))
    else `SPU_ERR("SOF is not exactly at the first pixel of the frame")
  a_eol: assert property (@(posedge clk) disable iff (!rst_n)
    fire |-> tlast == (x == w - 10'd1))
    else `SPU_ERR("EOL is not exactly at the last pixel of the row")
  a_known_ctl: assert property (@(posedge clk) disable iff (!rst_n)
    !$isunknown({tvalid, tready}))
    else `SPU_ERR("valid or ready is X")
  a_known_data: assert property (@(posedge clk) disable iff (!rst_n)
    tvalid |-> !$isunknown({tlast, tuser, tdata}))
    else `SPU_ERR("a valid word contains X")
  a_reset: assert property (@(posedge clk) !rst_n |-> tvalid === 1'b0)
    else `SPU_ERR("valid during reset")

  c_wait:  cover property (@(posedge clk) disable iff (!rst_n) tvalid && !tready ##1 tvalid && tready);
  c_flow:  cover property (@(posedge clk) disable iff (!rst_n) (fire) [*4]);
endmodule
