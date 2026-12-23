#!/usr/bin/env bash
#==============================================================================
# Local Tiny Tapeout SKY130A Precheck Verification Suite
# Runs official tt-support-tools Magic DRC, Magic LEF read, KLayout DRC decks
# (FEOL, BEOL, offgrid, pin_label, zero_area, nwell_urpm/hvtp/lvtn, special_cl)
# plus exact geometry/pin/boundary/layer/cell-name/power-pin checks!
#==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONDA_BIN="/mnt/designkits/sky130/tools/miniconda/envs/ncsu-sky130/bin"
export PATH="${CONDA_BIN}:${PATH}"
export PDK_ROOT="${PDK_ROOT:-/mnt/designkits/sky130/dk_open/share/pdk}"
export PDK="sky130A"

DESIGN_NAME="${DESIGN_NAME:-tt_um_asd861_tiny_isp}"
GDS_FILE="${GDS_FILE:-${ROOT_DIR}/gds/${DESIGN_NAME}.gds}"
LEF_FILE="${LEF_FILE:-${ROOT_DIR}/lef/${DESIGN_NAME}.lef}"
VERILOG_FILE="${VERILOG_FILE:-${ROOT_DIR}/gl/${DESIGN_NAME}.v}"
DEF_FILE="${DEF_FILE:-${SCRIPT_DIR}/templates/tt_block_3x2_pg.def}"
TT_TOOLS="${TT_TOOLS:-${ROOT_DIR}/tt}"
PRECHECK_DIR="${TT_TOOLS}/precheck"
RPT_DIR="${RPT_DIR:-${SCRIPT_DIR}/work/precheck_reports}"

mkdir -p "${RPT_DIR}"

FAILS=0
run_check() {
    local name="$1"
    shift
    echo ""
    echo "================================================================"
    echo "CHECK: ${name}"
    echo "================================================================"
    if "$@"; then
        echo ">>> [PASS] ${name}"
    else
        echo ">>> [FAIL] ${name}"
        FAILS=$((FAILS + 1))
    fi
}

check_rdb_zero() {
    local xml_file="$1"
    python3 - "${xml_file}" <<'PY'
import sys, xml.etree.ElementTree as ET
path = sys.argv[1]
tree = ET.parse(path)
items = tree.findall(".//item")
print(f"RDB {path}: {len(items)} violation item(s)")
if items:
    cats = {}
    for it in items:
        c = it.findtext("category", default="unknown")
        cats[c] = cats.get(c, 0) + 1
    for c, n in sorted(cats.items()):
        print(f"  {c}: {n}")
    sys.exit(1)
PY
}

# 1. Geometry / Pin / Boundary / Layer / Cell-name / Power-pin check
run_check "TT Geometry, Pin, Boundary, Layer, Cell-Name, Power-Pin" \
    klayout -b -r "${SCRIPT_DIR}/check_tt_geometry.py" \
        -rd gds="${GDS_FILE}" \
        -rd lef="${LEF_FILE}" \
        -rd verilog="${VERILOG_FILE}" \
        -rd def_file="${DEF_FILE}" \
        -rd toplevel="${DESIGN_NAME}" \
        -rd pdk_root="${PDK_ROOT}" \
        -rd tt_tools="${TT_TOOLS}"

# 2. Magic LEF read
run_check "Magic LEF read" bash -c "
    out=\$(magic -noconsole -dnull -rcfile '${PDK_ROOT}/sky130A/libs.tech/magic/sky130A.magicrc' \
        '${PRECHECK_DIR}/magic_lef_read.tcl' \
        '${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hd/techlef/sky130_fd_sc_hd__nom.tlef' \
        '${LEF_FILE}' '${DESIGN_NAME}' </dev/null 2>&1)
    echo \"\$out\"
    if echo \"\$out\" | grep -qE 'LEF read.*\(Error\)|LEF shapes extend to '; then exit 1; fi
"

# 3. Magic DRC
run_check "Magic DRC" bash -c "
    out=\$(magic -noconsole -dnull -rcfile '${PDK_ROOT}/sky130A/libs.tech/magic/sky130A.magicrc' \
        '${PRECHECK_DIR}/magic_drc.tcl' \
        '${GDS_FILE}' '${DESIGN_NAME}' '${PDK_ROOT}' \
        '${RPT_DIR}/magic_drc.txt' '${RPT_DIR}/magic_drc.mag' </dev/null 2>&1)
    echo \"\$out\"
    cat '${RPT_DIR}/magic_drc.txt' | tail -n 20
    if echo \"\$out\" | grep -qE 'Error while reading cell|\[ERROR\]:'; then exit 1; fi
