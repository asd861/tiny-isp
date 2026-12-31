// SPDX-License-Identifier: Apache-2.0
// SPU stage 3. One elastic output slot, one RGB565 pixel per handshake.
`timescale 1ns/1ps
`default_nettype none

module spu_gamma_tone (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        cfg_en_gamma,
    input  wire [1:0]  cfg_gamma_sel,

    input  wire [15:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire [1:0]  s_axis_tuser,   // {LEFT_RAW, SOF}
    input  wire        s_axis_tlast,   // EOL

    output reg  [15:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output reg  [1:0]  m_axis_tuser,
    output reg         m_axis_tlast
);

    localparam [1:0] LINEAR = 2'b00, SRGB = 2'b01, NIGHT = 2'b10, SCURVE = 2'b11;

    // Combinational, replicated for R, G and B. Never truncate before clipping.
    function automatic [5:0] tone6;
        input [5:0] sample;
        input [1:0] sel;
        reg   [6:0] v, d, y;
        begin
            v = {1'b0, sample};
            d = 7'd0;
            case (sel)
                LINEAR: y = v;
                SRGB: begin
                    if      (v == 7'd0)  y = 7'd0;
                    else if (v < 7'd8)   y = (v << 1) + 7'd7 + (v >> 1);
                    else if (v < 7'd29)  y = v + 7'd17;
                    else                 y = 7'd32 + ((v - 7'd1) >> 1);
                end
                NIGHT: begin
                    if      (v < 7'd8)   y = v << 2;
                    else if (v < 7'd24)  y = 7'd32 + (v - 7'd8);
                    else                 y = 7'd48 + ((v - 7'd24) >> 1);
                end
                SCURVE: begin
                    if (v < 7'd16) begin
                        y = v >> 1;
                    end else if (v < 7'd48) begin
                        d = v - 7'd16;
                        y = 7'd8 + d + (d >> 1);
                    end else begin
                        y = 7'd56 + ((v - 7'd48) >> 1);
                    end
                end
                default: y = v;
            endcase
            // All selected subtractions are nonnegative. Night can reach 67.
            tone6 = y[6] ? 6'd63 : y[5:0];
        end
    endfunction

    reg [2:0] frame_cfg;
    reg       full;
    wire sof      = s_axis_tuser[0];
    wire left_raw = s_axis_tuser[1];

    // An empty slot accepts input even when the sink is not ready.
    assign m_axis_tvalid = rst_n && full;
    assign s_axis_tready = rst_n && (!full || m_axis_tready);
    wire take_in = s_axis_tvalid && s_axis_tready;

    // The first pixel needs the new config before frame_cfg updates at the edge.
    wire [2:0] cfg = sof ? {cfg_en_gamma, cfg_gamma_sel} : frame_cfg;
    wire [1:0] mode = (cfg[2] && !left_raw) ? cfg[1:0] : LINEAR;

    wire [5:0] r = tone6({s_axis_tdata[15:11], s_axis_tdata[15]}, mode);
    wire [5:0] g = tone6(s_axis_tdata[10:5], mode);
    wire [5:0] b = tone6({s_axis_tdata[4:0], s_axis_tdata[4]}, mode);
    // LINEAR is also the exact bypass: dropping bit 0 undoes MSB replication.
    wire [15:0] pixel = {r[5:1], g, b[5:1]};

    always @(posedge clk) begin
        if (!rst_n) begin
            full      <= 1'b0;
            frame_cfg <= 3'b000;
        end else begin
            if (take_in && sof)
                frame_cfg <= {cfg_en_gamma, cfg_gamma_sel};
            if (s_axis_tready)
                full <= s_axis_tvalid;
        end
    end

    // Pixel, SOF, LEFT_RAW and EOL always travel together. Reset invalidates
    // the slot through full, so the 19 payload bits need no reset mux.
    always @(posedge clk) begin
        if (take_in) begin
            m_axis_tdata <= pixel;
            m_axis_tuser <= s_axis_tuser;
            m_axis_tlast <= s_axis_tlast;
        end
    end
endmodule

`default_nettype wire
