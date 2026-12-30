/*
 * cfg_if - two-wire serial configuration port of the CRU (power domain PD_AON)
 *
 * Collects write and read requests from the host, passes them to cdc_bridge
 * as toggles, and sends read data back on the same data line.
 * Spec: src/hardware/00_spec/cru/csr/cfg_if/cfg_if.md
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module cfg_if (
    input  wire       cfg_sck,      // may stop at any time
    input  wire       rst_n,

    // Shared data line
    input  wire       sio_in,
    output reg        sio_out,
    output reg        sio_oe,

    // To and from cdc_bridge
    output reg        wr_req_tog,
    output reg        rd_req_tog,
    output reg  [5:0] req_addr,
    output reg  [7:0] req_wdata,
    input  wire [7:0] rd_data       // not synchronized; stable when sampled
);

    // Bit n of a frame is sampled while cnt = n.
    localparam [4:0] BIT_IDLE       = 5'd0,
                     BIT_CMD        = 5'd1,
                     BIT_ADDR_LAST  = 5'd7,
                     BIT_WSTOP      = 5'd16,
                     BIT_RDATA_1ST  = 5'd10,
                     BIT_RDATA_LAST = 5'd17,
                     BIT_RSTOP      = 5'd18;

    reg [4:0] cnt;
    reg       is_read;

    wire in_addr  = (cnt >= 5'd2) && (cnt <= BIT_ADDR_LAST);
    wire in_wdata = !is_read && (cnt[4:3] == 2'b01);            // 8 to 15
    wire in_rdata = is_read && (cnt >= BIT_RDATA_1ST) && (cnt <= BIT_RDATA_LAST);

    // ">=" also brings unreachable values back to idle.
    wire frame_end = (cnt >= (is_read ? BIT_RSTOP : BIT_WSTOP));

    // ------------------------------------------------------------------
    // Frame position
    // ------------------------------------------------------------------
    always @(posedge cfg_sck or negedge rst_n) begin
        if (!rst_n)
            cnt <= BIT_IDLE;
        else if (cnt == BIT_IDLE)
            cnt <= sio_in ? BIT_IDLE : BIT_CMD;     // 0 is START
        else if (frame_end)
            cnt <= BIT_IDLE;
        else
            cnt <= cnt + 5'd1;
    end

    always @(posedge cfg_sck or negedge rst_n) begin
        if (!rst_n)
            is_read <= 1'b0;
        else if (cnt == BIT_CMD)
            is_read <= sio_in;
    end

    // ------------------------------------------------------------------
    // Request: shift registers and toggles
    // ------------------------------------------------------------------
    always @(posedge cfg_sck or negedge rst_n) begin
        if (!rst_n) begin
            req_addr  <= 6'h00;
            req_wdata <= 8'h00;
        end else begin
            if (in_addr)
                req_addr <= {req_addr[4:0], sio_in};
            if (in_wdata)
                req_wdata <= {req_wdata[6:0], sio_in};
        end
    end

    // The toggles cross to clk_opp, so they must come straight from flops.
    always @(posedge cfg_sck or negedge rst_n) begin
        if (!rst_n) begin
            wr_req_tog <= 1'b0;
            rd_req_tog <= 1'b0;
        end else begin
            if (!is_read && (cnt == BIT_WSTOP) && sio_in)
                wr_req_tog <= !wr_req_tog;
            if (is_read && (cnt == BIT_ADDR_LAST))
                rd_req_tog <= !rd_req_tog;
        end
    end

    // ------------------------------------------------------------------
    // Data line drive, the only falling-edge flops
    // ------------------------------------------------------------------
    // 17 - cnt; three bits are enough for cnt = 10 to 17.
    wire [2:0] rd_bit = 3'd1 - cnt[2:0];

    always @(negedge cfg_sck or negedge rst_n) begin
        if (!rst_n) begin
            sio_oe  <= 1'b0;
            sio_out <= 1'b0;
        end else begin
            sio_oe  <= in_rdata;
            sio_out <= in_rdata && rd_data[rd_bit];
        end
    end

endmodule

`default_nettype wire
