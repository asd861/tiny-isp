// Optional per-sample checker for tb_spu_3a_stats. Read-only access to the DUT.
// SPDX-License-Identifier: Apache-2.0
reg [33:0] contributions [0:65535]; // {Y, R, G, B, high, low} from one-sample Golden frames
reg [252:0] bins252 = 0;
reg [256:0] bins256 = 0;
reg [260:0] bins260 = 0;
integer x_ref = 0, y_ref = 0, retired = 0;
integer selected = 0, raw_skips = 0, grid_skips = 0, nonintegral = 0;
integer held_pick = 0, held_raw = 0, held_grid = 0, held_sof = 0, held_eol = 0;
integer raw_starts = 0, normal_starts = 0, idle_checks = 0;
integer n_ref = 0, h_ref = 0, l_ref = 0;
integer sum_y_ref = 0, sum_r_ref = 0, sum_g_ref = 0, sum_b_ref = 0;

task automatic cover_frame;
    begin
        // The main bench compares all 166 bits at C0 before the divider
        // reuses low bytes. Only count bins justified by these same totals.
        case (retired)
            0: if (n_ref != 65536) $fatal(1, "Incomplete color coverage");
            1: if (n_ref != 1) $fatal(1, "Missing single-sample case");
            2: if (n_ref != 0) $fatal(1, "Missing all-raw case");
            default: begin
                if (h_ref + l_ref != n_ref) $fatal(1, "Non-binary ratio test frame");
                case (n_ref)
                    252: bins252[h_ref] = 1;
                    256: bins256[h_ref] = 1;
                    260: bins260[h_ref] = 1;
                    default: $fatal(1, "Unexpected denominator %0d", n_ref);
                endcase
                if ((256*h_ref) % n_ref != 0) nonintegral = nonintegral + 1;
            end
        endcase
        retired = retired + 1;
    end
endtask

// Derive the sampling grid from accepted external words, never dut.pick.
// At C1..C56 the divider is allowed to change its private scratch values.
always @(posedge clk) begin : per_sample
    reg [165:0] before_edge;
    reg [33:0] sample;
    reg on_grid, raw;
    if (rst_n && (age == 0 || age > 56)) begin
        before_edge = totals;
        if (done_in) cover_frame();
        if (valid && ready && sof) begin
            x_ref = 0; y_ref = 0;
            n_ref = 0; h_ref = 0; l_ref = 0;
            sum_y_ref = 0; sum_r_ref = 0; sum_g_ref = 0; sum_b_ref = 0;
            if (tick[17]) raw_starts = raw_starts + 1;
            else normal_starts = normal_starts + 1;
        end
        raw = tick[17];
        on_grid = !x_ref[0] && !y_ref[0];
        if (valid && ready) begin
            if (raw) raw_skips = raw_skips + 1;
            else if (!on_grid) grid_skips = grid_skips + 1;
            else begin
                // The first frame must actually accept all 65536 distinct
                // colors in sequence, once each, on eligible coordinates.
                if (retired == 0 && tick[15:0] !== n_ref[15:0])
                    $fatal(1, "Out-of-order RGB565 sample %0d", n_ref);
                sample = contributions[tick[15:0]];
                if (^sample === 1'bx) $fatal(1, "Missing Golden color %h", tick[15:0]);
                // Integer references hold the full sum (> 26 positive bits).
                n_ref = n_ref + 1;
                sum_y_ref = sum_y_ref + sample[33:26];
                sum_r_ref = sum_r_ref + sample[25:18];
                sum_g_ref = sum_g_ref + sample[17:10];
                sum_b_ref = sum_b_ref + sample[9:2];
                h_ref = h_ref + sample[1];
                l_ref = l_ref + sample[0];
                selected = selected + 1;
            end
            if (eol) begin x_ref = 0; y_ref = y_ref + 1; end
            else x_ref = x_ref + 1;
        end else if (valid) begin
            if (sof) held_sof = held_sof + 1;
            if (eol) held_eol = held_eol + 1;
            if (raw) held_raw = held_raw + 1;
            else if (on_grid) held_pick = held_pick + 1;
            else held_grid = held_grid + 1;
        end else idle_checks = idle_checks + 1;

        #1;
        if ({dut.x_odd, dut.y_odd} !== {x_ref[0], y_ref[0]})
            $fatal(1, "Bad sampling phase at %0t, next=(%0d,%0d)", $time, x_ref, y_ref);
        if (valid && ready) begin
            if (dut.n !== n_ref || dut.n_hi !== h_ref || dut.n_lo !== l_ref ||
                dut.sum_y !== sum_y_ref || dut.sum_r !== sum_r_ref ||
                dut.sum_g !== sum_g_ref || dut.sum_b !== sum_b_ref)
                $fatal(1, "Sample mismatch frame=%0d N=%0d RGB565=%h got=%h expected=%h",
                       retired, n_ref, tick[15:0], totals,
                       {n_ref[17:0],sum_y_ref[27:0],sum_r_ref[27:0],sum_g_ref[27:0],
                        sum_b_ref[27:0],h_ref[17:0],l_ref[17:0]});
        end else if (totals !== before_edge)
            $fatal(1, "3A accumulators changed without a transfer at %0t", $time);
    end
end

task automatic report_sweep;
    begin
        if (!(&bins252 && &bins256 && &bins260) || retired != 774 || retired != completed ||
            !normal_starts || !raw_starts || !raw_skips || !grid_skips || !nonintegral ||
            !held_pick || !held_raw || !held_grid || !held_sof || !held_eol || !idle_checks ||
            selected + grid_skips + raw_skips != accepted)
            $fatal(1, "Missing sample or timing coverage at %0d frames", retired);
        $display("PASS stats increments: RGB565=65536/65536 selected=%0d raw=%0d off_grid=%0d idle=%0d",
                 selected, raw_skips, grid_skips, idle_checks);
        $display("PASS stats holds: selected=%0d raw=%0d off_grid=%0d SOF=%0d EOL=%0d starts_normal=%0d starts_raw=%0d",
                 held_pick, held_raw, held_grid, held_sof, held_eol, normal_starts, raw_starts);
        $display("PASS stats ratios: high and low N252=253/253 N256=257/257 N260=261/261 fractional=%0d frames=%0d",
                 nonintegral, retired);
    end
endtask
