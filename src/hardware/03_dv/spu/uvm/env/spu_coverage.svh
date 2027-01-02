// The 20 covergroups of doc/testplan.md section 2, same names, and calc_disturb_cg.
// Timing bins are sampled from monitors. In error_cg the kind of an injected error comes from the
// sequence; the VSYNC clock, the overflow and "pixel pending" are measured.
// Every ignored or missing bin states why it cannot occur.

`uvm_analysis_imp_decl(_word)
`uvm_analysis_imp_decl(_frame)
`uvm_analysis_imp_decl(_gap)
`uvm_analysis_imp_decl(_change)
`uvm_analysis_imp_decl(_calc)
`uvm_analysis_imp_decl(_reset)

typedef enum int { V_HOT, V_DEAD, V_LEFT, V_RIGHT, V_NONE, V_RAMP } verdict_e;
typedef enum int { P_FIRST, P_MID, P_LAST, P_SPLIT } pos_e;
typedef enum int { Y_BELOW, Y_AT_LO, Y_INSIDE, Y_AT_HI, Y_ABOVE } luma_e;
typedef enum int { A_UP, A_DOWN, A_HOLD, A_ZERO, A_TOP, A_BOTTOM } action_e;

class spu_coverage extends uvm_component;
  `uvm_component_utils(spu_coverage)
  spu_ctx ctx;
  uvm_analysis_imp_word   #(tagged_t, spu_coverage) imp_word;
  uvm_analysis_imp_frame  #(tagged_stats_t, spu_coverage) imp_frame;
  uvm_analysis_imp_calc   #(calc_ev_t, spu_coverage) imp_calc;
  uvm_analysis_imp_reset  #(int, spu_coverage)      imp_reset;
  uvm_analysis_imp_gap    #(gap_t, spu_coverage)    imp_gap;
  uvm_analysis_imp_change #(int, spu_coverage)      imp_change;
  bit in_valid;                    // OTU gap measurement, cleared by every reset
  local bit [63:0] in_cyc;
  int max_px = 70000;             // per frame, keeps the 1020 x 1020 frames fast

  covergroup input_format_cg with function sample(static_t s);
    option.per_instance = 1;
    cp_src:  coverpoint s.ov   { bins direct = {0}; bins otu = {1}; }
    cp_fmt:  coverpoint s.gray { bins rgb565 = {0}; bins gray8 = {1}; }
    cp_lsb:  coverpoint s.lsb  { bins msb_first = {0}; bins lsb_first = {1}; }
    cp_hpol: coverpoint s.hp   { bins b[] = {0, 1}; }
    cp_vpol: coverpoint s.vp   { bins b[] = {0, 1}; }
    cp_direct_all: coverpoint {s.gray, s.lsb, s.hp, s.vp} iff (!s.ov) { bins b[] = {[0:15]}; }
  endgroup

  covergroup input_gap_cg with function sample(int pos, int len);
    option.per_instance = 1;
    cp_pos: coverpoint pos {
      bins nib1 = {GP_NIB1}; bins nib2 = {GP_NIB2}; bins nib3 = {GP_NIB3};
      bins pixel = {GP_PIXEL}; bins row = {GP_ROW};
    }
    cp_len: coverpoint len iff (pos <= GP_ROW) {
      bins none = {0}; bins one = {1}; bins some = {[2:7]}; bins many = {[8:$]};
    }
    cp_vsync: coverpoint len iff (pos == GP_VSYNC) {
      bins one = {1}; bins some = {[2:7]}; bins many = {[8:$]};
    }
    x_pos_len: cross cp_pos, cp_len;
  endgroup

  covergroup frame_size_cg with function sample(int w, int h);
    option.per_instance = 1;
    cp_w: coverpoint w {
      bins min = {4}; bins small_ = {[8:156]}; bins std = {160}; bins large_ = {[164:1016]}; bins max = {1020};
    }
    cp_h: coverpoint h {
      bins min = {4}; bins small_ = {[8:156]}; bins std = {160}; bins large_ = {[164:1016]}; bins max = {1020};
    }
    cp_corner: coverpoint {w == 1020, h == 1020} iff (w inside {4, 1020} && h inside {4, 1020}) {
      bins b[] = {[0:3]};
    }
  endgroup

  covergroup split_cg with function sample(bit en, int code, int w);
    option.per_instance = 1;
    cp_en: coverpoint en { bins off = {0}; bins on = {1}; }
    cp_code: coverpoint code {
      bins zero = {0}; bins one = {1}; bins low = {[2:39]}; bins std = {40};
      bins high = {[41:253]}; bins top1 = {254}; bins top = {255};
    }
    cp_rel: coverpoint (2 * code < w ? 0 : 2 * code == w ? 1 : 2) {
      bins inside_ = {0}; bins equal = {1}; bins beyond = {2};
    }
    x_en_rel: cross cp_en, cp_rel;
  endgroup

  covergroup stage_enable_cg with function sample(shadow_t s);
    option.per_instance = 1;
    cp_all: coverpoint {s.en_blc, s.en_dpc, s.en_wb, s.en_gam, s.en_shp, s.auto_ae} {
      bins b[] = {[0:63]};
    }
  endgroup

  covergroup blc_cg with function sample(int ch, int off, int diff);
    option.per_instance = 1;
    cp_off: coverpoint off { bins zero = {0}; bins mid = {[1:30]}; bins max = {31}; }
    cp_ch:  coverpoint ch  { bins r = {0}; bins g = {1}; bins b = {2}; }
    cp_res: coverpoint diff { bins clamped = {[-100:-1]}; bins exact = {0}; bins above = {[1:63]}; }
    x_ch_res: cross cp_ch, cp_res;
  endgroup

  covergroup dpc_cg with function sample(int ch, verdict_e v, pos_e pos, int diff, int th, bit odd);
    option.per_instance = 1;
    cp_ch: coverpoint ch { bins r = {0}; bins g = {1}; bins b = {2}; }
    cp_v:  coverpoint v {
      bins hot = {V_HOT}; bins dead = {V_DEAD}; bins left_only = {V_LEFT};
      bins right_only = {V_RIGHT}; bins none = {V_NONE}; bins ramp = {V_RAMP};
    }
    cp_pos: coverpoint pos {
      bins first = {P_FIRST}; bins mid = {P_MID}; bins last = {P_LAST}; bins after_split = {P_SPLIT};
    }
    cp_diff: coverpoint diff { bins below = {[-200:-1]}; bins equal = {0}; bins above = {[1:200]}; }
    cp_th:   coverpoint th   { bins zero = {0}; bins mid = {[1:30]}; bins max = {31}; }
    cp_sum:  coverpoint odd iff (v inside {V_HOT, V_DEAD}) { bins even = {0}; bins odd = {1}; }
    x_ch_v:  cross cp_ch, cp_v;
    x_v_pos: cross cp_v, cp_pos {
      // the first pixel has only a right and the last pixel only a left neighbour
      ignore_bins first_ = binsof(cp_pos.first) && !binsof(cp_v.right_only) && !binsof(cp_v.none);
      ignore_bins last_  = binsof(cp_pos.last)  && !binsof(cp_v.left_only) && !binsof(cp_v.none);
    }
  endgroup

  covergroup wb_gain_cg with function sample(int ch, int code, int res);
    option.per_instance = 1;
    cp_code: coverpoint code { bins b[] = {[0:15]}; }
    cp_ch:   coverpoint ch   { bins r = {0}; bins g = {1}; bins b = {2}; }
    cp_res:  coverpoint res  { bins normal = {0}; bins at_limit = {1}; bins saturated = {2}; }
    x_all: cross cp_ch, cp_code, cp_res {
      // Found by trying all input values with spec wb 5.3: these sums never reach, or never
      // exactly meet, the channel maximum.
      ignore_bins low = binsof(cp_code) intersect {[0:3]} && !binsof(cp_res.normal);
      ignore_bins one = binsof(cp_code) intersect {4} && binsof(cp_res.saturated);
      ignore_bins exact = binsof(cp_code) intersect {8, 10, 11, 13} && binsof(cp_res.at_limit);
      ignore_bins exact_rb = binsof(cp_code) intersect {12, 15} && binsof(cp_res.at_limit)
                             && (binsof(cp_ch.r) || binsof(cp_ch.b));
    }
  endgroup

  covergroup ae_offset_cg with function sample(int delta, bit auto_ae, int raw_code);
    option.per_instance = 1;
    cp_delta: coverpoint delta { bins b[] = {[-8:7]}; }
    cp_auto:  coverpoint auto_ae { bins off = {0}; bins on = {1}; }
    cp_eff:   coverpoint raw_code iff (auto_ae) {
      bins raised = {[-8:0]}; bins normal = {[1:15]}; bins lowered = {[16:22]};
    }
    x_delta_auto: cross cp_delta, cp_auto;
  endgroup

  covergroup stats_cg with function sample(int n, int hi, int lo, int mean);
    option.per_instance = 1;
    cp_n: coverpoint n {
      bins zero = {0}; bins few = {[1:3]}; bins four = {4}; bins mid = {[5:4799]};
      bins std = {4800}; bins max = {260100};
    }
    cp_hi:   coverpoint hi   { bins zero = {0}; bins mid = {[1:254]}; bins full = {255}; }
    cp_lo:   coverpoint lo   { bins zero = {0}; bins mid = {[1:254]}; bins full = {255}; }
    // all but 8192 dark or all but 131072 bright: differs from full scale only in upper bits
    cp_near: coverpoint {hi, lo} iff (n == 260100) { bins dark = {{32'd8, 32'd247}}; bins bright = {{32'd126, 32'd0}}; }
    cp_mean: coverpoint mean { bins zero = {0}; bins mid = {[1:254]}; bins full = {255}; }
    // 1020 x 1020: a uniform frame gives code 255 without a division, only mixed frames use
    // the upper bits of the clip counters (code 128 and more means over 130000 samples)
    cp_max:  coverpoint {hi == 255, lo == 255, hi >= 32 && lo >= 32, hi >= 160, lo >= 160} iff (n == 260100) {
      bins all_bright = {5'b10010}; bins all_dark = {5'b01001};
      bins half = {5'b00100}; bins mostly_bright = {5'b00110}; bins mostly_dark = {5'b00101};
    }
    cp_any:  coverpoint (n != 0) { bins empty = {0}; bins some = {1}; }
    x_all: cross cp_any, cp_hi, cp_lo {
      // no samples gives zero for every value (spec 3A 5.5)
      ignore_bins empty_hi = binsof(cp_any.empty) && !binsof(cp_hi.zero);
      ignore_bins empty_lo = binsof(cp_any.empty) && !binsof(cp_lo.zero);
      // code 255 needs at least 255/256 of the samples, so both cannot be 255
      ignore_bins both = binsof(cp_hi.full) && binsof(cp_lo.full);
    }
  endgroup

  covergroup ae_step_cg with function sample(luma_e rel, action_e act, int tgt, bit has_n);
    option.per_instance = 1;
    cp_rel: coverpoint rel iff (has_n && tgt != 2) {
      bins below = {Y_BELOW}; bins at_lo = {Y_AT_LO}; bins inside_ = {Y_INSIDE};
      bins at_hi = {Y_AT_HI}; bins above = {Y_ABOVE};
    }
    cp_act: coverpoint act {
      bins up = {A_UP}; bins down = {A_DOWN}; bins hold = {A_HOLD}; bins zero = {A_ZERO};
      bins top = {A_TOP}; bins bottom = {A_BOTTOM};
    }
    cp_tgt: coverpoint tgt { bins normal = {0}; bins equal = {1}; bins inverted = {2}; }
    x_rel_act: cross cp_rel, cp_act {
      // spec 3A 5.7: only below can step up, only above can step down, the rest holds
      ignore_bins up_ = (binsof(cp_act.up) || binsof(cp_act.top)) && !binsof(cp_rel.below);
      ignore_bins dn_ = (binsof(cp_act.down) || binsof(cp_act.bottom)) && !binsof(cp_rel.above);
      ignore_bins ho_ = binsof(cp_act.hold) && (binsof(cp_rel.below) || binsof(cp_rel.above));
    }
  endgroup

  covergroup gamma_cg with function sample(int sel, int ch, int v);
    option.per_instance = 1;
    cp_sel: coverpoint sel { bins b[] = {[0:3]}; }
    cp_g:   coverpoint v iff (ch == 1) { bins b[] = {[0:63]}; }
    // R and B are 5 bits wide: {r[4:0], r[4]} gives 32 different table inputs
    cp_r:   coverpoint (v >> 1) iff (ch == 0) { bins b[] = {[0:31]}; }
    cp_b:   coverpoint (v >> 1) iff (ch == 2) { bins b[] = {[0:31]}; }
    x_g: cross cp_sel, cp_g;
    x_r: cross cp_sel, cp_r;
    x_b: cross cp_sel, cp_b;
  endgroup

  covergroup sharpen_cg with function sample(int mode, int k, int cor, int hp, int mag, int th,
                                             int clamp, bit filtered);
    option.per_instance = 1;
    cp_mode: coverpoint mode { bins b[] = {[0:3]}; }
    cp_k:    coverpoint k    iff (mode == 0 && filtered) { bins b[] = {[0:3]}; }
    cp_cor:  coverpoint cor  iff (mode == 0 && filtered) { bins b[] = {[0:3]}; }
    cp_sign: coverpoint hp   iff (mode == 0 && filtered) {
      bins neg = {[-126:-1]}; bins zero = {0}; bins pos = {[1:126]};
    }
    cp_th:   coverpoint (mag < th ? 0 : mag == th ? 1 : 2) iff (mode == 0 && filtered) {
      bins below = {0}; bins equal = {1}; bins above = {2};
    }
    cp_out:  coverpoint clamp iff (mode == 0 && filtered) {
      bins low = {-1}; bins normal = {0}; bins high = {1};
    }
    x_k_cor_sign: cross cp_k, cp_cor, cp_sign;
  endgroup

  covergroup sharpen_pos_cg with function sample(pos_e pos, int run, int mode);
    option.per_instance = 1;
    cp_pos: coverpoint pos {
      bins first = {P_FIRST}; bins mid = {P_MID}; bins last = {P_LAST}; bins after_split = {P_SPLIT};
    }
    // A run of one pixel cannot occur in the complete SPU: the split column is 2 * SPLIT_X
    // and the width a multiple of 4, so the processed part of a row is always even.
    cp_run:  coverpoint run { bins two = {2}; bins more = {[3:1020]}; }
    cp_mode: coverpoint mode { bins b[] = {[0:3]}; }
    x_pos_mode: cross cp_pos, cp_mode;
  endgroup

  covergroup handshake_cg with function sample(int stall, int pos);
    option.per_instance = 1;
    cp_stall: coverpoint stall {
      bins none = {0}; bins one = {1}; bins some = {[2:7]}; bins many = {[8:63]}; bins long_ = {[64:$]};
    }
    cp_pos: coverpoint pos { bins sof = {0}; bins mid = {1}; bins eol = {2}; bins last = {3}; }
    x_stall_pos: cross cp_stall, cp_pos;
  endgroup

  covergroup overflow_cg with function sample(bit gray, int when_);
    option.per_instance = 1;
    cp_fmt:  coverpoint gray { bins rgb565 = {0}; bins gray8 = {1}; }
    cp_when: coverpoint when_ { bins early = {1}; bins just = {2}; bins late = {3}; }
    x_all: cross cp_fmt, cp_when;
  endgroup

  covergroup config_change_cg with function sample(int moment, int grp);
    option.per_instance = 1;
    cp_moment: coverpoint moment {
      bins at_start = {C_BEFORE}; bins same_edge = {C_SAME}; bins waiting = {C_WAIT};
      bins mid = {C_MID}; bins between = {C_BETWEEN};
    }
    cp_grp: coverpoint grp {
      bins blc = {G_BLC}; bins wb = {G_WB}; bins gamma = {G_GAM}; bins sharp = {G_SHP}; bins ae = {G_AE};
    }
    x_all: cross cp_moment, cp_grp {
      // gamma spec 3 and sharpen spec 3: the settings must be ready when SOF becomes valid and
      // stay until it is accepted, so a change during the wait is illegal stimulus
      ignore_bins illegal_ = binsof(cp_moment.waiting) && (binsof(cp_grp.gamma) || binsof(cp_grp.sharp));
    }
  endgroup

  // gap < 0 or delay < 0 means that only the other value is sampled
  // wb_sof: clocks from C0 to the next SOF at the white-balance input with auto AE on
  covergroup frame_gap_cg with function sample(int gap, bit auto_ae, int delay, int wb_sof = -1);
    option.per_instance = 1;
    cp_gap:   coverpoint gap { bins min = {96}; bins near_ = {[97:127]}; bins far_ = {[128:$]}; }
    cp_auto:  coverpoint auto_ae iff (gap >= 0) { bins off = {0}; bins on = {1}; }
    cp_wb_sof: coverpoint wb_sof { bins earliest = {56}; }
    cp_delay: coverpoint delay { bins min = {2}; bins mid = {[3:7]}; bins max = {8}; }
    x_all: cross cp_gap, cp_auto;
  endgroup

  // clock > 0: HREF was seen active in that clock of a VSYNC pulse, nothing else is sampled
  covergroup error_cg with function sample(err_e e, bit pending, int clock);
    option.per_instance = 1;
    cp_clock: coverpoint clock { bins first = {1}; bins second = {2}; bins later = {[3:$]}; }
    cp_err: coverpoint e iff (clock == 0) {
      bins vsync = {E_VSYNC}; bins overlap = {E_OVERLAP}; bins pre = {E_PRE}; bins extra = {E_EXTRA};
      bins sof = {E_SOF}; bins eol = {E_EOL}; bins w0 = {E_W0}; bins h0 = {E_H0}; bins ovf = {E_OVERFLOW};
      bins held = {E_HELD};
    }
    cp_pend: coverpoint pending iff (clock == 0) { bins empty = {0}; bins waiting = {1}; }
    x_all: cross cp_err, cp_pend {
      // before the first frame and with a zero size the block is empty since its reset, and
      // a VSYNC that opens a frame comes after the previous frame has been drained
      ignore_bins empty_only = (binsof(cp_err.pre) || binsof(cp_err.w0) || binsof(cp_err.h0)
                                || binsof(cp_err.held))
                               && binsof(cp_pend.waiting);
      // an overflow exists only because an old pixel is waiting
      ignore_bins full_only = binsof(cp_err.ovf) && binsof(cp_pend.empty);
    }
  endgroup

  // release < 0: state at the assertion. Otherwise {VSYNC active, polarity} in the first clock
  // after the release, direct mode.
  covergroup reset_cg with function sample(int k, int release_);
    option.per_instance = 1;
    cp_state: coverpoint k {
      bins idle = {K_IDLE}; bins half_pixel = {K_HALF}; bins mid_row = {K_MID}; bins stalled = {K_STALL};
      bins wait_done = {K_WAIT_DONE}; bins calc = {K_CALC}; bins pulse = {K_PULSE};
    }
    cp_vsync: coverpoint release_ {
      bins idle_high = {0}; bins idle_low = {1}; bins active_high = {2}; bins active_low = {3};
    }
  endgroup

  // Forbidden events while 3A calculates (TP_020, spec 3A 5.8), clocks after C0
  covergroup calc_disturb_cg with function sample(int kind, int clocks);
    option.per_instance = 1;
    cp_kind: coverpoint kind { bins pulse = {D_PULSE}; bins pixel = {D_PIXEL}; bins sof = {D_SOF}; }
    cp_when: coverpoint clocks {
      bins c0 = {0}; bins c1 = {1}; bins mid = {[2:54]}; bins publish = {55}; bins handover = {56};
    }
    x_all: cross cp_kind, cp_when {
      ignore_bins self_ = binsof(cp_kind.pulse) && binsof(cp_when.c0);      // C0 is that pulse
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    imp_word   = new("imp_word", this);
    imp_frame  = new("imp_frame", this);
    imp_gap    = new("imp_gap", this);
    imp_change = new("imp_change", this);
    imp_calc   = new("imp_calc", this);
    imp_reset  = new("imp_reset", this);
    calc_disturb_cg = new();
    input_format_cg = new();  input_gap_cg = new();   frame_size_cg = new();  split_cg = new();
    stage_enable_cg = new();  blc_cg = new();         dpc_cg = new();         wb_gain_cg = new();
    ae_offset_cg = new();     stats_cg = new();       ae_step_cg = new();     gamma_cg = new();
    sharpen_cg = new();       sharpen_pos_cg = new(); handshake_cg = new();   overflow_cg = new();
    config_change_cg = new(); frame_gap_cg = new();   error_cg = new();
    reset_cg = new();
  endfunction

  static function int chan(bit [18:0] w, int ch);
    return ch == 0 ? int'(w[15:11]) : ch == 1 ? int'(w[10:5]) : int'(w[4:0]);
  endfunction

  function void write_word(tagged_t t);
    spu_frame   fr  = ctx.scn.frames[t.frame];
    spu_segment seg = ctx.scn.segs[fr.seg];
    bit [18:0]  w   = t.beat.word;
    bit first_px = t.x == 0 && t.y == 0;
    bit detail   = t.px - fr.base < max_px;
    case (t.link)
      L_IN: if (first_px && seg.st.ov && in_valid)
              frame_gap_cg.sample(int'(t.beat.cyc - in_cyc), fr.sh.auto_ae, -1);
      L_UNP: begin
        if (first_px) begin
          input_format_cg.sample(seg.st);
          split_cg.sample(fr.sh.split_en, fr.sh.split_x, seg.w);
          stage_enable_cg.sample(fr.sh);
        end
        if (detail) blc_dpc(t, fr, seg, w);
        // Seventh pixel behind the blocked output: measured clocks from its store to its
        // delivery. Spec unpack 5.4 allows 4 (RGB565) or 2 (Gray8).
        if (ctx.cfg_knobs != null && ctx.cfg_knobs.sink == S_OVERFLOW
            && t.px == ctx.cfg_knobs.hold_at + 6) begin
          int k = int'(t.beat.stall) + 1;
          int limit = seg.st.gray ? 2 : 4;
          if (k != int'(ctx.cfg_knobs.ovf_k))
            `uvm_error("ENV", $sformatf("overflow test resumed after %0d clocks, wanted %0d", k, ctx.cfg_knobs.ovf_k))
          overflow_cg.sample(seg.st.gray, k - limit + 2);
        end
      end
      L_BLC: begin
        if (first_px)
          for (int c = 0; c < 3; c++)
            ae_offset_cg.sample(fr.prev, fr.sh.auto_ae, code_of(fr, c) + fr.prev);
        if (detail && fr.sh.en_wb && !w[17]) gain(fr, w);
      end
      L_WB: if (detail && fr.sh.en_gam && !w[17])
              for (int c = 0; c < 3; c++) begin
                int v = chan(w, c);
                gamma_cg.sample(fr.sh.gsel, c, c == 1 ? v : (v << 1) | (v >> 4));
              end
      L_GAM: if (detail) sharp(t, fr, seg, w);
      L_SHP: begin
        bit last_px = t.px == fr.last_px() - 1;
        if (last_px) frame_size_cg.sample(seg.w, seg.h);
        handshake_cg.sample(t.beat.stall, last_px ? 3 : w[18] ? 2 : w[16] ? 0 : 1);
      end
      default: ;
    endcase
    if (t.link == L_IN) begin in_cyc = t.beat.cyc; in_valid = 1; end
  endfunction

  static function int code_of(spu_frame fr, int c);
    return c == 0 ? int'(fr.sh.gr) : c == 1 ? int'(fr.sh.gg) : int'(fr.sh.gb);
  endfunction

  // ---- BLC and DPC, recomputed only to classify ----
  local int dl[3], dc[3];          // left and centre after black level
  function void blc_dpc(tagged_t t, spu_frame fr, spu_segment seg, bit [18:0] w);
    int raw_cols = fr.sh.split_en ? 2 * int'(fr.sh.split_x) : 0;
    for (int c = 0; c < 3; c++) begin
      int s = chan(w, c);
      int f = (c == 1) ? 2 : 1;
      int th = f * int'(fr.sh.dth);
      if (fr.sh.en_blc && !w[17]) begin
        blc_cg.sample(c, fr.sh.blc, s - f * int'(fr.sh.blc));
        s = (s > f * int'(fr.sh.blc)) ? s - f * int'(fr.sh.blc) : 0;
      end
      if (fr.sh.en_dpc) begin
        // the centre is the pixel before this one
        if (t.x > 0 && t.x - 1 >= raw_cols) begin
          int xc = t.x - 1;
          bit has_l = xc > 0;
          int a = has_l ? side(dc[c], dl[c], th) : 0;
          int b = side(dc[c], s, th);
          int m = has_l ? dl[c] : s;
          pos_e p = !has_l ? P_FIRST : (xc == raw_cols) ? P_SPLIT : P_MID;
          dpc_cg.sample(c, verdict(a, b), p, abs_(dc[c] - m) - th, fr.sh.dth, (dl[c] + s) % 2);
        end
        if (w[18] && t.x >= raw_cols)   // the last pixel has no right neighbour
          dpc_cg.sample(c, verdict(side(s, dc[c], th), 0), P_LAST, abs_(s - dc[c]) - th, fr.sh.dth, 0);
      end
      dl[c] = dc[c];
      dc[c] = s;
    end
  endfunction
  static function int abs_(int v); return v < 0 ? -v : v; endfunction
  static function int side(int c, int n, int th);
    return (c > n + th) ? 1 : (c + th < n) ? -1 : 0;
  endfunction
  static function verdict_e verdict(int a, int b);
    if (a == 1 && b == 1)   return V_HOT;
    if (a == -1 && b == -1) return V_DEAD;
    if (a != 0 && b != 0)   return V_RAMP;
    return a != 0 ? V_LEFT : b != 0 ? V_RIGHT : V_NONE;
  endfunction

  function void gain(spu_frame fr, bit [18:0] w);
    for (int c = 0; c < 3; c++) begin
      int k = code_of(fr, c);
      int x = chan(w, c);
      int top = (c == 1) ? 63 : 31;
      int s;
      if (fr.sh.auto_ae) begin
        k += fr.prev;
        k = k < 1 ? 1 : k > 15 ? 15 : k;
      end
      s = (k & 8 ? 2 * x : 0) + (k & 4 ? x : 0) + (k & 2 ? x / 2 : 0) + (k & 1 ? x / 4 : 0);
      wb_gain_cg.sample(c, k, s < top ? 0 : s == top ? 1 : 2);
    end
  endfunction

  // ---- sharpening window ----
  local bit [18:0] sl, sc;
  function void sharp(tagged_t t, spu_frame fr, spu_segment seg, bit [18:0] w);
    int raw_cols = fr.sh.split_en ? 2 * int'(fr.sh.split_x) : 0;
    if (fr.sh.en_shp) begin
      if (t.x > 0 && t.x - 1 >= raw_cols) one_centre(t.x - 1, sl, sc, w, fr, seg, raw_cols);
      if (w[18] && t.x >= raw_cols)       one_centre(t.x, sc, w, 0, fr, seg, raw_cols);
    end
    sl = sc;
    sc = w;
  endfunction
  function void one_centre(int x, bit [18:0] l, bit [18:0] c, bit [18:0] r, spu_frame fr,
                           spu_segment seg, int raw_cols);
    bit filtered = x > raw_cols && !c[18];
    static int ths[4] = '{0, 1, 2, 4};
    pos_e p = c[18] ? P_LAST : (x == 0) ? P_FIRST : (x == raw_cols) ? P_SPLIT : P_MID;
    sharpen_pos_cg.sample(p, seg.w - raw_cols, fr.sh.fx);
    for (int i = 0; i < 3; i++) begin
      int cc = chan(c, i);
      int top = (i == 1) ? 63 : 31;
      int hp = 2 * cc - chan(l, i) - chan(r, i);
      int th = ths[fr.sh.cor];
      int h  = abs_(hp) < th ? 0 : hp;
      int s  = cc + (fr.sh.k == 0 ? 0 : fr.sh.k == 1 ? h >>> 2 : fr.sh.k == 2 ? h >>> 1 : h);
      sharpen_cg.sample(fr.sh.fx, fr.sh.k, fr.sh.cor, hp, abs_(hp), th, s < 0 ? -1 : s > top ? 1 : 0, filtered);
    end
  endfunction

  function void write_calc(calc_ev_t e);
    if (e.kind == D_DELAY)       frame_gap_cg.sample(-1, 0, e.clocks);
    else if (e.kind == D_AT_C56) frame_gap_cg.sample(-1, 0, -1, e.clocks);
    else                   calc_disturb_cg.sample(e.kind, e.clocks);
  endfunction
  function void write_reset(int k); reset_cg.sample(k, -1); endfunction

  function void write_frame(tagged_stats_t t);
    spu_frame fr = ctx.scn.frames[t.frame];
    int lo = fr.sh.lo, hi = fr.sh.hi, y = t.got.mean;
    int delta = int'($signed(t.got.delta));
    luma_e rel;
    action_e act;
    if (!fr.check_stats) return;
    stats_cg.sample(fr.n, t.got.chi, t.got.clo, t.got.mean);     // N is not visible at the ports
    rel = y < lo ? Y_BELOW : y > hi ? Y_ABOVE : y == lo ? Y_AT_LO : y == hi ? Y_AT_HI : Y_INSIDE;
    if (!fr.sh.auto_ae)                 act = A_ZERO;
    else if (delta > fr.prev)        act = A_UP;
    else if (delta < fr.prev)        act = A_DOWN;
    else if (fr.n == 0 || lo > hi)      act = A_HOLD;
    else if (rel == Y_BELOW)            act = A_TOP;
    else if (rel == Y_ABOVE)            act = A_BOTTOM;
    else                                act = A_HOLD;
    ae_step_cg.sample(rel, act, lo == hi ? 1 : lo > hi ? 2 : 0, fr.n != 0);
  endfunction

  function void write_gap(gap_t g);
    if (g.pos == GP_RELEASE)       reset_cg.sample(-1, g.len);
    else if (g.pos == GP_OVERLAP)  error_cg.sample(E_OVERLAP, 0, g.len);
    else if (g.pos == GP_OVERFLOW) begin
      // after another injected error the block ignores the pins, that is no overflow
      if (!ctx.err_injected) error_cg.sample(E_OVERFLOW, 1, 0);
    end
    else if (g.pos == GP_FRAME) frame_gap_cg.sample(g.len, ctx.scn.frames[ctx.started - 1].sh.auto_ae, -1);
    else                   input_gap_cg.sample(g.pos, g.len);
  endfunction

  function void write_change(int c); config_change_cg.sample(c / 16, c % 16); endfunction
endclass