"

# 4. KLayout FEOL
run_check "KLayout FEOL" bash -c "
    klayout -b -r '${PRECHECK_DIR}/tech-files/sky130A_mr.drc' \
        -rd feol=true -rd input='${GDS_FILE}' -rd thr=1 \
        -rd report='${RPT_DIR}/drc_feol.xml' -rd report_file='${RPT_DIR}/drc_feol.xml'
    $(declare -f check_rdb_zero); check_rdb_zero '${RPT_DIR}/drc_feol.xml'
"

# 5. KLayout BEOL
run_check "KLayout BEOL" bash -c "
    klayout -b -r '${PRECHECK_DIR}/tech-files/sky130A_mr.drc' \
        -rd beol=true -rd input='${GDS_FILE}' -rd thr=1 \
        -rd report='${RPT_DIR}/drc_beol.xml' -rd report_file='${RPT_DIR}/drc_beol.xml'
    $(declare -f check_rdb_zero); check_rdb_zero '${RPT_DIR}/drc_beol.xml'
"

# 6. KLayout offgrid
run_check "KLayout offgrid" bash -c "
    klayout -b -r '${PRECHECK_DIR}/tech-files/sky130A_mr.drc' \
        -rd offgrid=true -rd input='${GDS_FILE}' -rd thr=1 \
        -rd report='${RPT_DIR}/drc_offgrid.xml' -rd report_file='${RPT_DIR}/drc_offgrid.xml'
    $(declare -f check_rdb_zero); check_rdb_zero '${RPT_DIR}/drc_offgrid.xml'
"

# 7. KLayout pin_label_purposes_overlapping_drawing
run_check "KLayout pin label overlapping drawing" bash -c "
    klayout -b -r '${PRECHECK_DIR}/tech-files/pin_label_purposes_overlapping_drawing.rb.drc' \
        -rd pin_label_purposes_overlapping_drawing=true -rd input='${GDS_FILE}' -rd thr=1 \
        -rd report='${RPT_DIR}/drc_pin_label.xml' -rd report_file='${RPT_DIR}/drc_pin_label.xml'
    $(declare -f check_rdb_zero); check_rdb_zero '${RPT_DIR}/drc_pin_label.xml'
"

# 8. KLayout zero_area
run_check "KLayout zero area" bash -c "
    klayout -b -r '${PRECHECK_DIR}/tech-files/zeroarea.rb.drc' \
        -rd zero_area=true -rd input='${GDS_FILE}' -rd thr=1 \
        -rd report='${RPT_DIR}/drc_zero_area.xml' -rd report_file='${RPT_DIR}/drc_zero_area.xml'
    $(declare -f check_rdb_zero); check_rdb_zero '${RPT_DIR}/drc_zero_area.xml'
"

# 9. KLayout urpm/hvtp/lvtn nwell checks & special CL check
for pair in "nwell_urpm:nwell_urpm.drc" "nwell_hvtp:nwell_hvtp.drc" "nwell_lvtn:nwell_lvtn.drc" "special_cl:sky130_special_cl.drc"; do
    chk="${pair%%:*}"
    scr="${pair##*:}"
    run_check "KLayout ${chk}" bash -c "
        klayout -b -r '${PRECHECK_DIR}/tech-files/${scr}' \
            -rd ${chk}=true -rd input='${GDS_FILE}' -rd thr=4 -rd top_cell='${DESIGN_NAME}' \
            -rd report='${RPT_DIR}/drc_${chk}.xml' -rd report_file='${RPT_DIR}/drc_${chk}.xml'
        $(declare -f check_rdb_zero); check_rdb_zero '${RPT_DIR}/drc_${chk}.xml'
    "
done

echo ""
echo "================================================================"
if [ "${FAILS}" -eq 0 ]; then
    echo "ALL LOCAL TINY TAPEOUT PRECHECKS PASSED (0 FAILURES)!"
    exit 0
else
    echo "LOCAL PRECHECK HAD ${FAILS} FAILURE(S)."
    exit 1
fi
