// Part A: the complete PMU alone, driven through its ports only.

`timescale 1ps/1ps

// Camera pixel clock made from cam_xclk with a delay, for the shared wake_irq pin.
module cam_pclk_model (
  input  logic xclk,
  input  int   div,                             // 1 = xclk itself, 4 = xclk / 4
  input  bit   fall,                            // 1 = counts falling edges of xclk
  input  int   dly_ps,
  output logic pclk
);
  int   n = 0;
  logic p4 = 1'b0;
  initial pclk = 1'b0;
  always @(posedge xclk) if (!fall) begin n++; if (n % 2 == 0) p4 = ~p4; end
  always @(negedge xclk) if (fall)  begin n++; if (n % 2 == 0) p4 = ~p4; end
  wire src = (div == 1) ? (fall ? ~xclk : xclk) : p4;
  always @(src) pclk <= #(dly_ps) src;
endmodule

module env_a import tb_pkg::*; #(
  parameter int WSW = 20, VSW = 8, QF = 16, PW = 15,
  parameter bit DEF = 0,                        // 1 = pmu without parameter overrides
  parameter string NAME = "A"
) ();
  logic clk = 1'b0, rst_n = 1'b1;
  bit   clk_run = 0, en = 0, sup_chk = 1, done = 0;
  cfg_t cfg, cfg_d = CFG_RST;
  logic soft, soft_d = 0, fs, fs_d = 0, mh_d = 0, sd_d = 0, mh, sd;
  logic cap = 1, vdd_raw = 1, wirq_ext = 0;
  bit   vdd_man = 0;                            // 1 = vdd_ready from vdd_raw
  bit   cam_on = 0, cam_fall = 0, stuck = 0;
  int   cam_div = 4, cam_dly = 20_000, t_sup = 300;
  logic vdd_sup, cam_pclk;
  int   supply;
  out_t d, m;
  string tn = "";

  wire vdd  = vdd_man ? vdd_raw : vdd_sup;
  wire wirq = wirq_ext | (cam_on & cam_pclk);

  initial begin #(H); forever begin #(H) if (clk_run) clk = ~clk; end end

`define PMU_PORTS \
    .clk(clk), .rst_n(rst_n), .cfg_ov_mode(cfg.ov_mode), .cfg_force_sleep(cfg.force_sleep), \
    .cfg_force_stream(cfg.force_stream), .cfg_auto_wake_en(cfg.auto_wake_en), \
    .cfg_wake_irq_en(cfg.wake_irq_en), .cfg_dvfs_auto_en(cfg.dvfs_auto_en), \
    .cfg_watch_period_cfg(cfg.period), .cfg_force_opp_sel(cfg.opp_sel), \
    .cfg_cam_xclk_en(cfg.xclk_en), .cfg_cam_xclk_sel(cfg.xclk_sel), .soft_rst_pulse(soft), \
    .frame_start(fs), .motion_hit(mh), .stats_done(sd), \
    .vdd_ready(vdd), .cap_energy_ok(cap), .wake_irq(wirq), \
    .cur_state(d.state), .cur_vid(d.vid), .vdd_ready_sync(d.vdd_s), .cap_ok_sync(d.cap_s), \
    .clk_opp(d.clk_opp), .rst_sync_n(d.rst_sync_n), .clk_otu(d.clk_otu), .clk_isp(d.clk_isp), \
    .cam_xclk(d.xclk), .otu_pwr_en(d.otu_pwr), .otu_rst_n(d.otu_rst), .otu_iso_en(d.otu_iso), \
    .isp_pwr_en(d.isp_pwr), .isp_rst_n(d.isp_rst), .isp_iso_en(d.isp_iso), .sys_active(d.sys_active)

  if (DEF) begin : g
    pmu u_dut (`PMU_PORTS);
  end else begin : g
    pmu #(.WATCH_SCALE_W(WSW), .VDD_SETTLE_W(VSW), .QUIET_FRAMES(QF), .PWR_WAIT(PW)) u_dut (`PMU_PORTS);
  end

  // settings and events come from flops as in the chip, without any delay after the clock edge
  always @(posedge d.clk_opp or negedge d.rst_sync_n)
    if (!d.rst_sync_n) begin cfg <= CFG_RST; soft <= 0; fs <= 0; end
    else               begin cfg <= cfg_d; soft <= soft_d; fs <= fs_d; end
  dom_flop u_mh (.clk(d.clk_otu), .rst_n(d.otu_rst), .pwr(d.otu_pwr), .iso(d.otu_iso), .d(mh_d), .q(mh));
  dom_flop u_sd (.clk(d.clk_isp), .rst_n(d.isp_rst), .pwr(d.isp_pwr), .iso(d.isp_iso), .d(sd_d), .q(sd));

  supply_model u_sup (.vid(d.vid), .t_ns(t_sup), .stuck(stuck), .ready(vdd_sup), .level(supply));
  cam_pclk_model u_cam (.xclk(d.xclk), .div(cam_div), .fall(cam_fall), .dly_ps(cam_dly), .pclk(cam_pclk));

  pmu_ref #(WSW, VSW, QF, PW) u_ref (.clk(clk), .rst_n(rst_n), .cfg(cfg), .soft(soft), .fs(fs),
    .mh(mh), .sd(sd), .vdd(vdd), .cap(cap), .wirq(wirq), .o(m));
  pmu_cmp #(NAME) u_cmp (.en(en), .clk(clk), .rst_n(rst_n), .d(d), .m(m));
  pmu_mon #(PW, NAME) u_mon (.en(en), .clk(clk), .rst_n(rst_n), .xclk_sel(cfg.xclk_sel), .xclk_en(cfg.xclk_en),
    .d(d), .supply_chk(sup_chk && !vdd_man), .supply(supply));

  // events must never carry X into the always-on part
  always @(mh or sd) begin
    #2 if (en && $isunknown({mh, sd})) fail({NAME, " X from a switched part"}, {mh, sd});
  end

  int cy_otu = 0, cy_isp = 0;
  always @(posedge d.clk_otu) cy_otu++;
  always @(posedge d.clk_isp) cy_isp++;
  int n_state [4] = '{default: 0}, n_arc [4][4] = '{default: 0};
  logic [1:0] sq = 0;
  localparam bit [0:3][0:3] LEGAL = {4'b1111, 4'b1110, 4'b1110, 4'b1001};  // [from][to]
  always @(posedge d.clk_opp) if (en) begin
    n_state[d.state]++;
    n_arc[sq][d.state]++;
    sq = d.state;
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
  // n clk_opp edges; back 3 ns after the last one
  task automatic tick(input int n = 1);
    repeat (n) @(posedge d.clk_opp);
    #3000;
  endtask
  task automatic pulse(input bit f = 0, input bit mo = 0, input bit st = 0, input bit so = 0);
    fs_d = f; mh_d = mo; sd_d = st; soft_d = so;
    tick();
    fs_d = 0; mh_d = 0; sd_d = 0; soft_d = 0;
  endtask
  task automatic wait_state(input logic [1:0] s, input int max, input string name);
    int n = 0;
    while (d.state !== s && n < max) begin tick(); n++; end
    c({name, ": state"}, d.state, s);
  endtask
  task automatic wait_off();
    int n = 0;
    while ({d.state, d.otu_pwr, d.isp_pwr} !== 4'b0 && n < 200) begin tick(); n++; end
    c("SLEEP and both domains off", {d.state, d.otu_pwr, d.isp_pwr}, 4'b0);
  endtask
  task automatic to_sleep();                    // the escape of pmu_fsm section 6.3
    cfg_d.force_sleep = 1;
    pulse(.so(1));
    tick(2);
    wait_off();
    tick(8);
  endtask
  // time for any power and speed change
  task automatic settle();
    tick(PW + 8);
    #(2 * t_sup * 1000);
    tick(2 * (1 << VSW) + 20);
  endtask
  task automatic set_level(input int l);        // -1 = automatic
    cfg_d.dvfs_auto_en = (l < 0);
    cfg_d.opp_sel      = (l < 0) ? 2'd0 : l[1:0];
  endtask
  task automatic go(input logic [1:0] s);       // from SLEEP
    cfg_d.ov_mode = s != VIDEO;
    cfg_d.force_stream = s == CAPT;
    cfg_d.auto_wake_en = 0;
    cfg_d.wake_irq_en = 0;
    cfg_d.force_sleep = (s == SLEEP);
    if (s != SLEEP) wait_state(s, 200, "start");
  endtask
  task automatic pin_reset(input int hold_ps);  // no clock edge needed
    rst_n = 0;
    #1;
    c("reset at once: state, vid, vdd, cap, rst_sync", {d.state, d.vid, d.vdd_s, d.cap_s, d.rst_sync_n}, 0);
    c("reset at once: domains off", {d.otu_pwr, d.otu_rst, d.otu_iso, d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active},
      7'b001_001_0);
    c("reset at once: cam_xclk", d.xclk, 0);
    cfg_d = CFG_RST;
    fs_d = 0; mh_d = 0; sd_d = 0; soft_d = 0;
    #(hold_ps);
    // not within 1.5 ns of a clk edge, so the expected edge numbers are clear
    if ($time - (clk ? u_mon.t_pos : u_mon.t_neg) > H - 1500) #3000;
    rst_n = 1;
  endtask
  // Literal start sequence after rst_n = 1 (given between two clk edges)
  task automatic check_release();
    int n = 0;
    logic r1, r2;
    @(posedge clk) #1000 r1 = d.rst_sync_n;
    @(posedge clk) #1000 r2 = d.rst_sync_n;
    c("rst_sync_n rises at the second clk edge", {r1, r2}, 2'b01);
    do begin
      @(posedge clk) #1000 n++;
    end while (d.clk_opp !== 1'b1 && n < 20);
    c("first clk_opp edge = 8th clk edge after the release", n, 8);
    #2000;
  endtask

  // Edges of all clocks in 96 clk periods
  task automatic freq(input int opp, input int otu, input int isp, input int x, input string name);
    int o0, u0, i0, x0;
    @(negedge clk);
    o0 = u_mon.n_opp; u0 = cy_otu; i0 = cy_isp; x0 = u_mon.n_x;
    repeat (96) @(negedge clk);
    c({name, ": clk_opp edges in 96 clk"}, u_mon.n_opp - o0, opp);
    c({name, ": clk_otu edges in 96 clk"}, cy_otu - u0, otu);
    c({name, ": clk_isp edges in 96 clk"}, cy_isp - i0, isp);
    c({name, ": cam_xclk periods in 96 clk"}, u_mon.n_x - x0, x);
    tick();
  endtask

  // ---------------------------------------------------------------- power-up of the chip
  task automatic t_power_up();
    start("power-up of the chip");
    #1000 rst_n = 0;                            // clk has not started yet, clock-gate latches open
    #1000;
    en = 1;
    c("reset values without a clock", d, 18'b00_00_0_0_0_0000_001_001_0);
    #(4 * T);
    clk_run = 1;
    repeat (20) @(posedge clk);
    #5000;
    c("no clock runs during reset", u_mon.n_opp + cy_otu + cy_isp + u_mon.n_x, 0);
    rst_n = 1;
    check_release();
    tick(60);
    c("stays in SLEEP after reset (force_sleep = 1)", {d.state, d.vid, d.otu_pwr, d.isp_pwr}, 0);
    freq(12, 0, 0, 0, "after reset");
  endtask

  // ---------------------------------------------------------------- pmu.md section 4
  task automatic t_table();
    int lvl, f;
    start("steady-state table, 4 states, automatic and 4 fixed levels");
    for (int st = 0; st < 4; st++)
      for (int l = -1; l < 4; l++)
        for (int x = 0; x < 3; x++) begin
          to_sleep();
          set_level(l);
          cfg_d.xclk_en = x != 0; cfg_d.xclk_sel = x == 2;
          tick(2);
          go(st[1:0]);
          settle();
          lvl = (l >= 0) ? l : (st == 0) ? 0 : (st == 1) ? 1 : 3;
          f = (lvl == 0) ? 12 : (lvl == 1) ? 24 : (lvl == 2) ? 48 : 96;
          c("cur_state", d.state, st);
          c("cur_vid", d.vid, lvl);
          case (st)
            0: c("SLEEP pins", {d.otu_pwr, d.otu_rst, d.otu_iso, d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active}, 7'b001_001_0);
            1: c("WATCH pins", {d.otu_pwr, d.otu_rst, d.otu_iso, d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active}, 7'b110_001_0);
            2: c("CAPT pins",  {d.otu_pwr, d.otu_rst, d.otu_iso, d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active}, 7'b110_110_1);
            3: c("VIDEO pins", {d.otu_pwr, d.otu_rst, d.otu_iso, d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active}, 7'b001_110_1);
          endcase
          freq(f, (st == 1 || st == 2) ? f : 0, (st >= 2) ? f : 0,
               (st == 1 || st == 2) ? (x == 0 ? 0 : x == 1 ? 12 : 48) : 0, "table");
        end
    cfg_d.xclk_en = 0;
  endtask

  // ---------------------------------------------------------------- order at the pins
  localparam string UP = "PKRKi", DN = "IKrKp";
  task automatic arc(input logic [1:0] a, input logic [1:0] b, input string eo, input string ei);
    to_sleep();
    go(a);
    settle();
    u_mon.u_otu.rec = ""; u_mon.u_isp.rec = "";
    if (b == SLEEP) cfg_d.force_sleep = 1;
    else if (a == SLEEP) go(b);
    else if (b == CAPT) begin
      if ($urandom_range(1)) cfg_d.force_stream = 1; else pulse(.mo(1));
    end else if (b == WATCH) begin              // quiet frames
      cfg_d.force_stream = 0;
      repeat (QF) begin pulse(.f(1)); tick(3); pulse(.st(1)); tick(3); end
    end
    wait_state(b, 100, "arc");
    settle();
    checks += 2;
    if (u_mon.u_otu.rec != eo) fail(nm($sformatf("%b->%b OTU order '%s' expected '%s'", a, b, u_mon.u_otu.rec, eo)));
    if (u_mon.u_isp.rec != ei) fail(nm($sformatf("%b->%b ISP order '%s' expected '%s'", a, b, u_mon.u_isp.rec, ei)));
  endtask
  task automatic t_order();
    start("order of power, clock, reset, isolation for every state change");
    for (int l = -1; l < 4; l++) begin
      to_sleep();
      set_level(l);
      settle();
      arc(SLEEP, WATCH, UP, "");
      arc(SLEEP, CAPT,  UP, UP);
      arc(SLEEP, VIDEO, "", UP);
      arc(WATCH, CAPT,  "", UP);
      arc(CAPT,  WATCH, "", DN);
      arc(CAPT,  SLEEP, DN, DN);
      arc(WATCH, SLEEP, DN, "");
      arc(VIDEO, SLEEP, "", DN);
    end
    // soft reset: reset and isolation, no power or clock change
    go(CAPT); settle();
    u_mon.u_otu.rec = ""; u_mon.u_isp.rec = "";
    pulse(.so(1));
    tick(1); c("soft reset, edge 1", {d.otu_pwr, d.otu_rst, d.otu_iso, d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active}, 7'b101_101_0);
    tick(1); c("soft reset, edge 2", {d.otu_pwr, d.otu_rst, d.otu_iso, d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active}, 7'b111_111_0);
    tick(1); c("soft reset, edge 3", {d.otu_pwr, d.otu_rst, d.otu_iso, d.isp_pwr, d.isp_rst, d.isp_iso, d.sys_active}, 7'b110_110_1);
    checks += 2;
    if (u_mon.u_otu.rec != "IrKRKi") fail(nm({"soft reset OTU order ", u_mon.u_otu.rec}));
    if (u_mon.u_isp.rec != "IrKRKi") fail(nm({"soft reset ISP order ", u_mon.u_isp.rec}));
    to_sleep();
    set_level(-1);
  endtask

  // ---------------------------------------------------------------- speed and voltage
  // clk_opp edges until the interval is shorter than 8 clk; -1 = not within max
  task automatic edges_to_fast(input int max, output int n);
    n = 0;
    forever begin
      @(posedge d.clk_opp); #1;
      n++;
      if (u_mon.gap < 8) return;
      if (n >= max) begin n = -1; return; end
    end
  endtask
  task automatic t_speed();
    int n;
    start("speed and voltage order");
    set_level(-1);
    settle();
    vdd_man = 1; vdd_raw = 1;
    // vdd_ready always 1: minimum wait of 2^VDD_SETTLE_W clk_opp clocks after the request
    go(VIDEO);
    while (d.vid !== 2'd3) tick();
    edges_to_fast(4 * (1 << VSW) + 20, n);
    c("clk_opp edges from vid = 3 to the first fast one", n, (1 << VSW) + 1);
    // ready drops at a level already reached: speed stays
    settle();
    vdd_raw = 0; tick(100);
    freq(96, 0, 96, 0, "vdd_ready low at a reached level");
    c("vid keeps", d.vid, 3);
    vdd_raw = 1;
    // supply never ready
    to_sleep();
    vdd_raw = 0; tick(4);
    go(VIDEO);
    settle(); tick(200);
    c("no vdd_ready: vid requested, image part ready", {d.vid, d.sys_active, d.vdd_s}, 4'b11_1_0);
    freq(12, 0, 12, 0, "no vdd_ready: stays at 3 MHz");
    // it arrives: two synchronizer flops and the decision
    vdd_raw = 1;
    edges_to_fast(20, n);
    c("clk_opp edges from vdd_ready to the first fast one", n, 4);
    // a short ready pulse during the minimum wait is not enough
    to_sleep();
    vdd_raw = 0; go(VIDEO);
    while (d.vid !== 2'd3) tick();
    vdd_raw = 1; tick(1); vdd_raw = 0;
    tick(3 * (1 << VSW) + 50);
    freq(12, 0, 12, 0, "early vdd_ready pulse");
    vdd_raw = 1;
    settle();
    freq(96, 0, 96, 0, "vdd_ready late");
    vdd_man = 0;
    // stored energy too low
    for (int k = 0; k < 12; k++) begin
      settle();
      tick(k);
      #($urandom_range(30_000)) cap = 0;
      tick(5);
      freq(24, 0, 24, 0, "cap_energy_ok low: OPP1 five edges later");
      c("cap low: vid", {d.vid, d.cap_s}, 3'b01_0);
      cap = 1;
      settle();
      freq(96, 0, 96, 0, "cap_energy_ok back");
    end
    cap = 0;
    for (int l = 0; l < 4; l++) begin
      set_level(l); settle();
      freq(l == 0 ? 12 : 24, 0, l == 0 ? 12 : 24, 0, "fixed level with cap low");
      c("fixed level with cap low: vid", d.vid, l == 0 ? 0 : 1);
    end
    cap = 1;
    // every change of a fixed level, slow and fast supply
    for (int a = 0; a < 4; a++)
      for (int b = 0; b < 4; b++) begin
        t_sup = $urandom_range(1) ? 100 : 6000;
        set_level(a); settle();
        set_level(b); settle();
        freq(b == 0 ? 12 : b == 1 ? 24 : b == 2 ? 48 : 96, 0, b == 0 ? 12 : b == 1 ? 24 : b == 2 ? 48 : 96, 0, "level change");
        c("level change: vid", d.vid, b);
      end
    // level changed again before the voltage arrives
    t_sup = 4000;
    repeat (60) begin set_level($urandom_range(3)); tick($urandom_range(1, 3 * (1 << VSW))); end
    t_sup = 300;
    set_level(-1);
    to_sleep();
  endtask

  // ---------------------------------------------------------------- reset pin at any time
  task automatic t_reset();
    start("reset pin at every clk of a power-up, a speed change and a power-down");
    for (int k = 0; k < (PW + 2 * (1 << VSW) + 12) * 8; k += (PW > 5) ? $urandom_range(1, 9) : 1) begin
      cfg_d.xclk_en = 1; cfg_d.xclk_sel = k[0];
      tick(2);
      go(CAPT);
      repeat (k) @(posedge clk);
      #($urandom_range(500, T - 500));          // both phases of clk
      pin_reset($urandom_range(1) ? $urandom_range(100, 5000) : $urandom_range(5000, 5 * T));
      check_release();
    end
    for (int k = 0; k < 60; k++) begin          // power-down
      set_level($urandom_range(3)); tick(3);
      go(CAPT); settle();
      cfg_d.force_sleep = 1;
      repeat (k) @(posedge clk);
      #($urandom_range(500, T - 500));
      pin_reset($urandom_range(100, 3 * T));
      check_release();
    end
    c("still works", d.state, 0);
    go(VIDEO); settle();
    freq(96, 0, 96, 0, "after many resets");
    to_sleep();
  endtask

  // ---------------------------------------------------------------- frames, force_sleep, soft reset
  task automatic t_sleep();
    int n;
    start("sys_active, force_sleep, frames, soft reset, escape");
    set_level(-1);
    for (int r = 0; r < 2; r++) begin           // direct video, then camera
      // sys_active PWR_WAIT + 3 clocks after the state change
      go(r ? CAPT : VIDEO);
      n = 0;
      while (d.sys_active !== 1'b1 && n < 60) begin tick(); n++; end
      c("clk_opp clocks from the state change to sys_active", n, PW + 3);
      settle();
      // force_sleep inside a frame waits for stats_done
      pulse(.f(1)); tick(3);
      cfg_d.force_sleep = 1;
      tick(100);
      c("frame in progress: state and domain stay", {d.state, d.sys_active, d.isp_pwr}, r ? 4'b10_11 : 4'b11_11);
      pulse(.st(1));
      tick(1); c("busy clears", d.state, r ? CAPT : VIDEO);
      tick(1); c("SLEEP one clock after the frame is done", d.state, SLEEP);
      c("sys_active still on", d.sys_active, 1);
      tick(1); c("sys_active falls first", {d.sys_active, d.isp_iso, d.isp_pwr}, 3'b011);
      tick(3); c("off 4 clocks after SLEEP", {d.isp_pwr, d.otu_pwr}, 0);
      wait_off(); tick(20);
      c("force_sleep keeps SLEEP", d.state, SLEEP);
      // frame_start together with force_sleep
      go(r ? CAPT : VIDEO); settle();
      cfg_d.force_sleep = 1; pulse(.f(1));
      tick(30);
      c("frame_start with force_sleep: the frame is finished first", d.state, r ? CAPT : VIDEO);
      // the video stops: escape
      tick(200);
      c("stopped video: no SLEEP", d.state, r ? CAPT : VIDEO);
      pulse(.so(1)); tick(2);
      c("escape with soft reset", d.state, SLEEP);
      wait_off(); tick(4);
      // soft reset alone: state stays, image part restarts
      go(r ? CAPT : VIDEO); settle();
      n = 0;
      pulse(.so(1));
      repeat (8) begin tick(); if (d.sys_active === 1'b0) n++; end
      c("sys_active low for 2 clocks after a soft reset", n, 2);
      c("soft reset keeps the state", d.state, r ? CAPT : VIDEO);
      to_sleep();
    end
    // soft reset and force_sleep at every clock of a power-up; missing on -> off again
    for (int k = 0; k < PW + 8; k++) begin
      go(k[0] ? CAPT : VIDEO); tick(k);
      pulse(.so(1)); settle();
      c("soft reset during power-up: image part comes up", d.sys_active, 1);
      to_sleep();
      go(k[0] ? CAPT : VIDEO); tick(k);
      cfg_d.force_sleep = 1; tick(3);
      wait_off();
    end
    // start again while the domains switch off: SLEEP lasts until both are off
    for (int st = 1; st < 4; st++)
      for (int k = 1; k <= 7; k++) begin
        go(st[1:0]); settle();
        cfg_d.force_sleep = 1; tick(2);
        n = 0;
        while (d.state === SLEEP && n < 50) begin
          n++;
          if (n >= k) cfg_d.force_sleep = 0;
          tick();
        end
        c("clocks in SLEEP when started again early", n, k < 4 ? 5 : k + 1);  // setting flop at edge k, state one later
        to_sleep();
      end
    // WATCH leaves at once, also inside a frame
    go(WATCH); settle();
    pulse(.f(1)); cfg_d.force_sleep = 1; tick(2);
    c("force_sleep in WATCH acts at once", d.state, SLEEP);
    wait_off();
  endtask

  // ---------------------------------------------------------------- patrol, motion
  task automatic frame(input bit motion = 0, input int len = 10);
    pulse(.f(1)); tick(len);
    if (motion) begin pulse(.mo(1)); tick(2); end
    pulse(.st(1)); tick(2);
  endtask
  // measured on the pin cur_state in clk_opp edges
  task automatic sleep_len(output int n);
    n = 0;
    while (d.state === SLEEP && n < 100000) begin tick(); n++; end
  endtask
  task automatic t_patrol();
    int n, e;
    start("patrol with timer and wake_irq, motion, quiet frames");
    set_level(-1);
    for (int p = 0; p < 32; p += (p < 3) ? 1 : 7) begin
      to_sleep();
      go(WATCH);
      cfg_d.auto_wake_en = 1; cfg_d.period = p[4:0];
      settle();
      repeat (3) begin
        frame(); c("watch frame 1", d.state, WATCH);
        frame(); c("watch frame 2", d.state, WATCH);
        pulse(.f(1)); tick(1);
        c("third frame_start ends the watch period", d.state, SLEEP);
        sleep_len(n);
        e = (p + 1) << WSW;
        c("length of the sleep in clk_opp clocks", n, e < 5 ? 5 : e);
        c("back in WATCH", d.state, WATCH);
        tick(PW + 6);
      end
    end
    // wake_irq
    to_sleep();
    go(WATCH); cfg_d.wake_irq_en = 1; settle();
    repeat (6) begin
      repeat (2) frame();
      pulse(.f(1)); tick(1);
      c("SLEEP", d.state, SLEEP);
      tick(1); wirq_ext = 1; tick(1); wirq_ext = 0;      // too early: domains not off yet
      tick(100);
      c("edge before all_off is lost, no timer", d.state, SLEEP);
      wirq_ext = 1; tick(2);
      c("not yet", d.state, SLEEP);
      tick(1);
      c("wake three clocks after the pin", d.state, WATCH);
      settle(); wirq_ext = 0;
    end
    repeat (2) frame(); pulse(.f(1)); tick(1);
    wirq_ext = 1; tick(60);
    c("edge just after SLEEP lost; high level does not wake", d.state, SLEEP);
    wirq_ext = 0; tick(4);
    cfg_d.force_sleep = 1; tick(2);
    wirq_ext = 1; tick(20); wirq_ext = 0;
    c("force_sleep blocks wake_irq", d.state, SLEEP);
    cfg_d.force_sleep = 0; tick(20);
    c("the blocked edge is not remembered", d.state, SLEEP);
    // motion to capture, quiet frames back to WATCH and SLEEP
    to_sleep();
    go(WATCH); cfg_d.auto_wake_en = 1; cfg_d.period = 1; settle();
    frame();
    pulse(.f(1)); tick(5); pulse(.mo(1));
    tick(1); c("motion_hit starts the capture", d.state, CAPT);
    n = 0; while (!d.sys_active && n < 60) begin tick(); n++; end
    c("image part ready PWR_WAIT + 3 clocks later", n, PW + 3);
    settle();
    c("capture at 24 MHz", {d.vid, d.isp_iso}, 3'b110);
    for (int k = 0; k < QF - 1; k++) frame();
    c("one quiet frame missing", d.state, CAPT);
    frame(1);                                   // motion restarts the count
    for (int k = 0; k < QF - 1; k++) frame();
    c("count restarted by motion", d.state, CAPT);
    pulse(.f(1)); tick(20);
    c("last quiet frame still in progress", d.state, CAPT);
    pulse(.st(1)); tick(2);
    c("WATCH after the last quiet frame", d.state, WATCH);
    settle();
    c("image part off, camera part on", {d.otu_pwr, d.otu_iso, d.isp_pwr, d.isp_iso, d.vid}, 6'b10_01_01);
    repeat (2) frame();
    c("watch period restarts", d.state, WATCH);
    pulse(.f(1)); tick(1);
    c("and ends in SLEEP", d.state, SLEEP);
    // motion together with the third frame_start wins
    to_sleep(); go(WATCH); cfg_d.auto_wake_en = 1; settle();
    repeat (2) frame();
    fs_d = 1; mh_d = 1; tick(); fs_d = 0; mh_d = 0; tick(1);
    c("motion_hit wins over the end of the watch period", d.state, CAPT);
    to_sleep();
  endtask

  // ---------------------------------------------------------------- camera clock on the wake_irq pin
  // Returns 1 if the chip left SLEEP although nobody asked for a wake-up.
  task automatic false_wake(input int l, input bit sel, input int div, input bit fall, input int dly_ns,
                            input int tries, output bit bad);
    cam_on = 0;
    to_sleep();
    set_level(l);
    cam_div = div; cam_fall = fall; cam_dly = dly_ns * 1000 + 331;
    cfg_d.xclk_en = 1; cfg_d.xclk_sel = sel;
    settle();
    bad = 0;
    go(WATCH); cfg_d.wake_irq_en = 1; cam_on = 1;
    tick(PW + 6);
    for (int k = 0; k < tries && !bad; k++) begin
      if (k == 0) settle(); else tick(PW + 6 + $urandom_range(20));
      repeat (3) begin pulse(.f(1)); tick($urandom_range(3, 5)); end
      wait_state(SLEEP, 5, "patrol");
      #(cam_dly);
      tick(10);
      bad = d.state !== SLEEP;
      if (!bad) begin
        // wake it with a real edge if the camera left the pin low, else by the setting
        cfg_d.wake_irq_en = 0; tick(8); cfg_d.wake_irq_en = 1;
        c("WATCH again", d.state, WATCH);
      end
    end
    cam_on = 0; cfg_d.wake_irq_en = 0; cfg_d.xclk_en = 0;
  endtask
  localparam int DLY [12] = '{2, 20, 40, 60, 80, 120, 160, 200, 260, 320, 480, 640};
  task automatic t_camera();
    bit bad;
    int first;
    string line;
    start("camera pixel clock on the shared wake_irq pin");
    $display("NOTE  %s: smallest camera clock delay in ns (of 2..640) that gave a false wake, '-' = none", NAME);
    $display("NOTE  %s: camera clock              auto   OPP0   OPP1   OPP2   OPP3", NAME);
    for (int sel = 0; sel < 2; sel++)
      for (int k = 0; k < 4; k++) begin         // xclk/4 or xclk, from rising or falling edges
        line = $sformatf("%2s MHz, pclk = xclk%s %s", sel ? "12" : "3", k[1] ? "  " : "/4", k[0] ? "falling" : "rising ");
        for (int l = -1; l < 4; l++) begin
          first = -1;
          for (int i = 0; i < 12 && first < 0; i++) begin
            false_wake(l, sel, k[1] ? 1 : 4, k[0], DLY[i], 40, bad);
            if (bad) first = DLY[i];
            // The automatic level is the case the specs rely on (pmu_clk_gen 5.4 and 6).
            if (l < 0 && DLY[i] <= 120) c("no false wake with automatic speed and up to 120 ns", bad, 0);
          end
          line = {line, first < 0 ? "      -" : $sformatf("%7d", first)};
        end
        $display("NOTE  %s: %s", NAME, line);
      end
    to_sleep();
    cfg_d.xclk_sel = 0;
    set_level(-1);
  endtask

  // ---------------------------------------------------------------- random traffic
  task automatic t_random(input int n, input bit wild);
    int  since_x = 0, gap_f = 5, len = 0, x0 = 0;
    bit  in_f = 0;
    start(wild ? "random traffic, events at any time" : "random traffic, frames of a video source");
    vdd_man = 0;
    for (int k = 0; k < n; k++) begin
      fs_d = 0; mh_d = 0; sd_d = 0; soft_d = 0;
      if (wild) begin
        fs_d = $urandom_range(7) == 0; mh_d = $urandom_range(40) == 0; sd_d = $urandom_range(7) == 0;
      end else begin
        if (len > 0) begin
          len--;
          if (len == 0) begin
            if (in_f) begin sd_d = 1; in_f = 0; len = $urandom_range(2, 20); end
            else begin fs_d = 1; in_f = 1; len = $urandom_range(3, PW > 5 ? 200 : 40); end
          end else if (in_f && $urandom_range(300) == 0) mh_d = 1;
        end else len = 5;
      end
      if ($urandom_range(wild ? 150 : 600) == 0) soft_d = 1;
      if ($urandom_range(60) == 0) case ($urandom_range(9))
        0: cfg_d.force_sleep  = $urandom_range(2) == 0;
        1: cfg_d.force_stream = $urandom_range(3) == 0;
        2: cfg_d.auto_wake_en = $urandom;
        3: cfg_d.wake_irq_en  = $urandom;
        4: cfg_d.dvfs_auto_en = $urandom;
        5: cfg_d.opp_sel      = $urandom;
        6: cfg_d.period       = ($urandom_range(3) == 0) ? $urandom : $urandom_range(3);
        7: cfg_d.xclk_en      = $urandom;
        8: cfg_d.ov_mode      = $urandom_range(3) != 0;
        9: cfg_d.force_sleep  = 0;
      endcase
      if (u_mon.n_x != x0 || d.xclk) begin x0 = u_mon.n_x; since_x = 0; end else since_x++;
      if (since_x > 20 && d.state === SLEEP && cfg_d.force_sleep && $urandom_range(5) == 0) cfg_d.xclk_sel = $urandom;
      if ($urandom_range(100) == 0) cap = $urandom_range(4) != 0;
      if ($urandom_range(30) == 0)  wirq_ext = ~wirq_ext;
      if ($urandom_range(300) == 0) stuck = $urandom_range(3) == 0;
      if ($urandom_range(300) == 0) t_sup = $urandom_range(20, 8000);
      if ($urandom_range(4000) == 0) begin
        #($urandom_range(30_000));
        pin_reset($urandom_range(100, 4 * T));
        len = 0; in_f = 0;
      end
      @(posedge d.clk_opp);
      #($urandom_range(1500, 38_000));
      if (clk === 1'b1 && $time == u_mon.t_pos) #100;
    end
    cap = 1; wirq_ext = 0; stuck = 0; t_sup = 300;
    fs_d = 0; mh_d = 0; sd_d = 0; soft_d = 0;
    tick();
    to_sleep();
    set_level(-1); cfg_d.xclk_en = 0;
    go(VIDEO); settle();
    freq(96, 0, 96, 0, "works after random traffic");
    to_sleep();
  endtask

  // ---------------------------------------------------------------- default parameters
  task automatic t_default();
    int n;
    start("default parameters: PWR_WAIT 15, settle 256, 16 quiet frames, sleep unit 2^20");
    vdd_man = 1; vdd_raw = 1;
    go(VIDEO);
    n = 0; while (!d.sys_active && n < 60) begin tick(); n++; end
    c("sys_active 18 clocks after the state change", n, 18);
    n = u_mon.n_opp;
    wait (u_mon.gap < 8);
    $display("NOTE  %s: direct video, automatic speed, supply ready at once: sys_active rises %0d clk_opp clocks before the clock goes from 3 to 24 MHz",
             NAME, u_mon.n_opp - n);
    while (d.vid !== 2'd3) tick();
    to_sleep(); go(VIDEO);
    while (d.vid !== 2'd3) tick();
    edges_to_fast(600, n);
    c("256 clocks from vid to speed", n, 257);
    vdd_man = 0;
    to_sleep(); set_level(3); settle();         // OPP3 to keep the test short
    go(WATCH); cfg_d.auto_wake_en = 1; cfg_d.period = 0; settle();
    pulse(.mo(1)); tick(1); c("capture", d.state, CAPT);
    settle();
    repeat (15) frame();
    c("15 quiet frames are not enough", d.state, CAPT);
    frame();
    c("16 quiet frames", d.state, WATCH);
    repeat (2) frame(); pulse(.f(1)); tick(1);
    c("SLEEP", d.state, SLEEP);
    n = 0;
    while (d.state === SLEEP && n < 1_100_000) begin @(posedge d.clk_opp); #3000 n++; end
    c("sleep of 2^20 clocks", n, 1048576);
    to_sleep();
  endtask

  task automatic run(input int nrand);
    for (int k = 0; k < 4; k++) n_state[k] = 0;
    t_power_up();
    if (DEF) t_default();
    else begin
      t_table();
      t_order();
      t_speed();
      t_reset();
      t_sleep();
      t_patrol();
      t_camera();
      t_random(nrand, 0);
      t_random(nrand, 1);
      foreach (n_state[k]) begin
        checks++;
        if (n_state[k] < 1000) fail(nm($sformatf("test reached state %0d too rarely: %0d", k, n_state[k])));
      end
      foreach (n_arc[a, b]) begin
        checks++;
        if (LEGAL[a][b] != (n_arc[a][b] > 0)) fail(nm($sformatf("state change %0d to %0d seen %0d times", a, b, n_arc[a][b])));
      end
    end
    done = 1;
    clk_run = 0;
    $display("INFO  t=%0t %s: done", $time, NAME);
  endtask
endmodule
