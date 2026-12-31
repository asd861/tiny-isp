// Shared parts of the PMU testbench: package, reference model, pin monitors, supply and camera.
// Every expected value comes from 00_spec/pmu/pmu.md and the three submodule specs.

`timescale 1ps/1ps

package tb_pkg;
  localparam int H         = 20_833;            // half a clk period in ps (24 MHz)
  localparam int T         = 2 * H;
  localparam int MAX_PRINT = 60;
  localparam int MAX_ERR   = 3000;              // stop early, the DUT is broken
  int errors = 0;
  int checks = 0;
  int checks_model = 0;                         // comparisons with the reference model

  function automatic void fail(input string name, input logic [63:0] act = 0, input logic [63:0] exp = 0);
    errors++;
    if (errors <= MAX_PRINT)
      $display("ERROR t=%0t %s expected=%0b actual=%0b", $time, name, exp, act);
    if (errors == MAX_PRINT) $display("ERROR more errors are counted but not printed");
    if (errors == MAX_ERR) begin
      $display("TEST FAILED (%0d errors), stopped early", errors);
      $finish;
    end
  endfunction
  function automatic void chk(input string name, input logic [63:0] act, input logic [63:0] exp);
    checks++;
    if (act !== exp) fail(name, act, exp);
  endfunction

  localparam logic [1:0] SLEEP = 2'b00, WATCH = 2'b01, CAPT = 2'b10, VIDEO = 2'b11;

  typedef struct packed {
    logic       ov_mode, force_sleep, force_stream, auto_wake_en, wake_irq_en, dvfs_auto_en;
    logic [4:0] period;
    logic [1:0] opp_sel;
    logic       xclk_en, xclk_sel;
  } cfg_t;
  // reset values of reglist
  localparam cfg_t CFG_RST = '{ov_mode: 0, force_sleep: 1, force_stream: 0, auto_wake_en: 0,
    wake_irq_en: 0, dvfs_auto_en: 1, period: 0, opp_sel: 0, xclk_en: 0, xclk_sel: 0};

  // All outputs of pmu
  typedef struct packed {
    logic [1:0] state, vid;
    logic vdd_s, cap_s, rst_sync_n;
    logic clk_opp, clk_otu, clk_isp, xclk;
    logic otu_pwr, otu_rst, otu_iso, isp_pwr, isp_rst, isp_iso, sys_active;
  } out_t;
endpackage

// ------------------------------------------------------------------ reference model of the PMU
module pmu_ref import tb_pkg::*; #(parameter int WSW = 20, VSW = 8, QF = 16, PW = 15) (
  input  logic clk, rst_n,
  input  cfg_t cfg,
  input  logic soft, fs, mh, sd, vdd, cap, wirq,
  output out_t o
);
  typedef struct {
    logic [1:0] state, opp, vid;
    int         settle, timer, fcnt;
    logic       busy;
    logic [1:0] vs, cs;
    logic [2:0] ws;
    int         lo, wo, li, wi;                 // step 0..4 and wait of the two sequencers
  } st_t;
  st_t  s;
  logic rs1, rs2, xclk;
  int   div;
  logic g_opp = 1'b0, g_otu = 1'b0, g_isp = 1'b0;

  // pmu_pwr_seq section 6.2
  function automatic void ladder(ref int l, ref int w, input logic req);
    int n = l;
    case (l)
      0: if (req) n = 1;
      1: if (!req) n = 0; else if (w == PW - 1) n = 2;
      2: n = req ? 3 : 1;
      3: n = (!req || soft) ? 2 : 4;
      4: n = soft ? 2 : (!req ? 3 : 4);
    endcase
    w = (l == 1 && n == 1) ? w + 1 : 0;
    l = n;
  endfunction

  // one clk_opp edge; p holds all values before it
  function automatic void opp_edge();
    st_t        p = s;
    logic       all_off, patrol, tdone, wake, otu_on, isp_on, busy_end;
    logic [1:0] ns, target;
    // pmu_fsm section 6
    all_off  = p.lo == 0 && p.li == 0;
    otu_on   = p.lo == 4;
    isp_on   = p.li == 4;
    patrol   = cfg.auto_wake_en | cfg.wake_irq_en;
    tdone    = p.timer >= ((int'(cfg.period) + 1) << WSW) - 1;
    wake     = (cfg.auto_wake_en & tdone) | (cfg.wake_irq_en & p.ws[1] & ~p.ws[2]);
    busy_end = !p.busy && !fs;
    ns = p.state;
    case (p.state)
      SLEEP: if (cfg.force_sleep || !all_off) ns = SLEEP;
             else if (!cfg.ov_mode)      ns = VIDEO;
             else if (cfg.force_stream)  ns = CAPT;
             else if (!patrol || wake)   ns = WATCH;
      WATCH: if (cfg.force_sleep)              ns = SLEEP;
             else if (cfg.force_stream || mh)  ns = CAPT;
             else if (patrol && fs && otu_on && p.fcnt >= 2) ns = SLEEP;
      CAPT:  if (cfg.force_sleep && busy_end)  ns = SLEEP;
             else if (!cfg.force_stream && !mh && p.fcnt >= QF && busy_end) ns = WATCH;
      VIDEO: if (cfg.force_sleep && busy_end)  ns = SLEEP;
    endcase
    s.state = ns;
    if (p.state == SLEEP && !cfg.force_sleep && cfg.ov_mode && cfg.auto_wake_en)
      s.timer = tdone ? p.timer : p.timer + 1;
    else s.timer = 0;
    if (ns != p.state || mh || !otu_on) s.fcnt = 0;
    else if (fs && p.fcnt < 31)         s.fcnt = p.fcnt + 1;
    if (!isp_on)   s.busy = 0;
    else if (soft) s.busy = 0;
    else if (fs)   s.busy = 1;
    else if (sd)   s.busy = 0;
    // pmu_fsm section 7
    case (p.state)
      SLEEP:   target = 0;
      WATCH:   target = 1;
      default: target = 3;
    endcase
    if (!cfg.dvfs_auto_en) target = cfg.opp_sel;
    if (!p.cs[1] && target > 1) target = 1;
    if (target < p.opp)       begin s.opp = target; s.settle = 0; end
    else if (target == p.opp) begin s.vid = p.opp;  s.settle = 0; end
    else if (p.vid != target) begin s.vid = target; s.settle = 0; end
    else if (p.settle < (1 << VSW) - 1) s.settle = p.settle + 1;
    else if (p.vs[1])         begin s.opp = target; s.settle = 0; end
    s.vs = {p.vs[0], vdd};
    s.cs = {p.cs[0], cap};
    s.ws = {p.ws[1:0], wirq};
    // sequencers: otu_req and isp_req are decoded from cur_state
    ladder(s.lo, s.wo, p.state == WATCH || p.state == CAPT);
    ladder(s.li, s.wi, p.state == CAPT  || p.state == VIDEO);
  endfunction

  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      s = '{state: 0, opp: 0, vid: 0, settle: 0, timer: 0, fcnt: 0, busy: 0, vs: 0, cs: 0, ws: 0,
            lo: 0, wo: 0, li: 0, wi: 0};
      rs1 = 0; rs2 = 0; xclk = 0; div = 1;
    end else begin
      // pmu_clk_gen section 5
      if (rs2) begin
        g_opp = (div % (8 >> s.opp)) == 0;
        g_otu = g_opp && s.lo >= 2;
        g_isp = g_opp && s.li >= 2;
        if (cfg.xclk_sel || div % 4 == 3)
          xclk = ((s.state == WATCH || s.state == CAPT) && cfg.xclk_en) ? ~xclk : 1'b0;
        div = (div + 1) % 8;
        if (g_opp) opp_edge();
      end
      rs2 = rs1; rs1 = 1;
    end
  // a pulse that has started always completes, also when the reset comes
  always @(negedge clk) begin g_opp = 0; g_otu = 0; g_isp = 0; end

  always_comb begin
    o.state = s.state; o.vid = s.vid; o.vdd_s = s.vs[1]; o.cap_s = s.cs[1];
    o.rst_sync_n = rs2;
    o.clk_opp = clk & g_opp; o.clk_otu = clk & g_otu; o.clk_isp = clk & g_isp; o.xclk = xclk;
    o.otu_pwr = s.lo >= 1; o.otu_rst = s.lo >= 3; o.otu_iso = s.lo != 4;
    o.isp_pwr = s.li >= 1; o.isp_rst = s.li >= 3; o.isp_iso = s.li != 4;
    o.sys_active = s.li == 4;
  end
endmodule

// ------------------------------------------------------------------ order of one domain at the pins
// Records every step in `rec`: P/p power on/off, R/r reset released/active, i/I isolation off/on,
// K domain clock edge while isolated.
module dom_mon import tb_pkg::*; #(parameter int PW = 15, parameter string NAME = "") (
  input logic en, rst_n, clk_opp, gclk, pwr, rstn, iso
);
  string  rec = "";
  int     n_k = 0;                              // all clock edges
  int     k_rst = 0, n_opp = 0;
  bit     first = 0;
  logic   p_q = 0, r_q = 0, i_q = 1;
  longint t_r = 0, t_k = 0;

  always @(posedge clk_opp) n_opp++;
  always @(posedge gclk) if (en) begin
    n_k++; t_k = $time; checks++;
    if (pwr !== 1'b1) fail({NAME, " domain clock edge without power"}, pwr, 1);
    if (iso !== 1'b0) rec = {rec, "K"};
    if (rstn !== 1'b1) k_rst++;
    if (first) begin
      first = 0;
      #1 chk({NAME, " clk_opp edges from power-on to the first domain clock edge"}, n_opp, PW + 1);
    end
  end
  always @(pwr or rstn or iso) begin
    #1;
    if (en) begin
      checks++;
      if ((pwr !== 1'b1 || rstn !== 1'b1) && iso !== 1'b1)
        fail({NAME, " isolation off while the domain is not ready"}, {pwr, rstn, iso}, 3'b110);
    end
    if (en && rst_n === 1'b1) begin
      if (pwr === 1 && p_q === 0) begin
        rec = {rec, "P"}; n_opp = 0; first = 1; k_rst = 0;
        chk({NAME, " reset and isolation active at power-on"}, {rstn, iso}, 2'b01);
      end
      if (iso === 1 && i_q === 0) rec = {rec, "I"};
      if (rstn === 0 && r_q === 1) begin rec = {rec, "r"}; k_rst = 0; end
      if (rstn === 1 && r_q === 0) begin
        rec = {rec, "R"}; t_r = $time; checks++;
        if (k_rst < 1) fail({NAME, " no domain clock edge during reset before the release"}, k_rst, 1);
      end
      if (iso === 0 && i_q === 1) begin
        rec = {rec, "i"}; checks++;
        if ($time <= t_r) fail({NAME, " isolation opened together with the reset release"});
      end
      if (pwr === 0 && p_q === 1) begin
        rec = {rec, "p"}; first = 0;
        chk({NAME, " power off: reset, isolation were active before"}, {r_q, i_q}, 2'b01);
        checks++;
        if (t_k == $time - 1) fail({NAME, " power off together with a domain clock edge"});
      end
    end
    p_q = pwr; r_q = rstn; i_q = iso;
  end
endmodule

// ------------------------------------------------------------------ rules at the pins of the block
// No use of the reference model.
module pmu_mon import tb_pkg::*; #(parameter int PW = 15, parameter string NAME = "") (
  input logic en, clk, rst_n, xclk_sel, xclk_en,
  input out_t d,
  input logic supply_chk,
  input int   supply                            // level the behavioural supply really gives
);
  int     n_opp = 0, n_x = 0;
  longint t_pos = 0, t_neg = 0, t_opp = -1, t_x = 0, t_xr = 0;
  int     gap = 0;                              // clk periods of the last clk_opp interval

  always @(posedge clk) t_pos = $time;
  always @(negedge clk) t_neg = $time;
  always @(negedge rst_n) t_opp = -1;

  dom_mon #(PW, {NAME, " OTU"}) u_otu (.en(en), .rst_n(rst_n), .clk_opp(d.clk_opp), .gclk(d.clk_otu),
    .pwr(d.otu_pwr), .rstn(d.otu_rst), .iso(d.otu_iso));
  dom_mon #(PW, {NAME, " ISP"}) u_isp (.en(en), .rst_n(rst_n), .clk_opp(d.clk_opp), .gclk(d.clk_isp),
    .pwr(d.isp_pwr), .rstn(d.isp_rst), .iso(d.isp_iso));

  function automatic int need(input int g);     // speed level of an interval of g clk periods
    return g >= 8 ? 0 : g >= 4 ? 1 : g >= 2 ? 2 : 3;
  endfunction

  always @(posedge d.clk_opp) if (en) begin
    n_opp++; checks++;
    if ($time - t_neg != H) fail({NAME, " clk_opp rises away from a clk edge"});
    if (rst_n !== 1'b1 || d.rst_sync_n !== 1'b1) fail({NAME, " clk_opp edge during reset"});
    if (t_opp >= 0) begin
      gap = int'(($time - t_opp) / T);
      checks += 2;
      if (gap > 8)               fail({NAME, " clk_opp slower than OPP0"}, gap, 8);
      if (need(gap) > d.vid)     fail({NAME, " clk_opp faster than cur_vid allows"}, need(gap), d.vid);
      if (supply_chk && need(gap) > supply)
        fail({NAME, " clk_opp faster than the supply voltage allows"}, need(gap), supply);
    end
    t_opp = $time;
  end
  // full pulses only
  always @(negedge d.clk_opp or negedge d.clk_otu or negedge d.clk_isp)
    if (en && $time > 0 && $time - t_pos != H) fail({NAME, " gated clock pulse cut"});
  always @(posedge d.clk_otu or posedge d.clk_isp) if (en) begin
    #1 if (d.clk_opp !== 1'b1 || $time - 1 != t_opp) fail({NAME, " domain clock edge without clk_opp edge"});
  end
  // a missing clock must not only make the tests hang
  always @(posedge clk) if (en && rst_n === 1 && t_opp >= 0 && $time - t_opp > 9 * T) begin
    fail({NAME, " clk_opp stopped"}); t_opp = $time;
  end

  // levels change only at a clk_opp edge or with the reset pin
  wire [12:0] lv = {d.state, d.vid, d.vdd_s, d.cap_s, d.otu_pwr, d.otu_rst, d.otu_iso,
                    d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active};
  always @(lv) if (en && rst_n === 1'b1) begin
    checks++;
    if ($time != t_opp) fail({NAME, " level output changed away from a clk_opp edge"}, lv);
  end
  logic [1:0] st_q = 0;
  always @(d.state) begin
    if (en && rst_n === 1'b1 && st_q === SLEEP)
      chk({NAME, " SLEEP left with both domains off"}, {d.otu_pwr, d.isp_pwr}, 2'b00);
    st_q = d.state;
  end
  always @(d.isp_iso or d.sys_active) begin
    #1 if (en) chk({NAME, " sys_active = image part ready"}, d.sys_active, d.isp_iso === 1'b0);
  end

  // camera clock: 50 % duty, full high phases, only in the camera states
  always @(posedge d.xclk) if (en) begin
    n_x++; checks++; t_xr = $time;
    if ($time != t_pos && $time - t_neg != H) fail({NAME, " cam_xclk rises away from a clk edge"});
    if (!(d.state inside {WATCH, CAPT}) && $time != t_opp) fail({NAME, " cam_xclk rises outside of the camera states"}, d.state);
    if (xclk_en !== 1'b1 && $time != t_opp) fail({NAME, " cam_xclk rises while disabled"});
  end
  always @(negedge d.xclk) if (en && rst_n === 1'b1)
    chk({NAME, " cam_xclk high phase in clk periods"}, ($time - t_xr) / T, xclk_sel ? 1 : 4);

  // no X anywhere at the always-on side
  always @(d) begin
    #2 if (en && $isunknown(d)) fail({NAME, " X on an output of pmu"}, d);
  end
endmodule

// Comparison with the reference model, in both phases of every clk period
module pmu_cmp import tb_pkg::*; #(parameter string NAME = "") (
  input logic en, clk, rst_n, input out_t d, m
);
  bit use_model = !$test$plusargs("NOMODEL");
  function automatic void cmp();
    if (!use_model) return;
    checks_model++;
    if (d !== m)
      fail({NAME, " model {state,vid,vdd,cap,rst_sync | opp,otu,isp,xclk | otu pwr,rst,iso | isp pwr,rst,iso | sys}"}, d, m);
  endfunction
  always @(posedge clk) begin #1000 if (en) cmp(); end
  always @(negedge clk) begin #1000 if (en) cmp(); end
  always @(negedge rst_n) begin #1 if (en) cmp(); end
endmodule

// ------------------------------------------------------------------ external supply
// vdd_ready falls at once with a new request and rises when the new voltage is reached.
module supply_model (
  input  logic [1:0] vid,
  input  int         t_ns,                      // time of one change
  input  bit         stuck,                     // never becomes ready
  output logic       ready,
  output int         level
);
  longint t_done = 0;
  initial begin ready = 1'b1; level = 0; end
  always @(vid) if (!$isunknown(vid)) begin
    if (int'(vid) != level || !ready) begin
      ready = 1'b0;
      if (int'(vid) < level) level = vid;       // worst case: falls at once
      t_done = $time + t_ns * 1000 + 137;
      fork
        begin
          automatic longint mine = t_done;
          #(mine - $time);
          wait (!stuck);
          if (mine == t_done) begin level = vid; ready = 1'b1; end
        end
      join_none
    end
  end
endmodule

// ------------------------------------------------------------------ one event flop in a switched part
// Synchronous reset on purpose: without a clock edge during reset the flop stays X.
module dom_flop (
  input logic clk, rst_n, pwr, iso, d, output logic q
);
  logic r;
  always @(posedge clk or pwr)
    if (pwr !== 1'b1)       r <= 1'bx;
    else if (clk === 1'b1)  r <= !rst_n ? 1'b0 : d;
  assign q = (iso === 1'b1) ? 1'b0 : (iso === 1'b0) ? r : 1'bx;
endmodule
