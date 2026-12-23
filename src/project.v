/*
 * Minimal Pure-Digital Bring-Up Stub for tt_um_asd861_tiny_isp (SKY130A 3x2)
 *
 * Exercises all 43 Tiny Tapeout digital pins (clk, rst_n, ena, ui_in[7:0],
 * uio_in[7:0], uo_out[7:0], uio_out[7:0], uio_oe[7:0]), clocked registers,
 * combinational logic, and tie-off cells (conb_1) cleanly with zero
 * unbuffered port-to-port feedthroughs.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_asd861_tiny_isp (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

    reg [7:0] uo_reg;
    reg [7:0] uio_reg;
    reg [7:0] cnt_reg;
    reg       oe_en_reg;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            uo_reg    <= 8'h00;
            uio_reg   <= 8'h00;
            cnt_reg   <= 8'h00;
            oe_en_reg <= 1'b0;
        end else if (ena) begin
            cnt_reg   <= cnt_reg + 8'h01;
            uo_reg    <= (ui_in ^ uio_in) + cnt_reg;
            uio_reg   <= {uio_in[3:0], ui_in[3:0]};
            oe_en_reg <= 1'b1;
        end
    end

    assign uo_out      = uo_reg;
    assign uio_out     = uio_reg;
    // Match tiny-isp pinout: uio[7:4] input-only (oe=0), uio[3:0] pix_out (oe=1 when active)
    assign uio_oe[7:4] = 4'b0000;
    assign uio_oe[3:0] = {4{oe_en_reg}};

endmodule

`default_nettype wire
