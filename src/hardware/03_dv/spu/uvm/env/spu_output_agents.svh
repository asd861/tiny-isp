// Output sink (plays opu_stream_pack) and the frame_done source.

class spu_sink_driver extends uvm_driver #(spu_sink_item);
  `uvm_component_utils(spu_sink_driver)
  spu_ctx ctx;
  virtual spu_axis_if   vif;
  virtual spu_cfg_if    vif_cfg;
  virtual spu_direct_if vif_direct;
  local spu_sink_item   cur;
  local spu_pin_tracker pins = new();
  local int px;                   // next output pixel
  local int left;                 // clocks until ready comes back
  local int since_full;           // S_OVERFLOW: clocks since the seventh pixel was stored
  local bit blocked;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task run_phase(uvm_phase phase);
    vif.tready <= 1'b0;
    fork
      forever begin
        spu_sink_item it;
        seq_item_port.get_next_item(it);
        cur = it;
        left = (it.kn.sink == S_STALL) ? -1 : 0;      // -1: draw a stall for the next pixel too
        since_full = -1; blocked = 0;
        seq_item_port.item_done();
      end
      forever begin
        @(posedge vif.clk);
        if (!vif.rst_n || cur == null) begin
          vif.tready <= $urandom;
          px = ctx.ptr[L_SHP];
          pins.restart(px);
          left = 0; since_full = -1; blocked = 0;
        end else each_clock();
      end
    join
  endtask

  function int draw_stall();
    bit [2:0] mark = '0;
    int unsigned pct = cur.kn.stall_pct;
    if (px < ctx.scn.npx) begin
      bit [18:0] w = ctx.scn.px[px][L_SHP];
      mark = w[18:16] & 3'b101;
    end
    if (mark != 0) pct = (pct + 100) / 2;
    if ($urandom_range(99) >= pct) return 0;
    randcase
      4: return 1;
      4: return $urandom_range(7, 2);
      2: return $urandom_range(63, 8);
      (cur.kn.long_stalls ? (mark != 0 ? 5 : 1) : 0): return ($urandom_range(3) == 0) ? 1024 : $urandom_range(200, 64);
    endcase
  endfunction

  task each_clock();
    bit fire  = vif.tvalid === 1'b1 && vif.tready === 1'b1;
    bit waits = vif.tvalid === 1'b1 && vif.tready !== 1'b1;
    bit ready = 1;
    sink_e mode = cur.kn.sink;
    if (fire) px++;
    if (!vif_cfg.st.ov) pins.step(vif_direct, vif_cfg.st);

    if (mode inside {S_HOLD, S_OVERFLOW}) begin
      if (!blocked && px == cur.kn.hold_at) begin blocked = 1; left = 1; end
    end
    case (mode)
      S_ALWAYS: ready = 1;
      S_BITS:   ready = $urandom_range(99) < cur.kn.ready_pct;
      S_STALL: begin
        if (fire || left < 0) left = draw_stall();
        else if (waits && left > 0) left--;
        ready = left == 0;
      end
      S_OPU: begin
        if (fire) left = cur.seg.st.gray ? 1 : 3;
        else if (left > 0) left--;
        ready = left == 0;
      end
      S_HOLD: begin
        if (blocked && ctx.release_sink) left = 0;
        ready = !(blocked && left != 0);
      end
      S_SCRIPT: begin
        longint n = longint'(vif_cfg.cyc) + 1 - ctx.t0;       // this value is sampled at t0 + n
        if (ctx.t0 < 0 || n < 0) ready = cur.kn.hold_at < 0 || px < cur.kn.hold_at;
        else begin
          spu_knobs kn = cur.kn;
          ready = 1;
          foreach (kn.script[i]) if (longint'(i) == n) ready = kn.script[i];
        end
      end
      S_OVERFLOW: begin
        if (blocked && since_full < 0 && pins.last_nibble && pins.completed == cur.kn.hold_at + 7)
          since_full = 0;
        else if (since_full >= 0) since_full++;
        // drive now, sampled one clock later: k clocks after the store
        if (since_full >= 0 && since_full >= int'(cur.kn.ovf_k) - 1) left = 0;
        ready = !(blocked && left != 0);
      end
    endcase
    // The direct pins cannot wait, so a random sink has to respect the limit of spec unpack 5.4.
    if (!vif_cfg.st.ov && mode inside {S_BITS, S_STALL} && pins.completed - px >= 5) begin
      ready = 1; left = 0;
    end
    vif.tready <= ready;
  endtask
endclass

class spu_sink_agent extends uvm_agent;
  `uvm_component_utils(spu_sink_agent)
  uvm_sequencer #(spu_sink_item) sqr;
  spu_sink_driver  drv;
  spu_link_monitor mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    sqr = uvm_sequencer#(spu_sink_item)::type_id::create("sqr", this);
    drv = spu_sink_driver::type_id::create("drv", this);
    mon = spu_link_monitor::type_id::create("mon", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass

class spu_done_driver extends uvm_driver #(spu_done_item);
  `uvm_component_utils(spu_done_driver)
  virtual spu_stats_if vif;
  virtual spu_cfg_if   vif_cfg;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task run_phase(uvm_phase phase);
    spu_done_item it;
    vif.frame_done <= 1'b0;
    forever begin
      seq_item_port.get_next_item(it);
      do @(posedge vif.clk); while (vif.rst_n === 1'b1 && vif_cfg.cyc + 1 < it.at_cyc);
      vif.frame_done <= 1'b1;
      repeat (it.width) @(posedge vif.clk);
      vif.frame_done <= 1'b0;
      seq_item_port.item_done();
    end
  endtask
endclass

class spu_stats_agent extends uvm_agent;
  `uvm_component_utils(spu_stats_agent)
  uvm_sequencer #(spu_done_item) sqr;
  spu_done_driver   drv;
  spu_stats_monitor mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    sqr = uvm_sequencer#(spu_done_item)::type_id::create("sqr", this);
    drv = spu_done_driver::type_id::create("drv", this);
    mon = spu_stats_monitor::type_id::create("mon", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
