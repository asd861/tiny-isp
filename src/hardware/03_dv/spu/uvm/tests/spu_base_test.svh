// Base class: loads the scenario, plays it, and decides pass or fail.
// TP_011 (frame marks) is checked in every test by sva/spu_axis_sva.sv and the scoreboard.

class spu_base_test extends uvm_test;
  `uvm_component_utils(spu_base_test)
  spu_env       env;
  spu_dials     dials;
  spu_play_vseq vseq;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  virtual function spu_dials make_dials(); return spu_dials::type_id::create("dials"); endfunction
  virtual function spu_play_vseq make_vseq(); return spu_play_vseq::type_id::create("vseq"); endfunction
  virtual task before_play(); endtask

  function void build_phase(uvm_phase phase);
    uvm_report_server svr = uvm_report_server::get_server();
    svr.set_max_quit_count(20);
    env = spu_env::type_id::create("env", this);
    dials = make_dials();
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    string dir;
    if (!$value$plusargs("SPU_RUN_DIR=%s", dir)) `uvm_fatal("ARGS", "+SPU_RUN_DIR is missing")
    env.ctx.scn.load(dir);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    fork watchdog(); join_none
    before_play();
    vseq = make_vseq();
    vseq.env = env;
    vseq.dials = dials;
    vseq.start(null);
    phase.drop_objection(this);
  endtask

  // No pixel, no measurement and no reset for 20000 clocks means that the DUT or the bench hangs.
  task watchdog();
    longint now, last = -1;
    forever begin
      repeat (20000) @(posedge env.vif_cfg.clk);
      now = env.sb.compared[L_UNP] + env.sb.compared[L_SHP] + env.ctx.stats_seen + env.ctx.resets
            + env.ctx.last_in_cyc;
      if (now == last)
        `uvm_fatal("WATCHDOG", $sformatf("no progress: frame %0d started, %0d finished, output pixel %0d of %0d",
                   env.ctx.started, env.ctx.finished, env.ctx.ptr[L_SHP], env.ctx.scn.npx))
      last = now;
    end
  endtask

  function void final_phase(uvm_phase phase);
    uvm_report_server svr = uvm_report_server::get_server();
    int bad = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
    if (bad == 0) $display("SPU_RESULT PASSED %s", get_type_name());
    else          $display("SPU_RESULT FAILED %s (%0d errors)", get_type_name(), bad);
  endfunction
endclass
