#==============================================================================
# Cadence Innovus 26.1 (-legacy_ui) P&R Script for Tiny Tapeout SKY130A (3x2)
# Target: tt_um_asd861_tiny_isp
#
# Strict Tiny Tapeout Precheck Compliance:
#   - Exact DIEAREA (0, 0) - (508.76, 225.76) from tt_block_3x2_pg.def
#   - Exact 43 signal pin geometries on met4 matching tt_block_3x2_pg.def
#   - ZERO met5 / via4 shapes anywhere (max routing layer = met4)
#   - Vertical met4 VPWR/VGND stripes >= 1.2 um wide (1.6 um), reaching within
#     10 um of bottom and top edges (y = 4.00 .. 221.76 um), clear of signal pins
#   - GDS merged with real sky130_fd_sc_hd.gds (+ sky130_fd_sc_hdll.gds)
#   - Exact prBoundary.boundary (235/4) rectangle (0,0)-(508.76,225.76)
#   - LEF abstract with exact MACRO, ORIGIN 0 0, SIZE 508.760 BY 225.760,
#     USE POWER / USE GROUND, clean for Magic LEF read & pin_check.py
#   - Powered Verilog netlist with VPWR & VGND ports
#==============================================================================

set DESIGN_NAME  [expr {[info exists ::env(DESIGN_NAME)]  ? $::env(DESIGN_NAME)  : "tt_um_asd861_tiny_isp"}]
set PDK_ROOT     [expr {[info exists ::env(PDK_ROOT)]     ? $::env(PDK_ROOT)     : "/mnt/designkits/sky130/dk_open/share/pdk"}]
set WORK_DIR     [expr {[info exists ::env(WORK_DIR)]     ? $::env(WORK_DIR)     : "pnr/work"}]
set OUT_DIR      [expr {[info exists ::env(OUT_DIR)]      ? $::env(OUT_DIR)      : "pnr/work/out"}]
set TEMPLATE_DEF [expr {[info exists ::env(TEMPLATE_DEF)] ? $::env(TEMPLATE_DEF) : "pnr/templates/tt_block_3x2_pg.def"}]
set STREAM_MAP   [expr {[info exists ::env(STREAM_MAP)]   ? $::env(STREAM_MAP)   : "pnr/sky130_tt_streamout.map"}]
set ENABLE_HDLL  [expr {[info exists ::env(ENABLE_HDLL)]  ? $::env(ENABLE_HDLL)  : 1}]

file mkdir "${WORK_DIR}/pnr"
file mkdir "${WORK_DIR}/reports"
file mkdir "${OUT_DIR}"

setMultiCpuUsage -localCpu 4

set HD_DIR   "${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hd"
set HDLL_DIR "${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hdll"
set ADK_DIR  "${PDK_ROOT}/skywater-130nm-adk/view-standard"

#------------------------------------------------------------------------------
# 1. Design Initialization
#------------------------------------------------------------------------------
set init_verilog "${WORK_DIR}/syn/${DESIGN_NAME}.syn.v"
set init_top_cell $DESIGN_NAME
set init_pwr_net "VPWR"
set init_gnd_net "VGND"
set init_mmmc_file "pnr/mmmc.tcl"
set init_no_new_assigns 1

set lef_list [list \
    "${ADK_DIR}/rtk-tech.lef" \
    "${HD_DIR}/lef/sky130_fd_sc_hd.lef" \
]
set gds_merge_list [list "${HD_DIR}/gds/sky130_fd_sc_hd.gds"]

if {$ENABLE_HDLL} {
    lappend lef_list "${HDLL_DIR}/lef/sky130_fd_sc_hdll.lef"
    lappend gds_merge_list "${HDLL_DIR}/gds/sky130_fd_sc_hdll.gds"
}
set init_lef_file $lef_list

init_design

puts "INFO: Innovus version = [getVersion]"
puts "INFO: Routing layers = [dbGet head.layers.name]"

