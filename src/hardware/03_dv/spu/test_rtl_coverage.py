"""Small negative controls for the SPU lint and source probes."""

from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from quality import REPORT, run
from rtl_coverage import Coverage, lint


class TestChecks(unittest.TestCase):
    def setUp(self):
        REPORT.mkdir(exist_ok=True)
        tmp = TemporaryDirectory(dir=REPORT)
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)

    def test_lint_detects_width_and_latch(self):
        source = self.work / "bad.sv"
        source.write_text("""module bad(input logic [7:0] x, input logic en,
                                      output logic [2:0] y);
    always_comb if (en) y = x;
endmodule
""", encoding="ascii")
        ok, diagnostics = lint(source)
        self.assertFalse(ok)
        self.assertIn("width-trunc", diagnostics)
        self.assertIn("inferred-latch", diagnostics)

    def test_unreached_arm_and_unknown_transition(self):
        source = self.work / "probe.v"
        source.write_text("""module probe(input clk, rst_n, sel, input [1:0] x, output reg y);
    always @(posedge clk) if (rst_n) begin
        if (sel)
            y <= 1'b0;
        else
            y <= x[0] ? 1'b1 : 1'b0;
    end
endmodule
""", encoding="ascii")
        cov = Coverage(source, self.work / "covered.sv")
        (self.work / "tb.sv").write_text("""module tb;
    reg clk = 0, rst_n = 0;
    reg [1:0] x;
    wire y;
    probe dut(clk, rst_n, 1'b0, x, y);
    always #5 clk = ~clk;
    initial begin
        #10 rst_n = 1; x = 0;
        #10 x = 1;
        #10 x = 2'b0x;
        #10 x = 0;
        #10 rst_n = 0; x = 2;
        #10 rst_n = 1;
        #10 $finish;
    end
endmodule
""", encoding="ascii")
        with (self.work / "log").open("w", encoding="utf-8") as log:
            run(self.work, ["iverilog", "-g2012", "-o", "check.vvp", "tb.sv", "covered.sv"], log)
            cov.merge(run(self.work, ["vvp", "check.vvp"], log))
        stats, points = cov.results()
        self.assertEqual(stats["line"]["missed"], ["probe L4"])
        self.assertEqual(stats["if"]["hit"], 3)
        self.assertEqual(stats["if"]["total"], 4)
        self.assertEqual(stats["?:"]["hit"], 2)
        self.assertTrue(points["toggle"]["x[0] 0->1"])
        self.assertFalse(points["toggle"]["x[0] 1->0"])  # X in between
        self.assertFalse(points["toggle"]["x[1] 0->1"])  # reset in between
        self.assertTrue(points["both_levels"]["x[1]"])


if __name__ == "__main__":
    unittest.main()
