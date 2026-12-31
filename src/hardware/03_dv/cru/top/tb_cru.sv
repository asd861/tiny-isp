// Self-checking testbench for the complete CRU, using only the ports of cru.
// Expected values come from 00_spec/cru/cru.md, the submodule specs it links to, and
// docs/register_map.md section 1.
//
//   +SET=min  cfg_sck exactly clk / 8 (any phase and duty), shortest legal video timing,
//             registers 0x00 and video data 0 first
//   +SET=max  slow irregular cfg_sck (period 20 to 90 clocks, pauses), long video timing,
//             registers 0xFF and video data 0xF first
//   +VCD      write waves to cru_<set>.vcd
//
// Checking has three layers:
//   1. A model of the whole block predicts every output for every clock. It starts from the
//      pins only: a write is done at the 5th clock edge after cfg_sck rises for the stop bit
//      (cdc_bridge.md 7.2), new shadow settings appear at the 3rd edge after vsync (in_mux.md 4).
//   2. The directed tests compare with literal values, without the model.
//   3. A scoreboard compares the pixels that leave the block with those that were sent.
//
// No input changes within 200 ps of a rising edge of clk or of the check, so there are no races.

`timescale 1ps/1ps

`define CRU_INST(NAME, ID, SIO, N)                                                              \
  cru #(.CHIP_ID(ID)) NAME (                                                                    \
    .clk(clk), .rst_n(rst_n), .cfg_sck(cfg_sck), .sio_in(SIO),                                  \
    .sio_out(o_sio[N][0]), .sio_oe(o_sio[N][1]),                                                \
    .pix_in(pix), .href(href), .vsync(vsync), .cam_pclk(pclk),                                  \
    .otu_pix(o_otu[N][6:3]), .otu_href(o_otu[N][2]), .otu_vsync(o_otu[N][1]),                   \
    .otu_pclk(o_otu[N][0]),                                                                     \
    .spu_pix(o_spu[N][5:2]), .spu_href(o_spu[N][1]), .spu_vsync(o_spu[N][0]),                   \
    .frame_start(o_fs[N]),                                                                      \
    .motion_hit(motion_hit), .stats_done(stats_done),                                           \
    .ae_mean(st_in[0]), .clip_hi(st_in[1]), .clip_lo(st_in[2]),                                 \
    .awb_r_mean(st_in[3]), .awb_g_mean(st_in[4]), .awb_b_mean(st_in[5]), .ae_delta(ae_delta),   \
    .cur_state(cur_state), .cur_vid(cur_vid), .vdd_ready_sync(vdd_ok), .cap_ok_sync(cap_ok),    \
    .soft_rst_pulse(o_soft[N]), .motion_irq(o_irq[N]),                                          \
    .cfg_ov_mode(o_cfg[N][0]), .cfg_fmt_gray8(o_cfg[N][1]), .cfg_auto_wake_en(o_cfg[N][2]),     \
    .cfg_force_stream(o_cfg[N][3]), .cfg_force_sleep(o_cfg[N][4]),                              \
    .cfg_auto_ae_en(o_cfg[N][5]), .cfg_opu_test_pat(o_cfg[N][6]),                               \
    .cfg_force_opp_sel(o_cfg[N][8+:2]), .cfg_dvfs_auto_en(o_cfg[N][10]),                        \
    .cfg_watch_period_cfg(o_cfg[N][11+:5]),                                                     \
    .cfg_pclk_en(o_cfg[N][16]), .cfg_pclk_pol(o_cfg[N][17]), .cfg_href_pol(o_cfg[N][18]),       \
    .cfg_vsync_pol(o_cfg[N][19]), .cfg_nibble_lsb_first(o_cfg[N][20]),                          \
    .cfg_wake_irq_en(o_cfg[N][21]), .cfg_cam_xclk_en(o_cfg[N][22]),                             \
    .cfg_cam_xclk_sel(o_cfg[N][23]),                                                            \
    .cfg_motion_thresh(o_cfg[N][24+:8]), .cfg_frame_w_div4(o_cfg[N][32+:8]),                    \
    .cfg_frame_h_div4(o_cfg[N][40+:8]),                                                         \
    .cfg_en_blc(o_cfg[N][48]), .cfg_en_dpc(o_cfg[N][49]), .cfg_en_wb(o_cfg[N][50]),             \
    .cfg_en_gamma(o_cfg[N][51]), .cfg_en_sharp(o_cfg[N][52]),                                   \
    .cfg_split_demo_en(o_cfg[N][53]), .cfg_fx_mode(o_cfg[N][54+:2]),                            \
    .cfg_split_x(o_cfg[N][56+:8]), .cfg_blc_offset(o_cfg[N][64+:5]),                            \
    .cfg_dpc_thresh(o_cfg[N][72+:5]), .cfg_gain_r(o_cfg[N][80+:4]),                             \
    .cfg_gain_g(o_cfg[N][88+:4]), .cfg_gain_b(o_cfg[N][96+:4]),                                 \
    .cfg_gamma_sel(o_cfg[N][104+:2]), .cfg_sharp_k(o_cfg[N][106+:2]),                           \
    .cfg_sharp_coring(o_cfg[N][108+:2]),                                                        \
    .cfg_ae_target_lo(o_cfg[N][112+:8]), .cfg_ae_target_hi(o_cfg[N][120+:8])                    \
  )

