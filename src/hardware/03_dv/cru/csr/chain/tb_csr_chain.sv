// Self-checking chain testbench: cfg_if + cdc_bridge + reglist, driven only through the two
// host wires (cfg_sck, cfg_sio) and the other inputs of reglist.
// Expected values come from docs/register_map.md section 1 and the three specs in
// 00_spec/cru/csr/ (cfg_if, cdc_bridge, reglist).
//
//   +SET=min  cfg_sck exactly clk / 8, swept and random phase, any duty cycle
//   +SET=max  slow irregular cfg_sck (period 20 to 90 clocks) with pauses at both levels
//   +VCD      write waves to csr_chain_<set>.vcd
//
// Checking: every read is compared with a register model; the model is also compared with all
// cfg_* outputs, motion_irq, the number of soft_rst pulses and the number of register accesses
// in bit 5 of every frame, when the access of the frame before is long finished.
//
// The wires between cfg_if and cdc_bridge can get a delay of 0 to 1 clk period, different for
// every bit: the largest that cdc_bridge.md section 6 rule 4 allows.

`timescale 1ps/1ps

module tb_csr_chain;

  localparam int      T         = 20_000;           // clk period in ps
  localparam longint  TIMEOUT   = 64'd400_000_000_000;
  localparam int      MAX_PRINT = 60;

  // ---------------------------------------------------------------- signals
  logic       clk = 1'b0;
  logic       rst_n = 1'b1;
  logic       cfg_sck = 1'b0;
  logic       h_oe = 1'b0, h_d = 1'b1;              // host driver
  wire        sio;                                  // the shared line
  wire        sio_out, sio_oe;
  pullup (sio);
  assign sio = h_oe   ? h_d     : 1'bz;
  assign sio = sio_oe ? sio_out : 1'bz;

  wire        wr_tog_s, rd_tog_s;                   // cfg_if side
  wire  [5:0] addr_s;
  wire  [7:0] wdata_s, rd_data_s;
  logic       wr_tog_d, rd_tog_d;                   // after the wire delay
  logic [5:0] addr_d;
  logic [7:0] wdata_d, rd_data_d;
  wire        psel, penable, pwrite;
  wire  [5:0] paddr;
  wire  [7:0] pwdata, prdata;

  logic       frame_start = 1'b0, motion_hit = 1'b0, stats_done = 1'b0;
  logic [7:0] st_in [0:5];
  logic [3:0] ae_delta = '0;
  logic [1:0] cur_state = '0, cur_vid = '0;
  logic       vdd_ok = 1'b0, cap_ok = 1'b0;

  wire [6:0] c00;  wire [7:0] c01;  wire [7:0] c02, c03, c04, c05, c06, c07;
  wire [4:0] c08, c09;  wire [3:0] c0a, c0b, c0c;  wire [5:0] c0d;  wire [7:0] c0e, c0f;
  wire       soft_rst_pulse, motion_irq;

  always #(T / 2) clk = ~clk;

  cfg_if u_if (
    .cfg_sck(cfg_sck), .rst_n(rst_n), .sio_in(sio), .sio_out(sio_out), .sio_oe(sio_oe),
    .wr_req_tog(wr_tog_s), .rd_req_tog(rd_tog_s), .req_addr(addr_s), .req_wdata(wdata_s),
    .rd_data(rd_data_d)
  );

  cdc_bridge u_cdc (
    .clk(clk), .rst_n(rst_n),
    .wr_req_tog(wr_tog_d), .rd_req_tog(rd_tog_d), .req_addr(addr_d), .req_wdata(wdata_d),
    .rd_data(rd_data_s),
    .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
    .prdata(prdata)
  );

  reglist u_reg (
    .clk(clk), .rst_n(rst_n),
    .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
    .prdata(prdata),
    .frame_start(frame_start), .motion_hit(motion_hit), .stats_done(stats_done),
    .ae_mean(st_in[0]), .clip_hi(st_in[1]), .clip_lo(st_in[2]),
    .awb_r_mean(st_in[3]), .awb_g_mean(st_in[4]), .awb_b_mean(st_in[5]), .ae_delta(ae_delta),
    .cur_state(cur_state), .cur_vid(cur_vid), .vdd_ready_sync(vdd_ok), .cap_ok_sync(cap_ok),
    .cfg_ov_mode(c00[0]), .cfg_fmt_gray8(c00[1]), .cfg_auto_wake_en(c00[2]),
    .cfg_force_stream(c00[3]), .cfg_force_sleep(c00[4]), .cfg_auto_ae_en(c00[5]),
    .cfg_opu_test_pat(c00[6]),
    .cfg_force_opp_sel(c01[1:0]), .cfg_dvfs_auto_en(c01[2]), .cfg_watch_period_cfg(c01[7:3]),
    .cfg_pclk_en(c02[0]), .cfg_pclk_pol(c02[1]), .cfg_href_pol(c02[2]), .cfg_vsync_pol(c02[3]),
    .cfg_nibble_lsb_first(c02[4]), .cfg_wake_irq_en(c02[5]), .cfg_cam_xclk_en(c02[6]),
    .cfg_cam_xclk_sel(c02[7]),
    .cfg_motion_thresh(c03), .cfg_frame_w_div4(c04), .cfg_frame_h_div4(c05),
    .cfg_en_blc(c06[0]), .cfg_en_dpc(c06[1]), .cfg_en_wb(c06[2]), .cfg_en_gamma(c06[3]),
    .cfg_en_sharp(c06[4]), .cfg_split_demo_en(c06[5]), .cfg_fx_mode(c06[7:6]),
    .cfg_split_x(c07), .cfg_blc_offset(c08), .cfg_dpc_thresh(c09),
    .cfg_gain_r(c0a), .cfg_gain_g(c0b), .cfg_gain_b(c0c),
    .cfg_gamma_sel(c0d[1:0]), .cfg_sharp_k(c0d[3:2]), .cfg_sharp_coring(c0d[5:4]),
    .cfg_ae_target_lo(c0e), .cfg_ae_target_hi(c0f),
    .soft_rst_pulse(soft_rst_pulse), .motion_irq(motion_irq)
  );

  wire [7:0] cfg_o [0:15];
  assign cfg_o[0]  = {1'b0, c00};  assign cfg_o[1]  = c01;
  assign cfg_o[2]  = c02;          assign cfg_o[3]  = c03;
  assign cfg_o[4]  = c04;          assign cfg_o[5]  = c05;
  assign cfg_o[6]  = c06;          assign cfg_o[7]  = c07;
  assign cfg_o[8]  = {3'b0, c08};  assign cfg_o[9]  = {3'b0, c09};
  assign cfg_o[10] = {4'b0, c0a};  assign cfg_o[11] = {4'b0, c0b};
  assign cfg_o[12] = {4'b0, c0c};  assign cfg_o[13] = {2'b0, c0d};
  assign cfg_o[14] = c0e;          assign cfg_o[15] = c0f;

  // ---------------------------------------------------------------- wire delays
  typedef enum int {W_NONE, W_RANDOM, W_LATE_TOG, W_LATE_DATA} wdly_t;
  wdly_t       wdly = W_NONE;
  wire  [23:0] src = {rd_data_s, wr_tog_s, rd_tog_s, addr_s, wdata_s};
  logic [23:0] src_p;
  logic [23:0] dst;
  assign {rd_data_d, wr_tog_d, rd_tog_d, addr_d, wdata_d} = dst;

  // The value taken at the arrival time is the present one, so two close changes cannot swap.
  task automatic travel(input int i);
    int d;
    case (wdly)
      W_NONE:      d = 1;
      W_RANDOM:    d = $urandom_range(1, T);
      W_LATE_TOG:  d = (i >= 14) ? T : 1;           // toggles and rd_data late
      default:     d = (i >= 14 && i <= 15) ? 1 : T; // everything else late
    endcase
    fork
      begin
        #(d);
        dst[i] <= src[i];
      end
    join_none
  endtask

  always @(src) begin
    for (int i = 0; i < 24; i++) if (src[i] !== src_p[i]) travel(i);
    src_p = src;
  end

  // ---------------------------------------------------------------- bookkeeping
  int    errors = 0, checks = 0;
  string set_name = "", test_name = "init";
  bit    is_max = 1'b0, started = 1'b0, finished = 1'b0;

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

  // ---------------------------------------------------------------- register model
  // Reset values and implemented bits from reglist.md section 2.3.
  logic [7:0] RST  [0:15];
  logic [7:0] MASK [0:15];
  logic [7:0] m_wr  [0:15];                         // written copy, what a read returns
  logic [7:0] m_act [0:15];                         // what drives cfg_*
  logic [7:0] m_st  [0:6];                          // 0x11 to 0x17
  logic [2:0] m_irq;
  logic       m_mh, m_fd;
  int         x_wr = 0, x_rd = 0, x_soft = 0;       // expected accesses and pulses
  int         n_wr = 0, n_rd = 0, n_soft = 0;       // seen
  int         n_frames = 0, n_disc = 0;

  initial begin
    RST  = '{8'h10, 8'h04, 8'h01, 8'h10, 8'h28, 8'h1E, 8'h1F, 8'h28,
             8'h00, 8'h06, 8'h04, 8'h04, 8'h04, 8'h05, 8'h60, 8'hA0};
    MASK = '{8'h7F, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF,
             8'h1F, 8'h1F, 8'h0F, 8'h0F, 8'h0F, 8'h3F, 8'hFF, 8'hFF};
    for (int i = 0; i < 6; i++) st_in[i] = 8'h00;
  end

  function automatic void m_copy();
    for (int a = 6; a <= 13; a++) m_act[a] = m_wr[a];
    m_act[0][5] = m_wr[0][5];
  endfunction

  function automatic void m_sleep_copy();
    if (cur_state == 2'b00 && !m_irq[2]) m_copy();
  endfunction

  function automatic void m_reset();
    for (int a = 0; a < 16; a++) begin m_wr[a] = RST[a]; m_act[a] = RST[a]; end
    for (int i = 0; i < 7; i++) m_st[i] = 8'h00;
    m_irq = 3'b000; m_mh = 1'b0; m_fd = 1'b0;
  endfunction

  function automatic void m_write(input logic [5:0] a, input logic [7:0] d);
    x_wr++;
    if (a < 16) begin
      m_wr[a[3:0]] = d & MASK[a[3:0]];
      if (a == 0) begin
        m_act[0] = {m_wr[0][7:6], m_act[0][5], m_wr[0][4:0]};
        if (d[7]) x_soft++;
      end else if (a < 6 || a > 13) m_act[a[3:0]] = m_wr[a[3:0]];
    end else if (a == 6'h10) begin
      if (d[4]) m_mh = 1'b0;
      if (d[5]) m_fd = 1'b0;
    end else if (a == 6'h18) m_irq = d[2:0];
    m_sleep_copy();
  endfunction

  function automatic logic [7:0] m_read(input logic [5:0] a);
    if (a < 16)      return m_wr[a[3:0]];
    if (a == 6'h10)  return {cap_ok, vdd_ok, m_fd, m_mh, cur_vid, cur_state};
    if (a <= 6'h17)  return m_st[a - 6'h11];
    if (a == 6'h18)  return {5'b0, m_irq};
    if (a == 6'h1F)  return 8'hA1;
    return 8'h00;
  endfunction

  function automatic void check_outputs(input string why);
    for (int a = 0; a < 16; a++)
      chk($sformatf("%s: cfg outputs of register 0x%02h", why, a), 32'(cfg_o[a]), 32'(m_act[a]));
    chk({why, ": motion_irq"}, 32'(motion_irq), 32'((m_mh & m_irq[0]) | (m_fd & m_irq[1])));
    chk({why, ": number of register writes"}, 32'(n_wr), 32'(x_wr));
    chk({why, ": number of register reads"}, 32'(n_rd), 32'(x_rd));
    chk({why, ": clocks with soft_rst_pulse"}, 32'(n_soft), 32'(x_soft));
  endfunction

  // ---------------------------------------------------------------- monitors
  always @(negedge rst_n) started = 1'b1;

  always @(posedge clk)
    if (started && rst_n === 1'b1) begin
      if ((psel & penable) !== 1'b0) begin if (pwrite === 1'b1) n_wr++; else n_rd++; end
      if (soft_rst_pulse !== 1'b0) n_soft++;
    end

  // Contention: both drive at the same time. The line itself must always be 0 or 1.
  always @(h_oe or sio_oe) begin
    #10;
    if (started) begin
      checks++;
      if ((h_oe & sio_oe) !== 1'b0) fail("contention on cfg_sio {host,chip}", 32'({h_oe, sio_oe}), 0);
    end
  end
  always @(posedge cfg_sck) if (started && rst_n) begin
    checks++;
    if ($isunknown(sio)) fail("cfg_sio is X at a rising edge", 32'(sio), 0);
  end

  // ---------------------------------------------------------------- side inputs
  // One-clock pulses, changed at the falling edge of clk. The model changes at once: callers
  // make sure that no register access is near.
  task automatic pulse(input bit fs, input bit mh, input bit sd);
    if (fs && !m_irq[2]) m_copy();
    if (mh) m_mh = 1'b1;
    if (sd) begin
      m_fd = 1'b1;
      for (int i = 0; i < 6; i++) m_st[i] = st_in[i];
      m_st[6] = {4'b0, ae_delta};
    end
    @(negedge clk);
    frame_start = fs; motion_hit = mh; stats_done = sd;
    @(negedge clk);
    frame_start = 1'b0; motion_hit = 1'b0; stats_done = 1'b0;
    if (sd) begin                                   // values count only during the pulse
      for (int i = 0; i < 6; i++) st_in[i] = ~st_in[i];
      ae_delta = ~ae_delta;
    end
  endtask

  task automatic set_status(input logic [1:0] state, input logic [1:0] vid, input logic v,
                            input logic c);
    @(negedge clk);
    cur_state = state; cur_vid = vid; vdd_ok = v; cap_ok = c;
    m_sleep_copy();
  endtask

  // ---------------------------------------------------------------- host
  int t_hi_min = 4 * T;                             // MIN set: high time; low = 8 clocks - high
  int pause_bit = -1;                               // pause in this bit, at level pause_lvl
  bit pause_lvl = 1'b0;

  function automatic int t_half(input bit high);
    if (!is_max) return high ? t_hi_min : 8 * T - t_hi_min;
    if ($urandom_range(0, 59) == 0) return $urandom_range(100 * T, 400 * T);
    return $urandom_range(10 * T, 45 * T);
  endfunction

  logic h_smp, h_oe_smp;                            // line and sio_oe at the last rising edge
  bit   side_on = 1'b0;                             // random side events in bit 3 of frames
  bit   side_ev = 1'b0;                             // one directed event set in bit 3
  bit   side_fs, side_mh, side_sd;

  // One bit. Starts and ends at the time of a falling edge, with cfg_sck = 0.
  task automatic h_bit(input logic v, input bit drive, input int b = -1);
    h_d  = v;
    h_oe = drive;
    if (pause_bit == b && !pause_lvl && b >= 0) #(300 * T + 7);
    #(t_half(1'b0));
    h_smp    = sio;
    h_oe_smp = sio_oe;
    cfg_sck  = 1'b1;
    if (b == 3) side_events();
    if (b == 5) check_outputs("bit 5 of a frame");
    if (pause_bit == b && pause_lvl && b >= 0) #(300 * T + 7);
    #(t_half(1'b1));
    cfg_sck = 1'b0;
  endtask

  // Bit 3 is at least 32 clocks after the last toggle and before the next one.
  task automatic side_events();
    bit fs, mh, sd;
    if (side_ev) begin
      fs = side_fs; mh = side_mh; sd = side_sd;
      side_ev = 1'b0;
      fork pulse(fs, mh, sd); join_none
    end else if (side_on) begin
      if ($urandom_range(0, 7) == 0)
        fork set_status(2'($urandom()), 2'($urandom()), 1'($urandom()), 1'($urandom())); join_none
      else if ($urandom_range(0, 2) == 0) begin
        for (int i = 0; i < 6; i++) st_in[i] = 8'($urandom());
        ae_delta = 4'($urandom());
        fs = 1'($urandom()); mh = 1'($urandom()); sd = 1'($urandom());
        fork pulse(fs, mh, sd); join_none
      end
    end
  endtask

  // Release the line and wait with cfg_sck low.
  task automatic idle(input int clks);
    h_oe = 1'b0;
    #(clks * T);
  endtask

  task automatic settle(input string why);
    idle(14);
    check_outputs(why);
  endtask

  // Start a run of frames at phase p of clk.
  task automatic align(input int p);
    h_oe = 1'b0;
    @(posedge clk);
    #(p);
  endtask

  // nbits < 17: the frame is cut, and the caller handles the model.
  task automatic wr(input logic [5:0] a, input logic [7:0] d, input logic stop = 1'b1,
                    input int nbits = 17);
    logic [0:16] f;
    f = {2'b00, a, d, stop};
    for (int b = 0; b < nbits; b++) begin
      if (b == 16) begin
        if (stop) m_write(a, d); else n_disc++;
      end
      h_bit(f[b], 1'b1, b);
      chk("chip does not drive in a write", 32'(h_oe_smp), 0);
    end
    n_frames++;
  endtask

  // The line is released from the falling edge after bit 7 to the one after bit 18.
  task automatic rd(input logic [5:0] a, output logic [7:0] got, input int nbits = 19);
    logic [0:7] f;
    logic [7:0] e;
    f = {2'b01, a};
    got = 'x;
    for (int b = 0; b < nbits; b++) begin
      if (b == 7) begin
        e = m_read(a);
        x_rd++;
      end
      if (b < 8) h_bit(f[b], 1'b1, b);
      else       h_bit(1'b1, 1'b0, b);
      if (b >= 10 && b <= 17) got = {got[6:0], h_smp};
      else if (b >= 8) chk("line at 1 in turnaround and STOP of a read", 32'(h_smp), 1);
      chk("chip drives exactly in bits 10 to 17", 32'(h_oe_smp), 32'(b >= 10 && b <= 17));
    end
    if (nbits == 19) chk($sformatf("read of 0x%02h", a), 32'(got), 32'(e));
    n_frames++;
  endtask

  task automatic rdx(input logic [5:0] a, input logic [7:0] lit);
    logic [7:0] g;
    rd(a, g);
    chk($sformatf("read of 0x%02h, literal", a), 32'(g), 32'(lit));
  endtask

  task automatic rdm(input logic [5:0] a);          // against the model only
    logic [7:0] g;
    rd(a, g);
  endtask

  task automatic ones(input int n);                 // line released, pulled up
    repeat (n) h_bit(1'b1, 1'b0);
  endtask

  // Reset of the whole chain. cfg_sck is low at the release (cfg_if.md section 2.2).
  task automatic do_reset(input int len = 2 * T);
    rst_n = 1'b0;
    h_oe  = 1'b0;
    m_reset();
    #(len / 4) cfg_sck = 1'b0;
    chk("line released in reset", 32'(sio_oe), 0);
    #(len - len / 4);
    rst_n = 1'b1;
    x_wr = 0; x_rd = 0; x_soft = 0; n_wr = 0; n_rd = 0; n_soft = 0;
    m_sleep_copy();
  endtask

  // ---------------------------------------------------------------- tests
  function automatic logic [7:0] own(input int a);  // distinct per register, after the mask too
    return 8'(a * 8'h1D + 8'h43);
  endfunction

  task automatic t_first();
    logic [7:0] m;
    start_test("reset, then CHIP_ID first");
    #(5 * T + 137);
    do_reset(4 * T);
    idle(56);
    rdx(6'h1F, 8'hA1);
    settle("after the first read");
    start_test("reset values of all 64 addresses through the pins");
    for (int a = 0; a < 64; a++)
      rdx(6'(a), (a < 16) ? RST[a] : (a == 31) ? 8'hA1 : 8'h00);
    settle("reset values");
    // The distinct values must stay distinct for every pair of equal-width registers.
    for (int a = 0; a < 16; a++)
      for (int b = 0; b < a; b++) begin
        m = MASK[a] & MASK[b];
        if ((own(a) & m) == (own(b) & m) && MASK[a] == MASK[b])
          fail("testbench: distinct values are not distinct", 32'(a), 32'(b));
      end
  endtask

  task automatic wr_all(input int kind);            // 0: zeros, 1: ones, 2: own, 3: inverted own
    for (int a = 0; a < 16; a++)
      wr(6'(a), (kind == 0) ? 8'h00 : (kind == 1) ? 8'hFF : (kind == 2) ? own(a) : ~own(a));
    wr(6'h18, (kind == 0) ? 8'h00 : (kind == 1) ? 8'hFF : (kind == 2) ? 8'h02 : 8'h05);
    wr(6'h18, m_irq & 3'b011);                      // no shadow_hold left behind
  endtask

  task automatic t_write_read();
    start_test("write all registers, read back, check cfg outputs (SLEEP, then VIDEO)");
    for (int st = 0; st < 2; st++) begin
      set_status(st ? 2'b11 : 2'b00, 2'b00, 1'b0, 1'b0);
      for (int k = 0; k < 4; k++) begin
        wr_all(k);
        for (int a = 0; a < 16; a++)
          rdx(6'(a), ((k == 0) ? 8'h00 : (k == 1) ? 8'hFF : (k == 2) ? own(a) : ~own(a)) & MASK[a]);
        settle("after writing all");
        if (st) begin pulse(1'b1, 1'b0, 1'b0); settle("after frame_start"); end
        for (int a = 0; a < 16; a++)
          chk("cfg outputs, literal", 32'(cfg_o[a]),
              32'(((k == 0) ? 8'h00 : (k == 1) ? 8'hFF : (k == 2) ? own(a) : ~own(a)) & MASK[a]));
      end
    end
    start_test("write then read of the same register at once");
    for (int a = 0; a < 25; a++)
      for (int k = 0; k < 3; k++) begin
        wr(6'(a), (k == 0) ? 8'h55 : (k == 1) ? 8'hAA : own(a));
        rdm(6'(a));
      end
    wr(6'h18, 8'h00);
    start_test("read-only and unused addresses ignore writes");
    for (int a = 6'h11; a < 64; a++) if (a != 6'h18) wr(6'(a), 8'hFF);
    for (int a = 0; a < 64; a++) rdm(6'(a));
    settle("after writes to read-only addresses");
  endtask

  task automatic t_group();
    start_test("group update with shadow_hold");
    set_status(2'b11, 2'b01, 1'b1, 1'b1);
    wr(6'h0A, 8'h04); wr(6'h0B, 8'h04); wr(6'h0C, 8'h04); wr(6'h18, 8'h00);
    idle(14);
    pulse(1'b1, 1'b0, 1'b0);
    settle("gains at 4");
    wr(6'h18, 8'h04);                               // shadow_hold = 1
    wr(6'h0A, 8'h06);
    side_ev = 1'b1; side_fs = 1'b1; side_mh = 1'b0; side_sd = 1'b0;   // frame_start in the middle
    wr(6'h0B, 8'h0F);
    wr(6'h0C, 8'h01);
    idle(14);
    pulse(1'b1, 1'b0, 1'b0);
    settle("held");
    chk("gains held", 32'({c0a, c0b, c0c}), 32'h444);
    rdx(6'h0A, 8'h06);                              // a read returns the written copy
    wr(6'h18, 8'h00);
    settle("hold released, no frame yet");
    chk("gains wait for frame_start", 32'({c0a, c0b, c0c}), 32'h444);
    @(negedge clk) chk("gains before the frame", 32'({c0a, c0b, c0c}), 32'h444);
    fork pulse(1'b1, 1'b0, 1'b0); join_none
    @(negedge clk) #1 chk("gains in the frame_start clock", 32'({c0a, c0b, c0c}), 32'h444);
    @(negedge clk) chk("all gains change together", 32'({c0a, c0b, c0c}), 32'h6F1);
    settle("group update done");
    // Without hold, a frame_start between the writes splits the group.
    wr(6'h0A, 8'h02);
    side_ev = 1'b1; side_fs = 1'b1; side_mh = 1'b0; side_sd = 1'b0;
    wr(6'h0B, 8'h03);
    settle("no hold");
    chk("only the first write is taken", 32'({c0a, c0b, c0c}), 32'h2F1);
    pulse(1'b1, 1'b0, 1'b0);
    settle("no hold, next frame");
    chk("second write one frame later", 32'({c0a, c0b, c0c}), 32'h231);
    set_status(2'b00, 2'b00, 1'b0, 1'b0);
  endtask

  task automatic t_events();
    start_test("event bits, live status, interrupt and statistics through the pins");
    set_status(2'b10, 2'b01, 1'b1, 1'b0);
    wr(6'h18, 8'h01);
    rdx(6'h10, 8'h46);
    pulse(1'b0, 1'b1, 1'b0);
    rdx(6'h10, 8'h56);
    chk("motion_irq set", 32'(motion_irq), 1);
    {st_in[0], st_in[1], st_in[2]} = 24'h80_01_7E;
    {st_in[3], st_in[4], st_in[5]} = 24'hC3_5A_0F;
    ae_delta = 4'h9;
    pulse(1'b0, 1'b0, 1'b1);
    rdx(6'h10, 8'h76);
    rdx(6'h11, 8'h80); rdx(6'h12, 8'h01); rdx(6'h13, 8'h7E); rdx(6'h14, 8'hC3);
    rdx(6'h15, 8'h5A); rdx(6'h16, 8'h0F); rdx(6'h17, 8'h09);
    rdx(6'h10, 8'h76);                              // reading does not clear
    wr (6'h10, 8'hCF);                              // zeros in the event bits: nothing cleared
    rdx(6'h10, 8'h76);
    wr (6'h10, 8'h10);                              // clear motion only
    rdx(6'h10, 8'h66);
    settle("motion cleared");
    chk("motion_irq cleared", 32'(motion_irq), 0);
    wr (6'h18, 8'h02);
    settle("frame interrupt");
    chk("motion_irq from frame_done", 32'(motion_irq), 1);
    side_ev = 1'b1; side_fs = 1'b0; side_mh = 1'b1; side_sd = 1'b0;   // event inside a frame
    wr (6'h10, 8'h20);                              // clear frame_done only
    rdx(6'h10, 8'h56);
    wr (6'h10, 8'h30);
    rdx(6'h10, 8'h46);
    set_status(2'b01, 2'b10, 1'b0, 1'b1);
    rdx(6'h10, 8'h89);
    for (int k = 0; k < 2; k++) begin
      for (int i = 0; i < 6; i++) st_in[i] = k ? 8'h00 : 8'hFF;
      ae_delta = k ? 4'h0 : 4'hF;
      pulse(1'b0, 1'b0, 1'b1);
      for (int i = 0; i < 7; i++) rdx(6'(6'h11 + i), k ? 8'h00 : (i == 6) ? 8'h0F : 8'hFF);
    end
    wr(6'h10, 8'hFF);
    wr(6'h18, 8'h00);
    set_status(2'b00, 2'b00, 1'b0, 1'b0);
    start_test("soft reset pulse");
    for (int k = 0; k < 3; k++) begin
      int s0;
      s0 = n_soft;
      wr(6'h00, 8'h90);
      settle("soft reset");
      chk("one soft_rst_pulse clock", 32'(n_soft - s0), 1);
      rdx(6'h00, 8'h10);
    end
  endtask

  task automatic t_discard();
    int w0;
    start_test("write with STOP = 0 changes nothing");
    wr_all(2);
    settle("before");
    for (int n = 0; n < 2; n++) begin
      w0 = n_wr;
      for (int a = 0; a < 16; a++) wr(6'(a), ~own(a), 1'b0);
      wr(6'h18, 8'h07, 1'b0);
      settle("after discarded writes");
      chk("no register write", 32'(n_wr - w0), 0);
      for (int a = 0; a < 16; a++) rdx(6'(a), own(a) & MASK[a]);
      rdx(6'h18, 8'h02);
      wr(6'h0A, 8'h09, 1'b0);
      wr(6'h0A, own(10));                           // discarded, then accepted
      rdx(6'h0A, own(10) & 8'h0F);
    end
  endtask

  task automatic orders(input logic [7:0] s);
    wr(6'h03, s);         wr(6'h07, ~s);            // write - write
    rdx(6'h03, s);        rdx(6'h07, ~s);           // write - read, read - read
    wr(6'h0E, ~s);        rdx(6'h0E, ~s);           // read - write, write - read
    wr(6'h0F, s ^ 8'h2D); wr(6'h03, ~s);
    rdx(6'h0F, s ^ 8'h2D); rdx(6'h1F, 8'hA1); rdx(6'h03, ~s);
  endtask

  task automatic t_orders();
    int duty [0:4];
    duty = '{4 * T, T / 2, 7 * T + T / 2, 2 * T, 6 * T};
    start_test("back-to-back frames in all orders, phase sweep, duty cycles, wire delays");
    for (int w = 0; w < 4; w++) begin
      wdly = wdly_t'(w);
      for (int d = 0; d < (is_max ? 1 : 5); d++) begin
        t_hi_min = duty[d];
        for (int p = 0; p < (is_max ? 6 : 20); p++) begin
          align(1 + p * (is_max ? 3331 : 1033));
          orders(8'(w * 85 + d * 31 + p * 7));
        end
      end
      t_hi_min = 4 * T;
      settle("frame orders");
    end
    wdly = W_NONE;
  endtask

  task automatic t_pause();
    start_test("cfg_sck pause at both levels in every bit");
    for (int b = 0; b < 19; b++)
      for (int l = 0; l < 2; l++) begin
        pause_lvl = 1'(l);
        pause_bit = b;
        wr (6'h0E, 8'(8'h47 + b * 5 + l));
        rdx(6'h0E, 8'(8'h47 + b * 5 + l));
        pause_bit = -1;
        rdx(6'h1F, 8'hA1);
      end
    settle("pauses");
  endtask

  // What a write frame cut after k bits becomes when ones follow (cfg_if.md section 6.4).
  task automatic cut_and_recover(input bit is_rd, input logic [5:0] a, input logic [7:0] d,
                                 input int k);
    logic [5:0] wa;
    logic [7:0] wd, g;
    if (is_rd) begin
      rd(a, g, k);
      if (k >= 1 && k < 8) x_rd++;                  // bits 0 to 6 sent: rd() has not counted it
    end else begin
      wr(a, d, 1'b1, k);
      if (k == 1) x_rd++;                           // START then 1: a read of 0x3F
      if (k >= 2) begin
        for (int b = 2; b <= 7;  b++) wa[7 - b]  = (b < k) ? a[7 - b]  : 1'b1;
        for (int b = 8; b <= 15; b++) wd[15 - b] = (b < k) ? d[15 - b] : 1'b1;
        ones(3);                                    // let bit 5 checks of the past finish
        m_write(wa, wd);
      end
    end
    ones((!is_rd && k >= 2) ? 17 : 20);             // 20 in all
  endtask

  task automatic t_recovery();
    start_test("frame cut after any bit, 20 ones, then a correct access");
    for (int t = 0; t < 2; t++)
      for (int k = 0; k < (t ? 19 : 17); k++)
        for (int v = 0; v < 2; v++) begin
          cut_and_recover(1'(t), v ? 6'h03 : 6'h0E, v ? 8'h5A : 8'h00, k);
          rdx(6'h1F, 8'hA1);
          for (int a = 0; a < 16; a++) if (a == 3 || a == 14 || a == 15) rdm(6'(a));
          wr (6'h0E, 8'(k * 9 + t));                // the host writes its settings again
          rdx(6'h0E, 8'(k * 9 + t));
          settle("after the recovery");
        end
  endtask

  task automatic t_reset();
    logic [7:0] g;
    start_test("reset in every bit of both frame types, minimum length, both toggles at 1");
    for (int t = 0; t < 2; t++)
      for (int b = 0; b < (t ? 19 : 17); b++)
        for (int l = 0; l < 2; l++) begin
          wdly = wdly_t'((b + l) % 4);
          do_reset();
          idle(60);
          align($urandom_range(1, T - 1));
          wr(6'h0E, 8'hFF);                         // wr toggle to 1
          rdx(6'h0E, 8'hFF);                        // rd toggle to 1
          wr(6'h00, 8'h7F, 1'b1); wr(6'h03, 8'hFF); // wr toggle to 1 again
          chk("toggles at 1", 32'({wr_tog_s, rd_tog_s}), 3);
          fork
            begin : frm
              if (t) rd(6'h0E, g); else wr(6'h0F, 8'hFF);
            end
            begin
              repeat (b + 1) @(posedge cfg_sck);
              if (!l) @(negedge cfg_sck);
              #($urandom_range(1, 3 * T));
              disable frm;
            end
          join
          do_reset();
          cfg_sck = 1'b0;
          idle(2);
          check_outputs("just after the reset");
          idle(54);
          check_outputs("no false request after the reset");
          rdx(6'h1F, 8'hA1);
          rdx(6'h0E, 8'h60);
          rdx(6'h0F, 8'hA0);
          wr (6'h0F, 8'h3C);
          rdx(6'h0F, 8'h3C);
          settle("after the reset");
        end
    wdly = W_NONE;
  endtask

  function automatic logic [5:0] rnd_addr();
    return ($urandom_range(0, 9) < 8) ? 6'($urandom_range(0, 24)) : 6'($urandom());
  endfunction

  task automatic t_random();
    logic [5:0] a;
    logic [7:0] d;
    int         f0;
    start_test("random traffic, events and status against the register model");
    f0 = n_frames;
    for (int i = 0; i < (is_max ? 1200 : 6000); i++) begin
      side_on = 1'b1;
      if (i % 40 == 0) begin
        settle("random");
        wdly     = wdly_t'($urandom_range(0, 3));
        t_hi_min = $urandom_range(T / 2, 7 * T + T / 2);
        align($urandom_range(1, T - 1));
      end
      a = rnd_addr();
      d = 8'($urandom());
      if (a == 6'h18 && $urandom_range(0, 1)) d[2] = 1'b0;
      case ($urandom_range(0, 19))
        0:       idle($urandom_range(1, 40));
        1:       #($urandom_range(1, T));
        2:       ones($urandom_range(1, 5));
        default: ;
      endcase
      case ($urandom_range(0, 199))
        0: begin
          idle(1);
          side_on = 1'b0;
          cut_and_recover(1'($urandom()), a, d, $urandom_range(0, 16));
        end
        1: begin
          idle(20);                                 // let a running pulse end
          do_reset($urandom_range(2 * T, 6 * T));
          idle(56);
        end
        default:
          if ($urandom_range(0, 1)) rdm(a);
          else                      wr(a, d, $urandom_range(0, 9) != 0);
      endcase
    end
    settle("end of random");
    side_on = 1'b0;
    chk("random frames were sent", 32'(n_frames - f0 > 1000), 1);
    for (int i = 0; i < 64; i++) rdm(6'(i));
    settle("final");
  endtask

  // ---------------------------------------------------------------- main
  task automatic finish_test();
    if (!finished) begin
      finished = 1'b1;
      $display("INFO  set=%s frames=%0d discarded=%0d checks=%0d errors=%0d",
               set_name, n_frames, n_disc, checks, errors);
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
      $dumpfile({"csr_chain_", set_name, ".vcd"});
      $dumpvars(0, tb_csr_chain);
    end
    if (!finished) begin
      t_first();
      t_write_read();
      t_group();
      t_events();
      t_discard();
      t_orders();
      t_pause();
      t_recovery();
      t_reset();
      t_random();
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
