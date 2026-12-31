"""Unit tests for ui package, project layout specs, and quick demo generation."""

import importlib
import json
import os
import shutil
import tempfile
import unittest

from PIL import Image

from ui import build_ui, run_demo
from general import axis, nibble

_SW_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

_PLANNED_SUBMODULES = [
    ("submodules.spu_sharpen_fx", "process_stream", ([], 4)),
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
            os.path.join(_SW_ROOT, "submodules", "spu_in_unpack", "spec.md"),
            os.path.join(_SW_ROOT, "submodules", "spu_blc_dpc", "spec.md"),
            os.path.join(_SW_ROOT, "submodules", "spu_wb_gain", "spec.md"),
            os.path.join(_SW_ROOT, "submodules", "spu_3a_stats", "spec.md"),
            os.path.join(_SW_ROOT, "submodules", "spu_pipeline", "spec.md"),
            os.path.join(_SW_ROOT, "submodules", "otu_dvp_rx", "spec.md"),
            os.path.join(_SW_ROOT, "submodules", "otu_motion_guard", "spec.md"),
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

    def test_unpack_pin_traces_and_frame_zero_inspector(self):
        with tempfile.TemporaryDirectory() as folder:
            rc = run_demo.main(["--scene", "color_ramp", "--width", "16", "--height", "8",
                                "--frames", "3", "--trace-frames", "2", "--out", folder])
            self.assertEqual(rc, 0)
            with open(os.path.join(folder, "report.json"), encoding="utf-8") as fp:
                report = json.load(fp)
            scene = report["scenes"][0]
            self.assertTrue({"unpack_full", "unpack_otu"}.issubset(
                check["id"] for check in report["checks"] if check["pass"]))
            for fmt in ("RGB565", "GRAY8"):
                path = os.path.join(folder, scene["pins"][fmt]["file"])
                pins = nibble.read_nibble_trace(path)
                expected = nibble.nibbles_to_beats(pins, 16, 8, fmt)
                # Check both interpretations of the same saved tuples. In
                # camera mode VSYNC changes at sample start, PCLK rises at +3.
                last_data = last_edge = previous_sync = None
                starts = 0
                for i, (_, href, vsync) in enumerate(pins):
                    if vsync != previous_sync:
                        if last_edge is not None:
                            self.assertGreaterEqual(i - last_edge, 2)
                        if vsync:
                            starts += 1
                            if last_data is not None:
                                self.assertGreaterEqual(i - last_data, 96)
                                self.assertGreaterEqual(6 * (i - last_data) - 3, 96)
                        previous_sync, last_edge = vsync, i
                    if href:
                        self.assertFalse(vsync)
                        last_data = i
                self.assertEqual(starts, 2)
                otu = os.path.join(folder, scene["name"], "otu_" + fmt.lower())
                self.assertEqual(axis.read_memh(otu + ".memh"), expected)
                self.assertEqual(axis.read_trace(otu + ".axis")[0], expected)
                motion = scene["otu"][fmt]
                self.assertEqual(len(motion), scene["trace_frames"])
                self.assertFalse(motion[0]["motion_hit"])
                self.assertIsNone(motion[0]["max_delta"])
                self.assertEqual(len(motion[0]["signature"]), 4)
                for check in ("i_rx_", "j_guard_"):
                    self.assertTrue(any(c["id"] == check + fmt.lower() and c["pass"]
                                        for c in report["checks"]))
                stem = os.path.join(folder, scene["name"], "stage0_in_unpack_" + fmt.lower())
                self.assertEqual(axis.read_memh(stem + ".memh"), expected)
                self.assertEqual(axis.read_trace(stem + ".axis")[0], expected)
                # A 3000-clock capture holds multiple tiny frames. Expose frame 0 only.
                pins = build_ui._pin_view(folder, scene, fmt)
                self.assertEqual(pins["unpack"]["tdata"], "".join(
                    "{:04X}".format(b.tdata) for b in expected[:128]))
                self.assertEqual(pins["unpack"]["tuser"], "1" + "0" * 127)
                self.assertEqual(pins["unpack"]["tlast"], ("0" * 15 + "1") * 8)
                self.assertEqual(pins["href"].count("1"), 128 * (4 if fmt == "RGB565" else 2))

    def test_wb_before_gamma_and_split(self):
        with tempfile.TemporaryDirectory() as directory:
            rc = run_demo.main(["--scene", "color_ramp", "--width", "32", "--height", "24",
                                "--frames", "2", "--wb-gain", "0", "4", "4", "--out", directory])
            self.assertEqual(rc, 0)
            def trace(name):
                return axis.read_trace(os.path.join(directory, "color_ramp", name + ".axis"))[0]

            source = trace("stage0_bridge_out")
            wb = trace("stage2_wb_gain")
            # Zeroing red must clear exactly bits 15:11 before gamma.
            self.assertNotEqual(source, wb)
            self.assertEqual(wb, [b._replace(tdata=b.tdata & 0x07FF) for b in source])
            self.assertEqual(trace("stage1_gamma_sel0"), wb)
            for i, b in enumerate(trace("split_gamma_sel0")):
                self.assertEqual(b.tdata, source[i].tdata if i % 32 < 16 else wb[i].tdata)

    def test_blc_dpc_before_wb_and_raw_neighbor_at_split(self):
        with tempfile.TemporaryDirectory() as directory:
            img = Image.new("RGB", (4, 4))
            img.putdata([(r << 3, 0, 0) for r in [7, 7, 15, 7] * 4])
            path = os.path.join(directory, "edge.png")
            img.save(path)
            rc = run_demo.main(["--input", path, "--width", "4", "--height", "4",
                                "--en-blc", "1", "--blc-offset", "2", "--en-dpc", "1",
                                "--wb-gain", "8", "4", "4", "--out", directory])
            self.assertEqual(rc, 0)

            def reds(name):
                beats, _ = axis.read_trace(os.path.join(directory, "edge", name + ".axis"))
                return [b.tdata >> 11 for b in beats]

            self.assertEqual(reds("stage1_blc_dpc"), [5, 5, 5, 5] * 4)
            self.assertEqual(reds("stage2_wb_gain"), [10, 10, 10, 10] * 4)
            self.assertEqual(reds("stage1_gamma_sel0"), reds("stage2_wb_gain"))
            # In split mode 13 - 7 == 6. The raw neighbor prevents the repair.
            self.assertEqual(reds("split_gamma_sel0"), [7, 7, 26, 10] * 4)
            with open(os.path.join(directory, "tiny_isp_demo.html"), encoding="utf-8") as fp:
                html = fp.read()
            self.assertIn('data-tap="4"', html)
            self.assertIn("stage1_blc_dpc.axis", html)

    def test_3a_full_and_split_stats_cover_all_frames_after_wb(self):
        with tempfile.TemporaryDirectory() as directory:
            source = os.path.join(directory, "sample")
            os.mkdir(source)
            frame = Image.new("RGB", (4, 4))
            frame.paste((120, 0, 0), (2, 0, 4, 4))
            frame.save(os.path.join(source, "00.png"))
            Image.new("RGB", (4, 4), "white").save(os.path.join(source, "01.png"))
            rc = run_demo.main(["--input", source, "--width", "4", "--height", "4",
                                "--wb-gain", "8", "4", "4", "--trace-frames", "1",
                                "--out", os.path.join(directory, "out")])
            self.assertEqual(rc, 0)
            out = os.path.join(directory, "out")
            with open(os.path.join(out, "report.json"), encoding="utf-8") as fp:
                report = json.load(fp)
            scene = report["scenes"][0]
            self.assertEqual(scene["stats_file"], "sample/stage2_3a_stats.json")
            self.assertIn(scene["stats_file"], [entry["path"] for entry in report["files"]])
            self.assertTrue({"stats_samples_frames", "stats_samples_split_frames"}.issubset(
                check["id"] for check in report["checks"] if check["pass"]))
            with open(os.path.join(out, scene["stats_file"]), encoding="utf-8") as fp:
                data = json.load(fp)
            self.assertEqual(data["config"]["auto_ae_en"], 0)
            # Red goes from 15 to 30 in WB, then expands to 247. Y is 61 on the right.
            for key, n, red, y in (("frames", 4, 123, 30), ("split_frames", 2, 247, 61)):
                first, second = data[key]
                self.assertEqual([r["accumulators"]["n"] for r in data[key]], [n, n])
                self.assertEqual(first["stats"]["awb_r_mean"], red)
                self.assertEqual(first["stats"]["ae_mean"], y)
                self.assertEqual(first["stats"]["next_ae_delta"], 0)
                self.assertEqual(second["stats"]["ae_mean"], 255)
                self.assertEqual(second["accumulators"]["n_hi"], n)

            def embedded_stats():
                with open(os.path.join(out, "tiny_isp_demo.html"), encoding="utf-8") as fp:
                    html = fp.read()
                self.assertIn('id="stats-3a"', html)
                demo, _ = json.JSONDecoder().raw_decode(html.split("window.DEMO = ", 1)[1])
                return demo["scenes"][0]["stats_3a"]

            self.assertEqual(embedded_stats(), data)
            del scene["stats_file"]  # Rebuild a report from before the 3A tap was added.
            build_ui.build_demo_html(out, report=report)
            self.assertIsNone(embedded_stats())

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
            self.assertEqual(report["scenes"][0]["wb_gain"], [4, 4, 4])
            scene_dir = os.path.join(tmpdir, "night_street")
            self.assertEqual(axis.read_memh(os.path.join(scene_dir, "stage0_bridge_out.memh")),
                             axis.read_memh(os.path.join(scene_dir, "stage1_blc_dpc.memh")))
            self.assertEqual(axis.read_memh(os.path.join(scene_dir, "stage0_bridge_out.memh")),
                             axis.read_memh(os.path.join(scene_dir, "stage2_wb_gain.memh")))

            html_path = os.path.join(tmpdir, "tiny_isp_demo.html")
            self.assertTrue(os.path.isfile(html_path))
            with open(html_path, "r", encoding="utf-8") as fh:
                html = fh.read()
            self.assertEqual(html.count("http://"), 0)
            self.assertEqual(html.count("https://"), 0)
            self.assertIn("window.DEMO", html)
            self.assertIn('id="otu-motion-rows"', html)
            demo, _ = json.JSONDecoder().raw_decode(html.split("window.DEMO = ", 1)[1])
            self.assertEqual(demo["scenes"][0]["otu"], report["scenes"][0]["otu"])
            self.assertIn("stage2_wb_gain.axis", html)
            self.assertIn('id="js-errors"', html)
            self.assertIn("dataset.ready", html)
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
