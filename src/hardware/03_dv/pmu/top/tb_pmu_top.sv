// Self-checking testbench for the complete PMU (`pmu`), alone and connected to the CRU.
//
//   +SET=min  PWR_WAIT 1, shortest timers and frames, low levels
//   +SET=max  PWR_WAIT 15, long timers and frames, high levels, slow supply
//   +ntb_random_seed=n   other random traffic
//   +NOMODEL switches the comparison with the reference model off (to prove the other checks)
//   +VCD      write waves to pmu_top_<set>.vcd
//
// env_a: pmu alone (tb_pmu_a.sv), also once with the default parameters.
// env_b: pmu + cru with behavioural camera, OTU and SPU (tb_pmu_b.sv).
// pmu_tb_common.sv: reference model of the PMU, rules at its pins, supply.

`timescale 1ps/1ps

module tb_pmu_top;
  import tb_pkg::*;

  env_a #(.WSW(2), .VSW(2), .QF(4),  .PW(1),  .NAME("A-min")) u_a_min ();
  env_a #(.WSW(5), .VSW(5), .QF(31), .PW(15), .NAME("A-max")) u_a_max ();
  env_a #(.DEF(1), .NAME("A-def")) u_a_def ();
  env_b #(.WSW(2), .VSW(2), .QF(4),  .PW(1),  .NAME("B-min")) u_b_min ();
  env_b #(.WSW(9), .VSW(8), .QF(16), .PW(15), .LINES(8), .NIBS(32), .BIG(1), .NAME("B-max")) u_b_max ();

  bit    is_max;
  string set = "min";

  initial begin
    if ($value$plusargs("SET=%s", set) && set != "min" && set != "max") begin
      $display("TEST FAILED (unknown +SET=%s)", set);
      $finish;
    end
    is_max = set == "max";
    if ($test$plusargs("VCD")) begin $dumpfile({"pmu_top_", set, ".vcd"}); $dumpvars(0, tb_pmu_top); end
    fork
      begin
        fork
          if (is_max) u_a_max.run(150_000); else u_a_min.run(150_000);
          u_a_def.run(0);
          if (is_max) u_b_max.run(400); else u_b_min.run(1500);
        join
        if (errors == 0) $display("TEST PASSED (%0d checks and %0d comparisons with the model, set %s)", checks, checks_model, set);
        else             $display("TEST FAILED (%0d errors)", errors);
      end
      begin
        #(64'd2_000_000_000_000);               // 2 s of simulated time
        fail("watchdog: the test did not finish");
        $display("TEST FAILED (%0d errors)", errors);
      end
    join_any
    $finish;
  end
endmodule
