// Interfaces of the SPU environment. Every signal is driven with a nonblocking assignment at
// the rising edge of clk and sampled at the next one, so there are no races with the DUT.

// Settings as they leave the cru shadow registers, plus the domain reset.
interface spu_cfg_if (input logic clk);
  import spu_types_pkg::*;
  logic    rst_n = 1'b0;
  static_t st    = '0;
  shadow_t sh    = '0;
  // Set only by spu_calc_disturb_test: the stimulus breaks the rules of spec 3A 5.8 on purpose
  // and the m_* checks in sva/ are off.
  bit      break_rules = 1'b0;
  // Clock number. Read at a rising edge it is the same for every reader.
  int unsigned cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;
endinterface

// Direct video pins.
interface spu_direct_if (input logic clk, input logic rst_n);
  logic [3:0] pix   = '0;
  logic       href  = 1'b0;
  logic       vsync = 1'b0;
endinterface

// One AXI4-Stream Video link: OTU source, the passive stage links and the final output.
interface spu_axis_if (input logic clk, input logic rst_n);
  logic [15:0] tdata;
  logic [1:0]  tuser;
  logic        tlast;
  logic        tvalid;
  logic        tready;
endinterface

// frame_done pulse and measurements.
interface spu_stats_if (input logic clk, input logic rst_n);
  logic              frame_done = 1'b0;
  logic              stats_done;
  logic [7:0]        ae_mean, clip_hi, clip_lo, awb_r, awb_g, awb_b;
  logic signed [3:0] ae_delta;
endinterface
