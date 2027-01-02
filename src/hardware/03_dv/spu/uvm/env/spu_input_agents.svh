// Active agents of the two video inputs. Both keep driving after an injected error, so the
// checks can prove that nothing more is accepted.

class spu_input_driver extends uvm_driver #(spu_input_item);
  `uvm_component_utils(spu_input_driver)
  spu_ctx ctx;
  virtual spu_cfg_if vif_cfg;
  bit aborted;                    // a reset ended the current item
  bit reset_noise;                // TP_002: inputs keep changing during reset

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  virtual task idle_bus(); endtask
  virtual task drive_frame(spu_input_item it); endtask

  task run_phase(uvm_phase phase);
    spu_input_item it;
    idle_bus();
    forever begin
      seq_item_port.get_next_item(it);
      aborted = 0;
      drive_frame(it);
      idle_bus();
      seq_item_port.item_done();
    end
  endtask

  function bit hit(int unsigned pct); return $urandom_range(99) < pct; endfunction

  // gap in front of pixel i (i > 0) for the chosen row and pixel percentages
  function int unsigned gap_before(spu_input_item it, int i);
    bit row = (i % it.seg.w) == 0;
    if (i == 0) return 0;
    return hit(row ? it.kn.row_gap_pct : it.kn.px_gap_pct) ? spu_knobs::gap_len() : 0;
  endfunction
endclass

// ---- direct pins -------------------------------------------------------------------------
class spu_direct_driver extends spu_input_driver;
  `uvm_component_utils(spu_direct_driver)
  virtual spu_direct_if vif;
  unsel_e unsel;                  // what to do while the OTU path is selected

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task run_phase(uvm_phase phase);
    fork
      super.run_phase(phase);
      forever begin               // activity on the pins while they are not selected
        @(posedge vif.clk);
        if (!vif_cfg.rst_n) begin
          if (reset_noise) begin
            vif.pix <= $urandom; vif.href <= $urandom; vif.vsync <= $urandom;
          end else begin
            idle_pins();
            if (ctx.vsync_in_reset) vif.vsync <= ~vif_cfg.st.vp;
          end
        end else if (vif_cfg.st.ov === 1'b1) begin
          case (unsel)
            U_TOGGLE: begin
              vif.pix <= $urandom; vif.href <= $urandom; vif.vsync <= $urandom;
            end
            U_X: begin vif.pix <= 'x; vif.href <= 'x; vif.vsync <= 'x; end
            default: idle_pins();
          endcase
        end
      end
    join
  endtask

  function void idle_pins();
    vif.pix   <= $urandom;
    vif.href  <= vif_cfg.st.hp;
    vif.vsync <= vif_cfg.st.vp;
  endfunction
  virtual task idle_bus(); idle_pins(); endtask

  // one clock: returns at the edge where the DUT samples the values
  task tick(bit h, bit v, logic [3:0] nib);
    if (aborted) return;
    vif.pix   <= nib;
    vif.href  <= h ^ vif_cfg.st.hp;
    vif.vsync <= v ^ vif_cfg.st.vp;
    @(posedge vif.clk);
    if (!vif_cfg.rst_n) aborted = 1;
  endtask
  task idle(int unsigned n); repeat (n) tick(0, 0, $urandom); endtask

  task pixel(spu_input_item it, int i, int unsigned upto = 4);
    int unsigned count = it.seg.st.gray ? 2 : 4;
    bit [15:0] d = ctx.scn.px[it.fr.base + i][L_IN][15:0];
    for (int unsigned p = 0; p < count && p < upto; p++) begin
      int unsigned slot = it.seg.st.lsb ? p : count - 1 - p;
      if (it.kn.nib_gap.exists(i * 4 + p)) idle(it.kn.nib_gap[i * 4 + p]);
      else if (p > 0 && hit(it.kn.nib_gap_pct)) idle(spu_knobs::gap_len());
      tick(1, 0, d[slot * 4 +: 4]);
      if (!aborted) ctx.last_in_cyc = vif_cfg.cyc;
    end
  endtask

  task vsync_pulse(int unsigned n); repeat (n) tick(0, 1, $urandom); endtask

  virtual task drive_frame(spu_input_item it);
    spu_frame fr = it.fr;
    bit err = fr.kind == F_ERROR;
    @(posedge vif.clk);
    if (!vif_cfg.rst_n) begin aborted = 1; return; end
    if (fr.hint != H_VSYNC_RESET)
      while (!aborted && vif_cfg.cyc - ctx.last_in_cyc < it.kn.frame_gap - 1) idle(1);
    if (err && fr.sub == E_PRE) begin
      ctx.start_frame(fr, it.kn);
      inject();
      pixel(it, 0);
    end else if (err && fr.sub == E_OVERLAP && fr.at == 0) begin
      ctx.start_frame(fr, it.kn);
      inject();
      tick(1, 1, $urandom);
    end else begin
      // H_VSYNC_RESET: the level is already on the pins, this only keeps it there
      tick(0, 1, $urandom);
      if (aborted) return;
      if (fr.hint > H_TABLE) begin ctx.t0 = vif_cfg.cyc; ctx.t0_of[fr.index] = vif_cfg.cyc; end
      ctx.start_frame(fr, it.kn);
      if (err && fr.sub inside {E_W0, E_H0}) inject();
      vsync_pulse(it.kn.vs_width - 1);
      if (err && fr.sub == E_HELD) begin       // VSYNC has been active for vs_width clocks
        inject();
        tick(1, 1, $urandom);
        vsync_pulse($urandom_range(3));
      end
      idle(it.kn.porch);
    end
    for (int i = 0; i < fr.npix && !aborted; i++) begin
      if (err && i == fr.at && fr.sub inside {E_VSYNC, E_OVERLAP} && i > 0) begin
        pixel(it, i, $urandom_range(it.seg.st.gray ? 1 : 3));   // maybe a partial pixel
        idle(20);                                                // let the pipeline settle
        inject();
        tick(fr.sub == E_OVERLAP, 1, $urandom);
      end
      idle(gap_before(it, i));
      pixel(it, i);
    end
    if (err && fr.sub == E_EXTRA) begin
      idle(20);
      inject();
      repeat ($urandom_range(6, 1)) tick(1, 0, $urandom);
    end
    if (err) begin                       // a new VSYNC and more data must not revive the block
      idle(30);
      vsync_pulse(2);
      for (int i = 0; i < 8 && i < fr.npix; i++) pixel(it, i);
      idle(20);
    end
  endtask

  function void inject();
    virtual spu_axis_if u;
    void'(uvm_config_db#(virtual spu_axis_if)::get(null, "*", "vif_unp", u));
    ctx.err_pending  = u.tvalid === 1'b1;
    ctx.err_injected = 1;
  endfunction
endclass

// ---- OTU stream --------------------------------------------------------------------------
class spu_otu_driver extends spu_input_driver;
  `uvm_component_utils(spu_otu_driver)
  virtual spu_axis_if vif;
  unsel_e unsel;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task run_phase(uvm_phase phase);
    fork
      super.run_phase(phase);
      forever begin               // activity while the direct path is selected
        @(posedge vif.clk);
        if (!vif_cfg.rst_n && !reset_noise) idle_link();
        else if (!vif_cfg.rst_n || vif_cfg.st.ov === 1'b0) begin
          case (vif_cfg.rst_n ? unsel : U_TOGGLE)
            U_TOGGLE: begin
              vif.tdata <= $urandom; vif.tuser <= $urandom; vif.tlast <= $urandom;
              vif.tvalid <= $urandom;
            end
            U_X: begin vif.tdata <= 'x; vif.tuser <= 'x; vif.tlast <= 'x; vif.tvalid <= 'x; end
            default: idle_link();
          endcase
        end
      end
    join
  endtask

  function void idle_link();
    vif.tvalid <= 1'b0;
    vif.tdata <= $urandom; vif.tuser <= $urandom; vif.tlast <= $urandom;
  endfunction
  virtual task idle_bus(); idle_link(); endtask

  task idle(int unsigned n);
    repeat (n) begin
      if (aborted) return;
      idle_link();
      @(posedge vif.clk);
      if (!vif_cfg.rst_n) aborted = 1;
    end
  endtask

  // Offer one word until it is accepted. max > 0 gives up after that many clocks.
  task send(bit [18:0] w, output bit accepted, input int unsigned max = 0);
    int unsigned n = 0;
    accepted = 0;
    if (aborted) return;
    vif.tvalid <= 1'b1;
    vif.tdata  <= w[15:0];
    vif.tuser  <= w[17:16];
    vif.tlast  <= w[18];
    forever begin
      @(posedge vif.clk);
      if (!vif_cfg.rst_n) begin aborted = 1; return; end
      if (vif.tready === 1'b1) begin
        accepted = 1;
        ctx.last_in_cyc = vif_cfg.cyc;
        return;
      end
      n++;
      if (max > 0 && n >= max) return;
    end
  endtask

  virtual task drive_frame(spu_input_item it);
    spu_frame fr = it.fr;
    bit err = fr.kind == F_ERROR;
    bit ok;
    @(posedge vif.clk);
    if (!vif_cfg.rst_n) begin aborted = 1; return; end
    while (!aborted && vif_cfg.cyc - ctx.last_in_cyc + it.kn.lead < it.kn.frame_gap - 1) idle(1);
    while (!aborted && ctx.latched != '1) idle(1);   // OVERLAP: old settings in use
    if (aborted) return;
    if (fr.hint > H_TABLE) begin
      ctx.t0 = vif_cfg.cyc + 40;               // enough to fill and block the pipeline first
      ctx.t0_of[fr.index] = ctx.t0;
    end
    ctx.start_frame(fr, it.kn);
    idle(it.kn.lead);
    if (err && fr.sub inside {E_W0, E_H0}) inject();
    for (int i = 0; i < fr.npix && !aborted; i++) begin
      bit [18:0] w = ctx.scn.px[fr.base + i][L_IN];
      if (it.kn.sched.exists(i))
        while (!aborted && longint'(vif_cfg.cyc) + 1 < ctx.t0 + it.kn.sched[i]) idle(1);
      else idle(gap_before(it, i));
      if (err && i == fr.at && fr.sub inside {E_SOF, E_EOL}) begin
        idle(20);
        if (fr.sub == E_SOF) w[16] = ~w[16];
        else                 w[18] = ~w[18];
        inject();
        // With a full output the word can only be taken, and refused, after the release.
        send(w, ok, 200);
      end else if (err && (fr.sub inside {E_W0, E_H0} || i > fr.at)) begin
        send(w, ok, 60);
        if (ok) `uvm_error("OTU_ERR", $sformatf("word %0d accepted after a stream error", i))
        else break;                       // refused for 60 clocks: keep it offered until reset
      end else
        send(w, ok);
    end
    if (err) begin
      // keep tvalid: withdrawing an offered word would be a protocol error of the source
      while (!aborted) begin
        @(posedge vif.clk);
        if (!vif_cfg.rst_n) aborted = 1;
      end
    end
  endtask

  function void inject();
    virtual spu_axis_if u;
    void'(uvm_config_db#(virtual spu_axis_if)::get(null, "*", "vif_unp", u));
    ctx.err_pending  = u.tvalid === 1'b1;
    ctx.err_injected = 1;
  endfunction
endclass

class spu_direct_agent extends uvm_agent;
  `uvm_component_utils(spu_direct_agent)
  uvm_sequencer #(spu_input_item) sqr;
  spu_direct_driver  drv;
  spu_direct_monitor mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    sqr = uvm_sequencer#(spu_input_item)::type_id::create("sqr", this);
    drv = spu_direct_driver::type_id::create("drv", this);
    mon = spu_direct_monitor::type_id::create("mon", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass

class spu_otu_agent extends uvm_agent;
  `uvm_component_utils(spu_otu_agent)
  uvm_sequencer #(spu_input_item) sqr;
  spu_otu_driver   drv;
  spu_link_monitor mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    sqr = uvm_sequencer#(spu_input_item)::type_id::create("sqr", this);
    drv = spu_otu_driver::type_id::create("drv", this);
    mon = spu_link_monitor::type_id::create("mon", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
