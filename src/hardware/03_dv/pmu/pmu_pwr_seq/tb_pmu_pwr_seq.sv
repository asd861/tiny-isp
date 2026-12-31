// Self-checking testbench for `pmu_pwr_seq`, alone and together with the real `pmu_fsm`.
// Every expected value comes from 00_spec/pmu/pmu_pwr_seq/pmu_pwr_seq.md and
// 00_spec/pmu/pmu_fsm/pmu_fsm.md.
//
//   +SET=min  unit tests with PWR_WAIT = 1 and 5, pair test with PWR_WAIT = 1 and short frames
//   +SET=max  unit tests with PWR_WAIT = 15 (default) and 5, pair test with 15 and long frames
//   +SEED=n   other random traffic
//   +VCD      write waves to pmu_pwr_seq_<set>.vcd
//
// unit_env: one sequencer. pair_env: pmu_fsm with two sequencers (OTU and ISP).
//
// Three layers of checking:
//   1. Directed checks: literal values at literal clock numbers, no use of the models.
//   2. Reference models, compared 1 ns after each clk edge and 0.5 ns before the next one.
//      In the pair the models form their own closed loop.
//   3. seq_props and the pair properties, which hold for any input.
//
// Inputs change 2 ns after a rising clk edge, so the simulation has no races.

