// All connections into the DUT. Only module and port names from the specs are used, so the
// environment does not depend on instance names or on anything inside the RTL files.
bind spu_in_unpack  spu_axis_probe #(.NAME("unp")) u_probe (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));
bind spu_blc_dpc    spu_axis_probe #(.NAME("blc")) u_probe (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));
// The 3A snoop port is the white-balance output, so this tap also proves the 3A connection.
bind spu_3a_stats   spu_axis_probe #(.NAME("wb")) u_probe (
  .clk(clk), .rst_n(rst_n), .tdata(snoop_tdata), .tuser(snoop_tuser), .tlast(snoop_tlast),
  .tvalid(snoop_tvalid), .tready(snoop_tready));
bind spu_gamma_tone spu_axis_probe #(.NAME("gam")) u_probe (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));

// Protocol checkers on the same links.
bind spu_in_unpack  spu_axis_sva #(.NAME("unp")) u_sva (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));
bind spu_blc_dpc    spu_axis_sva #(.NAME("blc")) u_sva (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));
bind spu_wb_gain    spu_axis_sva #(.NAME("wb")) u_sva (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));
bind spu_gamma_tone spu_axis_sva #(.NAME("gam")) u_sva (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));
bind spu_sharpen_fx spu_axis_sva #(.NAME("shp")) u_sva (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));

bind spu_3a_stats spu_stats_sva u_sva (
  .clk(clk), .rst_n(rst_n), .fire(snoop_tvalid && snoop_tready), .sof(snoop_tuser[0]),
  .opu_frame_done(opu_frame_done), .stats_done(stats_done),
  .result({ae_mean, clip_hi, clip_lo, awb_r_mean, awb_g_mean, awb_b_mean, ae_delta}));

// Again at the ports of the complete SPU: catches a fault in the top-level wiring.
bind spu spu_axis_sva #(.NAME("out")) u_out_sva (
  .clk(clk), .rst_n(rst_n), .tdata(m_axis_tdata), .tuser(m_axis_tuser), .tlast(m_axis_tlast),
  .tvalid(m_axis_tvalid), .tready(m_axis_tready));
bind spu spu_top_sva u_sva (
  .clk(clk), .rst_n(rst_n), .cfg_ov_mode(cfg_ov_mode),
  .otu_axis_tready(otu_axis_tready), .m_axis_tvalid(m_axis_tvalid), .stats_done(stats_done),
  .result({ae_mean, clip_hi, clip_lo, awb_r_mean, awb_g_mean, awb_b_mean, ae_delta}),
  .opu_frame_done(opu_frame_done));

// Inputs of the stages behind unpack.
bind spu_blc_dpc spu_ready_sva #(.NAME("blc")) u_ready_sva (.clk(clk), .rst_n(rst_n), .tready(s_axis_tready));
bind spu_wb_gain spu_ready_sva #(.NAME("wb")) u_ready_sva (.clk(clk), .rst_n(rst_n), .tready(s_axis_tready));
bind spu_gamma_tone spu_ready_sva #(.NAME("gam")) u_ready_sva (.clk(clk), .rst_n(rst_n), .tready(s_axis_tready));
bind spu_sharpen_fx spu_ready_sva #(.NAME("shp")) u_ready_sva (.clk(clk), .rst_n(rst_n), .tready(s_axis_tready));
