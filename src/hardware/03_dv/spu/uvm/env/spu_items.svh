// Per-frame timing (spu_knobs) and the sequence items of the four active agents.

// Timing of one frame. The scenario fixes the data, this class fixes when things happen.
class spu_knobs extends uvm_object;
  `uvm_object_utils(spu_knobs)
  // input
  rand int unsigned lead;          // OTU: clocks from settings to SOF
  rand int unsigned vs_width;      // direct: VSYNC width
  rand int unsigned porch;         // direct: clocks from VSYNC to the first data
  rand int unsigned frame_gap;     // last data to next VSYNC / SOF, at least 96 (spec unpack 5.7)
  int               sched[int];    // OTU: pixel -> clock after ctx.t0 at which it is offered
  int               nib_gap[int];  // direct: pixel * 4 + nibble -> gap in front of it
  bit               strict;        // start the next frame after frame_gap without waiting for 3A
  int unsigned      nib_gap_pct;   // chance of a gap in front of a nibble
  int unsigned      px_gap_pct;    // chance of a gap between pixels (direct) or words (OTU)
  int unsigned      row_gap_pct;   // chance of a gap between rows
  unsel_e           unsel;         // activity on the input that is not selected
  // output
  sink_e            sink;
  int unsigned      ready_pct;     // S_BITS
  int unsigned      stall_pct;     // S_STALL
  bit               long_stalls;   // S_STALL: allow more than 64 clocks
  int               hold_at;       // S_HOLD, S_OVERFLOW: absolute output pixel
  bit               script[$];     // S_SCRIPT: ready at ctx.t0 + index, then 1
  int unsigned      ovf_k;         // S_OVERFLOW
  // frame end
  rand int unsigned done_delay;    // last output transfer to frame_done
  int unsigned      done_width = 1;
  int               extra_done[$]; // further pulses, in clocks after C0
  // settings
  bit               wiggle;        // change settings outside their sampling points
  bit [NGROUP-1:0]  same_edge;     // change the group at the very edge it is taken over
  bit               boundary;      // OVERLAP: make the next SOF wait at boundary_group
  group_e           boundary_group;
  bit               late;          // ... and give that group its value only during the wait

  constraint c_time {
    lead dist {[0:1] := 1, [2:20] :/ 2};
    vs_width dist {1 := 3, [2:7] :/ 3, [8:20] :/ 2};
    porch dist {0 := 1, [1:30] :/ 2};
    frame_gap dist {96 := 3, [97:127] :/ 2, [128:200] :/ 1};
    done_delay dist {2 := 2, [3:7] :/ 3, 8 := 2};
  }

  function new(string name = "spu_knobs"); super.new(name); endfunction

  // gap length with the bins of input_gap_cg
  static function int unsigned gap_len();
    randcase
      4: return 1;
      3: return $urandom_range(7, 2);
      1: return $urandom_range(40, 8);
    endcase
  endfunction
endclass

class spu_input_item extends uvm_sequence_item;
  `uvm_object_utils(spu_input_item)
  spu_segment seg;
  spu_frame   fr;
  spu_knobs   kn;
  function new(string name = "spu_input_item"); super.new(name); endfunction
endclass

class spu_sink_item extends uvm_sequence_item;
  `uvm_object_utils(spu_sink_item)
  spu_segment seg;
  spu_knobs   kn;
  function new(string name = "spu_sink_item"); super.new(name); endfunction
endclass

class spu_done_item extends uvm_sequence_item;
  `uvm_object_utils(spu_done_item)
  int unsigned at_cyc;            // clock number at which the DUT samples the pulse, 0 = now
  int unsigned width = 1;
  function new(string name = "spu_done_item"); super.new(name); endfunction
endclass

class spu_reset_item extends uvm_sequence_item;
  `uvm_object_utils(spu_reset_item)
  static_t     st;
  int unsigned clocks;
  int unsigned skew_ns;           // assert this long after the clock edge, release is synchronous
  int          next_px;           // first pixel expected after the reset
  bit          vsync_on;          // keep VSYNC active during and across the release
  function new(string name = "spu_reset_item"); super.new(name); endfunction
endclass
