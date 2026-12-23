# KLayout embedded-Python mirror of TinyTapeout/tt-support-tools precheck.py & pin_check.py
# Run with:
#   klayout -b -r pnr/check_tt_geometry.py \
#     -rd gds=out/tt_um_asd861_tiny_isp.gds \
#     -rd lef=out/tt_um_asd861_tiny_isp.lef \
#     -rd verilog=out/tt_um_asd861_tiny_isp.v \
#     -rd def_file=templates/tt_block_3x2_pg.def \
#     -rd toplevel=tt_um_asd861_tiny_isp \
#     -rd pdk_root=/mnt/designkits/sky130/dk_open/share/pdk \
#     -rd tt_tools=ref/tt-support-tools

import os
import re
import sys
import xml.etree.ElementTree as ET
from itertools import combinations
import pya

sys.path.insert(0, os.path.join(tt_tools, "precheck"))
from tech_data import valid_layers, forbidden_layers, boundary_layer, lyp_filename

def parse_lyp(lyp_path, only_valid=True):
    tree = ET.parse(lyp_path)
    root = tree.getroot()
    layers = {}
    for prop in root.findall(".//properties"):
        name_el = prop.find("name")
        src_el = prop.find("source")
        valid_el = prop.find("valid")
        if name_el is None or src_el is None or not name_el.text or not src_el.text:
            continue
        if only_valid and valid_el is not None and valid_el.text == "false":
            continue
        name = name_el.text.split(" - ")[0].strip()
        src = src_el.text.split("@")[0].strip()
        if "/" in src:
            l, d = src.split("/")
            layers[name] = (int(l), int(d))
    return layers

def parse_fp3(value):
    if "." in value:
        ip, fp = value.split(".")
        mul = ip + fp[:3].ljust(3, "0")
    else:
        mul = value + "000"
    return int(mul)

