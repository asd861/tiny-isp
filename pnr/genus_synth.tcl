#==============================================================================
# Cadence Genus 26.1 (Stylus Common UI) Synthesis Script for Tiny Tapeout SKY130A
# Target: tt_um_asd861_tiny_isp (sky130_fd_sc_hd + optional sky130_fd_sc_hdll)
#==============================================================================

set DESIGN_NAME [expr {[info exists ::env(DESIGN_NAME)] ? $::env(DESIGN_NAME) : "tt_um_asd861_tiny_isp"}]
set RTL_FILES   [expr {[info exists ::env(RTL_FILES)]   ? $::env(RTL_FILES)   : "src/project.v"}]
set SDC_FILE    [expr {[info exists ::env(SDC_FILE)]    ? $::env(SDC_FILE)    : "pnr/constraints.sdc"}]
set PDK_ROOT    [expr {[info exists ::env(PDK_ROOT)]    ? $::env(PDK_ROOT)    : "/mnt/designkits/sky130/dk_open/share/pdk"}]
set WORK_DIR    [expr {[info exists ::env(WORK_DIR)]    ? $::env(WORK_DIR)    : "pnr/work"}]
set ENABLE_HDLL [expr {[info exists ::env(ENABLE_HDLL)] ? $::env(ENABLE_HDLL) : 1}]
set ALLOW_HDLL_IN_SYNTH [expr {[info exists ::env(ALLOW_HDLL_IN_SYNTH)] ? $::env(ALLOW_HDLL_IN_SYNTH) : 1}]

file mkdir "${WORK_DIR}/syn"
file mkdir "${WORK_DIR}/reports"

set_db max_cpus_per_server 4
set_db information_level 2
set_db hdl_track_filename_row_col true
set_db hdl_array_naming_style %s_%d
set_db hdl_bus_wire_naming_style %s_%d

#------------------------------------------------------------------------------
# 1. Load SKY130A Timing & Physical Libraries
#------------------------------------------------------------------------------
set HD_DIR   "${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hd"
set HDLL_DIR "${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hdll"
set ADK_DIR  "${PDK_ROOT}/skywater-130nm-adk/view-standard"

# Synthesize against slow corner (SS 100C 1.60V) for guaranteed setup margin
set lib_list [list "${HD_DIR}/lib/sky130_fd_sc_hd__ss_100C_1v60.lib"]
set lef_list [list "${ADK_DIR}/rtk-tech.lef" "${HD_DIR}/lef/sky130_fd_sc_hd.lef"]

if {$ENABLE_HDLL} {
    lappend lib_list "${HDLL_DIR}/lib/sky130_fd_sc_hdll__ss_100C_1v60.lib"
    lappend lef_list "${HDLL_DIR}/lef/sky130_fd_sc_hdll.lef"
}

puts "INFO: Genus version = [get_db program_version]"
puts "INFO: Loading timing libraries: $lib_list"
set_db library $lib_list
puts "INFO: Loading LEF libraries: $lef_list"
set_db lef_library $lef_list

if {[file exists "${ADK_DIR}/rtk-typical.captable"]} {
    set_db cap_table_file "${ADK_DIR}/rtk-typical.captable"
}

#------------------------------------------------------------------------------
# 2. Restrict DRC-Excluded / Special Cells (OpenLane SKY130A verified list)
#------------------------------------------------------------------------------
set dont_use_patterns [list \
    "*__lpflow_*" \
    "*__probe_*" \
    "*__probec_*" \
    "*__dly*" \
    "*__clkdly*" \
    "*__a2111oi_0" \
    "*__a21boi_0" \
    "*__and2_0" \
    "*__o21ai_0" \
    "*__o311ai_0" \
    "*__or2_0" \
    "*__buf_16" \
    "*__fa_4" \
    "*__mux4_4" \
    "*__muxb16to1_4" \
    "*__xor3_*" \
    "*__xnor3_*" \
    "*__einv*" \
    "*__ebuf*" \
    "*__macro_sparecell" \
    "*__sdf*" \
    "*__sedf*" \
    "*__dl*" \
    "*__sdl*" \
    "*__inputiso*" \
    "*__isobuf*" \
    "*__diode_*" \
    "*__decap_*" \
    "*__fill_*" \
    "*__tap*" \
]

foreach pat $dont_use_patterns {
    set cells [get_db lib_cells -if {.base_name == $pat}]
    if {[llength $cells] > 0} {
        set_db $cells .avoid true
    }
}

if {$ENABLE_HDLL && !$ALLOW_HDLL_IN_SYNTH} {
    puts "INFO: sky130_fd_sc_hdll loaded for verification, marking avoid=true during synth"
    set hdll_cells [get_db lib_cells -if {.base_name == sky130_fd_sc_hdll__*}]
    if {[llength $hdll_cells] > 0} {
        set_db $hdll_cells .avoid true
    }
}

# Verify both libraries loaded cleanly
set n_hd   [llength [get_db lib_cells -if {.base_name == sky130_fd_sc_hd__*}]]
set n_hdll [llength [get_db lib_cells -if {.base_name == sky130_fd_sc_hdll__*}]]
puts "INFO: Loaded lib_cells: sky130_fd_sc_hd=$n_hd, sky130_fd_sc_hdll=$n_hdll"

# Prevent assign statements and force tie-cell usage
set_db remove_assigns true
set_db use_tiehilo_for_const duplicate

#------------------------------------------------------------------------------
# 3. Read RTL, Elaborate, Constrain, Synthesize
#------------------------------------------------------------------------------
read_hdl -sv $RTL_FILES
elaborate $DESIGN_NAME
check_design -unresolved

read_sdc $SDC_FILE

set_db syn_generic_effort medium
set_db syn_map_effort high
set_db syn_opt_effort high

syn_generic
syn_map
syn_opt

# Ensure no assign statements remain in the mapped netlist
remove_assigns_without_optimization -dont_skip_unconstrained_paths

#------------------------------------------------------------------------------
# 4. Reports & Netlist Export
#------------------------------------------------------------------------------
report_area   > "${WORK_DIR}/reports/syn_area.rpt"
report_gates  > "${WORK_DIR}/reports/syn_gates.rpt"
report_timing > "${WORK_DIR}/reports/syn_timing.rpt"
report_power  > "${WORK_DIR}/reports/syn_power.rpt"
report_qor    > "${WORK_DIR}/reports/syn_qor.rpt"

write_hdl > "${WORK_DIR}/syn/${DESIGN_NAME}.syn.v"
write_sdc > "${WORK_DIR}/syn/${DESIGN_NAME}.syn.sdc"

puts "INFO: Genus synthesis complete -> ${WORK_DIR}/syn/${DESIGN_NAME}.syn.v"
exit
