// Everything connected. Interfaces come from tb_top and from the bound probes.

class spu_env extends uvm_env;
  `uvm_component_utils(spu_env)
  spu_ctx             ctx;
  spu_ctrl_agent      ctrl;
  spu_direct_agent    direct;
  spu_otu_agent       otu;
  spu_sink_agent      sink;
  spu_stats_agent     stats;
  spu_reset_monitor   rst_mon;
  spu_link_monitor    stage[NLINK];       // UNP, BLC, WB, GAM. SHP is the sink monitor
  spu_scoreboard      sb;
  spu_coverage        cov;
  spu_latency_checker lat;

  virtual spu_cfg_if    vif_cfg;
  virtual spu_direct_if vif_direct;
  virtual spu_stats_if  vif_stats;
  virtual spu_axis_if   vif_link[NLINK];

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    static string names[NLINK] = '{"otu", "unp", "blc", "wb", "gam", "shp"};
    ctx = spu_ctx::type_id::create("ctx");
    ctx.scn = spu_scenario::type_id::create("scn");
    if (!uvm_config_db#(virtual spu_cfg_if)::get(this, "", "vif_cfg", vif_cfg)
        || !uvm_config_db#(virtual spu_direct_if)::get(this, "", "vif_direct", vif_direct)
        || !uvm_config_db#(virtual spu_stats_if)::get(this, "", "vif_stats", vif_stats))
      `uvm_fatal("VIF", "interface missing")
    foreach (names[i])
      if (!uvm_config_db#(virtual spu_axis_if)::get(this, "", {"vif_", names[i]}, vif_link[i]))
        `uvm_fatal("VIF", {"no interface for link ", names[i]})
    ctx.vif_cfg = vif_cfg;
    ctrl   = spu_ctrl_agent::type_id::create("ctrl", this);
    direct = spu_direct_agent::type_id::create("direct", this);
    otu    = spu_otu_agent::type_id::create("otu", this);
    sink   = spu_sink_agent::type_id::create("sink", this);
    stats  = spu_stats_agent::type_id::create("stats", this);
    sb     = spu_scoreboard::type_id::create("sb", this);
    cov    = spu_coverage::type_id::create("cov", this);
    rst_mon = spu_reset_monitor::type_id::create("rst_mon", this);
    lat    = spu_latency_checker::type_id::create("lat", this);
    for (int i = L_UNP; i <= L_GAM; i++) begin
      stage[i] = spu_link_monitor::type_id::create({"mon_", names[i]}, this);
      set_link(stage[i], link_e'(i));
    end
  endfunction

  function void set_link(spu_link_monitor m, link_e l);
    m.link = l;
    m.vif = vif_link[l];
    m.vif_cfg = vif_cfg;
  endfunction

  function void connect_phase(uvm_phase phase);
    sb.ctx = ctx;
    cov.ctx = ctx;
    ctrl.drv.ctx = ctx;
    ctrl.drv.vif = vif_cfg;
    ctrl.drv.vif_direct = vif_direct;
    ctrl.drv.vif_link = vif_link;
    ctrl.drv.ap_change.connect(cov.imp_change);
    direct.drv.ctx = ctx;
    direct.drv.vif = vif_direct;
    direct.drv.vif_cfg = vif_cfg;
    direct.mon.vif = vif_direct;
    direct.mon.vif_cfg = vif_cfg;
    direct.mon.vif_unp = vif_link[L_UNP];
    direct.mon.ap.connect(cov.imp_gap);
    otu.drv.ctx = ctx;
    otu.drv.vif = vif_link[L_IN];
    otu.drv.vif_cfg = vif_cfg;
    set_link(otu.mon, L_IN);
    otu.mon.ap.connect(sb.imp_in);
    stage[L_UNP].ap.connect(sb.imp_unp);
    stage[L_BLC].ap.connect(sb.imp_blc);
    stage[L_WB].ap.connect(sb.imp_wb);
    stage[L_GAM].ap.connect(sb.imp_gam);
    sink.drv.ctx = ctx;
    sink.drv.vif = vif_link[L_SHP];
    sink.drv.vif_cfg = vif_cfg;
    sink.drv.vif_direct = vif_direct;
    set_link(sink.mon, L_SHP);
    sink.mon.ap.connect(sb.imp_shp);
    stats.drv.vif = vif_stats;
    stats.drv.vif_cfg = vif_cfg;
    stats.mon.vif = vif_stats;
    stats.mon.vif_cfg = vif_cfg;
    stats.mon.vif_blc = vif_link[L_BLC];
    stats.mon.vif_wb  = vif_link[L_WB];
    stats.mon.vif_out = vif_link[L_SHP];
    stats.mon.ap.connect(sb.imp_stats);
    stats.mon.ap_ev.connect(cov.imp_calc);
    rst_mon.vif_cfg    = vif_cfg;
    rst_mon.vif_direct = vif_direct;
    rst_mon.vif_stats  = vif_stats;
    rst_mon.vif_unp    = vif_link[L_UNP];
    rst_mon.vif_out    = vif_link[L_SHP];
    rst_mon.stats      = stats.mon;
    rst_mon.ap.connect(cov.imp_reset);
    sb.ap.connect(cov.imp_word);
    sb.ap.connect(lat.analysis_export);
    sb.ap_stats.connect(cov.imp_frame);
  endfunction
endclass
