// Self-checking testbench for `pmu_clk_gen` and `clk_gate`.
// Every expected value comes from 00_spec/pmu/pmu_clk_gen/pmu_clk_gen.md.
//
//   +SET=min    base state: OPP0, domain clocks off, camera clock off, short activity
//   +SET=max    base state: OPP3, everything on, long activity
//   +SEED=n     other random traffic
//   +NOMODEL    switch the reference model off (to prove the other checks alone)
//   +PART=name  only one part: reset speed change cam high seq data duty mix stop feed
//   +VCD        write waves to pmu_clk_gen_<set>.vcd
//
// Four layers of checking:
//   1. Directed tests: literal clock numbers and tables, compared with a recording of all edges.
//   2. Reference model, compared four times per clk period and before every clk edge.
//   3. Always-on monitors and properties: pulse shape with 1 ps resolution, gated edges, camera
//      clock, distance between edges, reset timing, X.
//   4. Data links and rings between the three clocks, and two real pmu_pwr_seq.
//
// Races: the testbench writes the edge time and number to variables before it toggles clk, and
// samples the DUT inputs in the same step. All stimulus changes at least 1 ps away from a clk edge,
// or comes from flops on the generated clk_opp, as in the chip.

`timescale 1ps/1ps

package tb_pkg;
  localparam int T_NOM     = 41_666;            // 24 MHz in ps
  localparam int MAX_PRINT = 60;
  localparam int MAX_ERR   = 5000;              // stop early, the DUT is broken
  int     errors = 0;
  longint checks = 0;
  string  test_name = "init";

  // The input clock, written before clk toggles
  int     cyc     = 0;                          // number of the latest rising clk edge
  longint t_rise  = -1;                         // time of the latest rising edge
  longint t_prev  = -1;                         // time of the rising edge before it
  longint t_fall  = -1;                         // time of the latest falling edge
  int     cur_hi  = T_NOM / 2, cur_lo = T_NOM / 2;   // width of the current phases
  bit     clk_hi  = 1'b0;
  int     path_ps = T_NOM * 9 / 10;             // delay of the data between the clock domains
  bit     data_on = 1'b1;                       // check the data words

  function automatic void fail(input string name, input logic [31:0] act, input logic [31:0] exp);
    errors++;
    if (errors <= MAX_PRINT)
      $display("ERROR t=%0t clk=%0d [%s] %s expected=%b actual=%b",
               $time, cyc, test_name, name, exp, act);
    if (errors == MAX_PRINT) $display("ERROR more errors are counted but not printed");
  endfunction

  function automatic void chk(input string name, input logic [31:0] act, input logic [31:0] exp);
    checks++;
    if (act !== exp) fail(name, act, exp);
  endfunction

  function automatic logic [31:0] scramble(input logic [31:0] c);
    logic [31:0] x = c * 32'h9E37_79B1;
    return x ^ {x[15:0], c[15:0]};
  endfunction

  // Spec 5.2. PAT[opp][d] = 1: the clk edge that finds div_cnt = d passes.
  localparam bit [7:0] PAT [0:3] = '{8'b0000_0001, 8'b0001_0001, 8'b0101_0101, 8'b1111_1111};
  // Clocks from a level change at div_cnt = d to the next clk_opp edge: DIST[new level][d]
  localparam int DIST [0:3][0:7] = '{'{8, 7, 6, 5, 4, 3, 2, 1},
                                     '{4, 3, 2, 1, 4, 3, 2, 1},
                                     '{2, 1, 2, 1, 2, 1, 2, 1},
                                     '{1, 1, 1, 1, 1, 1, 1, 1}};
  localparam int PER [0:3] = '{8, 4, 2, 1};
  // Spec 5.4. Clocks from an edge at div_cnt[1:0] = d to the next edge that may change cam_xclk
  // at 3 MHz (the edge that finds div_cnt[1:0] = 3). At 12 MHz it is always 1.
  localparam int TICK3 [0:3] = '{3, 2, 1, 4};
endpackage

// ------------------------------------------------------------------ shape of a gated clock
// Every rising edge together with a rising clk edge, every falling edge together with the
// falling edge of the same clk pulse. Zero-width glitches are seen as well.
module gclk_mon import tb_pkg::*; #(parameter string NAME = "") (input logic g, input logic armed);
  longint t_up  = -2;
  int     hits  = 0;                            // rising edges since the last clk edge
  int     total = 0;
  always @(posedge g) begin
    checks++; hits++; total++;
    if (armed && (!clk_hi || $time != t_rise)) fail({NAME, " rises away from a rising clk edge"}, 1, 0);
    t_up = $time;
  end
  always @(negedge g) if (armed) begin
    checks += 2;
    if (clk_hi || $time != t_fall) fail({NAME, " falls away from the falling clk edge"}, 0, 1);
    if (t_up != t_rise || $time - t_up != longint'(cur_hi))
      fail({NAME, " pulse width in ps"}, 32'($time - t_up), cur_hi);
  end
  always @(g) if (armed && $isunknown(g)) fail({NAME, " is X"}, g, 0);
endmodule

// ------------------------------------------------------------------ data links
// A counter goes from a flop on clk_tx to a flop on clk_rx without synchronizer or handshake.
// Both sides know the clock enables, as in the chip: a word is taken at every edge that both see.
// The data is X for path_ps (90 % of the shortest clk period) after it was launched, so an edge
// that comes too early after a speed change loads X.
module link import tb_pkg::*; #(parameter string NAME = "") (
  input logic clk_tx, clk_rx, rst_n, en_tx, en_rx, go
);
  logic [31:0] n_tx, n_rx, d, d_late, rx_q;
  wire  [31:0] at_rx = (d_late === d) ? d : 'x;
  int          words = 0;
  assign #(path_ps) d_late = d;
  always @(posedge clk_tx or negedge rst_n)
    if (!rst_n) begin n_tx <= 0; d <= scramble(0); end
    else if (go && en_rx) begin n_tx <= n_tx + 1; d <= scramble(n_tx + 1); end
  always @(posedge clk_rx or negedge rst_n)
    if (!rst_n) begin n_rx <= 0; rx_q <= '0; end
    else if (go && en_tx) begin
      n_rx <= n_rx + 1; rx_q <= at_rx; words++;
      if (data_on) chk({NAME, " data word"}, at_rx, scramble(n_rx));
    end
endmodule

// Three registers in a row in different clock domains with full/empty bits; the last one hands
// the words back to clk_opp. A word moves when both sides have a clock.
module ring import tb_pkg::*; #(parameter string NAME = "") (
  input logic clk_o, clk_a, clk_b, rst_n, en_a, en_b, go_in, go_out
);
  logic        v0, va, vb;
  logic [31:0] d0, da, db, sent, got;
  int          words = 0;
  wire m0a = v0 && !va && en_a;                 // clk_opp to a
  wire mab = va && !vb && en_a && en_b;         // a to b
  wire mbo = vb && en_b && go_out;              // b to clk_opp
  always @(posedge clk_o or negedge rst_n)
    if (!rst_n) begin v0 <= 0; d0 <= 0; sent <= 0; got <= 0; end
    else begin
      if (m0a) v0 <= 0;
      if (go_in && (!v0 || m0a)) begin v0 <= 1; d0 <= scramble(sent); sent <= sent + 1; end
      if (mbo) begin if (data_on) chk({NAME, " word"}, db, scramble(got)); got <= got + 1; words++; end
    end
  always @(posedge clk_a or negedge rst_n)
    if (!rst_n) begin va <= 0; da <= 0; end
    else if (m0a) begin va <= 1; da <= d0; end
    else if (mab) va <= 0;
  always @(posedge clk_b or negedge rst_n)
    if (!rst_n) begin vb <= 0; db <= 0; end
    else if (mab) begin vb <= 1; db <= da; end
    else if (mbo) vb <= 0;
endmodule

// ------------------------------------------------------------------ a switched domain
// Its flops lose their content without power. sr_q needs a clock edge during reset.
module domain import tb_pkg::*; #(parameter string NAME = "") (
  input logic clk, dom_rst_n, pwr_en, active
);
  logic        sr_q;
  logic [31:0] n_q;
  always @(posedge clk or negedge pwr_en)
    if (!pwr_en) sr_q <= 1'bx;
    else if (!dom_rst_n) sr_q <= 1'b0;          // synchronous reset
  always @(posedge clk or negedge dom_rst_n or negedge pwr_en)
    if (!pwr_en) n_q <= 'x;
    else if (!dom_rst_n) n_q <= 0;
    else n_q <= n_q + 1;
  always @(posedge clk) if (active) begin
    chk({NAME, " domain clock edge without power"}, pwr_en, 1);
    if (dom_rst_n) chk({NAME, " flop with synchronous reset is not reset"}, sr_q, 0);
  end
endmodule

// ================================================================== test
module tb_pmu_clk_gen;
  import tb_pkg::*;
  localparam longint TIMEOUT = 64'd200_000_000_000;    // about 5 M clocks

  logic       clk = 1'b0, rst_n = 1'b0;
  wire  [1:0] cur_opp;
  wire        otu_clk_en, isp_clk_en, otu_req, cfg_cam_xclk_en, cfg_cam_xclk_sel;
  wire        clk_opp, clk_otu, clk_isp, cam_xclk, rst_sync_n;

  pmu_clk_gen dut (
    .clk(clk), .rst_n(rst_n), .cur_opp(cur_opp), .otu_clk_en(otu_clk_en), .isp_clk_en(isp_clk_en),
    .otu_req(otu_req), .cfg_cam_xclk_en(cfg_cam_xclk_en),
    .cfg_cam_xclk_sel(cfg_cam_xclk_sel), .clk_opp(clk_opp), .clk_otu(clk_otu),
    .clk_isp(clk_isp), .cam_xclk(cam_xclk), .rst_sync_n(rst_sync_n));

  // ---------------------------------------------------------------- stimulus sources
  typedef struct packed { logic sel; logic [1:0] opp; logic otu, isp, req, cfg; } in_t;
  in_t  nxt = '0, q, raw = '0;
  bit   use_raw = 1'b0;                         // 1: inputs may change at any time
  bit   sel_free = 1'b0;                        // 1: the selection may change while cam_xclk runs
  bit   use_seq = 1'b0;                         // 1: the enables come from the sequencers
  int   cq = 0;                                 // clock-to-output delay of the source flops
  logic [1:0] nxt_dreq = '0, dreq, nxt_soft = '0, soft;
  logic [7:0] nxt_go = '1, go;

  // flops on the generated clock, as in the chip
  always @(posedge clk_opp or negedge rst_sync_n)
    if (!rst_sync_n) begin q <= '0; dreq <= '0; soft <= '0; go <= '0; end
    else begin
      q <= nxt;
      // spec 2.2: the selection changes only while the camera clock is off
      if (!sel_free && ((q.req && q.cfg) || cam_xclk !== 1'b0)) q.sel <= q.sel;
      dreq <= nxt_dreq; soft <= nxt_soft; go <= nxt_go; end

  wire [1:0] s_on, s_off, s_pwr, s_iso, s_clk, s_rst;
  pmu_pwr_seq #(.PWR_WAIT(1)) seq_otu (
    .clk(clk_opp), .rst_n(rst_sync_n), .req(dreq[0]), .soft_rst_pulse(soft[0]), .on(s_on[0]),
    .off(s_off[0]), .pwr_en(s_pwr[0]), .iso_en(s_iso[0]), .clk_en(s_clk[0]), .dom_rst_n(s_rst[0]));
  pmu_pwr_seq seq_isp (
    .clk(clk_opp), .rst_n(rst_sync_n), .req(dreq[1]), .soft_rst_pulse(soft[1]), .on(s_on[1]),
    .off(s_off[1]), .pwr_en(s_pwr[1]), .iso_en(s_iso[1]), .clk_en(s_clk[1]), .dom_rst_n(s_rst[1]));
  domain #("OTU") dom_otu (.clk(clk_otu), .dom_rst_n(s_rst[0]), .pwr_en(s_pwr[0]), .active(use_seq));
  domain #("ISP") dom_isp (.clk(clk_isp), .dom_rst_n(s_rst[1]), .pwr_en(s_pwr[1]), .active(use_seq));

  in_t sel;
  always_comb begin
    sel = use_raw ? raw : q;
    if (use_seq) begin sel.otu = s_clk[0]; sel.isp = s_clk[1]; end
    if (!rst_sync_n) sel.opp = 2'b00;           // spec 5.2: cur_opp = 0 in reset
  end
  wire #(rst_sync_n ? cq : 0) otu_i = sel.otu;
  wire #(rst_sync_n ? cq : 0) isp_i = sel.isp;
  wire #(rst_sync_n ? cq : 0) req_i = sel.req;
  wire #(rst_sync_n ? cq : 0) cfg_i = sel.cfg;
  wire #(rst_sync_n ? cq : 0) xsel_i = sel.sel;
  wire [1:0] #(rst_sync_n ? cq : 0) opp_i = sel.opp;
  assign cur_opp = opp_i;
  assign otu_clk_en = otu_i;
  assign isp_clk_en = isp_i;
  assign otu_req = req_i;
  assign cfg_cam_xclk_en = cfg_i;
  assign cfg_cam_xclk_sel = xsel_i;

  // ---------------------------------------------------------------- monitors
  in_t  p = '0;                                 // DUT inputs before the latest clk edge
  bit   opp_free = 1'b1;                        // the inputs did not come from flops on clk_opp
  bit armed = 1'b0;
  bit held  = 1'b0;                             // test "feed": a gated clock is held from outside
  gclk_mon #("clk_opp") m_opp (clk_opp, armed);
  gclk_mon #("clk_otu") m_otu (clk_otu, armed);
  gclk_mon #("clk_isp") m_isp (clk_isp, armed);

  longint t_rst = -1;                           // time of the latest rst_n change
  int     cam_total = 0;
  int     cam_cyc = -100;                       // clk edge of the latest change of cam_xclk
  logic   cam_sel;                              // selection before that edge
  bit     cam_moved = 1'b0;                     // selection changed since then
  int     cov_high [2] = '{0, 0};               // complete high phases with each selection
  // p.sel is the selection before the running clk edge
  function automatic void cam_edge(input string name, input bit exact);
    int n, w;
    n = cyc - cam_cyc;
    w = p.sel ? 1 : 4;
    checks++;
    if (!clk_hi || $time != t_rise) fail({"cam_xclk changes away from a rising clk edge, ", name}, 1, 0);
    if (cam_moved || cam_sel !== p.sel) begin
      if (exact && !sel_free && !opp_free) fail("stimulus: selection changed in a high phase", 1, 0);
    end else if (exact) begin
      chk("cam_xclk high phase in clk periods", n, w);
      cov_high[p.sel]++;
    end else chk("cam_xclk low phase shorter than a high phase", n < w, 0);
  endfunction
  always @(posedge cam_xclk) begin
    cam_total++;
    if (armed) cam_edge("rise", 1'b0);
    cam_cyc = cyc; cam_sel = p.sel; cam_moved = 1'b0;
  end
  always @(negedge cam_xclk) begin
    if (armed && rst_n) cam_edge("fall", 1'b1);
    cam_cyc = rst_n ? cyc : -100; cam_sel = p.sel; cam_moved = 1'b0;
  end
  always @(posedge rst_sync_n) begin
    checks++;
    if (!rst_n || !clk_hi || $time != t_rise) fail("rst_sync_n released away from a rising clk edge", 1, 0);
  end
  always @(negedge rst_sync_n) if (armed) begin
    checks++;
    if (rst_n !== 1'b0 || $time != t_rst) fail("rst_sync_n not active at the time of rst_n", 0, 1);
  end
  always @(cam_xclk or rst_sync_n)
    if (armed && $isunknown({cam_xclk, rst_sync_n})) fail("X on {cam_xclk, rst_sync_n}", {cam_xclk, rst_sync_n}, 0);

  link #("link opp to otu") l0 (clk_opp, clk_otu, rst_sync_n, 1'b1, otu_clk_en, go[0]);
  link #("link otu to opp") l1 (clk_otu, clk_opp, rst_sync_n, otu_clk_en, 1'b1, go[1]);
  link #("link opp to isp") l2 (clk_opp, clk_isp, rst_sync_n, 1'b1, isp_clk_en, go[2]);
  link #("link isp to opp") l3 (clk_isp, clk_opp, rst_sync_n, isp_clk_en, 1'b1, go[3]);
  link #("link otu to isp") l4 (clk_otu, clk_isp, rst_sync_n, otu_clk_en, isp_clk_en, go[4]);
  link #("link isp to otu") l5 (clk_isp, clk_otu, rst_sync_n, isp_clk_en, otu_clk_en, go[5]);
  ring #("ring opp-otu-isp-opp") r0 (clk_opp, clk_otu, clk_isp, rst_sync_n, otu_clk_en, isp_clk_en, go[6], go[7]);
  ring #("ring opp-isp-otu-opp") r1 (clk_opp, clk_isp, clk_otu, rst_sync_n, isp_clk_en, otu_clk_en, go[7], go[6]);

  // One clk_gate alone, with the test input. Its inputs change at any time.
  logic g_en = 1'b0, g_te = 1'b0;
  wire  g_out;
  logic g_exp = 1'b0;
  bit [15:0] g_seen = '0;                       // {en, te} at the last edge and at this one
  logic [1:0] g_last = '0;
  clk_gate u_gate (.clk(clk), .en(g_en), .te(g_te), .gclk(g_out));
  gclk_mon #("clk_gate alone") m_cg (g_out, armed);
  initial begin
    process::self().srandom(77);
    forever begin
      @(posedge clk);
      if ($urandom_range(1)) begin              // short pulses of the inputs inside the high phase
        #($urandom_range(cur_hi / 2 - 1, 1)) {g_en, g_te} = 2'($urandom);
        #($urandom_range(cur_hi / 2 - 1, 1)) if ($urandom_range(1)) {g_en, g_te} = 2'($urandom);
      end
      @(negedge clk);
      #($urandom_range(cur_lo / 2 - 1, 1)) {g_en, g_te} = 2'($urandom);
      #($urandom_range(cur_lo / 2 - 1, 1)) if ($urandom_range(1)) {g_en, g_te} = 2'($urandom);
    end
  end

  // ---------------------------------------------------------------- recording and engine
  typedef struct packed { logic rst, cam, isp, otu, opp; } rec_t;
  localparam bit [7:0] PH3 = 8'b1000_1000;      // phases 3 and 7: cam_xclk may change at 3 MHz
  localparam int H = 4096;
  rec_t hist [0:H-1];                           // hist[n]: clocks that rose at clk edge n, levels after it
  function automatic rec_t rec(input int n); return hist[n % H]; endfunction

  bit   use_model = 1'b1;
  bit   run_clk = 1'b0;
  int   tmode = 0;                              // 0: 50 %  1: fixed duty cycle  2: random phases
  int   duty = 50;

  // reference model: counts clk edges, does not copy the counter of the RTL
  int   m_rel = 0;                              // clk edges since rst_n = 1, up to 2
  int   m_n   = 0;                              // clk edges since the release of rst_sync_n
  logic m_cam = 1'b0;
  logic [2:0] m_gate = 3'b000;                  // {isp, otu, opp}
  always @(negedge rst_n) begin m_rel = 0; m_n = 0; m_cam = 1'b0; end

  function automatic void compare(input string where);
    logic [4:0] act, exp;
    if (held) return;
    if ($time == t_rst) return;                 // rst_n changes in this very step
    if (clk !== 1'b1) chk({"gated clock high while clk is low, ", where}, {clk_isp, clk_otu, clk_opp}, 0);
    if (!use_model) return;
    act = {rst_sync_n, cam_xclk, clk_isp, clk_otu, clk_opp};
    exp = {m_rel == 2, m_cam, clk ? m_gate : 3'b000};
    chk({"model {rst_sync_n,cam,isp,otu,opp} ", where}, act, exp);
  endfunction

  // values before the clk edge
  logic p_rst = 1'b0, p_cam = 1'b0;
  logic [1:0] p_pwr, p_clk, p_drst;
  // property bookkeeping
  int   last_edge = -1;                         // clk number of the latest clk_opp edge
  logic [1:0] last_opp;                         // cur_opp before that edge
  logic [1:0] in_clk = '0;                      // sequencer i is in the state CLK
  int   n_rstedge [2] = '{0, 0};
  int   from [2] = '{0, 0};                     // 0: from PWR, 1: from RUN or ON
  int   lvl_at [2] = '{0, 0};
  // self-check of the stimulus
  bit [3:0][7:0][3:0] cov_change = '0;          // [old][phase][new] with cur_opp from flops
  int   cov_up [4] = '{4{0}}, cov_down [4] = '{4{0}}, cov_soft = 0, cov_mixed = 0;
  int   rel_cyc = 0;                            // clk number that shall release rst_sync_n

  function automatic void before_edge();
    if (cfg_cam_xclk_sel !== p.sel) cam_moved = 1'b1;
    p = in_t'({cfg_cam_xclk_sel, cur_opp, otu_clk_en, isp_clk_en, otu_req, cfg_cam_xclk_en});
    p_rst = rst_sync_n; p_cam = cam_xclk;
    p_pwr = s_pwr; p_clk = s_clk; p_drst = s_rst;
    g_exp = g_en | g_te;
    g_seen[{g_last, g_en, g_te}] = 1'b1;
    g_last = {g_en, g_te};
    m_gate = 3'b000;
    if (rst_n) begin
      if (m_rel < 2) begin m_rel++; m_n = 0; end
      else begin
        m_n++;
        if (m_n % (8 >> p.opp) == 0) m_gate = {p.isp, p.otu, 1'b1};
        if (p.sel || m_n % 4 == 3) m_cam = (p.req && p.cfg) ? !m_cam : 1'b0;
      end
    end
    m_opp.hits = 0; m_otu.hits = 0; m_isp.hits = 0; m_cg.hits = 0;
  endfunction

  // 1 ps after the clk edge
  function automatic void after_edge();
    rec_t r;
    logic [1:0] hd, now_clk;
    int d;
    if (held) return;
    r = '{rst: rst_sync_n, cam: cam_xclk, isp: m_isp.hits != 0, otu: m_otu.hits != 0, opp: m_opp.hits != 0};
    hist[cyc % H] = r;
    chk("clk_gate alone: edge passes if en or te", m_cg.hits, g_exp);
    chk("more than one edge per clk edge", (m_opp.hits > 1) || (m_otu.hits > 1) || (m_isp.hits > 1), 0);
    chk("clk_otu edge = clk_opp edge and otu_clk_en", r.otu, r.opp && p.otu);
    chk("clk_isp edge = clk_opp edge and isp_clk_en", r.isp, r.opp && p.isp);
    if (!p_rst) begin
      chk("edge of a generated clock in reset", {r.isp, r.otu, r.opp}, 0);
      last_edge = -1;
    end else begin
      if ($time != t_rst && rst_n)
        chk("cam_xclk after a clk edge", cam_xclk,
            (p.sel || PH3[phase(cyc)]) ? (p.req && p.cfg && !p_cam) : p_cam);
      if (last_edge >= 0 && !opp_free) begin
        d = cyc - last_edge;
        if (r.opp) begin
          chk("clk_opp distance longer than the new period", d > PER[p.opp], 0);
          if (p.opp == last_opp) chk("clk_opp distance, level unchanged", d, PER[p.opp]);
        end else chk("clk_opp edge missing", d >= PER[p.opp], 0);
      end
      if (r.opp) begin last_edge = cyc; last_opp = p.opp; end
    end
    // cur_opp loaded at this edge: old level, phase, new level
    if (r.opp && p_rst && !opp_free) cov_change[p.opp][(cyc - rel_cyc) & 7][q.opp] = 1'b1;

    // sequencers: exactly one domain clock edge in the state CLK
    hd = {r.isp, r.otu};
    now_clk = s_clk & ~s_rst;
    if (use_seq && p_rst && rst_n && $time != t_rst)
      for (int i = 0; i < 2; i++) begin
        checks++;
        if (hd[i] && !p_pwr[i])           fail("domain clock edge while power is off", hd, p_pwr);
        if (r.opp && hd[i] !== p_clk[i])  fail("domain clock edge does not match clk_en", hd, p_clk);
        if (!r.opp && hd[i])              fail("domain clock edge without clk_opp edge", hd, 0);
        if (in_clk[i] && hd[i]) n_rstedge[i]++;
        if (in_clk[i] && !now_clk[i]) begin
          chk(from[i] ? "domain edges between reset assertion and clock stop or new release"
                      : "domain edges between clock start and reset release", n_rstedge[i], 1);
          if (lvl_at[i] != int'(q.opp)) cov_mixed++;
          if (from[i] && s_clk[i]) cov_soft++;
          else if (from[i])        cov_down[q.opp]++;
          else if (s_clk[i])       cov_up[q.opp]++;
        end
        if (!in_clk[i] && now_clk[i]) begin
          n_rstedge[i] = 0; from[i] = p_drst[i]; lvl_at[i] = q.opp;
        end
      end
    in_clk = (use_seq && rst_n && $time != t_rst) ? now_clk : 2'b00;

    // no word lost or repeated: both ends have counted the same number
    if ($time != t_rst) begin
      chk("words lost or repeated, opp/otu", l0.n_tx - l0.n_rx, 0);
      chk("words lost or repeated, otu/opp", l1.n_tx - l1.n_rx, 0);
      chk("words lost or repeated, opp/isp", l2.n_tx - l2.n_rx, 0);
      chk("words lost or repeated, isp/opp", l3.n_tx - l3.n_rx, 0);
      chk("words lost or repeated, otu/isp", l4.n_tx - l4.n_rx, 0);
      chk("words lost or repeated, isp/otu", l5.n_tx - l5.n_rx, 0);
      chk("ring 0 words lost or repeated", r0.sent - r0.got, 32'(r0.v0) + 32'(r0.va) + 32'(r0.vb));
      chk("ring 1 words lost or repeated", r1.sent - r1.got, 32'(r1.v0) + 32'(r1.va) + 32'(r1.vb));
    end
  endfunction

  int next_lo = 0, next_hi = 0;                 // one long phase, used once
  int tmode_c = 0, duty_c = 50;                 // settings of the running period: a change of the
                                                // duty cycle must not make one short period
  function automatic int width(input bit hi);
    int w;
    if (hi && next_hi != 0) begin w = next_hi; next_hi = 0; return w; end
    if (!hi && next_lo != 0) begin w = next_lo; next_lo = 0; return w; end
    if (hi) begin tmode_c = tmode; duty_c = duty; end
    case (tmode_c)
      0:       return T_NOM / 2;
      1:       return hi ? T_NOM * duty_c / 100 : T_NOM - T_NOM * duty_c / 100;
      default: return ($urandom_range(15) == 0) ? $urandom_range(200_000, 21_000)
                                                : $urandom_range(30_000, 21_000);
    endcase
  endfunction

  initial begin : engine
    process::self().srandom(99);
    wait (run_clk);
    forever begin
      cur_lo = width(0);
      #1 compare("after the falling edge");
      #(cur_lo - 1);
      compare("before the rising edge");
      before_edge();
      t_prev = t_rise; t_rise = $time; cyc++; clk_hi = 1'b1; cur_hi = width(1);
      clk = 1'b1;
      #1 after_edge(); compare("after the rising edge");
      #(cur_hi - 2) compare("before the falling edge");
      #1 t_fall = $time; clk_hi = 1'b0;
      clk = 1'b0;
    end
  end

  // ---------------------------------------------------------------- random sources
  bit rnd = 1'b0, rnd_raw = 1'b0;
  int w_low = 50;                               // how often the slow levels are chosen, in %
  int busy  = 4;                                // average clk_opp edges between two changes
  function automatic logic [1:0] rnd_opp();
    if ($urandom_range(99) < w_low) return 2'($urandom_range(1));
    return 2'($urandom_range(3, 2));
  endfunction
  initial begin
    process::self().srandom(1234);
    forever begin
      @(posedge clk_opp); #2;
      if (rnd) begin
        if ($urandom_range(busy) == 0) nxt.opp = rnd_opp();
        if ($urandom_range(busy) == 0) {nxt.otu, nxt.isp} = 2'($urandom);
        if ($urandom_range(busy) == 0) nxt.req = 1'($urandom);
        if ($urandom_range(2 * busy) == 0) nxt.cfg = ($urandom_range(3) != 0);
        if ($urandom_range(busy) == 0) nxt.sel = 1'($urandom);
        if ($urandom_range(3 * busy) == 0) nxt_dreq[0] = 1'($urandom);
        if ($urandom_range(8 * busy) == 0) nxt_dreq[1] = ($urandom_range(3) != 0);
        nxt_soft = {$urandom_range(20) == 0, $urandom_range(20) == 0};
        nxt_go = 8'($urandom) | 8'($urandom);
      end
    end
  end
  initial begin
    process::self().srandom(4321);
    forever begin
      @(posedge clk);
      if (rnd_raw) begin
        if ($urandom_range(1)) begin
          in_t keep;
          keep = raw;
          #($urandom_range(cur_hi / 2 - 1, 1)) raw = in_t'($urandom);
          #($urandom_range(cur_hi / 2 - 1, 1)) if ($urandom_range(1)) raw = keep;
        end
        @(negedge clk);
        if ($urandom_range(1)) begin
          #($urandom_range(cur_lo / 2 - 1, 1)) raw = in_t'($urandom);
          #($urandom_range(cur_lo / 2 - 1, 1)) if ($urandom_range(3) == 0) raw = in_t'($urandom);
        end
      end
    end
  end

  // ---------------------------------------------------------------- helpers
  string set_name = "";
  string part = "";
  function automatic bit want(input string name); return part == "" || part == name; endfunction
  bit    is_max;
  in_t   base;
  longint part_checks = 0;

  task automatic start_test(input string name);
    if (test_name != "init") $display("INFO    %0d checks", checks - part_checks);
    part_checks = checks;
    test_name = name;
    $display("INFO  t=%0t clk=%0d test: %s", $time, cyc, name);
  endtask
  // 2 ps after the k-th next rising clk edge
  task automatic step(input int k = 1);
    repeat (k) @(posedge clk);
    #2;
  endtask
  function automatic int phase(input int n); return (n - rel_cyc) & 7; endfunction
  task automatic settle(input in_t v);          // v has reached the DUT after 9 clocks at every level
    nxt = v;
    step(9);
  endtask
  // Let the flops load v at the next clk edge of phase ph (an edge that passes at the old level).
  task automatic load_at(input int ph, input in_t v, output int e);
    while (phase(cyc + 1) != ph) step();
    nxt = v;
    step();
    e = cyc;
  endtask
  task automatic set_rst(input logic v);
    t_rst = $time;
    if (v && !rst_n) rel_cyc = cyc + 2;
    rst_n = v;
  endtask
  task automatic edges(input string name, input int n, input logic [2:0] exp);
    rec_t r;
    r = rec(n);
    chk(name, {r.isp, r.otu, r.opp}, exp);
  endtask

  // ---------------------------------------------------------------- tests
  // After rst_n = 1: rst_sync_n at the 2nd edge, first clk_opp edge at the 10th.
  task automatic check_release(input logic [1:0] o);
    int c0;
    rec_t r;
    c0 = cyc;
    step(27);
    for (int k = 1; k <= 27; k++) begin
      r = rec(c0 + k);
      chk("release: rst_sync_n at the second edge", r.rst, k >= 2);
      if (k < 10)       chk("release: edge before the eighth", {r.isp, r.otu, r.opp}, 0);
      else if (k == 10) chk("release: eighth edge passes", {r.isp, r.otu, r.opp}, 3'b001);
      else              chk("release: edges after the first one", r.opp, PAT[o][(k - 2) % 8]);
      if (k <= 10)      chk("release: cam_xclk", r.cam, 0);
    end
  endtask

  int cov_rst_hi [4] = '{4{0}};                 // reset while clk_opp, otu, isp, cam is high
  // rst_n falls off ps after a rising edge and stays low for len ps
  task automatic reset_pulse(input int off, input int len);
    logic [2:0] g;
    @(posedge clk);
    #(off);
    g = {clk_isp, clk_otu, clk_opp};
    if (clk_opp) cov_rst_hi[0]++;
    if (clk_otu) cov_rst_hi[1]++;
    if (clk_isp) cov_rst_hi[2]++;
    if (cam_xclk) cov_rst_hi[3]++;
    set_rst(1'b0);
    #1 chk("reset: rst_sync_n and cam_xclk 0 at once", {rst_sync_n, cam_xclk}, 0);
    if (off + 1 < cur_hi)
      chk("reset: running pulse is not cut", {clk_isp, clk_otu, clk_opp}, g);
    if (len > 1) #(len - 1);
    set_rst(1'b1);
  endtask

  task automatic t_reset();
    int  offs [6], lens [5], len, pos;
    in_t v;
    start_test("reset without a clock, release, first edge");
    #100_000;
    chk("reset values before the first clk edge", {rst_sync_n, cam_xclk, clk_isp, clk_otu, clk_opp}, 0);
    armed = 1'b1;
    run_clk = 1'b1;
    nxt = base;
    step(40);
    for (int k = 0; k < 40; k++) chk("clock runs in reset", rec(cyc - k), 0);
    #5000 set_rst(1'b1);
    check_release(base.opp);

    if (part != "" && part != "reset") return;
    start_test("reset at every phase of every clock");
    offs = '{1, T_NOM / 4, T_NOM / 2 - 2, T_NOM / 2 + 1, T_NOM * 3 / 4, T_NOM - 3};
    lens = '{1, 100, T_NOM / 2 + 7, T_NOM + 11, 5 * T_NOM + 13};
    for (int o = 0; o < 4; o++)
      for (int off = 0; off < 6; off++)
        for (int l = 0; l < 5; l++)
          for (int ph = 0; ph < 8; ph++) begin
            v = is_max ? in_t'({2'(o), 4'b1111}) : in_t'({2'(o), 4'($urandom)});
            v.sel = 1'($urandom);
            nxt = v;
            step(9 + $urandom_range(1));
            while (phase(cyc + 1) != ph) step();
            len = lens[l];
            pos = (offs[off] + len) % (2 * (T_NOM / 2));
            if (pos == 0 || pos == T_NOM / 2) len += 2;     // never exactly at a clk edge
            reset_pulse(offs[off], len);
            check_release(v.opp);
          end

    start_test("reset with random length and release phase");
    repeat (400) begin
      v = in_t'($urandom);
      nxt = v;
      step($urandom_range(30, 9));
      len = $urandom_range(6 * T_NOM, 1);
      pos = $urandom_range(T_NOM - 3, 1);
      if ((pos + len) % (T_NOM / 2) == 0) len++;
      reset_pulse(pos, len);
      check_release(v.opp);
    end
    for (int i = 0; i < 4; i++) chk("stimulus: reset in the high phase of every clock", cov_rst_hi[i] > 5, 1);

    // several pulses before the release is finished, and a stopped clk
    repeat (100) begin
      step(3);
      repeat ($urandom_range(5, 2)) reset_pulse($urandom_range(T_NOM / 2 - 5, 1), $urandom_range(T_NOM / 2 - 5, 1) + T_NOM / 2 * 2 * $urandom_range(1));
      check_release(nxt.opp);
      step(4);
      next_lo = 600_000;
      @(negedge clk);
      #100_000 set_rst(1'b0);
      #1 chk("reset with clk stopped", {rst_sync_n, cam_xclk, clk_isp, clk_otu, clk_opp}, 0);
      #100_000 set_rst(1'b1);
      #100_000 chk("release needs clk", rst_sync_n, 0);
      check_release(nxt.opp);
    end
  endtask

  task automatic t_speed();
    int s;
    rec_t r;
    start_test("speed levels");
    for (int o = 0; o < 4; o++) begin
      settle(in_t'({base.sel, 2'(o), 4'b1100}));
      step(9);
      s = cyc;
      step(256);
      for (int k = 1; k <= 256; k++) begin
        r = rec(s + k);
        chk("level: edge position", {r.isp, r.otu, r.opp}, {3{PAT[o][phase(s + k)]}});
      end
      s = 0;
      for (int k = 0; k < 256; k++) s += int'(rec(cyc - k).opp);
      chk("level: edges in 256 clocks", s, (o == 0) ? 32 : (o == 1) ? 64 : (o == 2) ? 128 : 256);
    end
    settle(base);
  endtask

  // All level changes at every reachable phase, with every change of the two domain enables
  task automatic t_change();
    int  e, d, n, cases;
    in_t a, b;
    start_test("level changes and enable switches at every phase");
    cases = 0;
    for (int o = 0; o < 4; o++)
      for (int ph = 0; ph < 8; ph++)
        if (PAT[o][ph])
          for (int w = 0; w < 4; w++)
            for (int x = 0; x < 16; x++) begin
              cq = (x[0]) ? 300 : 0;
              a = in_t'({base.sel, 2'(o), x[3:2], base.req, base.cfg});
              b = in_t'({base.sel, 2'(w), x[1:0], base.req, base.cfg});
              settle(a);
              load_at(ph, b, e);
              d = DIST[w][ph];
              n = PER[w];
              step(d + n);
              edges("change: edge that loads the new setting", e, {a.isp, a.otu, 1'b1});
              for (int k = 1; k <= d + n; k++)
                edges("change: edges after it", e + k,
                      (k == d || k == d + n) ? {b.isp, b.otu, 1'b1} : 3'b000);
              cases++;
            end
    chk("stimulus: 15 phases x 4 levels x 16 enable changes", cases, 960);
    cq = 0;
    settle(base);
  endtask

  // cam_xclk at clk edge k: enabled by edge e, disabled by edge s, selection x
  function automatic logic cam_exp(input logic x, input int e, input int s, input int k);
    int w, first, last;
    logic v;
    w     = x ? 1 : 4;
    first = e + (x ? 1 : TICK3[phase(e) & 3]);  // first change
    last  = s + (x ? 1 : TICK3[phase(s) & 3]);  // first change after the stop: always to 0
    if (k < first || k >= last) return 1'b0;
    v = (((k - first) / w) & 1) == 0;
    return v;
  endfunction
  int cov_cam [2][8][8];                        // [selection][start phase][stop phase]
  int cov_last [2] = '{0, 0};                   // stops inside a high phase
  task automatic cam_window(input logic x, input int e, input int s);
    for (int k = e; k <= s + 11; k++)
      chk("cam_xclk after start and stop", rec(k).cam, cam_exp(x, e, s, k));
    cov_cam[x][phase(e)][phase(s)]++;
    if (cam_exp(x, e, s, s)) cov_last[x]++;
  endtask

  task automatic t_cam();
    int  e, s, e2, c0, f, n, high;
    longint t0;
    in_t off, on;
    logic sx;
    start_test("camera clock start and stop, 3 and 12 MHz");
    for (int x = 0; x < 2; x++)
      for (int o = 0; o < 4; o++)
        for (int ph = 0; ph < 8; ph++)
          if (PAT[o][ph])
            for (int why = 0; why < 3; why++)    // otu_req, cfg_cam_xclk_en or both switch
              for (int j = 1; j <= ((o == 3) ? 20 : 9); j++) begin
                off = in_t'({1'(x), 2'(o), base.otu, base.isp, why == 1, why == 0});
                on  = off; on.req = 1'b1; on.cfg = 1'b1;
                if (j & 1) off.sel = !off.sel;   // selection changes together with the start
                settle(off);
                off.sel = on.sel;
                load_at(ph, on, e);
                step((j - 1) * PER[o]);
                load_at((ph + j * PER[o]) & 7, off, s);
                step(12);
                chk("stimulus: stop position", s - e, j * PER[o]);
                cam_window(1'(x), e, s);
              end
    // start at OPP3, change the level, stop there: all distances at the slow levels
    for (int x = 0; x < 2; x++)
      for (int o = 0; o < 4; o++)
        for (int ph = 0; ph < 8; ph++)
          for (int a = 1; a <= 8; a++) begin
            off = in_t'({1'(x), 2'b11, base.otu, base.isp, 2'b00});
            on  = off; on.req = 1'b1; on.cfg = 1'b1;
            settle(off);
            load_at(ph, on, e);
            on.opp = 2'(o); off.opp = 2'(o);
            if (a > 1) step(a - 1);
            load_at((ph + a) & 7, on, e2);
            load_at((ph + a + DIST[o][(ph + a) & 7]) & 7, off, s);
            step(12);
            cam_window(1'(x), e, s);
          end
    for (int x = 0; x < 2; x++) begin
      for (int i = 0; i < 8; i++)
        for (int k = 0; k < 8; k++) chk("stimulus: every start and stop phase", cov_cam[x][i][k] > 0, 1);
      chk("stimulus: stop inside a high phase", cov_last[x] > 50, 1);
    end

    start_test("camera clock selection changes while the clock is off");
    for (int o = 0; o < 4; o++)
      for (int why = 0; why < 3; why++) begin
        settle(in_t'({base.sel, 2'(o), base.otu, base.isp, why == 1, why == 2}));
        step(9);
        n = cam_total;
        repeat (40) begin
          sx = !q.sel;
          nxt.sel = sx;
          @(posedge clk_opp); #2;
          chk("stimulus: selection reaches the DUT", cfg_cam_xclk_sel, sx);
          chk("cam_xclk stays 0", cam_xclk, 0);
        end
        step(9);
        chk("no cam_xclk edge while off", cam_total - n, 0);
      end

    start_test("camera clock frequency, duty cycle, independence of level and domain clocks");
    for (int x = 0; x < 2; x++)
      for (int ph = 0; ph < 8; ph++) begin
        settle(in_t'({1'(x), 2'b11, 4'b0000}));
        step(9);
        load_at(ph, in_t'({1'(x), 2'b11, 4'b0011}), e);
        f = e + (x ? 1 : TICK3[ph & 3]);
        while (cyc < f - 1) step();
        c0 = cam_total;
        t0 = $time;
        high = 0;
        repeat (2000) begin
          nxt.opp = 2'($urandom);
          {nxt.otu, nxt.isp} = 2'($urandom);
          step(1);
          if (cam_xclk === 1'b1) high++;
          chk("cam_xclk level while running", cam_xclk, x ? (((cyc - f) & 1) == 0) : (((cyc - f) & 7) < 4));
          if (!x && (cyc - f) % 4 == 0) chk("3 MHz: changes at div_cnt[1:0] = 3", phase(cyc) & 3, 3);
        end
        chk("cam_xclk: periods in 2000 clocks", cam_total - c0, x ? 1000 : 250);
        chk("cam_xclk: high for half of the time", high, 1000);
        // 12 MHz: 1000 x 83.332 ns, 3 MHz: 250 x 333.328 ns
        chk("cam_xclk: ps for these periods", 32'($time - t0), 83_332_000);
      end

    // Not allowed by spec 2.2. The formula of 5.4 still holds, the length of the phases does not.
    start_test("camera clock selection changes while running");
    sel_free = 1'b1;
    repeat (12_000) begin
      nxt = in_t'($urandom);
      if ($urandom_range(3) != 0) {nxt.req, nxt.cfg} = 2'b11;
      step($urandom_range(6, 1));
    end
    nxt.req = 1'b0;
    step(20);
    sel_free = 1'b0;
    settle(base);
  endtask

  // Inputs change in the high phase of clk, also away from clk_opp edges: no effect on the
  // running pulse, new value from the next clk edge on.
  task automatic t_high();
    int  xs [3], e, d, n;
    in_t a, b;
    start_test("inputs change in the high phase of clk");
    xs = '{3, T_NOM / 4, T_NOM / 2 - 2};
    opp_free = 1'b1;
    raw = base;
    use_raw = 1'b1;
    for (int o = 0; o < 4; o++)
      for (int ph = 0; ph < 8; ph++)
        for (int w = 0; w < 4; w++)
          for (int x = 0; x < 16; x++)
            for (int i = 0; i < 3; i++) begin
              if ($urandom_range(2) != 0 && w != o) continue;     // level changes: a third is enough
              a = in_t'({base.sel, 2'(o), x[3:2], base.req, base.cfg});
              b = in_t'({base.sel, 2'(w), x[1:0], base.req, base.cfg});
              step();
              @(negedge clk);
              #100 raw = a;
              while (phase(cyc + 1) != ph) step();
              @(posedge clk);
              e = cyc;
              #(xs[i]) raw = b;
              #1;
              chk("high phase: running pulse unchanged", {clk_isp, clk_otu, clk_opp}, PAT[o][ph] ? {a.isp, a.otu, 1'b1} : 3'b000);
              d = DIST[w][ph];
              n = PER[w];
              repeat (d + n) @(posedge clk);
              #2;
              edges("high phase: edge before the change", e, PAT[o][ph] ? {a.isp, a.otu, 1'b1} : 3'b000);
              for (int k = 1; k <= d + n; k++)
                edges("high phase: edges after the change", e + k, (k == d || k == d + n) ? {b.isp, b.otu, 1'b1} : 3'b000);
            end
    // a pulse that ends inside the high phase has no effect at all
    raw = '0;
    raw.opp = 2'b11;
    step(3);
    repeat (300) begin
      @(posedge clk);
      e = cyc;
      #($urandom_range(5000, 1)) raw.otu = !raw.otu; raw.isp = !raw.isp;
      #($urandom_range(15000, 1)) raw.otu = !raw.otu; raw.isp = !raw.isp;
      step(2);
      for (int k = 0; k <= 2; k++) edges("high phase: short input pulse", e + k, {raw.isp, raw.otu, 1'b1});
      {raw.otu, raw.isp} = 2'($urandom);
      step(1);
    end
    use_raw = 1'b0;
    step(20);
    opp_free = 1'b0; last_edge = -1;
    settle(base);
  endtask

  // Sequencer i, level changes from o to w at clk_opp edge pos of a power-up and power-down
  task automatic seq_case(input int i, input int pw, input int o, input int w, input int pos);
    int u, e;
    logic [1:0] h;
    rec_t r;
    u = pw + 5;                                 // edge that loads req = 0
    nxt.opp = 2'(o);
    step(9);
    nxt_dreq[i] = 1'b1;
    for (int k = 0; k <= u + 6; k++) begin      // edge 0 loads req = 1
      if (k == pos) nxt.opp = 2'(w);
      if (k == u) nxt_dreq[i] = 1'b0;
      @(posedge clk_opp); #2;
      r = rec(cyc);
      h = {r.isp, r.otu};
      chk("sequence: domain clock edges", h[i], (k >= pw + 2) && (k <= u + 3));
      chk("sequence: {pwr_en, clk_en, dom_rst_n} after each edge", {s_pwr[i], s_clk[i], s_rst[i]},
          {(k >= 1) && (k <= u + 3), (k >= pw + 1) && (k <= u + 2), (k >= pw + 2) && (k <= u + 1)});
      if (k == u + 1) chk("sequence: domain counter", i ? dom_isp.n_q : dom_otu.n_q, 4);
    end
  endtask

  task automatic t_seq();
    int s;
    start_test("pmu_pwr_seq on clk_opp, level change at every edge of a sequence");
    nxt = '0; nxt.sel = base.sel; nxt.opp = base.opp; nxt.req = base.req; nxt.cfg = base.cfg;
    step(20);
    use_seq = 1'b1;
    for (int o = 0; o < 4; o++)
      for (int w = 0; w < 4; w++) begin
        for (int pos = 0; pos <= 12; pos++) seq_case(0, 1, o, w, pos);
        for (int pos = 0; pos <= 26; pos++) seq_case(1, 15, o, w, pos);
      end
    chk("stimulus: level change inside the state CLK", cov_mixed > 20, 1);
    start_test("pmu_pwr_seq on clk_opp, random");
    cq = 300;
    rnd = 1'b1;
    repeat (300) begin
      step($urandom_range(is_max ? 1500 : 700, 200));
      if ($urandom_range(2) == 0) reset_pulse($urandom_range(T_NOM / 2 - 5, 1), $urandom_range(T_NOM / 2 - 5, 1));
    end
    rnd = 1'b0;
    cq = 0;
    nxt_dreq = '0; nxt_soft = '0;
    step(200);
    chk("both domains off", s_off, 2'b11);
    use_seq = 1'b0;
    for (int o = 0; o < 4; o++) begin
      chk("stimulus: power-up at every level", cov_up[o] > 10, 1);
      chk("stimulus: power-down at every level", cov_down[o] > 10, 1);
    end
    chk("stimulus: soft resets", cov_soft > 10, 1);
    nxt_go = '1;
    settle(base);
  endtask

  int w0 [8];
  task automatic snap(); w0 = '{l0.words, l1.words, l2.words, l3.words, l4.words, l5.words, r0.words, r1.words}; endtask
  task automatic report_words(input string name);
    int w [8];
    w = '{l0.words, l1.words, l2.words, l3.words, l4.words, l5.words, r0.words, r1.words};
    for (int i = 0; i < 8; i++) begin w[i] -= w0[i]; chk("stimulus: enough words", w[i] > 500, 1); end
    $display("INFO    %s: words opp>otu %0d, otu>opp %0d, opp>isp %0d, isp>opp %0d, otu>isp %0d, isp>otu %0d, rings %0d %0d",
             name, w[0], w[1], w[2], w[3], w[4], w[5], w[6], w[7]);
  endtask

  task automatic t_data();
    start_test("data between the clocks, random levels and enables");
    snap();
    rnd = 1'b1;
    step(400_000);
    busy = 0;                                   // everything may change at every edge
    step(150_000);
    busy = is_max ? 12 : 2;
    cq = 300;
    step(100_000);
    cq = 0;
    rnd = 1'b0;
    report_words("50 % input clock");
    // all words arrive when everything runs
    nxt = '{sel: base.sel, opp: 2'b11, otu: 1'b1, isp: 1'b1, req: 1'b0, cfg: 1'b0};
    nxt_go = 8'b1000_0000;                      // ring 0 drains, ring 1 fills and stalls
    step(40);
    chk("ring 0 empty", r0.sent - r0.got, 0);
    nxt_go = 8'b0100_0000;
    step(40);
    chk("ring 1 empty", r1.sent - r1.got, 0);
    nxt_go = '1;
    settle(base);
  endtask

  task automatic t_duty();
    int duties [6] = '{10, 25, 40, 60, 75, 90};
    start_test("other input clocks: duty cycle 10 to 90 %, jitter, long phases");
    snap();
    rnd = 1'b1;
    tmode = 1;
    for (int i = 0; i < 6; i++) begin duty = duties[i]; step(20_000); end
    tmode = 2;
    step(20_000);
    rnd = 1'b0;
    report_words("other input clocks");
    start_test("inputs change at any time, all input clocks");
    opp_free = 1'b1;
    use_raw = 1'b1;
    rnd_raw = 1'b1;
    for (int i = 0; i < 6; i++) begin tmode = 1; duty = duties[i]; step(20_000); end
    tmode = 2;
    step(30_000);
    tmode = 0;
    step(30_000);
    rnd_raw = 1'b0;
    step(2);
    use_raw = 1'b0;
    step(20);
    opp_free = 1'b0; last_edge = -1;
    nxt_go = '1;
    settle(base);
  endtask

  task automatic t_mix();
    start_test("random traffic with resets");
    rnd = 1'b1;
    repeat (400) begin
      step($urandom_range(is_max ? 300 : 60, 1));
      reset_pulse($urandom_range(T_NOM / 2 - 5, 1), $urandom_range(T_NOM / 2 - 5, 1) + 2 * (T_NOM / 2) * $urandom_range(3));
    end
    step(100);
    rnd = 1'b0;
    nxt_go = '1;
    settle(base);
  endtask

  task automatic t_stop();
    start_test("clk stops for a long time in both phases");
    for (int k = 0; k < 64; k++) begin
      nxt = in_t'({1'($urandom), 2'($urandom), 4'b1111});
      step(8 + k % 8);
      next_hi = 1_000_000;
      step(3);
      next_lo = 1_000_000;
      step(3);
    end
    settle(base);
  endtask

  // Spec 5.3: all three gates are fed by clk directly. One gated clock is held at 0 from outside;
  // the other two must go on. This is the last test, because the held clock breaks all other checks.
  task automatic t_feed();
    int n [3];
    start_test("gates fed by clk directly, not one after the other");
    opp_free = 1'b1;
    raw = in_t'(7'b1_11_1111);
    use_raw = 1'b1;
    step(20);
    @(negedge clk);
    #100 held = 1'b1;
    data_on = 1'b0;
    armed = 1'b0;
    for (int o = 0; o < 4; o++)
      for (int i = 0; i < 3; i++) begin
        raw.opp = 2'(o);
        repeat (9) @(negedge clk);
        #100;
        case (i)
          0: force clk_opp = 1'b0;
          1: force clk_otu = 1'b0;
          default: force clk_isp = 1'b0;
        endcase
        repeat (9) @(negedge clk);
        #100 n = '{m_opp.total, m_otu.total, m_isp.total};
        repeat (64) @(negedge clk);
        #100;
        chk("feed: clk_opp edges in 64 clocks", m_opp.total - n[0], (i == 0) ? 0 : 64 / PER[o]);
        chk("feed: clk_otu edges in 64 clocks", m_otu.total - n[1], (i == 1) ? 0 : 64 / PER[o]);
        chk("feed: clk_isp edges in 64 clocks", m_isp.total - n[2], (i == 2) ? 0 : 64 / PER[o]);
        release clk_opp;
        release clk_otu;
        release clk_isp;
      end
  endtask

  // ---------------------------------------------------------------- main
  bit finished = 1'b0;
  int seed;

  task automatic finish_now();
    if (!finished) begin
      finished = 1'b1;
      $display("INFO  set=%s clocks=%0d checks=%0d errors=%0d", set_name, cyc, checks, errors);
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
      process::self().srandom(seed);
      if ($test$plusargs("VCD")) begin
        $dumpfile({"pmu_clk_gen_", set_name, ".vcd"});
        $dumpvars(0, tb_pmu_clk_gen);
      end
      use_model = !$test$plusargs("NOMODEL");
      is_max = (set_name == "max");
      base   = is_max ? in_t'(7'b1_11_1111) : in_t'(7'b0_00_0000);
      w_low  = is_max ? 20 : 80;
      busy   = is_max ? 12 : 2;
      $display("INFO  set=%s seed=%0d model=%0d", set_name, seed, use_model);
      opp_free = 1'b0;
      void'($value$plusargs("PART=%s", part));
      t_reset();
      if (want("speed"))  t_speed();
      if (want("change")) t_change();
      if (want("cam"))    t_cam();
      if (want("high"))   t_high();
      if (want("seq"))    t_seq();
      if (want("data"))   t_data();
      if (want("duty"))   t_duty();
      if (want("mix"))    t_mix();
      if (want("stop"))   t_stop();
      if (part == "") begin
        for (int o = 0; o < 4; o++)
          for (int ph = 0; ph < 8; ph++)
            for (int w = 0; w < 4; w++)
              if (PAT[o][ph]) chk("stimulus: level change at every phase", cov_change[o][ph][w], 1);
        chk("stimulus: complete cam_xclk high phases, 3 and 12 MHz", cov_high[0] > 1000 && cov_high[1] > 1000, 1);
        chk("stimulus: clk_gate with all input changes", g_seen, 16'hffff);
      end
      if (want("feed"))   t_feed();
      start_test("end");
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
