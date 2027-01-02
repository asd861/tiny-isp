// Passive monitors.

// One AXI4-Stream Video link. A word counts only when valid and ready meet at a clock edge.
class spu_link_monitor extends uvm_monitor;
  `uvm_component_utils(spu_link_monitor)
  virtual spu_axis_if vif;
  virtual spu_cfg_if  vif_cfg;
  link_e link;
  uvm_analysis_port #(beat_t) ap;
  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction
  task run_phase(uvm_phase phase);
    beat_t b;
    int unsigned stall = 0;
    forever begin
      @(posedge vif.clk);
      if (vif.rst_n !== 1'b1 || (link == L_IN && vif_cfg.st.ov !== 1'b1)) stall = 0;
      else if (vif.tvalid === 1'b1 && vif.tready === 1'b1) begin
        b.word  = {vif.tlast, vif.tuser, vif.tdata};
        b.stall = stall;
        b.cyc   = vif_cfg.cyc;
        ap.write(b);
        stall = 0;
      end else if (vif.tvalid === 1'b1) stall++;
    end
  endtask
endclass

// What the direct pins did: gaps and VSYNC pulses for input_gap_cg and frame_gap_cg.
typedef enum int { GP_NIB1, GP_NIB2, GP_NIB3, GP_PIXEL, GP_ROW, GP_VSYNC, GP_FRAME,
                   GP_OVERLAP,      // HREF active in clock `len` of VSYNC
                   GP_RELEASE,      // first clock after reset: len = {VSYNC active, polarity}
                   GP_OVERFLOW      // pixel complete while the unpack output was still blocked
                 } gap_pos_e;
typedef struct packed { int pos; int len; } gap_t;

class spu_direct_monitor extends uvm_monitor;
  `uvm_component_utils(spu_direct_monitor)
  virtual spu_direct_if vif;
  virtual spu_cfg_if    vif_cfg;
  virtual spu_axis_if   vif_unp;
  int width;                      // set by the sequence for each segment
  uvm_analysis_port #(gap_t) ap;
  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction
  task run_phase(uvm_phase phase);
    int unsigned idle = 0, vs = 0, phase_n = 0, since_data = 0;
    int px = -1;                  // pixels of the current frame, -1 before the first VSYNC
    gap_t g;
    bit in_reset = 1;
    forever begin
      bit h, v;
      @(posedge vif.clk);
      if (!vif.rst_n || vif_cfg.st.ov) begin
        idle = 0; vs = 0; phase_n = 0; since_data = 0; px = -1;
        in_reset = !vif.rst_n;
        continue;
      end
      h = (vif.href ^ vif_cfg.st.hp) === 1'b1;
      v = (vif.vsync ^ vif_cfg.st.vp) === 1'b1;
      if (in_reset) begin
        in_reset = 0;
        g.pos = GP_RELEASE; g.len = {v, vif_cfg.st.vp === 1'b1}; ap.write(g);
      end
      if (h && v) begin g.pos = GP_OVERLAP; g.len = vs + 1; ap.write(g); end
      if (since_data > 0) since_data++;
      if (v) begin
        if (vs == 0 && since_data > 0) begin
          g.pos = GP_FRAME; g.len = since_data - 1; ap.write(g);
        end
        vs++; px = 0; phase_n = 0; idle = 0; since_data = 0;
      end else begin
        if (vs > 0) begin g.pos = GP_VSYNC; g.len = vs; ap.write(g); vs = 0; end
        if (h) begin
          if (phase_n > 0)           g.pos = GP_NIB1 + phase_n - 1;
          else if (px > 0 && width > 0 && px % width == 0) g.pos = GP_ROW;
          else                       g.pos = GP_PIXEL;
          g.len = idle;
          if (px > 0 || phase_n > 0) ap.write(g);
          idle = 0;
          since_data = 1;
          if (phase_n == (vif_cfg.st.gray ? 1 : 3)) begin
            if (px >= 0 && vif_unp.tvalid === 1'b1 && vif_unp.tready === 1'b0) begin
              g.pos = GP_OVERFLOW; g.len = 1; ap.write(g);
            end
            phase_n = 0; px++;
          end
          else phase_n++;
        end else idle++;
      end
    end
  endtask
endclass

// Measurements: exactly what a register stage in cru would capture with stats_done. It also
// reports what really happened around C0 for the coverage.
typedef enum int { D_PULSE, D_PIXEL, D_SOF, D_DELAY, D_AT_C56 } calc_ev_e;
typedef struct packed { int kind; int clocks; } calc_ev_t;

class spu_stats_monitor extends uvm_monitor;
  `uvm_component_utils(spu_stats_monitor)
  virtual spu_stats_if vif;
  virtual spu_cfg_if   vif_cfg;
  virtual spu_axis_if  vif_blc, vif_wb, vif_out;
  uvm_analysis_port #(stats_t)   ap;
  uvm_analysis_port #(calc_ev_t) ap_ev;
  int since = -1;                 // clocks since C0, -1 when 3A is not calculating
  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
    ap_ev = new("ap_ev", this);
  endfunction
  function void event_at(calc_ev_e kind, int clocks);
    calc_ev_t e;
    e.kind = kind; e.clocks = clocks;
    ap_ev.write(e);
  endfunction
  static function bit fires(virtual spu_axis_if l);
    return (l.tvalid & l.tready) === 1'b1;
  endfunction
  task run_phase(uvm_phase phase);
    stats_t s;
    int unsigned c0 = 0, last_out = 0;
    bit out_seen = 0;
    forever begin
      @(posedge vif.clk);
      if (vif.rst_n !== 1'b1) begin since = -1; out_seen = 0; continue; end
      if (since >= 0) since++;
      if (vif.stats_done !== 1'b0) begin         // an X counts as a pulse and will mismatch
        s.mean = vif.ae_mean; s.chi = vif.clip_hi; s.clo = vif.clip_lo;
        s.r = vif.awb_r;      s.g = vif.awb_g;     s.b = vif.awb_b;
        s.delta = vif.ae_delta;
        s.latency = vif_cfg.cyc - c0;
        ap.write(s);
      end
      if (vif.frame_done === 1'b1) begin
        if (since < 0) begin
          c0 = vif_cfg.cyc;
          since = 0;
          if (out_seen) event_at(D_DELAY, int'(c0 - last_out));
          out_seen = 0;
        end else event_at(D_PULSE, since);
      end
      if (since >= 0 && fires(vif_wb)) event_at(vif_wb.tuser[0] ? D_SOF : D_PIXEL, since);
      // spec 3A 5.8: the next SOF may enter white balance at C56 at the earliest
      if (since >= 0 && since < 56 && fires(vif_blc) && vif_blc.tuser[0] && !vif_cfg.break_rules)
        `uvm_error("ENV", $sformatf("SOF entered white balance %0d clocks after C0", since))
      if (since == 56 && fires(vif_blc) && vif_blc.tuser[0] && vif_cfg.sh.auto_ae === 1'b1)
        event_at(D_AT_C56, since);
      if (fires(vif_out)) begin last_out = vif_cfg.cyc; out_seen = 1; end
      if (since == 56) since = -1;
    end
  endtask
endclass

// What the SPU was doing when a reset came, judged from its ports and the stage links.
class spu_reset_monitor extends uvm_monitor;
  `uvm_component_utils(spu_reset_monitor)
  virtual spu_cfg_if    vif_cfg;
  virtual spu_direct_if vif_direct;
  virtual spu_stats_if  vif_stats;
  virtual spu_axis_if   vif_unp, vif_out;
  spu_stats_monitor     stats;
  uvm_analysis_port #(int) ap;
  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction
  task run_phase(uvm_phase phase);
    spu_pin_tracker pins = new();
    int n_in = 0, n_out = 0;
    bit blocked = 0, pulse = 0;
    fork
      forever begin @(posedge vif_stats.stats_done); pulse = 1; end
      forever begin
        @(posedge vif_cfg.clk);
        if (vif_cfg.rst_n !== 1'b1) begin
          pins.restart(0); n_in = 0; n_out = 0; blocked = 0; pulse = 0;
        end else begin
          if (!vif_cfg.st.ov) pins.step(vif_direct, vif_cfg.st);
          if ((vif_unp.tvalid & vif_unp.tready) === 1'b1) n_in++;
          if ((vif_out.tvalid & vif_out.tready) === 1'b1) n_out++;
          blocked = vif_out.tvalid === 1'b1 && vif_out.tready === 1'b0;
          if (vif_stats.stats_done === 1'b1) begin pulse = 0; n_in = 0; n_out = 0; end
        end
      end
      forever begin
        kill_e k;
        int size;
        @(negedge vif_cfg.rst_n);
        size = 16 * int'(vif_cfg.st.w_code) * int'(vif_cfg.st.h_code);
        if (pulse)                          k = K_PULSE;
        else if (stats.since >= 0)          k = K_CALC;
        else if (blocked)                   k = K_STALL;
        else if (pins.phase > 0)            k = K_HALF;
        else if (n_in == 0)                 k = K_IDLE;
        else if (size > 0 && n_out == size) k = K_WAIT_DONE;
        else                                k = K_MID;
        ap.write(int'(k));
      end
    join
  endtask
endclass