setDesignMode -process 130
setDesignMode -topRoutingLayer met4
setDesignMode -bottomRoutingLayer met1
setMaxRouteLayer 5
setRouteMode -earlyGlobalMinRouteLayer 2 -earlyGlobalMaxRouteLayer 5
setNanoRouteMode -routeBottomRoutingLayer 2 -routeTopRoutingLayer 5

# Remove any assign statements cleanly
remove_assigns -buffering

# Apply SKY130 dont_use restrictions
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
]
foreach pat $dont_use_patterns {
    set cells [get_lib_cells -quiet $pat]
    if {[sizeof_collection $cells] > 0} {
        foreach_in_collection c $cells {
            setDontUse [get_object_name $c] true
        }
    }
}

#------------------------------------------------------------------------------
# 2. Floorplan & Exact Pin Import from Official tt_block_3x2_pg.def
#------------------------------------------------------------------------------
# Parse DIEAREA directly from TEMPLATE_DEF so this script works for 2x2/3x2/4x2!
set fp_in [open $TEMPLATE_DEF r]
set def_text [read $fp_in]
close $fp_in

if {![regexp {UNITS DISTANCE MICRONS (\d+)\s*;} $def_text -> def_dbu]} {
    error "Could not parse UNITS DISTANCE MICRONS from $TEMPLATE_DEF"
}
if {![regexp {DIEAREA\s*\(\s*(\d+)\s+(\d+)\s*\)\s*\(\s*(\d+)\s+(\d+)\s*\)\s*;} $def_text -> d_lx d_by d_rx d_ty]} {
    error "Could not parse DIEAREA from $TEMPLATE_DEF"
}
set DIE_W [expr {double($d_rx) / double($def_dbu)}]
set DIE_H [expr {double($d_ty) / double($def_dbu)}]
puts [format "INFO: Template DIEAREA = (0, 0) - (%.3f, %.3f) um" $DIE_W $DIE_H]

# Core margins snapped to unithd site (0.46 um X, 2.72 um Y):
#   X margin = 12 * 0.46 = 5.52 um (keeps nwell/met1 well inside die boundary)
#   Y margin =  2 * 2.72 = 5.44 um (keeps stdcells clear of top met4 signal pins)
set CORE_LX 5.52
set CORE_BY 5.44
set CORE_RX [expr {$DIE_W - 5.52}]
set CORE_TY [expr {$DIE_H - 5.44}]

floorPlan -site unithd -b 0 0 $DIE_W $DIE_H 0 0 $DIE_W $DIE_H $CORE_LX $CORE_BY $CORE_RX $CORE_TY

# Generate pin-only DEF copy with DESIGN_NAME patched and import exact pins
regsub {DESIGN\s+\S+\s*;} $def_text "DESIGN ${DESIGN_NAME} ;" patched_def
set patched_def_path "${WORK_DIR}/pnr/tt_pins_patched.def"
set fp_out [open $patched_def_path w]
puts -nonewline $fp_out $patched_def
close $fp_out

defIn $patched_def_path

# Lock all imported signal pins as FIXED so placement/routing never alters them
foreach term [dbGet top.terms] {
    dbSet ${term}.pStatus fixed
}

# Re-verify routing tracks aligned to SKY130 pitches
add_tracks -honor_pitch

#------------------------------------------------------------------------------
# 3. Global Power/Ground Connections, Endcaps & Well Taps
#------------------------------------------------------------------------------
clearGlobalNets
globalNetConnect VPWR -type pgpin -pin VPWR -inst * -override
globalNetConnect VPWR -type pgpin -pin VPB  -inst * -override
globalNetConnect VGND -type pgpin -pin VGND -inst * -override
globalNetConnect VGND -type pgpin -pin VNB  -inst * -override
globalNetConnect VPWR -type tiehi -inst * -override
globalNetConnect VGND -type tielo -inst * -override
globalNetConnect VPWR -type net -net VPWR
globalNetConnect VGND -type net -net VGND

# Add endcaps on row ends and checkerboard well taps (SKY130 max tap distance = 15 um)
setEndCapMode -reset
setEndCapMode -leftEdge sky130_fd_sc_hd__decap_3 -rightEdge sky130_fd_sc_hd__decap_3
addEndCap -prefix ENDCAP

