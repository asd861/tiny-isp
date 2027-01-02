// Compares every accepted word on all five stage links and every set of measurements.

`uvm_analysis_imp_decl(_unp)
`uvm_analysis_imp_decl(_blc)
`uvm_analysis_imp_decl(_wb)
`uvm_analysis_imp_decl(_gam)
`uvm_analysis_imp_decl(_shp)
`uvm_analysis_imp_decl(_in)
`uvm_analysis_imp_decl(_stats)

// A checked word with its position, for coverage and latency checks.
typedef struct packed {
  int    link, px, frame, x, y;
  beat_t beat;
} tagged_t;

typedef struct packed { int frame; stats_t got; } tagged_stats_t;

class spu_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(spu_scoreboard)
  spu_ctx ctx;
  uvm_analysis_imp_in    #(beat_t, spu_scoreboard)  imp_in;
  uvm_analysis_imp_unp   #(beat_t, spu_scoreboard)  imp_unp;
  uvm_analysis_imp_blc   #(beat_t, spu_scoreboard)  imp_blc;
  uvm_analysis_imp_wb    #(beat_t, spu_scoreboard)  imp_wb;
  uvm_analysis_imp_gam   #(beat_t, spu_scoreboard)  imp_gam;
  uvm_analysis_imp_shp   #(beat_t, spu_scoreboard)  imp_shp;
  uvm_analysis_imp_stats #(stats_t, spu_scoreboard) imp_stats;
  uvm_analysis_port #(tagged_t) ap;          // checked words
  uvm_analysis_port #(tagged_stats_t) ap_stats;    // measurements as the DUT delivered them
  int     frame_of[NLINK];                   // frame each link is in
  longint compared[NLINK];
  int     stats_compared, stats_unchecked;
  stats_t got_stats[$];
  int     mismatches;
  int     raw_checked;
  int unsigned max_stall;
  local link_e first_bad[int];               // pixel -> first wrong stage

  function new(string name, uvm_component parent);
    super.new(name, parent);
    imp_in    = new("imp_in", this);
    imp_unp   = new("imp_unp", this);
    imp_blc   = new("imp_blc", this);
    imp_wb    = new("imp_wb", this);
    imp_gam   = new("imp_gam", this);
    imp_shp   = new("imp_shp", this);
    imp_stats = new("imp_stats", this);
    ap        = new("ap", this);
    ap_stats  = new("ap_stats", this);
  endfunction

  function void write_in (beat_t t); take(L_IN,  t); endfunction
  function void write_unp(beat_t t); take(L_UNP, t); endfunction
  function void write_blc(beat_t t); take(L_BLC, t); endfunction
  function void write_wb (beat_t t); take(L_WB,  t); endfunction
  function void write_gam(beat_t t); take(L_GAM, t); endfunction
  function void write_shp(beat_t t); take(L_SHP, t); endfunction

  // Continue with a given frame after a reset.
  function void restart(int frame);
    foreach (frame_of[i]) frame_of[i] = frame;
    ctx.stat_frame = frame;
  endfunction

  // unpack 5.2
  static function bit [15:0] gray565(bit [7:0] y); return {y[7:3], y[7:2], y[7:3]}; endfunction

  function string where_is(int px, spu_frame fr);
    int o = px - fr.base;
    int w = ctx.scn.segs[fr.seg].w;
    return $sformatf("frame %0d x=%0d y=%0d (pixel %0d)", fr.index, o % w, o / w, px);
  endfunction

  function void take(link_e l, beat_t b);
    int px = ctx.ptr[l];
    spu_frame fr;
    tagged_t t;
    if (l == L_IN) begin
      // Only the position is needed here. Words refused by the error check are not counted.
      if (px >= ctx.open_to) return;
    end else if (px >= ctx.open_to) begin
      `uvm_error("EXTRA", $sformatf("%s delivered %05x but no pixel is expected (limit %0d)",
                                    l.name(), b.word, ctx.open_to))
      return;
    end
    while (px >= ctx.scn.frames[frame_of[l]].last_px()) frame_of[l]++;
    fr = ctx.scn.frames[frame_of[l]];
    if (l != L_IN) begin
      compared[l]++;
      if (b.word !== ctx.scn.px[px][l]) begin
        mismatches++;
        if (!first_bad.exists(px)) first_bad[px] = l;
        `uvm_error("PIXEL", $sformatf("%s: stage %s got %05x expected %05x, stage input %05x, first wrong stage %s",
                   where_is(px, fr), l.name(), b.word, ctx.scn.px[px][l],
                   ctx.scn.px[px][l - 1], first_bad[px].name()))
      end
    end
    ctx.ptr[l] = px + 1;
    if (l == L_SHP) begin
      ctx.last_out_cyc = b.cyc;
      if (b.stall > max_stall) max_stall = b.stall;
      // TP_010: independent of every model, an original pixel equals the unpacked input
      if (b.word[17] === 1'b1) begin
        raw_checked++;
        if (b.word[15:0] !== (ctx.scn.segs[fr.seg].st.gray && !ctx.scn.segs[fr.seg].st.ov
                              ? gray565(ctx.scn.px[px][L_IN][7:0]) : ctx.scn.px[px][L_IN][15:0]))
          `uvm_error("RAW", $sformatf("%s: LEFT_RAW pixel %04x differs from the input", where_is(px, fr), b.word[15:0]))
      end
    end
    t.link = l; t.px = px; t.frame = fr.index; t.beat = b;
    t.x = (px - fr.base) % ctx.scn.segs[fr.seg].w;
    t.y = (px - fr.base) / ctx.scn.segs[fr.seg].w;
    ap.write(t);
  endfunction

  function void write_stats(stats_t s);
    spu_frame fr;
    ctx.stats_seen++;
    while (ctx.stat_frame < ctx.scn.frames.size() && !ctx.scn.frames[ctx.stat_frame].publishes())
      ctx.stat_frame++;
    if (ctx.stat_frame >= ctx.started) begin
      `uvm_error("STATS", "stats_done without a finished frame")
      return;
    end
    fr = ctx.scn.frames[ctx.stat_frame];
    ctx.stat_frame++;
    got_stats.push_back(s);
    if (!fr.check_stats) stats_unchecked++;
    else begin
      stats_compared++;
      if (s !== fr.st) begin
        mismatches++;
        `uvm_error("STATS", $sformatf("frame %0d got %s expected %s", fr.index, show(s), show(fr.st)))
      end
    end
    begin
      tagged_stats_t t;
      t.frame = fr.index; t.got = s;
      ap_stats.write(t);
    end
  endfunction

  function string show(stats_t s);
    return $sformatf("{mean %0d, hi %0d, lo %0d, r %0d, g %0d, b %0d, delta %0d, %0d clocks}",
                     s.mean, s.chi, s.clo, s.r, s.g, s.b, $signed(s.delta), s.latency);
  endfunction

  function void check_phase(uvm_phase phase);
    // frames the sequence completed must have been delivered completely
    if (ctx.ptr[L_SHP] != ctx.open_to)
      `uvm_error("MISSING", $sformatf("%0d pixels were never delivered", ctx.open_to - ctx.ptr[L_SHP]))
    for (int l = L_UNP; l <= L_SHP; l++)
      if (compared[l] == 0) `uvm_error("EMPTY", $sformatf("nothing compared on %0d", l))
    if (stats_compared + stats_unchecked == 0) `uvm_error("EMPTY", "no measurements seen")
    if (ctx.finished != ctx.scn.frames.size())
      `uvm_error("EMPTY", $sformatf("only %0d of %0d frames finished", ctx.finished, ctx.scn.frames.size()))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COUNT", $sformatf("compared unp %0d blc %0d wb %0d gam %0d shp %0d words, %0d statistics, %0d mismatches, %0d original pixels, longest stall %0d",
              compared[L_UNP], compared[L_BLC], compared[L_WB], compared[L_GAM], compared[L_SHP],
              stats_compared, mismatches, raw_checked, max_stall), UVM_NONE)
  endfunction
