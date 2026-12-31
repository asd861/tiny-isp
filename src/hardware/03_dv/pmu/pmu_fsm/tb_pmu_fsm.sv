// Self-checking unit testbench for `pmu_fsm`.
// Every expected value comes from 00_spec/pmu/pmu_fsm/pmu_fsm.md.
//
//   +SET=min  watch period 0, power sequencer in the minimum time, vdd_ready at once, short frames
//   +SET=max  watch period 31, slow random power sequencer, late vdd_ready, long frames
//   +SEED=n   other random traffic
//   +VCD      write waves to pmu_fsm_<set>.vcd
//
// Three instances of the DUT:
//   dut      WATCH_SCALE_W = 3, VDD_SETTLE_W = 3, QUIET_FRAMES = 5: all tests
//   dut_alt  2, 2, 31 (smallest allowed counters, most frames): same inputs, model and properties
//   dut_def  default parameters (not overridden), own clock and inputs: real timer lengths
//
// Three layers of checking:
//   1. Directed checks (chk): literal values at literal clock numbers, no use of the model.
//   2. pmu_ref, a reference model, compared with every output 1 ns after each clk edge and
//      0.5 ns before the next one.
//   3. pmu_props: properties that hold for any input.
//
// Synchronous inputs change 2 ns after a rising clk edge, the three pins at any time except
// exactly at an edge, so the simulation has no races.

`timescale 1ps/1ps

package tb_pkg;
  localparam int T         = 10_000;            // clk period in ps
  localparam int MAX_PRINT = 60;
  localparam int MAX_ERR   = 5000;              // stop early, the DUT is broken
  int    errors = 0;
  int    checks = 0;
  string test_name = "init";
  bit    started = 1'b0;                        // set at the first reset

  function automatic void fail(input string name, input logic [31:0] act, input logic [31:0] exp);
    errors++;
    if (errors <= MAX_PRINT)
      $display("ERROR t=%0t [%s] %s expected=%h actual=%h", $time, test_name, name, exp, act);
    if (errors == MAX_PRINT) $display("ERROR more errors are counted but not printed");
  endfunction

  function automatic void chk(input string name, input logic [31:0] act, input logic [31:0] exp);
    checks++;
    if (act !== exp) fail(name, act, exp);
  endfunction
endpackage

// ------------------------------------------------------------------ reference model (spec 6, 7)
module pmu_ref #(parameter int W = 20, parameter int S = 8, parameter int Q = 16) (
  input  logic clk, rst_n, cfg_ov_mode, cfg_force_sleep, cfg_force_stream, cfg_auto_wake_en,
               cfg_wake_irq_en,
  input  logic [4:0] cfg_watch_period_cfg,
  input  logic cfg_dvfs_auto_en,
  input  logic [1:0] cfg_force_opp_sel,
  input  logic soft_rst_pulse, frame_start, motion_hit, stats_done, vdd_ready, cap_energy_ok,
               wake_irq, otu_on, isp_on, otu_off, isp_off,
  output logic otu_req, isp_req,
  output logic [1:0] cur_state, cur_vid, cur_opp,
  output logic vdd_ready_sync, cap_ok_sync
);
  typedef enum logic [1:0] {SLEEP = 2'd0, WATCH = 2'd1, CAPTURE = 2'd2, VIDEO = 2'd3} st_t;
  st_t        st;
  int         timer, frames, settle, vid, opp;
  bit         busy;
  logic [1:0] vdd_h, cap_h;                     // [0] is the first flop
  logic [2:0] irq_h;

  int  target, limit;
  bit  patrol, timer_done, wake, quiet;
  st_t nxt;

  always_comb begin
    // section 6.1
    patrol     = cfg_auto_wake_en || cfg_wake_irq_en;
    limit      = (int'(cfg_watch_period_cfg) + 1) * (1 << W) - 1;
    timer_done = timer >= limit;
    wake       = (cfg_auto_wake_en && timer_done) || (cfg_wake_irq_en && irq_h[2:1] == 2'b01);
    quiet      = frames >= Q;
    // section 6.2
    nxt = st;
    case (st)
      SLEEP:
        if (cfg_force_sleep || !(otu_off && isp_off)) nxt = SLEEP;
        else if (!cfg_ov_mode)                        nxt = VIDEO;
        else if (cfg_force_stream)                    nxt = CAPTURE;
        else if (!patrol || wake)                     nxt = WATCH;
      WATCH:
        if (cfg_force_sleep)                                         nxt = SLEEP;
        else if (cfg_force_stream || motion_hit)                     nxt = CAPTURE;
        else if (patrol && frame_start && otu_on && frames >= 2)     nxt = SLEEP;
      CAPTURE:
        if (cfg_force_sleep && !busy && !frame_start)                nxt = SLEEP;
        else if (!cfg_force_stream && !motion_hit && quiet && !busy && !frame_start) nxt = WATCH;
      VIDEO:
        if (cfg_force_sleep && !busy && !frame_start)                nxt = SLEEP;
    endcase
    // section 7
    if (!cfg_dvfs_auto_en) target = int'(cfg_force_opp_sel);
    else case (st)
      SLEEP:   target = 0;
      WATCH:   target = 1;
      default: target = 3;
    endcase
    if (!cap_h[1] && target > 1) target = 1;
  end

  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      st <= SLEEP; timer <= 0; frames <= 0; settle <= 0; vid <= 0; opp <= 0; busy <= 1'b0;
      vdd_h <= '0; cap_h <= '0; irq_h <= '0;
    end else begin
      st    <= nxt;
      vdd_h <= {vdd_h[0], vdd_ready};
      cap_h <= {cap_h[0], cap_energy_ok};
      irq_h <= {irq_h[1:0], wake_irq};

      if (st == SLEEP && !cfg_force_sleep && cfg_ov_mode && cfg_auto_wake_en) begin
        if (!timer_done) timer <= timer + 1;
      end else timer <= 0;

      if (nxt != st || motion_hit || !otu_on)         frames <= 0;
      else if (frame_start && frames < 31)            frames <= frames + 1;

      if (!isp_on || soft_rst_pulse) busy <= 1'b0;
      else if (frame_start)          busy <= 1'b1;
      else if (stats_done)           busy <= 1'b0;

      if (target < opp)                begin opp <= target; settle <= 0; end
      else if (target == opp)          begin vid <= opp;    settle <= 0; end
      else if (vid != target)          begin vid <= target; settle <= 0; end
      else if (settle < (1 << S) - 1)  settle <= settle + 1;
      else if (vdd_h[1])               begin opp <= target; settle <= 0; end
    end

  assign cur_state = st;
  assign cur_vid   = 2'(vid);
  assign cur_opp   = 2'(opp);
  assign vdd_ready_sync = vdd_h[1];
  assign cap_ok_sync    = cap_h[1];
  assign otu_req = (st == WATCH) || (st == CAPTURE);
  assign isp_req = (st == CAPTURE) || (st == VIDEO);
endmodule

// ------------------------------------------------------------------ properties, any input
module pmu_props import tb_pkg::*; #(parameter int S = 8, parameter string NAME = "") (
  input logic clk, rst_n, cfg_force_sleep, otu_on, isp_on, otu_off, isp_off, otu_req, isp_req,
  input logic [1:0] cur_state, cur_vid, cur_opp,
  input logic vdd_ready_sync, cap_ok_sync,
  input logic [9:0] act_all, mod_all,
  input bit   bound_on,                         // frames complete, so force_sleep must succeed
  input int   bound                             // within this many clocks
);
  // compare with the model, twice per clock
  always @(posedge clk) begin
    #1000 if (started) chk({NAME, " model {state,vid,opp,vdd,cap,otu_req,isp_req}"}, act_all, mod_all);
    #(T - 1500)
    if (started) chk({NAME, " model (end of clock)"}, act_all, mod_all);
  end

  longint last_event = 0;
  always @(posedge clk or negedge rst_n) last_event = $time;
  always @(act_all) if (started) begin
    checks++;
    if ($time - last_event > 100) fail({NAME, " output changed away from clk edge or reset"}, act_all, mod_all);
  end

  // values held before this edge; vid_age counts the edges at which cur_vid was seen unchanged
  int         vid_age = 0, fs_age = 0, n_clk = 0;
  logic [1:0] vid_p;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin vid_age <= 0; fs_age <= 0; n_clk <= 0; vid_p <= 2'd0; end
    else begin
      vid_p   <= cur_vid;
      vid_age <= (cur_vid === vid_p) ? vid_age + 1 : 1;
      fs_age  <= (cfg_force_sleep && cur_state !== 2'd0 && bound_on) ? fs_age + 1 : 0;
      if (n_clk < 2) n_clk <= n_clk + 1;
      if (fs_age > bound) fail({NAME, " property: SLEEP not reached after force_sleep"}, fs_age, bound);
    end

  default clocking cb @(posedge clk); endclocking
  default disable iff (!rst_n || !started || n_clk < 2);
  a_known: assert property (!$isunknown(act_all))
           else fail({NAME, " property: an output is X"}, act_all, mod_all);
  a_order: assert property (cur_vid >= cur_opp)
           else fail({NAME, " property: cur_vid below cur_opp"}, cur_vid, cur_opp);
  a_rise:  assert property (cur_opp > $past(cur_opp) |->
                            $past(vdd_ready_sync) && $past(cur_vid) == cur_opp && $stable(cur_vid)
                            && $past(vid_age) >= (1 << S) - 1)
           else fail({NAME, " property: cur_opp rose without vdd_ready_sync or settle time"}, vid_age, 1 << S);
  a_one:   assert property ($stable(cur_vid) || $stable(cur_opp))
           else fail({NAME, " property: cur_vid and cur_opp changed in one clock"}, act_all, mod_all);
  a_leave: assert property ($past(cur_state) == 2'd0 && cur_state != 2'd0 |->
                            $past(otu_off && isp_off && !cfg_force_sleep))
           else fail({NAME, " property: left SLEEP with a domain not off or with force_sleep"}, act_all, mod_all);
  a_legal: assert property (!$stable(cur_state) |->
                            {$past(cur_state), cur_state} inside {4'b00_01, 4'b00_10, 4'b00_11,
                            4'b01_10, 4'b01_00, 4'b10_00, 4'b10_01, 4'b11_00})
           else fail({NAME, " property: transition not in the table"}, act_all, mod_all);
  a_req:   assert property ({otu_req, isp_req} == {cur_state inside {2'd1, 2'd2}, cur_state[1]})
           else fail({NAME, " property: power requests do not match cur_state"}, act_all, mod_all);
endmodule

// ------------------------------------------------------------------ one domain of pmu_pwr_seq
// off only when completely off, on only when ready. Reacts to req at the next edge or later;
// a request withdrawn half way powers down again before anything else.
module pwr_dom (
  input  logic clk, rst_n, req,
  input  int   dly_min, dly_max,
  output logic on, off
);
  typedef enum {OFF, UP, ON, DOWN} st_t;
  st_t st;
  int  cnt;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin st <= OFF; cnt <= 0; end
    else if (cnt != 0 && !(st == UP && !req)) cnt <= cnt - 1;
    else begin
      cnt <= $urandom_range(dly_min, dly_max);
      case (st)
        OFF:  if (req) st <= UP;    else cnt <= 0;
        UP:   st <= req ? ON : DOWN;
        ON:   if (!req) st <= DOWN; else cnt <= 0;
        DOWN: st <= OFF;
      endcase
    end
  assign on  = (st == ON);
  assign off = (st == OFF);
endmodule

// ------------------------------------------------------------------ testbench
module tb_pmu_fsm;
  import tb_pkg::*;

  localparam int W = 3, S = 3, Q = 5;           // main DUT
  localparam int STEP = 8;                      // clocks per period step (2^W)
  localparam int SET_CLKS = 8;                  // settle clocks (2^S)
  localparam longint TIMEOUT = 64'd600_000_000_000;  // 600 ms = 60 M clocks

  // ---------------------------------------------------------------- signals
  typedef struct {                              // synchronous inputs and pins
    logic ov, fsleep, fstream, awake, irqen;
    logic [4:0] per;
    logic dvfs;
    logic [1:0] sel;
    logic srst, fs, mot, sd, vdd, cap, irq;
  } in_t;
  localparam in_t IN0 = '{per: '0, sel: '0, default: 1'b0};
  in_t  i = IN0, d = IN0;                       // main and default instance

  logic clk = 1'b0, rst_n = 1'b1;
  bit   clk_en = 1'b0;
  bit   manual = 1'b1;                          // 1: the test drives on/off itself
  logic m_otu_on = 1'b0, m_isp_on = 1'b0, m_otu_off = 1'b1, m_isp_off = 1'b1;
  wire  s_otu_on, s_isp_on, s_otu_off, s_isp_off;
  wire  otu_on  = manual ? m_otu_on  : s_otu_on;
  wire  isp_on  = manual ? m_isp_on  : s_isp_on;
  wire  otu_off = manual ? m_otu_off : s_otu_off;
  wire  isp_off = manual ? m_isp_off : s_isp_off;
  wire       otu_req, isp_req, vdd_s, cap_s;
  wire [1:0] state, vid, opp;

`define PMU_IN(x) .cfg_ov_mode(x.ov), .cfg_force_sleep(x.fsleep), .cfg_force_stream(x.fstream), \
    .cfg_auto_wake_en(x.awake), .cfg_wake_irq_en(x.irqen), .cfg_watch_period_cfg(x.per), \
    .cfg_dvfs_auto_en(x.dvfs), .cfg_force_opp_sel(x.sel), .soft_rst_pulse(x.srst), \
    .frame_start(x.fs), .motion_hit(x.mot), .stats_done(x.sd), .vdd_ready(x.vdd), \
    .cap_energy_ok(x.cap), .wake_irq(x.irq)