`timescale 1ps/1ps

package tb_pkg;
  localparam int T         = 10_000;            // clk period in ps
  localparam int MAX_PRINT = 60;
  localparam int MAX_ERR   = 5000;              // stop early, the DUT is broken
  int    errors = 0;
  int    checks = 0;
  string test_name = "init";

  function automatic void fail(input string name, input logic [31:0] act, input logic [31:0] exp);
    errors++;
    if (errors <= MAX_PRINT)
      $display("ERROR t=%0t [%s] %s expected=%b actual=%b", $time, test_name, name, exp, act);
    if (errors == MAX_PRINT) $display("ERROR more errors are counted but not printed");
  endfunction

  function automatic void chk(input string name, input logic [31:0] act, input logic [31:0] exp);
    checks++;
    if (act !== exp) fail(name, act, exp);
  endfunction

  task automatic start_test(input string name);
    test_name = name;
    $display("INFO  t=%0t test: %s", $time, name);
  endtask

  // Spec section 4, copied row by row: {pwr_en, clk_en, dom_rst_n, iso_en, on, off}
  typedef logic [5:0] vec_t;
  localparam vec_t V_OFF = 6'b0001_01;
  localparam vec_t V_PWR = 6'b1001_00;
  localparam vec_t V_CLK = 6'b1101_00;
  localparam vec_t V_RUN = 6'b1111_00;
  localparam vec_t V_ON  = 6'b1110_10;
  localparam vec_t V [0:4] = '{V_OFF, V_PWR, V_CLK, V_RUN, V_ON};

  // Step after c clock edges with req = 1, starting in OFF, for PWR_WAIT = p
  function automatic int up(input int p, input int c);
    if (c <= 0)     return 0;
    if (c <= p)     return 1;
    if (c == p + 1) return 2;
    if (c == p + 2) return 3;
    return 4;
  endfunction
  // Step after c clock edges with req = 0, starting in step l
  function automatic int dn(input int l, input int c);
    return (c >= l) ? 0 : l - c;
  endfunction
endpackage

// ------------------------------------------------------------------ reference model (spec 6.2)
module seq_ref import tb_pkg::*; #(parameter int PW = 15) (
  input  logic clk, rst_n, req, soft,
  output vec_t o
);
  int lvl;                                      // step 0..4
  int waited;                                   // clocks already spent waiting in PWR
  bit illegal = 1'b0;                           // set by the test that forces the flops
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin lvl <= 0; waited <= 0; illegal <= 1'b0; end
    else begin
      waited <= 0;
      if (illegal) begin lvl <= 0; illegal <= 1'b0; end
      else if (soft && lvl >= 3) lvl <= 2;
      else if (!req)             lvl <= (lvl == 0) ? 0 : lvl - 1;
      else if (lvl == 1 && waited + 1 < PW) waited <= waited + 1;
      else if (lvl < 4)          lvl <= lvl + 1;
    end
  assign o = V[lvl];
endmodule

// ------------------------------------------------------------------ properties, any input
module seq_props import tb_pkg::*; #(parameter int PW = 15, parameter string NAME = "") (
  input logic clk, rst_n, started, illegal, req, soft,
  input vec_t o, m
);
  wire pwr_en = o[5], clk_en = o[4], dom_rst_n = o[3], iso_en = o[2], on = o[1], off = o[0];

  // model, twice per clock
  always @(posedge clk) begin
    #1000 if (started && !illegal) chk({NAME, " model {pwr,clk,rst,iso,on,off}"}, o, m);
    #(T - 1500)
    if (started && !illegal) chk({NAME, " model (end of clock)"}, o, m);
  end

  // at every change, 1 ps later: also sees glitches and the asynchronous reset
  longint last_event = 0;
  always @(posedge clk or negedge rst_n) last_event = $time;
  always @(o) if (started && !illegal) begin
    checks++;
    if ($time != last_event) fail({NAME, " output changed away from a clk edge or reset"}, o, m);
    #1 if (!illegal) begin
      checks++;
      if (!(o inside {V_OFF, V_PWR, V_CLK, V_RUN, V_ON}))
        fail({NAME, " output combination not in the table"}, o, m);
      if ((!pwr_en || !clk_en || !dom_rst_n) && iso_en !== 1'b1)
        fail({NAME, " isolation open while power, clock or reset is not ready"}, o, m);
      if (clk_en !== 1'b0 && pwr_en !== 1'b1)    fail({NAME, " clock without power"}, o, m);
      if (dom_rst_n !== 1'b0 && clk_en !== 1'b1) fail({NAME, " reset released without clock"}, o, m);
      if (on !== !iso_en || off !== !pwr_en || (on && off))
        fail({NAME, " on/off do not match iso_en/pwr_en"}, o, m);
    end
  end

  // clocks since the last change of req, soft reset or reset; clocks of waiting for the supply
  int   stable = 0, wait_n = 0, n_clk = 0;
  logic req_p = 1'b0;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin stable <= 0; wait_n <= 0; n_clk <= 0; end
    else begin
      req_p  <= req;
      stable <= (soft || illegal) ? 0 : (req !== req_p) ? 1 : stable + 1;
      wait_n <= (pwr_en && !clk_en && req) ? wait_n + 1 : 0;
      if (illegal) n_clk <= 0;                  // $past must not see a forced value
      else if (n_clk < 2) n_clk <= n_clk + 1;
    end

  default clocking cb @(posedge clk); endclocking
  default disable iff (!rst_n || !started || n_clk < 2 || illegal);
  a_known: assert property (!$isunknown(o)) else fail({NAME, " property: X"}, o, m);
  a_one:   assert property ($countones(o[5:2] ^ $past(o[5:2])) <= 1 ||
                            ($past(o) == V_ON && $past(soft) && o == V_CLK))
           else fail({NAME, " property: more than one output changed"}, o, m);
  a_pwr:   assert property ($fell(pwr_en) |-> $past(!req && !clk_en && !dom_rst_n && iso_en))
           else fail({NAME, " property: power switched off too early"}, o, m);
  a_wait:  assert property ($rose(clk_en) |-> wait_n == PW)
           else fail({NAME, " property: clock not started after exactly PWR_WAIT clocks"}, wait_n, PW);
  a_rst:   assert property ($rose(dom_rst_n) |-> $past(clk_en))
           else fail({NAME, " property: no clock before reset release"}, o, m);
  a_up:    assert property (stable >= PW + 3 && $past(req) |-> on)
           else fail({NAME, " property: ON not reached in PWR_WAIT + 3 clocks"}, o, m);
  a_down:  assert property (stable >= 4 && !$past(req) |-> off)
           else fail({NAME, " property: OFF not reached in 4 clocks"}, o, m);
endmodule

// ================================================================== one sequencer alone
module unit_env import tb_pkg::*; #(parameter int PW = 15) ();
  logic clk = 1'b0, rst_n = 1'b1, req = 1'b0, soft = 1'b0;
  bit   clk_run = 1'b0, started = 1'b0;
  vec_t o, m;
  int   n_illegal = 0, n_in [0:4][0:3] = '{default: 0};

  // The default value of PWR_WAIT is 15, so it is not overridden there.
  if (PW == 15) begin : g
    pmu_pwr_seq dut (.clk(clk), .rst_n(rst_n), .req(req), .soft_rst_pulse(soft),
      .on(o[1]), .off(o[0]), .pwr_en(o[5]), .iso_en(o[2]), .clk_en(o[4]), .dom_rst_n(o[3]));
  end else begin : g
    pmu_pwr_seq #(.PWR_WAIT(PW)) dut (.clk(clk), .rst_n(rst_n), .req(req), .soft_rst_pulse(soft),
      .on(o[1]), .off(o[0]), .pwr_en(o[5]), .iso_en(o[2]), .clk_en(o[4]), .dom_rst_n(o[3]));
  end
  seq_ref #(PW) u_ref (.clk(clk), .rst_n(rst_n), .req(req), .soft(soft), .o(m));
  seq_props #(PW, $sformatf("unit%0d", PW)) u_props (.clk(clk), .rst_n(rst_n), .started(started),
    .illegal(u_ref.illegal), .req(req), .soft(soft), .o(o), .m(m));

  always #(T / 2) if (clk_run) clk = ~clk;

  // stimulus coverage: {req, soft} in every state
  always @(posedge clk) if (started && rst_n)
    for (int k = 0; k < 5; k++) if (o === V[k]) n_in[k][{req, soft}]++;

  // One clock: inputs now, edge, back at 2 ns after the edge. Then a literal check.
  task automatic tick(input logic r, input logic s);
    req = r; soft = s;
    @(posedge clk);
    #2000;
  endtask
  task automatic step(input logic r, input logic s, input int lvl, input string name);
    tick(r, s);
    chk($sformatf("unit%0d %s", PW, name), o, V[lvl]);
  endtask
  // reset in the middle of a clock; the outputs must follow without an edge
  task automatic do_reset(input logic r = 1'b0);
    req = r; soft = 1'b0;
    rst_n = 1'b0;
    #1 chk("reset acts without a clock edge", o, V_OFF);
`ifndef GATE_SIM
    chk("wait_cnt cleared by reset (RTL only, spec 7)", g.dut.wait_cnt, 4'd0);
`endif
    #3999;
    @(posedge clk);
    #2000 chk("held in reset", o, V_OFF);
    rst_n = 1'b1;
    #1 chk("reset released, no edge yet", o, V_OFF);
    #999;                                       // 3 ns after the edge
  endtask
  task automatic goto_off();
    repeat (6) tick(1'b0, 1'b0);
    chk("start in OFF", o, V_OFF);
  endtask
  task automatic goto_on();
    repeat (PW + 6) tick(1'b1, 1'b0);
    chk("start in ON", o, V_ON);
  endtask
  // req = 1 after a stop in step l: literal trace to ON, plus 3 clocks
  task automatic climb(input int l, input string name);
    int k;
    case (l)
      0: k = 0;                                 // all steps
      1: k = 1;                                 // just entered PWR from CLK: the full wait again
      2: k = PW + 1;
      3: k = PW + 2;
      default: k = PW + 3;
    endcase
    for (int c = k + 1; c <= PW + 6; c++) step(1'b1, 1'b0, up(PW, c), name);
  endtask

  // ---------------------------------------------------------------- tests
  task automatic t_reset();
    start_test($sformatf("PWR_WAIT=%0d reset", PW));
    #1000;
    req = 1'b1; soft = 1'b1;                    // clock is not running
    rst_n = 1'b0;
    #1 chk("reset values without a clock", o, V_OFF);
    started = 1'b1;
    #5000 rst_n = 1'b1;
    #5000 chk("after reset, still no clock", o, V_OFF);
    req = 1'b0; soft = 1'b0;
    clk_run = 1'b1;
    @(posedge clk) #2000;
    repeat (5) step(1'b0, 1'b0, 0, "stays OFF");
    // going up: every step and every count of the wait
    for (int d = 0; d <= PW + 4; d++) begin
      for (int c = 1; c <= d; c++) step(1'b1, 1'b0, up(PW, c), "before reset");
      do_reset(1'b1);
      climb(0, "full power-up after reset");
      // going down
      for (int c = 1; c <= d && c <= 5; c++) step(1'b0, 1'b0, dn(4, c), "down before reset");
      do_reset(1'b0);
      step(1'b0, 1'b0, 0, "OFF after reset");
    end
    // reset inside one clock, no edge while it is low
    goto_on();
    rst_n = 1'b0; #1000 chk("short reset", o, V_OFF);
    rst_n = 1'b1; #1000;
    climb(0, "after short reset");
  endtask

  task automatic t_table();
    vec_t tab [];
    start_test($sformatf("PWR_WAIT=%0d literal power-up and power-down", PW));
    case (PW)
      1:  tab = '{6'b100100, 6'b110100, 6'b111100, 6'b111010};
      5:  tab = '{6'b100100, 6'b100100, 6'b100100, 6'b100100, 6'b100100,
                  6'b110100, 6'b111100, 6'b111010};
      15: tab = '{6'b100100, 6'b100100, 6'b100100, 6'b100100, 6'b100100,
                  6'b100100, 6'b100100, 6'b100100, 6'b100100, 6'b100100,
                  6'b100100, 6'b100100, 6'b100100, 6'b100100, 6'b100100,
                  6'b110100, 6'b111100, 6'b111010};
    endcase
    goto_off();
    repeat (3) begin
      foreach (tab[k]) begin
        tick(1'b1, 1'b0);
        chk($sformatf("power-up clock %0d", k + 1), o, tab[k]);
      end
      repeat (40) begin tick(1'b1, 1'b0); chk("stays ON", o, 6'b111010); end
      tick(1'b0, 1'b0); chk("power-down clock 1", o, 6'b111100);
      tick(1'b0, 1'b0); chk("power-down clock 2", o, 6'b110100);
      tick(1'b0, 1'b0); chk("power-down clock 3", o, 6'b100100);
      tick(1'b0, 1'b0); chk("power-down clock 4", o, 6'b000101);
      repeat (40) begin tick(1'b0, 1'b0); chk("stays OFF", o, 6'b000101); end
    end
  endtask

  task automatic t_timing();                    // section 6.3, counted on `on` and `off` only
    int n;
    start_test($sformatf("PWR_WAIT=%0d clock counts of section 6.3", PW));
    goto_off();
    n = 0; do begin tick(1'b1, 1'b0); n++; end while (o[1] !== 1'b1 && n < 100);
    chk("clocks from req to on", n, (PW == 1) ? 4 : (PW == 5) ? 8 : 18);
    goto_on();
    n = 0; do begin tick(1'b0, 1'b0); n++; end while (o[0] !== 1'b1 && n < 100);
    chk("clocks from req low to off", n, 4);
    goto_on();
    n = 0; do begin tick(1'b1, n == 0); n++; end while (o[1] !== 1'b1 && n < 100);
    chk("clocks from soft reset to on", n, 3);
  endtask

  task automatic t_withdraw();
    int l;
    start_test($sformatf("PWR_WAIT=%0d req withdrawn and returned at every clock", PW));
    for (int d = 1; d <= PW + 4; d++)
      for (int g = 1; g <= 6; g++) begin
        goto_off();
        for (int c = 1; c <= d; c++) step(1'b1, 1'b0, up(PW, c), "up");
        l = up(PW, d);
        for (int c = 1; c <= g; c++) step(1'b0, 1'b0, dn(l, c), "withdrawn");
        climb(dn(l, g), "returned");
      end
    // returned for one clock or more on the way down, then withdrawn again
    for (int g = 1; g <= 5; g++)
      for (int h = 1; h <= PW + 3; h++) begin
        goto_on();
        for (int c = 1; c <= g; c++) step(1'b0, 1'b0, dn(4, c), "down");
        case (dn(4, g))
          3:       l = 4;
          2:       l = (h == 1) ? 3 : 4;
          1:       l = up(PW, h + 1);
          default: l = up(PW, h);
        endcase
        repeat (h) tick(1'b1, 1'b0);
        chk("up again", o, V[l]);
        for (int c = 1; c <= 5; c++) step(1'b0, 1'b0, dn(l, c), "down again");
      end
    // power off for one clock only: the full wait applies again
    repeat (3) begin
      goto_on();
      for (int c = 1; c <= 4; c++) step(1'b0, 1'b0, dn(4, c), "down");
      climb(0, "up after one clock off");
    end
  endtask

  task automatic t_pulse();
    start_test($sformatf("PWR_WAIT=%0d one-clock req pulses", PW));
    goto_off();
    repeat (4) begin                            // the wait must not add up over pulses
      step(1'b1, 1'b0, 1, "one-clock high"); step(1'b0, 1'b0, 0, "after the pulse");
    end
    repeat (PW + 4) begin tick(1'b1, 1'b0); tick(1'b0, 1'b0); chk("pulse train", o, V_OFF); end
    climb(0, "after pulse train");
    repeat (5) begin
      step(1'b0, 1'b0, 3, "one-clock low"); step(1'b1, 1'b0, 4, "after the pulse");
    end
    // inputs move inside a clock and return before the edge: nothing may happen
    for (int k = 0; k < 2; k++) begin
      if (k == 0) goto_off(); else goto_on();
      repeat (4) begin
        req = ~req; #500 req = ~req; soft = 1'b1; #500 soft = 1'b0;
        step(k[0], 1'b0, 4 * k, "input glitch inside a clock");
      end
    end
  endtask

  task automatic t_soft();
    int l;
    start_test($sformatf("PWR_WAIT=%0d soft reset in every state and with every req change", PW));
    for (int d = 0; d <= PW + 5; d++) begin
      // req = 1 (for d = 0 together with the rise of req)
      goto_off();
      for (int c = 1; c <= d; c++) step(1'b1, 1'b0, up(PW, c), "up");
      if (up(PW, d) <= 2) begin
        step(1'b1, 1'b1, up(PW, d + 1), "soft reset has no effect");
        for (int c = d + 2; c <= PW + 5; c++) step(1'b1, 1'b0, up(PW, c), "no effect, later");
      end else begin
        step(1'b1, 1'b1, 2, "soft reset"); climb(2, "restart");
      end
      // together with the fall of req
      goto_off();
      for (int c = 1; c <= d; c++) step(1'b1, 1'b0, up(PW, c), "up");
      l = up(PW, d);
      l = (l >= 3) ? 2 : (l == 0) ? 0 : l - 1;
      step(1'b0, 1'b1, l, "soft reset with fall of req");
      for (int c = 1; c <= 4; c++) step(1'b0, 1'b0, dn(l, c), "then down");
    end
    // on the way down: no difference; together with the return of req
    for (int g = 0; g <= 6; g++) begin
      goto_on();
      for (int c = 1; c <= g; c++) step(1'b0, 1'b0, dn(4, c), "down");
      l = dn(4, g);
      if (l < 4) for (int c = 1; c <= 4; c++) step(1'b0, c == 1, dn(l, c), "soft reset going down");
      goto_on();
      for (int c = 1; c <= g; c++) step(1'b0, 1'b0, dn(4, c), "down");
      case (l)
        4, 3: begin step(1'b1, 1'b1, 2, "return with soft reset"); climb(2, "restart"); end
        2:    begin step(1'b1, 1'b1, 3, "return with soft reset"); climb(3, "restart"); end
        1: for (int c = 2; c <= PW + 5; c++) step(1'b1, c == 2, up(PW, c), "return with soft reset");
        0: for (int c = 1; c <= PW + 5; c++) step(1'b1, c == 1, up(PW, c), "return with soft reset");
      endcase
    end
    start_test($sformatf("PWR_WAIT=%0d repeated soft resets", PW));
    goto_on();
    repeat (10) begin                           // held at 1: ON -> CLK -> RUN -> CLK -> RUN ...
      step(1'b1, 1'b1, 2, "every clock, odd"); step(1'b1, 1'b1, 3, "every clock, even");
    end
    step(1'b1, 1'b0, 4, "after the last one");
    repeat (10) begin                           // every 2 clocks
      step(1'b1, 1'b1, 2, "every 2 clocks"); step(1'b1, 1'b0, 3, "every 2 clocks");
    end
    climb(3, "after the last one");
    repeat (10) begin                           // every 3 clocks: ON for one clock each time
      step(1'b1, 1'b1, 2, "every 3 clocks"); step(1'b1, 1'b0, 3, "every 3 clocks");
      step(1'b1, 1'b0, 4, "every 3 clocks");
    end
    goto_off();                                 // held at 1 during a complete power-up and in OFF
    repeat (5) step(1'b0, 1'b1, 0, "held in OFF");
    for (int c = 1; c <= PW + 2; c++) step(1'b1, 1'b1, up(PW, c), "held while climbing");
    step(1'b1, 1'b1, 2, "held in RUN");
    climb(2, "released");
  endtask

  // Every input sequence of 5 clocks from every state, checked by the model and the properties.
  task automatic t_exhaustive();
    int d;
    start_test($sformatf("PWR_WAIT=%0d all input sequences of 5 clocks from every state", PW));
    for (int k = 0; k < 5; k++)
      for (int q = 0; q < 1024; q++) begin
        case (k)
          0: d = 0;
          1: d = (q % PW) + 1;
          default: d = PW + k - 1;
        endcase
        do_reset();
        repeat (d) tick(1'b1, 1'b0);
        chk("start state", o, V[k]);
        for (int c = 0; c < 5; c++) tick(q[2*c], q[2*c+1]);
      end
  endtask

`ifndef GATE_SIM
  // RTL ONLY: needs the four output flops to be variables with the port names in the DUT.
  // All other combinations of the flops must lead to OFF, whatever the inputs are.
  logic [3:0] f;                                // static: force does not accept automatic variables
  task automatic t_illegal();
    start_test($sformatf("PWR_WAIT=%0d illegal combinations forced (RTL only)", PW));
    for (int v = 0; v < 16; v++) begin
      f = v[3:0];
      if (!({f, ~f[0], ~f[3]} inside {V_OFF, V_PWR, V_CLK, V_RUN, V_ON}))
        for (int in = 0; in < 4; in++)
          for (int d = 0; d <= PW + 3; d += (d < 3) ? 1 : 4) begin // also with a running wait
            goto_off();
            repeat (d) tick(1'b1, 1'b0);
            u_ref.illegal = 1'b1;
            force g.dut.pwr_en = f[3]; force g.dut.clk_en = f[2];
            force g.dut.dom_rst_n = f[1]; force g.dut.iso_en = f[0];
            #10;
            release g.dut.pwr_en; release g.dut.clk_en;
            release g.dut.dom_rst_n; release g.dut.iso_en;
            #10 chk("forced value is held by the flops", o, {f, ~f[0], ~f[3]});
            tick(in[1], in[0]);
            chk($sformatf("from %b with req,soft=%b", f, in[1:0]), o, V_OFF);
            for (int c = 1; c <= PW + 3; c++) step(1'b1, 1'b0, up(PW, c), "full power-up after it");
            n_illegal++;
          end
    end
  endtask
`endif

  task automatic t_random(input int n);
    int   dwell = 0, mode = 0;
    logic r = 1'b0;
    start_test($sformatf("PWR_WAIT=%0d random traffic", PW));
    for (int k = 0; k < n; k++) begin
      if (k % 200 == 0) mode = $urandom_range(0, 3);
      if (dwell == 0) begin
        r = ~r;
        dwell = (mode == 0) ? $urandom_range(1, 3) : $urandom_range(1, PW + 7);
      end
      dwell--;
      tick(r, $urandom_range(0, (mode == 1) ? 2 : (mode == 2) ? 200 : 12) == 0);
      if ($urandom_range(0, 999) == 0) do_reset(r);
    end
  endtask

  task automatic run();
    t_reset();
    t_table();
    t_timing();
    t_withdraw();
    t_pulse();
    t_soft();
    t_exhaustive();
`ifndef GATE_SIM
    t_illegal();
    chk("illegal combinations really tested", n_illegal >= 11 * 4 * 4, 1);
`endif
    t_random(100_000);
    for (int k = 0; k < 5; k++) for (int q = 0; q < 4; q++)
      chk($sformatf("inputs %0d seen in step %0d", q, k), n_in[k][q] > 0, 1);
    #1000 clk_run = 1'b0;
    started = 1'b0;
  endtask
endmodule

// ================================================================== reference model of pmu_fsm
// (pmu_fsm.md sections 6 and 7)
module fsm_ref #(parameter int W = 2, parameter int S = 2, parameter int Q = 4) (
  input  logic clk, rst_n, ov, fsleep, fstream, awake, irqen,
  input  logic [4:0] per,
  input  logic dvfs,
  input  logic [1:0] sel,
  input  logic srst, fs, mot, sd, vdd, cap, irq, otu_on, isp_on, otu_off, isp_off,
  output logic otu_req, isp_req,
  output logic [1:0] state, vid, opp
);
  int         timer, frames, settle;
  bit         busy;
  logic [1:0] vdd_h, cap_h, nxt, target;
  logic [2:0] irq_h;
  bit         patrol, done, wake;
  always_comb begin
    patrol = awake || irqen;
    done   = timer >= (int'(per) + 1) * (1 << W) - 1;
    wake   = (awake && done) || (irqen && irq_h[2:1] == 2'b01);
    nxt    = state;
    unique case (state)
      2'd0: if (!fsleep && otu_off && isp_off) begin
              if (!ov) nxt = 2'd3;
              else if (fstream) nxt = 2'd2;
              else if (!patrol || wake) nxt = 2'd1;
            end
      2'd1: if (fsleep) nxt = 2'd0;
            else if (fstream || mot) nxt = 2'd2;
            else if (patrol && fs && otu_on && frames >= 2) nxt = 2'd0;
      2'd2: if (!busy && !fs) begin
              if (fsleep) nxt = 2'd0;
              else if (!fstream && !mot && frames >= Q) nxt = 2'd1;
            end
      2'd3: if (fsleep && !busy && !fs) nxt = 2'd0;
    endcase
    target = !dvfs ? sel : (state == 2'd0) ? 2'd0 : (state == 2'd1) ? 2'd1 : 2'd3;
    if (!cap_h[1] && target > 2'd1) target = 2'd1;
  end
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      state <= '0; vid <= '0; opp <= '0; timer <= 0; frames <= 0; settle <= 0; busy <= 1'b0;
      vdd_h <= '0; cap_h <= '0; irq_h <= '0;
    end else begin
      state <= nxt;
      vdd_h <= {vdd_h[0], vdd}; cap_h <= {cap_h[0], cap}; irq_h <= {irq_h[1:0], irq};
      if (state == 2'd0 && !fsleep && ov && awake) begin if (!done) timer <= timer + 1; end
      else timer <= 0;
      if (nxt != state || mot || !otu_on)      frames <= 0;
      else if (fs && frames < 31)              frames <= frames + 1;
      busy <= (!isp_on || srst) ? 1'b0 : fs ? 1'b1 : sd ? 1'b0 : busy;
      settle <= 0;
      if (target < opp)                  opp <= target;
      else if (target == opp)            vid <= opp;
      else if (vid != target)            vid <= target;
      else if (settle < (1 << S) - 1)    settle <= settle + 1;
      else if (vdd_h[1])                 opp <= target;
      else                               settle <= settle;
    end
  assign otu_req = state inside {2'd1, 2'd2};
  assign isp_req = state[1];
endmodule

// ================================================================== pmu_fsm with two sequencers
module pair_env import tb_pkg::*; #(parameter int PW = 15) ();
  localparam int W = 2, S = 2, Q = 4;           // pmu_fsm: 4 clocks per period step, 4 frames
  localparam logic [1:0] SLEEP = 2'd0, WATCH = 2'd1, CAPT = 2'd2, VIDEO = 2'd3;

  logic clk = 1'b0, rst_n = 1'b1;
  bit   clk_run = 1'b0, started = 1'b0;
  logic ov = 1'b0, fsleep = 1'b1, fstream = 1'b0, awake = 1'b0, irqen = 1'b0, dvfs = 1'b1;
  logic [4:0] per = '0;
  logic [1:0] sel = '0;
  logic srst = 1'b0, fs = 1'b0, mot = 1'b0, sd = 1'b0, vdd = 1'b1, cap = 1'b1, irq = 1'b0;

  wire        otu_req, isp_req, m_otu_req, m_isp_req;
  wire  [1:0] state, vid, opp, m_state, m_vid, m_opp;
  vec_t       vo, vi, mo, mi;                   // OTU and ISP domain: DUT, model

  pmu_fsm #(.WATCH_SCALE_W(W), .VDD_SETTLE_W(S), .QUIET_FRAMES(Q)) u_fsm (
    .clk(clk), .rst_n(rst_n), .cfg_ov_mode(ov), .cfg_force_sleep(fsleep), .cfg_force_stream(fstream),
    .cfg_auto_wake_en(awake), .cfg_wake_irq_en(irqen), .cfg_watch_period_cfg(per),
    .cfg_dvfs_auto_en(dvfs), .cfg_force_opp_sel(sel), .soft_rst_pulse(srst), .frame_start(fs),
    .motion_hit(mot), .stats_done(sd), .vdd_ready(vdd), .cap_energy_ok(cap), .wake_irq(irq),
    .otu_on(vo[1]), .isp_on(vi[1]), .otu_off(vo[0]), .isp_off(vi[0]),
    .otu_req(otu_req), .isp_req(isp_req), .cur_state(state), .cur_vid(vid), .cur_opp(opp),
    .vdd_ready_sync(), .cap_ok_sync());
  pmu_pwr_seq #(.PWR_WAIT(PW)) u_otu (.clk(clk), .rst_n(rst_n), .req(otu_req), .soft_rst_pulse(srst),
    .on(vo[1]), .off(vo[0]), .pwr_en(vo[5]), .iso_en(vo[2]), .clk_en(vo[4]), .dom_rst_n(vo[3]));
  pmu_pwr_seq #(.PWR_WAIT(PW)) u_isp (.clk(clk), .rst_n(rst_n), .req(isp_req), .soft_rst_pulse(srst),
    .on(vi[1]), .off(vi[0]), .pwr_en(vi[5]), .iso_en(vi[2]), .clk_en(vi[4]), .dom_rst_n(vi[3]));

  // closed loop of models
  fsm_ref #(W, S, Q) m_fsm (.*, .otu_on(mo[1]), .isp_on(mi[1]), .otu_off(mo[0]), .isp_off(mi[0]),
    .otu_req(m_otu_req), .isp_req(m_isp_req), .state(m_state), .vid(m_vid), .opp(m_opp));
  seq_ref #(PW) m_otu (.clk(clk), .rst_n(rst_n), .req(m_otu_req), .soft(srst), .o(mo));
  seq_ref #(PW) m_isp (.clk(clk), .rst_n(rst_n), .req(m_isp_req), .soft(srst), .o(mi));
  seq_props #(PW, "pair OTU") p_otu (.clk(clk), .rst_n(rst_n), .started(started), .illegal(1'b0),
    .req(otu_req), .soft(srst), .o(vo), .m(mo));
  seq_props #(PW, "pair ISP") p_isp (.clk(clk), .rst_n(rst_n), .started(started), .illegal(1'b0),
    .req(isp_req), .soft(srst), .o(vi), .m(mi));
  always @(posedge clk) begin
    #1000 if (started) chk("pair model {state,vid,opp,otu_req,isp_req}",
      {state, vid, opp, otu_req, isp_req}, {m_state, m_vid, m_opp, m_otu_req, m_isp_req});
  end

  always #(T / 2) if (clk_run) clk = ~clk;

  // ---------------------------------------------------------------- pair properties
  // At an edge: *_1 = value before the previous edge, *_2 = before the edge before that.
  // in_frame: the image part has got frame_start and not yet stats_done.
  bit   in_frame, in_frame_1, in_frame_2, srst_1, fs_2, fs_1, have;
  logic [1:0] st_1 = '0, st_2 = '0;
  vec_t vo_1 = V_OFF, vi_1 = V_OFF;
  int   n_tr [0:3][0:3] = '{default: 0};
  int   n_first = 0, n_escape = 0, n_min_off = 0, off_n = 0, n_both = 0;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      in_frame <= 0; in_frame_1 <= 0; in_frame_2 <= 0; srst_1 <= 0; fs_1 <= 0; fs_2 <= 0;
      st_1 <= SLEEP; st_2 <= SLEEP; vo_1 <= V_OFF; vi_1 <= V_OFF; have <= 0; off_n <= 0;
    end else if (started) begin
      checks++;
      if (st_1 == SLEEP && state != SLEEP && (vo_1 != V_OFF || vi_1 != V_OFF))
        fail("left SLEEP before both domains were off", {vo_1, vi_1}, {V_OFF, V_OFF});
      if (st_1 != state) begin
        n_tr[st_1][state]++;
        if (!({st_1, state} inside {{SLEEP, WATCH}, {SLEEP, CAPT}, {SLEEP, VIDEO}, {WATCH, CAPT},
              {WATCH, SLEEP}, {CAPT, SLEEP}, {CAPT, WATCH}, {VIDEO, SLEEP}}))
          fail("state change not in the table", {st_1, state}, 0);
        if (st_1[1] && !state[1] && in_frame_1)
          fail("ISP power request dropped inside a frame", 1, 0);
      end
      if (vi_1[1] && !vi[1] && in_frame_1) begin // ISP disconnected inside a frame
        if (srst_1) n_escape++;                  // soft reset by the host
        else if (st_2[1] && !st_1[1] && fs_2 && !in_frame_2) begin      // started in the last clock
          n_first++;
          fail("frame cut that started in the clock of the state change", 1, 0);
        end
        else fail("ISP outputs disconnected inside a frame", 1, 0);
      end
      if (vi_1[5] && !vi[5] && in_frame_1) fail("ISP power removed inside a frame", 1, 0);
      if (st_1 inside {WATCH, CAPT} && state inside {WATCH, CAPT} && vo_1[5] && !vo[5])
        fail("OTU power removed between WATCH and CAPTURE", 1, 0);
      if (vo[0] && vi[0]) off_n <= off_n + 1; else off_n <= 0;
      if (off_n == 2 && !(vo[0] && vi[0])) n_min_off++;
      if (off_n == 1 && !(vo[0] && vi[0])) fail("both domains off for only one clock", 1, 2);
      if (!vo_1[5] && !vi_1[5] && vo[5] && vi[5]) n_both++;
      in_frame   <= (!vi[1] || srst) ? 1'b0 : fs ? 1'b1 : sd ? 1'b0 : in_frame;
      in_frame_1 <= in_frame; in_frame_2 <= in_frame_1;
      srst_1 <= srst; fs_1 <= fs; fs_2 <= fs_1;
      st_1 <= state; st_2 <= st_1; vo_1 <= vo; vi_1 <= vi;
    end

  // ---------------------------------------------------------------- driver
  // One clock; pulses set before the call last exactly this clock.
  task automatic tick();
    @(posedge clk);
    #2000 {srst, fs, mot, sd} = '0;
  endtask
  task automatic see(input string name, input logic [1:0] s, input int lo, input int li);
    chk({name, " {state, OTU, ISP}"}, {state, vo, vi}, {s, V[lo], V[li]});
  endtask
  task automatic step(input string name, input logic [1:0] s, input int lo, input int li);
    tick();
    see(name, s, lo, li);
  endtask
  task automatic goto_sleep();
    {awake, irqen, fstream} = '0; per = '0; irq = 1'b0; dvfs = 1'b1; vdd = 1'b1; cap = 1'b1;
    fsleep = 1'b1; srst = 1'b1;
    repeat (12) tick();
    see("start in SLEEP", SLEEP, 0, 0);
  endtask
  // settings that lead from SLEEP straight to state s
  task automatic want(input logic [1:0] s);
    ov = (s != VIDEO); fstream = (s == CAPT); awake = 1'b0; irqen = 1'b0;
  endtask
  function automatic int lo(input logic [1:0] s, input int l); // level of OTU / ISP used by s
    return (s == WATCH || s == CAPT) ? l : 0;
  endfunction
  function automatic int li(input logic [1:0] s, input int l);
    return s[1] ? l : 0;
  endfunction
  task automatic goto_state(input logic [1:0] s);
    goto_sleep();
    want(s); fsleep = 1'b0;
    repeat (PW + 5) tick();
    see("start state", s, lo(s, 4), li(s, 4));
  endtask
  task automatic frame(input int len, input bit done);
    fs = 1'b1; tick();
    repeat (len - 4) tick();
    sd = done; tick();
    repeat (2) tick();
  endtask

  // ---------------------------------------------------------------- directed tests
  task automatic t_basic();
    start_test($sformatf("pair PWR_WAIT=%0d reset and every state change", PW));
    #1000 fsleep = 1'b0; ov = 1'b1; rst_n = 1'b0;
    #1 see("reset without a clock", SLEEP, 0, 0);
    started = 1'b1;
    #5000 rst_n = 1'b1; fsleep = 1'b1;
    clk_run = 1'b1;
    @(posedge clk) #2000;
    repeat (10) step("stays in SLEEP", SLEEP, 0, 0);
    // SLEEP -> s -> SLEEP
    for (int k = 1; k < 4; k++) begin
      goto_sleep();
      want(k[1:0]); fsleep = 1'b0;
      for (int c = 0; c <= PW + 6; c++)
        step("power-up", k[1:0], lo(k[1:0], up(PW, c)), li(k[1:0], up(PW, c)));
      fsleep = 1'b1;
      for (int c = 0; c <= 7; c++)
        step("power-down", SLEEP, lo(k[1:0], dn(4, c)), li(k[1:0], dn(4, c)));
    end
    // WATCH -> CAPTURE by motion: OTU stays on
    goto_state(WATCH);
    mot = 1'b1;
    for (int c = 0; c <= PW + 6; c++) step("motion", CAPT, 4, up(PW, c));
    // CAPTURE -> WATCH after 4 quiet frames, at the end of the fourth
    for (int k = 1; k <= 4; k++) begin
      fs = 1'b1; step("quiet frame", CAPT, 4, 4);
      repeat (20) step("inside the frame", CAPT, 4, 4);
      sd = 1'b1; step("stats_done", CAPT, 4, 4);
      if (k < 4) repeat (5) step("between frames", CAPT, 4, 4);
    end
    for (int c = 0; c <= 6; c++) step("back to WATCH", WATCH, 4, dn(4, c));
    // ... and motion again at every clock of the ISP power-down
    for (int g = 0; g <= 5; g++) begin
      int l;
      goto_state(WATCH);
      mot = 1'b1;
      repeat (PW + 5) tick();
      repeat (4) frame(12, 1'b1);              // last sd edge, then state change, then 1 clock
      see("ISP going down", WATCH, 4, 3);
      for (int c = 2; c <= 1 + g; c++) step("ISP going down", WATCH, 4, dn(4, c));
      mot = 1'b1;
      l = dn(4, g + 2);                         // req returns one clock after motion
      step("motion again", CAPT, 4, l);
      for (int c = 1; c <= PW + 5; c++) begin
        int e;
        case (l)
          2: e = (c == 1) ? 3 : 4;
          1: e = up(PW, c + 1);
          default: e = up(PW, c);
        endcase
        step("ISP up again", CAPT, 4, e);
      end
    end
  endtask

  task automatic t_force_sleep();
    logic [1:0] s;
    start_test($sformatf("pair PWR_WAIT=%0d force_sleep at every clock of a power-up", PW));
    for (int k = 1; k < 4; k++) begin
      s = k[1:0];
      for (int d = 0; d <= PW + 6; d++) begin
        int l;
        goto_sleep();
        want(s); fsleep = 1'b0;
        for (int c = 0; c < d; c++) step("up", s, lo(s, up(PW, c)), li(s, up(PW, c)));
        fsleep = 1'b1;
        // d = 0: nothing starts. Otherwise the request is still 1 at this edge.
        l = (d == 0) ? 0 : up(PW, d);
        for (int c = 0; c <= 6; c++) step("force_sleep", SLEEP, lo(s, dn(l, c)), li(s, dn(l, c)));
        fsleep = 1'b0;
        for (int c = 0; c <= PW + 3; c++) step("up again", s, lo(s, up(PW, c)), li(s, up(PW, c)));
      end
    end
    // ISP power-up after motion, OTU already on
    for (int d = 1; d <= PW + 6; d++) begin
      goto_state(WATCH);
      mot = 1'b1;
      for (int c = 0; c < d; c++) step("ISP up", CAPT, 4, up(PW, c));
      fsleep = 1'b1;
      for (int c = 0; c <= 6; c++) step("force_sleep", SLEEP, dn(4, c), dn(up(PW, d), c));
    end
  endtask

  task automatic t_wake_while_off();
    logic [1:0] s, n;
    int leave;
    start_test($sformatf("pair PWR_WAIT=%0d wake-up requested while switching off", PW));
    for (int k = 1; k < 4; k++) for (int j = 1; j < 4; j++) for (int g = 0; g <= 8; g++) begin
      s = k[1:0]; n = j[1:0];
      goto_state(s);
      fsleep = 1'b1;
      // edge 1: SLEEP, edge 5: both off, so edge 6 is the first that may leave SLEEP
      leave = (g + 2 > 6) ? g + 2 : 6;
      for (int e = 1; e <= leave + PW + 4; e++) begin
        if (e == g + 2) begin want(n); fsleep = 1'b0; end
        tick();
        if (e < leave) see("still SLEEP", SLEEP, lo(s, dn(4, e - 1)), li(s, dn(4, e - 1)));
        else see("new state", n, lo(n, up(PW, e - leave)), li(n, up(PW, e - leave)));
      end
    end
    // wake_irq before both domains are off is lost, a second edge wakes
    for (int g = 0; g <= 6; g++) begin
      goto_state(WATCH);
      irqen = 1'b1;
      frame(10, 1'b0); frame(10, 1'b0);
      fs = 1'b1; step("third frame", SLEEP, 4, 0); // edge 0
      for (int e = 1; e <= 20; e++) begin
        if (e == g + 1) irq = 1'b1;             // counts at edge g + 3, off is seen at edge 5
        if (e == 15) irq = 1'b0;
        tick();
        if (g + 3 >= 5 && e >= g + 3) see("woken by wake_irq", WATCH, up(PW, e - g - 3), 0);
        else see("wake_irq lost or not yet seen", SLEEP, dn(4, e), 0);
      end
      if (g + 3 < 5) begin
        irq = 1'b1;
        step("second edge", SLEEP, 0, 0); step("second edge", SLEEP, 0, 0);
        step("second edge", WATCH, 0, 0);
      end
    end
  endtask

  task automatic t_soft();
    logic [1:0] s;
    start_test($sformatf("pair PWR_WAIT=%0d soft reset while running, host escape", PW));
    for (int k = 1; k < 4; k++) begin
      s = k[1:0];
      goto_state(s);
      repeat (3) begin
        srst = 1'b1;
        step("soft reset 1", s, lo(s, 2), li(s, 2));
        step("soft reset 2", s, lo(s, 3), li(s, 3));
        repeat (4) step("soft reset 3", s, lo(s, 4), li(s, 4));
      end
      // together with force_sleep
      fsleep = 1'b1; srst = 1'b1;
      step("soft reset and force_sleep 1", SLEEP, lo(s, 2), li(s, 2));
      step("soft reset and force_sleep 2", SLEEP, lo(s, 1), li(s, 1));
      repeat (3) step("soft reset and force_sleep 3", SLEEP, 0, 0);
    end
    for (int k = 2; k < 4; k++) for (int late = 0; late < 2; late++) begin
      s = k[1:0];
      goto_state(s);                            // video stops inside a frame
      fs = 1'b1; tick();
      repeat (50) step("frame open", s, lo(s, 4), li(s, 4));
      if (late) begin
        fsleep = 1'b1;
        repeat (200) step("force_sleep waits for the frame", s, lo(s, 4), li(s, 4));
      end
      fsleep = 1'b1; srst = 1'b1;               // host escape: power still falls in order
      step("escape 1", s, lo(s, 2), li(s, 2));
      step("escape 2", SLEEP, lo(s, 3), li(s, 3));
      step("escape 3", SLEEP, lo(s, 2), li(s, 2));
      step("escape 4", SLEEP, lo(s, 1), li(s, 1));
      repeat (4) step("escape 5", SLEEP, 0, 0);
    end
    // soft reset together with motion, and in SLEEP while switching off
    goto_state(WATCH);
    mot = 1'b1; srst = 1'b1;
    step("motion and soft reset", CAPT, 2, 0);
    step("motion and soft reset", CAPT, 3, 1);
    for (int c = 2; c <= PW + 4; c++) step("motion and soft reset", CAPT, 4, up(PW, c));
  endtask

  task automatic t_frames();
    logic [1:0] s;
    start_test($sformatf("pair PWR_WAIT=%0d force_sleep inside and at the edge of a frame", PW));
    for (int k = 2; k < 4; k++) begin
      s = k[1:0];
      for (int d = 1; d <= 12; d++) begin       // force_sleep d clocks after frame_start
        goto_state(s);
        fs = 1'b1; tick();
        for (int c = 1; c <= 15; c++) begin
          if (c == d) fsleep = 1'b1;
          step("inside the frame", s, lo(s, 4), li(s, 4));
        end
        sd = 1'b1; step("stats_done", s, lo(s, 4), li(s, 4));
        for (int c = 0; c <= 6; c++) step("after the frame", SLEEP, lo(s, dn(4, c)), li(s, dn(4, c)));
      end
      // frame_start in the clock in which the state could leave: the frame is still completed
      goto_state(s);
      fsleep = 1'b1; fs = 1'b1;
      step("frame_start in the last clock", s, lo(s, 4), li(s, 4));
      repeat (20) step("that frame is processed", s, lo(s, 4), li(s, 4));
      sd = 1'b1; step("its stats_done", s, lo(s, 4), li(s, 4));
      for (int c = 0; c <= 6; c++) step("after that frame", SLEEP, lo(s, dn(4, c)), li(s, dn(4, c)));
    end
  endtask

  task automatic t_patrol();
    static int per_tab [0:3] = '{0, 1, 2, 31};
    static int len_tab [0:3] = '{5, 8, 12, 128};       // clocks in SLEEP: 4 is too short, power-down needs 5
    start_test($sformatf("pair PWR_WAIT=%0d patrol loops", PW));
    for (int k = 0; k < 4; k++) begin
      goto_state(WATCH);
      per = per_tab[k][4:0]; awake = 1'b1;
      for (int loop = 0; loop < 6; loop++) begin
        fs = 1'b1; step("frame 1", WATCH, 4, 0);
        repeat (15) step("frame 1", WATCH, 4, 0);
        fs = 1'b1; step("frame 2", WATCH, 4, 0);
        repeat (15) step("frame 2", WATCH, 4, 0);
        if (loop == 3) begin                    // motion: capture, 4 quiet frames, watch again
          mot = 1'b1;
          for (int c = 0; c <= PW + 4; c++) step("motion", CAPT, 4, up(PW, c));
          repeat (3) frame(20, 1'b1);
          fs = 1'b1; tick(); repeat (10) tick();
          sd = 1'b1; step("last quiet frame", CAPT, 4, 4);
          for (int c = 0; c <= 5; c++) step("ISP off again", WATCH, 4, dn(4, c));
          frame(20, 1'b0); frame(20, 1'b0);
        end
        fs = 1'b1;                              // third frame_start: sleep
        for (int c = 0; c < len_tab[k]; c++) step("sleep", SLEEP, dn(4, c), 0);
        for (int c = 0; c <= PW + 4; c++) begin
          fs = (c == 2);                        // OTU not ready: does not count (PWR_WAIT = 1: also)
          step("watch again", WATCH, up(PW, c), 0);
        end
      end
    end
  endtask

  // Behaviour that follows the specs but deserves a look; exact values, also printed.
  task automatic t_review();
    start_test($sformatf("pair PWR_WAIT=%0d behaviour for review", PW));
    goto_sleep();
    want(CAPT); fsleep = 1'b0;
    step("SLEEP to CAPTURE", CAPT, 0, 0);
    chk("cur_vid one clock earlier", vid, 2'd0);
    step("SLEEP to CAPTURE", CAPT, 1, 1);
    chk("cur_vid rises in the clock of both pwr_en", vid, 2'd3);
    $display("INFO  review: SLEEP to CAPTURE closes both power switches in the clock in which cur_vid rises from 0 to 3");
    // soft reset in WATCH after two frames: the watch period starts again with three frames
    goto_state(WATCH);
    awake = 1'b1; per = 5'd31;
    fs = 1'b1; tick(); repeat (15) tick();
    fs = 1'b1; tick(); repeat (5) tick();
    srst = 1'b1; tick(); repeat (9) tick();
    see("after soft reset", WATCH, 4, 0);
    fs = 1'b1; step("first frame after soft reset", WATCH, 4, 0);
    repeat (5) step("between frames", WATCH, 4, 0);
    fs = 1'b1; step("second frame after soft reset", WATCH, 4, 0);
    repeat (5) step("between frames", WATCH, 4, 0);
    fs = 1'b1; step("third frame after soft reset", SLEEP, 4, 0);
  endtask

  // ---------------------------------------------------------------- random traffic
  int  fmin, fmax, to_fs = 20, to_sd = 0;
  bit  spu = 1'b0, stuck = 1'b0;                // SPU inside a frame; video stopped inside a frame
  int  asleep_req = 0;                          // clocks since force_sleep = 1 without obstacle
  int  n_soft = 0, n_frames = 0;
  task automatic t_random(input int n);
    start_test($sformatf("pair PWR_WAIT=%0d random traffic", PW));
    goto_sleep();
    for (int k = 0; k < n; k++) begin
      // settings: at most a few changes per frame
      if ($urandom_range(0, fmax) == 0) fsleep = ($urandom_range(0, 2) == 0);
      if ($urandom_range(0, 99) == 0) fsleep = ~fsleep;
      if ($urandom_range(0, 4 * fmin) == 0) ov      = ($urandom_range(0, 3) != 0);
      if ($urandom_range(0, 4 * fmin) == 0) fstream = ($urandom_range(0, 3) == 0);
      if ($urandom_range(0, 4 * fmin) == 0) awake   = $urandom_range(0, 1);
      if ($urandom_range(0, 4 * fmin) == 0) irqen   = $urandom_range(0, 1);
      if ($urandom_range(0, 4 * fmin) == 0) per     = ($urandom_range(0, 1)) ? 0 : $urandom_range(0, 31);
      if ($urandom_range(0, 9 * fmin) == 0) begin dvfs = $urandom_range(0, 1); sel = $urandom_range(0, 3); end
      if ($urandom_range(0, 200) == 0) cap = ($urandom_range(0, 3) != 0);
      if ($urandom_range(0, 50) == 0)  vdd = $urandom_range(0, 1);
      if ($urandom_range(0, 15) == 0)  irq = ~irq;
      // video: frames without end marker sometimes; stats_done always before the next frame_start
      if (to_fs == 0 && !stuck) begin
        fs = 1'b1; n_frames++;
        to_fs = $urandom_range(fmin, fmax);
        spu   = vi[1];
        to_sd = $urandom_range(3, to_fs - 3);
        stuck = vi[1] && ($urandom_range(0, 30) == 0);
      end else if (to_fs != 0) to_fs--;
      if (spu && !fs) begin
        if (!vi[1]) spu = 1'b0;                 // reset or off: the frame is lost
        else if (to_sd != 0) to_sd--;
        else if (!stuck) begin sd = 1'b1; spu = 1'b0; end
      end
      mot = vo[1] && ($urandom_range(0, 2 * fmax) == 0);
      // soft reset: rare, or the escape from a stuck frame
      if ($urandom_range(0, 5 * fmax) == 0) srst = 1'b1;
      if (stuck && fsleep && $urandom_range(0, 60) == 0) srst = 1'b1;
      if (stuck && $urandom_range(0, 6 * fmax) == 0) begin fsleep = 1'b1; srst = 1'b1; end
      if (srst) begin spu = 1'b0; stuck = 1'b0; n_soft++; end
      if (stuck && !vi[1]) stuck = 1'b0;
      asleep_req = (fsleep && !stuck) ? asleep_req + 1 : 0;
      tick();
      if (asleep_req > fmax + 10) chk("force_sleep switches everything off", {state, vo, vi}, {SLEEP, V_OFF, V_OFF});
      if ($urandom_range(0, 4999) == 0) begin
        rst_n = 1'b0; #1 see("reset", SLEEP, 0, 0);
        #1999 rst_n = 1'b1; spu = 1'b0; stuck = 1'b0;
      end
    end
  endtask

  task automatic run();
    if (PW == 1) begin fmin = 12; fmax = 40; end else begin fmin = 60; fmax = 200; end
    t_basic();
    t_force_sleep();
    t_wake_while_off();
    t_soft();
    t_frames();
    t_patrol();
    t_review();
    t_random(300_000);
    for (int k = 0; k < 16; k++)
      if (k[3:0] inside {4'b0001, 4'b0010, 4'b0011, 4'b0110, 4'b0100, 4'b1000, 4'b1001, 4'b1100})
        chk($sformatf("state change %0d to %0d seen", k / 4, k % 4), n_tr[k / 4][k % 4] >= 10, 1);
    chk("host escapes seen", n_escape >= 10, 1);
    $display("INFO  pair: %0d frames, %0d soft resets in random traffic, %0d escapes inside a frame", n_frames, n_soft, n_escape);
    $display("INFO  pair: %0d frames lost because frame_start came in the clock of the state change", n_first);
    $display("INFO  pair: power off for only 2 clocks %0d times; both switches closed in one clock %0d times", n_min_off, n_both);
    #1000 clk_run = 1'b0;
    started = 1'b0;
  endtask
endmodule

// ================================================================== top
module tb_pmu_pwr_seq;
  import tb_pkg::*;
  localparam longint TIMEOUT = 64'd200_000_000_000;    // 20 M clocks

  unit_env #(1)  u1  ();
  unit_env #(5)  u5  ();
  unit_env #(15) u15 ();
  pair_env #(1)  p1  ();
  pair_env #(15) p15 ();

  string set_name = "";
  bit    finished = 1'b0;
  int    seed;

  task automatic finish_now();
    if (!finished) begin
      finished = 1'b1;
      $display("INFO  set=%s checks=%0d errors=%0d", set_name, checks, errors);
      if (errors == 0) $display("TEST PASSED");
      else             $display("TEST FAILED (%0d errors)", errors);
      $finish;
    end
  endtask

  initial begin
    if (!$value$plusargs("SET=%s", set_name) || !(set_name inside {"min", "max"})) begin
      errors++;
      $display("ERROR use +SET=min or +SET=max");
      finish_now();
    end else begin
      if (!$value$plusargs("SEED=%d", seed)) seed = 1;
      void'($urandom(seed));
      if ($test$plusargs("VCD")) begin
        $dumpfile({"pmu_pwr_seq_", set_name, ".vcd"});
        $dumpvars(0, tb_pmu_pwr_seq);
      end
      $display("INFO  set=%s seed=%0d", set_name, seed);
      if (set_name == "min") begin u1.run();  u5.run(); p1.run();  end
      else                   begin u15.run(); u5.run(); p15.run(); end
      finish_now();
    end
  end

  initial begin
    #(TIMEOUT);
    errors++;
    $display("ERROR watchdog: the test did not end");
    finish_now();
  end
  initial begin
    wait (errors >= MAX_ERR);
    $display("ERROR too many errors, stopped early");
    finish_now();
  end
endmodule