endclass

// TP_038: with continuous input and a sink that is always ready every pixel takes the
// specified number of clocks in each stage. Connected only when a test asks for it.
class spu_latency_checker extends uvm_subscriber #(tagged_t);
  `uvm_component_utils(spu_latency_checker)
  bit enable;
  int checked;
  local longint seen[NLINK][int];
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void write(tagged_t t);
    // spec blc 5.6: 2, wb 5.1: 1, gamma 4: 1, sharpen 4: 2, unpack 5.4: 1
    static int want[NLINK] = '{0, 1, 2, 1, 1, 2};
    longint now = t.beat.cyc;
    if (!enable) return;
    seen[t.link][t.px] = now;
    if (t.link != L_IN) begin
      longint d = now - seen[t.link - 1][t.px];
      checked++;
      if (d != longint'(want[t.link]))
        `uvm_error("LATENCY", $sformatf("stage %0d pixel %0d took %0d clocks, expected %0d", t.link, t.px, d, want[t.link]))
    end
    if ((t.x > 0 || t.y > 0) && now - seen[t.link][t.px - 1] != 1)
      `uvm_error("LATENCY", $sformatf("stage %0d pixel %0d is not in the clock after its predecessor", t.link, t.px))
  endfunction
  function void check_phase(uvm_phase phase);
    if (enable && checked == 0) `uvm_error("LATENCY", "nothing measured")
  endfunction
endclass
