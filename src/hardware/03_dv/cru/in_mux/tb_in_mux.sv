// Self-checking unit testbench for `in_mux`.
// Every expected value comes from 00_spec/cru/in_mux/in_mux.md.
//
//   +SET=min  pins and data 0 as the base pattern, smallest legal timing, small frames
//   +SET=max  data 4'hF, long vsync, large gaps, larger frames
//   +VCD      write waves to in_mux_<set>.vcd
//
// Four layers of checking:
//   1. Directed checks (chk) with literal values, edge by edge (spec 4, output diagram).
//   2. A reference model, compared with every output 0.5 ns after each clk edge and 0.5 ns
//      before the next one, and otu_* also shortly after every pin change.
//   3. A frame_start scoreboard fed by the pin driver, not by the model: every active edge of
//      vsync gives one pulse, at the second clk edge after it, and there is no other pulse.
//   4. A monitor: registered outputs change only at a clk edge or at reset.
//
// No races: every input change goes through dly(), which never lands on a rising clk edge or
// on a compare time; drv() and the other drivers check this again.

`timescale 1ps/1ps

module tb_in_mux;

  localparam int      T         = 20_000;       // clk period in ps
  localparam int      SETTLE    = 100;          // time allowed for a combinational path, ps
  localparam int      CMP       = 500;          // compare time after and before a clk edge
  localparam longint  TIMEOUT   = 64'd100_000_000_000;  // 100 ms
  localparam int      MAX_PRINT = 40;

  // ---------------------------------------------------------------- DUT signals
  logic       clk = 1'b0;
  bit         clk_en = 1'b0;
  logic       rst_n = 1'b1;
  logic [3:0] pix_in = '0;
  logic       href = 1'b0, vsync = 1'b0, cam_pclk = 1'b0;
  logic       cfg_ov_mode = 1'b1, cfg_vsync_pol = 1'b0;
  wire  [3:0] otu_pix, spu_pix;
  wire        otu_href, otu_vsync, otu_pclk, spu_href, spu_vsync, frame_start;

  in_mux dut (
    .clk(clk), .rst_n(rst_n),
    .pix_in(pix_in), .href(href), .vsync(vsync), .cam_pclk(cam_pclk),
    .cfg_ov_mode(cfg_ov_mode), .cfg_vsync_pol(cfg_vsync_pol),
    .otu_pix(otu_pix), .otu_href(otu_href), .otu_vsync(otu_vsync), .otu_pclk(otu_pclk),
    .spu_pix(spu_pix), .spu_href(spu_href), .spu_vsync(spu_vsync),
    .frame_start(frame_start)
  );

  // Bit order used everywhere below: {pclk, vsync, href, pix[3:0]}
  wire [6:0] pins = {cam_pclk, vsync, href, pix_in};
  wire [6:0] otu  = {otu_pclk, otu_vsync, otu_href, otu_pix};
  wire [5:0] spu  = {spu_vsync, spu_href, spu_pix};

  longint t_edge = 0;                           // time of the last rising clk edge
  int     cyc    = 0;                           // number of rising clk edges so far
  always begin
    #(T / 2);
    if (clk_en) begin
      t_edge = $time;
      cyc++;
      clk = 1'b1;
      #(T / 2);
      clk = 1'b0;
    end
  end

  // ---------------------------------------------------------------- bookkeeping
  int    errors = 0, checks = 0;
  string set_name = "", test_name = "init";
  bit    is_max = 1'b0, started = 1'b0, finished = 1'b0;
  int    n_pulse [2][2];                        // [mode][polarity]
  int    n_frame [2][2];

  function automatic void fail(input string name, input logic [31:0] act, input logic [31:0] exp);
    errors++;
    if (errors <= MAX_PRINT)
      $display("ERROR t=%0t [%s] mode=%b pol=%b %s expected=%h actual=%h", $time, test_name,
               cfg_ov_mode, cfg_vsync_pol, name, exp, act);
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

  // ---------------------------------------------------------------- reference model
  logic [5:0] m_spu;
  logic [2:0] m_v;                              // vsync sampled at the last three edges
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      m_spu <= '0;
      m_v   <= '0;
    end else begin
      m_spu <= (cfg_ov_mode === 1'b0) ? pins[5:0] : 6'h00;
      m_v   <= {m_v[1:0], vsync};
    end

  function automatic logic [6:0] exp_otu();
    return (cfg_ov_mode === 1'b1) ? pins : 7'h00;
  endfunction
  function automatic logic exp_fs();            // newer sample active, older one not
    return (m_v[1] !== cfg_vsync_pol) && (m_v[2] === cfg_vsync_pol);
  endfunction

  function automatic void compare_model();
    chk("(model) otu {pclk,vsync,href,pix}", 32'(otu), 32'(exp_otu()));
    if (started) begin
      chk("(model) spu {vsync,href,pix}", 32'(spu), 32'(m_spu));
      chk("(model) frame_start", 32'(frame_start), 32'(exp_fs()));
    end
  endfunction

  always @(posedge clk) begin
    #(CMP) compare_model();
    #(T - 2 * CMP) compare_model();
  end

  longint t_in = 0;                             // last input change
  always @(pins or cfg_ov_mode) begin
    #(SETTLE);
    while ($time - t_in < SETTLE) #(SETTLE);
    chk("otu after a pin change", 32'(otu), 32'(exp_otu()));
  end

  // ---------------------------------------------------------------- frame_start scoreboard
  int fs_q [$];                                 // value of cyc while the pulse must be high
  always @(posedge clk) begin
    #(CMP);
    if (started) begin
      automatic bit e = (fs_q.size() > 0 && fs_q[0] == cyc);
      chk("(scoreboard) frame_start", 32'(frame_start), 32'(e));
      if (e) begin
        void'(fs_q.pop_front());
        n_pulse[cfg_ov_mode][cfg_vsync_pol]++;
      end else if (fs_q.size() > 0 && fs_q[0] < cyc) begin
        fail("testbench: old scoreboard entry", 32'(fs_q[0]), 32'(cyc));
        void'(fs_q.pop_front());
      end
    end
  end

  // ---------------------------------------------------------------- monitor
  longint t_reg = 0;                            // last clk edge or reset
  always @(posedge clk or negedge rst_n) t_reg = $time;
  always @(spu or frame_start)
    if (started) begin
      checks++;
      if ($time - t_reg > SETTLE)
        fail("spu_* or frame_start changed away from a clk edge or reset",
             32'({spu, frame_start}), 32'({m_spu, exp_fs()}));
    end

  // ---------------------------------------------------------------- drivers
  function automatic bit bad_time(input longint t);
    automatic longint p = (t - t_edge) % T;
    if (!clk_en && t - t_edge > T) return 1'b0; // clk is stopped
    return p == 0 || p == CMP || p == T - CMP;
  endfunction

  task automatic dly(input int d);              // wait about d ps, end at a safe time
    automatic int e = d;
    while (bad_time($time + e)) e++;
    #(e);
  endtask

  function automatic void in_change();
    if (bad_time($time)) fail("testbench: input change at an unsafe time", 0, 0);
    t_in = $time;
  endfunction

  function automatic void drv(input logic [6:0] v);
    in_change();
    if (rst_n === 1'b1 && clk_en && v[5] !== vsync && v[5] !== cfg_vsync_pol) begin
      fs_q.push_back(cyc + 2);
      n_frame[cfg_ov_mode][cfg_vsync_pol]++;
    end
    {cam_pclk, vsync, href, pix_in} = v;
  endfunction

  task automatic at_clk(input int d, input logic [6:0] v);  // d ps after the next clk edge
    @(posedge clk);
    dly(d);
    drv(v);
  endtask

  task automatic clocks(input int n);           // ends 1 ns after the n-th edge
    repeat (n) @(posedge clk);
    dly(1000);
  endtask

  // Only called while vsync has been steady for at least 3 clocks (spec 2.2: only in SLEEP).
  function automatic void cfg(input logic ov, input logic pol);
    in_change();
    cfg_ov_mode   = ov;
    cfg_vsync_pol = pol;
  endfunction

  task automatic rst_on();                      // asynchronous, checked without a clock edge
    in_change();
    started = 1'b1;
    fs_q.delete();
    rst_n = 1'b0;
    #1;
    chk("spu_* in reset", 32'(spu), 0);
    chk("frame_start in reset", 32'(frame_start), 0);
  endtask

  // The caller keeps vsync steady for 3 clocks. The false pulse of spec 5 is expected here.
  function automatic void rst_off();
    in_change();
    rst_n = 1'b1;
    if (clk_en && vsync === 1'b1 && cfg_vsync_pol === 1'b0) fs_q.push_back(cyc + 2);
  endfunction

  task automatic clk_off();
    @(negedge clk);
    #137 clk_en = 1'b0;
    #(T);
  endtask
  task automatic clk_on();
    #137;
    while (($time - t_edge) % (T / 2) == 0) #1;
    clk_en = 1'b1;
  endtask

  // Go to a mode and polarity in the legal way: vsync steady, and end at the idle level.
  task automatic setup(input logic ov, input logic pol, input logic [3:0] p = 4'h0);
    clocks(4);
    cfg(ov, pol);
    clocks(4);
    drv({1'b0, pol, 1'b0, p});
    clocks(4);
  endtask

  int last_piece = -1000;                       // cyc of the last 4-bit piece

  typedef enum int {PT_SET, PT_WALK, PT_ASYM, PT_RAND} pat_t;
  function automatic logic [3:0] pat(input pat_t k, input int i);
    case (k)
      PT_SET:  return is_max ? 4'hF : 4'h0;
      PT_WALK: return 4'(1 << (i % 4));
      PT_ASYM: return (i % 3 == 0) ? 4'h1 : (i % 3 == 1) ? 4'hB : 4'h4;
      default: return 4'($urandom());
    endcase
  endfunction

  // One direct frame. d < 0: a new random delay after the clk edge for every change.
  function automatic int dd(input int d);
    return (d >= 0) ? d : $urandom_range(T - 1, 1);
  endfunction
  task automatic frame_d(input int w, input int h, input int vs, input int front, input int hgap,
                         input bit holes, input pat_t k, input int d);
    automatic logic a = ~cfg_vsync_pol;
    automatic int n = 0;
    while (cyc < last_piece + 32 - 1) @(posedge clk);
    at_clk(dd(d), {1'b0, a, 1'b0, pat(k, 0)});
    repeat (vs - 1) at_clk(dd(d), {1'b0, a, 1'b0, pat(k, 1)});
    at_clk(dd(d), {1'b0, ~a, 1'b0, pat(k, 2)});
    repeat (front - 1) @(posedge clk);
    while (cyc < last_piece + 96 - 1) @(posedge clk);
    for (int y = 0; y < h; y++) begin
      for (int x = 0; x < w; x++) begin
        if (holes) repeat ($urandom_range(2)) at_clk(dd(d), {1'b0, ~a, 1'b0, pat(k, n)});
        at_clk(dd(d), {1'b0, ~a, 1'b1, pat(k, n)});
        last_piece = cyc;
        n++;
      end
      repeat (hgap) at_clk(dd(d), {1'b0, ~a, 1'b0, pat(k, n)});
    end
  endtask

  // One camera frame: data changes at the falling edge of cam_pclk; hp = half period in ps,
  // unrelated to clk. All lengths in cam_pclk periods.
  task automatic pclk1(input int hp, input logic [5:0] v);
    dly(hp); drv({1'b0, v});
    dly(hp); drv({1'b1, v});
  endtask
  task automatic frame_c(input int w, input int h, input int vs, input int front, input int hgap,
                         input pat_t k, input int hp);
    automatic logic a = ~cfg_vsync_pol;
    automatic int n = 0;
    // The source rules are in clk periods: at least 2 clocks of vsync, 32 and 96 clocks of gap.
    automatic int vsn = (vs * 2 * hp < 2 * T + 4) ? (2 * T + 4) / (2 * hp) + 1 : vs;
    while (cyc < last_piece + 33) pclk1(hp, {~a, 1'b0, pat(k, 0)});
    repeat (vsn) pclk1(hp, {a, 1'b0, pat(k, 1)});
    repeat (front) pclk1(hp, {~a, 1'b0, pat(k, 2)});
    while (cyc < last_piece + 97) pclk1(hp, {~a, 1'b0, pat(k, 2)});
    for (int y = 0; y < h; y++) begin
      for (int x = 0; x < w; x++) begin
        pclk1(hp, {~a, 1'b1, pat(k, n)});
        n++;
      end
      last_piece = cyc;
      repeat (hgap) pclk1(hp, {~a, 1'b0, pat(k, n)});
    end
  endtask

  task automatic drained(input string name);    // wait until all expected pulses were seen
    clocks(5);
    chk({name, ": every frame gave its pulse"}, 32'(fs_q.size()), 0);
  endtask

  // ================================================================ tests
  // No clock at all: otu_* already works, spu_* and frame_start are 0 as soon as rst_n falls.
  task automatic t_power_on();
    start_test("power-on, no clock");
    for (int v = 0; v < 128; v++) begin
      #1000 drv(7'(v));
      #(SETTLE) chk("otu before reset, no clock", 32'(otu), 32'(v));
    end
    #1000 rst_on();
    for (int m = 0; m < 4; m++) begin
      #1000 cfg(m[1], m[0]);
      for (int v = 0; v < 128; v++) begin
        #1000 drv(7'(v));
        #(SETTLE);
        chk("otu in reset, no clock", 32'(otu), m[1] ? 32'(v) : 32'h0);
        chk("spu in reset, no clock", 32'(spu), 0);
        chk("frame_start in reset, no clock", 32'(frame_start), 0);
      end
    end
    // A clock during reset changes nothing.
    #1000 cfg(1'b0, 1'b0);
    drv(7'h7F);
    clk_on();
    repeat (4) begin
      @(posedge clk);
      #(CMP);
      chk("spu in reset, clock running", 32'(spu), 0);
      chk("frame_start in reset, clock running", 32'(frame_start), 0);
    end
    dly(1000); drv(7'h00);
    clocks(1);
    rst_off();
    clocks(4);
  endtask

  // Spec 4, output diagram: vsync changes before edge 1 and is active for 2 clocks.
  task automatic t_diagram();
    start_test("output diagram, edge by edge");
    for (int m = 0; m < 4; m++) begin
      automatic logic ov = m[1], pol = m[0];
      automatic logic [1:5] act = 5'b11000, fs = 5'b01000;
      setup(ov, pol);
      for (int r = 0; r < 3; r++) begin
        @(posedge clk);
        dly(r == 0 ? 1000 : r == 1 ? T / 2 : T - 1);
        drv({1'b0, ~pol, 5'h00});
        #(r == 2 ? 0 : SETTLE);
        chk("diagram: spu_vsync before edge 1", 32'(spu_vsync), ov ? 0 : 32'(pol));
        chk("diagram: frame_start before edge 1", 32'(frame_start), 0);
        for (int e = 1; e <= 5; e++) begin
          @(posedge clk);
          #(CMP);
          chk($sformatf("diagram: spu_vsync after edge %0d", e), 32'(spu_vsync),
              ov ? 0 : 32'(act[e] ^ pol));
          chk($sformatf("diagram: frame_start after edge %0d", e), 32'(frame_start), 32'(fs[e]));
          if (e == 2) begin dly(1000); drv({1'b0, pol, 5'h00}); end
          @(negedge clk);
          #(T / 2 - 1);
          chk($sformatf("diagram: frame_start just before edge %0d", e + 1), 32'(frame_start),
              32'(fs[e]));
        end
      end
    end
  endtask

  // Spec 4, output table: every pin value, both modes and polarities, literal expected values.
  task automatic t_routing();
    start_test("routing of every pin value, walking one and walking zero");
    for (int m = 0; m < 4; m++) begin
      setup(m[1], m[0]);
      for (int i = 0; i < 128 + 14 + 40; i++) begin
        automatic logic [6:0] v, w;
        if (i < 128)      v = 7'(i);
        else if (i < 135) v = 7'(1 << (i - 128));
        else if (i < 142) v = ~7'(1 << (i - 135));
        else              v = 7'($urandom());
        w = {1'b0, spu};
        dly($urandom_range(T / 2, 1));
        drv(v);
        #(SETTLE);
        chk("routing: otu at once", 32'(otu), m[1] ? 32'(v) : 0);
        chk("routing: spu not before the clk edge", 32'(spu), 32'(w[5:0]));
        @(posedge clk);
        #(CMP);
        chk("routing: spu after one edge", 32'(spu), m[1] ? 0 : 32'(v[5:0]));
        clocks(2);
      end
    end
  endtask

  // Direct mode: a new value every clock must come out one clock later, none lost.
  task automatic t_one_clock();
    start_test("spu_* exactly one clock late");
    for (int pol = 0; pol < 2; pol++) begin
      automatic logic [4:0] prev;
      setup(1'b0, 1'(pol));
      prev = 5'h00;
      for (int i = 0; i < 200; i++) begin
        automatic logic [4:0] v = (i < 16) ? 5'(1 << (i % 5)) : 5'($urandom());
        @(posedge clk);
        #(CMP);
        chk("one clock: value of the clock before", 32'(spu), 32'({1'(pol), prev}));
        dly($urandom_range(T - 2 * CMP - 10, 1));
        drv({1'($urandom()), 1'(pol), v});
        prev = v;
      end
    end
  endtask

  // Unselected side: X on the pins must not get through the AND (vsync stays known because
  // frame_start uses it in both modes).
  task automatic t_isolation();
    start_test("unselected side is 0 whatever the pins do");
    for (int m = 0; m < 4; m++) begin
      setup(m[1], m[0]);
      drv({1'bx, m[0], 5'bxxxxx});
      #(SETTLE);
      if (!m[1]) chk("isolation: otu", 32'(otu), 0);
      @(posedge clk);
      #(CMP);
      if (m[1]) chk("isolation: spu", 32'(spu), 0);
      chk("isolation: frame_start", 32'(frame_start), 0);
      dly(1000);
      drv({1'b0, m[0], 5'h00});
      clocks(1);
    end
  endtask

  // clk stopped: otu_* follows the pins, all registered outputs hold; cam_pclk is not a clock.
  task automatic t_no_clock();
    start_test("clk stopped");
    for (int m = 0; m < 4; m++) begin
      automatic logic [6:0] keep = {1'b0, m[0], 5'h16};
      setup(m[1], m[0]);
      drv(keep);
      clocks(4);
      clk_off();
      for (int i = 0; i < 60; i++) begin
        automatic logic [6:0] v = (i < 7) ? 7'(1 << i) : (i < 20) ? keep ^ {1'(i), 6'h0}
                                                                 : 7'($urandom());
        dly($urandom_range(3000, 200));
        drv(v);
        #(SETTLE);
        chk("clk stopped: otu follows", 32'(otu), m[1] ? 32'(v) : 0);
        chk("clk stopped: spu holds", 32'(spu), m[1] ? 0 : 32'(keep[5:0]));
        chk("clk stopped: frame_start", 32'(frame_start), 0);
      end
      dly(1000); drv(keep);
      clk_on();
      clocks(4);
    end
  endtask

  // Polarity changes while vsync is steady: no pulse; the next real active edge gives one.
  task automatic t_pol_change();
    start_test("cfg_vsync_pol changes with vsync steady");
    for (int m = 0; m < 16; m++) begin           // {clk stopped, mode, vsync, old polarity}
      automatic logic off = m[3], ov = m[2], v = m[1], pol = m[0];
      clocks(4);
      cfg(ov, pol);
      clocks(1);
      if (vsync !== v) drv({1'b0, v, 5'h00});
      clocks(5);
      for (int r = 0; r < 8; r++) begin
        if (off) clk_off();
        else begin
          @(posedge clk);
          dly(r == 0 ? 1 : r == 1 ? T - 1 : $urandom_range(T - 1, 1));
        end
        pol = ~pol;
        cfg(ov, pol);
        #1 chk("polarity change: frame_start at once", 32'(frame_start), 0);
        if (off) begin
          #(T) chk("polarity change: frame_start, no clock", 32'(frame_start), 0);
          clk_on();
        end
        repeat (4) begin
          @(posedge clk);
          #(CMP) chk("polarity change: frame_start later", 32'(frame_start), 0);
        end
      end
      // vsync leaves and enters the active level of the current polarity.
      dly(1000); drv({1'b0, pol, 5'h00});
      clocks(5);
      drv({1'b0, ~pol, 5'h00});
      @(posedge clk); #(CMP) chk("first frame after the change, edge 1", 32'(frame_start), 0);
      @(posedge clk); #(CMP) chk("first frame after the change, edge 2", 32'(frame_start), 1);
      @(posedge clk); #(CMP) chk("first frame after the change, edge 3", 32'(frame_start), 0);
    end
  endtask

  // Mode changes: otu_* at once, spu_* at the next edge, no pulse.
  task automatic t_mode_change();
    start_test("cfg_ov_mode changes");
    for (int m = 0; m < 32; m++) begin
      automatic logic off = m[4], pol = m[1];
      automatic logic [6:0] v = (m[3:2] == 0) ? 7'h7F : (m[3:2] == 1) ? 7'h2D :
                                (m[3:2] == 2) ? 7'h52 : 7'($urandom());
      clocks(4);
      cfg(m[0], pol);
      drv(v);
      clocks(5);
      if (off) clk_off();
      else dly($urandom_range(T / 2, 1));
      cfg(~m[0], pol);
      #(SETTLE);
      chk("mode change: otu at once", 32'(otu), m[0] ? 0 : 32'(v));
      chk("mode change: spu holds until the edge", 32'(spu), m[0] ? 0 : 32'(v[5:0]));
      if (off) clk_on();
      for (int e = 1; e <= 4; e++) begin
        @(posedge clk);
        #(CMP);
        chk("mode change: spu after the edge", 32'(spu), m[0] ? 32'(v[5:0]) : 0);
        chk("mode change: no pulse", 32'(frame_start), 0);
      end
    end
  endtask

  // Shortest vsync (exactly 2 clocks on, 2 clocks off) at many phases of clk.
  task automatic vs_pulse(input int on, input int gap, input logic [6:0] junk);
    automatic logic a = ~cfg_vsync_pol;
    drv({junk[6], a, junk[4:0]});
    fork
      begin dly(on); drv({~junk[6], ~a, ~junk[4:0]}); end
      for (int e = 1; e <= 3; e++) begin
        @(posedge clk);
        #(CMP);
        chk($sformatf("phase: frame_start after edge %0d", e), 32'(frame_start), 32'(e == 2));
        if (cfg_ov_mode) chk("phase: spu", 32'(spu), 0);
      end
    join
    #(gap);
  endtask
  task automatic t_phase();
    automatic int ph [19] = '{1, 2, 10, 100, 499, 501, 1000, 5000, 9999, 10000, 10001, 13333,
                              17000, 19000, 19499, 19501, 19990, 19998, 19999};
    start_test("shortest vsync, all phases of clk");
    for (int m = 0; m < 4; m++) begin
      setup(m[1], m[0]);
      for (int i = 0; i < 19 + 120; i++) begin
        automatic int p = (i < 19) ? ph[i] : $urandom_range(T - 1, 1);
        @(posedge clk);
        dly(p);
        vs_pulse(2 * T, 2 * T, is_max ? 7'h1F : 7'h00);
      end
      clocks(4);
      // Back-to-back pulses with a period of exactly 4 clocks, pins with all kinds of data.
      dly($urandom_range(T - 1000, 1));
      repeat (60) begin
        automatic logic [4:0] j = 5'($urandom());
        drv({1'b1, ~cfg_vsync_pol, j});
        #(2 * T);
        drv({1'b0, cfg_vsync_pol, ~j});
        #(2 * T);
      end
      drained("shortest vsync");
    end
  endtask

  // Very long vsync, and only the active edge counts.
  task automatic t_long_vsync();
    start_test("long vsync: one pulse, at the active edge only");
    for (int m = 0; m < 4; m++) begin
      automatic int n0;
      setup(m[1], m[0]);
      n0 = n_pulse[m[1]][m[0]];
      drv({1'b0, ~m[0], 5'h00});
      clocks(is_max ? 3000 : 300);
      chk("long vsync: one pulse", 32'(n_pulse[m[1]][m[0]] - n0), 1);
      drv({1'b0, m[0], 5'h00});
      clocks(is_max ? 3000 : 300);
      chk("long vsync: none at the inactive edge", 32'(n_pulse[m[1]][m[0]] - n0), 1);
    end
  endtask

  task automatic t_frames();
    start_test("whole frames, both modes and polarities");
    for (int m = 0; m < 4; m++) begin
      automatic int n0, n = 0;
      setup(m[1], m[0], is_max ? 4'hF : 4'h0);
      last_piece = -1000;                       // the first frame follows the input diagram
      n0 = n_pulse[m[1]][m[0]];
      for (int k = 0; k < 4; k++)
        for (int r = 0; r < 3; r++) begin
          automatic int hp = (r == 0) ? 2 * T + 137 : (r == 1) ? 3 * T / 2 - 911 : 7919;
          automatic int d  = (r == 0) ? 1000 : (r == 1) ? T - 1 : -1;
          if (m[1]) begin
            if (is_max) frame_c(96, 6, 40, 50, 20, pat_t'(k), hp);
            else        frame_c(8, 2, 1, 1, 1, pat_t'(k), hp);
          end else begin
            if (is_max) frame_d(320, 8, 200, 300, 50, r == 2, pat_t'(k), d);
            else        frame_d(8, 2, 2, 1, 1, r == 2, pat_t'(k), d);
          end
          n++;
        end
      drained("frames");
      chk("frames: one pulse per frame", 32'(n_pulse[m[1]][m[0]] - n0), 32'(n));
    end
  endtask

  // Reset at every step of the frame-start path, vsync at either level at release.
  task automatic t_reset();
    start_test("reset at every step after the vsync edge");
    for (int m = 0; m < 4; m++)
      for (int k = 0; k < 6; k++)
        for (int r = 0; r < 6; r++) begin
          automatic logic v = r[0];
          setup(m[1], m[0]);
          drv({1'b1, ~m[0], 5'h1F});
          repeat (k) @(posedge clk);
          dly(r < 2 ? 1 : $urandom_range(T - 1, 1));
          rst_on();
          if (r >= 4) begin                     // short reset, no clock edge inside
            while (($time - t_edge) % T > T - 3000) #1000;
            dly(700); drv({1'b1, v, 5'h1F});
            dly(700);
          end else begin
            clocks(1); drv({1'b1, v, 5'h1F});
            clocks(2);
            dly($urandom_range(T - 1, 1));
          end
          chk("reset: spu before release", 32'(spu), 0);
          chk("reset: otu is combinational", 32'(otu), m[1] ? 32'({1'b1, v, 5'h1F}) : 0);
          rst_off();
          #1 chk("reset: spu after release, before an edge", 32'(spu), 0);
          // Spec 5: false pulse if vsync is 1; from the formula only with polarity 0.
          for (int e = 1; e <= 5; e++) begin
            @(posedge clk);
            #(CMP);
            chk($sformatf("reset: frame_start after edge %0d", e), 32'(frame_start),
                32'(e == 2 && v && !m[0]));
            chk("reset: spu after release", 32'(spu), m[1] ? 0 : 32'({v, 5'h1F}));
          end
        end
  endtask

  task automatic recover();                     // after a reset in the middle of a frame
    clocks(1);
    dly($urandom_range(T, 1));
    rst_off();
    clocks(5);
    if (vsync !== cfg_vsync_pol) drv({1'b0, cfg_vsync_pol, 5'h00});
    clocks(4);
  endtask

  task automatic t_random();
    automatic int n = is_max ? 150 : 600, n_rst = 0;
    start_test("random frames, settings and resets");
    for (int i = 0; i < n; i++) begin
      automatic int ov = $urandom_range(1), pol = $urandom_range(1);
      automatic int w = $urandom_range(is_max ? 120 : 16, 1), h = $urandom_range(4, 1);
      automatic int vs = $urandom_range(is_max ? 100 : 6, 2);
      automatic int g = $urandom_range(is_max ? 60 : 5, 1), fr = $urandom_range(is_max ? 200 : 9, 1);
      automatic int hp = $urandom_range(3 * T, 3000);
      automatic pat_t k = pat_t'($urandom_range(3));
      automatic int cut = ($urandom_range(3) == 0) ? $urandom_range(is_max ? 500 : 130, 1) : 0;
      if ($urandom_range(2) == 0) setup(1'(ov), 1'(pol), 4'($urandom()));
      fork
        begin
          fork
            if (cfg_ov_mode) frame_c(w, h, vs, fr, g, k, hp);
            else             frame_d(w, h, vs, fr, g, 1'($urandom()), k, -1);
            if (cut > 0) begin
              repeat (cut) @(posedge clk);
              dly($urandom_range(T - 1, 1));
            end else wait (0);
          join_any
          disable fork;
        end
      join
      if (cut > 0) begin
        dly(1);
        rst_on();
        n_rst++;
        recover();
      end
    end
    drained("random");
    chk("random: resets happened", 32'(n_rst > 10), 1);
  endtask

  // Every pin moves on its own at random times; only the vsync rule is kept.
  task automatic t_async_noise();
    start_test("independent asynchronous pins");
    for (int m = 0; m < 4; m++) begin
      automatic bit stop = 1'b0;
      setup(m[1], m[0]);
      fork
        begin
          repeat (is_max ? 1500 : 800) begin
            dly($urandom_range(is_max ? 20 * T : 4 * T, 2 * T));
            drv({cam_pclk, ~vsync, href, pix_in});
          end
          stop = 1'b1;
        end
        while (!stop) begin
          dly($urandom_range(T, 150));
          // The variables, not the wire `pins`: vsync may have changed in this time step.
          drv({cam_pclk, vsync, href, pix_in} ^ (7'($urandom()) & 7'b1011111));
        end
      join
      clocks(4);
      if (vsync !== cfg_vsync_pol) drv({1'b0, cfg_vsync_pol, 5'h00});
      drained("noise");
    end
  endtask

  // ================================================================ control
  task automatic finish_test();
    if (!finished) begin
      finished = 1'b1;
      $display("INFO  set=%s checks=%0d errors=%0d", set_name, checks, errors);
      if (errors == 0) $display("TEST PASSED");
      else             $display("TEST FAILED (%0d errors)", errors);
      $finish;
    end
  endtask

  initial begin
    if (!$value$plusargs("SET=%s", set_name)) set_name = "(none)";
    if (set_name == "max") is_max = 1'b1;
    else if (set_name != "min") begin
      $display("ERROR use +SET=min or +SET=max, got '%s'", set_name);
      errors++;
      finish_test();
    end
    if ($test$plusargs("VCD")) begin
      $dumpfile({"in_mux_", set_name, ".vcd"});
      $dumpvars(0, tb_in_mux);
    end
    if (!finished) begin
      t_power_on();
      t_diagram();
      t_routing();
      t_one_clock();
      t_isolation();
      t_no_clock();
      t_pol_change();
      t_mode_change();
      t_phase();
      t_long_vsync();
      t_frames();
      t_reset();
      t_async_noise();
      t_random();
      drained("end of test");
      for (int m = 0; m < 4; m++) begin
        $display("INFO  mode=%0d pol=%0d: active vsync edges=%0d frame_start pulses=%0d", m[1],
                 m[0], n_frame[m[1]][m[0]], n_pulse[m[1]][m[0]]);
        chk("pulses seen in this mode and polarity", 32'(n_pulse[m[1]][m[0]] > 100), 1);
      end
      finish_test();
    end
  end

  initial begin
    #(TIMEOUT);
    if (!finished) begin
      errors++;
      $display("ERROR t=%0t [%s] watchdog timeout", $time, test_name);
      finish_test();
    end
  end

endmodule
