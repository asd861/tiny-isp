"""Generate an offline, per-source coverage listing for the OTU campaign."""
from collections import defaultdict
from html import escape
import json
from pathlib import Path


def render(work, rtl, toggles=None):
    status = json.loads((work/"status.json").read_text(encoding="utf-8"))
    data = json.loads((work/"coverage.json").read_text(encoding="utf-8"))
    stats = status["stats"]
    page = ['''<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>tiny-isp · OTU RTL 覆盖率</title>
<style>
body{margin:auto;background:#f3f6f7;color:#183342;max-width:1140px;padding:20px;font:15px/1.65 system-ui,"Microsoft YaHei",sans-serif}
article{border:1px solid #d2dde1;border-radius:12px;background:white;padding:18px;margin:16px 0}
h1{font-size:26px;margin:8px 0}h2{font:600 20px Consolas,monospace;margin:0}
p{margin:10px 0}summary{cursor:pointer;font-weight:600}table{border-collapse:collapse;min-width:100%;font:13px/1.45 Consolas,monospace}
td{border-bottom:1px solid #e9edee;padding:3px 8px}td:nth-child(2){white-space:pre}
td:first-child{color:#546a76;text-align:right}td:last-child{font-size:12px;white-space:nowrap}
.scroll{overflow:auto}tr.covered{background:#e4f6ee;color:#074d3b}tr.missed{background:#ffe8d8;color:#84290a}
a{color:#035a86}label{display:block}input{accent-color:#027461}body.only tr:not(.missed){display:none}
small{color:#496270}b{margin-right:14px;display:inline-block}code{color:#1a4d69}
</style><body><small>TINY-ISP　/　OTU　·　Icarus Verilog + PySlang</small><h1>RTL 随机时序与代码覆盖率</h1>''']
    page.append("<p>种子 <code>0x{seed:X}</code>　{cases} 组　{cycles:,} 周期　{beats:,} 像素　{eof} 帧　{stall_cycles:,} 个停顿周期　{hits} 次唤醒</p>".format(**stats))
    page.append('''<p>结果合并随机和定向测试。每个测试都用相同向量运行原版和带探针的临时副本，分别与预期逐拍核对。
绿色表示本行设置的探针均命中，橙色表示有未命中项。白色行不纳入分母。展开后可对照源代码和最后一列的用例。</p>
<p>R 为联合随机，D 为接收器专项，G 为运动检测专项，S 为采样网格专项。三目运算符统计表达式求值，包含数据无效时的计算，
不代表每个结果均被有效像素采纳。逐行探针没有统计连续赋值行、隐式分支或 MC/DC。</p>
<label><input type="checkbox" onchange="document.body.classList.toggle('only',this.checked)"> 仅显示有未命中项的行</label>''')
    if toggles:
        page.append('<article><h2>寄存器翻转</h2>'
                    '<p>按综合前寄存器的每一位分别检查 0→1 和 1→0，排除复位和首次采样。'
                    '此项单独合并了最大画幅用例。第一列数值为各测试单独命中数，第二列为累计命中数。</p>'
                    '<pre class="scroll">'+escape("\n".join(toggles[4:]))+
                    '</pre><a href="toggle.txt">翻转记录</a></article>')
    key={"statement":"过程语句","if":"if 结果","ternary":"三目结果","case":"显式 case 项"}
    tb={"tb_otu_dvp_rx":"D","tb_otu_motion_guard":"G","tb_otu_grid":"S","tb_otu_random":"R"}
    for name, desc in data.items():
        byline=defaultdict(list)
        for p in desc["points"]:
            byline[p["line"]].append(p)
        page.append('<article><h2>'+escape(name)+'</h2><p>')
        for k,(hit,total) in desc["summary"].items():
            page.append('<b>{}　{}/{}</b>'.format(key[k],hit,total))
        page.append('</p><small>RTL SHA-256　'+status["rtl_sha256"][name][:16]+'</small>')
        page.append('<details open><summary>逐行探针</summary><div class="scroll"><table>')
        for line,source in enumerate(rtl[name].read_text(encoding="utf-8").splitlines(),1):
            pts=byline[line]
            style = "" if not pts else "covered" if all(p["hit_by"] for p in pts) else "missed"
            marks = []
            for p in pts:
                label = key[p["category"]]+{"true":"真","false":"假"}.get(p["outcome"],"")
                marks.append(label+"："+(" ".join(tb[x] for x in p["hit_by"]) or "未命中"))
            page.append('<tr class="{}"><td>{}</td><td>{}</td><td>{}</td></tr>'.format(
                style,line,escape(source),'<br>'.join(marks)))
        page.append('</table></div></details></article>')
    page.append('<p><a href="coverage.json">探针数据</a>　<a href="status.json">运行记录</a>　<a href="stimulus.json">激励统计</a></p></body></html>')
    (work/"coverage.html").write_text("\n".join(page),encoding="utf-8")