addWellTap -cell sky130_fd_sc_hd__tapvpwrvgnd_1 \
           -prefix WELLTAP \
           -cellInterval 13 \
           -inRowOffset 2 \
           -checkerboard

verifyWellTap -cells sky130_fd_sc_hd__tapvpwrvgnd_1 \
              -rule 13 \
              -report "${WORK_DIR}/reports/welltap.rpt"

#------------------------------------------------------------------------------
# 4. Power Grid (met1 rails + vertical met4 stripes, ZERO met5!)
#------------------------------------------------------------------------------
# 4a. Route horizontal met1 stdcell rails across core rows
sroute -nets {VPWR VGND} \
       -connect {corePin} \
       -layerChangeRange {met1 met1} \
       -blockPinTarget {nearestTarget} \
       -corePinTarget {firstAfterRowEnd} \
       -allowJogging 0 \
       -allowLayerChange 0 \
       -crossoverViaLayerRange {met1 met4} \
       -targetViaLayerRange {met1 met4}

# 4b. Add vertical met4 VPWR/VGND stripes:
#     - Width = 1.60 um (>= 1.20 um TT minimum)
#     - Spacing = 1.60 um between VPWR and VGND
#     - Span Y = [4.00, DIE_H - 4.00] um:
#         * Within 4.00 um <= 10.0 um of both bottom and top edges (TT requirement)
#         * 3.00 um clear below top met4 signal pins at [DIE_H - 1.00, DIE_H]
#     - Stacked vias dropped automatically down to met1 rails (via3->met3->via2->met2->via->met1)
set STRIPE_Y1 4.00
set STRIPE_Y2 [expr {$DIE_H - 4.00}]
set STRIPE_X1 14.00
set STRIPE_X2 [expr {$DIE_W - 14.00}]

setAddStripeMode -reset
setAddStripeMode -stacked_via_bottom_layer met1 \
                 -stacked_via_top_layer met4 \
                 -via_using_exact_crossover_size 1 \
                 -orthogonal_only true \
                 -ignore_nondefault_domains true

addStripe -nets {VPWR VGND} \
          -layer met4 \
          -direction vertical \
          -width 1.60 \
          -spacing 1.60 \
          -set_to_set_distance 48.0 \
          -start_from left \
          -start_offset 0.0 \
          -area [list $STRIPE_X1 $STRIPE_Y1 $STRIPE_X2 $STRIPE_Y2] \
          -merge_stripes_value 0.5 \
          -create_pins 0

# 4c. Create explicit top-level PG pins on every vertical met4 stripe
#     so write_lef_abstract AND streamOut emit exact matching met4.pin/drawing/label!
set pg_pin_count 0
foreach pg_net {VPWR VGND} {
    set swires [dbGet -p2 top.nets.sWires.layer.name met4]
    foreach sw $swires {
        set net_name [dbGet ${sw}.net.name]
        if {$net_name eq $pg_net} {
            set box [dbGet ${sw}.box]
            set lx [lindex $box 0 0]
            set by [lindex $box 0 1]
            set rx [lindex $box 0 2]
            set ty [lindex $box 0 3]
            set w  [expr {$rx - $lx}]
            set h  [expr {$ty - $by}]
            # Only promote full-height vertical stripes (>= 1.2 um wide, >= 100 um tall)
            if {$w >= 1.20 && $h >= 100.0} {
                createPGPin $pg_net -net $pg_net -geom met4 $lx $by $rx $ty
                incr pg_pin_count
                puts [format "INFO: Created PGPin %-4s met4 (%.3f %.3f %.3f %.3f)" $pg_net $lx $by $rx $ty]
            }
        }
    }
}
puts "INFO: Total vertical met4 PG pins created = $pg_pin_count"