`define PMU_ON .otu_on(otu_on), .isp_on(isp_on), .otu_off(otu_off), .isp_off(isp_off)
`define PMU_OUT(b) .cur_state(b[9:8]), .cur_vid(b[7:6]), .cur_opp(b[5:4]), .vdd_ready_sync(b[3]), \
    .cap_ok_sync(b[2]), .otu_req(b[1]), .isp_req(b[0])

  wire [9:0] act, mod, alt_act, alt_mod, def_act, def_mod;
  assign {state, vid, opp, vdd_s, cap_s, otu_req, isp_req} = act;

  pmu_fsm #(.WATCH_SCALE_W(W), .VDD_SETTLE_W(S), .QUIET_FRAMES(Q)) dut
    (.clk(clk), .rst_n(rst_n), `PMU_IN(i), `PMU_ON, `PMU_OUT(act));
  pmu_ref #(W, S, Q) u_ref (.clk(clk), .rst_n(rst_n), `PMU_IN(i), `PMU_ON, `PMU_OUT(mod));

  pmu_fsm #(.WATCH_SCALE_W(2), .VDD_SETTLE_W(2), .QUIET_FRAMES(31)) dut_alt
    (.clk(clk), .rst_n(rst_n), `PMU_IN(i), `PMU_ON, `PMU_OUT(alt_act));
  pmu_ref #(2, 2, 31) u_ref_alt (.clk(clk), .rst_n(rst_n), `PMU_IN(i), `PMU_ON, `PMU_OUT(alt_mod));

  bit bound_on = 1'b0;
  int bound = 0;
