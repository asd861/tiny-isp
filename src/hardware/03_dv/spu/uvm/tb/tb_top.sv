// Testbench top: clock, interfaces, the complete SPU and the start of the UVM test.
module tb_top;
  timeunit 1ns;
  timeprecision 1ps;
  import uvm_pkg::*;
  import spu_uvm_pkg::*;

  logic clk = 1'b0;
  always #20.833 clk = ~clk;      // 24 MHz, info.yaml

  spu_cfg_if    cfg   (.clk(clk));
  spu_direct_if direct(.clk(clk), .rst_n(cfg.rst_n));
  spu_axis_if   otu   (.clk(clk), .rst_n(cfg.rst_n));
  spu_axis_if   out   (.clk(clk), .rst_n(cfg.rst_n));
  spu_stats_if  stats (.clk(clk), .rst_n(cfg.rst_n));

  spu u_dut (
    .clk                 (clk),
    .rst_n               (cfg.rst_n),
    .cfg_ov_mode         (cfg.st.ov),
    .cfg_fmt_gray8       (cfg.st.gray),
    .cfg_href_pol        (cfg.st.hp),
    .cfg_vsync_pol       (cfg.st.vp),
    .cfg_nibble_lsb_first(cfg.st.lsb),
    .cfg_frame_w_div4    (cfg.st.w_code),
    .cfg_frame_h_div4    (cfg.st.h_code),
    .cfg_split_demo_en   (cfg.sh.split_en),
    .cfg_split_x         (cfg.sh.split_x),
    .cfg_en_blc          (cfg.sh.en_blc),
    .cfg_en_dpc          (cfg.sh.en_dpc),
    .cfg_blc_offset      (cfg.sh.blc),
    .cfg_dpc_thresh      (cfg.sh.dth),
    .cfg_en_wb           (cfg.sh.en_wb),
    .cfg_gain_r          (cfg.sh.gr),
    .cfg_gain_g          (cfg.sh.gg),
    .cfg_gain_b          (cfg.sh.gb),
    .cfg_en_gamma        (cfg.sh.en_gam),
    .cfg_gamma_sel       (cfg.sh.gsel),
    .cfg_en_sharp        (cfg.sh.en_shp),
    .cfg_fx_mode         (cfg.sh.fx),
    .cfg_sharp_k         (cfg.sh.k),
    .cfg_sharp_coring    (cfg.sh.cor),
    .cfg_auto_ae_en      (cfg.sh.auto_ae),
    .cfg_ae_target_lo    (cfg.sh.lo),
    .cfg_ae_target_hi    (cfg.sh.hi),
    .direct_pix_in       (direct.pix),
    .href                (direct.href),
    .vsync               (direct.vsync),
    .otu_axis_tdata      (otu.tdata),
    .otu_axis_tuser      (otu.tuser),
    .otu_axis_tvalid     (otu.tvalid),
    .otu_axis_tlast      (otu.tlast),
    .otu_axis_tready     (otu.tready),
    .m_axis_tdata        (out.tdata),
    .m_axis_tuser        (out.tuser),
    .m_axis_tvalid       (out.tvalid),
    .m_axis_tlast        (out.tlast),
    .m_axis_tready       (out.tready),
    .opu_frame_done      (stats.frame_done),
    .stats_done          (stats.stats_done),
    .ae_mean             (stats.ae_mean),
    .clip_hi             (stats.clip_hi),
    .clip_lo             (stats.clip_lo),
    .awb_r_mean          (stats.awb_r),
    .awb_g_mean          (stats.awb_g),
    .awb_b_mean          (stats.awb_b),
    .ae_delta            (stats.ae_delta)
  );

  spu_fault u_fault ();           // idle unless +SPU_FAULT is given

  initial begin
    uvm_config_db#(virtual spu_cfg_if)::set(null, "*", "vif_cfg", cfg);
    uvm_config_db#(virtual spu_direct_if)::set(null, "*", "vif_direct", direct);
    uvm_config_db#(virtual spu_axis_if)::set(null, "*", "vif_otu", otu);
    uvm_config_db#(virtual spu_axis_if)::set(null, "*", "vif_shp", out);
    uvm_config_db#(virtual spu_stats_if)::set(null, "*", "vif_stats", stats);
    #0;                            // let the bound probes register their interfaces too
    run_test();
  end
endmodule
