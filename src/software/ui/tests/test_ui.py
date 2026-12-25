"""Unit tests for ui package, project layout specs, and quick demo generation."""

import importlib
import json
import os
import shutil
import tempfile
import unittest

from ui import run_demo

_SW_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

_PLANNED_SUBMODULES = [
    ("submodules.spu_blc_dpc", "process_stream", ([], 4)),
    ("submodules.spu_wb_gain", "process_stream", ([],)),
    ("submodules.spu_sharpen_fx", "process_stream", ([], 4)),
    ("submodules.spu_in_unpack", "process_stream", ([], 4, 2)),
    ("submodules.spu_3a_stats", "compute_frame_stats", ([], 4, 2)),
    ("submodules.otu_dvp_rx", "dvp_to_beats", ([], 4, 2)),
    ("submodules.otu_motion_guard", "compute_quadrant_signature", ([], 4, 2)),
    ("submodules.opu_stream_pack", "pack_stream", ([],)),
    ("submodules.opu_test_pat", "generate_color_bars", ()),
]


class TestProjectStructureAndUI(unittest.TestCase):
    def test_every_folder_has_nonempty_spec(self):
        required = [
            os.path.join(_SW_ROOT, "spec.md"),
            os.path.join(_SW_ROOT, "general", "spec.md"),
            os.path.join(_SW_ROOT, "ui", "spec.md"),
            os.path.join(_SW_ROOT, "submodules", "spu_gamma_tone", "spec.md"),
        ]
        for mod_name, _, _ in _PLANNED_SUBMODULES:
            short = mod_name.split(".")[-1]
            required.append(os.path.join(_SW_ROOT, "submodules", short, "spec.md"))

        for path in required:
            self.assertTrue(os.path.isfile(path), msg="Missing spec: {}".format(path))
            self.assertGreater(os.path.getsize(path), 100, msg="Empty/tiny spec: {}".format(path))

    def test_planned_submodules_import_and_raise_not_implemented(self):
        for mod_name, func_name, args in _PLANNED_SUBMODULES:
            mod = importlib.import_module(mod_name)
            self.assertEqual(getattr(mod, "STATUS", None), "planned", msg=mod_name)
            fn = getattr(mod, func_name)
            with self.assertRaises(NotImplementedError):
                fn(*args)

    def test_quick_demo_build_and_offline_html(self):
        tmpdir = tempfile.mkdtemp(prefix="tinyisp_ui_test_")
        try:
            rc = run_demo.main(["--quick", "--out", tmpdir])
            self.assertEqual(rc, 0)

            report_path = os.path.join(tmpdir, "report.json")
            self.assertTrue(os.path.isfile(report_path))
            with open(report_path, "r", encoding="utf-8") as fh:
                report = json.load(fh)
            self.assertTrue(report["all_pass"])
            self.assertGreater(report["total_checks"], 0)
            self.assertEqual(report["failed_checks"], 0)

            html_path = os.path.join(tmpdir, "tiny_isp_demo.html")
            self.assertTrue(os.path.isfile(html_path))
            with open(html_path, "r", encoding="utf-8") as fh:
                html = fh.read()
            self.assertEqual(html.count("http://"), 0)
            self.assertEqual(html.count("https://"), 0)
            self.assertIn("window.DEMO", html)
            self.assertIn('id="js-errors"', html)
            self.assertIn("dataset.ready", html)
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