# Keep signal routing off the very outer 0.5 um of top/bottom/sides to guarantee
# zero shapes outside die boundary
createRouteBlk -box [list 0 0 $DIE_W 1.0] -layer {li1 met1 met2 met3 met4}
createRouteBlk -box [list 0 0 1.0 $DIE_H] -layer {li1 met1 met2 met3 met4}
createRouteBlk -box [list [expr {$DIE_W - 1.0}] 0 $DIE_W $DIE_H] -layer {li1 met1 met2 met3 met4}

#------------------------------------------------------------------------------
# 5. Placement, Tie Cells, CTS, Routing & Post-Route Optimization
#------------------------------------------------------------------------------
setPlaceMode -reset
setPlaceMode -place_global_place_io_pins false
setPlaceMode -place_detail_legalization_inst_gap 1

place_opt_design

# Insert tie-high / tie-low cells (if any constant nets remain after Genus)
setTieHiLoMode -reset
setTieHiLoMode -cell {sky130_fd_sc_hd__conb_1} -maxFanout 10 -maxDistance 50
addTieHiLo -cell sky130_fd_sc_hd__conb_1 -prefix TIE

# Clock Tree Synthesis (Innovus 26.1 PODv2 uses clock_opt_design; met2..met4 only)
set_ccopt_property buffer_cells {sky130_fd_sc_hd__clkbuf_2 sky130_fd_sc_hd__clkbuf_4 sky130_fd_sc_hd__clkbuf_8}
set_ccopt_property inverter_cells {sky130_fd_sc_hd__clkinv_2 sky130_fd_sc_hd__clkinv_4 sky130_fd_sc_hd__clkinv_8}
set_ccopt_property route_type_autotrim false
create_route_type -name clk_route -top_preferred_layer met4 -bottom_preferred_layer met2
set_ccopt_property route_type clk_route -net_type trunk
set_ccopt_property route_type clk_route -net_type leaf
clock_opt_design
saveDesign "${WORK_DIR}/pnr/post_cts.enc"

# Detailed Routing (met1..met4 ONLY, antenna diode insertion enabled)
setNanoRouteMode -reset
setNanoRouteMode -routeBottomRoutingLayer 2
setNanoRouteMode -routeTopRoutingLayer 5
setNanoRouteMode -routeWithTimingDriven true
setNanoRouteMode -routeWithSiDriven false
setNanoRouteMode -drouteFixAntenna true
setNanoRouteMode -routeInsertAntennaDiode true
setNanoRouteMode -routeAntennaCellName "sky130_fd_sc_hd__diode_2"
setNanoRouteMode -drouteUseMultiCutViaEffort medium
setNanoRouteMode -drouteEndIteration 20

routeDesign

# Post-route setup & hold optimization (PODv2-compatible)
setAnalysisMode -analysisType onChipVariation -cppr both
if {[catch {optDesign -postRoute -setup} err]} {
    puts "WARN: optDesign -postRoute -setup returned: $err; trying route_opt_design"
    catch {route_opt_design}
}
if {[catch {optDesign -postRoute -hold} err]} {
    puts "WARN: optDesign -postRoute -hold returned: $err"
}
saveDesign "${WORK_DIR}/pnr/post_route.enc"

#------------------------------------------------------------------------------
# 6. Decap & Filler Insertion + Final ECO / Verification
#------------------------------------------------------------------------------
# Re-apply global net connections for newly added CTS/opt/diode cells
globalNetConnect VPWR -type pgpin -pin VPWR -inst * -override
globalNetConnect VPWR -type pgpin -pin VPB  -inst * -override
globalNetConnect VGND -type pgpin -pin VGND -inst * -override
globalNetConnect VGND -type pgpin -pin VNB  -inst * -override

setFillerMode -core { \
    sky130_fd_sc_hd__decap_12 \
    sky130_fd_sc_hd__decap_8 \
    sky130_fd_sc_hd__decap_6 \
    sky130_fd_sc_hd__decap_4 \
    sky130_fd_sc_hd__decap_3 \
    sky130_fd_sc_hd__fill_8 \
    sky130_fd_sc_hd__fill_4 \
    sky130_fd_sc_hd__fill_2 \
    sky130_fd_sc_hd__fill_1 \
} -corePrefix FILL -doDRC true
addFiller

