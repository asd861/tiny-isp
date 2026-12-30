/*
 * sync_2ff - two-flop synchronizer for one asynchronous level
 *
 * Input d must come straight from a flop of the other clock domain.
 * For SDC and CDC tools: every first flop is named sync_q1, every second
 * flop sync_q2. Place the two next to each other; no logic between them.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module sync_2ff (
    input  wire clk,
    input  wire rst_n,
    input  wire d,          // asynchronous to clk
    output wire q
);

    reg sync_q1;            // may go metastable
    reg sync_q2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sync_q1 <= 1'b0;
            sync_q2 <= 1'b0;
        end else begin
            sync_q1 <= d;
            sync_q2 <= sync_q1;
        end
    end

    assign q = sync_q2;

endmodule

`default_nettype wire
