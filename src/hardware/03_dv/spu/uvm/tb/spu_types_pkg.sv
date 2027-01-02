// Plain types shared by interfaces and classes. The numbers of the enums match gen/scenario.py.
package spu_types_pkg;

typedef struct packed {
  logic       ov, gray, hp, vp, lsb;
  logic [7:0] w_code, h_code;
} static_t;

typedef struct packed {
  logic       split_en;
  logic [7:0] split_x;
  logic       en_blc, en_dpc;
  logic [4:0] blc, dth;
  logic       en_wb;
  logic [3:0] gr, gg, gb;
  logic       en_gam;
  logic [1:0] gsel;
  logic       en_shp;
  logic [1:0] fx, k, cor;
  logic       auto_ae;
  logic [7:0] lo, hi;
} shadow_t;

typedef enum int { F_NORMAL, F_OVERLAP, F_DONE_ONLY, F_KILL, F_ERROR } frame_kind_e;
typedef enum int { K_IDLE, K_HALF, K_MID, K_STALL, K_WAIT_DONE, K_CALC, K_PULSE } kill_e;
typedef enum int { E_VSYNC, E_OVERLAP, E_PRE, E_EXTRA, E_SOF, E_EOL, E_W0, E_H0, E_OVERFLOW,
                     E_HELD } err_e;     // HREF in the second or a later clock of VSYNC

// Links in pipeline order. UNP..SHP are the outputs of the five pixel stages.
typedef enum int { L_IN, L_UNP, L_BLC, L_WB, L_GAM, L_SHP } link_e;
localparam int NLINK = 6;

// One accepted transfer. A packed struct instead of an object keeps large frames fast.
typedef struct packed {
  logic [18:0] word;      // {EOL, LEFT_RAW, SOF, RGB565}
  bit [31:0]   stall;     // clocks the word waited for tready
  bit [63:0]   cyc;       // clock number of the handshake
} beat_t;

typedef struct packed {
  logic [7:0] mean, chi, clo, r, g, b;
  logic [3:0] delta;
  bit [15:0]  latency;    // clocks from frame_done to stats_done
} stats_t;

// Ready patterns of the output sink.
typedef enum int {
  S_ALWAYS,     // ready all the time
  S_BITS,       // ready toggles at random, also while nothing is valid
  S_STALL,      // each pixel waits a random number of clocks, marks wait longer
  S_OPU,        // rate of opu_stream_pack: 1 pixel per 4 (RGB565) or 2 (Gray8) clocks
  S_HOLD,       // blocked from output pixel hold_at until released
  S_SCRIPT,     // given clock by clock in spu_knobs::script
  S_OVERFLOW    // blocked at hold_at, resumes ovf_k clocks after the unpack slot was filled
} sink_e;

// spu_frame::hint, same numbers as in gen/scenario.py
localparam int H_VSYNC_RESET = 4, H_DOUBLE_DONE = 5, H_EARLY_NEXT = 6, H_LOST = 7, H_SAME_EDGE = 8, H_AT_C56 = 9, H_TABLE = 10;

typedef enum int { U_QUIET, U_TOGGLE, U_X } unsel_e;

// Groups of settings that are taken over at the same place.
typedef enum int { G_UNP, G_BLC, G_WB, G_GAM, G_SHP, G_AE } group_e;
localparam int NGROUP = 6;

typedef enum int { C_BEFORE, C_SAME, C_WAIT, C_MID, C_BETWEEN } change_e;

function automatic shadow_t merge_group(shadow_t base, shadow_t from, group_e g);
  merge_group = base;
  case (g)
    G_UNP: begin merge_group.split_en = from.split_en; merge_group.split_x = from.split_x; end
    G_BLC: begin
      merge_group.en_blc = from.en_blc; merge_group.en_dpc = from.en_dpc;
      merge_group.blc = from.blc;       merge_group.dth = from.dth;
    end
    G_WB: begin
      merge_group.en_wb = from.en_wb; merge_group.gr = from.gr;
      merge_group.gg = from.gg;       merge_group.gb = from.gb;
    end
    G_GAM: begin merge_group.en_gam = from.en_gam; merge_group.gsel = from.gsel; end
    G_SHP: begin
      merge_group.en_shp = from.en_shp; merge_group.fx = from.fx;
      merge_group.k = from.k;           merge_group.cor = from.cor;
    end
    default: begin          // auto AE and target: last sampled at the 3A SOF
      merge_group.auto_ae = from.auto_ae; merge_group.lo = from.lo; merge_group.hi = from.hi;
    end
  endcase
endfunction

endpackage
