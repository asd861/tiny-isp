// Timing of the measurements (spec 3A 5.1, 5.6) and the environment rules around them (5.8).
module spu_stats_sva (
  input logic        clk,
  input logic        rst_n,
  input logic        fire,
  input logic        sof,
  input logic        opu_frame_done,
  input logic        stats_done,
  input logic [51:0] result
);
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // C0 is the edge that samples opu_frame_done = 1. A pulse from C1 to C56 does not count:
  // "no new frame and no restart while calculating and handing over" (5.8).
  logic [5:0] busy;
  wire        c0 = opu_frame_done && busy == 0;
  always @(posedge clk or negedge rst_n)
    if (!rst_n)         busy <= '0;
    else if (c0)        busy <= 6'd56;
    else if (busy != 0) busy <= busy - 6'd1;

  a_latency: assert property (@(posedge clk) disable iff (!rst_n)
    c0 |-> ##1 (!stats_done) [*55] ##1 stats_done ##1 !stats_done)
    else `uvm_error("SVA", "stats_done is not a single pulse at C56")
  logic [56:0] done_history;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) done_history <= '0;
    else        done_history <= {done_history[55:0], c0};
  a_no_stray: assert property (@(posedge clk) disable iff (!rst_n) stats_done |-> done_history[55])
    else `uvm_error("SVA", "stats_done without frame_done 56 clocks earlier")
  a_hold: assert property (@(posedge clk) disable iff (!rst_n)
    1'b1 |=> $stable(result) || stats_done)
    else `uvm_error("SVA", "measurements changed without stats_done")
  a_known: assert property (@(posedge clk) disable iff (!rst_n) !$isunknown({stats_done, result}))
    else `uvm_error("SVA", "stats_done or a measurement is X")
  a_reset: assert property (@(posedge clk) !rst_n |-> {stats_done, result} === 53'b0)
    else `uvm_error("SVA", "stats_done or a measurement is not zero during reset")

  // Rules for the stimulus: no transfer from C0 to C56, no second frame_done in that time.
  wire off = !rst_n || tb_top.cfg.break_rules;
  m_quiet: assert property (@(posedge clk) disable iff (off)
    (opu_frame_done || busy != 0) |-> !fire)
    else `uvm_error("ENV", "pixel between C0 and C56, the environment broke a rule")
  m_single: assert property (@(posedge clk) disable iff (off) busy != 0 |-> !opu_frame_done)
    else `uvm_error("ENV", "second frame_done before C56")
  // exactly one frame_done after a frame, unless the next SOF replaces it
  c_frame: cover property (@(posedge clk) disable iff (!rst_n) fire && sof ##[1:$] opu_frame_done);
endmodule