`define PROPS(a, m) .act_all(a), .mod_all(m), .cur_state(a[9:8]), .cur_vid(a[7:6]), .cur_opp(a[5:4]), \
    .vdd_ready_sync(a[3]), .cap_ok_sync(a[2]), .otu_req(a[1]), .isp_req(a[0])
  pmu_props #(S, "main") p_main (.clk(clk), .rst_n(rst_n), .cfg_force_sleep(i.fsleep), `PMU_ON,
    .bound_on(bound_on), .bound(bound), `PROPS(act, mod));
  pmu_props #(2, "alt") p_alt (.clk(clk), .rst_n(rst_n), .cfg_force_sleep(i.fsleep), `PMU_ON,
    .bound_on(bound_on), .bound(bound), `PROPS(alt_act, alt_mod));

  // Default parameters: own clock, model clock stops for the 2^25 clock run.
  logic d_clk = 1'b0, d_rst_n = 1'b1;
  bit   d_en = 1'b0, d_model = 1'b1;
  logic d_otu_on = 1'b0, d_isp_on = 1'b0, d_off = 1'b1;
  wire  dm_clk = d_clk & d_model;
  pmu_fsm dut_def (.clk(d_clk), .rst_n(d_rst_n), `PMU_IN(d), .otu_on(d_otu_on), .isp_on(d_isp_on),
    .otu_off(d_off), .isp_off(d_off), `PMU_OUT(def_act));
  pmu_ref u_ref_def (.clk(dm_clk), .rst_n(d_rst_n), `PMU_IN(d), .otu_on(d_otu_on),
    .isp_on(d_isp_on), .otu_off(d_off), .isp_off(d_off), `PMU_OUT(def_mod));
  always @(posedge dm_clk) #1000 if (started) chk("default instance: model", def_act, def_mod);

  always #(T / 2) if (clk_en) clk = ~clk;
  always #(T / 2) if (d_en) d_clk = ~d_clk;

  int dly_min = 0, dly_max = 0;
  pwr_dom u_otu (.clk(clk), .rst_n(rst_n), .req(otu_req), .dly_min(dly_min), .dly_max(dly_max),
                 .on(s_otu_on), .off(s_otu_off));
  pwr_dom u_isp (.clk(clk), .rst_n(rst_n), .req(isp_req), .dly_min(dly_min), .dly_max(dly_max),
                 .on(s_isp_on), .off(s_isp_off));

  // ---------------------------------------------------------------- bookkeeping
  bit         is_max = 1'b0, finished = 1'b0;
  string      set_name = "";
  logic [4:0] P;                                // watch period of the set
  int         N;                                // sleep clocks of the set: (P + 1) * 2^W

  int   edge_n = 0;                             // number of clk edges so far
  int   n_tr [0:3][0:3] = '{default: 0};        // transitions seen
  int   n_up [0:3][0:3] = '{default: 0};        // speed level changes seen
  logic [1:0] st_p = '0, opp_p = '0;
  always @(posedge clk) begin
    edge_n++;
    if (started && rst_n) begin n_tr[st_p][state]++; n_up[opp_p][opp]++; end
    st_p = state; opp_p = opp;
  end

  task automatic start_test(input string name);
    test_name = name;
    $display("INFO  t=%0t test: %s", $time, name);
  endtask

  // Go n edges on; ends 2 ns after an edge, when the synchronous inputs may change.
  task automatic tick(input int n = 1);
    repeat (n) @(posedge clk);
    #2000;
  endtask

  task automatic exp_st(input string what, input logic [1:0] s);
    chk({what, ": cur_state"}, state, s);
    chk({what, ": {otu_req,isp_req}"}, {otu_req, isp_req},
        (s == 2'd0) ? 2'b00 : (s == 2'd1) ? 2'b10 : (s == 2'd2) ? 2'b11 : 2'b01);
  endtask

  // The state must hold for n - 1 edges and be s after edge n.
  task automatic exp_at(input string what, input int n, input logic [1:0] s);
    logic [1:0] s0;
    s0 = state;
    for (int k = 1; k < n; k++) begin tick(); exp_st($sformatf("%s, edge %0d of %0d", what, k, n), s0); end
    tick(); exp_st($sformatf("%s, last edge %0d", what, n), s);
  endtask

  task automatic exp_hold(input string what, input int n);
    logic [1:0] s0;
    s0 = state;
    for (int k = 1; k <= n; k++) begin tick(); exp_st($sformatf("%s, hold %0d", what, k), s0); end
  endtask

  task automatic do_reset();
    #3000 rst_n = 1'b0;
    #1 chk("reset: outputs at once", act, 0);
    tick(2);
    rst_n = 1'b1;
  endtask

  // Manual on/off from here to a known state. SLEEP: force_sleep held, all other settings 0.
  task automatic go_sleep();
    logic v, c;
    v = i.vdd; c = i.cap;
    manual = 1'b1; m_isp_on = 1'b0; m_otu_on = 1'b0; m_otu_off = 1'b1; m_isp_off = 1'b1;
    i = IN0; i.vdd = v; i.cap = c; i.dvfs = 1'b1; i.per = P; i.ov = 1'b1; i.fsleep = 1'b1;
    tick(2);
    chk("go_sleep", state, 0);
  endtask

  task automatic go(input logic [1:0] s, input bit on = 1'b1);
    go_sleep();
    if (s == 2'd0) return;
    i.fsleep = 1'b0; i.ov = (s != 2'd3); i.fstream = (s == 2'd2);
    tick();
    exp_st("go: state one clock after the settings", s);
    m_otu_off = (s == 2'd3); m_isp_off = (s == 2'd1);
    m_otu_on = on && (s != 2'd3); m_isp_on = on && (s != 2'd1);
  endtask

  task automatic fs(input int n = 1);  i.fs = 1'b1;   tick(n); i.fs = 1'b0;   endtask
  task automatic sd();                 i.sd = 1'b1;   tick();  i.sd = 1'b0;   endtask
  task automatic mot();                i.mot = 1'b1;  tick();  i.mot = 1'b0;  endtask
  task automatic srst();               i.srst = 1'b1; tick();  i.srst = 1'b0; endtask

  // ---------------------------------------------------------------- reset
  task automatic t_reset_noclk();
    start_test("reset values without a clock, pins high");
    i.vdd = 1'b1; i.cap = 1'b1; i.irq = 1'b1; i.dvfs = 1'b0; i.sel = 2'd3;
    #1000 rst_n = 1'b0; d_rst_n = 1'b0; started = 1'b1;
    #10;
    chk("reset values", act, 0);
    chk("reset values, alt", alt_act, 0);
    chk("reset values, default", def_act, 0);
    #5000 rst_n = 1'b1; d_rst_n = 1'b1;
    #1000 chk("after reset, still no clock", act, 0);
    i = IN0;
    clk_en = 1'b1;
    tick(4);
  endtask

  task automatic t_reset_states();
    start_test("asynchronous reset in every state, hidden flops back to 0");
    for (int s = 0; s < 4; s++)
      for (int k = 0; k < 4; k++) begin
        i.vdd = 1'b1; i.cap = 1'b1;
        go(2'(s));
        tick(12 + k);                           // speed level reached or moving
        fs(k + 4); mot(); fs(4);
        i.irq = 1'b1; tick(3);
        do_reset();
        i.irq = 1'b0; i.fstream = 1'b0;
        // frame_cnt, frame_busy and timer must be 0: from reset, camera mode, patrol by timer
        i.fsleep = 1'b0; i.ov = 1'b1; i.awake = 1'b1; i.per = 5'd0;
        m_otu_on = 1'b0; m_isp_on = 1'b0; m_otu_off = 1'b1; m_isp_off = 1'b1;
        exp_at("first sleep after reset", STEP, 2'd1);
        m_otu_on = 1'b1;
        fs(2); exp_st("two frames after reset", 2'd1);
        fs(1); exp_st("third frame after reset", 2'd0);
      end
    // the timer stops at reset and counts from 0 afterwards
    for (int k = 1; k < N; k += (is_max ? 50 : 1)) begin
      go_sleep(); i.awake = 1'b1; i.fsleep = 1'b0; tick(k);
      #3000 rst_n = 1'b0; #3000 rst_n = 1'b1;   // no clk edge inside
      exp_at("full sleep after a reset while counting", N, 2'd1);
    end
    // A pin already high at the end of reset gives one rising edge after the synchronizer.
    go_sleep(); i.irqen = 1'b1; i.fsleep = 1'b0; i.irq = 1'b1;
    do_reset();
    exp_at("wake_irq high at the end of reset", 3, 2'd1);
    // frame_busy after reset, isp_on kept high
    go(2'd3); fs(); do_reset(); m_isp_off = 1'b1; tick();
    exp_st("video again after reset", 2'd3);
    i.fsleep = 1'b1; tick(); exp_st("frame_busy cleared by reset", 2'd0);
  endtask

  // ---------------------------------------------------------------- transition table
  // Each test puts the DUT into a state with known helper values, applies one combination for
  // one clock and compares with a sum of products written from the table.
  int n_combo = 0;
  task automatic t_table_sleep();
    logic [1:0] e;
    logic fsl, ov, fst, aw, ie, tim, ir, oo, io, junk, off;
    start_test("transition table, SLEEP: all combinations");
    for (int c = 0; c < 1024; c++) begin
      {tim, fsl, ov, fst, aw, ie, ir, oo, io, junk} = 10'(c);
      go_sleep();
      m_otu_off = 1'b0;                         // blocks leaving while the timer runs
      i.fsleep = 1'b0; i.awake = tim;
      if (tim) tick(N - 1);
      i.irq = ir;
      tick(2);
      i.fsleep = fsl; i.ov = ov; i.fstream = fst; i.awake = aw; i.irqen = ie;
      m_otu_off = oo; m_isp_off = io;
      {i.mot, i.fs, i.sd, i.srst, m_otu_on, m_isp_on} = {6{junk}};
      off = oo & io & ~fsl;
      e[1] = off & (~ov | fst);
      e[0] = off & (~ov | (~fst & ((~aw & ~ie) | (aw & tim) | (ie & ir))));
      tick();
      exp_st($sformatf("SLEEP {timer_done,force_sleep,ov,stream,auto,irq_en,edge,otu_off,isp_off,junk}=%b", 10'(c)), e);
      n_combo++;
      {i.mot, i.fs, i.sd, i.srst} = 4'b0;
    end
  endtask

  task automatic t_table_watch();
    logic [1:0] e;
    logic fsl, ov, fst, aw, ie, mo, f, on, sl, junk;
    start_test("transition table, OV_WATCH_LP: all combinations");
    for (int c = 0; c < 5 * 1024; c++) begin
      {fsl, ov, fst, aw, ie, mo, f, on, sl, junk} = 10'(c);
      go(2'd1);
      if (c / 1024 != 0) fs(c / 1024);          // frame_cnt 0 to 4, patrol = 0
      i.fsleep = fsl; i.ov = ov; i.fstream = fst; i.awake = aw; i.irqen = ie; i.mot = mo; i.fs = f;
      m_otu_on = on; m_isp_on = sl; m_isp_off = ~sl; i.sd = junk; i.srst = junk; i.irq = junk;
      e[1] = ~fsl & (fst | mo);
      e[0] = ~fsl & ~fst & ~mo & ~((aw | ie) & f & on & (c / 1024 >= 2));
      tick();
      exp_st($sformatf("WATCH frames=%0d {force_sleep,ov,stream,auto,irq_en,motion,fs,otu_on,isp_on,junk}=%b", c / 1024, 10'(c)), e);
      n_combo++;
    end
  endtask

  task automatic t_table_capture();
    logic [1:0] e;
    logic fsl, ov, fst, aw, mo, f, dn, sr, on, bz;
    int fc;
    start_test("transition table, OV_CAPTURE_HP: all combinations");
    for (int k = 0; k < 5; k++) begin
      case (k)
        0: fc = 1;
        1: fc = Q - 1;
        2: fc = Q;
        3: fc = Q + 1;
        default: fc = 33;                       // a counter that wraps at 32 would show 1
      endcase
      for (int c = 0; c < 1024; c++) begin
        {fsl, ov, fst, aw, mo, f, dn, sr, on, bz} = 10'(c);
        go(2'd2);
        fs(fc);
        if (!bz) sd();
        i.fsleep = fsl; i.ov = ov; i.fstream = fst; i.awake = aw; i.irqen = aw & ov; i.mot = mo;
        i.fs = f; i.sd = dn; i.srst = sr; m_isp_on = on; m_otu_on = on;
        e[1] = ~(fsl & ~bz & ~f) & ~(~fst & ~mo & (fc >= Q) & ~bz & ~f);
        e[0] = ~(fsl & ~bz & ~f) &  (~fst & ~mo & (fc >= Q) & ~bz & ~f);
        tick();
        exp_st($sformatf("CAPTURE frames=%0d {force_sleep,ov,stream,auto,motion,fs,sd,srst,on,busy}=%b", fc, 10'(c)), e);
        n_combo++;
      end
    end
  endtask

  task automatic t_table_video();
    logic fsl, ov, fst, aw, mo, f, dn, sr, on, bz;
    start_test("transition table, VIDEO_DIRECT_STREAM: all combinations");
    for (int k = 0; k < 2; k++)
      for (int c = 0; c < 1024; c++) begin
        {fsl, ov, fst, aw, mo, f, dn, sr, on, bz} = 10'(c);
        go(2'd3);
        m_otu_on = k[0];                        // frame counter must not matter
        fs(k ? 33 : 1);
        if (!bz) sd();
        i.fsleep = fsl; i.ov = ov; i.fstream = fst; i.awake = aw; i.irqen = aw; i.mot = mo;
        i.fs = f; i.sd = dn; i.srst = sr; m_isp_on = on;
        tick();
        exp_st($sformatf("VIDEO {force_sleep,ov,stream,auto,motion,fs,sd,srst,on,busy}=%b", 10'(c)),
               (fsl && !bz && !f) ? 2'd0 : 2'd3);
        n_combo++;
      end
  endtask

  // ---------------------------------------------------------------- frame_busy
  task automatic t_busy();
    logic pre, on, sr, f, dn, e;
    start_test("frame_busy: set and clear priorities, seen through force_sleep");
    for (int s = 2; s < 4; s++)
      for (int c = 0; c < 32; c++) begin
        {pre, on, sr, f, dn} = 5'(c);
        go(2'(s));
        if (pre) fs();
        m_isp_on = on; i.srst = sr; i.fs = f; i.sd = dn;
        tick();
        i.srst = 1'b0; i.fs = 1'b0; i.sd = 1'b0; m_isp_on = 1'b1;
        i.fsleep = 1'b1;
        e = on & ~sr & (f | (pre & ~dn));
        tick();
        exp_st($sformatf("state %0d {busy,isp_on,soft_rst,frame_start,stats_done}=%b", s, 5'(c)),
               e ? 2'(s) : 2'd0);
      end

    start_test("video stops mid-frame: force_sleep waits for ever, soft_rst frees it");
    for (int s = 2; s < 4; s++) begin
      go(2'(s)); fs(); tick(5);
      i.fsleep = 1'b1;
      exp_hold("stuck frame", 300);
      srst(); exp_st("the soft_rst clock", 2'(s));
      tick(); exp_st("one clock later", 2'd0);
      go(2'(s)); fs(); tick(5);                 // both written together
      i.fsleep = 1'b1; srst(); exp_st("both together, edge 1", 2'(s));
      tick(); exp_st("both together, edge 2", 2'd0);
      go(2'(s)); fs(); tick(3); srst();         // soft_rst alone changes nothing else
      exp_hold("soft_rst alone", 5);
      go(2'(s)); fs(); tick(3);                 // the normal end of a frame
      i.fsleep = 1'b1; tick(20); sd(); exp_st("stats_done clock", 2'(s));
      tick(); exp_st("one clock after stats_done", 2'd0);
      go(2'(s)); fs(); tick(3);                 // power lost
      i.fsleep = 1'b1; m_isp_on = 1'b0; tick(); exp_st("isp_on = 0 clock", 2'(s));
      tick(); exp_st("one clock after isp_on = 0", 2'd0);
    end
  endtask

  // ---------------------------------------------------------------- sleep timer
  // From OV_WATCH_LP with patrol, frame_cnt = 2: the third frame ends the watch period.
  task automatic enter_sleep_by_watch(input logic [4:0] per);
    m_otu_on = 1'b1; m_otu_off = 1'b0; i.awake = 1'b1; i.per = per;
    fs(2); tick(3); exp_st("watch before the third frame", 2'd1);
    fs();  exp_st("watch ends at the third frame", 2'd0);
    m_otu_on = 1'b0; m_otu_off = 1'b1;
  endtask

  task automatic t_timer();
    start_test("exact sleep length, every period, timer restarts after every sleep");
    go(2'd1);
    for (int p = 0; p < 32; p++) begin
      enter_sleep_by_watch(5'(p));
      exp_at($sformatf("sleep length, period %0d", p), (p + 1) * STEP, 2'd1);
    end
    repeat (5) begin                            // set period, again and again
      enter_sleep_by_watch(P);
      exp_at("sleep length, set period", N, 2'd1);
    end

    start_test("domains switch off late: around the end of the timer");
    for (int k = -3; k <= 4; k++) begin
      enter_sleep_by_watch(P);
      m_otu_off = k[0] ? 1'b0 : 1'b1; m_isp_off = k[0];
      tick(N - 1 + k);
      exp_st("not off yet", 2'd0);
      m_otu_off = 1'b1; m_isp_off = 1'b1;
      exp_at("domains off, timer done or not", (k < 0) ? 1 - k : 1, 2'd1);
    end

    start_test("timer restarts after force_sleep, auto_wake off, direct-video mode");
    for (int k = 1; k < N; k += (is_max ? 37 : 1)) begin
      go_sleep(); i.awake = 1'b1; i.fsleep = 1'b0;
      tick(k); exp_st("before the pause", 2'd0);
      i.fsleep = 1'b1; tick(1 + k % 3); i.fsleep = 1'b0;
      exp_at("full length after force_sleep", N, 2'd1);

      go_sleep(); i.awake = 1'b1; i.irqen = 1'b1; i.fsleep = 1'b0;
      tick(k); i.awake = 1'b0; tick(1); i.awake = 1'b1;
      exp_at("full length after auto_wake off for a clock", N, 2'd1);

      go_sleep(); i.awake = 1'b1; i.fsleep = 1'b0; m_isp_off = 1'b0;
      tick(k); i.ov = 1'b0; tick(1); i.ov = 1'b1; m_isp_off = 1'b1;
      exp_at("full length after ov_mode = 0 for a clock", N, 2'd1);
    end

    // woken by the timer, then force_sleep for one single clock
    go_sleep(); i.awake = 1'b1; i.fsleep = 1'b0;
    exp_at("sleep before the short watch", N, 2'd1);
    i.fsleep = 1'b1; tick(); i.fsleep = 1'b0; exp_st("one clock of watch", 2'd0);
    exp_at("full length after one clock of watch", N, 2'd1);

    start_test("watch period changed while counting");
    go_sleep(); i.awake = 1'b1; i.per = 5'd31; i.fsleep = 1'b0;
    tick(100); i.per = 5'd5;                    // 48 clocks are over already
    exp_at("shorter than the time passed", 1, 2'd1);
    go_sleep(); i.awake = 1'b1; i.per = 5'd31; i.fsleep = 1'b0;
    tick(20); i.per = 5'd5;
    exp_at("shorter, not yet passed", 28, 2'd1);
    go_sleep(); i.awake = 1'b1; i.per = 5'd1; i.fsleep = 1'b0;
    tick(15); i.per = 5'd9;                     // in the last clock
    exp_at("longer, in the last clock", 80 - 15, 2'd1);
    go_sleep(); i.awake = 1'b1; i.per = 5'd0; i.fsleep = 1'b0; m_isp_off = 1'b0;
    tick(50); i.per = 5'd2; m_isp_off = 1'b1;   // timer stopped at 7, goes on from there
    exp_at("longer, after the timer had stopped", 24 - 7, 2'd1);
    go_sleep(); i.awake = 1'b1; i.per = 5'd3; i.fsleep = 1'b0; m_isp_off = 1'b0;
    tick(500); i.per = 5'd31; tick(5); i.per = 5'd3; m_isp_off = 1'b1;
    exp_at("back again, still done", 1, 2'd1);
    go_sleep(); i.awake = 1'b1; i.per = 5'd31; i.fsleep = 1'b0; tick(30); i.awake = 1'b0;
    exp_at("patrol switched off while sleeping", 1, 2'd1);
  endtask

  // ---------------------------------------------------------------- wake_irq
  task automatic irq_ready();                   // asleep, only the pin can wake, pin low
    go_sleep(); i.irqen = 1'b1; i.fsleep = 1'b0; tick(4);
  endtask

  task automatic t_irq();
    int ph;
    start_test("wake_irq edge in SLEEP, any phase");
    for (int k = 0; k < 40; k++) begin
      irq_ready();
      ph = (k == 0) ? 1 : (k == 1) ? T - 1 : $urandom_range(1, T - 1);
      @(posedge clk); #(ph) i.irq = 1'b1;       // sampled at edges 1, 2; used at edge 3
      if (ph > 2000) begin tick(); exp_at("wake by pin", 2, 2'd1); end
      else begin #(2000 - ph); exp_at("wake by pin", 3, 2'd1); end
    end
    irq_ready(); @(posedge clk); #3000 i.irq = 1'b1; #6000 i.irq = 1'b0; #1000;
    exp_hold("pulse between two edges is not seen", 10);
    irq_ready(); @(posedge clk); #9999 i.irq = 1'b1; #2 i.irq = 1'b0; #1999;
    exp_at("shortest pulse over one edge", 2, 2'd1);

    start_test("wake_irq: level, falling edge, disabled, all_off = 0, other states");
    irq_ready(); i.irqen = 1'b0; i.awake = 1'b1; i.per = 5'd31; i.irq = 1'b1;
    exp_hold("disabled", 10);
    i.irqen = 1'b1; exp_hold("level only after enabling", 10);
    i.irq = 1'b0; exp_hold("falling edge", 10);
    i.irq = 1'b1; exp_at("next rising edge", 3, 2'd1);
    // enable must be 1 in the clock of the edge
    for (int k = 0; k < 5; k++) begin
      irq_ready(); i.irqen = 1'b0; i.awake = 1'b1; i.per = 5'd31; i.irq = 1'b1;
      tick(k); i.irqen = 1'b1; tick(); i.irqen = 1'b0;
      exp_st("irq_en on for one clock", (k == 2) ? 2'd1 : 2'd0);
    end
    // all_off must be 1 in the clock of the edge; a lost edge stays lost
    for (int k = 0; k < 6; k++)
      for (int w = 0; w < 2; w++) begin
        irq_ready(); m_otu_off = (w == 1); m_isp_off = (w == 0); i.irq = 1'b1;
        tick(k); m_otu_off = 1'b1; m_isp_off = 1'b1;
        if (k <= 2) exp_at("edge used at edge 3", 3 - k, 2'd1);
        else begin
          exp_hold("edge lost, domains were on", 20);
          i.irq = 1'b0; tick(1); i.irq = 1'b1;
          exp_at("the next edge wakes", 3, 2'd1);
        end
      end
    // force_sleep in the clock of the edge
    irq_ready(); i.irq = 1'b1; tick(2); i.fsleep = 1'b1; tick(); i.fsleep = 1'b0;
    exp_hold("edge lost, force_sleep", 10);
    // pin toggles like a camera clock in the other states; both flop phases
    for (int s = 1; s < 4; s++) begin
      go(2'(s)); i.irqen = 1'b1;
      repeat (30) begin i.irq = ~i.irq; exp_hold("pin outside SLEEP", 1 + $urandom_range(0, 2)); end
    end
    // the edge in the last watch clock is lost
    for (int k = 0; k < 6; k++) begin
      go(2'd1); i.irqen = 1'b1; fs(2);
      if (k > 0) begin i.irq = 1'b1; tick(k - 1); end
      fs(); exp_st("watch over", 2'd0);         // k = 1, 2: the edge is used while asleep
      m_otu_off = 1'b1; m_otu_on = 1'b0;
      if (k == 1 || k == 2) exp_at("edge reaches SLEEP", 3 - k, 2'd1);
      else                  exp_hold("no edge in SLEEP", 20);
    end
    // timer and pin both enabled: the first one wakes
    irq_ready(); i.fsleep = 1'b1; i.awake = 1'b1; i.per = 5'd4; tick(); i.fsleep = 1'b0;
    tick(10); i.irq = 1'b1; exp_at("pin before timer", 3, 2'd1);
    irq_ready(); i.fsleep = 1'b1; i.awake = 1'b1; i.per = 5'd4; tick(); i.fsleep = 1'b0;
    exp_at("timer without pin", 40, 2'd1);
  endtask

  // ---------------------------------------------------------------- watch period
  task automatic t_watch();
    start_test("watch period: frames before otu_on do not count");
    for (int pre = 0; pre < 5; pre++) begin
      go(2'd1, 1'b0); i.irqen = 1'b1;
      fs(pre); i.fs = 1'b1; tick();             // the last one directly before otu_on
      m_otu_on = 1'b1; i.fs = 1'b0; tick(2);
      fs(); exp_hold("first frame", 7);
      fs(); exp_hold("second frame", 7);
      fs(); exp_st("third frame", 2'd0);
    end
    go(2'd1); i.awake = 1'b1; fs(2); m_otu_on = 1'b0;
    fs(3); exp_st("third frame needs otu_on", 2'd1);
    m_otu_on = 1'b1;                          // the camera part was off: three new frames are needed
    fs(); exp_st("first frame after otu_on returned", 2'd1);
    fs(); exp_st("second frame after otu_on returned", 2'd1);
    fs(); exp_st("third frame after otu_on returned", 2'd0);
    go(2'd1); i.awake = 1'b1; fs(2); m_otu_on = 1'b0; tick(); m_otu_on = 1'b1;
    fs(2); exp_st("one clock without otu_on restarts the count", 2'd1);
    fs(); exp_st("third frame", 2'd0);

    start_test("watch period without patrol does not end; patrol switched on later");
    go(2'd1); repeat (40) begin fs(); exp_hold("no patrol", 2); end
    i.awake = 1'b1; exp_hold("patrol on, no frame", 20);
    fs(); exp_st("next frame ends it", 2'd0);

    start_test("motion_hit around the end of the watch period");
    for (int k = -3; k <= 3; k++) begin
      go(2'd1); i.awake = 1'b1; i.per = 5'd31; fs(2); tick(5);
      for (int c = -3; c <= 3; c++) begin
        i.fs = (c == 0); i.mot = (c == k);
        tick();
        i.fs = 1'b0; i.mot = 1'b0;
        if (k <= 0) exp_st("motion in time",  (c >= k) ? 2'd2 : 2'd1);
        else        exp_st("motion too late", (c >= 0) ? 2'd0 : 2'd1);
      end
    end
  endtask

  // ---------------------------------------------------------------- quiet frames
  // One frame in OV_CAPTURE_HP: frame_start, motion after m clocks (or never), stats_done.
  task automatic cap_frame(input bit last, input int m = -1);
    int len;
    len = is_max ? 60 : 4;
    fs(); exp_st("frame", 2'd2);
    for (int k = 0; k < len; k++) begin
      i.mot = (k == m); tick(); i.mot = 1'b0;
      exp_st("inside a frame", 2'd2);
    end
    sd(); exp_st("stats_done", 2'd2);
    tick(); exp_st(last ? "exit one clock after stats_done" : "between frames", last ? 2'd1 : 2'd2);
  endtask

  task automatic to_capture_by_motion();
    go(2'd1); fs(2); mot(); exp_st("motion starts the capture", 2'd2);
    m_isp_off = 1'b0; m_isp_on = 1'b1;
  endtask

  task automatic t_quiet();
    start_test("exactly QUIET_FRAMES quiet frames, motion restarts the count");
    to_capture_by_motion();
    for (int f = 1; f <= Q; f++) cap_frame(f == Q);
    // back in watch the count starts from 0 again: three more frames
    i.awake = 1'b1; fs(2); exp_st("watch after capture", 2'd1);
    fs(); exp_st("watch after capture ends", 2'd0);
    for (int m = 1; m <= Q; m++) begin          // motion inside quiet frame m
      to_capture_by_motion();
      for (int f = 1; f < m; f++) cap_frame(1'b0);
      cap_frame(1'b0, 2);
      for (int f = 1; f <= Q; f++) cap_frame(f == Q);
      to_capture_by_motion();                   // motion together with frame_start m
      for (int f = 1; f < m; f++) cap_frame(1'b0);
      i.mot = 1'b1; fs(); i.mot = 1'b0; tick(3); sd(); tick();
      exp_st("motion with frame_start: not counted", 2'd2);
      for (int f = 1; f <= Q; f++) cap_frame(f == Q);
    end
    // motion with stats_done of the last frame, and in the very clock of the exit
    for (int k = 0; k < 2; k++) begin
      to_capture_by_motion();
      fs(Q); tick(2);
      if (k == 0) begin i.mot = 1'b1; sd(); i.mot = 1'b0; end
      else        begin sd(); mot(); end
      exp_hold("motion at the exit", 20);
      for (int f = 1; f <= Q; f++) cap_frame(f == Q);
    end
    // one clock later the state is OV_WATCH_LP and goes straight back
    to_capture_by_motion(); fs(Q); sd(); tick(); exp_st("exit", 2'd1);
    mot(); exp_st("motion one clock after the exit", 2'd2);
    // force_stream holds the state; the count is ready when it is removed
    to_capture_by_motion(); i.fstream = 1'b1;
    repeat (40) begin fs(); sd(); end
    exp_hold("force_stream", 10);
    i.fstream = 1'b0; tick(); exp_st("force_stream removed", 2'd1);
    // otu_on = 0: frames do not count
    to_capture_by_motion(); m_otu_on = 1'b0; repeat (Q + 2) begin fs(); sd(); end
    exp_hold("otu_on = 0", 5);
    m_otu_on = 1'b1; for (int f = 1; f <= Q; f++) cap_frame(f == Q);
    // OV_WATCH_LP to capture by force_stream: the watch frames do not count
    go(2'd1); fs(3); i.fstream = 1'b1; tick(); i.fstream = 1'b0; exp_st("force_stream pulse", 2'd2);
    m_isp_on = 1'b1; for (int f = 1; f <= Q; f++) cap_frame(f == Q);
    // SLEEP to capture: frames seen in SLEEP do not count
    go_sleep(); m_otu_on = 1'b1; fs(10); i.fsleep = 1'b0; i.fstream = 1'b1; i.fs = 1'b1;
    tick(); i.fs = 1'b0; i.fstream = 1'b0; exp_st("force_stream from SLEEP", 2'd2);
    m_isp_on = 1'b1; for (int f = 1; f <= Q; f++) cap_frame(f == Q);
  endtask

  // ---------------------------------------------------------------- real power sequencer
  task automatic use_seq();
    m_otu_on = 1'b0; m_isp_on = 1'b0;
    dly_min = is_max ? 5 : 0; dly_max = is_max ? 60 : 0;
    go_sleep();
    repeat (400) if (!(s_otu_off && s_isp_off)) tick();
    manual = 1'b0;
  endtask

  // Asleep since the last edge: the sleep must last n clocks or until the domains are off.
  task automatic exp_sleep_seq(input int n);
    int k;
    bit off;
    k = 0;
    forever begin
      off = otu_off && isp_off;                 // level before the next edge
      tick(); k++;
      exp_st("patrol sleep", (off && k >= n) ? 2'd1 : 2'd0);
      if ((off && k >= n) || k > 2000) break;
    end
    chk("patrol sleep ends", k <= 2000, 1);
  endtask

  task automatic t_patrol();
    int len;
    start_test("patrol with the power sequencer");
    use_seq();
    i.awake = 1'b1; i.fsleep = 1'b0;
    exp_at("first sleep", N, 2'd1);
    repeat (6) begin
      for (int k = 0; k < 500 && !otu_on; k++) begin i.fs = $urandom_range(0, 1); tick(); i.fs = 1'b0; exp_st("power-up", 2'd1); end
      len = is_max ? $urandom_range(300, 1500) : 100;
      fs(); exp_hold("frame 1", len - 1);
      fs(); exp_hold("frame 2", len - 1);
      fs(); exp_st("frame 3", 2'd0);
      exp_sleep_seq(N);
    end
    // the domains need longer than the timer
    i.per = 5'd0;
    dly_min = 20; dly_max = 40;
    repeat (6) begin
      for (int k = 0; k < 500 && !otu_on; k++) tick();
      fs(3); exp_st("three frames", 2'd0);
      exp_sleep_seq(STEP);
    end
  endtask

  task automatic t_sleep_in_powerup();
    int k;
    start_test("force_sleep at every moment of the power-up");
    for (int s = 1; s < 4; s++)
      for (int k0 = 0; k0 < (is_max ? 130 : 12); k0 += (is_max ? 7 : 1)) begin
        use_seq();
        i.ov = (s != 3); i.fstream = (s == 2); i.fsleep = 1'b0;
        tick(); exp_st("leave SLEEP", 2'(s));
        tick(k0);
        i.fsleep = 1'b1; tick(); exp_st("back at once", 2'd0);
        i.fsleep = 1'b0; k = 0;                 // released at once: must wait for all_off
        while (!(otu_off && isp_off) && k < 1000) begin tick(); exp_st("domains still on", 2'd0); k++; end
        tick(); exp_st("leaves again", 2'(s));
      end
  endtask

  // ---------------------------------------------------------------- speed control
  task automatic settle_to(input logic [1:0] l);
    i.dvfs = 1'b0; i.sel = l; i.vdd = 1'b1; i.cap = 1'b1;
    tick(16);
    chk("settle_to: {vid,opp}", {vid, opp}, {l, l});
  endtask

  task automatic exp_vo(input string what, input logic [1:0] v, input logic [1:0] o);
    chk({what, ": {cur_vid,cur_opp}"}, {vid, opp}, {v, o});
  endtask

  // Literal sequence for a change to c, called right after the change.
  task automatic exp_change(input string what, input logic [1:0] c, input int up_edges);
    logic [1:0] v0, o0;
    v0 = vid; o0 = opp;
    if (c < o0) begin
      tick(); exp_vo({what, " down, edge 1"}, v0, c);
      tick(); exp_vo({what, " down, edge 2"}, c, c);
      tick(5); exp_vo({what, " down, stays"}, c, c);
    end else if (c == o0) begin
      tick(); exp_vo({what, " same, edge 1"}, c, c);
      tick(5); exp_vo({what, " same, stays"}, c, c);
    end else begin
      for (int k = 1; k < up_edges; k++) begin tick(); exp_vo($sformatf("%s up, edge %0d", what, k), c, o0); end
      tick(); exp_vo({what, " up, last edge"}, c, c);
      tick(3); exp_vo({what, " up, stays"}, c, c);
    end
  endtask

  task automatic t_dvfs_pairs();
    start_test("all 16 level changes, exact clocks");
    go_sleep();
    for (int a = 0; a < 4; a++)
      for (int b = 0; b < 4; b++) begin
        settle_to(2'(a));
        i.sel = 2'(b);
        exp_change($sformatf("%0d to %0d", a, b), 2'(b), 1 + SET_CLKS);
      end

    start_test("target changes at every moment of a level change");
    for (int a = 0; a < 4; a++)
      for (int b = 0; b < 4; b++)
        for (int c = 0; c < 4; c++)
          for (int m = 0; m <= SET_CLKS + 2; m++) begin
            automatic int n;
            settle_to(2'(a));
            i.sel = 2'(b); tick(m); i.sel = 2'(c);
            n = 1 + SET_CLKS;                   // new request, full wait
            if (b == c && b > a) n = 1 + SET_CLKS - m;          // same request goes on
            if (m == 1 && b < a && c == a) n = SET_CLKS;        // cur_vid was not lowered yet
            exp_change($sformatf("%0d to %0d, after %0d clocks to %0d", a, b, m, c), 2'(c), n);
          end
  endtask

  task automatic t_dvfs_vdd();
    start_test("vdd_ready late, never, dropping");
    go_sleep();
    for (int k = 0; k < 24; k++) begin          // arrives k clocks after the change
      automatic int n;
      settle_to(2'd1); i.vdd = 1'b0; tick(3);
      i.sel = 2'd3;
      n = (k + 3 > 1 + SET_CLKS) ? k + 3 : 1 + SET_CLKS;
      for (int e = 1; e <= n; e++) begin
        if (e == k + 1) i.vdd = 1'b1;
        tick();
        exp_vo($sformatf("ready after %0d, edge %0d", k, e), 2'd3, (e == n) ? 2'd3 : 2'd1);
      end
    end
    for (int k = 0; k < 9; k++) begin           // drops k clocks after the change
      settle_to(2'd0); i.sel = 2'd2; tick(k); i.vdd = 1'b0;
      tick(1 + SET_CLKS - k);                   // two clocks through the synchronizer
      exp_vo($sformatf("ready drops after %0d", k), 2'd2, (k + 2 > SET_CLKS) ? 2'd2 : 2'd0);
      tick(40);
      exp_vo("no change without ready", 2'd2, (k + 2 > SET_CLKS) ? 2'd2 : 2'd0);
      i.vdd = 1'b1; tick(3); exp_vo("ready again, 3 clocks", 2'd2, 2'd2);
    end
    for (int k = 0; k < 9; k++) begin           // a gap inside the wait does not restart it
      settle_to(2'd0); i.sel = 2'd3; tick(1); i.vdd = 1'b0; tick(1 + k % 4); i.vdd = 1'b1;
      tick(SET_CLKS - 2 - k % 4); exp_vo("gap in the wait, edge 8", 2'd3, 2'd0);
      tick(1); exp_vo("gap in the wait, edge 9", 2'd3, 2'd3);
    end
    settle_to(2'd3); i.vdd = 1'b0; tick(50); exp_vo("drop at the reached level", 2'd3, 2'd3);
    i.sel = 2'd1; tick(2); exp_vo("going down needs no ready", 2'd1, 2'd1);

    start_test("vdd_ready never: slower speed, state machine not blocked");
    go_sleep(); i.vdd = 1'b0; tick(20);
    exp_vo("start", 2'd0, 2'd0);
    repeat (3) begin
      go(2'd3); fs(); tick(100); sd(); exp_vo("video without ready", 2'd3, 2'd0);
      i.fsleep = 1'b1; tick(); exp_st("video to sleep", 2'd0);
      go(2'd1); tick(100); exp_vo("watch without ready", 2'd1, 2'd0);
      mot(); exp_st("watch to capture", 2'd2);
      m_isp_on = 1'b1; tick(100); exp_vo("capture without ready", 2'd3, 2'd0);
      for (int f = 1; f <= Q; f++) cap_frame(f == Q);
      i.awake = 1'b1; fs(3); exp_st("watch to sleep", 2'd0);
      m_otu_off = 1'b1; m_isp_off = 1'b1; exp_at("sleep to watch", N, 2'd1);
    end
    i.vdd = 1'b1;
  endtask

  task automatic t_dvfs_levels();
    logic [1:0] e;
    start_test("level in every state: automatic, fixed, limited by cap_energy_ok");
    for (int s = 0; s < 4; s++)
      for (int c = 0; c < 2; c++)
        for (int l = 0; l < 5; l++) begin       // l = 4: automatic
          i.vdd = 1'b1; i.cap = c[0];
          go(2'(s)); i.dvfs = (l == 4); i.sel = (l == 4) ? ~2'(s) : 2'(l);
          tick(40);
          e = (l != 4) ? 2'(l) : (s == 0) ? 2'd0 : (s == 1) ? 2'd1 : 2'd3;
          if (!c && e > 2'd1) e = 2'd1;
          exp_vo($sformatf("state %0d cap %0d level %0d", s, c, l), e, e);
          exp_st("level test", 2'(s));
        end

    start_test("cap_energy_ok drops and returns: exact clocks, automatic and fixed");
    for (int a = 0; a < 2; a++) begin
      go(2'd3); i.cap = 1'b1; i.dvfs = a[0]; i.sel = 2'd2; tick(20);
      e = a ? 2'd3 : 2'd2;
      exp_vo("fast", e, e);
      i.cap = 1'b0;
      tick(2); exp_vo("cap low, edge 2", e, e);
      tick();  exp_vo("cap low, edge 3", e, 2'd1);
      tick();  exp_vo("cap low, edge 4", 2'd1, 2'd1);
      tick(30); i.cap = 1'b1;
      tick(2); exp_vo("cap high, edge 2", 2'd1, 2'd1);
      tick(1); exp_vo("cap high, edge 3", e, 2'd1);
      tick(SET_CLKS - 1); exp_vo("cap high, edge 10", e, 2'd1);
      tick(1); exp_vo("cap high, edge 11", e, e);
      i.sel = 2'd1; i.dvfs = 1'b0; tick(20);    // drops during the wait
      i.sel = 2'd3; tick(4); i.cap = 1'b0; tick(3);
      exp_vo("cap low in the wait", 2'd1, 2'd1);
      tick(20); exp_vo("stays limited", 2'd1, 2'd1);
    end
    start_test("automatic level through the states, exact clocks");
    i.cap = 1'b1;
    go_sleep(); tick(20); i.fsleep = 1'b0; tick(); exp_st("to watch", 2'd1);
    exp_change("sleep to watch", 2'd1, 1 + SET_CLKS);
    m_otu_on = 1'b1; mot(); exp_change("watch to capture", 2'd3, 1 + SET_CLKS);
    i.fsleep = 1'b1; tick(); exp_st("to sleep", 2'd0);
    exp_change("capture to sleep", 2'd0, 0);
    // state changes faster than the wait: the speed never rises, the request follows
    repeat (10) begin
      i.fsleep = 1'b0; tick(5); exp_vo("short watch", 2'd1, 2'd0);
      i.fsleep = 1'b1; tick(5); exp_vo("sleep again", 2'd0, 2'd0);
    end
  endtask

  // ---------------------------------------------------------------- synchronizers
  task automatic t_sync();
    start_test("vdd_ready_sync and cap_ok_sync: two clocks, any phase");
    go_sleep(); i.sel = 2'd0; i.dvfs = 1'b0;
    repeat (40) begin
      automatic int ph = $urandom_range(1, T - 1);
      automatic logic v = $urandom(), c = $urandom();
      automatic logic [1:0] o;
      i.vdd = ~v; i.cap = ~c; tick(3); o = {~v, ~c};
      @(posedge clk); #(ph); i.vdd = v; i.cap = c;
      @(posedge clk); #1000 chk("sync edge 1", {vdd_s, cap_s}, o);
      @(posedge clk); #1000 chk("sync edge 2", {vdd_s, cap_s}, {v, c});
      #1000;
    end
    i.vdd = 1'b1; i.cap = 1'b1; tick(3);
  endtask

  // ---------------------------------------------------------------- random, any input
  function automatic bit pct(input int p);
    return $urandom_range(0, 99) < p;
  endfunction
  function automatic int weight();
    case ($urandom_range(0, 5))
      0: return 0;
      1: return 1;
      2: return 5;
      3: return 20;
      4: return 50;
      default: return 95;
    endcase
  endfunction

  task automatic t_chaos(input int segments);
    int w [16];
    start_test("random inputs without any rule");
    manual = 1'b1;
    repeat (segments) begin
      foreach (w[k]) w[k] = weight();
      if (pct(60)) w[0] = 1;                    // force_sleep mostly 0
      if (pct(40)) w[6] = 0;                    // long quiet phases
      if (pct(40)) w[9] = 0;
      if (pct(30)) i.per = 5'($urandom_range(0, 2));
      if (pct(5)) begin #($urandom_range(100, 7900)); rst_n = 1'b0; #($urandom_range(100, 15000));
                        @(negedge clk); #100 rst_n = 1'b1; tick(); end
      repeat ($urandom_range(20, 400)) begin
        i.fsleep  = pct(w[0]);
        if (pct(5)) i.ov      = pct(w[1]);
        if (pct(5)) i.fstream = pct(w[2]);
        if (pct(3)) i.awake   = pct(w[3]);
        if (pct(3)) i.irqen   = pct(w[4]);
        if (pct(1)) i.per     = pct(50) ? 5'($urandom()) : 5'($urandom_range(0, 1));
        if (pct(4)) i.dvfs    = pct(70);
        if (pct(4)) i.sel     = 2'($urandom());
        i.srst = pct(w[5]) && pct(20);
        i.mot  = pct(w[6]);
        i.fs   = pct(w[7]);
        i.sd   = pct(w[8]);
        if (pct(10)) m_otu_on  = !pct(w[9]);
        if (pct(10)) m_isp_on  = !pct(w[9]);
        if (pct(20)) m_otu_off = !pct(w[10]);
        if (pct(20)) m_isp_off = !pct(w[10]);
        fork                                    // pins at any phase
          if (pct(w[11])) begin #($urandom_range(1, T - 2100)); i.irq = ~i.irq; end
          if (pct(w[12])) begin #($urandom_range(1, T - 2100)); i.vdd = ~i.vdd; end
          if (pct(w[13])) begin #($urandom_range(1, T - 2100)); i.cap = ~i.cap; end
        join
        tick();
      end
    end
    go_sleep(); i.vdd = 1'b1; i.cap = 1'b1; tick(5);
  endtask

  // ---------------------------------------------------------------- random, rules of the chip
  bit cam_run = 1'b0;
  int fl_min = 100, fl_max = 100, p_mot = 20;
  initial forever begin : camera
    automatic int len, data, done_at, mot_at;
    automatic bit has_isp;
    if (!cam_run) begin @(posedge clk); #2000; end
    else begin
      len     = $urandom_range(fl_min, fl_max);
      data    = len - 97;                       // 96 clocks of gap (spec 6.3)
      done_at = data + (is_max ? $urandom_range(0, 95) : 1);
      mot_at  = !pct(p_mot) ? -1 : pct(20) ? len - 1 : $urandom_range(1, len - 1);
      i.fs = 1'b1; has_isp = isp_on;
      tick(); i.fs = 1'b0;
      for (int k = 1; k < len && cam_run; k++) begin
        i.mot = (k == mot_at) && otu_on;
        i.sd  = (k == done_at) && has_isp && isp_on;
        tick();
        i.mot = 1'b0; i.sd = 1'b0;
      end
    end
  end

  bit supply = 1'b0;                            // models the external regulator
  always @(vid) if (supply && is_max) begin
    i.vdd = 1'b0;
    #($urandom_range(10, 60 * T)) if ($time % T == T / 2) #1;
    i.vdd = 1'b1;
  end

  task automatic t_real(input int actions);
    start_test("random traffic under the rules of the chip");
    use_seq();
    fl_min = is_max ? 150 : 100; fl_max = is_max ? 1500 : 110;
    supply = 1'b1; cam_run = 1'b1;
    bound = fl_max + 20; bound_on = 1'b1;
    i.fsleep = 1'b0; i.awake = 1'b1;
    repeat (actions) begin
      case ($urandom_range(0, 13))
        0: begin i.awake = $urandom(); i.irqen = $urandom(); end
        1: i.per = pct(60) ? P : 5'($urandom());
        2: i.fstream = pct(30);
        3: begin i.dvfs = pct(70); i.sel = 2'($urandom()); end
        4: begin #($urandom_range(1, 7000)) i.cap = ~i.cap; tick(); end
        5: p_mot = pct(60) ? 0 : 60;
        6, 7: begin                             // change of mode through SLEEP
          i.fsleep = 1'b1; tick(fl_max + 200);
          chk("in SLEEP after force_sleep", state, 0);
          i.ov = pct(75); i.fsleep = 1'b0;
        end
        8: begin i.fsleep = 1'b1; tick($urandom_range(1, 30)); i.fsleep = 1'b0; end
        9: begin                                // video stops at any place, escape
          bound_on = 1'b0; cam_run = 1'b0;
          tick($urandom_range(2, 50));
          i.fsleep = 1'b1; srst(); tick();
          chk("escape with soft_rst", state, 0);
          tick($urandom_range(0, 50));
          i.fsleep = 1'b0; cam_run = 1'b1; bound_on = 1'b1;
        end
        10, 11: repeat (4) begin
          #($urandom_range(1, 7000)) i.irq = ~i.irq;
          tick($urandom_range(1, 40));
        end
        12: srst();
        default: if (pct(20)) begin
          #($urandom_range(100, 7000)) rst_n = 1'b0; #1 chk("reset at any time", act, 0);
          tick($urandom_range(1, 3)); rst_n = 1'b1;
        end
      endcase
      tick($urandom_range(1, pct(50) ? 60 : 6 * fl_max));
    end
    bound_on = 1'b0; cam_run = 1'b0; tick(2); supply = 1'b0;
    #(70 * T) i.vdd = 1'b1; i.cap = 1'b1;
    tick(); go_sleep();
  endtask

  // ---------------------------------------------------------------- default parameters
  longint d_t0;
  always @(def_act[9:8]) d_t0 = $time;          // last change of the state
  task automatic dtick(input int n = 1);
    repeat (n) @(posedge d_clk);
    #2000;
  endtask

  task automatic d_sleep(input logic [4:0] per);
    longint t0, n;
    n = (longint'(per) + 1) << 20;
    d.per = per; d.fsleep = 1'b0;               // asleep, timer at 0
    t0 = $time - 2000;
    #((n - 1) * T);
    chk("default: asleep one clock before the end", def_act[9:8], 0);
    chk("default: no change on the way", d_t0 <= t0 + 2000, 1);
    #(T);
    chk("default: awake after (period + 1) * 2^20 clocks", def_act[9:8], 1);
  endtask

  task automatic t_default(input bit long_run);
    if (!long_run) begin
      start_test("default parameters: 2^8 settle clocks, 16 quiet frames, 2^20 clock timer");
      d = IN0; d.vdd = 1'b1; d.cap = 1'b1; d.fsleep = 1'b1; d.ov = 1'b1; d.dvfs = 1'b1;
      d_en = 1'b1; dtick(5);
      d.fsleep = 1'b0; dtick(); chk("default: watch", def_act[9:8], 1);
      dtick();   chk("default: vid first", def_act[7:4], 4'b01_00);
      dtick(255); chk("default: after 255 wait clocks", def_act[7:4], 4'b01_00);
      dtick();   chk("default: speed after 2^8 clocks", def_act[7:4], 4'b01_01);
      d_otu_on = 1'b1; d.mot = 1'b1; dtick(); d.mot = 1'b0; d_isp_on = 1'b1;
      chk("default: capture", def_act[9:8], 2);
      for (int f = 1; f <= 16; f++) begin
        d.fs = 1'b1; dtick(); d.fs = 1'b0; dtick(20);
        d.sd = 1'b1; dtick(); d.sd = 1'b0;
        chk("default: frame", def_act[9:8], 2);
        dtick(); chk("default: 16 quiet frames", def_act[9:8], (f == 16) ? 1 : 2);
      end
      d.awake = 1'b1;
      d.fs = 1'b1; dtick(2); chk("default: two frames", def_act[9:8], 1);
      dtick(); d.fs = 1'b0;  chk("default: three frames", def_act[9:8], 0);
      d_sleep(5'd0);
      if (is_max) begin
        d.fsleep = 1'b1; dtick(2); d_sleep(5'd1);
      end
      d.fsleep = 1'b1; dtick(2);
      d_en = 1'b0;
    end else begin
      start_test("default parameters: longest sleep, 2^25 clocks, model stopped");
      d_model = 1'b0; d_en = 1'b1; dtick(2);
      d_sleep(5'd31);
      d_en = 1'b0;
    end
  endtask

  // ---------------------------------------------------------------- end of test
  task automatic t_seen();
    start_test("everything was exercised");
    chk("combinations of the transition table", n_combo, 1024 + 5120 + 5120 + 2048);
    for (int a = 0; a < 4; a++)
      for (int b = 0; b < 4; b++) begin
        automatic bit legal = {2'(a), 2'(b)} inside {4'b00_01, 4'b00_10, 4'b00_11, 4'b01_10,
                                                     4'b01_00, 4'b10_00, 4'b10_01, 4'b11_00};
        if (legal) chk($sformatf("state change %0d to %0d seen", a, b), n_tr[a][b] > 20, 1);
        if (a != b) chk($sformatf("speed change %0d to %0d seen", a, b), n_up[a][b] > 5, 1);
      end
  endtask

  task automatic report();
    if (finished) return;
    finished = 1'b1;
    $display("INFO  set=%s clocks=%0d checks=%0d errors=%0d", set_name, edge_n, checks, errors);
    if (errors == 0 && checks > 0) $display("TEST PASSED");
    else $display("TEST FAILED (%0d errors)", errors);
    $finish;
  endtask

  initial begin : watchdog
    #(TIMEOUT);
    fail("watchdog: the test did not end", 0, 1);
    report();
  end

  initial begin : error_limit
    wait (errors >= MAX_ERR);
    $display("INFO  stopped early, more than %0d errors", MAX_ERR);
    report();
  end

  initial begin : main
    automatic int seed;
    if (!$value$plusargs("SET=%s", set_name)) set_name = "min";
    if (set_name != "min" && set_name != "max") begin
      fail("unknown +SET", 0, 1); report();
    end
    is_max = (set_name == "max");
    if (!$value$plusargs("SEED=%d", seed)) seed = is_max ? 2 : 1;
    process::self().srandom(seed);
    void'($urandom(seed));
    P = is_max ? 5'd31 : 5'd0;
    N = is_max ? 256 : 8;
    if ($test$plusargs("VCD")) begin
      $dumpfile({"pmu_fsm_", set_name, ".vcd"});
      $dumpvars(0, tb_pmu_fsm.dut);
    end
    $timeformat(-9, 3, " ns", 0);

    t_reset_noclk();
    i.vdd = 1'b1; i.cap = 1'b1;
    t_reset_states();
    t_sync();
    t_table_sleep();
    t_table_watch();
    t_table_capture();
    t_table_video();
    t_busy();
    t_timer();
    t_irq();
    t_watch();
    t_quiet();
    t_dvfs_pairs();
    t_dvfs_vdd();
    t_dvfs_levels();
    t_patrol();
    t_sleep_in_powerup();
    t_real(is_max ? 600 : 2500);
    t_chaos(1000);
    t_seen();
    tick(2);
    clk_en = 1'b0;
    #(2 * T);
    t_default(1'b0);
    if (is_max) t_default(1'b1);
    report();
  end
endmodule
