// One test per testpoint. A test selects the timing (spu_dials) and adds checks of its own.
// The data comes from the function of the same name in gen/gen.py.

`define SPU_TEST(NAME, DIALS) \
  class NAME extends spu_base_test; \
    `uvm_component_utils(NAME) \
    function new(string name, uvm_component parent); super.new(name, parent); endfunction \
    virtual function spu_dials make_dials(); return DIALS::type_id::create("dials"); endfunction \
  endclass

`define SPU_DIALS(NAME) \
  class NAME extends spu_dials; \
    `uvm_object_utils(NAME) \
    function new(string name = `"NAME`"); super.new(name); endfunction \
    virtual function void draw(spu_scenario scn, spu_segment seg, spu_frame fr, spu_knobs kn); \
      super.draw(scn, seg, fr, kn);

`define SPU_DIALS_END \
    endfunction \
  endclass

// ---- timing policies ----
// Continuous input and an output that is always ready.
`SPU_DIALS(spu_calm_dials)
  calm(kn);
`SPU_DIALS_END

// Long gaps at every position of the direct stream (TP_006).
`SPU_DIALS(spu_gap_dials)
  kn.nib_gap_pct = 30; kn.px_gap_pct = 40; kn.row_gap_pct = 70;
`SPU_DIALS_END

// Source and sink both irregular (TP_007).
`SPU_DIALS(spu_otu_dials)
  kn.px_gap_pct = pick(0, 20, 60);
  kn.sink = $urandom_range(1) ? S_BITS : S_STALL;
`SPU_DIALS_END

// The unselected input toggles or is X (TP_008).
`SPU_DIALS(spu_unsel_dials)
  kn.unsel = (fr.index % 3 == 2) ? U_TOGGLE : U_X;
`SPU_DIALS_END

// Large frames: few stalls, otherwise the run takes too long.
`SPU_DIALS(spu_fast_dials)
  kn.nib_gap_pct = 0; kn.px_gap_pct = 1; kn.row_gap_pct = 10;
  kn.sink = S_BITS; kn.ready_pct = 90;
`SPU_DIALS_END

// Every frame_done delay from 2 to 8 in turn (TP_020).
`SPU_DIALS(spu_done_dials)
  kn.done_delay = 2 + fr.index % 7;
`SPU_DIALS_END

// Long stalls, most often on SOF, EOL and the last pixel (TP_031).
`SPU_DIALS(spu_stall_dials)
  kn.sink = S_STALL; kn.long_stalls = 1; kn.stall_pct = 15;
`SPU_DIALS_END

// The sink blocks until seven pixels fill the pipeline and resumes k clocks after the unpack
// register was filled. Spec unpack 5.4: RGB565 must be taken at clock 4, Gray8 at clock 2.
`SPU_DIALS(spu_overflow_dials)
  calm(kn);
  kn.wiggle = 0; kn.same_edge = '0;
  if (fr.hint > 0) begin
    kn.sink = S_OVERFLOW;
    kn.hold_at = fr.base + fr.at - 7;
    kn.ovf_k = (seg.st.gray ? 0 : 2) + fr.hint;
  end
`SPU_DIALS_END

// Continuous direct video, sink at the rate of opu_stream_pack, smallest frame gap (TP_033).
`SPU_DIALS(spu_opu_dials)
  calm(kn);
  kn.sink = S_OPU; kn.strict = 1; kn.frame_gap = 96;
`SPU_DIALS_END

// The next frame does not wait for the measurements, only for the gap (TP_035).
`SPU_DIALS(spu_strict_dials)
  calm(kn);
  kn.sink = $urandom_range(1) ? S_ALWAYS : S_OPU;
  kn.strict = 1;
  if ($urandom_range(1)) kn.frame_gap = 96;
  // Seven clocks to the last output, 8 to C0, 56 to C56, and white balance takes a word three
  // clocks after the OTU input: 7 + 8 + 56 - 3 = 68. Shorter than the 96 clocks of unpack 5.7,
  // which are a rule for the camera pins; inside the SPU 3A 5.8 allows C56.
  if (fr.index + 1 < scn.frames.size() && scn.frames[fr.index + 1].hint == H_AT_C56) begin
    kn.sink = S_ALWAYS; kn.done_delay = 8;
  end
  if (fr.hint == H_AT_C56) begin
    kn.sink = S_ALWAYS; kn.done_delay = 8; kn.lead = 2; kn.frame_gap = 68;
  end
`SPU_DIALS_END

// Settings change at every moment the specs allow (TP_022, TP_030).
`SPU_DIALS(spu_wiggle_dials)
  kn.wiggle = 1;
  kn.same_edge = $urandom_range(3) ? '1 : NGROUP'($urandom);
`SPU_DIALS_END

// Error frames: the source itself stays regular so the injected error is the only one.
`SPU_DIALS(spu_error_dials)
  if (fr.kind == F_ERROR) begin
    kn.nib_gap_pct = 0; kn.px_gap_pct = 0; kn.row_gap_pct = 0;
    if (fr.hint == 3) begin
      kn.sink = S_OVERFLOW;
      kn.hold_at = fr.base + fr.at - 7;
      kn.ovf_k = seg.st.gray ? 3 : 5;
    end
  end
`SPU_DIALS_END

// A second frame_done, or a whole new frame, while 3A calculates (spec 3A 5.8).
`SPU_DIALS(spu_disturb_dials)
  calm(kn);
  if (fr.hint == H_DOUBLE_DONE) begin
    int at = 6;
    kn.done_width = $urandom_range(3, 1);        // a wide pulse is active again at C1, C2
    repeat ($urandom_range(3, 1)) begin          // clocks after C0, in rising order
      at += $urandom_range(13);
      kn.extra_done.push_back(at);               // at most 51
      at += 3;
    end
    randcase
      1: kn.extra_done = '{55};
      1: kn.extra_done = '{56};
      2: ;
    endcase
  end
  if (fr.hint == H_EARLY_NEXT) kn.done_delay = 8;
  if (fr.hint == H_LOST) begin
    // Last input to C0: 7 clocks pipeline + 8. SOF reaches 3A four clocks after its input.
    int k;
    randcase 1: k = 0; 1: k = 1; 3: k = $urandom_range(54, 2); 1: k = 55; 1: k = 56; endcase
    // 3A takes the switch at C0 and not at the SOF it missed, so the settings stay still
    kn.wiggle = 0; kn.same_edge = '0;
    kn.strict = 1;
    kn.lead = 2;
    kn.frame_gap = 7 + 8 - 4 + k;
  end
`SPU_DIALS_END

// ---- tests without extra checks ----
`SPU_TEST(spu_smoke_test, spu_calm_dials) // TP_001
`SPU_TEST(spu_spec_examples_test, spu_dials) // TP_003
`SPU_TEST(spu_default_config_test, spu_dials) // TP_004
`SPU_TEST(spu_direct_format_test, spu_dials) // TP_005
`SPU_TEST(spu_direct_gaps_test, spu_gap_dials) // TP_006
`SPU_TEST(spu_otu_input_test, spu_otu_dials) // TP_007
`SPU_TEST(spu_unselected_input_test, spu_unsel_dials) // TP_008
`SPU_TEST(spu_frame_size_test, spu_fast_dials) // TP_009
`SPU_TEST(spu_frame_size_max_test, spu_calm_dials) // TP_009, 1020 x 1020
`SPU_TEST(spu_stats_max_test, spu_calm_dials) // TP_009, TP_019, 1020 x 1020
`SPU_TEST(spu_reset_vsync_test, spu_dials) // TP_002, TP_037
`SPU_TEST(spu_split_test, spu_dials) // TP_010
`SPU_TEST(spu_blc_test, spu_dials) // TP_012
`SPU_TEST(spu_dpc_threshold_test, spu_dials) // TP_013
`SPU_TEST(spu_dpc_edge_test, spu_dials) // TP_014
`SPU_TEST(spu_dpc_split_test, spu_dials) // TP_015
`SPU_TEST(spu_wb_gain_test, spu_dials) // TP_016
`SPU_TEST(spu_wb_ae_offset_test, spu_calm_dials) // TP_017
`SPU_TEST(spu_stats_values_test, spu_dials) // TP_018
`SPU_TEST(spu_stats_boundary_test, spu_fast_dials) // TP_019
`SPU_TEST(spu_stats_timing_test, spu_done_dials) // TP_020
`SPU_TEST(spu_ae_loop_test, spu_dials) // TP_021
`SPU_TEST(spu_ae_target_test, spu_wiggle_dials) // TP_022
`SPU_TEST(spu_done_no_video_test, spu_dials) // TP_023
`SPU_TEST(spu_gamma_test, spu_fast_dials) // TP_024
`SPU_TEST(spu_sharpen_test, spu_dials) // TP_026
`SPU_TEST(spu_fx_test, spu_dials) // TP_027
`SPU_TEST(spu_sharpen_edge_test, spu_dials) // TP_028
`SPU_TEST(spu_enable_test, spu_dials) // TP_029
`SPU_TEST(spu_config_frame_test, spu_wiggle_dials) // TP_030
`SPU_TEST(spu_backpressure_test, spu_stall_dials) // TP_031
`SPU_TEST(spu_direct_overflow_test, spu_overflow_dials) // TP_032
`SPU_TEST(spu_opu_rate_test, spu_opu_dials) // TP_033
`SPU_TEST(spu_frame_gap_test, spu_strict_dials) // TP_035
`SPU_TEST(spu_protocol_error_test, spu_error_dials) // TP_036
`SPU_TEST(spu_reset_traffic_test, spu_dials) // TP_037
`SPU_TEST(spu_random_test, spu_dials) // TP_039, TP_040

// ---- TP_002 ----
class spu_reset_state_test extends spu_base_test;
  `uvm_component_utils(spu_reset_state_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void quiet(string when_);
    logic [54:0] o = {env.vif_link[L_SHP].tvalid, env.vif_link[L_IN].tready, env.vif_stats.stats_done,
                      env.vif_stats.ae_mean, env.vif_stats.clip_hi, env.vif_stats.clip_lo,
                      env.vif_stats.awb_r, env.vif_stats.awb_g, env.vif_stats.awb_b, env.vif_stats.ae_delta};
    if (env.vif_cfg.rst_n && env.vif_cfg.st.ov) o[53] = 1'b0;   // ready may rise after reset
    if (o !== '0) `uvm_error("RESET", $sformatf("outputs %014x instead of 0 %s", o, when_))
  endfunction

  // Power-on: rst_n is low from time 0 and every input changes at random.
  task before_play();
    static_t st;
    for (int round = 0; round < 4; round++) begin
      st = '{ov: round[0], gray: round[1], hp: 0, vp: 0, lsb: 0, w_code: 1, h_code: 1};
      env.direct.drv.reset_noise = 1;
      env.otu.drv.reset_noise = 1;
      env.vif_cfg.rst_n <= 1'b0;
      repeat (40) begin
        @(posedge env.vif_cfg.clk);
        quiet("during reset");
        env.vif_cfg.st <= $urandom;
        env.vif_cfg.sh <= {$urandom, $urandom};
        env.vif_stats.frame_done <= $urandom;
      end
      env.direct.drv.reset_noise = 0;
      env.otu.drv.reset_noise = 0;
      env.vif_cfg.st <= st;
      env.vif_stats.frame_done <= 1'b0;
      repeat (3) @(posedge env.vif_cfg.clk);
      env.vif_cfg.rst_n <= 1'b1;
      repeat (200) begin
        @(posedge env.vif_cfg.clk);
        quiet("after reset without input");
      end
    end
  endtask
endclass

// ---- TP_020, TP_023: 3A must ignore pulses and frames that come while it calculates ----
class spu_calc_disturb_test extends spu_base_test;
  `uvm_component_utils(spu_calc_disturb_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function spu_dials make_dials(); return spu_disturb_dials::type_id::create("dials"); endfunction
  task before_play(); env.vif_cfg.break_rules = 1; endtask      // only here
endclass

// ---- TP_025: the curve and the output timing must not change the measurements ----
class spu_gamma_stats_test extends spu_base_test;
  `uvm_component_utils(spu_gamma_stats_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void check_phase(uvm_phase phase);
    int n = env.sb.got_stats.size() / 4;
    if (n == 0) `uvm_error("GAMMA_STATS", "nothing to compare")
    for (int i = n; i < env.sb.got_stats.size(); i++)
      if (env.sb.got_stats[i] !== env.sb.got_stats[i % n])
        `uvm_error("GAMMA_STATS", $sformatf("curve %0d picture %0d: %s, curve 0: %s", i / n, i % n,
                   env.sb.show(env.sb.got_stats[i]), env.sb.show(env.sb.got_stats[i % n])))
  endfunction
endclass

// ---- TP_034: the last pixel leaves without any further input ----
class spu_drain_vseq extends spu_play_vseq;
  `uvm_object_utils(spu_drain_vseq)
  function new(string name = "spu_drain_vseq"); super.new(name); endfunction
  virtual task frame_end(spu_frame fr, spu_knobs kn);
    // spu.md 5: seven clocks from the acceptance to the delivery, one frame per segment
    int unsigned d = ctx.last_out_cyc - ctx.last_in_cyc;
    if (d != 7) `uvm_error("DRAIN", $sformatf("last pixel left after %0d clocks, expected 7", d))
  endtask
endclass
class spu_drain_test extends spu_base_test;
  `uvm_component_utils(spu_drain_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function spu_dials make_dials(); return spu_calm_dials::type_id::create("dials"); endfunction
  virtual function spu_play_vseq make_vseq(); return spu_drain_vseq::type_id::create("vseq"); endfunction
endclass

// ---- TP_038 ----
class spu_latency_test extends spu_base_test;
  `uvm_component_utils(spu_latency_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function spu_dials make_dials(); return spu_calm_dials::type_id::create("dials"); endfunction
  task before_play(); env.lat.enable = 1; endtask
endclass
