"""Elaborate the CRU/OTU/SPU RTL from the master file list and verify its interfaces."""
import os

from run_otu_dv import HERE, HW, LOCAL, compile_tb, run


def main():
    work = HERE / "work" / "interfaces"
    work.mkdir(parents=True, exist_ok=True)
    if (LOCAL/"bin/vvp.exe").is_file():
        os.environ["PATH"] = str(LOCAL/"bin") + os.pathsep + os.environ["PATH"]
    base = HW / "01_rtl"
    manifest = (base/"filelist.f").read_text(encoding="utf-8").splitlines()
    # Use the team's file order and project paths. Only the undelayed CRU
    # and synchronizer sources need an explicit simulation timescale.
    required = {
        "common/sync_2ff.v", "cru/csr/cfg_if/cfg_if.v", "cru/csr/reglist/reglist.v",
        "cru/csr/cdc_bridge/cdc_bridge.v", "cru/in_mux/in_mux.v", "cru/cru.v",
        "otu/otu_dvp_rx/otu_dvp_rx.v", "otu/otu_motion_guard/otu_motion_guard.v",
        "otu/otu.v",
        "spu/spu_in_unpack/spu_in_unpack.v", "spu/spu_blc_dpc/spu_blc_dpc.v",
        "spu/spu_wb_gain/spu_wb_gain.v", "spu/spu_3a_stats/spu_3a_stats.v",
        "spu/spu_pipeline/spu_pipeline.v",
    }
    paths = [line.partition("//")[0].strip() for line in manifest]
    sources = []
    for path in paths:
        if path not in required:
            continue
        if paths.count(path) != 1:
            raise ValueError("Duplicate filelist entry: " + path)
        src = base/path
        content = src.read_bytes()
        if b"`timescale" not in content:
            # Do not modify shared RTL or its includes.
            src = work/"rtl"/path
            src.parent.mkdir(parents=True, exist_ok=True)
            src.write_bytes(b"`timescale 1ns/1ps\n" + content)
        sources.append(src)
    missing = required.difference(paths)
    if missing:
        raise ValueError("Missing CRU/OTU/SPU filelist entries: " + ", ".join(sorted(missing)))
    benches = (("tb_otu_interfaces", "tb_otu_interfaces.sv"),
               ("tb_otu_csr", "tb_otu_csr.sv"),
               ("tb_otu_cru", "tb_otu_csr.sv"),
               ("tb_otu_spu", "tb_otu_interfaces.sv"))
    for top, bench in benches:
        exe = compile_tb(work, sources + [HERE/bench], top, "plain")
        log = run(["vvp", exe], work).decode(errors="replace")
        (work/(top+".log")).write_text(log, encoding="utf-8")
        if sum(s.startswith("PASS OTU ") for s in log.splitlines()) != 1:
            raise RuntimeError(log)
        print(log.splitlines()[0])


if __name__ == "__main__":
    main()
