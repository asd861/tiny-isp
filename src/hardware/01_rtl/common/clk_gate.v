/*
 * clk_gate - glitch-free clock gate with test enable
 *
 * A rising edge of clk passes to gclk if en or te was 1 before it; the
 * whole high phase passes with it. The enable is held by a latch that is
 * open while clk is low, so en may change at any time during the high phase.
 *
 * Macro SKY130_CELLS: library cell (synthesis, gate-level simulation).
 * Otherwise: equivalent model, for simulation without the PDK.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module clk_gate (
    input  wire clk,
    input  wire en,
    input  wire te,         // test enable, 1 = clock always passes
    output wire gclk
);

`ifdef SKY130_CELLS

    sky130_fd_sc_hd__sdlclkp_1 u_icg (
        .CLK  (clk),
        .GATE (en),
        .SCE  (te),
        .GCLK (gclk)
    );

`else

    // The only latch of the design, open while clk is low.
    reg en_lat;

    always @(clk or en or te) begin
        if (!clk)
            en_lat <= en | te;
    end

    // Simulation: the clock path must stay free of <= and of delays. gclk
    // then rises before any flop on clk or gclk changes its output, so
    // flops on both clocks sample the old values, as in hardware.
    assign gclk = clk & en_lat;

`endif

endmodule

`default_nettype wire
