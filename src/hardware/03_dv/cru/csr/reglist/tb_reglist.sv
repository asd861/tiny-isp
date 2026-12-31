// Self-checking unit testbench for `reglist`.
// Every expected value comes from 00_spec/cru/csr/reglist/reglist.md.
//
//   +SET=min  registers 8'h00, status/statistics inputs at minimum (ae_delta 0 and -8)
//   +SET=max  registers 8'hFF, status/statistics inputs at maximum (ae_delta all ones and +7)
//   +VCD      write waves to reglist_<set>.vcd
//
// Two layers of checking:
//   1. Directed checks (chk / chk_cfg / rd_chk) with values worked out from the spec tables.
//   2. A clock-by-clock reference model, compared with every output twice per clock
//      (4 ns after each clock edge), which catches any change that is early, late or unexpected.
//
// Timing: 10 ns clock. Inputs change on negedge clk, the DUT samples on posedge clk.
// Every stimulus task starts and ends at a negedge.

`timescale 1ns/1ps

module tb_reglist;

  localparam time      TIMEOUT     = 2ms;
  localparam int       RANDOM_CLKS = 3000;
  localparam bit [7:0] ALT_ID      = 8'h5C;   // for the CHIP_ID parameter override check

  localparam bit [5:0] SYS_CTRL = 6'h00, SPLIT_X = 6'h07, GAIN_R = 6'h0A, GAIN_G = 6'h0B,
                       GAIN_B = 6'h0C, PMU_STATUS = 6'h10, IRQ_CTRL = 6'h18, CHIP_ID_A = 6'h1F;
  localparam bit [1:0] SLEEP = 2'b00;

  // ---------------------------------------------------------------- DUT signals
  logic       clk = 1'b0;
  logic       rst_n = 1'b1;
  logic       psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
  logic [5:0] paddr = '0;
  logic [7:0] pwdata = '0;
  logic       frame_start = 1'b0, motion_hit = 1'b0, stats_done = 1'b0;
  logic [7:0] ae_mean = '0, clip_hi = '0, clip_lo = '0;
  logic [7:0] awb_r_mean = '0, awb_g_mean = '0, awb_b_mean = '0;
  logic [3:0] ae_delta = '0;
  logic [1:0] cur_state = 2'b01, cur_vid = '0;
  logic       vdd_ready_sync = 1'b0, cap_ok_sync = 1'b0;

  wire  [7:0] prdata, prdata_alt;
  wire        soft_rst_pulse, motion_irq;

  wire        cfg_ov_mode, cfg_fmt_gray8, cfg_auto_wake_en, cfg_force_stream;
  wire        cfg_force_sleep, cfg_auto_ae_en, cfg_opu_test_pat;
  wire  [1:0] cfg_force_opp_sel;
  wire        cfg_dvfs_auto_en;
  wire  [4:0] cfg_watch_period_cfg;
  wire        cfg_pclk_en, cfg_pclk_pol, cfg_href_pol, cfg_vsync_pol;
  wire        cfg_nibble_lsb_first, cfg_wake_irq_en, cfg_cam_xclk_en, cfg_cam_xclk_sel;
  wire  [7:0] cfg_motion_thresh, cfg_frame_w_div4, cfg_frame_h_div4;
  wire        cfg_en_blc, cfg_en_dpc, cfg_en_wb, cfg_en_gamma, cfg_en_sharp, cfg_split_demo_en;
  wire  [1:0] cfg_fx_mode;
  wire  [7:0] cfg_split_x;
  wire  [4:0] cfg_blc_offset, cfg_dpc_thresh;
  wire  [3:0] cfg_gain_r, cfg_gain_g, cfg_gain_b;
  wire  [1:0] cfg_gamma_sel, cfg_sharp_k, cfg_sharp_coring;
  wire  [7:0] cfg_ae_target_lo, cfg_ae_target_hi;

  // Default CHIP_ID on purpose, so the default value itself is checked.
  reglist dut (
    .clk(clk), .rst_n(rst_n),
    .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
    .prdata(prdata),
    .frame_start(frame_start), .motion_hit(motion_hit), .stats_done(stats_done),
    .ae_mean(ae_mean), .clip_hi(clip_hi), .clip_lo(clip_lo),
    .awb_r_mean(awb_r_mean), .awb_g_mean(awb_g_mean), .awb_b_mean(awb_b_mean),
    .ae_delta(ae_delta), .cur_state(cur_state), .cur_vid(cur_vid),
    .vdd_ready_sync(vdd_ready_sync), .cap_ok_sync(cap_ok_sync),
    .cfg_ov_mode(cfg_ov_mode), .cfg_fmt_gray8(cfg_fmt_gray8),
    .cfg_auto_wake_en(cfg_auto_wake_en), .cfg_force_stream(cfg_force_stream),
    .cfg_force_sleep(cfg_force_sleep), .cfg_auto_ae_en(cfg_auto_ae_en),
    .cfg_opu_test_pat(cfg_opu_test_pat),
    .cfg_force_opp_sel(cfg_force_opp_sel), .cfg_dvfs_auto_en(cfg_dvfs_auto_en),
    .cfg_watch_period_cfg(cfg_watch_period_cfg),
    .cfg_pclk_en(cfg_pclk_en), .cfg_pclk_pol(cfg_pclk_pol), .cfg_href_pol(cfg_href_pol),
    .cfg_vsync_pol(cfg_vsync_pol), .cfg_nibble_lsb_first(cfg_nibble_lsb_first),
    .cfg_wake_irq_en(cfg_wake_irq_en), .cfg_cam_xclk_en(cfg_cam_xclk_en),
    .cfg_cam_xclk_sel(cfg_cam_xclk_sel),
    .cfg_motion_thresh(cfg_motion_thresh),
    .cfg_frame_w_div4(cfg_frame_w_div4), .cfg_frame_h_div4(cfg_frame_h_div4),
    .cfg_en_blc(cfg_en_blc), .cfg_en_dpc(cfg_en_dpc), .cfg_en_wb(cfg_en_wb),
    .cfg_en_gamma(cfg_en_gamma), .cfg_en_sharp(cfg_en_sharp),
    .cfg_split_demo_en(cfg_split_demo_en), .cfg_fx_mode(cfg_fx_mode),
    .cfg_split_x(cfg_split_x), .cfg_blc_offset(cfg_blc_offset), .cfg_dpc_thresh(cfg_dpc_thresh),
    .cfg_gain_r(cfg_gain_r), .cfg_gain_g(cfg_gain_g), .cfg_gain_b(cfg_gain_b),
    .cfg_gamma_sel(cfg_gamma_sel), .cfg_sharp_k(cfg_sharp_k), .cfg_sharp_coring(cfg_sharp_coring),
    .cfg_ae_target_lo(cfg_ae_target_lo), .cfg_ae_target_hi(cfg_ae_target_hi),
    .soft_rst_pulse(soft_rst_pulse), .motion_irq(motion_irq)
  );

  // Same inputs, different CHIP_ID. Only prdata is used.
  reglist #(.CHIP_ID(ALT_ID)) dut_alt_id (
    .clk(clk), .rst_n(rst_n),
    .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
    .prdata(prdata_alt),
    .frame_start(frame_start), .motion_hit(motion_hit), .stats_done(stats_done),
    .ae_mean(ae_mean), .clip_hi(clip_hi), .clip_lo(clip_lo),
    .awb_r_mean(awb_r_mean), .awb_g_mean(awb_g_mean), .awb_b_mean(awb_b_mean),
    .ae_delta(ae_delta), .cur_state(cur_state), .cur_vid(cur_vid),
    .vdd_ready_sync(vdd_ready_sync), .cap_ok_sync(cap_ok_sync),
    .cfg_ov_mode(), .cfg_fmt_gray8(), .cfg_auto_wake_en(), .cfg_force_stream(),
    .cfg_force_sleep(), .cfg_auto_ae_en(), .cfg_opu_test_pat(),
    .cfg_force_opp_sel(), .cfg_dvfs_auto_en(), .cfg_watch_period_cfg(),
    .cfg_pclk_en(), .cfg_pclk_pol(), .cfg_href_pol(), .cfg_vsync_pol(),
    .cfg_nibble_lsb_first(), .cfg_wake_irq_en(), .cfg_cam_xclk_en(), .cfg_cam_xclk_sel(),
    .cfg_motion_thresh(), .cfg_frame_w_div4(), .cfg_frame_h_div4(),
    .cfg_en_blc(), .cfg_en_dpc(), .cfg_en_wb(), .cfg_en_gamma(), .cfg_en_sharp(),
    .cfg_split_demo_en(), .cfg_fx_mode(), .cfg_split_x(), .cfg_blc_offset(), .cfg_dpc_thresh(),
    .cfg_gain_r(), .cfg_gain_g(), .cfg_gain_b(),
    .cfg_gamma_sel(), .cfg_sharp_k(), .cfg_sharp_coring(),
    .cfg_ae_target_lo(), .cfg_ae_target_hi(),
    .soft_rst_pulse(), .motion_irq()
  );

  // ---------------------------------------------------------------- spec section 2.3 as functions
  function automatic logic [7:0] rst_val(input logic [5:0] a);
    case (a)
      6'h00: return 8'h10;
      6'h01: return 8'h04;
      6'h02: return 8'h01;
      6'h03: return 8'h10;
      6'h04: return 8'h28;
      6'h05: return 8'h1E;
      6'h06: return 8'h1F;
      6'h07: return 8'h28;
      6'h08: return 8'h00;
      6'h09: return 8'h06;
      6'h0A: return 8'h04;
      6'h0B: return 8'h04;
      6'h0C: return 8'h04;
      6'h0D: return 8'h05;
      6'h0E: return 8'h60;
      6'h0F: return 8'hA0;
      6'h1F: return 8'hA1;
      default: return 8'h00;
    endcase
  endfunction

  // Bits that are stored and read back. soft_rst (SYS_CTRL[7]) reads 0.
  function automatic logic [7:0] rw_mask(input logic [5:0] a);
    case (a)
      6'h00: return 8'h7F;
      6'h01, 6'h02, 6'h03, 6'h04, 6'h05, 6'h06, 6'h07, 6'h0E, 6'h0F: return 8'hFF;
      6'h08, 6'h09: return 8'h1F;
      6'h0A, 6'h0B, 6'h0C: return 8'h0F;
      6'h0D: return 8'h3F;
      6'h18: return 8'h07;
      default: return 8'h00;
    endcase
  endfunction

  function automatic bit is_rw(input logic [5:0] a);
    return (a <= 6'h0F) || (a == IRQ_CTRL);
  endfunction

  function automatic bit is_shadow(input logic [5:0] a);
    return (a >= 6'h06) && (a <= 6'h0D);
  endfunction

  // DUT cfg outputs put back into register layout.
  function automatic logic [7:0] cfg_byte(input logic [5:0] a);
    case (a)
      6'h00: return {1'b0, cfg_opu_test_pat, cfg_auto_ae_en, cfg_force_sleep,
                     cfg_force_stream, cfg_auto_wake_en, cfg_fmt_gray8, cfg_ov_mode};
      6'h01: return {cfg_watch_period_cfg, cfg_dvfs_auto_en, cfg_force_opp_sel};
      6'h02: return {cfg_cam_xclk_sel, cfg_cam_xclk_en, cfg_wake_irq_en, cfg_nibble_lsb_first,
                     cfg_vsync_pol, cfg_href_pol, cfg_pclk_pol, cfg_pclk_en};
      6'h03: return cfg_motion_thresh;
      6'h04: return cfg_frame_w_div4;
      6'h05: return cfg_frame_h_div4;
      6'h06: return {cfg_fx_mode, cfg_split_demo_en, cfg_en_sharp, cfg_en_gamma,
                     cfg_en_wb, cfg_en_dpc, cfg_en_blc};
      6'h07: return cfg_split_x;
      6'h08: return {3'b0, cfg_blc_offset};
      6'h09: return {3'b0, cfg_dpc_thresh};
      6'h0A: return {4'b0, cfg_gain_r};
      6'h0B: return {4'b0, cfg_gain_g};
      6'h0C: return {4'b0, cfg_gain_b};
      6'h0D: return {2'b0, cfg_sharp_coring, cfg_sharp_k, cfg_gamma_sel};
      6'h0E: return cfg_ae_target_lo;
      6'h0F: return cfg_ae_target_hi;
      default: return 8'hxx;
    endcase
  endfunction

  // ---------------------------------------------------------------- bookkeeping
  int         errors = 0;
  int         checks = 0;
  string      set_name = "";
  string      test_name = "init";
  logic [7:0] V;            // value of the selected set: 8'h00 or 8'hFF
  logic [3:0] AE_EXT;       // signed extreme of ae_delta: -8 (min) or +7 (max)

  function automatic void fail(input string name, input logic [7:0] act, input logic [7:0] exp);
    errors++;
    $display("ERROR t=%0t [%s] %s expected=%h (%b) actual=%h (%b)",
             $time, test_name, name, exp, exp, act, act);
  endfunction

  function automatic void chk(input string name, input logic [7:0] act, input logic [7:0] exp);
    checks++;
    if (act !== exp) fail(name, act, exp);
  endfunction

  function automatic void chk_cfg(input logic [5:0] a, input logic [7:0] exp, input string why);
    chk($sformatf("cfg of 0x%02h: %s", a, why), cfg_byte(a), exp);
  endfunction

  // ---------------------------------------------------------------- reference model
  logic [7:0] m_w [0:63];     // written copies
  logic [7:0] m_a [0:63];     // active copies (0x06-0x0D used)
  logic       m_auto_ae;      // active copy of auto_ae_en
  logic [7:0] m_st [0:6];     // latched statistics, 0x11-0x17
  logic       m_mot, m_frm, m_srst;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 0; i < 64; i++) begin
        m_w[i] <= is_rw(6'(i)) ? rst_val(6'(i)) : 8'h00;
        m_a[i] <= is_shadow(6'(i)) ? rst_val(6'(i)) : 8'h00;
      end
      for (int i = 0; i < 7; i++) m_st[i] <= 8'h00;
      m_auto_ae <= 1'b0;
      m_mot     <= 1'b0;
      m_frm     <= 1'b0;
      m_srst    <= 1'b0;
    end else begin
      m_srst <= 1'b0;
      if (psel && penable && pwrite) begin
        if (is_rw(paddr)) m_w[paddr] <= pwdata & rw_mask(paddr);
        if (paddr == SYS_CTRL) m_srst <= pwdata[7];
        if (paddr == PMU_STATUS) begin
          if (pwdata[4]) m_mot <= 1'b0;
          if (pwdata[5]) m_frm <= 1'b0;
        end
      end
      if (motion_hit) m_mot <= 1'b1;      // after the clear: set wins
      if (stats_done) begin
        m_frm   <= 1'b1;
        m_st[0] <= ae_mean;
        m_st[1] <= clip_hi;
        m_st[2] <= clip_lo;
        m_st[3] <= awb_r_mean;
        m_st[4] <= awb_g_mean;
        m_st[5] <= awb_b_mean;
        m_st[6] <= {4'h0, ae_delta};
      end
      if (!m_w[IRQ_CTRL][2] && (frame_start || cur_state == SLEEP)) begin
        for (int i = 6; i <= 13; i++) m_a[i] <= m_w[i];
        m_auto_ae <= m_w[0][5];
      end
    end
  end

  function automatic logic [7:0] m_read(input logic [5:0] a);
    if (is_rw(a)) return m_w[a];
    if (a == PMU_STATUS) return {cap_ok_sync, vdd_ready_sync, m_frm, m_mot, cur_vid, cur_state};
    if (a >= 6'h11 && a <= 6'h17) return m_st[a - 6'h11];
    if (a == CHIP_ID_A) return 8'hA1;
    return 8'h00;
  endfunction

  // A mismatch that lasts for many clocks is reported once, and again if its values change.
  string seen [string];

  function automatic void mon(input string name, input logic [7:0] act, input logic [7:0] exp);
    string key;
    checks++;
    if (act === exp) begin
      if (seen.exists(name)) seen.delete(name);
    end else begin
      key = $sformatf("%b/%b", act, exp);
      if (!seen.exists(name) || seen[name] != key) begin
        seen[name] = key;
        fail({"(model) ", name}, act, exp);
      end
    end
  endfunction

  `define MON(sig, exp) mon(`"sig`", 8'(sig), 8'(exp));

  function automatic void compare_model();
    `MON(cfg_ov_mode,          m_w[0][0])
    `MON(cfg_fmt_gray8,        m_w[0][1])
    `MON(cfg_auto_wake_en,     m_w[0][2])
    `MON(cfg_force_stream,     m_w[0][3])
    `MON(cfg_force_sleep,      m_w[0][4])
    `MON(cfg_auto_ae_en,       m_auto_ae)
    `MON(cfg_opu_test_pat,     m_w[0][6])
    `MON(cfg_force_opp_sel,    m_w[1][1:0])
    `MON(cfg_dvfs_auto_en,     m_w[1][2])
    `MON(cfg_watch_period_cfg, m_w[1][7:3])
    `MON(cfg_pclk_en,          m_w[2][0])
    `MON(cfg_pclk_pol,         m_w[2][1])
    `MON(cfg_href_pol,         m_w[2][2])
    `MON(cfg_vsync_pol,        m_w[2][3])
    `MON(cfg_nibble_lsb_first, m_w[2][4])
    `MON(cfg_wake_irq_en,      m_w[2][5])
    `MON(cfg_cam_xclk_en,      m_w[2][6])
    `MON(cfg_cam_xclk_sel,     m_w[2][7])
    `MON(cfg_motion_thresh,    m_w[3])
    `MON(cfg_frame_w_div4,     m_w[4])
    `MON(cfg_frame_h_div4,     m_w[5])
    `MON(cfg_en_blc,           m_a[6][0])
    `MON(cfg_en_dpc,           m_a[6][1])
    `MON(cfg_en_wb,            m_a[6][2])
    `MON(cfg_en_gamma,         m_a[6][3])
    `MON(cfg_en_sharp,         m_a[6][4])
    `MON(cfg_split_demo_en,    m_a[6][5])
    `MON(cfg_fx_mode,          m_a[6][7:6])
    `MON(cfg_split_x,          m_a[7])
    `MON(cfg_blc_offset,       m_a[8][4:0])
    `MON(cfg_dpc_thresh,       m_a[9][4:0])
    `MON(cfg_gain_r,           m_a[10][3:0])
    `MON(cfg_gain_g,           m_a[11][3:0])
    `MON(cfg_gain_b,           m_a[12][3:0])
    `MON(cfg_gamma_sel,        m_a[13][1:0])
    `MON(cfg_sharp_k,          m_a[13][3:2])
    `MON(cfg_sharp_coring,     m_a[13][5:4])
    `MON(cfg_ae_target_lo,     m_w[14])
    `MON(cfg_ae_target_hi,     m_w[15])
    `MON(soft_rst_pulse,       m_srst)
    `MON(motion_irq,           (m_mot & m_w[24][0]) | (m_frm & m_w[24][1]))
    // prdata only matters to the bus master while it is selected for a read.
    if (psel && !pwrite) begin
      mon($sformatf("prdata at 0x%02h", paddr), prdata, m_read(paddr));
      mon($sformatf("prdata (CHIP_ID override) at 0x%02h", paddr), prdata_alt,
          (paddr == CHIP_ID_A) ? ALT_ID : m_read(paddr));
    end
  endfunction

  bit mon_en = 1'b0;
  always @(clk) begin
    #4;                     // half period is 5 ns
    if (mon_en) compare_model();
  end

  // First rising edge at 30 ns, so reset can be checked before any clock edge.
  initial begin
    #25;
    forever #5 clk = ~clk;
  end

  // ---------------------------------------------------------------- stimulus tasks
  task automatic tick(input int n = 1);
    repeat (n) @(negedge clk);
  endtask

  // One APB write; optional event pulses sit in the clock that performs the write.
  // On return (half a clock after the write edge) the stored value is visible.
  task automatic wr(input logic [5:0] a, input logic [7:0] d,
                    input logic fs = 1'b0, input logic mh = 1'b0, input logic sd = 1'b0);
    psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
    tick();
    penable = 1'b1; frame_start = fs; motion_hit = mh; stats_done = sd;
    tick();
    psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
    frame_start = 1'b0; motion_hit = 1'b0; stats_done = 1'b0;
  endtask

  task automatic rd_chk(input logic [5:0] a, input logic [7:0] exp, input string why);
    psel = 1'b1; penable = 1'b0; pwrite = 1'b0; paddr = a;
    tick();
    penable = 1'b1;
    #3;
    chk($sformatf("prdata at 0x%02h: %s", a, why), prdata, exp);
    tick();
    psel = 1'b0; penable = 1'b0;
  endtask

  task automatic pulse(input logic fs, input logic mh, input logic sd);
    frame_start = fs; motion_hit = mh; stats_done = sd;
    tick();
    frame_start = 1'b0; motion_hit = 1'b0; stats_done = 1'b0;
  endtask

  task automatic stats_in(input logic [7:0] v, input logic [3:0] ae);
    ae_mean = v; clip_hi = v; clip_lo = v;
    awb_r_mean = v; awb_g_mean = v; awb_b_mean = v;
    ae_delta = ae;
  endtask

  // Different value on each statistic, so swapped registers are seen.
  function automatic logic [7:0] st_pat(input logic [5:0] a, input logic [7:0] x);
    return (a == 6'h17) ? {4'h0, 4'h9 ^ x[3:0]} : ((8'h13 * {5'h0, a[2:0]}) ^ x);
  endfunction

  task automatic stats_pat(input logic [7:0] x);
    ae_mean    = st_pat(6'h11, x); clip_hi    = st_pat(6'h12, x); clip_lo    = st_pat(6'h13, x);
    awb_r_mean = st_pat(6'h14, x); awb_g_mean = st_pat(6'h15, x); awb_b_mean = st_pat(6'h16, x);
    ae_delta   = 4'h9 ^ x[3:0];
  endtask

  task automatic live_in(input logic [7:0] s);   // PMU_STATUS layout
    cur_state = s[1:0]; cur_vid = s[3:2]; vdd_ready_sync = s[6]; cap_ok_sync = s[7];
  endtask

  // Reset with idle bus. Leaves a non-SLEEP state.
  task automatic do_reset();
    psel = 1'b0; penable = 1'b0; pwrite = 1'b0; paddr = '0; pwdata = '0;
    frame_start = 1'b0; motion_hit = 1'b0; stats_done = 1'b0;
    stats_in(8'h00, 4'h0);
    live_in(8'h01);
    rst_n = 1'b0;
    tick(2);
    rst_n = 1'b1;
    tick();
  endtask

  task automatic start_test(input string name);
    test_name = name;
    do_reset();
    $display("INFO  t=%0t test: %s", $time, name);
  endtask

  // Different value for each register. Bit 7 of SYS_CTRL is 0.
  function automatic logic [7:0] reg_pat(input logic [5:0] a);
    return (8'h35 + 8'h25 * {2'b00, a}) & rw_mask(a);
  endfunction

  // Load all registers with reg_pat, IRQ_CTRL with irq, statistics with st_pat(x),
  // both event bits set. Needs shadow_hold = 0 on entry.
  task automatic load_pattern(input logic [7:0] irq, input logic [7:0] x);
    for (int a = 0; a < 16; a++) wr(6'(a), reg_pat(6'(a)));
    pulse(1'b1, 1'b0, 1'b0);
    wr(IRQ_CTRL, irq);
    stats_pat(x);
    pulse(1'b0, 1'b1, 1'b1);
  endtask

  // Read all 64 addresses after load_pattern.
  task automatic scan_pattern(input logic [7:0] irq, input logic [7:0] x,
                              input logic [7:0] status, input string why);
    logic [7:0] exp;
    for (int i = 0; i < 64; i++) begin
      if (i < 16)                      exp = reg_pat(6'(i));
      else if (i == 16)                exp = status;
      else if (i >= 17 && i <= 23)     exp = st_pat(6'(i), x);
      else if (i == 24)                exp = irq;
      else if (i == 31)                exp = 8'hA1;
      else                             exp = 8'h00;
      rd_chk(6'(i), exp, why);
      if (i < 16) chk_cfg(6'(i), reg_pat(6'(i)), why);
    end
  endtask

  task automatic chk_reset_outputs(input string why);
    for (int a = 0; a < 16; a++) chk_cfg(6'(a), rst_val(6'(a)), why);
    chk({"soft_rst_pulse: ", why}, 8'(soft_rst_pulse), 8'h00);
    chk({"motion_irq: ", why},     8'(motion_irq),     8'h00);
  endtask

  // ---------------------------------------------------------------- the selected stimulus set
  // prev_x: 0 = registers hold reset values, 1 = registers hold ~V.
  function automatic logic [7:0] prev_val(input logic [5:0] a, input bit prev_x);
    return prev_x ? (~V & rw_mask(a)) : rst_val(a);
  endfunction

  task automatic apply_set(input bit prev_x, input string ph);
    logic [7:0] st_old;
    st_old = prev_x ? ~V : 8'h00;

    // shadow_hold is part of IRQ_CTRL: write it first when it becomes 0, last when it becomes 1.
    if (!V[2]) begin
      wr(IRQ_CTRL, V);
      rd_chk(IRQ_CTRL, V & 8'h07, {ph, " readback"});
    end

    for (int i = 0; i < 16; i++) begin
      automatic logic [5:0] a = 6'(i);
      wr(a, V);
      if (a == SYS_CTRL) begin
        chk_cfg(a, (V & 8'h5F) | (prev_val(a, prev_x) & 8'h20),
                {ph, " RW bits new, auto_ae_en waits"});
        chk({ph, " soft_rst_pulse one clock after write"}, 8'(soft_rst_pulse), {7'b0, V[7]});
        tick();
        chk({ph, " soft_rst_pulse lasts one clock"}, 8'(soft_rst_pulse), 8'h00);
      end else if (is_shadow(a)) begin
        chk_cfg(a, prev_val(a, prev_x), {ph, " RW-S waits for frame_start"});
      end else begin
        chk_cfg(a, V & rw_mask(a), {ph, " RW one clock after write"});
      end
      rd_chk(a, V & rw_mask(a), {ph, " readback, reserved bits 0"});
    end

    tick(5);
    frame_start = 1'b1;
    #3;                                   // frame_start is high, no clock edge yet
    for (int a = 6; a <= 13; a++)
      chk_cfg(6'(a), prev_val(6'(a), prev_x), {ph, " RW-S old before the frame_start edge"});
    chk({ph, " cfg_auto_ae_en old before the frame_start edge"}, 8'(cfg_auto_ae_en),
        8'((prev_val(SYS_CTRL, prev_x) >> 5) & 8'h01));
    tick();
    frame_start = 1'b0;
    for (int a = 0; a < 16; a++)
      chk_cfg(6'(a), V & rw_mask(6'(a)), {ph, " one clock after frame_start"});

    if (V[2]) begin
      wr(IRQ_CTRL, V);
      rd_chk(IRQ_CTRL, V & 8'h07, {ph, " readback"});
    end

    // Statistics: ignored without stats_done, taken with it, then kept.
    stats_in(V, V[3:0]);
    tick(3);
    for (int a = 17; a <= 22; a++) rd_chk(6'(a), st_old, {ph, " stats_done = 0"});
    rd_chk(6'h17, st_old & 8'h0F, {ph, " stats_done = 0"});
    chk({ph, " motion_irq before events"}, 8'(motion_irq), 8'h00);
    pulse(1'b0, 1'b0, 1'b1);
    chk({ph, " motion_irq after stats_done"}, 8'(motion_irq), {7'b0, V[1]});
    stats_in(~V, ~V[3:0]);
    tick(2);
    for (int a = 17; a <= 22; a++) rd_chk(6'(a), V, {ph, " statistic latched"});
    rd_chk(6'h17, V & 8'h0F, {ph, " ae_delta latched"});

    // Signed extreme of ae_delta. Bits [7:4] must stay 0 (no sign extension).
    stats_in(V, AE_EXT);
    pulse(1'b0, 1'b0, 1'b1);
    rd_chk(6'h17, {4'h0, AE_EXT}, {ph, " ae_delta signed extreme"});

    // Events with this IRQ_CTRL value.
    wr(PMU_STATUS, 8'h30);
    chk({ph, " motion_irq after clear"}, 8'(motion_irq), 8'h00);
    pulse(1'b0, 1'b1, 1'b0);
    chk({ph, " motion_irq after motion_hit"}, 8'(motion_irq), {7'b0, V[0]});
    wr(PMU_STATUS, 8'h30);

    // Live status at the set value.
    live_in(V);
    rd_chk(PMU_STATUS, V & 8'hCF, {ph, " live status"});
    live_in(8'h01);
    rd_chk(CHIP_ID_A, 8'hA1, {ph, " chip ID"});
  endtask

  task automatic t_set();
    start_test("set values, starting from reset");
    apply_set(1'b0, "from reset");

    // Load the opposite value everywhere, so that both directions of every bit are seen.
    start_test("set values, starting from the opposite value");
    live_in({6'b0, V[0], 1'b1});          // OV_WATCH_LP for min, VIDEO_DIRECT for max
    for (int a = 0; a < 16; a++) wr(6'(a), ~V);
    pulse(1'b1, 1'b0, 1'b0);
    stats_in(~V, ~V[3:0]);
    pulse(1'b0, 1'b0, 1'b1);
    wr(PMU_STATUS, 8'h30);
    wr(IRQ_CTRL, ~V);
    apply_set(1'b1, "from opposite");
  endtask

  task automatic t_set_sleep();
    start_test("set values in SLEEP");
    cur_state = SLEEP;
    for (int i = 0; i < 16; i++) begin
      automatic logic [5:0] a = 6'(i);
      if (a == SYS_CTRL || is_shadow(a)) begin
        wr(a, ~V);
        tick(2);
        chk_cfg(a, ~V & rw_mask(a), "opposite value copied in SLEEP");
        wr(a, V);
        if (a == SYS_CTRL)
          chk_cfg(a, (V & 8'h5F) | (~V & 8'h20), "written copy first, auto_ae_en one clock later");
        else
          chk_cfg(a, ~V & rw_mask(a), "written copy first, cfg one clock later");
        tick();
        chk_cfg(a, V & rw_mask(a), "copied in SLEEP without frame_start");
      end
    end
  endtask

  // ---------------------------------------------------------------- behaviour tests
  task automatic t_power_on_reset();
    logic [7:0] exp;
    test_name = "power-on reset";
    #3  rst_n = 1'b0;
    #5  chk_reset_outputs("before any clock edge");
    mon_en = 1'b1;
    tick(2);
    rst_n = 1'b1;
    tick();
    chk_reset_outputs("after reset release");
    live_in(V | 8'h01);                   // not SLEEP
    for (int i = 0; i < 64; i++) begin
      exp = (i == 16) ? ((V | 8'h01) & 8'hCF) : rst_val(6'(i));
      rd_chk(6'(i), exp, "reset value");
    end
  endtask

  task automatic t_address_map();
    start_test("address map, unused and read-only addresses");
    load_pattern(8'h03, V);
    scan_pattern(8'h03, V, 8'h31, "all addresses after load");
    // Writes to everything that is not writable. PMU_STATUS without its two W1C bits.
    for (int i = 16; i < 64; i++) begin
      if (6'(i) != IRQ_CTRL) begin
        wr(6'(i), (i == 16) ? (V & 8'hCF)  : V);
        wr(6'(i), (i == 16) ? (~V & 8'hCF) : ~V);
      end
    end
    pulse(1'b1, 1'b0, 1'b0);              // would expose a corrupted written copy
    scan_pattern(8'h03, V, 8'h31, "after writes to unused and read-only addresses");
  endtask

  task automatic t_each_bit();
    start_test("each register bit alone");
    for (int i = 0; i < 25; i++) begin
      automatic logic [5:0] a = 6'(i);
      if (is_rw(a)) begin
        for (int b = 0; b < 8; b++) begin
          wr(a, 8'h01 << b);
          rd_chk(a, (8'h01 << b) & rw_mask(a), "single bit readback");
          if (a != IRQ_CTRL) begin
            pulse(1'b1, 1'b0, 1'b0);
            chk_cfg(a, (8'h01 << b) & rw_mask(a), "single bit on cfg");
          end
        end
        wr(a, 8'h00);
      end
    end
  endtask

  task automatic t_shadow();
    logic [7:0] n;
    start_test("shadow: held until frame_start in states 01, 10, 11");
    for (int s = 1; s <= 3; s++) begin
      do_reset();
      cur_state = 2'(s);
      n = (s == 2) ? 8'h5A : V;
      for (int a = 6; a <= 13; a++) wr(6'(a), n);
      wr(SYS_CTRL, 8'h30);                // auto_ae_en = 1
      tick(8);
      for (int a = 6; a <= 13; a++) begin
        chk_cfg(6'(a), rst_val(6'(a)), "no frame_start yet");
        rd_chk(6'(a), n & rw_mask(6'(a)), "readback is the written copy");
      end
      chk("cfg_auto_ae_en before frame_start", 8'(cfg_auto_ae_en), 8'h00);
      rd_chk(SYS_CTRL, 8'h30, "auto_ae_en readback is the written copy");
      pulse(1'b1, 1'b0, 1'b0);
      for (int a = 6; a <= 13; a++) chk_cfg(6'(a), n & rw_mask(6'(a)), "one clock after frame_start");
      chk("cfg_auto_ae_en after frame_start", 8'(cfg_auto_ae_en), 8'h01);
    end

    start_test("shadow: pending value is copied on entering SLEEP");
    wr(SPLIT_X, V);
    tick(3);
    chk_cfg(SPLIT_X, 8'h28, "still running");
    cur_state = SLEEP;
    tick();
    chk_cfg(SPLIT_X, V, "one clock after SLEEP");

    start_test("shadow: write in the same clock as frame_start");
    for (int i = 6; i <= 13; i++) begin
      automatic logic [5:0] a = 6'(i);
      wr(a, 8'h5A);                       // old written copy, not yet active
      wr(a, V, 1'b1);                     // new value together with frame_start
      chk_cfg(a, 8'h5A & rw_mask(a), "old written copy goes across");
      rd_chk(a, V & rw_mask(a), "new value is in the written copy");
      tick(3);
      chk_cfg(a, 8'h5A & rw_mask(a), "new value waits");
      pulse(1'b1, 1'b0, 1'b0);
      chk_cfg(a, V & rw_mask(a), "new value at the next frame_start");
    end
    wr(SYS_CTRL, 8'h20, 1'b1);
    chk("cfg_auto_ae_en same-clock write waits", 8'(cfg_auto_ae_en), 8'h00);
    pulse(1'b1, 1'b0, 1'b0);
    chk("cfg_auto_ae_en next frame_start", 8'(cfg_auto_ae_en), 8'h01);
  endtask

  task automatic t_shadow_hold();
    start_test("shadow_hold: blocks frame_start, group update");
    wr(IRQ_CTRL, 8'h04);
    for (int a = 6; a <= 13; a++) begin
      wr(6'(a), V);
      pulse(1'b1, 1'b0, 1'b0);            // frames start between the writes
    end
    wr(SYS_CTRL, 8'h20);
    pulse(1'b1, 1'b0, 1'b0);
    for (int a = 6; a <= 13; a++) chk_cfg(6'(a), rst_val(6'(a)), "blocked by shadow_hold");
    chk("cfg_auto_ae_en blocked by shadow_hold", 8'(cfg_auto_ae_en), 8'h00);
    chk("cfg_force_sleep (RW) is not blocked",   8'(cfg_force_sleep), 8'h00);
    wr(IRQ_CTRL, 8'h00);
    tick(3);
    for (int a = 6; a <= 13; a++) chk_cfg(6'(a), rst_val(6'(a)), "released, waits for frame_start");
    pulse(1'b1, 1'b0, 1'b0);
    for (int a = 6; a <= 13; a++) chk_cfg(6'(a), V & rw_mask(6'(a)), "all copied together");
    chk("cfg_auto_ae_en copied together", 8'(cfg_auto_ae_en), 8'h01);

    start_test("shadow_hold: blocks the copy in SLEEP");
    cur_state = SLEEP;
    wr(IRQ_CTRL, 8'h04);
    for (int a = 6; a <= 13; a++) wr(6'(a), V);
    wr(SYS_CTRL, 8'h20);
    tick(4);
    pulse(1'b1, 1'b0, 1'b0);
    for (int a = 6; a <= 13; a++) chk_cfg(6'(a), rst_val(6'(a)), "blocked in SLEEP");
    chk("cfg_auto_ae_en blocked in SLEEP", 8'(cfg_auto_ae_en), 8'h00);
    wr(IRQ_CTRL, 8'h00);
    tick();
    for (int a = 6; a <= 13; a++) chk_cfg(6'(a), V & rw_mask(6'(a)), "copied after release in SLEEP");
    chk("cfg_auto_ae_en copied after release in SLEEP", 8'(cfg_auto_ae_en), 8'h01);

    // Assumption: like every RW field, shadow_hold acts from the clock after its write.
    start_test("shadow_hold: written in the same clock as frame_start");
    wr(GAIN_R, 8'h09);
    wr(IRQ_CTRL, 8'h04, 1'b1);
    chk_cfg(GAIN_R, 8'h09, "hold 0->1 with frame_start: old hold = 0, copied");
    wr(GAIN_R, 8'h06);
    wr(IRQ_CTRL, 8'h00, 1'b1);
    chk_cfg(GAIN_R, 8'h09, "hold 1->0 with frame_start: old hold = 1, blocked");
    pulse(1'b1, 1'b0, 1'b0);
    chk_cfg(GAIN_R, 8'h06, "next frame_start");
  endtask

  task automatic t_events();
    start_test("event bits");
    // Live bits are 01 (cur_state), so PMU_STATUS reads 8'h01 | events.
    rd_chk(PMU_STATUS, 8'h01, "no events");
    pulse(1'b0, 1'b1, 1'b0);
    rd_chk(PMU_STATUS, 8'h11, "motion set");
    pulse(1'b0, 1'b0, 1'b1);
    rd_chk(PMU_STATUS, 8'h31, "frame done set");
    pulse(1'b1, 1'b0, 1'b0);
    tick(10);
    rd_chk(PMU_STATUS, 8'h31, "both stay");
    wr(PMU_STATUS, 8'h00);
    rd_chk(PMU_STATUS, 8'h31, "writing 0 clears nothing");
    wr(PMU_STATUS, 8'hCF);
    rd_chk(PMU_STATUS, 8'h31, "writing the other bits clears nothing");
    wr(PMU_STATUS, 8'h10);
    rd_chk(PMU_STATUS, 8'h21, "only motion cleared");
    pulse(1'b0, 1'b1, 1'b0);
    wr(PMU_STATUS, 8'h20);
    rd_chk(PMU_STATUS, 8'h11, "only frame done cleared");
    pulse(1'b0, 1'b0, 1'b1);
    wr(PMU_STATUS, 8'hFF);
    rd_chk(PMU_STATUS, 8'h01, "both cleared");

    // Set and clear in the same clock: set wins, starting from 0 and from 1.
    for (int k = 0; k < 2; k++) begin
      wr(PMU_STATUS, 8'h30, 1'b0, 1'b1, 1'b1);
      rd_chk(PMU_STATUS, 8'h31, "set wins, both");
    end
    wr(PMU_STATUS, 8'h30, 1'b0, 1'b1, 1'b0);
    rd_chk(PMU_STATUS, 8'h11, "motion set wins, frame done cleared");
    wr(PMU_STATUS, 8'h30, 1'b0, 1'b0, 1'b1);
    rd_chk(PMU_STATUS, 8'h21, "frame done set wins, motion cleared");
    wr(PMU_STATUS, 8'h30);
    rd_chk(PMU_STATUS, 8'h01, "later clear works");
  endtask

  task automatic t_stats();
    start_test("statistics");
    stats_pat(V);
    tick(3);
    pulse(1'b1, 1'b1, 1'b0);              // other pulses must not latch
    for (int a = 17; a <= 23; a++) rd_chk(6'(a), 8'h00, "stats_done = 0, reset value kept");
    pulse(1'b0, 1'b0, 1'b1);
    stats_pat(~V);
    tick(3);
    for (int a = 17; a <= 23; a++) rd_chk(6'(a), st_pat(6'(a), V), "latched and kept");
    pulse(1'b0, 1'b0, 1'b1);
    for (int a = 17; a <= 23; a++) rd_chk(6'(a), st_pat(6'(a), ~V), "second frame");
  endtask

  task automatic t_irq();
    logic exp;
    start_test("motion_irq, all enable and event combinations");
    for (int i = 0; i < 16; i++) begin
      automatic logic [3:0] c = 4'(i);    // {frame event, motion event, frame_irq_en, motion_irq_en}
      wr(PMU_STATUS, 8'h30);
      wr(IRQ_CTRL, {6'b0, c[1:0]});
      pulse(1'b0, c[2], c[3]);
      exp = (c[2] & c[0]) | (c[3] & c[1]);
      chk($sformatf("motion_irq events=%b enables=%b", c[3:2], c[1:0]), 8'(motion_irq), 8'(exp));
      tick(3);
      chk($sformatf("motion_irq level kept events=%b enables=%b", c[3:2], c[1:0]),
          8'(motion_irq), 8'(exp));
      wr(PMU_STATUS, 8'h30);
      chk("motion_irq removed by clearing the events", 8'(motion_irq), 8'h00);
    end
    // Enable written after the event.
    wr(IRQ_CTRL, 8'h00);
    pulse(1'b0, 1'b1, 1'b0);
    wr(IRQ_CTRL, 8'h01);
    chk("motion_irq on late enable", 8'(motion_irq), 8'h01);
    wr(IRQ_CTRL, 8'h02);
    chk("motion_irq off when the enable moves", 8'(motion_irq), 8'h00);
  endtask

  task automatic t_soft_rst();
    start_test("soft reset pulse");
    load_pattern(8'h03, V);
    psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = SYS_CTRL; pwdata = 8'h80 | reg_pat(SYS_CTRL);
    tick();
    chk("soft_rst_pulse after the setup phase", 8'(soft_rst_pulse), 8'h00);
    penable = 1'b1;
    #3;
    chk("soft_rst_pulse before the write edge", 8'(soft_rst_pulse), 8'h00);
    tick();
    psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
    chk("soft_rst_pulse one clock after the write", 8'(soft_rst_pulse), 8'h01);
    tick();
    chk("soft_rst_pulse is one clock long", 8'(soft_rst_pulse), 8'h00);
    tick(3);
    chk("soft_rst_pulse stays low", 8'(soft_rst_pulse), 8'h00);
    // SYS_CTRL[7] reads 0, and no register is reset by a soft reset.
    scan_pattern(8'h03, V, 8'h31, "registers unchanged by soft reset");
    wr(SYS_CTRL, 8'h7F);
    chk("soft_rst_pulse when bit 7 is written 0", 8'(soft_rst_pulse), 8'h00);
    wr(6'h01, 8'h80);
    chk("soft_rst_pulse on another address", 8'(soft_rst_pulse), 8'h00);
  endtask

  task automatic t_bus_gating();
    start_test("no write unless psel, penable and pwrite are all 1");
    load_pattern(8'h03, V);
    for (int c = 0; c < 7; c++) begin     // all combinations except 111
      for (int a = 0; a < 64; a++) begin
        {psel, penable, pwrite} = 3'(c);
        paddr  = 6'(a);
        pwdata = ~reg_pat(6'(a));         // all bits differ, bit 7 of SYS_CTRL set
        if (a == 16) pwdata = 8'hFF;
        tick();
        chk($sformatf("soft_rst_pulse with psel,penable,pwrite=%b", 3'(c)),
            8'(soft_rst_pulse), 8'h00);
      end
    end
    psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
    pulse(1'b1, 1'b0, 1'b0);
    scan_pattern(8'h03, V, 8'h31, "after gated writes");
  endtask

  task automatic t_comb_read();
    start_test("prdata is combinational");
    psel = 1'b1; penable = 1'b1; pwrite = 1'b0;
    // Several addresses inside one clock phase, no clock edge in between.
    paddr = 6'h01;     #0.5 chk("prdata 0x01, no clock edge", prdata, 8'h04);
    paddr = 6'h0F;     #0.5 chk("prdata 0x0F, no clock edge", prdata, 8'hA0);
    paddr = CHIP_ID_A; #0.5 chk("prdata 0x1F, no clock edge", prdata, 8'hA1);
    chk("prdata 0x1F with CHIP_ID override", prdata_alt, ALT_ID);
    paddr = 6'h20;     #0.5 chk("prdata 0x20, no clock edge", prdata, 8'h00);
    tick();
    paddr = PMU_STATUS;
    for (int i = 0; i < 64; i++) begin    // live status is not stored
      live_in({2'(i >> 4), 2'b00, 4'(i)});
      #1 chk("PMU_STATUS live, no clock edge", prdata, {2'(i >> 4), 2'b00, 4'(i)});
      tick();
    end
    psel = 1'b0; penable = 1'b0;
  endtask

  task automatic t_async_reset();
    start_test("asynchronous reset in the middle of operation");
    for (int a = 1; a < 16; a++) wr(6'(a), ~rst_val(6'(a)));
    wr(SYS_CTRL, 8'h2F);
    pulse(1'b1, 1'b0, 1'b0);
    wr(IRQ_CTRL, 8'h07);
    stats_in(8'hFF, 4'hF);
    pulse(1'b0, 1'b1, 1'b1);
    wr(SPLIT_X, 8'h55);                   // written copy differs from the active copy
    wr(SYS_CTRL, 8'hEF);
    chk("soft_rst_pulse just before reset", 8'(soft_rst_pulse), 8'h01);
    chk("motion_irq just before reset",     8'(motion_irq),     8'h01);
    chk_cfg(6'h03, 8'hEF, "just before reset");
    #1 rst_n = 1'b0;                      // between clock edges
    #1 chk_reset_outputs("no clock edge since reset went low");
    psel = 1'b1; penable = 1'b1; pwrite = 1'b0;
    for (int i = 0; i < 9; i++) begin     // 0x10-0x18, still before the clock edge
      paddr = 6'h10 + 6'(i);
      #0.2 chk($sformatf("prdata at 0x%02h: no clock edge since reset went low", paddr), prdata,
               (i == 0) ? 8'h01 : 8'h00);
    end
    tick();
    // Reset wins over writes and events.
    psel = 1'b1; penable = 1'b1; pwrite = 1'b1; pwdata = 8'hFF;
    frame_start = 1'b1; motion_hit = 1'b1; stats_done = 1'b1;
    for (int a = 0; a < 25; a++) begin
      paddr = 6'(a);
      tick();
    end
    chk_reset_outputs("writes and events during reset");
    psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
    frame_start = 1'b0; motion_hit = 1'b0; stats_done = 1'b0;
    tick();
    rst_n = 1'b1;
    tick(2);
    pulse(1'b1, 1'b0, 1'b0);              // also proves the written copies were reset
    chk_reset_outputs("after reset and a frame_start");
    for (int i = 0; i < 64; i++)
      rd_chk(6'(i), (i == 16) ? 8'h01 : rst_val(6'(i)), "after reset");
    wr(6'h03, 8'h77);
    chk_cfg(6'h03, 8'h77, "normal write after reset");
  endtask

  // Extra safety net: random legal traffic, judged only by the reference model.
  task automatic t_random();
    logic [31:0] r;
    bit          was_access;
    start_test("random traffic against the model");
    was_access = 1'b0;
    repeat (RANDOM_CLKS) begin
      r = $urandom();
      psel        = (r[2:0] != 3'd0);
      penable     = r[3] && !was_access;  // an access phase lasts one clock
      pwrite      = (r[5:4] != 2'd0);
      paddr       = (r[8:6] == 3'd0) ? r[14:9] : {1'b0, r[13:9]};
      pwdata      = r[22:15];
      frame_start = (r[25:23] == 3'd0);
      motion_hit  = (r[28:26] == 3'd0);
      stats_done  = (r[31:29] == 3'd0);
      was_access  = psel && penable;
      r = $urandom();
      live_in({r[1:0], 2'b00, r[3:2], (r[6:4] == 3'd0) ? 2'b00 : r[8:7]});
      stats_pat(r[16:9]);
      tick();
    end
    psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
    frame_start = 1'b0; motion_hit = 1'b0; stats_done = 1'b0;
    tick(2);
  endtask

  // ---------------------------------------------------------------- main
  bit finished = 1'b0;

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
    $timeformat(-9, 1, " ns", 0);
    if (!$value$plusargs("SET=%s", set_name)) set_name = "(none)";
    if (set_name == "min") begin
      V = 8'h00; AE_EXT = 4'h8;           // -8
    end else if (set_name == "max") begin
      V = 8'hFF; AE_EXT = 4'h7;           // +7
    end else begin
      $display("ERROR use +SET=min or +SET=max, got '%s'", set_name);
      errors++;
      finish_test();
    end
    if ($test$plusargs("VCD")) begin
      $dumpfile({"reglist_", set_name, ".vcd"});
      $dumpvars(0, tb_reglist);
    end

    if (!finished) begin
      t_power_on_reset();
      t_set();
      t_set_sleep();
      t_address_map();
      t_each_bit();
      t_shadow();
      t_shadow_hold();
      t_events();
      t_stats();
      t_irq();
      t_soft_rst();
      t_bus_gating();
      t_comb_read();
      t_async_reset();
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
