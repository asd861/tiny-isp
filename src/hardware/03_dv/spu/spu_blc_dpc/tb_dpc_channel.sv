// Full native channel domain. Python emits one per-center byte in each row.
// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module tb_dpc_channel #(parameter integer W = 5);
    localparam integer LEVELS = 1 << W;
    localparam integer SCALE = (W == 6) ? 2 : 1;
    reg [W-1:0] left, center, pixel, threshold;
    wire [W-1:0] right, result;

    // Iterate post-BLC samples. The complete streaming test covers nonzero BLC.
    spu_blc_dpc_channel #(.W(W)) dut (
        .pixel(pixel), .offset({W{1'b0}}), .threshold(threshold),
        .left(left), .center(center), .right(right), .result(result)
    );

    string name;
    integer fd, code, l, c, r, lower, upper, mean;
    reg [8*LEVELS-1:0] row;
    reg [7:0] golden;
    reg hot, dead;
    integer cases = 0, bright = 0, dark = 0, equal = 0, odd = 0;

    initial begin
        if ((W != 5 && W != 6) || !$value$plusargs("golden=%s", name))
            $fatal(1, "Expected W=5 or W=6 and +golden=<file>");
        fd = $fopen(name, "rb");
        if (!fd) $fatal(1, "Cannot open %s", name);
        for (code=0; code<32; code=code+1) begin
            threshold = code * SCALE;
            for (l=0; l<LEVELS; l=l+1) begin
                left = l[W-1:0];
                for (r=0; r<LEVELS; r=r+1) begin
                    pixel = r[W-1:0];
                    // Independent oracle: expand the closed interval spanned
                    // by both neighbors, retaining signed limits -62..125.
                    lower = ((l < r) ? l : r) - code*SCALE;
                    upper = ((l > r) ? l : r) + code*SCALE;
                    mean = (l+r)/2;
                    if ($fread(row, fd) != LEVELS)
                        $fatal(1, "Truncated Golden at word %0d", cases);
                    for (c=0; c<LEVELS; c=c+1) begin
                        center = c[W-1:0];
                        #1;
                        golden = row[8*(LEVELS-c)-1 -: 8];
                        hot = c > upper;
                        dead = c < lower;
                        if (golden !== ((hot || dead) ? mean : c) ||
                            {dut.hot, dut.dead, right, result} !==
                            {hot, dead, pixel, golden[W-1:0]})
                            $fatal(1, "W=%0d t=%0d L,C,R=%0d,%0d,%0d got=%0d Golden=%0d interval=[%0d,%0d]",
                                   W, code, l, c, r, result, golden, lower, upper);
                        cases = cases + 1;
                        if (hot) bright = bright + 1;
                        if (dead) dark = dark + 1;
                        if (c == lower || c == upper) equal = equal + 1;
                        if ((hot || dead) && (l[0] ^ r[0])) odd = odd + 1;
                    end
                end
            end
        end
        if ($fgetc(fd) != -1 || cases != 32*LEVELS*LEVELS*LEVELS ||
            bright == 0 || bright != dark || equal == 0 || odd == 0)
            $fatal(1, "Incomplete enumeration W=%0d", W);
        $fclose(fd);
        $display("PASS DPC channel: width=%0d cases=%0d hot=%0d dead=%0d equal=%0d odd_repairs=%0d",
                 W, cases, bright, dark, equal, odd);
        $finish;
    end
endmodule

`default_nettype wire
