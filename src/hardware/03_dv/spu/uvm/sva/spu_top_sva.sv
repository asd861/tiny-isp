// Checks at the ports of the complete SPU.
module spu_top_sva (
  input logic        clk,
  input logic        rst_n,
  input logic        cfg_ov_mode,
  input logic        otu_axis_tready,
  input logic        m_axis_tvalid,
  input logic        stats_done,
  input logic [51:0] result,
  input logic        opu_frame_done
);
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // The blocks answer a reset at once (unpack, BLC, WB, 3A) or hide their state while it is
  // low (gamma 5.4, sharpen 5.3), so all outputs are quiet at every edge in reset.
  a_reset: assert property (@(posedge clk)
    !rst_n |-> {m_axis_tvalid, otu_axis_tready, stats_done, result} === 55'b0)
    else `uvm_error("SVA", "an output is active during reset")
  a_known: assert property (@(posedge clk) disable iff (!rst_n)
    !$isunknown({m_axis_tvalid, otu_axis_tready, stats_done, result}))
    else `uvm_error("SVA", "an output is X after reset")
  // unpack 5.1: direct mode never takes OTU data
  a_direct: assert property (@(posedge clk) disable iff (!rst_n) !cfg_ov_mode |-> !otu_axis_tready)
    else `uvm_error("SVA", "otu_axis_tready in direct mode")

  // 3A 5.6 at the ports: one pulse, sampled at C56, and never without a cause
  logic [5:0] busy;
  wire        c0 = opu_frame_done && busy == 0;
  always @(posedge clk or negedge rst_n)
    if (!rst_n)         busy <= '0;
    else if (c0)        busy <= 6'd56;
    else if (busy != 0) busy <= busy - 6'd1;
  a_latency: assert property (@(posedge clk) disable iff (!rst_n)
    c0 |-> ##1 (!stats_done) [*55] ##1 stats_done ##1 !stats_done)
    else `uvm_error("SVA", "top: stats_done is not a single pulse at C56")
  logic [55:0] done_history;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) done_history <= '0;
    else        done_history <= {done_history[54:0], c0};
  a_no_stray: assert property (@(posedge clk) disable iff (!rst_n) stats_done |-> done_history[55])
    else `uvm_error("SVA", "top: stats_done without frame_done 56 clocks earlier")

  // Rule for the stimulus (3A 5.8): frame_done follows at least one clock after the last output.
  m_done: assert property (@(posedge clk) disable iff (!rst_n || tb_top.cfg.break_rules)
    opu_frame_done |-> !m_axis_tvalid)
    else `uvm_error("ENV", "frame_done while a pixel is still waiting")
endmodule
