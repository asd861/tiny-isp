// TP_003, second half: the clock-by-clock handshake tables of the specs, replayed in the
// complete SPU. Every row is typed from the spec and compared with the ports of that stage.
//
//   hint  table                 remarks
//   11    unpack A.1, A.2       pins as in the table, downstream always ready. The pause at edges
//                               9..15 is not possible: a first pixel always finds the pipeline
//                               behind it empty. TP_032 covers that limit with a full pipeline.
//   12    unpack A.3            the old frame blocks BLC/DPC, so "ready" is 0 at edges 0 and 1
//   13    BLC 5.6, two rows     frame height is at least 4, so edges 9 and 10 (input ends) are
//                               checked after the fourth row
//   14    BLC 5.6, pause
//   15    WB 5.1                edge 1: ready is 0 instead of 1. A blocked stage behind an empty
//   16    gamma 5.5  (edge 0)   output is the only way to have ready = 0 one clock later.
//                               The output is empty then, so the value has no effect.
//   17    sharpen 5.4, pause
// Not visible at ports and therefore not compared: phase, partial, p0/p1 and the column counter.

typedef struct packed {
  bit [NLINK-1:0]       valid, ready;
  bit [NLINK-1:0][18:0] word;
} snapshot_t;

// Arguments of row(): table, input link s (output is the link after it), edge, pixel at the
// input and its ready, pixel at the output and its ready. Pixel -1: not valid.
localparam int ANY = -9;

// Position of table edge 0 behind ctx.t0, for hint 11..17.
localparam int T_SHIFT[7] = '{0, 0, 0, 0, 4, 5, 5};

class spu_recorder extends uvm_component;
  `uvm_component_utils(spu_recorder)
  virtual spu_axis_if vif[NLINK];
  virtual spu_cfg_if  vif_cfg;
  snapshot_t rec[int unsigned];
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task run_phase(uvm_phase phase);
    forever begin
      snapshot_t s;
      @(posedge vif_cfg.clk);
      for (int i = 0; i < NLINK; i++) begin
        s.valid[i] = vif[i].tvalid === 1'b1;
        s.ready[i] = vif[i].tready === 1'b1;
        s.word[i]  = {vif[i].tlast, vif[i].tuser, vif[i].tdata};
      end
      rec[vif_cfg.cyc] = s;
    end
  endtask
endclass

`SPU_DIALS(spu_table_dials)
  begin
  int n = fr.hint < 0 ? -fr.hint : fr.hint;
  int old = fr.hint < 0 ? fr.base : fr.base - fr.npix;      // first pixel of the frame before
  calm(kn);
  kn.wiggle = 0; kn.same_edge = '0; kn.boundary = 0; kn.late = 0;
  kn.sink = S_SCRIPT;
  kn.hold_at = -1;
  case (n)
    11: begin
      kn.vs_width = 2; kn.porch = 2;                        // edges 0..3
      kn.nib_gap[3] = 1;                                    // edge 7
      kn.nib_gap[5] = 4;                                    // second pixel complete at edge 16
      kn.sink = S_ALWAYS;
    end
    12: begin
      kn.hold_at = old + 10;                                // six old pixels fill BLC to sharpen
      kn.script = '{0, 0, 1};
      if (fr.hint > 0) kn.sched = '{0: 0, 1: 1, 2: 2, 3: 3};
    end
    13: for (int i = 0; i < 16; i++) kn.sched[i] = i;
    14: begin
      kn.hold_at = fr.base + 2;
      kn.sched = '{8: 6, 9: 7, 10: 10, 11: 12};
      kn.script = '{0, 0, 0, 0, 0, 0, 1, 0, 0, 1};
    end
    15: begin
      kn.hold_at = old + 29;
      if (fr.hint > 0) kn.sched = '{0: 2, 1: 3, 2: 4, 3: 5, 4: 16};
      kn.script = '{0, 0, 0, 0, 0, 0, 0, 1};
    end
    16: begin
      kn.hold_at = old + 14;
      if (fr.hint > 0) kn.sched = '{0: 1, 1: 2, 2: 3, 3: 4, 4: 15};
      kn.script = '{0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0};
    end
    17: begin
      kn.sched = '{0: 0, 1: 1, 2: 2, 3: 3, 4: 15};
      kn.script = '{1, 1, 1, 1, 1, 1, 1, 0};
    end
    default: ;
  endcase
  end
