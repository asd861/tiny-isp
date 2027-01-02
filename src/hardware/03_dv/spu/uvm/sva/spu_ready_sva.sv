// Input side of a stage: no word may be accepted while the stage is in reset.
// Sources: blc 5.1, wb 5.1, gamma 5.4, sharpen 5.3. The unpack input is checked in spu_top_sva.
module spu_ready_sva #(parameter string NAME = "stage") (
  input logic clk,
  input logic rst_n,
  input logic tready
);
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  a_reset: assert property (@(posedge clk) !rst_n |-> tready === 1'b0)
    else `uvm_error("SVA", $sformatf("%s: input ready during reset", NAME))
endmodule
