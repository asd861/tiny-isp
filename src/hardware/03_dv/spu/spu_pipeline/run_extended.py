"""Configuration crossings, shadow copies, injected AE pin faults and sink pressure."""

import csv
import json
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

from run import HERE, RTL, SW, WORK, check_top, pipeline_sources, run, simulate, verify_capture
from submodules.spu_pipeline.config_vectors import combinations, write_config_vectors


def verify_bins(root, frames):
    """Count actual handshake events, not scheduled inputs."""
    with (root / 'wb_cross.csv').open(encoding='ascii', newline='') as fp:
        rows = list(csv.DictReader(fp))
    observed = set()
    for row in rows:
        i = int(row['frame'])
        ref = frames[i]
        cfg = ref['config']
        k = tuple(int(row[name]) for name in ('gain', 'delta', 'auto', 'raw', 'stalls'))
        if k[:4] != (cfg['gain_r'], ref['prev_ae_delta'], cfg['auto_ae_en'], cfg['split_demo_en']):
            raise ValueError(f'Unexpected WB coverage sample at frame {i}')
        observed.add(k)
    expected = set(combinations())
    if observed != expected or len(rows) != len(expected):
        raise ValueError(f'Missing/duplicate WB bins, missing {expected - observed}')
    return len(observed)


def negative(log, root, binary, inject):
    """Bypass the shadow model and expect exactly the frame-consistency assertion."""
    old = inject - 1
    with TemporaryDirectory(dir=root) as folder:
        for stem in ('source', 'frames', 'events', 'unpack', 'blc', 'wb'):
            src = root / (stem + '.memh')
            shutil.copyfile(src, Path(folder) / src.name)
        cmd = ['vvp', binary, '+dir=' + Path(folder).as_posix(), '+seed=42', f'+inject={inject}']
        proc = subprocess.run(cmd, input=b'', stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              cwd=WORK, timeout=60)
    text = proc.stdout.decode('utf-8', 'replace')
    marker = f'AE_FRAME_MISMATCH wb={old} stats={1-old} '
    if (proc.returncode == 0 or text.count('FATAL:') != 1 or marker not in text or
            re.search(r'\b(?:warning|error):', text, re.I)):
        raise RuntimeError(f'Unexpected outcome during AE violation {inject}\n{text}')
    message = 'EXPECTED rejection: ' + text[text.index(marker):].splitlines()[0]
    log.write(message + '\n')
    print(message, flush=True)


def main():
    WORK.mkdir(exist_ok=True)
    root = SW / 'out/pipeline_extended'
    check_top()
    summary = WORK / 'extended.json'
    summary.write_text('{"passed":false}\n', encoding='utf-8')
    with (WORK / 'extended.log').open('w', encoding='utf-8') as log:
        cfg = write_config_vectors(root)
        frames = cfg['frames']
        top = 'tb_spu_pipeline'
        binary = str(WORK / 'config.vvp')
        params = dict(WIDTH=4, HEIGHT=4, FRAMES=len(frames), SAMPLES=cfg['samples'],
                      OTU=1, CONFIG_SWEEP=1)
        run(log, ['iverilog', '-g2012', '-Wall', '-s', top, '-o', binary,
                  *[f'-P{top}.{k}={v}' for k, v in params.items()], *pipeline_sources(),
                  str(HERE / (top + '.sv')), str(HERE / 'tb_frame_config.sv')], cwd=RTL)
        run(log, ['vvp', binary, '+dir=' + root.as_posix(), '+seed=42'],
            ['PASS frame config:', f'PASS WB/3A SOF assertions: pairs={len(frames)}',
             'PASS pipeline replay:', 'PASS pipeline timing:'])
        margin = verify_capture(root, cfg)
        covered = verify_bins(root, frames)
        for inject in (1, 2):
            negative(log, root, binary, inject)
        capture = WORK / 'pressure'
        capture.mkdir(exist_ok=True)
        pressure = simulate(log, 'tb_pipeline_pressure', ['+waves'],
                            ['PASS pipeline pressure:', 'PASS pressure coverage:',
                             'PASS direct pressure: gray=0', 'PASS direct pressure: gray=1',
                             'PASS periodic pressure: gray=0', 'PASS periodic pressure: gray=1'],
                            cwd=capture)
        if not (capture / 'pressure.vcd').stat().st_size:
            raise RuntimeError("Missing pressure waveform")
        groups = [{k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', line)}
                  for line in pressure.splitlines() if line.startswith('PASS ')]
        data = dict(passed=True, frames=len(frames), pixels=cfg['samples'], wb_bins=covered,
                    min_wb_margin=margin, detected_ae_pin_faults=2,
                    pressure=[g for g in groups if 'min_safe' in g],
                    periodic=[g for g in groups if 'first_fault_t' in g],
                    limits=next(g for g in groups if 'faults' in g))
        summary.write_text(json.dumps(data, indent=2) + '\n', encoding='utf-8')
        log.write(f'PASS extended pipeline: wb_bins={covered} ae_pin_faults_detected=2\n')
    print('PASS extended pipeline', summary)


if __name__ == '__main__':
    main()
