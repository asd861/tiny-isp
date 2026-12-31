// Part B: PMU and CRU connected as in the chip. The host uses only cfg_sck, sio and the pins.
// Behavioural camera, OTU and SPU/OPU models stand for the parts that do not exist yet.

`timescale 1ps/1ps

// ------------------------------------------------------------------ camera, clocked by cam_xclk only
module camera_model #(parameter int LINES = 4, NIBS = 8, VBLANK = 28) (
  input  logic       xclk,
  input  bit         run,                       // 0 = stops where it is
  input  int         scene,
  output logic [3:0] pix,
  output logic       href, vsync, pclk
);
  localparam int LINE = NIBS + 3, FRAME = 7 + LINES * LINE + VBLANK;
  int n = 0, pos = 0, frames = 0, x, y;
  initial begin pix = 0; href = 0; vsync = 0; pclk = 0; end
  always @(posedge xclk) if (run) begin         // pclk = xclk / 4, data changes with its falling edge
    n = (n + 1) % 4;
    if (n == 2) pclk <= #15_113 1'b1;
    if (n == 0) begin
      pclk <= #15_113 1'b0;
      pos = (pos + 1) % FRAME;
      if (pos == 0) frames++;
      vsync <= #16_113 pos < 3;
      y = (pos - 7) / LINE; x = (pos - 7) % LINE;
      href  <= #16_113 pos >= 7 && y < LINES && x < NIBS;
      pix   <= #16_113 (pos >= 7 && y < LINES && x < NIBS) ? {scene[0], 3'(x + y + scene[3:1])} : 4'd0;
    end
  end
endmodule

// ------------------------------------------------------------------ camera receiver and motion detector
module otu_model #(parameter int TOTAL = 32) (
  input  logic       clk, rst_n, pwr, iso,
  input  logic [3:0] pix,
  input  logic       href, vsync, pclk,
  input  logic [7:0] thresh,
  output logic       motion_hit, v, sof,
  output logic [3:0] nib
);
  logic [3:0] p1, p2;
  logic [1:0] h, s;
  logic [2:0] c;
  logic       s3, full, ref_ok, mh_r, v_r, sof_r;
  logic [3:0] nib_r;
  int         cnt, sum, prev, frames;
  always @(posedge clk or pwr)
    if (pwr !== 1'b1) begin
      {p1, p2, h, s, c, s3, full, ref_ok, mh_r, v_r, sof_r, nib_r} <= 'x;
    end else if (clk === 1'b1) begin
      if (!rst_n) begin
        {p1, p2, h, s, c, s3, full, ref_ok, mh_r, v_r, sof_r, nib_r} <= '0;
        cnt <= 0; sum <= 0; prev <= 0; frames <= 0;
      end else begin
        p1 <= pix; p2 <= p1; h <= {h[0], href}; s <= {s[0], vsync}; s3 <= s[1]; c <= {c[1:0], pclk};
        mh_r <= 0; v_r <= 0; sof_r <= 0;
        if (s[1] && !s3) begin sof_r <= 1; full <= 1; cnt <= 0; sum <= 0; end
        else if (c[1] && !c[2] && h[1]) begin
          v_r <= 1; nib_r <= p2;
          cnt <= cnt + 1; sum <= sum + p2;
          if (full && cnt == TOTAL - 1) begin   // frame complete
            frames <= frames + 1; full <= 0; ref_ok <= 1; prev <= sum + p2;
            if (ref_ok && (sum + p2 > prev ? sum + p2 - prev : prev - sum - p2) >= int'(thresh)) mh_r <= 1;
          end
        end
      end
    end
  assign {motion_hit, v, sof, nib} = iso === 1'b1 ? '0 : iso === 1'b0 ? {mh_r, v_r, sof_r, nib_r} : 'x;
endmodule

// ------------------------------------------------------------------ image part: sums and statistics
module isp_model #(parameter int TOTAL = 32, DLY = 60) (
  input  logic       clk, rst_n, pwr, iso, ov_mode,
  input  logic       o_v, o_sof, input logic [3:0] o_nib,
  input  logic       s_href, s_vsync, input logic [3:0] s_pix,
  output logic       stats_done,
  output logic [51:0] meas                      // {ae_mean, clip_hi, clip_lo, r, g, b, ae_delta}
);
  logic        vq, act, sd_r;
  logic [51:0] m_r;
  int          cnt, sum, w, frames;
  logic [7:0]  x;
  wire         sof = ov_mode ? o_sof : (s_vsync && !vq);
  wire         v   = ov_mode ? o_v : s_href;
  wire [3:0]   nib = ov_mode ? o_nib : s_pix;
  always @(posedge clk or pwr)
    if (pwr !== 1'b1) {vq, act, sd_r, m_r, x} <= 'x;
    else if (clk === 1'b1) begin
      if (!rst_n) begin
        {vq, act, sd_r, m_r, x} <= '0; cnt <= 0; sum <= 0; w <= 0; frames <= 0;
      end else begin
        vq <= s_vsync; sd_r <= 0;
        if (sof) begin act <= 1; cnt <= 0; sum <= 0; x <= 0; end
        else if (act && v) begin
          cnt <= cnt + 1; sum <= sum + nib; x <= {x[6:0], x[7]} ^ {4'd0, nib};
          if (cnt == TOTAL - 1) begin act <= 0; w <= DLY; end
        end
        if (w > 0) w <= w - 1;
        if (w == 1) begin
          sd_r <= 1; frames <= frames + 1;
          m_r <= {sum[7:0], x, ~x, sum[15:8], x ^ 8'h5A, sum[7:0] ^ 8'hFF, x[3:0]};
        end
      end
    end
  assign {stats_done, meas} = iso === 1'b1 ? '0 : iso === 1'b0 ? {sd_r, m_r} : 'x;
endmodule

// ------------------------------------------------------------------ PMU + CRU
module env_b import tb_pkg::*; #(
  parameter int WSW = 2, VSW = 2, QF = 4, PW = 1, LINES = 4, NIBS = 8, SDLY = 60,
  parameter bit BIG = 0,
  parameter string NAME = "B"
) ();
  localparam int TOTAL = LINES * NIBS;
  logic clk = 1'b0, rst_n = 1'b1;
  bit   clk_run = 0, en = 0, done = 0;
  string tn = "";
  cfg_t cfg;
  out_t d, m;
  logic soft, fs, mh, sd;
  logic [51:0] meas;

  // pins
  logic       cfg_sck = 1'b0, h_sio = 1'b1, h_oe = 1'b1;
  logic [3:0] v_pix = 0;
  logic       v_href = 0, v_vsync = 0, wake_ext = 0, cap = 1;
  bit         cam_sel = 0, cam_run = 1, stuck = 0;
  int         scene = 0, t_sup = 500, supply;
  logic       vdd, sio_out, sio_oe, motion_irq;
  logic [3:0] c_pix;
  logic       c_href, c_vsync, c_pclk;
  tri1        sio;
  assign sio = h_oe ? h_sio : 1'bz;
  assign sio = sio_oe ? sio_out : 1'bz;
  wire [3:0] pix_in = cam_sel ? c_pix : v_pix;
  wire       href   = cam_sel ? c_href : v_href;
  wire       vsync  = cam_sel ? c_vsync : v_vsync;
  wire       pin7   = (cam_sel & c_pclk) | wake_ext;  // cam_pclk and wake_irq share uio[7]

  initial begin #(H); forever begin #(H) if (clk_run) clk = ~clk; end end

  wire [3:0] otu_pix, spu_pix;
  wire       otu_href, otu_vsync, otu_pclk, spu_href, spu_vsync;
  wire [7:0] thresh, w4, h4, splitx, aelo, aehi;
  wire       fmt, aeen, tpat, pclk_en, pclk_pol, href_pol, vsync_pol, lsb, eblc, edpc, ewb, egam, eshp, espl;
  wire [1:0] fx, gsel, sk, sc;
  wire [3:0] gr, gg, gb;
  wire [4:0] blc, dpc;

  pmu #(.WATCH_SCALE_W(WSW), .VDD_SETTLE_W(VSW), .QUIET_FRAMES(QF), .PWR_WAIT(PW)) u_pmu (
    .clk(clk), .rst_n(rst_n), .cfg_ov_mode(cfg.ov_mode), .cfg_force_sleep(cfg.force_sleep),
    .cfg_force_stream(cfg.force_stream), .cfg_auto_wake_en(cfg.auto_wake_en),
    .cfg_wake_irq_en(cfg.wake_irq_en), .cfg_dvfs_auto_en(cfg.dvfs_auto_en),
    .cfg_watch_period_cfg(cfg.period), .cfg_force_opp_sel(cfg.opp_sel),
    .cfg_cam_xclk_en(cfg.xclk_en), .cfg_cam_xclk_sel(cfg.xclk_sel), .soft_rst_pulse(soft),
    .frame_start(fs), .motion_hit(mh), .stats_done(sd),
    .vdd_ready(vdd), .cap_energy_ok(cap), .wake_irq(pin7),
    .cur_state(d.state), .cur_vid(d.vid), .vdd_ready_sync(d.vdd_s), .cap_ok_sync(d.cap_s),
    .clk_opp(d.clk_opp), .rst_sync_n(d.rst_sync_n), .clk_otu(d.clk_otu), .clk_isp(d.clk_isp),
    .cam_xclk(d.xclk), .otu_pwr_en(d.otu_pwr), .otu_rst_n(d.otu_rst), .otu_iso_en(d.otu_iso),
    .isp_pwr_en(d.isp_pwr), .isp_rst_n(d.isp_rst), .isp_iso_en(d.isp_iso), .sys_active(d.sys_active));

  cru u_cru (
    .clk(d.clk_opp), .rst_n(d.rst_sync_n), .cfg_sck(cfg_sck), .sio_in(sio), .sio_out(sio_out), .sio_oe(sio_oe),
    .pix_in(pix_in), .href(href), .vsync(vsync), .cam_pclk(pin7),
    .otu_pix(otu_pix), .otu_href(otu_href), .otu_vsync(otu_vsync), .otu_pclk(otu_pclk),
    .spu_pix(spu_pix), .spu_href(spu_href), .spu_vsync(spu_vsync), .frame_start(fs),
    .motion_hit(mh), .stats_done(sd), .ae_mean(meas[51:44]), .clip_hi(meas[43:36]), .clip_lo(meas[35:28]),
    .awb_r_mean(meas[27:20]), .awb_g_mean(meas[19:12]), .awb_b_mean(meas[11:4]), .ae_delta(meas[3:0]),
    .cur_state(d.state), .cur_vid(d.vid), .vdd_ready_sync(d.vdd_s), .cap_ok_sync(d.cap_s),
    .soft_rst_pulse(soft), .motion_irq(motion_irq),
    .cfg_ov_mode(cfg.ov_mode), .cfg_fmt_gray8(fmt), .cfg_auto_wake_en(cfg.auto_wake_en),
    .cfg_force_stream(cfg.force_stream), .cfg_force_sleep(cfg.force_sleep), .cfg_auto_ae_en(aeen),
    .cfg_opu_test_pat(tpat), .cfg_dvfs_auto_en(cfg.dvfs_auto_en), .cfg_pclk_en(pclk_en),
    .cfg_pclk_pol(pclk_pol), .cfg_href_pol(href_pol), .cfg_vsync_pol(vsync_pol),
    .cfg_nibble_lsb_first(lsb), .cfg_wake_irq_en(cfg.wake_irq_en), .cfg_cam_xclk_en(cfg.xclk_en),
    .cfg_cam_xclk_sel(cfg.xclk_sel), .cfg_en_blc(eblc), .cfg_en_dpc(edpc), .cfg_en_wb(ewb),
    .cfg_en_gamma(egam), .cfg_en_sharp(eshp), .cfg_split_demo_en(espl),
    .cfg_force_opp_sel(cfg.opp_sel), .cfg_fx_mode(fx), .cfg_gamma_sel(gsel), .cfg_sharp_k(sk),
    .cfg_sharp_coring(sc), .cfg_gain_r(gr), .cfg_gain_g(gg), .cfg_gain_b(gb),
    .cfg_watch_period_cfg(cfg.period), .cfg_blc_offset(blc), .cfg_dpc_thresh(dpc),
    .cfg_motion_thresh(thresh), .cfg_frame_w_div4(w4), .cfg_frame_h_div4(h4), .cfg_split_x(splitx),
    .cfg_ae_target_lo(aelo), .cfg_ae_target_hi(aehi));

  wire       o_v, o_sof;
  wire [3:0] o_nib;
  camera_model #(LINES, NIBS, 28) u_cam (.xclk(d.xclk), .run(cam_run), .scene(scene), .pix(c_pix),
    .href(c_href), .vsync(c_vsync), .pclk(c_pclk));
  otu_model #(TOTAL) u_otu (.clk(d.clk_otu), .rst_n(d.otu_rst), .pwr(d.otu_pwr), .iso(d.otu_iso),
    .pix(otu_pix), .href(otu_href), .vsync(otu_vsync), .pclk(otu_pclk), .thresh(thresh),
    .motion_hit(mh), .v(o_v), .sof(o_sof), .nib(o_nib));
  isp_model #(TOTAL, SDLY) u_isp (.clk(d.clk_isp), .rst_n(d.isp_rst), .pwr(d.isp_pwr), .iso(d.isp_iso),
    .ov_mode(cfg.ov_mode), .o_v(o_v), .o_sof(o_sof), .o_nib(o_nib), .s_href(spu_href),
    .s_vsync(spu_vsync), .s_pix(spu_pix), .stats_done(sd), .meas(meas));
  supply_model u_sup (.vid(d.vid), .t_ns(t_sup), .stuck(stuck), .ready(vdd), .level(supply));

  pmu_ref #(WSW, VSW, QF, PW) u_ref (.clk(clk), .rst_n(rst_n), .cfg(cfg), .soft(soft), .fs(fs),
    .mh(mh), .sd(sd), .vdd(vdd), .cap(cap), .wirq(pin7), .o(m));
  pmu_cmp #(NAME) u_cmp (.en(en), .clk(clk), .rst_n(rst_n), .d(d), .m(m));
  pmu_mon #(PW, NAME) u_mon (.en(en), .clk(clk), .rst_n(rst_n), .xclk_sel(cfg.xclk_sel), .xclk_en(cfg.xclk_en),
    .d(d), .supply_chk(1'b1), .supply(supply));

  // X check of everything that stays on: settings, pins, events, video to the switched parts
  wire [127:0] aon = {cfg, soft, fs, mh, sd, meas, sio_out, sio_oe, sio, motion_irq, thresh, gr, gg, gb,
                      otu_pix, otu_href, otu_vsync, otu_pclk, spu_pix, spu_href, spu_vsync, eblc, fx};
  always @(aon) begin #2 if (en && $isunknown(aon)) fail({NAME, " X at the always-on side"}); end

  // measurements of the last finished frame, taken from the image part itself
  logic [51:0] last = '0;
  int n_sd = 0, n_mh = 0, n_fs = 0, n_state [4] = '{default: 0}, k_isp = 0;
  always @(posedge d.clk_opp) if (en) begin
    n_state[d.state]++;
    if (sd) begin last = meas; n_sd++; end
    if (mh) n_mh++;
    if (fs) n_fs++;
  end
  always @(posedge d.clk_isp) k_isp++;
  always @(negedge d.rst_sync_n) last = '0;

  // cam_pclk is at most 1/5 of clk_opp (pmu_clk_gen section 6): count where this does not hold
  int opp_p = 0, n_fast = 0, n_pclk = 0;
  always @(posedge c_pclk) if (en && cam_sel) begin
    if (d.otu_iso === 1'b0 && cam_run) begin
      n_pclk++;
      if (u_mon.n_opp - opp_p < 5) n_fast++;
    end
    opp_p = u_mon.n_opp;
  end

  // ---------------------------------------------------------------- helpers
  function automatic string nm(input string s); return {NAME, " [", tn, "] ", s}; endfunction
  function automatic void c(input string s, input logic [63:0] a, input logic [63:0] e);
    checks++;
    if (a !== e) fail(nm(s), a, e);
  endfunction
  task automatic start(input string s);
    tn = s;
    $display("INFO  t=%0t %s: %s", $time, NAME, s);
  endtask
  task automatic wait_clk(input int n); repeat (n) @(posedge clk); #3000; endtask

  // ---------------------------------------------------------------- serial host
  int half = 32 * T;                            // cfg_sck half period, 1/8 of OPP0
  task automatic sck_level(input int l); half = 4 * (8 >> l) * T; endtask
  task automatic align();                       // any phase, but no edge exactly on a clk edge
    int ph;
    @(posedge clk);
    ph = $urandom_range(1500, H - 1500);
    #(ph + ($urandom_range(1) ? H : 0) + $urandom_range(7) * longint'(T));
  endtask
  task automatic bits(input logic [31:0] v, input int n);
    for (int k = n - 1; k >= 0; k--) begin
      h_sio = v[k];
      #(half) cfg_sck = 1;
      #(half) cfg_sck = 0;
    end
    h_sio = 1;
  endtask
  logic [7:0] mir [64];                         // what the host wrote, masked
  localparam logic [7:0] MASK [0:24] = '{8'h7F, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'h1F, 8'h1F,
    8'h0F, 8'h0F, 8'h0F, 8'h3F, 8'hFF, 8'hFF, 0, 0, 0, 0, 0, 0, 0, 0, 8'h07};
  function automatic void mirror_reset();
    foreach (mir[k]) mir[k] = 0;
    mir[0] = 8'h10; mir[1] = 8'h04; mir[2] = 8'h01; mir[3] = 8'h10; mir[4] = 8'h28; mir[5] = 8'h1E;
    mir[6] = 8'h1F; mir[7] = 8'h28; mir[9] = 8'h06; mir[10] = 4; mir[11] = 4; mir[12] = 4; mir[13] = 5;
    mir[14] = 8'h60; mir[15] = 8'hA0; mir[31] = 8'hA1;
  endfunction
  task automatic wr(input int a, input logic [7:0] v);
    align();
    bits({15'd0, 2'b00, a[5:0], v, 1'b1}, 17);
    if (a < 25) mir[a] = v & MASK[a];
    wait_clk(33);                               // at least four clk_opp clocks for the crossing
  endtask
  task automatic rd(input int a, output logic [7:0] v);
    align();
    bits({24'd0, 2'b01, a[5:0]}, 8);
    h_oe = 0;
    for (int k = 0; k < 11; k++) begin
      #(half - 1000);
      if (k >= 2 && k < 10) begin
        c("chip drives the data line", sio_oe, 1);
        v = {v[6:0], sio};
      end else c("chip releases the data line", sio_oe, 0);
      #1000 cfg_sck = 1;
      #(half) cfg_sck = 0;
    end
    h_oe = 1;
  endtask
  task automatic rc(input string s, input int a, input logic [7:0] e);
    logic [7:0] v;
    rd(a, v);
    checks++;
    if (v !== e) fail(nm($sformatf("%s: register %02h", s, a)), v, e);
  endtask
  task automatic status(output logic [7:0] v); rd(6'h10, v); endtask
  // host view of the state: poll PMU_STATUS
  task automatic poll_state(input logic [1:0] s, input int tries, input string name);
    logic [7:0] v = 'x;
    for (int k = 0; k < tries; k++) begin status(v); if (v[1:0] === s) break; end
    c({name, ": cur_state read by the host"}, v[1:0], s);
  endtask
  task automatic wait_pin(input logic val, input int clks, input string name);  // sys_active
    int n = 0;
    while (d.sys_active !== val && n < clks) begin @(posedge clk); n++; end
    #3000 c({name, ": sys_active"}, d.sys_active, val);
  endtask
  task automatic check_stats(input string s);
    logic [7:0] v;
    rc({s, " AE_MEAN"}, 6'h11, last[51:44]);
    rc({s, " CLIP_HI"}, 6'h12, last[43:36]);
    rc({s, " CLIP_LO"}, 6'h13, last[35:28]);
    rc({s, " AWB_R"},   6'h14, last[27:20]);
    rc({s, " AWB_G"},   6'h15, last[19:12]);
    rc({s, " AWB_B"},   6'h16, last[11:4]);
    rc({s, " AE_GAIN"}, 6'h17, {4'd0, last[3:0]});
  endtask
  // Registers that do not disturb the sessions, written and read back at once
  task automatic traffic(input int n);
    static int A [10] = '{'h0E, 'h0F, 'h06, 'h07, 'h08, 'h09, 'h0A, 'h0B, 'h0C, 'h0D};
    repeat (n) begin
      int a = A[$urandom_range(9)];
      case ($urandom_range(3))
        0: wr(a, $urandom);
        1: rc("traffic read", a, mir[a]);
        2: begin wr(a, $urandom); rc("traffic write + read", a, mir[a]); end
        3: rc("traffic CHIP_ID", 6'h1F, 8'hA1);
      endcase
    end
  endtask
  // time for a level change that the host can only wait for (cur_opp cannot be read)
  task automatic wait_level();
    #(2 * t_sup * 1000);
    wait_clk(8 * ((2 << VSW) + PW + 10));
  endtask
  task automatic freq(input int opp, input int isp, input string s);
    int o0, i0;
    @(negedge clk); o0 = u_mon.n_opp; i0 = k_isp;
    repeat (96) @(negedge clk);
    c({s, ": clk_opp edges in 96 clk"}, u_mon.n_opp - o0, opp);
    c({s, ": clk_isp edges in 96 clk"}, k_isp - i0, isp);
  endtask
  // Host stops everything over the serial port and waits for SLEEP and both domains off
  task automatic host_sleep();
    wr(0, (mir[0] & 8'h7F) | 8'h10);
    poll_state(SLEEP, 40, "host_sleep");
    wait_clk(80);
    c("both domains off", {d.otu_pwr, d.isp_pwr, d.sys_active}, 0);
  endtask

  // ---------------------------------------------------------------- direct video at OPP3
  int x_sum; logic [7:0] x_x;                   // expected statistics from the pins
  task automatic v_start();
    wait_clk(1); v_vsync = 1; wait_clk(BIG ? 20 : 2); v_vsync = 0; wait_clk(BIG ? 10 : 2);
    x_sum = 0; x_x = 0;
  endtask
  task automatic v_data(input int n);           // n pieces, one per clk, line gaps
    for (int k = 0; k < n; k++) begin
      v_href = 1; v_pix = $urandom;
      x_sum += v_pix; x_x = {x_x[6:0], x_x[7]} ^ {4'd0, v_pix};
      wait_clk(1);
      if (k % NIBS == NIBS - 1) begin v_href = 0; wait_clk(BIG ? 12 : 1); end
    end
    v_href = 0;
  endtask
  task automatic v_frame();
    v_start(); v_data(TOTAL); wait_clk(96);
  endtask
  function automatic logic [51:0] x_meas();
    return {x_sum[7:0], x_x, ~x_x, x_sum[15:8], x_x ^ 8'h5A, x_sum[7:0] ^ 8'hFF, x_x[3:0]};
  endfunction

  // ================================================================ tests
  task automatic t_startup();
    logic [7:0] v;
    start("chip start and first contact over the serial port");
    #1000 rst_n = 0;
    #1000 en = 1;
    #(4 * T) clk_run = 1;
    repeat (12) @(posedge clk);
    #7000 rst_n = 1;
    mirror_reset();
    wait_clk(12);
    sck_level(0);
    rc("first access: CHIP_ID", 6'h1F, 8'hA1);
    rc("reset value SYS_CTRL", 0, 8'h10);
    rc("reset value DVFS_CTRL", 1, 8'h04);
    rc("reset value CAM_IF_CFG", 2, 8'h01);
    rc("status after reset", 6'h10, 8'hC0);
    c("asleep, all off", {d.state, d.vid, d.otu_pwr, d.isp_pwr, d.sys_active, d.xclk}, 0);
    for (int a = 3; a < 16; a++) wr(a, 8'hA5 + 8'h13 * a);
    for (int a = 3; a < 16; a++) rc("settings", a, mir[a]);
  endtask

  task automatic t_direct();
    logic [7:0] v;
    int n0;
    start("direct video session at a fixed level of 24 MHz");
    wr(6'h01, 8'h03);
    wait_level();
    rc("voltage reached", 6'h10, 8'hCC);        // SLEEP, vid 3, both supply bits
    c("vid pins", d.vid, 3);
    freq(96, 0, "SLEEP at OPP3");
    sck_level(3);
    wr(6'h18, 8'h02);                           // frame interrupt
    wr(6'h00, 8'h00);
    wait_pin(1, 8 * (PW + 8), "direct video");
    rc("status in direct video", 6'h10, 8'hCF);
    fork
      begin
        repeat (BIG ? 4 : 12) begin
          n0 = n_sd;
          v_frame();
          c("stats_done before the next frame", n_sd, n0 + 1);
          c("measurements of the whole frame", last, x_meas());
        end
      end
      traffic(BIG ? 40 : 6);
    join
    c("frame interrupt pin", motion_irq, 1);
    status(v); c("frame_done sticky", v, 8'hEF);
    wr(6'h10, 8'h20);
    status(v); c("frame_done cleared", v, 8'hCF);
    c("interrupt pin low", motion_irq, 0);
    check_stats("running");
    // force_sleep in the middle of a frame: the frame is finished first
    n0 = n_sd;
    v_start(); v_data(TOTAL / 2);
    wr(6'h00, 8'h10);
    rc("frame still in progress", 6'h10, 8'hCF);
    v_data(TOTAL - TOTAL / 2);
    c("not finished before the statistics", {d.state, d.isp_pwr}, 3'b11_1);
    wait_clk(96);
    c("the last frame was completed", n_sd, n0 + 1);
    c("measurements of the last frame", last, x_meas());
    status(v); c("SLEEP after the last frame, event kept", v, 8'hEC);
    c("image part off", {d.isp_pwr, d.isp_iso, d.sys_active}, 3'b010);
    check_stats("image part off");
    freq(96, 0, "image part off");
    wr(6'h10, 8'h30);
    wr(6'h18, 8'h00);
  endtask

  task automatic t_escape();
    logic [7:0] v;
    int n;
    start("soft reset and escape from a stopped video over the serial port");
    wr(6'h00, 8'h00);
    wait_pin(1, 8 * (PW + 8), "escape");
    v_frame();
    // soft reset between frames
    n = 0;
    fork
      wr(6'h00, 8'h80);
      repeat (17 * 8 + 60) begin @(posedge d.clk_opp); #3000 if (!d.sys_active) n++; end
    join
    c("soft reset over serial: sys_active low for 2 clocks", n, 2);
    rc("soft reset bit reads 0, settings kept", 6'h00, 8'h00);
    rc("settings kept", 6'h0A, mir[10]);
    v_frame();
    c("video works after a soft reset", last, x_meas());
    // the video stops inside a frame
    v_start(); v_data(TOTAL / 2);
    wr(6'h00, 8'h10);
    wait_clk(500);
    status(v); c("stopped frame: force_sleep alone is not enough", v[1:0], 2'b11);
    wr(6'h00, 8'h90);
    wait_clk(40);
    status(v); c("force_sleep with soft_rst reaches SLEEP", v[1:0], 2'b00);
    rc("SYS_CTRL after the escape", 6'h00, 8'h10);
    c("image part off", {d.isp_pwr, d.isp_iso, d.sys_active}, 3'b010);
    wr(6'h10, 8'h30);
  endtask

  // Full camera session. lvl < 0: automatic speed
  task automatic t_camera(input int lvl, input bit x12);
    logic [7:0] v;
    int n0, mh0;
    longint t0;
    start($sformatf("camera session, level %0d, cam_xclk %0d MHz", lvl, x12 ? 12 : 3));
    // cfg_sck for the slowest level in use; the old level may still be active
    sck_level(0);
    host_sleep();
    wr(6'h01, {3'd0, BIG ? 2'd1 : 2'd0, lvl < 0, lvl < 0 ? 2'd0 : lvl[1:0]});
    wr(6'h02, {x12, 7'h41});
    wr(6'h03, 8'(TOTAL / 2));
    wr(6'h10, 8'h30);
    wr(6'h18, 8'h01);                           // motion interrupt
    wait_level();
    sck_level(lvl < 0 ? 0 : lvl);
    cam_sel = 1; cam_run = 1;
    n0 = n_sd; mh0 = n_mh; n_fast = 0; n_pclk = 0;
    wr(6'h00, 8'h01 | 8'h04);                   // camera, timer patrol, force_sleep = 0
    // quiet scene: WATCH and SLEEP alternate, no capture
    repeat (3) begin
      t0 = $time;
      while (d.state !== WATCH && $time - t0 < 64'd40_000_000_000) @(posedge clk);
      while (d.state !== SLEEP && $time - t0 < 64'd40_000_000_000) @(posedge clk);
      #3000 c("patrol goes back to SLEEP", d.state, SLEEP);
    end
    $display("NOTE  %s: level %0d, cam_xclk %0d MHz, 3 watch periods: %0d of %0d cam_pclk periods had fewer than 5 clk_opp clocks (rule of pmu_clk_gen section 6)",
             NAME, lvl, x12 ? 12 : 3, n_fast, n_pclk);
    c("quiet scene: no motion, no frame processed", {16'(n_mh - mh0), 16'(n_sd - n0)}, 0);
    c("no interrupt", motion_irq, 0);
    // motion: change the scene in WATCH after the reference frame
    t0 = $time;
    while (!(d.state === WATCH && u_otu.frames == 1) && $time - t0 < 64'd40_000_000_000) @(posedge clk);
    #3000 scene += 3;                           // the sum changes by 8 per piece
    t0 = $time;
    while (motion_irq !== 1'b1 && $time - t0 < 64'd40_000_000_000) @(posedge clk);
    c("interrupt pin after motion", motion_irq, 1);
    wait_pin(1, 8 * (PW + 8), "capture");
    status(v); c("capture with motion sticky", {v[4], v[1:0]}, 3'b1_10);
    wr(6'h10, 8'h10);
    c("interrupt cleared", motion_irq, 0);
    // quiet frames, then the image part goes off and the patrol continues
    t0 = $time;
    while (d.state === CAPT && $time - t0 < 64'd400_000_000_000) @(posedge clk);
    #3000 c("back to WATCH", d.state, WATCH);
    c("frames processed in the capture", n_sd - n0 >= QF - 1 && n_sd - n0 <= QF + 1, 1);
    t0 = $time;
    while (d.state !== SLEEP && $time - t0 < 64'd40_000_000_000) @(posedge clk);
    #3000 c("and to SLEEP", d.state, SLEEP);
    check_stats("after the capture");
    c("exactly one motion event", n_mh - mh0, 1);
    x_sum = 0; x_x = 0;                         // literal check of the camera path
    for (int y = 0; y < LINES; y++) for (int x = 0; x < NIBS; x++) begin
      v = {4'd0, scene[0], 3'(x + y + scene[3:1])};
      x_sum += v; x_x = {x_x[6:0], x_x[7]} ^ v;
    end
    c("measurements of the last camera frame", last, x_meas());
    // force_stream and force_sleep while the camera runs
    wr(6'h00, 8'h01 | 8'h08);
    poll_state(CAPT, 30, "force_stream");
    wait_pin(1, 8 * (PW + 40), "force_stream");
    n0 = n_sd;
    t0 = $time;
    while (n_sd < n0 + 2 && $time - t0 < 64'd40_000_000_000) @(posedge clk);
    c("frames flow with force_stream", n_sd >= n0 + 2, 1);
    traffic(4);
    wr(6'h00, 8'h01 | 8'h10);
    t0 = $time;
    while (d.state !== SLEEP && $time - t0 < 64'd40_000_000_000) @(posedge clk);
    #3000 c("force_sleep at the end of a frame", {d.state, u_isp.w == 0}, 3'b00_1);
    wait_clk(80);
    c("camera clock off", d.xclk, 0);
    n0 = u_mon.n_x; wait_clk(400); c("camera clock stays off", u_mon.n_x, n0);
    check_stats("after force_stream");
    // camera stops in the middle of a frame
    wr(6'h00, 8'h01 | 8'h08);
    wait_pin(1, 2000 + 8 * (PW + 40), "camera stop");
    t0 = $time;
    while (!(u_isp.act === 1'b1 && u_isp.cnt == TOTAL / 2) && $time - t0 < 64'd40_000_000_000) @(posedge clk);
    cam_run = 0;
    wr(6'h00, 8'h01 | 8'h10);
    wait_clk(4000);
    c("stopped camera: chip stays in the frame", d.state, CAPT);
    wr(6'h00, 8'h01 | 8'h90);
    wait_clk(200);
    c("escape", {d.state, d.otu_pwr, d.isp_pwr}, 0);
    cam_run = 1;
    wr(6'h18, 8'h00);
    wr(6'h10, 8'h30);
    host_sleep();
    cam_sel = 0;
  endtask

  task automatic t_wake_pin();
    logic [7:0] v;
    start("wake_irq pin with the chip configured over serial");
    sck_level(0);
    wr(6'h01, 8'h04); wr(6'h02, 8'h61);         // cam_xclk_en, wake_irq_en
    cam_sel = 1;
    wr(6'h00, 8'h01);
    wait_clk(200000 / (BIG ? 1 : 20));
    c("SLEEP until the pin rises", d.state, SLEEP);
    while (c_pclk) begin cam_sel = 0; #1000; end // the camera may have stopped with its clock high
    wait_clk(40);
    wake_ext = 1; wait_clk(60); wake_ext = 0;
    c("woken by the pin", d.state, WATCH);
    cam_sel = 1;
    poll_state(SLEEP, 200, "watch period over");
    c("no camera clock in SLEEP", d.xclk, 0);
    host_sleep();
    cam_sel = 0;
    wr(6'h02, 8'h01);
  endtask

  // Serial access in every state at every level, cfg_sck = clk_opp / 8
  task automatic t_serial();
    static logic [7:0] sys [4] = '{8'h10, 8'h01, 8'h09, 8'h00};
    logic [7:0] v;
    start("serial access in every state and level at cfg_sck = clk_opp / 8");
    for (int l = 0; l < 4; l++) begin
      for (int st = 0; st < 4; st++) begin
        sck_level(0);
        host_sleep();
        wr(6'h01, 8'(l));
        wait_level();
        wr(6'h00, sys[st]);
        wait_level();
        sck_level(l);
        rc("live status", 6'h10, {4'b1100, l[1:0], st[1:0]});
        c("SYS_CTRL applied", d.state, st);
        traffic(BIG ? 6 : 3);
      end
    end
    // automatic level of every state
    for (int st = 0; st < 4; st++) begin
      sck_level(0); host_sleep();
      wr(6'h01, 8'h04); wr(6'h00, sys[st]);
      wait_level();
      sck_level(st == 0 ? 0 : st == 1 ? 1 : 3);
      rc("live status, automatic", 6'h10, {4'b1100, st == 0 ? 2'd0 : st == 1 ? 2'd1 : 2'd3, st[1:0]});
      traffic(3);
    end
    sck_level(0); host_sleep();
  endtask

  // Level changes while the host talks, cfg_sck = 1/8 of the slowest level in use
  task automatic t_serial_change();
    int lo, n = 0;
    bit stop;
    start("serial access during level changes at 1/8 of the slowest level");
    for (lo = 0; lo < 3; lo++) begin
      wr(6'h01, 8'(lo)); wait_level();
      wr(6'h00, 8'h00);
      wait_level();
      sck_level(lo);
      stop = 0;
      fork
        begin                                   // host changes the level and goes on at once
          repeat (BIG ? 60 : 40) begin
            wr(6'h01, 8'($urandom_range(lo, 3)));
            traffic(1);
            rc("DVFS_CTRL", 1, mir[1]);
          end
          stop = 1;
        end
        while (!stop) begin                     // energy drops and returns (limit OPP1)
          wait_clk($urandom_range(50, 4000));
          #($urandom_range(20_000));
          if (lo < 2) begin cap = ~cap; n++; end
          t_sup = $urandom_range(50, BIG ? 20000 : 1000);
        end
      join
      cap = 1;
      wait_level();
      sck_level(0); host_sleep();
    end
    t_sup = BIG ? 9000 : 500;
  endtask

  // Random host, video, wake-up, energy, camera, reset pin
  task automatic t_random(input int n);
    static int A [12] = '{'h0E, 'h0F, 'h06, 'h07, 'h08, 'h09, 'h0A, 'h0B, 'h0C, 'h0D, 'h01, 'h18};
    bit stop = 0;
    logic [7:0] v;
    int a;
    start("random host, camera, video, supply and reset");
    sck_level(0);
    fork
      begin
        for (int k = 0; k < n; k++) begin
          case ($urandom_range(11))
            0, 1, 2: begin a = A[$urandom_range(11)]; wr(a, $urandom); end
            3, 4:    begin a = $urandom_range(15); rc("random read", a, mir[a]); end
            5:       wr(6'h00, {$urandom_range(5) == 0, 2'b00, $urandom_range(3) == 0, 1'($urandom),
                                1'($urandom), 1'b0, mir[0][0]});
            6:       begin status(v); c("supply bits read", v[7:6] === 2'bxx, 0); end
            7:       wr(6'h10, $urandom);
            8: begin                            // another mode, only in SLEEP
              wr(6'h00, mir[0] | 8'h10);
              for (int q = 0; q < 6; q++) begin status(v); if (v[1:0] == 0) break; end
              if (v[1:0] != 0) wr(6'h00, mir[0] | 8'h90);
              status(v);
              c("SLEEP before a new mode", v[1:0], 0);
              wr(6'h02, {1'($urandom), 1'b1, 1'($urandom), 5'd1});
              a = $urandom_range(3) != 0;
              wr(6'h00, 8'h10 | a);
              cam_sel = a;
              wr(6'h00, {4'b0000, 1'($urandom), 1'($urandom), 1'b0, a[0]});
            end
            9:       check_ro();
            10:      wait_clk($urandom_range(5000));
            11: if ($urandom_range(5) == 0) begin
              #($urandom_range(20_000));
              rst_n = 0; #($urandom_range(500, 4 * T));
              if ($time - (clk ? u_mon.t_pos : u_mon.t_neg) > H - 1500) #3000;
              rst_n = 1;
              mirror_reset();
              cam_sel = 0;
              wait_clk(12);
              rc("after a chip reset", 6'h1F, 8'hA1);
            end
          endcase
        end
        stop = 1;
      end
      while (!stop) begin                       // pins; video of the host has no fixed relation here
        wait_clk($urandom_range(1, 300));
        case ($urandom_range(5))
          0: v_vsync = ~v_vsync;
          1: begin v_href = $urandom; v_pix = $urandom; end
          2: if ($urandom_range(3) == 0) wake_ext = ~wake_ext;
          3: if ($urandom_range(10) == 0) cap = $urandom_range(3) != 0;
          4: if ($urandom_range(10) == 0) scene = $urandom;
          5: if ($urandom_range(10) == 0) t_sup = $urandom_range(50, 20000);
        endcase
      end
    join
    cap = 1; wake_ext = 0; v_vsync = 0; v_href = 0; t_sup = BIG ? 9000 : 500;
    wr(6'h00, mir[0] | 8'h90);
    host_sleep();
    cam_sel = 0;
  endtask
  task automatic check_ro();                    // statistics cannot change while the image part is off
    if (d.state === SLEEP && !d.isp_pwr && mir[0][4]) check_stats("random");
  endtask

  task automatic run(input int nrand);
    t_sup = BIG ? 9000 : 500;
    t_startup();
    t_direct();
    t_escape();
    t_camera(-1, 0);
    if (BIG) t_camera(3, 1); else begin t_camera(1, 0); t_camera(0, 0); end
    sck_level(0);
    t_direct();                                 // back to direct video after the camera
    sck_level(0);
    t_wake_pin();
    t_serial();
    t_serial_change();
    t_random(nrand);
    t_startup_again();
    foreach (n_state[k]) begin
      checks++;
      if (n_state[k] < 1000) fail(nm($sformatf("test reached state %0d too rarely", k)));
    end
    done = 1; clk_run = 0;
    $display("INFO  t=%0t %s: done", $time, NAME);
  endtask
  // reset pin in the middle of a running session
  task automatic t_startup_again();
    start("reset pin during a session");
    wr(6'h01, 8'h03); wait_level(); wr(6'h00, 8'h00); wait_level();
    v_start(); v_data(TOTAL / 2);
    rst_n = 0;
    #1 c("everything off at once", {d.state, d.vid, d.isp_pwr, d.isp_iso, d.sys_active, sio_oe}, 8'b0000_0_1_0_0);
    #(2 * T) rst_n = 1;
    mirror_reset();
    wait_clk(12);
    sck_level(0);
    rc("CHIP_ID after the reset", 6'h1F, 8'hA1);
    for (int a = 0; a < 16; a++) rc("reset values", a, mir[a]);
    for (int a = 17; a < 24; a++) rc("statistics cleared by the reset pin", a, 0);
    rc("status after the reset", 6'h10, 8'hC0);
    t_direct();
  endtask
endmodule