`SPU_DIALS_END

// ---- TP_003, clock-by-clock tables ----
class spu_spec_timing_test extends spu_base_test;
  `uvm_component_utils(spu_spec_timing_test)
  spu_recorder rec;
  int rows_checked;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function spu_dials make_dials(); return spu_table_dials::type_id::create("dials"); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    rec = spu_recorder::type_id::create("rec", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    rec.vif = env.vif_link;
    rec.vif_cfg = env.vif_cfg;
  endfunction

  function void row(int hint, link_e s, int edge_, int s_px, int s_ready, int m_px, int m_ready);
    foreach (env.ctx.scn.frames[i])
      if (env.ctx.scn.frames[i].hint == hint)
        compare(env.ctx.scn.frames[i], s, edge_, s_px, s_ready, m_px, m_ready);
  endfunction

  function void compare(spu_frame fr, link_e s, int e, int s_px, int s_ready, int m_px, int m_ready);
    int unsigned c;
    snapshot_t g;
    if (!env.ctx.t0_of.exists(fr.index)) begin
      `uvm_error("TABLE", $sformatf("table %0d was not played", fr.hint))
      return;
    end
    c = env.ctx.t0_of[fr.index] + T_SHIFT[fr.hint - H_TABLE - 1] + e;
    g = rec.rec[c];
    rows_checked++;
    port(fr, e, "input",  s,             g, s_px, s_ready);
    port(fr, e, "output", link_e'(s + 1), g, m_px, m_ready);
  endfunction

  function void port(spu_frame fr, int e, string side, link_e l, snapshot_t g, int px, int ready);
    bit [18:0] want = px >= 0 ? env.ctx.scn.px[fr.base + px][l] : '0;
    if (l == L_IN && fr.hint == 11) return;                  // pins, not a stream
    if (l == L_IN) begin want[17] = g.word[l][17]; end       // ignored by the spec, random here
    if (g.valid[l] != (px >= 0) || (px >= 0 && g.word[l] !== want) || (ready != ANY && int'(g.ready[l]) != ready))
      `uvm_error("TABLE", $sformatf("table %0d edge %0d %s: valid %0d word %05x ready %0d, spec: pixel %0d word %05x ready %0d",
                 fr.hint, e, side, g.valid[l], g.word[l], g.ready[l], px, want, ready))
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    // unpack A.1 and the write edges 8, 16, 20, 24 of A.2: visible and taken one edge later
    for (int e = 0; e <= 25; e++)
      row(11, L_IN, e, -1, ANY, e == 9 ? 0 : e == 17 ? 1 : e == 21 ? 2 : e == 25 ? 3 : -1, 1);
    // unpack A.3
    //  table  stage  edge  in  rdy  out rdy
    row(12, L_IN,  0,  0, 1, -1, 0);
    row(12, L_IN,  1,  1, 0,  0, 0);
    row(12, L_IN,  2,  1, 1,  0, 1);
    row(12, L_IN,  3,  2, 1,  1, 1);
    row(12, L_IN,  4,  3, 1,  2, 1);
    // BLC 5.6, two rows without a pause, and the end of the input after the last row
    for (int e = 1; e <= 19; e++) row(13, L_UNP, e, e <= 16 ? e - 1 : -1, 1, e >= 3 && e <= 18 ? e - 3 : -1, 1);
    // BLC 5.6, pause at the end of a row: C = 6, D = 7, E = 8, F = 9, G = 10
    row(14, L_UNP,  5, -1, 0,  6, 0);
    row(14, L_UNP,  6, -1, 1,  6, 1);
    row(14, L_UNP,  7,  8, 1,  7, 0);
    row(14, L_UNP,  8,  9, 0,  7, 0);
    row(14, L_UNP,  9,  9, 1,  7, 1);
    row(14, L_UNP, 10, -1, 1,  8, 1);
    row(14, L_UNP, 11, 10, 1, -1, 1);
    // WB 5.1
    row(15, L_BLC,  1,  0, 1, -1, ANY);
    row(15, L_BLC,  2,  1, 0,  0, 0);
    row(15, L_BLC,  3,  1, 1,  0, 1);
    row(15, L_BLC,  4,  2, 1,  1, 1);
    row(15, L_BLC,  5, -1, 1,  2, 1);
    // gamma 5.5
    row(16, L_WB,   0,  0, 1, -1, ANY);
    row(16, L_WB,   1,  1, 0,  0, 0);
    row(16, L_WB,   2,  1, 1,  0, 1);
    row(16, L_WB,   3,  2, 1,  1, 1);
    row(16, L_WB,   4,  3, 1,  2, 1);
    row(16, L_WB,   5, -1, 0,  3, 0);
    row(16, L_WB,   6, -1, 1,  3, 1);
    row(16, L_WB,   7, -1, 1, -1, 1);
    // sharpen 5.4
    row(17, L_GAM,  0,  0, 1, -1, 1);
    row(17, L_GAM,  1,  1, 1, -1, 1);
    row(17, L_GAM,  2,  2, 0,  0, 0);
    row(17, L_GAM,  3,  2, 1,  0, 1);
    row(17, L_GAM,  4,  3, 1,  1, 1);
    row(17, L_GAM,  5, -1, 1,  2, 1);
    row(17, L_GAM,  6, -1, 1,  3, 1);
    if (rows_checked != 77) `uvm_error("TABLE", $sformatf("%0d rows compared, expected 77", rows_checked))
  endfunction
endclass
