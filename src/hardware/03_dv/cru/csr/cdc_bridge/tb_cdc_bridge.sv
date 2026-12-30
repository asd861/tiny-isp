// Self-checking unit testbench for `cdc_bridge`.
// Every expected value comes from 00_spec/cru/csr/cdc_bridge/cdc_bridge.md.
//
//   +SET=min  address 6'h00, write data 8'h00, prdata 8'h00; cfg_sck exactly clk / 8
//   +SET=max  address 6'h3F, write data 8'hFF, prdata 8'hFF; cfg_sck about clk / 50, irregular
//   +VCD      write waves to cdc_bridge_<set>.vcd
//
// Four layers of checking:
//   1. Directed checks (chk): literal values after every clock edge of an access (spec 7.2).
//   2. A reference model, compared with every output 0.5 ns after each clk edge and 0.5 ns
//      before the next one.
//   3. A scoreboard: every request gives exactly one access, in order, with the right content.
//   4. Protocol assertions, and a monitor that outputs change only at a clk edge or at reset.
//
// Source side: s_* are the cfg_if flops, changed at cfg_sck edges. Each bit then travels to the
// DUT input with its own delay of 0 to 1 clk period (spec 6, rule 4). No input ever changes
// exactly at a rising clk edge, so the simulation has no races.

