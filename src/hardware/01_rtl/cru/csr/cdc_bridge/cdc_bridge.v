/*
 * cdc_bridge - clock crossing and register access of the CRU (PD_AON)
 *
 * Turns each request toggle from cfg_if (cfg_sck domain) into one APB-Lite
 * access to reglist, and holds the data of the last read for cfg_if.
 * Spec: src/hardware/00_spec/cru/csr/cdc_bridge/cdc_bridge.md
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module cdc_bridge (
    input  wire       clk,          // clk_opp, at least 8 x cfg_sck
    input  wire       rst_n,

    // To and from cfg_if (cfg_sck domain)
    input  wire       wr_req_tog,
    input  wire       rd_req_tog,
    input  wire [5:0] req_addr,     // not synchronized; stable when captured
    input  wire [7:0] req_wdata,    // not synchronized; stable when captured
    output reg  [7:0] rd_data,

    // Register access to reglist
    output reg        psel,
    output reg        penable,
    output reg        pwrite,
    output reg  [5:0] paddr,
    output reg  [7:0] pwdata,
    input  wire [7:0] prdata
);

    // ------------------------------------------------------------------
    // Request toggles: synchronize, then detect a change
    // ------------------------------------------------------------------
    wire wr_tog_sync;
    wire rd_tog_sync;
    reg  wr_tog_prev;
    reg  rd_tog_prev;

    sync_2ff u_sync_wr_req_tog (
        .clk   (clk),
        .rst_n (rst_n),
        .d     (wr_req_tog),
        .q     (wr_tog_sync)
    );

    sync_2ff u_sync_rd_req_tog (
        .clk   (clk),
        .rst_n (rst_n),
        .d     (rd_req_tog),
        .q     (rd_tog_sync)
    );

    // Shifts in every state, so a change that is not taken is dropped.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_tog_prev <= 1'b0;
            rd_tog_prev <= 1'b0;
        end else begin
            wr_tog_prev <= wr_tog_sync;
            rd_tog_prev <= rd_tog_sync;
        end
    end

    wire wr_change = (wr_tog_sync != wr_tog_prev);
    wire rd_change = (rd_tog_sync != rd_tog_prev);

    // ------------------------------------------------------------------
    // Access sequence; {psel, penable} is the state:
    // 00 IDLE, 10 SETUP, 11 ACCESS, 01 unreachable (goes to IDLE)
    // ------------------------------------------------------------------
    wire idle   = !psel && !penable;
    wire setup  =  psel && !penable;
    wire access =  psel &&  penable;

    wire start  = idle && (wr_change || rd_change);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            psel    <= 1'b0;
            penable <= 1'b0;
        end else begin
            psel    <= start || setup;
            penable <= setup;
        end
    end

    // The change is seen at least one clock after the toggle moved, so
    // req_addr and req_wdata are stable here.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pwrite <= 1'b0;
            paddr  <= 6'h00;
            pwdata <= 8'h00;
        end else if (start) begin
            pwrite <= wr_change;            // a write wins over a read
            paddr  <= req_addr;
            pwdata <= req_wdata;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            rd_data <= 8'h00;
        else if (access && !pwrite)
            rd_data <= prdata;
    end

endmodule

`default_nettype wire
