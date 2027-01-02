// Passive tap bound to the output port of one stage. It owns an interface instance and hands
// it to the UVM monitor of the same name.
module spu_axis_probe #(parameter string NAME = "link") (
  input logic        clk,
  input logic        rst_n,
  input logic [15:0] tdata,
  input logic [1:0]  tuser,
  input logic        tlast,
  input logic        tvalid,
  input logic        tready
);
  import uvm_pkg::*;

  spu_axis_if link (.clk(clk), .rst_n(rst_n));
  assign link.tdata  = tdata;
  assign link.tuser  = tuser;
  assign link.tlast  = tlast;
  assign link.tvalid = tvalid;
  assign link.tready = tready;

  initial uvm_config_db#(virtual spu_axis_if)::set(null, "*", {"vif_", NAME}, link);
endmodule
