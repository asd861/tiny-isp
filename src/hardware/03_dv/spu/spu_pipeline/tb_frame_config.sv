// Verification-only model of the reglist shadow copy for RGB gains and AE.
// No serial bus timing. Fault injection bypasses the active register.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_frame_config #(parameter integer FRAMES=1) (
    input wire clk, rst_n,
    input wire [31:0] frame_id,
    input wire [50:0] plan,
    input wire input_sof, input_raw, output_sof, output_wait,
    input wire signed [3:0] delta,
    output wire [50:0] live,
    output wire pause_sof
);
    localparam [2:0] LOAD=0, HOLD=1, PRIME=2, PROBE=3, FOLLOW=4;
    reg [21:0] events [0:FRAMES-1];
    wire [21:0] action = frame_id < FRAMES ? events[frame_id] : 22'd0;
    wire [2:0] op = action[20:18];
    wire [5:0] delay_clocks = action[17:12];
    reg [11:0] pending, active;
    reg [31:0] last_frame;
    wire frame_start = frame_id != last_frame;
    wire shadow_hold = op == HOLD;
    integer write_phase, waited, inject;
    reg pending_ae, active_ae, inject_fault;
    wire pin_ae = active_ae ^ inject_fault;
    wire force_violation = (inject != 0 && op == PROBE && delay_clocks == 5 &&
                            plan[16] == (inject == 2));
    assign live = {plan[50:29], active, pin_ae, plan[15:0]};
    assign pause_sof = waited < delay_clocks;

    // A nonblocking copy naturally takes the old pending red byte when
    // the host writes on frame_start. Separate writes happen on successive edges.
    always @(posedge clk) begin
        if (!rst_n) begin
            last_frame <= '1;
            active <= 12'hfff;
            pending <= 12'hfff;
            write_phase <= 0;
            pending_ae <= 0;
            active_ae <= 0;
            inject_fault <= 0;
            waited <= 0;
        end else if (frame_start) begin
            last_frame <= frame_id;
            write_phase <= 0;
            waited <= 0;
            inject_fault <= 0;
            if (!shadow_hold) begin
                active <= pending;
                active_ae <= pending_ae;
            end
            if (op == PROBE) pending[11:8] <= action[11:8];
        end else begin
            if (op != PROBE && write_phase < 3) begin
                case (write_phase)
                    0: pending[11:8] <= action[11:8];
                    1: pending[7:4] <= action[7:4];
                    2: pending[3:0] <= action[3:0];
                endcase
                write_phase <= write_phase + 1;
            end
            if (output_wait) waited <= waited + 1;
            // A write during the frame cannot change this frame's AE.
            if ((output_wait && waited == 1) || (output_sof && waited < 2))
                pending_ae <= action[21];
            if (output_wait && waited == 1 && force_violation) inject_fault <= 1;
        end
    end

    string dir;
    integer fd, probes=0, copies=0, holds=0, commits=0;
    reg [3:0] sampled_gain;
    reg signed [3:0] sampled_delta;
    reg sampled_raw, sampled_auto;
    reg [31:0] sampled_frame;
    initial begin
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "Missing +dir");
        if (!$value$plusargs("inject=%d", inject)) inject=0;
        $readmemh({dir, "/events.memh"}, events);
        fd = $fopen({dir, "/wb_cross.csv"}, "w");
        if (!fd) $fatal(1, "Could not create WB coverage file");
        $fdisplay(fd, "frame,gain,delta,auto,raw,stalls");
    end

    always @(posedge clk) if (rst_n && frame_id < FRAMES) begin
        if (frame_start) begin
            assert ((^action) !== 1'bx && op <= FOLLOW)
                else $fatal(1, "Unknown schedule at frame %0d", frame_id);
            if (op == HOLD) holds = holds + 1;
            if (op == PROBE) copies = copies + 1;
            if (op == FOLLOW) commits = commits + 1;
        end
        if (input_sof) begin
            assert (live === plan && !frame_start)
                else $fatal(1, "Frame %0d shadow got=%h want=%h",frame_id,live,plan);
            sampled_gain = active[11:8];
            sampled_delta = delta;
            sampled_auto = pin_ae;
            sampled_raw = input_raw;
            sampled_frame = frame_id;
        end
        if (output_sof) begin
            assert (sampled_frame === frame_id && waited == delay_clocks)
                else $fatal(1, "Bad frame/stall count f=%0d waited=%0d",frame_id,waited);
            if (op == PROBE) begin
                probes = probes + 1;
                $fdisplay(fd, "%0d,%0d,%0d,%0d,%0d,%0d",frame_id,sampled_gain,
                          sampled_delta,sampled_auto,sampled_raw,waited);
            end
            if (frame_id == FRAMES-1) begin
                $fclose(fd);
                assert (probes == 144 && copies == probes && holds == probes && commits == probes)
                    else $fatal(1, "Incomplete shadow/AE scenarios");
                $display("PASS frame config: probes=%0d held=%0d copies=%0d next_red=%0d",
                         probes,holds,copies,commits);
            end
        end
    end
endmodule

`default_nettype wire