def parse_def(def_path):
    units_re = re.compile(r"UNITS DISTANCE MICRONS (\S+) ;")
    diearea_re = re.compile(r"DIEAREA \( (\S+) (\S+) \) \( (\S+) (\S+) \) ;")
    pins_re = re.compile(r"PINS (\d+) ;")
    pin_re = re.compile(r" *- (\S+) \+ NET (\S+) \+ DIRECTION (\S+) \+ USE (\S+)")
    layer_re = re.compile(r" *\+ LAYER (\S+) \( (\S+) (\S+) \) \( (\S+) (\S+) \)")
    placed_re = re.compile(r" *\+ PLACED \( (\S+) (\S+) \) (\S+) ;")
    dbu = 1000
    die_w = die_h = 0
    pins = {}
    with open(def_path) as f:
        for line in f:
            if line.startswith("UNITS "):
                dbu = int(units_re.match(line).group(1))
            elif line.startswith("DIEAREA "):
                lx, by, rx, ty = [int(v) * 1000 // dbu for v in diearea_re.match(line).groups()]
                assert (lx, by) == (0, 0)
                die_w, die_h = rx, ty
            elif line.startswith("PINS "):
                pin_count = int(pins_re.match(line).group(1))
                break
        for _ in range(pin_count):
            pin_name, net_name, direction, use = pin_re.match(next(f)).groups()
            assert next(f).strip().startswith("+ PORT")
            layer, lx, by, rx, ty = layer_re.match(next(f)).groups()
            ox, oy, orient = placed_re.match(next(f)).groups()
            lx, by, rx, ty, ox, oy = [int(v) * 1000 // dbu for v in (lx, by, rx, ty, ox, oy)]
            pins[pin_name] = (layer, ox + lx, oy + by, ox + rx, oy + ty)
    return die_w, die_h, pins

errors = []
def fail(msg):
    print("FAIL:", msg)
    errors.append(msg)

print(f"=== Checking GDS={gds}, LEF={lef}, V={verilog} ===")
die_w, die_h, def_pins = parse_def(def_file)
print(f"Template DEF: die=({die_w/1000:.3f}, {die_h/1000:.3f}) um, signal_pins={len(def_pins)}")

layout = pya.Layout()
layout.read(gds)
dbu_nm = round(layout.dbu * 1000.0)
print(f"GDS loaded: dbu={layout.dbu} um ({dbu_nm} nm), cells={layout.cells()}")

# 1. Top cell uniqueness and name
top_cells = [layout.cell(ci) for ci in layout.each_top_cell()]
if len(top_cells) != 1:
    fail(f"GDS top level not unique: {[c.name for c in top_cells]}")
top = top_cells[0]
if top.name != toplevel:
    fail(f"Top cell mismatch: expected {toplevel}, got {top.name}")
else:
    print(f"PASS: Top cell = {top.name}")

# 2. Cell name check + SKY130 device check
invalid_names = []
hd_cells = []
hdll_cells = []
for cell in layout.each_cell():
    if re.search(r"[^A-Za-z0-9_$-]", cell.name):
        invalid_names.append(cell.name)
    if cell.name.startswith("sky130_fd_sc_hd__"):
        hd_cells.append(cell.name)
    if cell.name.startswith("sky130_fd_sc_hdll__"):
        hdll_cells.append(cell.name)
if invalid_names:
    fail(f"Invalid GDS cell names: {invalid_names}")
else:
    print(f"PASS: All {layout.cells()} cell names match [A-Za-z0-9_$-]")
if not hd_cells:
    fail("No sky130_fd_sc_hd__* cells found in GDS (cells not merged?)")
else:
    print(f"PASS: Merged SKY130 cells present: hd={len(hd_cells)}, hdll={len(hdll_cells)}")

# 3. Forbidden layers and valid layers check
lyp_path = os.path.join(pdk_root, "sky130A/libs.tech/klayout/tech", lyp_filename["sky130A"])
layers_valid_only = parse_lyp(lyp_path, only_valid=True)
layers_all = parse_lyp(lyp_path, only_valid=False)

for fl in forbidden_layers["sky130A"]:
    l, d = layers_valid_only[fl]
    li = layout.find_layer(l, d)
    if li is not None:
        fail(f"Forbidden layer {fl} ({l}/{d}) found in GDS!")
print("PASS: No forbidden met5 layers present")

valid_set = set()
for item in valid_layers["sky130A"]:
    if isinstance(item, str):
        if item in layers_all:
            valid_set.add(layers_all[item])
    else:
        valid_set.add(item)

gds_layer_pairs = set()
for li in layout.layer_indices():
    info = layout.get_info(li)
    gds_layer_pairs.add((info.layer, info.datatype))
excess = gds_layer_pairs - valid_set
if excess:
    fail(f"Invalid layers in GDS: {sorted(excess)}")
else:
    print(f"PASS: All {len(gds_layer_pairs)} GDS layer/datatype pairs are valid sky130A layers")

# 4. prBoundary & Bounding Box check
pb_l, pb_d = layers_valid_only[boundary_layer["sky130A"]]
pb_li = layout.find_layer(pb_l, pb_d)
if pb_li is None:
    fail(f"prBoundary.boundary ({pb_l}/{pb_d}) missing from GDS")
else:
    found_pb = False
    for sh in top.shapes(pb_li).each():
        b = sh.bbox()
        coords = (int(round(b.left * layout.dbu * 1000)), int(round(b.bottom * layout.dbu * 1000)),
                  int(round(b.right * layout.dbu * 1000)), int(round(b.top * layout.dbu * 1000)))
        if coords == (0, 0, die_w, die_h):
            found_pb = True
            break
    if not found_pb:
        fail(f"Missing exact prBoundary rectangle (0,0)-({die_w},{die_h}) nm on 235/4")
    else:
        print(f"PASS: Exact prBoundary (0,0)-({die_w/1000:.3f},{die_h/1000:.3f}) um on 235/4")

bbox = top.bbox()
bb = (int(round(bbox.left * layout.dbu * 1000)), int(round(bbox.bottom * layout.dbu * 1000)),
      int(round(bbox.right * layout.dbu * 1000)), int(round(bbox.top * layout.dbu * 1000)))
if bb != (0, 0, die_w, die_h):
    fail(f"GDS top bounding box {bb} nm != expected (0, 0, {die_w}, {die_h}) nm")
    # Diagnostic: find offending layer
    for li in layout.layer_indices():
        lb = top.bbox_per_layer(li)
        if not lb.empty():
            lbb = (int(round(lb.left * layout.dbu * 1000)), int(round(lb.bottom * layout.dbu * 1000)),
                   int(round(lb.right * layout.dbu * 1000)), int(round(lb.top * layout.dbu * 1000)))
            if lbb[0] < 0 or lbb[1] < 0 or lbb[2] > die_w or lbb[3] > die_h:
                info = layout.get_info(li)
                print(f"  OUTSIDE-BOUNDARY LAYER {info.layer}/{info.datatype}: {lbb} nm")
else:
    print(f"PASS: GDS top bbox exactly (0,0)-({die_w/1000:.3f},{die_h/1000:.3f}) um, zero shapes outside")

# 5. LEF Parsing & Pin Check (mirrors pin_check.py)
origin_re = re.compile(r"ORIGIN (\S+) (\S+) ;")
size_re = re.compile(r"SIZE (\S+) BY (\S+) ;")
layer_re = re.compile(r"LAYER (\S+) ;")
rect_re = re.compile(r"RECT (\S+) (\S+) (\S+) (\S+) ;")

macro_active = False
current_pin = None
lef_ports = {}
pin_use = {}
with open(lef) as f:
    for line in f:
        s = line.strip()
        if s.startswith("MACRO "):
            macro_active = (s == "MACRO " + toplevel)
        elif macro_active:
            if s.startswith("ORIGIN "):
                lx, by = map(parse_fp3, origin_re.match(s).groups())
                if (lx, by) != (0, 0):
                    fail(f"LEF ORIGIN ({lx},{by}) != (0,0)")
            elif s.startswith("SIZE "):
                rx, ty = map(parse_fp3, size_re.match(s).groups())
                if (rx, ty) != (die_w, die_h):
                    fail(f"LEF SIZE ({rx},{ty}) != ({die_w},{die_h})")
            elif s.startswith("PIN "):
                current_pin = s.removeprefix("PIN ")
                lef_ports.setdefault(current_pin, [])
            elif current_pin and s.startswith("USE "):
                pin_use[current_pin] = s
            elif s == "PORT" and current_pin:
                s2 = next(f).strip()
                while s2.startswith("LAYER "):
                    lay = layer_re.match(s2).group(1)
                    s2 = next(f).strip()
                    while s2.startswith("RECT "):
                        lx, by, rx, ty = map(parse_fp3, rect_re.match(s2).groups())
                        lef_ports[current_pin].append((lay, lx, by, rx, ty))
                        s2 = next(f).strip()
                if s2 != "END":
                    fail(f"LEF syntax unexpected token '{s2}' inside PORT of {current_pin}")
            elif current_pin and s.startswith("END " + current_pin):
                current_pin = None

# Check all 43 signal pins
for pname, (dlay, dlx, dby, drx, dty) in sorted(def_pins.items()):
    if pname not in lef_ports or len(lef_ports[pname]) == 0:
        fail(f"Signal pin {pname} missing in LEF")
    elif len(lef_ports[pname]) != 1:
        fail(f"Signal pin {pname} has {len(lef_ports[pname])} rects in LEF (expected 1): {lef_ports[pname]}")
    else:
        llay, llx, lby, lrx, lty = lef_ports[pname][0]
        if (llay, llx, lby, lrx, lty) != (dlay, dlx, dby, drx, dty):
            fail(f"Signal pin {pname} mismatch: LEF={(llay, llx, lby, lrx, lty)} vs DEF={(dlay, dlx, dby, drx, dty)}")

# Check power pins in LEF
pwr_name = "VPWR" if "VPWR" in lef_ports else "VDPWR"
for pwr, expected_use in [(pwr_name, "USE POWER"), ("VGND", "USE GROUND")]:
    if pwr not in lef_ports or not lef_ports[pwr]:
        fail(f"Power pin {pwr} missing from LEF")
        continue
    if expected_use not in pin_use.get(pwr, ""):
        fail(f"Power pin {pwr} missing '{expected_use}' in LEF (got: {pin_use.get(pwr)})")
    for lay, lx, by, rx, ty in lef_ports[pwr]:
        if lay != "met4":
            fail(f"Power pin {pwr} has non-met4 rect on {lay}")
        if rx - lx < 1200:
            fail(f"Power pin {pwr} width {(rx-lx)/1000:.3f} < 1.2 um")
        if by > 10000:
            fail(f"Power pin {pwr} bottom {by/1000:.3f} > 10 um from bottom edge")
        if die_h - ty > 10000:
            fail(f"Power pin {pwr} top {(die_h-ty)/1000:.3f} > 10 um from top edge")
        if lx < 0 or rx > die_w or by < 0 or ty > die_h:
            fail(f"Power pin {pwr} rect outside die area")
print(f"PASS: LEF pins checked: {len(def_pins)} signal pins, {pwr_name}={len(lef_ports.get(pwr_name,[]))} rects, VGND={len(lef_ports.get('VGND',[]))} rects")

# Check overlapping pins in LEF
for (p1, r1s), (p2, r2s) in combinations(sorted(lef_ports.items()), 2):
    for lay1, lx1, by1, rx1, ty1 in r1s:
        for lay2, lx2, by2, rx2, ty2 in r2s:
            if lay1 == lay2 and not (rx1 < lx2 or rx2 < lx1 or ty1 < by2 or ty2 < by1):
                fail(f"Overlapping/abutting LEF pins: {p1} and {p2} on {lay1}")

# 6. Check GDS met4.pin (71/16) and met4.drawing (71/20) cover EVERY LEF port rect
m4_pin_li = layout.find_layer(71, 16)
m4_drw_li = layout.find_layer(71, 20)
m4_lbl_li = layout.find_layer(71, 5)
if m4_pin_li is None:
    fail("GDS missing met4.pin (71/16)")
else:
    reg_pin = pya.Region(top.shapes(m4_pin_li))
    reg_drw = pya.Region(top.shapes(m4_drw_li)) if m4_drw_li is not None else pya.Region()
    reg_pin.merge()
    reg_drw.merge()
    missing_pin = 0
    missing_drw = 0
    for pname, rects in sorted(lef_ports.items()):
        for lay, lx, by, rx, ty in rects:
            if lay != "met4":
                continue
            box = pya.Box(int(round(lx / dbu_nm)), int(round(by / dbu_nm)),
                          int(round(rx / dbu_nm)), int(round(ty / dbu_nm)))
            # Shrink by 1 nm like pin_check.py
            test_box = pya.Box(box.left + 1, box.bottom + 1, box.right - 1, box.top - 1)
            if not (pya.Region(test_box) - reg_pin).is_empty():
                fail(f"Port {pname} rect ({lx},{by})-({rx},{ty}) nm missing from GDS met4.pin (71/16)")
                missing_pin += 1
            if not (pya.Region(test_box) - reg_drw).is_empty():
                fail(f"Port {pname} rect ({lx},{by})-({rx},{ty}) nm missing from GDS met4.drawing (71/20)")
                missing_drw += 1
    if missing_pin == 0 and missing_drw == 0:
        print("PASS: Every LEF signal + power port rect covered by GDS met4.pin (71/16) AND met4.drawing (71/20)")

# Count met4.label (71/5) texts
if m4_lbl_li is not None:
    lbls = set()
    for sh in top.shapes(m4_lbl_li).each():
        if sh.is_text():
            lbls.add(sh.text.string)
    print(f"INFO: Top-level met4.label (71/5) unique labels = {len(lbls)} (VPWR={'VPWR' in lbls}, VGND={'VGND' in lbls}, clk={'clk' in lbls})")
else:
    fail("GDS missing met4.label (71/5)")

# 7. Power pin check on Verilog + LEF (exact mirror of precheck.py power_pin_check)
v_txt = open(verilog).read().replace("VPWR", "VDPWR")
v_txt = re.sub("//.*", "", v_txt)
v_txt = re.sub(r"/\*.*?\*/", "", v_txt, flags=(re.DOTALL | re.MULTILINE))
for pwr, expected in [("VGND", True), ("VDPWR", True), ("VAPWR", False)]:
    if (pwr in v_txt) != expected:
        fail(f"Verilog power_pin_check failed for {pwr} (expected={expected})")
print("PASS: Powered Verilog contains VPWR & VGND (and no VAPWR)")

if errors:
    print(f"\nSUMMARY: {len(errors)} FAILURE(S)")
    sys.exit(1)
else:
    print("\nSUMMARY: ALL GEOMETRY / PIN / BOUNDARY / LAYER / POWER CHECKS PASSED!")
    sys.exit(0)
