// Sequences. spu_play_vseq plays a scenario; the test decides about timing through spu_dials.

class spu_one_item_seq #(type T = uvm_sequence_item) extends uvm_sequence #(T);
  `uvm_object_param_utils(spu_one_item_seq #(T))
  T it;
  function new(string name = "spu_one_item_seq"); super.new(name); endfunction
  task body();
    start_item(it);
    finish_item(it);
  endtask
endclass

// Timing policy. Tests override draw() and keep the rest random.
class spu_dials extends uvm_object;
  `uvm_object_utils(spu_dials)
  function new(string name = "spu_dials"); super.new(name); endfunction

  virtual function void draw(spu_scenario scn, spu_segment seg, spu_frame fr, spu_knobs kn);
    if (!kn.randomize()) `uvm_fatal("RAND", "knobs")
    kn.nib_gap_pct = pick(0, 10, 40);
    kn.px_gap_pct  = pick(0, 10, 40);
    kn.row_gap_pct = pick(0, 30, 80);
    kn.unsel       = unsel_e'($urandom_range(1));
    kn.ready_pct   = pick(30, 60, 90);
    kn.stall_pct   = pick(5, 20, 60);
    randcase
      2: kn.sink = S_ALWAYS;
      3: kn.sink = S_BITS;
      4: kn.sink = S_STALL;
      1: kn.sink = S_OPU;
    endcase
    kn.wiggle    = $urandom_range(1);
    kn.same_edge = kn.wiggle ? NGROUP'($urandom) : '0;
    if (fr.kind == F_OVERLAP) begin
      kn.boundary = $urandom_range(3) != 0;
      kn.boundary_group = group_e'($urandom_range(NGROUP - 1));
      kn.late = kn.boundary && !(kn.boundary_group inside {G_GAM, G_SHP});
    end
  endfunction

  static function int unsigned pick(int unsigned a, int unsigned b, int unsigned c);
    randcase 1: return a; 1: return b; 1: return c; endcase
  endfunction

  // continuous input, no stalls
  static function void calm(spu_knobs kn);
    kn.nib_gap_pct = 0; kn.px_gap_pct = 0; kn.row_gap_pct = 0;
    kn.sink = S_ALWAYS;
  endfunction
endclass

class spu_play_vseq extends uvm_sequence;
  `uvm_object_utils(spu_play_vseq)
  spu_env   env;
  spu_dials dials;
  spu_ctx   ctx;
  spu_scenario scn;
  local spu_knobs prev_kn;
  local spu_frame prev_fr;

  function new(string name = "spu_play_vseq"); super.new(name); endfunction

  // ---- small steps ----
  task clocks(int unsigned n); repeat (n) @(posedge env.vif_cfg.clk); endtask

  // Reset and continue with frame `next`. st is the static setup after the reset.
  task do_reset(static_t st, int next, int unsigned skew = 0);
    spu_one_item_seq #(spu_reset_item) s = new();
    s.it = new();
    s.it.st = st;
    s.it.clocks = $urandom_range(6, 3);
    s.it.skew_ns = skew;
    s.it.next_px = (next < scn.frames.size()) ? scn.frames[next].base : scn.npx;
    s.it.vsync_on = next < scn.frames.size() && scn.frames[next].hint == H_VSYNC_RESET && !st.ov;
    env.cov.in_valid = 0;
    fork
      s.start(env.ctrl.sqr);
      begin
        // pointers move while the reset is active, when no monitor can write
        @(negedge env.vif_cfg.rst_n or posedge env.vif_cfg.clk);
        wait (env.vif_cfg.rst_n === 1'b0);
        @(negedge env.vif_cfg.clk);
        @(negedge env.vif_cfg.clk);
        ctx.restart(s.it.next_px);
        env.sb.restart(next);
        ctx.finished = next;
        ctx.started  = next;
      end
    join
    prev_kn = null;
    prev_fr = null;
    ctx.cfg_knobs = null;
  endtask

  task send_input(spu_segment seg, spu_frame fr, spu_knobs kn);
    spu_one_item_seq #(spu_input_item) s = new();
    s.it = new();
    s.it.seg = seg; s.it.fr = fr; s.it.kn = kn;
    if (seg.st.ov) s.start(env.otu.sqr);
    else           s.start(env.direct.sqr);
  endtask

  task set_sink(spu_segment seg, spu_knobs kn);
    spu_one_item_seq #(spu_sink_item) s = new();
    s.it = new();
    s.it.seg = seg; s.it.kn = kn;
    ctx.release_sink = 0;
    s.start(env.sink.sqr);
  endtask

  task send_done(int unsigned at_cyc, int unsigned width = 1);
    spu_one_item_seq #(spu_done_item) s = new();
    s.it = new();
    s.it.at_cyc = at_cyc;
    s.it.width = width;
    s.start(env.stats.sqr);
  endtask

  task wait_output(int px); wait (ctx.ptr[L_SHP] >= px); endtask

  // ---- the scenario ----
  task body();
    ctx = env.ctx;
    scn = ctx.scn;
    foreach (scn.segs[s]) play_segment(scn.segs[s]);
    clocks(100);                      // anything that still comes out now is an error
  endtask

  virtual task play_segment(spu_segment seg);
    do_reset(seg.st, seg.first);
    env.direct.mon.width = seg.w;
    if (scn.frames[seg.first].hint != H_VSYNC_RESET) clocks($urandom_range(10, 2));
    for (int i = seg.first; i < seg.first + seg.count; i++) begin
      spu_frame fr = scn.frames[i];
      spu_knobs kn = spu_knobs::type_id::create("kn");
      dials.draw(scn, seg, fr, kn);
      env.direct.drv.unsel = kn.unsel;
      env.otu.drv.unsel = kn.unsel;
      case (fr.kind)
        F_DONE_ONLY: play_done_only(seg, fr, kn);
        F_KILL:      play_kill(seg, fr, kn);
        F_ERROR:     play_error(seg, fr, kn);
        default:     play_normal(seg, fr, kn);
      endcase
      prev_kn = kn;
      prev_fr = fr;
    end
    wait (ctx.finished >= seg.first + seg.count);
  endtask

  task play_normal(spu_segment seg, spu_frame fr, spu_knobs kn);
    bit after_overlap = prev_fr != null && prev_fr.kind == F_OVERLAP;
    if (after_overlap) kn.frame_gap = 1;
    else if (!kn.strict) wait (ctx.finished == fr.index);
    if (fr.kind == F_OVERLAP && kn.boundary) begin
      // Blocking the output this many pixels before the end leaves the next SOF waiting
      // exactly in front of the chosen stage.
      static int ahead[NGROUP] = '{7, 6, 4, 3, 2, 3};      // UNP BLC WB GAM SHP AE
      kn.sink = S_HOLD;
      kn.hold_at = fr.last_px() - ahead[kn.boundary_group];
    end
    ctx.open_to = fr.last_px();
    ctx.started = fr.index + 1;
    if (after_overlap)
      fork begin wait_output(fr.base); set_sink(seg, kn); end join_none
    else if (kn.strict && prev_fr != null)
      fork begin wait_output(fr.base); set_sink(seg, kn); end join_none
    else
      set_sink(seg, kn);
    if (fr.hint == H_SAME_EDGE)
      fork begin
        // an accepted word reaches the 3A input four clocks later (1 unpack, 2 BLC, 1 WB)
        wait (ctx.ptr[L_IN] >= fr.base + fr.npix);
        clocks(1);
        send_done(ctx.last_in_cyc + 4);
      end join_none
    send_input(seg, fr, kn);
    fork finish(fr, kn); join_none
  endtask

  task finish(spu_frame fr, spu_knobs kn);
    wait (ctx.finished == fr.index);
    wait_output(fr.last_px());
    if (fr.hint == H_SAME_EDGE) wait (ctx.stat_frame > fr.index);
    else if (fr.kind != F_OVERLAP) begin
      int seen = ctx.stats_seen;
      frame_end(fr, kn);
      begin
        int unsigned c0 = ctx.last_out_cyc + kn.done_delay;
        send_done(c0, kn.done_width);
        foreach (kn.extra_done[i]) send_done(c0 + kn.extra_done[i]);
      end
      wait (ctx.stats_seen > seen);
    end
    ctx.finished = fr.index + 1;
  endtask

  // hook for tests: all pixels are out, frame_done follows
  virtual task frame_end(spu_frame fr, spu_knobs kn); endtask

  task play_done_only(spu_segment seg, spu_frame fr, spu_knobs kn);
    int seen;
    wait (ctx.finished == fr.index);
    clocks($urandom_range(40, 4));
    kn.wiggle = 0;
    kn.same_edge = '0;
    ctx.started = fr.index + 1;
    ctx.start_frame(fr, kn);
    ctx.latched = '1;                       // no SOF will come
    clocks($urandom_range(5, 2));
    seen = ctx.stats_seen;
    send_done(0);
    wait (ctx.stats_seen > seen);
    ctx.finished = fr.index + 1;
  endtask

  // ---- reset in the middle of work (TP_037) ----
  task play_kill(spu_segment seg, spu_frame fr, spu_knobs kn);
    kill_e k = kill_e'(fr.sub);
    int unsigned skew = $urandom_range(1) ? 0 : $urandom_range(15, 2);
    wait (ctx.finished == fr.index);
    ctx.started = fr.index + 1;
    if (k == K_IDLE) clocks($urandom_range(30, 1));
    else begin
      ctx.open_to = fr.last_px();
      if (k == K_STALL) begin
        kn.sink = S_HOLD;
        kn.hold_at = fr.base + (fr.at > 7 ? fr.at - 7 : 0);
      end else if (k == K_HALF) kn.nib_gap_pct = 60;
      set_sink(seg, kn);
      fork send_input(seg, fr, kn); join_none
      case (k)
        K_HALF: begin
          // the word before `at` has been stored and part of the next one has arrived
          spu_pin_tracker t = new();
          t.restart(fr.base);
          do begin
            @(posedge env.vif_cfg.clk);
            t.step(env.vif_direct, seg.st);
          end while (!(t.completed == fr.base + fr.at && t.phase > 0));
        end
        K_MID: wait (ctx.ptr[L_UNP] >= fr.base + fr.at);
        K_STALL: begin
          int n = 0;
          while (n < 3) begin
            @(posedge env.vif_cfg.clk);
            n = (env.vif_link[L_SHP].tvalid && !env.vif_link[L_SHP].tready) ? n + 1 : 0;
          end
        end
        default: begin
          wait_output(fr.last_px());
          if (k == K_WAIT_DONE) clocks($urandom_range(20, 1));
          else begin
            send_done(ctx.last_out_cyc + kn.done_delay);      // returns after C0
            if (k == K_CALC)                                // often the last clock before publishing
              clocks($urandom_range(3) == 0 ? 54 : $urandom_range(54, 0));
            else begin
              clocks(55);                                     // C55: stats_done rises
              skew = 5;
            end
          end
        end
      endcase
      if (k == K_PULSE) begin
        #3ns;
        if (env.vif_stats.stats_done !== 1'b1) `uvm_error("KILL", "stats_done expected after C55")
        skew = 2;
      end
    end
    do_reset(seg.st, fr.index + 1, skew);
    if (fr.index + 1 >= scn.frames.size() || scn.frames[fr.index + 1].hint != H_VSYNC_RESET)
      clocks($urandom_range(80, 2));                          // no late stats_done, no old pixel
    wait fork;
  endtask

  // ---- protocol errors (TP_032 late case, TP_036) ----
  task play_error(spu_segment seg, spu_frame fr, spu_knobs kn);
    err_e e = err_e'(fr.sub);
    int na, nb, ns;
    bit watch = 1;
    wait (ctx.finished == fr.index);
    ctx.started = fr.index + 1;
    ctx.open_to = fr.limit();
    if (e != E_OVERFLOW) begin
      kn.sink = fr.pend ? S_HOLD : S_ALWAYS;
      kn.hold_at = fr.base + fr.at - 7;
    end
    set_sink(seg, kn);
    fork
      begin : input_side
        send_input(seg, fr, kn);
      end
      begin : sink_side
        if (e != E_OVERFLOW) begin
          wait (ctx.err_injected);
          env.cov.error_cg.sample(e, ctx.err_pending, 0);
          if (int'(ctx.err_pending) != fr.pend)
            `uvm_error("ENV", "the pipeline was not in the intended state for this error")
          clocks($urandom_range(20, 5));
          ctx.release_sink = 1;
        end
        clocks(400 + 4 * fr.npix);
        // OTU must not be ready any more, direct input must be ignored
        repeat (50) begin
          @(posedge env.vif_cfg.clk);
          if (env.vif_link[L_IN].tready !== 1'b0)
            `uvm_error("ERR", "otu_axis_tready is not 0 after a stream error")
        end
      end
    join_none
    wait_drained(e, seg, fr);
    // Pixels that must still come out. BLC/DPC and sharpening keep a pixel that waits for its
    // right neighbour, unless it ends a row.
    na = fr.limit();
    nb = held_back(na, fr, L_UNP);
    ns = held_back(nb, fr, L_GAM);
    expect_count(L_UNP, na, e);
    expect_count(L_BLC, nb, e);
    expect_count(L_WB,  nb, e);
    expect_count(L_GAM, nb, e);
    expect_count(L_SHP, ns, e);
    do_reset(seg.st, fr.index + 1);
    clocks($urandom_range(20, 2));
    wait fork;
  endtask

  task wait_drained(err_e e, spu_segment seg, spu_frame fr);
    // input thread plus the observation window of play_error
    if (e != E_OVERFLOW) wait (ctx.err_injected);
    else begin
      int goal = fr.limit();
      wait (ctx.ptr[L_UNP] == goal);
    end
    clocks(600 + 4 * fr.npix);
  endtask

  function int held_back(int n, spu_frame fr, link_e l);
    if (n == fr.base || scn.px[n - 1][l][18]) return n;
    return n - 1;
  endfunction

  function void expect_count(link_e l, int want, err_e e);
    if (ctx.ptr[l] != want)
      `uvm_error("ERR", $sformatf("%s: stage %s delivered up to pixel %0d, expected %0d",
                                  e.name(), l.name(), ctx.ptr[l], want))
  endfunction
endclass
