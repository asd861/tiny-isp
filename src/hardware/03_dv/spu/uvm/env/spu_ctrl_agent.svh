// Reset and settings. Settings behave like the cru shadow registers: a new set appears at
// the start of a frame. Between the sampling points the driver may put random values there.

class spu_ctrl_driver extends uvm_driver #(spu_reset_item);
  `uvm_component_utils(spu_ctrl_driver)
  spu_ctx ctx;
  virtual spu_cfg_if    vif;
  virtual spu_direct_if vif_direct;
  virtual spu_axis_if   vif_link[NLINK];
  uvm_analysis_port #(int) ap_change;      // {moment, group} for config_change_cg
  local spu_pin_tracker pins = new();
  local shadow_t want;                     // settings of the current frame
  local bit in_frame;
  local logic auto_at_wb;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap_change = new("ap_change", this);
  endfunction

  function shadow_t garbage();
    shadow_t g;
    if (!std::randomize(g)) `uvm_fatal("RAND", "settings")
    return g;
  endfunction

  function void change(group_e g, shadow_t from, change_e moment);
    shadow_t next = merge_group(vif.sh, from, g);
    if (next !== vif.sh) ap_change.write(int'(moment) * 16 + int'(g));
    vif.sh <= next;
  endfunction

  task run_phase(uvm_phase phase);
    fork
      resets();
      settings();
    join
  endtask

  task resets();
    spu_reset_item it;
    forever begin
      seq_item_port.get_next_item(it);
      #(it.skew_ns * 1ns);
      ctx.vsync_in_reset = it.vsync_on;
      vif.rst_n <= 1'b0;
      @(posedge vif.clk);
      vif.st <= it.st;
      vif.sh <= garbage();
      in_frame = 0;
      repeat (it.clocks) @(posedge vif.clk);
      pins.restart(it.next_px);
      vif.rst_n <= 1'b1;
      @(posedge vif.clk);
      seq_item_port.item_done();
    end
  endtask

  // clock edge at which each group is taken over by the DUT, seen from outside
  function bit [NGROUP-1:0] takeover();
    bit [NGROUP-1:0] t;
    t = '0;
    if (vif.st.ov) t[G_UNP] = fire_sof(L_IN);
    else           t[G_UNP] = pins.last_nibble && ctx.cfg_frame != null
                              && pins.completed == ctx.cfg_frame.base + 1;
    t[G_BLC] = fire_sof(L_UNP);
    t[G_WB]  = fire_sof(L_BLC);
    t[G_AE]  = fire_sof(L_WB);
    t[G_GAM] = fire_sof(L_WB);
    t[G_SHP] = fire_sof(L_GAM);
    return t;
  endfunction

  function bit fire_sof(link_e l);
    return (vif_link[l].tvalid & vif_link[l].tready & vif_link[l].tuser[0]) === 1'b1;
  endfunction

  function bit sof_waits(group_e g);
    virtual spu_axis_if l;
    case (g)
      G_UNP:   l = vif_link[L_IN];
      G_BLC:   l = vif_link[L_UNP];
      G_WB:    l = vif_link[L_BLC];
      G_SHP:   l = vif_link[L_GAM];
      default: l = vif_link[L_WB];
    endcase
    return (l.tvalid & ~l.tready & l.tuser[0]) === 1'b1;
  endfunction

  task settings();
    fork
      forever begin
        @(ctx.frame_start);
        apply();
      end
      forever begin
        @(posedge vif.clk);
        if (vif.rst_n) each_clock();
      end
    join
  endtask

  // The input driver has just reached the frame start, in the same time step as a clock edge.
  task apply();
    spu_knobs prev = ctx.cfg_prev_knobs;
    want = ctx.cfg_frame.sh;
    in_frame = 1;
    for (int g = 0; g < NGROUP; g++)
      if (!(prev != null && prev.boundary && prev.late && prev.boundary_group == group_e'(g)))
        change_all(group_e'(g));
      else begin
        // WB takes the auto AE switch earlier than 3A and both must see the same value
        // (spec 3A 3.2), so only the target may come late.
        if (group_e'(g) == G_AE) begin acc.auto_ae = want.auto_ae; vif.sh <= acc; end
        fork late_group(prev.boundary_group); join_none
      end
    if (prev != null && prev.boundary && !prev.late)
      fork release_after_wait(prev.boundary_group); join_none
  endtask

  // several groups in one step: accumulate, because vif.sh changes only after the step
  local shadow_t acc;
  local int unsigned acc_cyc = '1;
  function void change_all(group_e g);
    if (acc_cyc != vif.cyc) begin acc = vif.sh; acc_cyc = vif.cyc; end
    if (merge_group(acc, want, g) !== acc) ap_change.write(int'(C_BEFORE) * 16 + int'(g));
    acc = merge_group(acc, want, g);
    vif.sh <= acc;
  endfunction

  task late_group(group_e g);
    wait_for_wait(g);
    if (!vif.rst_n) return;
    change(g, want, C_WAIT);
    repeat ($urandom_range(3, 1)) @(posedge vif.clk);
    ctx.release_sink = 1;
  endtask

  task release_after_wait(group_e g);
    wait_for_wait(g);
    ctx.release_sink = 1;
  endtask

  task wait_for_wait(group_e g);
    do @(posedge vif.clk); while (vif.rst_n && !sof_waits(g));
    repeat ($urandom_range(12, 0)) @(posedge vif.clk);
  endtask

  task each_clock();
    bit [NGROUP-1:0] now;
    shadow_t next = vif.sh;
    pins.step(vif_direct, vif.st);
    now = takeover();
    if (now[G_WB]) auto_at_wb = vif.sh.auto_ae;
    if (now[G_AE] && vif.sh.auto_ae !== auto_at_wb)
      `uvm_error("ENV", "WB and 3A saw different auto AE switches, the environment broke a rule")
    if (ctx.cfg_knobs == null) return;
    if (in_frame) begin
      for (int g = 0; g < NGROUP; g++) begin
        change_e moment;
        if (now[g]) begin
          ctx.latched[g] = 1;
          if (!ctx.cfg_knobs.same_edge[g]) continue;
          moment = C_SAME;
        end else if (ctx.latched[g] && ctx.cfg_knobs.wiggle && $urandom_range(39) == 0)
          moment = (ctx.finished == ctx.started) ? C_BETWEEN : C_MID;
        else
          continue;
        begin
          shadow_t after = merge_group(next, garbage(), group_e'(g));
          if (after !== next) ap_change.write(int'(moment) * 16 + g);
          next = after;
        end
      end
      if (next !== vif.sh) vif.sh <= next;
    end
  endtask
endclass

class spu_ctrl_agent extends uvm_agent;
  `uvm_component_utils(spu_ctrl_agent)
  uvm_sequencer #(spu_reset_item) sqr;
  spu_ctrl_driver drv;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    sqr = uvm_sequencer#(spu_reset_item)::type_id::create("sqr", this);
    drv = spu_ctrl_driver::type_id::create("drv", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
