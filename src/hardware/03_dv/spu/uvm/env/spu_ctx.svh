// State shared by the agents, the scoreboard and the sequences. No checks live here.

// Follows the direct pins like the unpack spec 3.1: counts nibbles of complete pixels.
class spu_pin_tracker;
  int unsigned phase;
  int          completed;         // absolute pixel number
  bit          last_nibble;       // a pixel was completed at this edge
  function void step(virtual spu_direct_if vif, static_t st);
    bit h = (vif.href ^ st.hp) === 1'b1;
    bit v = (vif.vsync ^ st.vp) === 1'b1;
    last_nibble = 0;
    if (v) phase = 0;
    else if (h) begin
      if (phase == (st.gray ? 1 : 3)) begin
        phase = 0; completed++; last_nibble = 1;
      end else phase++;
    end
  endfunction
  function void restart(int px); phase = 0; completed = px; last_nibble = 0; endfunction
endclass

class spu_ctx extends uvm_object;
  `uvm_object_utils(spu_ctx)
  spu_scenario scn;
  virtual spu_cfg_if vif_cfg;

  // progress, in absolute pixel or frame numbers
  int          ptr[NLINK];        // next pixel expected on each link (written by the scoreboard)
  int          open_to;           // pixels below this number may appear
  int          started, finished; // frames
  int          stat_frame;        // next frame that may publish measurements
  int unsigned last_in_cyc, last_out_cyc;
  int unsigned resets;
  int unsigned stats_seen;

  // rendezvous between the drivers
  spu_frame    cfg_frame;         // frame whose settings have to be applied now
  spu_knobs    cfg_knobs;
  spu_knobs    cfg_prev_knobs;    // knobs of the frame before, for a held boundary
  event        frame_start;
  bit [NGROUP-1:0] latched;       // groups taken over by the current frame
  bit          release_sink;
  bit          vsync_in_reset;    // direct driver: hold VSYNC active while rst_n is low
  longint      t0 = '1;           // origin of the clock-by-clock tables, -1 = not set
  int unsigned t0_of[int];        // the same, kept per frame
  bit          err_injected;
  bit          err_pending;       // unpack output was occupied when the error was injected

  function new(string name = "spu_ctx"); super.new(name); endfunction

  function int unsigned cyc(); return vif_cfg.cyc; endfunction

  // Called while rst_n is low. Everything before next_px is abandoned.
  function void restart(int next_px);
    foreach (ptr[i]) ptr[i] = next_px;
    open_to = next_px;
    latched = '1;
    release_sink = 0;
    err_injected = 0;
    t0 = -1;
    resets++;
  endfunction

  function void start_frame(spu_frame fr, spu_knobs kn);
    cfg_prev_knobs = cfg_knobs;
    cfg_frame = fr;
    cfg_knobs = kn;
    latched   = '0;
    -> frame_start;
  endfunction
endclass
