# Cadence Innovus MMMC (Multi-Mode Multi-Corner) Setup for SKY130A
# Supports both sky130_fd_sc_hd (RVT) and sky130_fd_sc_hdll (HVT) multi-Vt libraries.

set PDK_ROOT [expr {[info exists ::env(PDK_ROOT)] ? $::env(PDK_ROOT) : "/mnt/designkits/sky130/dk_open/share/pdk"}]
set HD_LIB_DIR   "${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hd/lib"
set HDLL_LIB_DIR "${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hdll/lib"
set CAPTABLE     "${PDK_ROOT}/skywater-130nm-adk/view-standard/rtk-typical.captable"
set SDC_FILE     [expr {[info exists ::env(SDC_FILE)] ? $::env(SDC_FILE) : "pnr/constraints.sdc"}]
set ENABLE_HDLL  [expr {[info exists ::env(ENABLE_HDLL)] ? $::env(ENABLE_HDLL) : 1}]

set libs_ss [list "${HD_LIB_DIR}/sky130_fd_sc_hd__ss_100C_1v60.lib"]
set libs_tt [list "${HD_LIB_DIR}/sky130_fd_sc_hd__tt_025C_1v80.lib"]
set libs_ff [list "${HD_LIB_DIR}/sky130_fd_sc_hd__ff_n40C_1v95.lib"]

if {$ENABLE_HDLL} {
    lappend libs_ss "${HDLL_LIB_DIR}/sky130_fd_sc_hdll__ss_100C_1v60.lib"
    lappend libs_tt "${HDLL_LIB_DIR}/sky130_fd_sc_hdll__tt_025C_1v80.lib"
    lappend libs_ff "${HDLL_LIB_DIR}/sky130_fd_sc_hdll__ff_n40C_1v95.lib"
}

create_library_set -name lib_ss_100c_1v60 -timing $libs_ss
create_library_set -name lib_tt_025c_1v80 -timing $libs_tt
create_library_set -name lib_ff_n40c_1v95 -timing $libs_ff

create_op_cond -name op_ss -library_file "${HD_LIB_DIR}/sky130_fd_sc_hd__ss_100C_1v60.lib" -P 1.0 -V 1.60 -T 100.0
create_op_cond -name op_tt -library_file "${HD_LIB_DIR}/sky130_fd_sc_hd__tt_025C_1v80.lib" -P 1.0 -V 1.80 -T 25.0
create_op_cond -name op_ff -library_file "${HD_LIB_DIR}/sky130_fd_sc_hd__ff_n40C_1v95.lib" -P 1.0 -V 1.95 -T -40.0

create_rc_corner -name rc_typ -T 25.0  -cap_table $CAPTABLE
create_rc_corner -name rc_max -T 100.0 -cap_table $CAPTABLE
create_rc_corner -name rc_min -T -40.0 -cap_table $CAPTABLE

create_delay_corner -name dc_ss -library_set lib_ss_100c_1v60 -opcond op_ss -rc_corner rc_max
create_delay_corner -name dc_tt -library_set lib_tt_025c_1v80 -opcond op_tt -rc_corner rc_typ
create_delay_corner -name dc_ff -library_set lib_ff_n40c_1v95 -opcond op_ff -rc_corner rc_min

create_constraint_mode -name cm_func -sdc_files [list $SDC_FILE]

create_analysis_view -name av_setup_ss -constraint_mode cm_func -delay_corner dc_ss
create_analysis_view -name av_typ_tt   -constraint_mode cm_func -delay_corner dc_tt
create_analysis_view -name av_hold_ff  -constraint_mode cm_func -delay_corner dc_ff

set_analysis_view -setup [list av_setup_ss av_typ_tt] -hold [list av_hold_ff av_typ_tt]
