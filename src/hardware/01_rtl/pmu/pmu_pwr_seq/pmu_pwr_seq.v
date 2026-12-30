/*
 * pmu_pwr_seq - power-up and power-down sequence of one domain (PD_AON)
 *
 * Climbs one step at a time while req = 1 and goes down one step at a time
 * while req = 0:  OFF - PWR - CLK - RUN - ON
 * Spec: src/hardware/00_spec/pmu/pmu_pwr_seq/pmu_pwr_seq.md
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module pmu_pwr_seq #(
    parameter PWR_WAIT = 15         // clocks from pwr_en to clk_en, 1 to 15
) (
    input  wire clk,                // clk_opp, runs in every state
    input  wire rst_n,
    input  wire req,                // 1 = the domain shall be on
    input  wire soft_rst_pulse,     // restart the domain, power stays on
    output wire on,                 // domain ready for use
    output wire off,                // domain completely off
    output reg  pwr_en,
    output reg  iso_en,
    output reg  clk_en,
    output reg  dom_rst_n
);

    localparam [3:0] WAIT_LAST = PWR_WAIT - 1;    // sized for the comparison

    // The output flops are the state: {pwr_en, clk_en, dom_rst_n, iso_en}
    localparam [3:0] ST_OFF = 4'b0001;
    localparam [3:0] ST_PWR = 4'b1001;
    localparam [3:0] ST_CLK = 4'b1101;
    localparam [3:0] ST_RUN = 4'b1111;
    localparam [3:0] ST_ON  = 4'b1110;

    wire [3:0] state = {pwr_en, clk_en, dom_rst_n, iso_en};
    reg  [3:0] next_state;
    reg  [3:0] wait_cnt;

    // The first true condition wins (spec section 6.2).
    always @* begin
        next_state = state;
        case (state)
            ST_OFF:
                if (req)
                    next_state = ST_PWR;

            ST_PWR:
                if (!req)
                    next_state = ST_OFF;
                else if (wait_cnt == WAIT_LAST)
                    next_state = ST_CLK;

            ST_CLK:
                if (!req)
                    next_state = ST_PWR;
                else
                    next_state = ST_RUN;

            ST_RUN:
                if (!req || soft_rst_pulse)
                    next_state = ST_CLK;
                else
                    next_state = ST_ON;

            ST_ON:
                if (soft_rst_pulse)
                    next_state = ST_CLK;    // reset and isolate together
                else if (!req)
                    next_state = ST_RUN;

            default:
                next_state = ST_OFF;
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            {pwr_en, clk_en, dom_rst_n, iso_en} <= ST_OFF;
        else
            {pwr_en, clk_en, dom_rst_n, iso_en} <= next_state;
    end

    // Time for the voltage to become stable; 0 at every entry into PWR.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            wait_cnt <= 4'd0;
        else if ((state == ST_PWR) && req)
            wait_cnt <= wait_cnt + 4'd1;
        else
            wait_cnt <= 4'd0;
    end

    assign on  = !iso_en;
    assign off = !pwr_en;

endmodule

`default_nettype wire
