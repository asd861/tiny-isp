// SPDX-License-Identifier: Apache-2.0
// File-driven self-checker. Hold inputs for a half period before sampling.
`timescale 1ns/1ps
module vector_driver #(parameter NAME = "dut") (
    output reg clk,
    output reg [127:0] stim,
    input wire [127:0] actual
);
    integer fi, fo, n, count;
    reg [127:0] expected, mask;
    initial begin
        clk = 0;
        stim = 0;
        n = 0;
        fi = $fopen({"../../../../vectors/",NAME,"_in.txt"}, "r");
        fo = $fopen({"../../../../vectors/",NAME,"_out.txt"}, "w");
        if (!fi || !fo) $fatal(1, "Cannot open vector files for %s", NAME);
        while (!$feof(fi)) begin
            count = $fscanf(fi, "%h %h %h\n", stim, expected, mask);
            if (count == 3) begin
                #20.833;
                // Read before nonblocking state updates at the rising edge.
                $fdisplay(fo, "%h", actual & mask);
                if ((actual & mask) !== (expected & mask))
                    $fatal(1, "%s cycle %0d in=%h got=%h expected=%h mask=%h",
                           NAME, n, stim, actual, expected, mask);
                clk = 1;
                #20.833;
                clk = 0;
                n = n + 1;
            end else if (!$feof(fi)) $fatal(1, "Malformed input at %d", n);
        end
        $fclose(fi);
        $fclose(fo);
        if (n == 0) $fatal(1, "Empty test");
        $display("PASS %s cycles=%0d", NAME, n);
        $finish;
    end
endmodule