# Final global net connect for fillers/decaps
globalNetConnect VPWR -type pgpin -pin VPWR -inst * -override
globalNetConnect VPWR -type pgpin -pin VPB  -inst * -override
globalNetConnect VGND -type pgpin -pin VGND -inst * -override
globalNetConnect VGND -type pgpin -pin VNB  -inst * -override

# Clean up any minor DRC introduced by fillers
ecoRoute -fix_drc

# Run Innovus built-in checks
verify_drc -report "${WORK_DIR}/reports/innovus_drc.rpt"
verifyConnectivity -type all -error 1000 -warning 50 -report "${WORK_DIR}/reports/innovus_conn.rpt"
verifyProcessAntenna -report "${WORK_DIR}/reports/innovus_antenna.rpt"

# Timing & area summary reports
timeDesign -postRoute -reportOnly -outDir "${WORK_DIR}/reports/timing_setup"
timeDesign -postRoute -hold -reportOnly -outDir "${WORK_DIR}/reports/timing_hold"
summaryReport -noHtml -outfile "${WORK_DIR}/reports/summary.rpt"

#------------------------------------------------------------------------------
# 7. Export Signoff Artifacts for Tiny Tapeout (GDS, LEF, Powered Verilog, DEF)
#------------------------------------------------------------------------------
# 7a. Powered Verilog netlist (VPWR & VGND ports included, physical fillers excluded)
set phys_exclude {}
foreach pat {sky130_fd_sc_hd__fill_* sky130_fd_sc_hd__tap* sky130_fd_sc_hd__decap_* sky130_fd_sc_hdll__fill_* sky130_fd_sc_hdll__tap* sky130_fd_sc_hdll__decap_*} {
    foreach cname [dbGet -u -e top.insts.cell.name $pat] {
        lappend phys_exclude $cname
    }
}
if {[llength $phys_exclude] > 0} {
    saveNetlist -includePowerGround -excludeLeafCell -excludeCellInst $phys_exclude "${OUT_DIR}/${DESIGN_NAME}.v"
} else {
    saveNetlist -includePowerGround -excludeLeafCell "${OUT_DIR}/${DESIGN_NAME}.v"
}

# Also save full LVS netlist (with decaps) in work/
saveNetlist -includePowerGround -excludeLeafCell -phys "${WORK_DIR}/pnr/${DESIGN_NAME}.lvs.v"

# 7b. LEF abstract (met4 top layer, ONLY met4 PG pins, exact SIZE & 43 signal pins)
write_lef_abstract \
    -5.8 \
    -specifyTopLayer met4 \
    -PGPinLayers {met4} \
    -extractBlockPGPinLayers {met4} \
    -stripePin \
    -noCutObs \
    "${OUT_DIR}/${DESIGN_NAME}.lef"

# 7c. Merged GDSII (real SKY130 standard cells merged, prBoundary on 235/4, ZERO met5)
setStreamOutMode -reset
setStreamOutMode -snapToMGrid true \
                 -virtualConnection false \
                 -labelAllPinShape true \
                 -textSize 0.2

streamOut "${OUT_DIR}/${DESIGN_NAME}.gds" \
    -mapFile $STREAM_MAP \
    -libName $DESIGN_NAME \
    -structureName $DESIGN_NAME \
    -units 1000 \
    -mode ALL \
    -uniquifyCellNames \
    -merge $gds_merge_list

# Save DEF and Innovus database for inspection/reuse
defOut -floorplan -netlist -routing "${WORK_DIR}/pnr/${DESIGN_NAME}.def"
saveDesign "${WORK_DIR}/pnr/${DESIGN_NAME}.enc"

puts "INFO: Innovus P&R and export complete!"
puts "INFO:   GDS = ${OUT_DIR}/${DESIGN_NAME}.gds"
puts "INFO:   LEF = ${OUT_DIR}/${DESIGN_NAME}.lef"
puts "INFO:   V   = ${OUT_DIR}/${DESIGN_NAME}.v"
exit