module tb_cru;

  localparam int         T         = 20_000;        // clk period in ps
  localparam int         T_CHK     = 6_000;         // outputs are checked this long after an edge
  localparam longint     TIMEOUT   = 64'd400_000_000_000;
  localparam int         MAX_PRINT = 60;
  localparam int         MAX_ERRORS = 2000;         // a broken design is not simulated to the end
  localparam logic [7:0] ID2       = 8'h5E;         // overridden CHIP_ID, inverse of the default

  // ---------------------------------------------------------------- signals
  logic       clk = 1'b0, rst_n = 1'b1, cfg_sck = 1'b0;
  logic       h_oe = 1'b0, h_d = 1'b1;              // host driver
  logic [3:0] pix = '0;
  logic       href = 1'b0, vsync = 1'b0, pclk = 1'b0;
  logic       motion_hit = 1'b0, stats_done = 1'b0;
  logic [7:0] st_in [0:5];
  logic [3:0] ae_delta = '0;
  logic [1:0] cur_state = '0, cur_vid = '0;
  logic       vdd_ok = 1'b0, cap_ok = 1'b0;

  // Outputs of both instances. Register a drives o_cfg[8*a +: 8]; bits without output are 0.
  wire [127:0] o_cfg [0:1];
  wire [5:0]   o_spu [0:1];                         // {pix, href, vsync}
  wire [6:0]   o_otu [0:1];                         // {pix, href, vsync, pclk}
  wire [1:0]   o_sio [0:1];                         // {oe, out}
  wire         o_soft [0:1], o_irq [0:1], o_fs [0:1];
  localparam logic [127:0] CFG_MASK = 128'hFFFF_3F0F_0F0F_1F1F_FFFF_FFFF_FFFF_FF7F;

  for (genvar n = 0; n < 2; n++)
    for (genvar b = 0; b < 128; b++)
      if (!CFG_MASK[b]) assign o_cfg[n][b] = 1'b0;

  // One shared data line per instance; the host drives both with the same value.
  wire sio, sio2;
  pullup (sio);
  pullup (sio2);
  assign sio  = h_oe        ? h_d         : 1'bz;
  assign sio  = o_sio[0][1] ? o_sio[0][0] : 1'bz;
  assign sio2 = h_oe        ? h_d         : 1'bz;
  assign sio2 = o_sio[1][1] ? o_sio[1][0] : 1'bz;

  always #(T / 2) clk = ~clk;                       // rising edges at T/2 + n*T

  `CRU_INST(u_dut,  8'hA1, sio,  0);
  `CRU_INST(u_dut2, ID2,   sio2, 1);

  // ---------------------------------------------------------------- bookkeeping
  int    errors = 0, checks = 0;
  string set_name = "", test_name = "init";
  bit    is_max = 1'b0, started = 1'b0, finished = 1'b0;

  function automatic void fail(input string name, input logic [127:0] act, input logic [127:0] exp);
    errors++;
    if (errors <= MAX_PRINT)
      $display("ERROR t=%0t [%s] %s expected=%h actual=%h", $time, test_name, name, exp, act);
    if (errors == MAX_PRINT) $display("ERROR more errors are counted but not printed");
  endfunction

  function automatic void chk(input string name, input logic [127:0] act, input logic [127:0] exp);
    checks++;
    if (act !== exp) fail(name, act, exp);
  endfunction

  // For short values: ~v and signed values must not be extended to 128 bits.
  function automatic void chk8(input string name, input logic [7:0] act, input logic [7:0] exp);
    checks++;
    if (act !== exp) fail(name, 128'(act), 128'(exp));
  endfunction

  task automatic start_test(input string name);
    test_name = name;
    $display("INFO  t=%0t test: %s", $time, name);
  endtask

  // ---------------------------------------------------------------- register tables
  // Reset values and implemented bits from reglist.md section 2.3.
  localparam logic [7:0] RST [0:15] = '{
    8'h10, 8'h04, 8'h01, 8'h10, 8'h28, 8'h1E, 8'h1F, 8'h28,
    8'h00, 8'h06, 8'h04, 8'h04, 8'h04, 8'h05, 8'h60, 8'hA0};
  localparam logic [127:0] RST_CFG    = 128'hA060_0504_0404_0600_281F_1E28_1001_0410;
  localparam logic [127:0] SHADOW     = 128'h0000_3F0F_0F0F_1F1F_FFFF_0000_0000_0020;
  // ov_mode, fmt_gray8, opu_test_pat, 0x02, 0x04, 0x05: the host changes them only in SLEEP.
  localparam logic [127:0] SLEEP_ONLY = 128'h0000_0000_0000_0000_0000_FFFF_00FF_0043;

  // ---------------------------------------------------------------- model of the block
  logic         m_wtog = 1'b0, m_rtog = 1'b0;       // changed by the host tasks at the pin edge
  logic [5:0]   m_addr;
  logic [7:0]   m_data;
  logic         m_oe = 1'b0;                        // data line, changed by the host tasks
  logic [1:0]   m_so = 2'b00;                       // read data bit, one per instance

  logic         m_wseen, m_rseen;
  logic [4:1]   m_wp, m_rp;                         // edges passed since the request
  logic [127:0] m_wr, m_act;                        // written copy, and what drives cfg_*
  logic [2:0]   m_irq;
  logic         m_mh, m_fd, m_soft;
  logic [7:0]   m_st [0:6];
  logic [7:0]   m_rd, m_rd2;                        // last read data of the two instances
  logic         m_v1, m_v2, m_v3;                   // vsync at the last three edges
  logic [5:0]   m_spu;
  int           n_fs [0:1];                         // frame starts per mode
  int           n_copy = 0, n_same = 0;             // copies in video; same clock as a write

  function automatic logic [7:0] m_read(input logic [5:0] a, input logic [7:0] id);
    if (a < 16)     return m_wr[a * 8 +: 8];
    if (a == 6'h10) return {cap_ok, vdd_ok, m_fd, m_mh, cur_vid, cur_state};
    if (a < 6'h18)  return m_st[a - 6'h11];
    if (a == 6'h18) return {5'b0, m_irq};
    if (a == 6'h1F) return id;
    return 8'h00;
  endfunction

  always @(posedge clk or negedge rst_n) begin : model
    logic         fs, copy, pol, ov;
    logic [127:0] was_wr;
    if (!rst_n) begin
      m_wseen = 0; m_rseen = 0; m_wp = 0; m_rp = 0;
      m_wtog = 0; m_rtog = 0; m_oe = 0; m_so = 0;
      m_wr = RST_CFG; m_act = RST_CFG; m_irq = 0;
      m_mh = 0; m_fd = 0; m_soft = 0; m_rd = 0; m_rd2 = 0;
      for (int i = 0; i < 7; i++) m_st[i] = 8'h00;
      m_v1 = 0; m_v2 = 0; m_v3 = 0; m_spu = 0;
      started = 1'b1;
    end else begin
      ov     = m_act[0];
      pol    = m_act[19];
      fs     = (m_v2 != pol) && (m_v3 == pol);
      copy   = !m_irq[2] && (fs || cur_state == 2'b00);
      was_wr = m_wr;
      if (fs) n_fs[ov]++;
      if (fs && copy && cur_state != 2'b00) begin n_copy++; if (m_wp[4]) n_same++; end
      m_soft = 1'b0;
      if (m_rp[4]) begin m_rd = m_read(m_addr, 8'hA1); m_rd2 = m_read(m_addr, ID2); end
      if (m_wp[4]) begin
        if (m_addr < 16) begin
          m_wr[m_addr * 8 +: 8] = m_data & CFG_MASK[m_addr * 8 +: 8];
          m_act  = (m_wr & ~SHADOW) | (m_act & SHADOW);
          m_soft = (m_addr == 0) && m_data[7];
        end
        if (m_addr == 6'h10) begin
          if (m_data[4]) m_mh = 1'b0;
          if (m_data[5]) m_fd = 1'b0;
        end
        if (m_addr == 6'h18) m_irq = m_data[2:0];
      end
      if (copy) m_act = (was_wr & SHADOW) | (m_act & ~SHADOW);
      if (motion_hit) m_mh = 1'b1;
      if (stats_done) begin
        m_fd = 1'b1;
        for (int i = 0; i < 6; i++) m_st[i] = st_in[i];
        m_st[6] = {4'b0, ae_delta};
      end
      m_spu = ov ? 6'd0 : {pix, href, vsync};
      m_v3 = m_v2; m_v2 = m_v1; m_v1 = vsync;
      m_wp = {m_wp[3:1], m_wtog != m_wseen};  m_wseen = m_wtog;
      m_rp = {m_rp[3:1], m_rtog != m_rseen};  m_rseen = m_rtog;
    end
  end

  function automatic logic [6:0] m_otu();
    return m_act[0] ? {pix, href, vsync, pclk} : 7'd0;
  endfunction
  function automatic logic m_fs();
    return (m_v2 != m_act[19]) && (m_v3 == m_act[19]);
  endfunction
  function automatic logic m_irq_o();
    return (m_mh & m_irq[0]) | (m_fd & m_irq[1]);
  endfunction

  // Every output of both instances against the model. The details only after a mismatch.
  function automatic void compare(input string why);
    for (int n = 0; n < 2; n++) begin
      checks++;
      if ({o_cfg[n], o_spu[n], o_otu[n], o_soft[n], o_irq[n], o_sio[n], o_fs[n]} !==
          {m_act, m_spu, m_otu(), m_soft, m_irq_o(), m_oe, m_so[n], m_fs()}) begin
        for (int a = 0; a < 16; a++)
          if (o_cfg[n][a * 8 +: 8] !== m_act[a * 8 +: 8])
            fail($sformatf("%s: dut %0d, cfg outputs of register 0x%02h", why, n, a),
                 128'(o_cfg[n][a * 8 +: 8]), 128'(m_act[a * 8 +: 8]));
        if (o_spu[n]  !== m_spu)
          fail($sformatf("%s: dut %0d, spu {pix,href,vsync}", why, n), 128'(o_spu[n]), 128'(m_spu));
        if (o_otu[n]  !== m_otu())
          fail($sformatf("%s: dut %0d, otu {pix,href,vsync,pclk}", why, n), 128'(o_otu[n]), 128'(m_otu()));
        if (o_soft[n] !== m_soft)
          fail($sformatf("%s: dut %0d, soft_rst_pulse", why, n), 128'(o_soft[n]), 128'(m_soft));
        if (o_fs[n]   !== m_fs())
          fail($sformatf("%s: dut %0d, frame_start", why, n), 128'(o_fs[n]), 128'(m_fs()));
        if (o_irq[n]  !== m_irq_o())
          fail($sformatf("%s: dut %0d, motion_irq", why, n), 128'(o_irq[n]), 128'(m_irq_o()));
        if (o_sio[n]  !== {m_oe, m_so[n]})
          fail($sformatf("%s: dut %0d, {sio_oe,sio_out}", why, n), 128'(o_sio[n]), 128'({m_oe, m_so[n]}));
      end
    end
  endfunction

  always @(posedge clk) if (errors >= MAX_ERRORS && !finished) begin
    $display("INFO  too many errors, stopped early");
    finish_test();
  end

  int n_soft = 0;
  always @(posedge clk) if (started) begin
    #(T_CHK);
    compare("every clock");
    if (o_soft[0] !== 1'b0) n_soft++;
    scoreboard();
  end

  // otu_* is combinational: it follows the pins at once, and has no pulse while not selected.
  always @(pix or href or vsync or pclk or o_otu[0]) if (started) begin
    #50 chk("otu follows the pins at once", 128'(o_otu[0]), 128'(m_otu()));
  end

  // ---------------------------------------------------------------- time helpers
  // Wait a little if now is too close to a rising edge of clk or to the check.
  task automatic away();
    int m;
    m = int'($time % T);
    if ((m >= T / 2 - 200 && m <= T / 2 + 200) ||
        (m >= T / 2 + T_CHK - 200 && m <= T / 2 + T_CHK + 200)) #500;
  endtask

  // ---------------------------------------------------------------- video source
  typedef enum int {D_ZERO, D_ONES, D_PATTERN, D_RANDOM} vdata_t;
  bit     v_cam = 1'b0, v_vpol = 1'b0, v_hpol = 1'b0;   // how the source drives the pins
  bit     v_on = 1'b0, v_busy = 1'b0;                   // background frames
  int     v_px = 1_000;                                 // direct mode: pin delay after the edge
  int     v_frames = 0;
  logic [3:0] sb_q [$];                                 // sent, not yet seen
  bit     sb_on = 1'b0;
  int     sb_sent = 0, sb_seen = 0;

  task automatic vwait(input int n);                    // n clocks of the source
    if (n <= 0) return;
    if (v_cam) begin
      #(n * T);
      away();
    end else begin
      repeat (n) @(posedge clk);
      #(v_px);
    end
  endtask

  task automatic v_idle_pins();
    pix = 4'h0; href = v_hpol; vsync = v_vpol; pclk = 1'b0;
  endtask

  task automatic frame(input int lines, input int pieces, input vdata_t kind);
    int  half, vs_w, vs_first, blank;
    logic [3:0] p;
    if (is_max) begin
      half = 5; vs_w = $urandom_range(40, 200); vs_first = 400; blank = $urandom_range(50, 200);
    end else begin
      half = 2; vs_w = 2; vs_first = 96 - 32; blank = 1;
    end
    v_frames++;
    // The last piece of the frame before is at least 32 clocks old here.
    vsync = ~v_vpol;
    vwait(vs_w);
    vsync = v_vpol;
    vwait(vs_first - vs_w);
    for (int l = 0; l < lines; l++) begin
      for (int i = 0; i < pieces; i++) begin
        case (kind)
          D_ZERO:    p = 4'h0;
          D_ONES:    p = 4'hF;
          D_PATTERN: p = 4'(1 << (i % 4)) ^ ((i + l) % 8 >= 4 ? 4'hF : 4'h0);
          default:   p = 4'($urandom());
        endcase
        pix  = p;
        href = ~v_hpol;
        if (sb_on) begin sb_q.push_back(p); sb_sent++; end
        if (v_cam) begin                            // data change while pclk falls
          pclk = 1'b0; vwait(is_max ? $urandom_range(half, 3 * half) : half);
          pclk = 1'b1; vwait(is_max ? $urandom_range(half, 3 * half) : half);
        end else begin                              // pclk is not used, but moves
          pclk = 1'($urandom()); vwait(1);
        end
      end
      pclk = 1'b0;
      href = v_hpol;
      pix  = (kind == D_ZERO) ? 4'h0 : 4'($urandom());
      if (l != lines - 1) vwait(blank);
    end
    vwait((is_max ? $urandom_range(100, 400) : 32) - 1);   // the last piece itself took one clock
  endtask

  function automatic vdata_t pick_data();
    case ($urandom_range(0, 3))
      0:       return is_max ? D_ONES : D_ZERO;
      1:       return D_PATTERN;
      default: return D_RANDOM;
    endcase
  endfunction

  initial forever begin
    @(posedge clk);
    if (v_on) begin
      v_busy = 1'b1;
      if (v_cam) begin #($urandom_range(1, T)); away(); end else #(v_px);
      do                                            // at least one frame per v_start
        frame($urandom_range(1, 3), is_max ? $urandom_range(16, 160) : 4 * $urandom_range(1, 8),
              pick_data());
      while (v_on);
      v_busy = 1'b0;
    end
  end

  task automatic v_start();
    v_on = 1'b1;
    wait (v_busy);
  endtask
  task automatic v_stop();
    v_on = 1'b0;
    wait (!v_busy);
    repeat (8) @(negedge clk);
  endtask

  // Called at every check. Camera: a piece is taken at the rising edge of otu_pclk (below).
  function automatic void sb_take(input logic [3:0] p);
    sb_seen++;
    checks++;
    if (sb_q.size() == 0) fail("piece at the output that was not sent", 128'(p), 0);
    else begin
      if (p !== sb_q[0]) fail("piece at the output", 128'(p), 128'(sb_q[0]));
      void'(sb_q.pop_front());
    end
  endfunction
  function automatic void scoreboard();
    if (sb_on && !v_cam) begin
      if (o_spu[0][1] === ~v_hpol) sb_take(o_spu[0][5:2]);
      chk("otu is 0 in direct mode", 128'(o_otu[0]), 0);
    end
  endfunction
  always @(posedge o_otu[0][0]) if (sb_on) begin
    if (v_cam && o_otu[0][2] === ~v_hpol) sb_take(o_otu[0][6:3]);
  end
  always @(o_spu[0]) if (sb_on && v_cam) chk("spu is 0 in camera mode", 128'(o_spu[0]), 0);

  // ---------------------------------------------------------------- events and status
  bit ev_on = 1'b0, ev_lock = 1'b0;                 // lock: cur_state belongs to the host thread
  initial forever begin
    @(negedge clk);
    if (ev_on) begin
      motion_hit = ($urandom_range(0, 255) == 0);
      stats_done = ($urandom_range(0, 255) == 0);
      if ($urandom_range(0, 15) == 0) st_in[$urandom_range(0, 5)] = 8'($urandom());
      if ($urandom_range(0, 15) == 0) ae_delta = 4'($urandom());
      if ($urandom_range(0, 255) == 0) {cur_vid, vdd_ok, cap_ok} = 4'($urandom());
      if (!ev_lock && $urandom_range(0, 999) == 0) cur_state = 2'($urandom());
    end
  end
  task automatic ev_stop();
    ev_on = 1'b0;
    @(posedge clk);
    @(negedge clk);
    motion_hit = 1'b0; stats_done = 1'b0;
    @(negedge clk);
  endtask

  task automatic pulse(input bit mh, input bit sd);  // one clock; the inputs change after it
    @(negedge clk);
    motion_hit = mh; stats_done = sd;
    @(negedge clk);
    motion_hit = 1'b0; stats_done = 1'b0;
    if (sd) begin
      for (int i = 0; i < 6; i++) st_in[i] = ~st_in[i];
      ae_delta = ~ae_delta;
    end
    @(negedge clk);
  endtask

  task automatic set_state(input logic [1:0] s);
    @(negedge clk) cur_state = s;
    repeat (3) @(negedge clk);
  endtask

  // ---------------------------------------------------------------- host
  int   t_hi_min = 4 * T;                           // MIN set: high time; low = 8 clocks - high
  logic h_smp, h_smp2, h_oe_smp;                    // lines and sio_oe at the last rising edge
  event ev_req;                                     // a request toggle just changed
  int   n_frames = 0;

  function automatic int t_half(input bit high);
    if (!is_max) return high ? t_hi_min : 8 * T - t_hi_min;
    if ($urandom_range(0, 79) == 0) return $urandom_range(100 * T, 300 * T);
    return $urandom_range(10 * T, 45 * T);
  endfunction

  // One bit. Starts and ends at a falling edge. req: 1 = write request, 2 = read request.
  task automatic h_bit(input logic v, input bit drive, input int req, input logic [5:0] a,
                       input logic [7:0] d, input int rbit);
    h_d  = v;
    h_oe = drive;
    #(t_half(1'b0));
    away();
    h_smp    = sio;
    h_smp2   = sio2;
    h_oe_smp = o_sio[0][1];
    checks++;
    if ((h_oe & (o_sio[0][1] | o_sio[1][1])) !== 1'b0 || $isunknown({sio, sio2}))
      fail("contention or X on the data line {host,chip,line}", 128'({h_oe, o_sio[0][1], sio}), 0);
    cfg_sck = 1'b1;
    if (req == 1) begin m_addr = a; m_data = d; m_wtog = ~m_wtog; -> ev_req; end
    if (req == 2) begin m_addr = a;             m_rtog = ~m_rtog; -> ev_req; end
    #(t_half(1'b1));
    away();
    cfg_sck = 1'b0;
    // The chip drives rd_data[7..0] from the falling edges after bits 9 to 16 (cfg_if.md 7.2).
    m_oe = (rbit >= 0);
    m_so = (rbit >= 0) ? {m_rd2[rbit], m_rd[rbit]} : 2'b00;
  endtask

  // Release the line and wait with cfg_sck low.
  task automatic idle(input int clks);
    h_oe = 1'b0;
    #(clks * T);
  endtask
  task automatic settle();                          // longer than any access
    idle(12);
    @(negedge clk);
  endtask

  task automatic ones(input int n);                 // clocks with the line at 1: ignored
    repeat (n) h_bit(1'b1, 1'b0, 0, 6'h00, 8'h00, -1);
  endtask

  task automatic wr(input logic [5:0] a, input logic [7:0] d, input logic stop = 1'b1);
    logic [0:16] f;
    f = {2'b00, a, d, stop};
    for (int b = 0; b < 17; b++) begin
      h_bit(f[b], 1'b1, (b == 16 && stop) ? 1 : 0, a, d, -1);
      if (h_oe_smp !== 1'b0) fail("chip drives in a write", 128'(h_oe_smp), 0);
    end
    n_frames++;
  endtask

  task automatic rd(input logic [5:0] a, output logic [7:0] got, output logic [7:0] got2);
    logic [0:7] f;
    f = {2'b01, a};
    got = 'x; got2 = 'x;
    for (int b = 0; b < 19; b++) begin
      h_bit((b < 8) ? f[b] : 1'b1, b < 8, (b == 7) ? 2 : 0, a, 8'h00,
            (b >= 9 && b <= 16) ? 16 - b : -1);
      if (b >= 10 && b <= 17) begin
        got = {got[6:0], h_smp}; got2 = {got2[6:0], h_smp2};
      end
      chk("chip drives exactly in bits 10 to 17", 128'(h_oe_smp), 128'(b >= 10 && b <= 17));
    end
    chk($sformatf("read of 0x%02h", a), 128'(got), 128'(m_rd));
    chk($sformatf("read of 0x%02h, second instance", a), 128'(got2), 128'(m_rd2));
    n_frames++;
  endtask

  task automatic rdx(input logic [5:0] a, input logic [7:0] lit);
    logic [7:0] g, g2;
    rd(a, g, g2);
    chk($sformatf("read of 0x%02h, literal", a), 128'(g), 128'(lit));
    chk($sformatf("read of 0x%02h, literal, second instance", a), 128'(g2),
        128'((a == 6'h1F) ? ID2 : lit));
  endtask
  task automatic rdm(input logic [5:0] a);          // against the model only
    logic [7:0] g, g2;
    rd(a, g, g2);
  endtask

  // Reset. cfg_sck is low at the release; the release is as far from clk edges as the start.
  task automatic do_reset(input int len = 2 * T);
    away();
    rst_n = 1'b0;
    h_oe  = 1'b0;
    #100;
    compare("just after rst_n falls");
    chk("cfg outputs in reset, literal", o_cfg[0], RST_CFG);
    chk("other outputs in reset, literal",
        128'({o_spu[0], o_otu[0], o_soft[0], o_irq[0], o_sio[0]}), 0);
    #(len / 4 - 100) cfg_sck = 1'b0;
    #(len - len / 4);
    away();
    rst_n = 1'b1;
  endtask

  // ---------------------------------------------------------------- shared sequences
  function automatic logic [7:0] own(input int a);  // distinct per register, after the mask too
    return 8'(a * 8'h1D + 8'h43);
  endfunction
  function automatic logic [127:0] own_all(input logic [7:0] x);
    for (int a = 0; a < 16; a++) own_all[a * 8 +: 8] = own(a) ^ x;
    return own_all & CFG_MASK;
  endfunction

  // Put the chip in SLEEP and select mode and polarity. The pins end at their idle level.
  task automatic setup_video(input bit cam, input bit vpol, input bit hpol);
    set_state(2'b00);
    wr(6'h18, 8'h00);
    wr(6'h02, {4'b0100, vpol, hpol, 2'b01});
    @(negedge clk);
    v_cam = cam; v_vpol = vpol; v_hpol = hpol;
    v_idle_pins();
    wr(6'h00, {7'b0001000, cam});
    settle();
    chk("cfg_ov_mode, cfg_vsync_pol, cfg_href_pol",
        128'({o_cfg[0][0], o_cfg[0][19], o_cfg[0][18]}), 128'({cam, vpol, hpol}));
  endtask

  task automatic wr_shadow(input logic [127:0] v);  // 0x06 to 0x0D and auto_ae_en
    for (int a = 6; a < 14; a++) wr(6'(a), v[a * 8 +: 8]);
    wr(6'h00, {2'b00, v[5], 4'b1000, o_cfg[0][0]});
  endtask

  // A vsync edge at any legal time, and the literal timing of the copy: with vsync changed
  // before edge 1, frame_start is high from edge 2 to 3 and cfg_* are new after edge 3.
  task automatic vsync_edge(input bit active, input logic [127:0] old_v, input logic [127:0] new_v);
    if (v_cam) begin #($urandom_range(1, T)); away(); end
    else       begin @(posedge clk); #($urandom_range(0, 1) ? 1_000 : 9_000); end
    vsync = v_vpol ^ active;
    for (int e = 1; e <= 8; e++) begin
      @(posedge clk) #1_000;
      chk($sformatf("shadow settings after edge %0d of vsync", e), o_cfg[0] & SHADOW,
          ((e < 3) ? old_v : new_v) & SHADOW);
    end
  endtask

  // ---------------------------------------------------------------- tests
  task automatic t_first();
    start_test("reset, then CHIP_ID first, default and overridden");
    #(5 * T + 137);
    do_reset(4 * T);
    idle(20);
    rdx(6'h1F, 8'hA1);
    rdx(6'h1F, 8'hA1);
    start_test("reset values");
    settle();
    chk("cfg outputs, reset values", o_cfg[0], RST_CFG);
    for (int a = 0; a < 64; a++)
      rdx(6'(a), (a < 16) ? RST[a] : (a == 31) ? 8'hA1 : 8'h00);
  endtask

  task automatic t_patterns();
    logic [127:0] p, was;
    start_test("distinct pattern in every register, SLEEP");
    for (int k = 0; k < 4; k++) begin
      case (k)
        0:       p = is_max ? CFG_MASK : 128'h0;
        1:       p = own_all(8'h00);
        2:       p = own_all(8'hFF);
        default: p = is_max ? 128'h0 : CFG_MASK;
      endcase
      for (int a = 0; a < 16; a++) wr(6'(a), p[a * 8 +: 8]);
      settle();
      chk("cfg outputs, literal", o_cfg[0], p);
      for (int a = 0; a < 16; a++) rdx(6'(a), p[a * 8 +: 8]);
    end
    start_test("distinct pattern while the chip is active: shadow settings wait for vsync");
    setup_video(1'b0, 1'b0, 1'b0);
    set_state(2'b10);
    for (int k = 0; k < 3; k++) begin
      p = (k == 0) ? own_all(8'h00) : (k == 1) ? own_all(8'hFF) : own_all(8'h5A);
      was = o_cfg[0];
      p = (p & ~SLEEP_ONLY) | (was & SLEEP_ONLY);
      for (int a = 0; a < 16; a++) if (a != 2 && a != 4 && a != 5) wr(6'(a), p[a * 8 +: 8]);
      settle();
      chk("only settings without shadow are new", o_cfg[0], (p & ~SHADOW) | (was & SHADOW));
      vsync_edge(1'b1, was, p);
      vsync_edge(1'b0, p, p);
      chk("all settings new after the frame start", o_cfg[0], p);
    end
    set_state(2'b00);
  endtask

  // One bit at a time from all 0 and from all 1. Everything else must stay as it is.
  task automatic t_walk();
    logic [127:0] base, one;
    logic [7:0]   d;
    int           s0;
    start_test("walk one bit through every writable field, SLEEP");
    v_cam = 1'b0; v_vpol = 1'b0;
    pix = 4'h9; href = 1'b1; vsync = 1'b0; pclk = 1'b1;
    for (int inv = 0; inv < 2; inv++) begin
      base = (inv != int'(is_max)) ? CFG_MASK : 128'h0;
      for (int a = 0; a < 16; a++) wr(6'(a), base[a * 8 +: 8]);
      settle();
      chk("base", o_cfg[0], base);
      for (int a = 0; a < 16; a++)
        for (int b = 0; b < 8; b++) begin
          one = (128'h1 << (a * 8 + b)) & CFG_MASK;
          d   = base[a * 8 +: 8] ^ 8'(1 << b);
          s0  = n_soft;
          wr(6'(a), d);
          settle();
          chk($sformatf("register 0x%02h bit %0d changed alone", a, b), o_cfg[0], base ^ one);
          chk("soft_rst_pulse only from 0x00 bit 7", 128'(n_soft - s0), 128'(a == 0 && b == 7));
          if (a == 0 && b == 0)
            chk("video follows ov_mode {spu,otu}", 128'({o_spu[0], o_otu[0]}),
                (d[0]) ? 128'({6'd0, 7'b1001_1_0_1}) : 128'({6'b1001_1_0, 7'd0}));
          wr(6'(a), base[a * 8 +: 8]);
          settle();
          chk($sformatf("register 0x%02h bit %0d back", a, b), o_cfg[0], base);
        end
    end
    start_test("walk one bit through every shadow field, through a real frame start");
    setup_video(1'b1, 1'b1, 1'b0);
    set_state(2'b11);
    wr_shadow(is_max ? CFG_MASK : 128'h0);
    vsync_edge(1'b1, o_cfg[0], is_max ? CFG_MASK : 128'h0);
    vsync_edge(1'b0, o_cfg[0], o_cfg[0]);
    base = o_cfg[0];
    for (int i = 0; i < 128; i++) if (SHADOW[i]) begin
      one = 128'h1 << i;
      wr(6'(i / 8), base[(i / 8) * 8 +: 8] ^ one[(i / 8) * 8 +: 8]);
      settle();
      chk("waits for the frame", o_cfg[0], base);
      vsync_edge(1'b1, base, base ^ one);
      chk("shadow bit changed alone", o_cfg[0], base ^ one);
      vsync_edge(1'b0, base ^ one, base ^ one);
      wr(6'(i / 8), base[(i / 8) * 8 +: 8]);
      settle();
      vsync_edge(1'b1, base ^ one, base);
      vsync_edge(1'b0, base, base);
    end
    set_state(2'b00);
  endtask

  task automatic drive_stats(input logic [51:0] v);
    @(negedge clk);
    for (int i = 0; i < 6; i++) st_in[i] = v[i * 8 +: 8];
    ae_delta = v[51:48];
  endtask

  task automatic t_inputs();
    logic [51:0] v;
    logic [5:0]  s;
    start_test("walk one bit through every measurement input");
    for (int inv = 0; inv < 2; inv++)
      for (int i = 0; i < 53; i++) begin              // 52: no bit, all 0 or all 1
        v = (i < 52) ? 52'h1 << i : 52'h0;
        if (inv != int'(is_max)) v = ~v;
        drive_stats(v);
        pulse(1'b0, 1'b1);                            // the inputs are inverted after the pulse
        if (is_max && i < 52) begin                   // slow cfg_sck: this register and the next
          rdx(6'(6'h11 + i / 8), (i / 8 == 6) ? {4'h0, v[51:48]} : v[(i / 8) * 8 +: 8]);
          if (i / 8 < 6)
            rdx(6'(6'h12 + i / 8), (i / 8 == 5) ? {4'h0, v[51:48]} : v[(i / 8 + 1) * 8 +: 8]);
        end else
          for (int r = 0; r < 7; r++)
            rdx(6'(6'h11 + r), (r == 6) ? {4'h0, v[51:48]} : v[r * 8 +: 8]);
      end
    v = {4'h9, 8'h1E, 8'hC5, 8'h6A, 8'h33, 8'hD2, 8'h87};
    drive_stats(v);
    pulse(1'b0, 1'b1);
    for (int r = 0; r < 7; r++)
      rdx(6'(6'h11 + r), (r == 6) ? {4'h0, v[51:48]} : v[r * 8 +: 8]);
    start_test("walk one bit through every status input");
    wr(6'h10, 8'h30);
    for (int inv = 0; inv < 2; inv++)
      for (int i = 0; i < 7; i++) begin
        s = (i < 6) ? 6'(1 << i) : 6'h0;
        if (inv) s = ~s;
        @(negedge clk);
        {cap_ok, vdd_ok, cur_vid, cur_state} = s;
        rdx(6'h10, {s[5:4], 2'b00, s[3:0]});
      end
    set_state(2'b00);
    cur_vid = 0; vdd_ok = 0; cap_ok = 0;
  endtask

  task automatic t_frame_start();
    logic [127:0] a, b, c;
    start_test("frame start path: exact clock, both modes, both polarities, shadow_hold");
    for (int m = 0; m < 4; m++) begin
      for (int k = 0; k < 3; k++) begin
        a = (k == 0) ? (is_max ? CFG_MASK : 128'h0) : own_all(8'(k * 85 + m));
        b = (k == 0) ? ~a : {$urandom(), $urandom(), $urandom(), $urandom()};
        c = ~a ^ 128'h0000_1206_0503_0911_3C00_0000_0000_0000;
        a &= SHADOW; b &= SHADOW; c &= SHADOW;
        setup_video(m[0], m[1], k[0]);
        wr_shadow(a);
        settle();
        chk("direct copy in SLEEP", o_cfg[0] & SHADOW, a);
        set_state(2'(1 + k));
        wr_shadow(b);
        settle();
        chk("no copy without a frame", o_cfg[0] & SHADOW, a);
        vsync_edge(1'b1, a, b);
        wr_shadow(c);                               // new values during the frame
        settle();
        chk("no copy while vsync stays active", o_cfg[0] & SHADOW, b);
        vsync_edge(1'b0, b, b);                     // the other edge does nothing
        vsync_edge(1'b1, b, c);
        vsync_edge(1'b0, c, c);
        wr(6'h18, 8'h04);                           // shadow_hold
        wr_shadow(a);
        settle();
        vsync_edge(1'b1, c, c);
        vsync_edge(1'b0, c, c);
        wr(6'h18, 8'h00);
        idle(40);
        chk("released, but no frame yet", o_cfg[0] & SHADOW, c);
        vsync_edge(1'b1, c, a);
        vsync_edge(1'b0, a, a);
        wr(6'h18, 8'h04);                           // shadow_hold also blocks the copy in SLEEP
        set_state(2'b00);
        wr_shadow(b);
        settle();
        chk("hold in SLEEP", o_cfg[0] & SHADOW, a);
        wr(6'h18, 8'h00);
        settle();
        chk("hold released in SLEEP", o_cfg[0] & SHADOW, b);
      end
    end
    start_test("shortest vsync: 2 clocks active, 2 inactive, one copy each");
    setup_video(1'b0, 1'b0, 1'b0);
    set_state(2'b01);
    for (int k = 0; k < 8; k++) begin
      int f0;
      wr(6'h07, 8'(k * 37 + 1));
      settle();
      f0 = n_fs[0];
      @(posedge clk) #1_000;
      repeat (3) begin
        vsync = 1'b1; repeat (2) @(posedge clk); #1_000;
        vsync = 1'b0; repeat (2) @(posedge clk); #1_000;
      end
      repeat (4) @(negedge clk);
      chk("model saw three frame starts", 128'(n_fs[0] - f0), 3);
      chk8("split_x", o_cfg[0][56 +: 8], 8'(k * 37 + 1));
    end
    set_state(2'b00);
  endtask

  // Write access at edge 5 after the request, other things at a chosen distance from it.
  task automatic t_meet();
    logic [7:0] v0, v1;
    start_test("exact clock of a register write and of the direct copy in SLEEP");
    setup_video(1'b0, 1'b0, 1'b0);
    for (int k = 0; k < 12; k++) begin
      v0 = o_cfg[0][31:24];
      fork
        begin wr(6'h03, ~v0); idle(12); end
        begin
          @(ev_req);
          for (int e = 1; e <= 8; e++) begin
            @(posedge clk) #1_000;
            chk8("RW setting is new after edge 5", o_cfg[0][31:24], (e < 5) ? v0 : ~v0);
          end
        end
      join
      v1 = {4'h0, o_cfg[0][83:80]};
      fork
        begin wr(6'h0A, ~v1); idle(12); end
        begin
          @(ev_req);
          for (int e = 1; e <= 8; e++) begin
            @(posedge clk) #1_000;
            chk8("shadow setting in SLEEP is new after edge 6", {4'h0, o_cfg[0][83:80]},
                 (e < 6) ? v1 : v1 ^ 8'h0F);
          end
        end
      join
      fork
        begin wr(6'h00, 8'h90); idle(12); end
        begin
          @(ev_req);
          for (int e = 1; e <= 8; e++) begin
            @(posedge clk) #1_000;
            chk("soft_rst_pulse is one clock, after edge 5", 128'(o_soft[0]), 128'(e == 5));
          end
        end
      join
      #($urandom_range(1, T));
    end
    start_test("frame start close to a write, to a hold change; events close to a clear");
    set_state(2'b11);
    wr(6'h18, 8'h00);
    for (int what = 0; what < 3; what++)            // 0: gain_r, 1: hold set, 2: hold released
      for (int k = 0; k < 7; k++) begin             // copy at edge 3 + k, write at edge 5
        settle();
        vsync = 1'b1; repeat (5) @(negedge clk);    // take everything written so far
        vsync = 1'b0; repeat (5) @(negedge clk);
        v0 = {4'h0, o_cfg[0][83:80]};
        if (what == 2) wr(6'h18, 8'h04);
        if (what != 0) wr(6'h0A, ~v0);
        settle();
        fork
          begin
            if (what == 0) wr(6'h0A, ~v0); else wr(6'h18, (what == 1) ? 8'h04 : 8'h00);
            idle(16);
          end
          begin
            @(ev_req);
            repeat (k) @(posedge clk);
            #1_000 vsync = 1'b1;
          end
        join
        chk8($sformatf("what=%0d, copy %0d clocks after the write", what, k - 2),
             {4'h0, o_cfg[0][83:80]}, ((what == 1) ? (k <= 2) : (k > 2)) ? v0 ^ 8'h0F : v0);
        vsync = 1'b0;
        wr(6'h18, 8'h00);
      end
    for (int s = 0; s < 2; s++)
      for (int k = 1; k < 8; k++) begin             // event in clock k, clear in clock 5
        @(negedge clk);
        pulse(1'b1, 1'b1);
        fork
          begin wr(6'h10, s ? 8'h20 : 8'h10); idle(16); end
          begin
            @(ev_req);
            repeat (k - 1) @(posedge clk);
            #1_000;
            if (s) stats_done = 1'b1; else motion_hit = 1'b1;
            @(posedge clk) #1_000;
            stats_done = 1'b0; motion_hit = 1'b0;
          end
        join
        rdx(6'h10, {2'b00, s ? (k >= 5) : 1'b1, s ? 1'b1 : (k >= 5), 4'b0011});
      end
    wr(6'h10, 8'h30);
    set_state(2'b00);
  endtask

  // Settings that may change while video runs.
  task automatic traffic(input int n);
    logic [5:0] a;
    repeat (n) begin
      a = 6'($urandom_range(6, 13));
      case ($urandom_range(0, 3))
        0:       wr(a, 8'($urandom()));
        1:       wr(6'h03, 8'($urandom()));
        2:       rdm(6'($urandom()));
        default: rdm(a);
      endcase
      if (!is_max) t_hi_min = $urandom_range(T, 7 * T);
      idle($urandom_range(0, 6));
    end
    t_hi_min = 4 * T;
  endtask

  task automatic t_modes();
    int f0, c0;
    start_test("mode switching over the serial port, video and configuration at the same time");
    for (int m = 0; m < 8; m++) begin
      setup_video(m[0], m[1], m[2]);
      set_state(2'b10);
      sb_q.delete();
      sb_sent = 0; sb_seen = 0; sb_on = 1'b1;
      f0 = v_frames; c0 = n_fs[m[0]];
      v_px = m[1] ? 1_000 : 9_000;
      v_start();
      traffic(is_max ? 14 : 50);
      while (sb_seen <= 100 || v_frames - f0 < 3) traffic(2);   // long frames
      v_stop();
      chk("every piece came out", 128'(sb_seen), 128'(sb_sent));
      chk("nothing left", 128'(sb_q.size()), 0);
      chk("one frame start per frame", 128'(n_fs[m[0]] - c0), 128'(v_frames - f0));
      chk("enough video", 128'(sb_seen > 100 && v_frames - f0 >= 3), 1);
      sb_on = 1'b0;
    end
    start_test("ov_mode written while the pins move");
    v_vpol = 1'b0; v_hpol = 1'b0;
    setup_video(1'b0, 1'b0, 1'b0);
    v_start();
    for (int k = 0; k < 10; k++) begin
      wr(6'h00, {7'b0001000, ~k[0]});
      idle($urandom_range(20, 200));
      chk("only one side can move", 128'(k[0] ? |o_otu[0] : |o_spu[0]), 0);
    end
    v_stop();
  endtask

  task automatic t_startup();
    logic [127:0] p;
    logic [51:0]  v;
    start_test("typical start-up, operation and return to SLEEP");
    for (int m = 0; m < 4; m++) begin
      set_state(2'b00);
      v_cam = m[0]; v_vpol = m[1]; v_hpol = m[1];
      v_idle_pins();
      cur_vid = 2'b00; vdd_ok = 1'b0; cap_ok = 1'b1;
      do_reset(3 * T);
      idle(10);
      rdx(6'h1F, 8'hA1);
      rdx(6'h10, 8'h80);
      chk("force_sleep after reset", 128'(o_cfg[0][4]), 1);
      p = own_all(8'(m * 8'h33));
      p[7:0]   = {2'b00, 1'b1, 1'b1, 3'b010, m[0]};  // force_sleep, auto_ae_en, gray8, ov_mode
      p[23:16] = {4'b0110, m[1], m[1], 2'b01};
      for (int a = 15; a >= 0; a--) wr(6'(a), p[a * 8 +: 8]);
      for (int a = 0; a < 16; a++) rdx(6'(a), p[a * 8 +: 8]);
      wr(6'h18, 8'h03);
      settle();
      chk("all settings ready before power-up", o_cfg[0], p);
      p[4] = 1'b0;
      wr(6'h00, p[7:0]);                              // start
      settle();
      chk("force_sleep released", o_cfg[0], p);
      @(negedge clk); vdd_ok = 1'b1; cur_vid = 2'b01;
      set_state(2'b01);
      pulse(1'b1, 1'b0);
      chk("motion interrupt", 128'(o_irq[0]), 1);
      rdx(6'h10, 8'hD5);
      wr (6'h10, 8'h10);
      settle();
      chk("motion interrupt cleared", 128'(o_irq[0]), 0);
      set_state(2'b10);
      v_start();
      for (int f = 0; f < 3; f++) begin
        logic [127:0] was;
        v_stop();                                     // between two frames
        was = o_cfg[0];
        wr(6'h18, 8'h07);                             // group update of the gains
        v_start();
        wr(6'h0A, 8'(f + 3)); wr(6'h0B, 8'(f + 9)); wr(6'h0C, 8'(12 - f));
        settle();
        chk("gains held while video runs", o_cfg[0], was);
        v_stop();
        wr(6'h18, 8'h03);
        settle();
        chk("gains wait for the frame", o_cfg[0], was);
        v_start();
        v_stop();
        p = was;
        p[83:80] = 4'(f + 3); p[91:88] = 4'(f + 9); p[99:96] = 4'(12 - f);
        chk("gains change together", o_cfg[0], p);
        v = {$urandom(), 20'($urandom())};
        drive_stats(v);
        pulse(1'b0, 1'b1);
        chk("end of frame interrupt", 128'(o_irq[0]), 1);
        rdx(6'h10, 8'hE6);
        for (int r = 0; r < 7; r++)
          rdx(6'(6'h11 + r), (r == 6) ? {4'h0, v[51:48]} : v[r * 8 +: 8]);
        wr(6'h10, 8'h20);
        settle();
        chk("end of frame interrupt cleared", 128'(o_irq[0]), 0);
        v_start();
      end
      v_stop();
      wr(6'h00, p[7:0] | 8'h10);
      settle();
      chk("force_sleep set", 128'(o_cfg[0][4]), 1);
      set_state(2'b00);
      rdx(6'h10, 8'hC4);
      rdx(6'h11, v[7:0]);                             // still there in SLEEP
    end
    cur_vid = 0; vdd_ok = 0; cap_ok = 0;
  endtask

  task automatic t_events();
    int s0;
    start_test("events, interrupt enables, clear, soft reset, discarded write");
    set_state(2'b00);
    wr(6'h10, 8'h30);
    for (int en = 0; en < 4; en++)
      for (int e = 0; e < 4; e++) begin
        wr(6'h18, 8'(en));
        pulse(e[0], e[1]);
        chk("motion_irq", 128'(o_irq[0]), 128'(|(en & e)));
        rdx(6'h10, {2'b00, e[1], e[0], 4'h0});
        wr(6'h10, 8'hCF);                             // clears nothing
        rdx(6'h10, {2'b00, e[1], e[0], 4'h0});
        wr(6'h10, 8'h10);
        settle();
        chk("motion_irq after clearing motion", 128'(o_irq[0]), 128'(en[1] & e[1]));
        rdx(6'h10, {2'b00, e[1], 5'h0});
        wr(6'h10, 8'h20);
        settle();
        chk("motion_irq after clearing both", 128'(o_irq[0]), 0);
      end
    s0 = n_soft;
    for (int a = 1; a < 16; a++) wr(6'(a), own(a));
    wr(6'h00, 8'hBC);
    settle();
    chk("one soft_rst_pulse", 128'(n_soft - s0), 1);
    chk("soft reset does not reset the settings", o_cfg[0],
        (own_all(8'h00) & ~128'hFF) | 128'h3C);
    rdx(6'h00, 8'h3C);
    for (int a = 0; a < 25; a++) wr(6'(a), ~own(a), 1'b0);
    settle();
    chk("writes with STOP = 0 change nothing", o_cfg[0], (own_all(8'h00) & ~128'hFF) | 128'h3C);
    chk("no soft_rst_pulse from a discarded write", 128'(n_soft - s0), 1);
    wr(6'h18, 8'h00);
  endtask

  task automatic t_reset();
    logic [7:0] g, g2;
    start_test("reset of the whole block during traffic, two clocks long");
    for (int t = 0; t < 2; t++)
      for (int b = 0; b < (t ? 19 : 17); b++)
        for (int l = 0; l < (is_max ? 1 : 2); l++) begin
          setup_video(b[0], b[1], 1'b0);
          for (int a = 6; a < 16; a++) if (!is_max || a % 4 == b % 4) wr(6'(a), ~RST[a]);
          wr(6'h03, 8'hEF);
          wr(6'h18, 8'h03);
          if (m_wtog == 1'b0) wr(6'h18, 8'h03);
          rdm(6'h03);
          if (m_rtog == 1'b0) rdm(6'h03);
          pulse(1'b1, 1'b1);
          chk("interrupt before the reset", 128'(o_irq[0]), 1);
          set_state(2'b11);
          v_start();
          ev_lock = 1'b1;
          ev_on   = 1'b1;
          fork
            begin : frm
              if (t) rd(6'h03, g, g2); else wr(6'h0F, 8'h55);
            end
            begin
              repeat (b + 1) @(posedge cfg_sck);
              if (l) @(negedge cfg_sck);
              #($urandom_range(300, 3 * T));
              disable frm;
            end
          join
          do_reset();
          v_on = 1'b0;                                // the frame goes on after the reset
          idle(30);
          chk("cfg outputs after the reset, no false write", o_cfg[0], RST_CFG);
          rdx(6'h1F, 8'hA1);
          rdx(6'h03, 8'h10);
          rdx(6'h0F, 8'hA0);
          wr (6'h0F, 8'h3C);
          rdx(6'h0F, 8'h3C);
          v_stop();
          ev_stop();
          ev_lock = 1'b0;
        end
  endtask

  task automatic t_random();
    logic [5:0] a;
    logic [7:0] d;
    int         f0, c0;
    start_test("random configuration, video, events and status together");
    f0 = v_frames; c0 = n_fs[0] + n_fs[1];
    setup_video(1'b0, 1'b0, 1'b0);
    v_start();
    ev_on = 1'b1;
    for (int i = 0; i < (is_max ? 6000 : 30000); i++) begin
      if (!is_max && i % 16 == 0) t_hi_min = $urandom_range(T / 2, 7 * T + T / 2);
      case ($urandom_range(0, 19))
        0:       idle($urandom_range(1, 60));
        1:       #($urandom_range(1, T));
        2:       ones($urandom_range(1, 4));
        default: ;
      endcase
      a = ($urandom_range(0, 9) < 9) ? 6'($urandom_range(0, 24)) : 6'($urandom());
      d = 8'($urandom());
      if (a == 6'h18 && $urandom_range(0, 1)) d[2] = 1'b0;
      if ($urandom_range(0, 299) == 0) begin
        do_reset($urandom_range(2 * T, 6 * T));
        idle(4);
      end else if ($urandom_range(0, 59) == 0) begin  // new video mode, in SLEEP
        ev_lock = 1'b1;
        v_stop();
        set_state(2'b00);
        for (int r = 0; r < 6; r++)
          if (r != 2) wr(6'(r), (r == 0) ? {2'b00, 6'($urandom())} : 8'($urandom()));
        d = 8'($urandom());
        wr(6'h02, d);
        settle();
        @(negedge clk);
        v_cam = o_cfg[0][0]; v_vpol = d[3]; v_hpol = d[2]; v_px = $urandom_range(1_000, 9_000);
        v_idle_pins();
        set_state(2'($urandom()));
        v_start();
        ev_lock = 1'b0;
      end else if ($urandom_range(0, 2) == 0) rdm(a);
      else begin
        if (a < 16) d = (d & ~SLEEP_ONLY[a * 8 +: 8]) |
                        (o_cfg[0][a * 8 +: 8] & SLEEP_ONLY[a * 8 +: 8]);
        wr(a, d, $urandom_range(0, 9) != 0);
      end
    end
    v_stop();
    ev_stop();
    settle();
    for (int i = 0; i < 64; i++) rdm(6'(i));
    chk("random video ran", 128'(v_frames - f0 > 100 && n_fs[0] + n_fs[1] - c0 > 100), 1);
  endtask

  // ---------------------------------------------------------------- main
  task automatic finish_test();
    if (!finished) begin
      finished = 1'b1;
      $display("INFO  set=%s serial frames=%0d video frames=%0d frame starts direct=%0d camera=%0d",
               set_name, n_frames, v_frames, n_fs[0], n_fs[1]);
      $display("INFO  shadow copies=%0d, of these in the clock of a write=%0d, soft resets=%0d",
               n_copy, n_same, n_soft);
      $display("INFO  set=%s checks=%0d errors=%0d", set_name, checks, errors);
      if (errors == 0) $display("TEST PASSED");
      else             $display("TEST FAILED (%0d errors)", errors);
      $finish;
    end
  endtask

  initial begin
    for (int i = 0; i < 6; i++) st_in[i] = 8'h00;
    n_fs = '{0, 0};
    if (!$value$plusargs("SET=%s", set_name)) set_name = "(none)";
    if (set_name == "max") is_max = 1'b1;
    else if (set_name != "min") begin
      $display("ERROR use +SET=min or +SET=max, got '%s'", set_name);
      errors++;
      finish_test();
    end
    if ($test$plusargs("VCD")) begin
      $dumpfile({"cru_", set_name, ".vcd"});
      $dumpvars(0, tb_cru);
    end
    if (!finished) begin
      t_first();
      t_patterns();
      t_walk();
      t_inputs();
      t_frame_start();
      t_meet();
      t_modes();
      t_startup();
      t_events();
      t_reset();
      t_random();
      chk("both modes, copies, copy in the clock of a write, soft resets all happened",
          128'(n_fs[0] > 50 && n_fs[1] > 50 && n_copy > 50 && n_same > 0 && n_soft > 0), 1);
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
