#!/usr/bin/env bash
#==============================================================================
# End-to-End Cadence DDI261 (Genus 26.1 + Innovus 26.1) Bring-Up Flow
# Target: Tiny Tapeout SKY130A Pure-Digital 3x2 (tt_um_asd861_tiny_isp)
#==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

export CDS_LIC_FILE="${CDS_LIC_FILE:-2101@ece-lic-11.ece.ncsu.edu}"
export DDI_BIN="${DDI_BIN:-/mnt/apps/public/COE/cadence_apps/DDI261/bin}"
export PDK_ROOT="${PDK_ROOT:-/mnt/designkits/sky130/dk_open/share/pdk}"

export DESIGN_NAME="${DESIGN_NAME:-tt_um_asd861_tiny_isp}"
export RTL_FILES="${RTL_FILES:-${ROOT_DIR}/src/project.v}"
export SDC_FILE="${SDC_FILE:-${SCRIPT_DIR}/constraints.sdc}"
export TEMPLATE_DEF="${TEMPLATE_DEF:-${SCRIPT_DIR}/templates/tt_block_3x2_pg.def}"
export STREAM_MAP="${STREAM_MAP:-${SCRIPT_DIR}/sky130_tt_streamout.map}"
export WORK_DIR="${WORK_DIR:-${SCRIPT_DIR}/work}"
export OUT_DIR="${OUT_DIR:-${SCRIPT_DIR}/work/out}"
export PUBLISH_TO_REPO="${PUBLISH_TO_REPO:-1}"
export ENABLE_HDLL="${ENABLE_HDLL:-1}"
export ALLOW_HDLL_IN_SYNTH="${ALLOW_HDLL_IN_SYNTH:-1}"

mkdir -p "${WORK_DIR}/logs" "${OUT_DIR}"
cd "${ROOT_DIR}"

if [ "${SKIP_SYNTH:-0}" != "1" ]; then
    echo "=== [1/2] Running Cadence Genus 26.1 Synthesis ==="
    "${DDI_BIN}/genus" -batch -no_gui \
        -log "${WORK_DIR}/logs/genus" \
        -files "${SCRIPT_DIR}/genus_synth.tcl" \
        </dev/null 2>&1 | tee "${WORK_DIR}/logs/genus_stdout.log"
else
    echo "=== [1/2] Skipping Genus Synthesis (SKIP_SYNTH=1) ==="
fi

echo "=== [2/2] Running Cadence Innovus 26.1 Place & Route ==="
"${DDI_BIN}/innovus" -legacy_ui -no_gui -batch \
    -log "${WORK_DIR}/logs/innovus" \
    -files "${SCRIPT_DIR}/innovus_pnr.tcl" \
    </dev/null 2>&1 | tee "${WORK_DIR}/logs/innovus_stdout.log"

if [ "${PUBLISH_TO_REPO}" = "1" ]; then
    mkdir -p "${ROOT_DIR}/gds" "${ROOT_DIR}/lef" "${ROOT_DIR}/gl"
    cp -f "${OUT_DIR}/${DESIGN_NAME}.gds" "${ROOT_DIR}/gds/${DESIGN_NAME}.gds"
    cp -f "${OUT_DIR}/${DESIGN_NAME}.lef" "${ROOT_DIR}/lef/${DESIGN_NAME}.lef"
    cp -f "${OUT_DIR}/${DESIGN_NAME}.v"   "${ROOT_DIR}/gl/${DESIGN_NAME}.v"
fi

echo "=== Flow Finished ==="
ls -lh "${OUT_DIR}/${DESIGN_NAME}.gds" "${OUT_DIR}/${DESIGN_NAME}.lef" "${OUT_DIR}/${DESIGN_NAME}.v"
