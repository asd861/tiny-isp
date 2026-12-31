"""Run the post-WB 3A feedback loop and export a frame-by-frame offline lesson."""

import argparse
import base64
from io import BytesIO
import json
from pathlib import Path

from PIL import Image

from general import bridge, scenes, video_io
from submodules import spu_wb_gain
from .stats_3a import analyze_frame


DEFAULT_OUT = Path(__file__).resolve().parents[2] / "out/stats"
LO, HI = 96, 160
BASE = 4  # Q2.2 unity on R, G and B.


def _scene():
    # Only the built-in stimulus simulates a sudden change in illumination.
    frames = scenes.make_scene("sunset_ball", width=160, height=120, frames=24)
    return [frame.point(lambda x: x // 2 if i < 12 else min(255, x * 2))
            for i, frame in enumerate(frames)]


def feedback(frames):
    """Quantize at the input and keep WB settings fixed until the next frame."""
    inputs, outputs, records = [], [], []
    delta = 0
    for i, frame in enumerate(frames):
        beats, info = bridge.frames_to_beats([frame])
        wb = spu_wb_gain.process_stream(beats, gain_r=BASE, gain_g=BASE, gain_b=BASE,
                                        ae_delta=delta, auto_ae_en=1)
        result = analyze_frame(wb, info.width, info.height, ae_target_lo=LO, ae_target_hi=HI,
                               prev_ae_delta=delta, auto_ae_en=1)
        inputs.extend(bridge.beats_to_frames(beats, info))
        outputs.extend(bridge.beats_to_frames(wb, info))
        records.append(dict(result, frame=i, gain_code=min(15, max(1, BASE + delta))))
        delta = result["stats"]["next_ae_delta"]
    if not records:
        raise ValueError("Expected at least one input frame")
    return inputs, outputs, records


def _sprite(frames):
    """Store each sequence losslessly inside the standalone HTML."""
    width, height = frames[0].size
    sheet = Image.new("RGB", (width, height * len(frames)))
    for i, frame in enumerate(frames):
        sheet.paste(frame, (0, i * height))
    png = BytesIO()
    sheet.save(png, "PNG")
    return base64.b64encode(png.getvalue()).decode("ascii")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, help="Image or video, up to 24 frames at 160x120")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = parser.parse_args(argv)
    root = args.out
    try:
        if args.input:
            for name in ("input.gif", "wb_output.gif", "frames.json", "ae_demo.html"):
                target = root / name
                if target.exists() and target.samefile(args.input):
                    raise ValueError("Use a separate output directory to preserve the source")
            frames = video_io.load_video(str(args.input), 160, 120, max_frames=24)
        else:
            frames = _scene()
        inputs, outputs, records = feedback(frames)
        result = dict(width=160, height=120, base_gain_code=BASE, ae_target_lo=LO,
                      ae_target_hi=HI, auto_ae_en=1, built_in=not args.input, frames=records)
        root.mkdir(parents=True, exist_ok=True)
        video_io.save_gif(inputs, root / "input.gif", fps=4)
        video_io.save_gif(outputs, root / "wb_output.gif", fps=4)
        (root / "frames.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
        page = (_PAGE.replace("@DATA@", json.dumps(result))
                .replace("@INPUT@", _sprite(inputs)).replace("@OUTPUT@", _sprite(outputs)))
        (root / "ae_demo.html").write_text(page, encoding="utf-8")
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    print(f"{len(records)} frames -> {root / 'ae_demo.html'}")
    return 0


_PAGE = r"""<!doctype html>
<html lang="zh-CN">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>自动曝光逐帧实验 · tiny-isp</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#101820;color:#f0f4fc;font:16px/1.6 system-ui,sans-serif;font-variant-numeric:tabular-nums}
main{max-width:880px;margin:auto;padding:20px}h1{font-size:clamp(22px,4vw,30px);margin:4px 0}
p,small,figcaption{color:#bdcedb}p{margin:6px 0 14px}.pair,.readout{display:grid;gap:14px;grid-template-columns:1fr 1fr}
figure{margin:0;min-width:0}figcaption{margin-bottom:6px}.view{overflow:hidden;aspect-ratio:4/3;border-radius:10px}
img{width:100%;display:block;image-rendering:pixelated}.readout{grid-template-columns:repeat(3,1fr);margin:14px 0 8px}
.readout div{padding:10px;background:#1e2c39;border-radius:9px}strong{display:block;font-size:clamp(20px,4vw,28px);color:#8fe5d0}
button{padding:7px 13px;font:inherit;color:inherit;border:1px solid #526478;background:#1e2c39;border-radius:6px;cursor:pointer}
button:disabled{opacity:.45;cursor:default}nav{display:flex;align-items:center;gap:8px;flex-wrap:wrap;margin:12px 0}
input{flex:1;min-width:90px;accent-color:#8fe5d0}svg{width:100%;display:block;background:#17222d;border-radius:8px}
#guide{color:#ffca86}#decision{color:#8fe5d0}@media(max-width:510px){main{padding:12px;font-size:14px}.readout,.pair{gap:6px}.readout div{padding:6px}input{flex-basis:100%}}
</style>
<main>
<small>tiny-isp　/　SPU · 3A</small>
<h1>这一帧测亮度，下一帧调曝光</h1>
<p id="guide"></p>
<div class="pair">
<figure><figcaption>输入 · RGB565</figcaption><div class="view"><img alt="白平衡前" src="data:image/png;base64,@INPUT@"></div></figure>
<figure><figcaption>白平衡输出 · 3A 输入</figcaption><div class="view"><img alt="当前增益处理后" src="data:image/png;base64,@OUTPUT@"></div></figure>
</div>
<nav><button id="prev">上一帧</button><button id="play">播放</button><button id="next">下一帧</button>
<output id="index"></output><input id="seek" aria-label="选择帧" type="range" min="0" value="0"></nav>
<div class="readout"><div>本帧偏置<strong id="used"></strong></div><div>平均亮度<strong id="mean"></strong></div><div>下帧偏置<strong id="delta"></strong></div></div>
<p id="decision" aria-live="polite"></p>
<svg viewBox="0 0 800 160" role="img" aria-label="各帧输出亮度折线，绿色区域是目标亮度范围">
<rect id="band" width="800" fill="#1a493f"/><polyline id="line" stroke="#e2eaf1" fill="none" stroke-width="3"/>
<circle id="cursor" r="7" fill="#ffc174" stroke="#101820" stroke-width="2"/></svg>
<p id="legend"></p><p id="samples"></p>
<small>3A 在偶数行、偶数列取样。亮度低于目标时偏置加 1，高于目标时减 1，范围为 −8 至 +7。白平衡把偏置加到基础增益码 4 上，每级代表 0.25 倍。亮度和通道均值取值为 0～255。</small>
</main>
<script>
const data=@DATA@;
const rows=data.frames, last=rows.length-1, lo=data.ae_target_lo, hi=data.ae_target_hi;
const $=id=>document.getElementById(id), sign=n=>n>0?'+'+n:String(n);
const x=i=>last?14+772*i/last:400, y=value=>146-132*value/255;
$('guide').textContent=data.built_in?'第 12 帧灯光突然变亮。试着从第 11 帧往后看，找出增益首次下降的那一帧。':
 last?'拖动进度条，对照同一时刻的原图与输出。':'本次输入只有一帧。统计结果已经给出下一帧要用的偏置。';
$('legend').textContent='白线为各帧平均亮度，绿带为目标区间 '+lo+'～'+hi+'，橙点为当前帧。';
$('band').setAttribute('y',y(hi));$('band').setAttribute('height',y(lo)-y(hi));
$('line').setAttribute('points',rows.map((r,i)=>[x(i),y(r.stats.ae_mean)].join(',')).join(' '));
let i=0,timer=null;
function show(frame){
 i=frame;const r=rows[i],s=r.stats,a=r.accumulators;
 document.querySelectorAll('.view img').forEach(im=>im.style.transform='translateY('+(-100*i/rows.length)+'%)');
 $('seek').value=i;$('index').textContent='帧 '+i+' / '+last;
 $('prev').disabled=i===0;$('next').disabled=i===last;
 $('mean').textContent=s.ae_mean;$('used').textContent=sign(r.prev_ae_delta);$('delta').textContent=sign(s.next_ae_delta);
 $('cursor').setAttribute('cx',x(i));$('cursor').setAttribute('cy',y(s.ae_mean));
 const position=s.ae_mean<lo?'偏暗':s.ae_mean>hi?'偏亮':'在目标区间内';
 const change=s.next_ae_delta-r.prev_ae_delta;
 $('decision').textContent='本帧增益 '+(r.gain_code/4).toFixed(2)+' 倍。亮度'+position+'，下一帧偏置'+(change>0?'加 1':change<0?'减 1':'保持不变')+'。';
 $('samples').textContent='采样 '+a.n+' 点　·　过亮 '+a.n_hi+' 点　·　过暗 '+a.n_lo+' 点　·　红 / 绿 / 蓝均值 '+[s.awb_r_mean,s.awb_g_mean,s.awb_b_mean].join(' / ');
}
function stop(){clearInterval(timer);timer=null;$('play').textContent='播放'}
$('seek').max=last;$('play').disabled=$('seek').disabled=!last;
$('seek').oninput=e=>{stop();show(+e.target.value)};
$('prev').onclick=()=>{stop();show(i-1)};$('next').onclick=()=>{stop();show(i+1)};
$('play').onclick=()=>{if(timer)return stop();if(i===last)show(0);$('play').textContent='暂停';
 timer=setInterval(()=>{show(i+1);if(i===last)stop()},400)};
show(0);
</script>
</html>"""


if __name__ == "__main__":
    raise SystemExit(main())