`timescale 1ps/1ps

module tb_cdc_bridge;

  localparam int      T         = 20_000;       // clk period in ps
  localparam longint  TIMEOUT   = 64'd400_000_000_000;  // 400 ms
  localparam int      MAX_PRINT = 60;

  // ---------------------------------------------------------------- DUT signals
  logic       clk = 1'b0;
  bit         clk_en = 1'b0;
  logic       rst_n = 1'b1;
  logic       wr_req_tog = 1'b0, rd_req_tog = 1'b0;
  logic [5:0] req_addr = '0;
  logic [7:0] req_wdata = '0;
  wire  [7:0] rd_data, pwdata;
  wire        psel, penable, pwrite;
  wire  [5:0] paddr;
  wire  [7:0] prdata;

  cdc_bridge dut (
    .clk(clk), .rst_n(rst_n),
    .wr_req_tog(wr_req_tog), .rd_req_tog(rd_req_tog),
    .req_addr(req_addr), .req_wdata(req_wdata), .rd_data(rd_data),
    .psel(psel), .penable(penable), .pwrite(pwrite),
    .paddr(paddr), .pwdata(pwdata), .prdata(prdata)
  );

  longint t_edge = 0;                           // time of the last rising clk edge
  always begin
    #(T / 2);
    if (clk_en) begin
      clk = 1'b1;
      t_edge = $time;
      #(T / 2);
      clk = 1'b0;
    end
  end

  // ---------------------------------------------------------------- bookkeeping
  int         errors = 0;
  int         checks = 0;
  string      set_name = "";
  string      test_name = "init";
  logic [5:0] SA;
  logic [7:0] SD;
  bit         is_max = 1'b0;
  bit         started = 1'b0;                   // set at the first reset
  bit         forcing = 1'b0;                   // an output is being forced by the test
  bit         finished = 1'b0;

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

  task automatic start_test(input string name);
    test_name = name;
    $display("INFO  t=%0t test: %s", $time, name);
  endtask

  // ---------------------------------------------------------------- reference model
  // seen1/seen2: "a new level was sampled one/two edges ago"; an access starts at the third edge.
  typedef enum int {M_IDLE, M_SETUP, M_ACCESS, M_ILLEGAL} mst_t;
  mst_t       m_st;
  logic       m_wl, m_rl;                       // last sampled levels
  logic       m_w1, m_w2, m_r1, m_r2;
  logic       m_pwrite;
  logic [5:0] m_paddr;
  logic [7:0] m_pwdata, m_rd_data;
  bit         m_force_ill = 1'b0;               // set by t_forced_illegal only

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_st <= M_IDLE;
      {m_wl, m_rl, m_w1, m_w2, m_r1, m_r2, m_pwrite} <= '0;
      m_paddr   <= '0;
      m_pwdata  <= '0;
      m_rd_data <= '0;
      m_force_ill = 1'b0;
    end else begin
      m_wl <= wr_req_tog;  m_w1 <= (wr_req_tog !== m_wl);  m_w2 <= m_w1;
      m_rl <= rd_req_tog;  m_r1 <= (rd_req_tog !== m_rl);  m_r2 <= m_r1;
      case (m_force_ill ? M_ILLEGAL : m_st)
        M_IDLE:
          if (m_w2 || m_r2) begin
            m_st     <= M_SETUP;
            m_pwrite <= m_w2;                   // both together: the write is performed
            m_paddr  <= req_addr;
            m_pwdata <= req_wdata;
          end
        M_SETUP:  m_st <= M_ACCESS;
        M_ACCESS: begin
          m_st <= M_IDLE;
          if (!m_pwrite) m_rd_data <= prdata;
        end
        default:  m_st <= M_IDLE;
      endcase
      m_force_ill = 1'b0;
    end
  end

  wire [31:0] act_all = {7'b0, psel, penable, pwrite, paddr, pwdata, rd_data};
  wire [31:0] mod_all = {7'b0, m_st == M_SETUP || m_st == M_ACCESS, m_st == M_ACCESS,
                         m_pwrite, m_paddr, m_pwdata, m_rd_data};

  function automatic void compare_model();
    if (started && !forcing)
      chk("(model) {psel,penable,pwrite,paddr[6],pwdata[8],rd_data[8]}", act_all, mod_all);
  endfunction

  always @(posedge clk) begin
    #500 compare_model();
    #(T - 1000) compare_model();
  end

  // ---------------------------------------------------------------- monitors
  longint last_event = 0;
  always @(posedge clk or negedge rst_n) last_event = $time;
  always @(negedge rst_n) started = 1'b1;
  always @(act_all)
    if (started && !forcing) begin
      checks++;
      if ($time - last_event > 100) fail("an output changed away from a clk edge or reset",
                                         act_all, mod_all);
    end

  // Scoreboard. Sampled at the rising edge that ends the access, as reglist does.
  typedef struct packed { logic wr; logic [5:0] a; logic [7:0] d; } acc_t;
  acc_t exp_q [$];
  bit   sb_on = 1'b1;                           // off in tests with never-occurring cases
  int   n_acc = 0, n_acc_wr = 0, n_req = 0;
  int   n_up_w = 0, n_dn_w = 0, n_up_r = 0, n_dn_r = 0;
  always @(posedge clk)
    if (started && rst_n === 1'b1 && !forcing && (psel & penable) !== 1'b0) begin
      automatic acc_t act, e;
      act = '{pwrite, paddr, pwdata};
      n_acc++;
      if (pwrite === 1'b1) n_acc_wr++;
      if (sb_on) begin
        checks++;
        if (exp_q.size() == 0) fail("access without a request {pwrite,paddr,pwdata}", 32'(act), 0);
        else begin
          e = exp_q.pop_front();
          if (act !== e) fail("access content {pwrite,paddr,pwdata}", 32'(act), 32'(e));
        end
      end
    end

  // Assertions use the values just before each rising edge.
  default clocking cb @(posedge clk); endclocking
  int n_clk = 0;                                // $past needs one clock of history
  always @(posedge clk) if (n_clk < 2) n_clk++;
  default disable iff (!rst_n || forcing || !started || n_clk < 2);
  a_known:  assert property (!$isunknown({psel, penable, pwrite, paddr, pwdata, rd_data}))
            else fail("assertion: an output is X", act_all, mod_all);
  a_setup:  assert property ($rose(psel) |-> !penable ##1 (psel && penable) ##1 (!psel && !penable))
            else fail("assertion: access is not one setup and one access clock", act_all, mod_all);
  a_pen:    assert property (penable |-> psel && $past(psel) && !$past(penable))
            else fail("assertion: penable without a one-clock setup", act_all, mod_all);
  a_stable: assert property (psel && penable |-> $stable({paddr, pwrite, pwdata}))
            else fail("assertion: request changed during the access", act_all, mod_all);
  a_hold:   assert property (!$rose(psel) |-> $stable({paddr, pwrite, pwdata}))
            else fail("assertion: request outputs did not hold", act_all, mod_all);
  a_rdhold: assert property (!$stable(rd_data) |-> $past(psel && penable && !pwrite))
            else fail("assertion: rd_data changed without a read", act_all, mod_all);
  int n_cov = 0;
  c_access: cover property ($rose(psel) ##1 penable) n_cov++;

  // ---------------------------------------------------------------- prdata source
  typedef enum int {P_COMB,       // mem[paddr] at once, all the time
                    P_X,          // X except in the last 0.5 ns of a read access
                    P_INV,        // same, inverted value outside
                    P_RANDOM      // same, random value outside
                    } prm_t;
  prm_t       prm = P_COMB;
  logic [7:0] mem [0:63];
  logic [7:0] junk = 8'hxx;
  bit         window = 1'b0;
  assign prdata = (prm == P_COMB || window) ? mem[paddr] : (prm == P_INV) ? ~mem[paddr] : junk;
  always @(posedge clk) begin
    #300 window = 1'b0;
    junk = (prm == P_RANDOM) ? 8'($urandom()) : 8'hxx;
    #(T - 800) window = (m_st == M_ACCESS && !m_pwrite);
  end

  // ---------------------------------------------------------------- source side
  logic       s_wr = 1'b0, s_rd = 1'b0;
  logic [5:0] s_addr = '0;
  logic [7:0] s_wdata = '0;
  wire [15:0] s_all = {s_wr, s_rd, s_addr, s_wdata};
  logic [15:0] p_all = '0;
  bit         noise = 1'b0;                     // the test drives req_addr/req_wdata itself

  typedef enum int {D_NONE,       // all bits together
                    D_RANDOM,     // every bit its own delay
                    D_LATE_DATA,  // toggle at once, address and data one clock later
                    D_LATE_TOG,   // toggle one clock later than address and data
                    D_EXTREME     // toggle at once or late, other bits 0 or 1 clock each
                    } dly_t;
  dly_t dly = D_NONE;

  function automatic int safe(input int d);     // keep the arrival off the rising clk edge
    if (clk_en && ($time + d - t_edge) % T == 0) return (d > 1) ? d - 1 : d + 1;
    return d;
  endfunction

  function automatic int bit_delay(input bit is_tog);
    case (dly)
      D_NONE:      return safe(1);
      D_RANDOM:    return safe($urandom_range(1, T - 2));
      D_LATE_DATA: return safe(is_tog ? 1 : T - 2);
      D_LATE_TOG:  return safe(is_tog ? T - 2 : 1);
      default:     return safe($urandom_range(0, 1) ? 1 : T - 2);
    endcase
  endfunction

  // The value taken at the arrival time is the present one, so two close changes cannot swap.
  task automatic travel(input int i, input int d);
    fork
      begin
        #(d);
        if (i == 15)      wr_req_tog       = s_wr;
        else if (i == 14) rd_req_tog       = s_rd;
        else if (!noise) begin
          if (i >= 8)     req_addr[i - 8]  = s_addr[i - 8];
          else            req_wdata[i]     = s_wdata[i];
        end
      end
    join_none
  endtask

  always @(s_all) begin
    for (int i = 0; i < 16; i++)
      if (s_all[i] !== p_all[i]) travel(i, bit_delay(i >= 14));
    if (s_all[15] !== p_all[15] && rst_n) if (s_all[15]) n_up_w++; else n_dn_w++;
    if (s_all[14] !== p_all[14] && rst_n) if (s_all[14]) n_up_r++; else n_dn_r++;
    p_all = s_all;
  end

  // Go to phase p (1 to T-1 ps) after a rising clk edge.
  task automatic align(input int p);
    @(posedge clk);
    #(p);
  endtask

  task automatic clocks(input int n);           // ends 1 ns after an edge
    repeat (n) @(posedge clk);
    #1000;
  endtask

  // ---------------------------------------------------------------- directed request
  // Outputs after one edge, all literal.
  task automatic lit(input string when_, input logic [2:0] ctl, input logic [5:0] a,
                     input logic [7:0] d, input logic [7:0] q);
    #1000;
    chk({when_, ": {psel,penable,pwrite}"}, 32'({psel, penable, pwrite}), 32'(ctl));
    chk({when_, ": paddr"},   32'(paddr),   32'(a));
    chk({when_, ": pwdata"},  32'(pwdata),  32'(d));
    chk({when_, ": rd_data"}, 32'(rd_data), 32'(q));
  endtask

  // Edges 1 to 6 of spec 7.2, called before edge 1.
  task automatic lit_access(input bit rd, input logic [5:0] a, input logic [7:0] d,
                            input logic [7:0] q);
    logic       ow;
    logic [5:0] oa;
    logic [7:0] od, oq, nq;
    ow = pwrite; oa = paddr; od = pwdata; oq = rd_data;
    nq = rd ? q : oq;
    @(posedge clk) lit("edge 1", {2'b00, ow},  oa, od, oq);
    @(posedge clk) lit("edge 2", {2'b00, ow},  oa, od, oq);
    @(posedge clk) lit("edge 3", {2'b10, !rd}, a,  d,  oq);
    @(posedge clk) lit("edge 4", {2'b11, !rd}, a,  d,  oq);
    @(posedge clk) lit("edge 5", {2'b00, !rd}, a,  d,  nq);
    @(posedge clk) lit("edge 6", {2'b00, !rd}, a,  d,  nq);
  endtask

  // One request with the toggle changing at phase p. For a read the address changes with the
  // toggle, for a write 8 clocks earlier (spec 3). q = register value, only used by a read.
  task automatic request(input bit rd, input logic [5:0] a, input logic [7:0] d,
                         input logic [7:0] q, input int p);
    logic lvl;
    int   n0;
    n0 = n_acc;
    align(p);
    mem[a]  = rd ? q : ~rd_data;                // a write that disturbs rd_data must show
    s_wdata = d;
    if (!rd) s_addr = a;
    #(8 * T);
    exp_q.push_back('{!rd, a, d});
    n_req++;
    if (rd) begin
      s_addr = a;
      s_rd   = ~s_rd;
      lvl    = s_rd;
      wait (rd_req_tog === lvl);
    end else begin
      s_wr   = ~s_wr;
      lvl    = s_wr;
      wait (wr_req_tog === lvl);
    end
    lit_access(rd, a, d, q);
    chk("one access per request", 32'(n_acc - n0), 1);
  endtask

  // ---------------------------------------------------------------- cfg_if frames
  function automatic int half();                // half a cfg_sck period
    if (!is_max) return 4 * T;
    if ($urandom_range(0, 39) == 0) return $urandom_range(100 * T, 300 * T);
    return $urandom_range(17 * T, 33 * T);
  endfunction

  // Same edges as cfg_if: address in bits 2-7, data in bits 8-15, wr toggle at bit 16,
  // rd toggle together with the last address bit. Back-to-back calls give the minimum spacing.
  logic [7:0] x_rd_data = '0;                   // expected rd_data after the last read
  task automatic frame(input bit rd, input logic [5:0] a, input logic [7:0] d,
                       input logic [7:0] q, input int nbits = 99);
    for (int b = 0; b <= (rd ? 18 : 16) && b < nbits; b++) begin
      #(half());
      if (b >= 2 && b <= 7)          s_addr  = {s_addr[4:0], a[7 - b]};
      if (!rd && b >= 8 && b <= 15)  s_wdata = {s_wdata[6:0], d[15 - b]};
      if (rd && b == 7) begin
        mem[a] = q;
        exp_q.push_back('{1'b0, a, s_wdata});
        n_req++;
        s_rd = ~s_rd;
        x_rd_data = q;
      end
      if (!rd && b == 6) mem[{s_addr[4:0], 1'b0}] = ~x_rd_data;
      if (!rd && b == 16) begin
        exp_q.push_back('{1'b1, a, d});
        n_req++;
        s_wr = ~s_wr;
      end
      // Rule 2: ready 2 periods after the toggle, stable until the last sample (falling edge
      // after bit 16). 1 clk is left for the rd_data path, so look one clock early too.
      if (rd && b >= 9 && b <= 17) chk("rd_data ready and stable", 32'(rd_data), 32'(q));
      #(half() - T);
      if (rd && b >= 9 && b <= 16) chk("rd_data ready and stable", 32'(rd_data), 32'(q));
      #(T);
      if (rd && b >= 9 && b <= 16) chk("rd_data ready and stable", 32'(rd_data), 32'(q));
    end
  endtask

  task automatic drained(input string why);
    clocks(8);
    chk({why, ": every request was performed"}, 32'(exp_q.size()), 0);
    exp_q.delete();
  endtask

  // ---------------------------------------------------------------- reset
  task automatic chk_zero(input string why);
    chk({"all outputs 0 ", why}, act_all, 32'h0);
  endtask

  // Reset at the present time for len ps (at least two clocks); cfg_if resets together.
  task automatic do_reset(input int len = 2 * T);
    rst_n = 1'b0;
    {s_wr, s_rd, s_addr, s_wdata} = '0;
    exp_q.delete();
    x_rd_data = 8'h00;
    #1 chk_zero("at once at reset, no clock");
    #(len / 2) chk_zero("during reset");
    #(safe(len - len / 2 - 1));
    rst_n = 1'b1;
    #1 chk_zero("at reset release");
  endtask

  task automatic quiet(input int n, input string why);
    int n0;
    logic [31:0] o;
    n0 = n_acc;
    #1000 o = act_all;
    repeat (n) begin
      @(posedge clk);
      #1000 chk({why, ": outputs hold"}, act_all, o);
    end
    chk({why, ": no access"}, 32'(n_acc - n0), 0);
  endtask

  // ---------------------------------------------------------------- tests
  task automatic t_power_on();
    start_test("reset values without a clock");
    for (int i = 0; i < 64; i++) mem[i] = 8'(i * 37 + 11);
    prm = P_COMB;
    #50_000;
    noise = 1'b1;
    req_addr = 6'h3F; req_wdata = 8'hFF;
    do_reset(100_000);
    #300_000 chk_zero("after release, still no clock");
    clk_en = 1'b1;
    quiet(30, "first clocks after reset");
    chk_zero("after the first clocks");
    noise = 1'b0; req_addr = '0; req_wdata = '0;
  endtask

  task automatic t_spec_example();
    start_test("spec 7.2: write, then read of 0x1F = 0xA1, edge by edge; both toggle directions");
    for (int n = 0; n < 2; n++) begin
      request(1'b0, 6'h0A, 8'h06, 8'h00, 7000);
      request(1'b1, 6'h1F, 8'h06, 8'hA1, 7000);
      quiet(20, "after the read");
      chk("rd_data holds 0xA1", 32'(rd_data), 32'hA1);
    end
  endtask

  task automatic t_set();
    start_test("set values: from reset, from the opposite, twice in a row");
    align(3000);
    do_reset();
    for (int n = 0; n < 2; n++)
      for (int k = 0; k < 4; k++) begin
        request(1'b0, SA,  SD,  SD, 9000);
        request(1'b1, SA,  SD,  SD, 9000);
        if (k == 1 || k == 2) begin
          request(1'b0, ~SA, ~SD, SD,  9000);
          request(1'b1, ~SA, ~SD, ~SD, 9000);
        end
        if (k == 3) request(1'b1, SA, ~SD, ~SD, 9000);
      end
  endtask

  task automatic t_patterns();
    start_test("walking one and walking zero on address, write data and read data");
    for (int inv = 0; inv < 2; inv++) begin
      for (int i = 0; i < 6; i++) begin
        request(1'b0, 6'(1 << i) ^ {6{1'(inv)}}, SD, SD, 5000);
        request(1'b1, 6'(1 << i) ^ {6{1'(inv)}}, SD, SD, 5000);
      end
      for (int i = 0; i < 8; i++) begin
        request(1'b0, SA, 8'(1 << i) ^ {8{1'(inv)}}, SD, 5000);
        request(1'b1, SA, ~SD, 8'(1 << i) ^ {8{1'(inv)}}, 5000);
        request(1'b1, 6'h2C, 8'(1 << i) ^ {8{1'(inv)}}, 8'h35, 5000);
      end
    end
  endtask

  // The first edge that sees the toggle starts the sequence. A change just after an edge gives
  // the same waveform one clock later: this is also what a late synchronizer does.
  task automatic t_phase();
    int ph [0:14];
    start_test("toggle at many phases of clk, including a just missed edge");
    ph = '{1, 2, 10, 100, 700, 2500, 5000, 8000, 10_001, 12_500, 15_000, 18_000, 19_800,
           T - 10, T - 2};
    foreach (ph[i])
      for (int n = 0; n < 4; n++)
        request(n[0], n[1] ? 6'h2D : SA, n[1] ? 8'hB3 : SD, n[1] ? 8'h4E : SD, ph[i]);
    for (int k = 0; k < 8; k++) begin
      longint e0;
      int     rel;
      // Same request 2 ps before and 2 ps after the edge at e0.
      for (int late = 0; late < 2; late++) begin
        align(late ? 1 : T - 3);
        e0 = late ? t_edge : t_edge + T;
        s_addr = 6'(k * 9 + 1); mem[s_addr] = 8'(k * 29 + 3 + late);
        exp_q.push_back('{k[0], s_addr, s_wdata});
        n_req++;
        if (k[0]) s_wr = ~s_wr; else s_rd = ~s_rd;
        @(posedge psel);
        rel = int'(($time - e0) / T);
        chk("psel clocks after the hit or missed edge", 32'(rel), late ? 3 : 2);
        @(posedge penable);
        rel = int'(($time - e0) / T);
        chk("penable clocks after the hit or missed edge", 32'(rel), late ? 4 : 3);
        clocks(20);
        if (!k[0]) chk("rd_data of the hit or missed edge", 32'(rd_data), (k * 29 + 3 + late) & 32'hFF);
      end
    end
  endtask

  task automatic t_skew();
    start_test("up to one clk of skew per bit, both directions");
    for (int m = 1; m <= 4; m++) begin
      dly = dly_t'(m);
      foreach (mem[i]) mem[i] = 8'($urandom());
      for (int n = 0; n < 60; n++)
        request(n[0], n[1] ? 6'($urandom()) : (n[2] ? SA : ~SA), 8'($urandom()),
                8'($urandom()), (n < 8) ? T - 2 : $urandom_range(1, T - 2));
    end
    dly = D_NONE;
  endtask

  // Address and data are right only around edge 3, where the state table loads them.
  task automatic t_capture_edge();
    logic [5:0] a;
    logic [7:0] d;
    start_test("address and data are captured at edge 3 only");
    noise = 1'b1;
    for (int n = 0; n < 40; n++) begin
      a = (n < 4) ? SA : 6'($urandom());
      d = (n < 4) ? SD : 8'($urandom());
      align(4000);
      mem[a] = 8'(n * 13 + 5);
      req_addr = ~a; req_wdata = ~d;
      exp_q.push_back('{!n[0], a, d});
      n_req++;
      if (n[0]) s_rd = ~s_rd; else s_wr = ~s_wr;
      @(posedge clk);                           // edge 1
      @(posedge clk); #2000;                    // edge 2
      req_addr = a; req_wdata = d;
      @(posedge clk); #2000;                    // edge 3
      chk("captured address", 32'(paddr), 32'(a));
      chk("captured data", 32'(pwdata), 32'(d));
      req_addr = ~a; req_wdata = ~d;
      @(posedge clk); #2000;
      chk("address unchanged in ACCESS", 32'(paddr), 32'(a));
      chk("data unchanged in ACCESS", 32'(pwdata), 32'(d));
      clocks(10);
      if (n[0]) chk("read data", 32'(rd_data), (n * 13 + 5) & 32'hFF);
    end
    noise = 1'b0;
    req_addr = s_addr; req_wdata = s_wdata;
    clocks(3);
  endtask

  task automatic t_no_toggle();
    int n0;
    logic [31:0] o;
    start_test("no access without a toggle while address, data and prdata change all the time");
    for (int lv = 0; lv < 4; lv++) begin        // all four idle levels of the toggles
      request(lv[0], 6'h15, 8'h5A, 8'hC3, 6000);
      noise = 1'b1;
      n0 = n_acc;
      o  = act_all;
      for (int i = 0; i < 300; i++) begin
        prm = prm_t'(i / 75);
        align($urandom_range(1, T - 1200));
        req_addr  = 6'($urandom());
        req_wdata = 8'($urandom());
        mem[paddr] = 8'($urandom());
        #1000 chk("idle outputs hold", act_all, o);
      end
      req_addr = 'x; req_wdata = 'x;
      quiet(10, "X on address and data");
      chk("no access", 32'(n_acc - n0), 0);
      noise = 1'b0;
      req_addr = s_addr; req_wdata = s_wdata;
      prm = P_COMB;
    end
  endtask

  task automatic t_rd_capture();
    logic [7:0] v;
    start_test("prdata counts only at the end of a read access");
    for (int m = 0; m < 4; m++) begin
      prm = prm_t'(m);
      for (int n = 0; n < 6; n++) begin
        v = (n == 0) ? SD : (n == 1) ? ~SD : 8'($urandom());
        request(1'b1, 6'(n * 7), 8'h99, v, 11_000);
        request(1'b0, 6'(n * 7), 8'h3C, 8'h00, 11_000);
        request(1'b0, ~6'(n * 7), ~SD, 8'h00, 11_000);
        chk("rd_data unchanged by two writes", 32'(rd_data), 32'(v));
        quiet(12, "after writes");
      end
    end
    prm = P_COMB;
  endtask

  task automatic t_orders();
    int n0;
    start_test("back-to-back frames in all four orders");
    for (int m = 0; m < 5; m++) begin
      dly = dly_t'(m);
      prm = prm_t'(m % 4);
      for (int ph = 0; ph < (is_max ? 1 : 6); ph++) begin
        align(1 + ph * 3300 + m);
        n0 = n_req;
        for (int o = 0; o < 4; o++) begin       // WW WR RW RR, set values then others
          frame(o[1], SA, SD, SD);
          frame(o[0], ~SA, ~SD, ~SD);
          frame(o[1], 6'h0A, 8'h06, 8'hA1);
          frame(o[0], SA, SD, SD);
        end
        frame(1'b0, 6'h31, 8'h8E, 8'h00);       // the tightest case, repeated: W then R
        for (int k = 0; k < 4; k++) begin
          frame(1'b1, 6'h31, 8'h00, 8'(8'h8E << k));
          frame(1'b0, 6'(6'h13 + k), 8'(8'h71 + k), 8'h00);
        end
        chk("number of requests sent", 32'(n_req - n0), 25);
        drained("frame orders");
      end
    end
    dly = D_NONE;
    prm = P_COMB;
  endtask

  task automatic t_all_values();
    start_test("all addresses and all data values through frames");
    dly = D_RANDOM;
    for (int i = 0; i < 256; i++) begin
      frame(1'b0, 6'(i), 8'(i), 8'h00);
      frame(1'b1, 6'(i * 5 + 3), 8'h00, 8'(255 - i));
    end
    drained("all values");
    dly = D_NONE;
  endtask

  // Request, then reset k clocks later (k covers the synchronizer, SETUP, ACCESS and after).
  // Both toggles are 1 or both 0 when the reset comes.
  task automatic t_reset();
    int ph [0:3];
    ph = '{1, 6000, 12_000, T - 2};
    start_test("reset in every state, toggles at 1, minimum length, no false request");
    for (int rd = 0; rd < 2; rd++)
      for (int k = 0; k < 7; k++)
        for (int p = 0; p < 4; p++)
          for (int lv = 0; lv < 2; lv++) begin
            // Leave the toggles so that the request below changes to level lv.
            request(1'b1, ~SA, ~SD, 8'hFF, 5000);
            if (s_rd != ((rd == 1) ? !lv : lv)) request(1'b1, 6'h2A, 8'hFF, 8'hFF, 5000);
            if (s_wr != ((rd == 0) ? !lv : lv)) request(1'b0, 6'h3F, 8'hFF, 8'hFF, 5000);
            align(10_000);
            s_addr = 6'h3F; s_wdata = 8'hFF; mem[63] = 8'hFF;
            #(8 * T);
            exp_q.push_back('{(rd == 0), 6'h3F, 8'hFF});
            if (rd == 1) s_rd = ~s_rd; else s_wr = ~s_wr;
            repeat (k) @(posedge clk);          // k = 3: SETUP, 4: ACCESS, 5: just finished
            if (k == 3) begin #1 chk("in SETUP", 32'({psel, penable}), 32'(2'b10)); end
            if (k == 4) begin #1 chk("in ACCESS", 32'({psel, penable}), 32'(2'b11)); end
            #(ph[p]);
            chk("toggle levels before reset", 32'({s_wr, s_rd}), lv ? 3 : 0);
            dly = (p == 1) ? D_LATE_TOG : (p == 2) ? D_RANDOM : D_NONE;
            do_reset(2 * T);                    // the shortest reset of spec 6, rule 3
            dly = D_NONE;
            quiet(56, "after reset");           // 7 cfg_sck periods
            chk_zero("until the first request");
            request(rd == 0, SA, SD, 8'hA1, ph[p]);   // first request is a change to 1
            request(rd == 1, 6'h1F, 8'h06, 8'hA1, 8000);
          end
    start_test("reset release at many phases of clk");
    for (int p = 1; p < T; p += 1901) begin
      request(1'b1, SA, SD, 8'h7E, 5000);
      align(p);
      do_reset(3 * T);
      frame(1'b1, 6'h1F, 8'h00, 8'hA1);
      frame(1'b0, 6'h0A, 8'h06, 8'h00);
      drained("after reset");
    end
  endtask

  task automatic t_random();
    int n0;
    start_test("random frames, skew, prdata, idle time and resets");
    n0 = n_acc;
    for (int i = 0; i < (is_max ? 600 : 3000); i++) begin
      dly = dly_t'($urandom_range(0, 4));
      prm = prm_t'($urandom_range(0, 3));
      if ($urandom_range(0, 2) == 0) #($urandom_range(1, 12 * T));
      if ($urandom_range(0, 24) == 0) begin
        frame(1'($urandom()), 6'($urandom()), 8'($urandom()), 8'($urandom()),
              $urandom_range(1, 18));
        #($urandom_range(1, 9 * T));
        do_reset($urandom_range(2 * T, 5 * T));
      end
      frame(1'($urandom()), 6'($urandom()), 8'($urandom()), 8'($urandom()));
    end
    drained("random frames");
    dly = D_NONE;
    prm = P_COMB;
    chk("random frames gave accesses", 32'(n_acc - n0 > 500), 1);
  endtask

  // ---------------------------------------------------------------- never-occurring cases
  // Spec 7.1, last paragraph. They need two requests closer than 64 clocks, which cfg_if and
  // rule 1 exclude. They only fix what the RTL does; the chip never gets there.
  task automatic t_never_both();
    int n0, w0;
    start_test("RTL-only: both changes in the same clock");
    sb_on = 1'b0;
    for (int n = 0; n < 8; n++) begin
      n0 = n_acc; w0 = n_acc_wr;
      if (n >= 4) begin                         // different relative levels of the toggles
        align(3000); s_wr = ~s_wr; clocks(20);
        n0 = n_acc; w0 = n_acc_wr;
      end
      align(8000);
      s_addr = 6'(6'h11 + n); s_wdata = 8'(8'h2B + n);
      mem[s_addr] = ~rd_data;
      #(4 * T);
      s_wr = ~s_wr; s_rd = ~s_rd;
      #2 lit_access(1'b0, 6'(6'h11 + n), 8'(8'h2B + n), 8'h00);   // a write; rd_data holds
      quiet(80, "the read is dropped");
      chk("one access", 32'(n_acc - n0), 1);
      chk("it is the write", 32'(n_acc_wr - w0), 1);
      sb_on = 1'b1;
      request(1'b1, 6'h1F, 8'h06, 8'hA1, 8000);
      sb_on = 1'b0;
    end
    sb_on = 1'b1;
  endtask

  // First request, then a second change gap clocks later. gap 1: detected in SETUP,
  // gap 2: in ACCESS, gap 3: in the first IDLE clock, so performed.
  task automatic t_never_close();
    int n0, w0, xn;
    start_test("RTL-only: a change detected in SETUP or ACCESS is dropped");
    sb_on = 1'b0;
    for (int gap = 1; gap <= 5; gap++)
      for (int f = 0; f < 2; f++)
        for (int s = 0; s < 2; s++)
          for (int r = 0; r < 2; r++) begin     // both directions
            align(8000);
            n0 = n_acc; w0 = n_acc_wr;
            s_addr = 6'h2C; s_wdata = 8'h35;
            if (f) s_rd = ~s_rd; else s_wr = ~s_wr;
            #(gap * T);
            s_addr = 6'h13; s_wdata = 8'hCA;
            if (s) s_rd = ~s_rd; else s_wr = ~s_wr;
            clocks(6);
            if (gap <= 2) begin
              // The second address arrives before edge 3, so it is the one captured.
              chk("dropped: address", 32'(paddr), 32'h13);
              chk("dropped: direction is that of the first", 32'(pwrite), 32'(!f));
            end else begin
              #(3 * T);
              chk("performed: address", 32'(paddr), 32'h13);
              chk("performed: direction", 32'(pwrite), 32'(!s));
            end
            quiet(80, "nothing later");
            xn = (gap <= 2) ? 1 : 2;
            chk("number of accesses", 32'(n_acc - n0), 32'(xn));
            chk("number of writes", 32'(n_acc_wr - w0), 32'(!f) + ((xn == 2) ? 32'(!s) : 0));
          end
    start_test("RTL-only: random toggles with no minimum spacing, against the model");
    noise = 1'b1;
    for (int i = 0; i < 20_000; i++) begin
      align($urandom_range(1, T - 10));
      prm = prm_t'(i / 5000);
      if ($urandom_range(0, 3) == 0) s_wr = ~s_wr;
      if ($urandom_range(0, 3) == 0) s_rd = ~s_rd;
      req_addr  = 6'($urandom());
      req_wdata = 8'($urandom());
      mem[$urandom_range(0, 63)] = 8'($urandom());
      if ($urandom_range(0, 499) == 0) do_reset($urandom_range(2 * T, 3 * T));
    end
    clocks(20);
    noise = 1'b0;
    prm = P_COMB;
    req_addr = s_addr; req_wdata = s_wdata;
    clocks(5);
    sb_on = 1'b1;
  endtask

  // psel = 0 with penable = 1. It cannot be reached, so penable is forced for a moment; the DUT
  // flop keeps the value after the release. Not possible on a gate-level netlist.
  task automatic t_forced_illegal();
    int n0;
    logic [31:0] o;
    start_test("RTL-only: forced psel = 0, penable = 1");
    for (int n = 0; n < 12; n++) begin          // n[0]: last access read or write
      request(n[0], 6'h26, 8'h5C, 8'h93, 8000);
      clocks(4);
      n0 = n_acc;
      sb_on = 1'b0;
      if (n >= 4) begin                         // with a change detected in this clock (n < 8)
        s_addr = 6'h19; s_wdata = 8'hE7;        // or one clock before / after it
        if (n[1]) s_rd = ~s_rd; else s_wr = ~s_wr;
        repeat ((n < 8) ? 2 : 1) @(posedge clk);
        #1000;
      end
      mem[6'h26] = 8'h6A;                       // rd_data must not take this
      o = act_all;
      forcing = 1'b1;
      force dut.penable = 1'b1;
      #100 release dut.penable;
      #100 chk("illegal state is set after the release", 32'({psel, penable}), 32'(2'b01));
      m_force_ill = 1'b1;
      @(posedge clk);
      #400 forcing = 1'b0;
      #100;
      chk("illegal state goes to IDLE, all other outputs hold", act_all, o);
      if (n < 8) begin
        quiet(80, "a change detected in the illegal state is dropped");
        chk("no access", 32'(n_acc - n0), 0);
      end else begin                            // detected one clock later: performed
        clocks(10);
        chk("a change detected after the illegal state is performed", 32'(n_acc - n0), 1);
        chk("its address", 32'(paddr), 32'h19);
      end
      sb_on = 1'b1;
      request(1'b1, 6'h1F, 8'h06, 8'hA1, 8000);
    end
  endtask

  // ---------------------------------------------------------------- main
  task automatic finish_test();
    if (!finished) begin
      finished = 1'b1;
      $display("INFO  set=%s requests=%0d accesses=%0d checks=%0d errors=%0d",
               set_name, n_req, n_acc, checks, errors);
      if (errors == 0) $display("TEST PASSED");
      else             $display("TEST FAILED (%0d errors)", errors);
      $finish;
    end
  endtask

  initial begin
    if (!$value$plusargs("SET=%s", set_name)) set_name = "(none)";
    if (set_name == "min") begin
      SA = 6'h00; SD = 8'h00;
    end else if (set_name == "max") begin
      SA = 6'h3F; SD = 8'hFF; is_max = 1'b1;
    end else begin
      $display("ERROR use +SET=min or +SET=max, got '%s'", set_name);
      errors++;
      finish_test();
    end
    if ($test$plusargs("VCD")) begin
      $dumpfile({"cdc_bridge_", set_name, ".vcd"});
      $dumpvars(0, tb_cdc_bridge);
    end
    if (!finished) begin
      t_power_on();
      t_spec_example();
      t_set();
      t_patterns();
      t_phase();
      t_skew();
      t_capture_edge();
      t_no_toggle();
      t_rd_capture();
      t_orders();
      t_all_values();
      t_reset();
      t_random();
      t_never_both();
      t_never_close();
      t_forced_illegal();
      drained("end of test");
      $display("INFO  toggles: wr 0->1 %0d, 1->0 %0d; rd 0->1 %0d, 1->0 %0d; assertion saw %0d accesses",
               n_up_w, n_dn_w, n_up_r, n_dn_r, n_cov);
      chk("both directions of both toggles were seen",
          32'(n_up_w > 0 && n_dn_w > 0 && n_up_r > 0 && n_dn_r > 0), 1);
      chk("the assertions were active", 32'(n_cov > 1000), 1);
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
