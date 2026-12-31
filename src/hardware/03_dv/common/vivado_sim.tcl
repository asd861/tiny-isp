# One project for all Tiny ISP behavioral simulations. No synthesis or bitstream.
# vivado -mode batch -source vivado_sim.tcl -tclargs tb_spu_gamma_tone quick|full ?coverage?
set hw [file normalize [file join [file dirname [info script]] ../..]]
set root [file normalize [file join $hw ../..]]
set project_dir [file join $root runs vivado]
set name tiny_isp_sim
set xpr [file join $project_dir $name.xpr]
set sim_top [lindex $argv 0]
if {$sim_top eq ""} { set sim_top tb_spu_gamma_tone }
if {![regexp {^[A-Za-z_][A-Za-z_0-9]*$} $sim_top]} { error "Invalid simulation top" }
set suite [lindex $argv 1]
if {$suite eq ""} { set suite quick }
set full [expr {$suite eq "full"}]
set coverage [expr {[lindex $argv 2] eq "coverage"}]
if {$argc > 3 || ($argc == 3 && !$coverage) || $suite ni {quick full}} {
    error "Expected TOP quick|full ?coverage?"
}

file mkdir $project_dir
if {[file isfile $xpr]} {
    open_project $xpr
    puts "Reusing $xpr"
} else {
    # Part is required by Vivado for project creation. RTL is technology independent.
    create_project $name $project_dir -part xc7a35tcpg236-1
    set_property target_language Verilog [current_project]
    set_property simulator_language Mixed [current_project]
    set_property target_simulator XSim [current_project]
}

# Keep all registered files available when switching between unrelated TB tops.
set_property source_mgmt_mode None [current_project]
# Reference repository files directly. Add new module sources to these sets once.
proc register_source {fileset filename} {
    set path [file normalize $filename]
    if {![file isfile $path]} { error "Source not found: $path" }
    if {![llength [get_files -quiet -of_objects [get_filesets $fileset] $path]]} {
        add_files -norecurse -fileset $fileset $path
    }
    set_property is_enabled true [get_files -of_objects [get_filesets $fileset] $path]
}
set module [string range $sim_top 3 end]
set blocks [dict create spu_gamma_tone spu spu_sharpen_fx spu opu_test_pat opu \
            opu_stream_pack opu opu_sync_ctrl opu]
set top_files [file join $hw 03_dv top $module sources.f]
if {[file isfile $top_files]} {dict set blocks $module top}
if {[dict exists $blocks $module]} {
    if {[file isfile $top_files]} {
        set fh [open $top_files r]
        set paths [split [read $fh] "\n"]
        close $fh
        foreach path $paths {
            if {[string trim $path] ne ""} {
                register_source sources_1 [file join $hw 01_rtl [string trim $path]]
            }
        }
    } else {
        register_source sources_1 [file join $hw 01_rtl [dict get $blocks $module] $module $module.v]
    }
    if {$module ne "spu_gamma_tone"} {
        register_source sim_1 [file join $hw 03_dv common vector_driver.sv]
    }
    register_source sim_1 [file join $hw 03_dv [dict get $blocks $module] $module $sim_top.sv]
}
set simset [get_filesets sim_1]
if {[get_property top [get_filesets sources_1]] eq ""} {
    set_property top spu_gamma_tone [get_filesets sources_1]
}
set_property top_lib xil_defaultlib $simset
set_property top $sim_top $simset
set_property xsim.simulate.runtime all $simset
puts "Simulation files: [get_files -compile_order sources -used_in simulation -of_objects $simset]"
if {[get_property top $simset] ne $sim_top} { error "Simulation top not found: $sim_top" }
set saved_options [get_property xsim.simulate.xsim.more_options $simset]
set saved_elab [get_property xsim.elaborate.xelab.more_options $simset]
set saved_incremental [get_property incremental $simset]
if {$full} {
    set_property -dict [list xsim.simulate.xsim.more_options [string trim "$saved_options -testplusarg full"]] $simset
}
puts "Project $xpr | top $sim_top | suite $suite | coverage $coverage"
set failed [catch {
    if {$coverage} {
        # Repeated incremental runs can accumulate statement counts.
        set_property incremental false $simset
        set db [format "%s_%s_%d_%d" $sim_top $suite [clock seconds] [pid]]
        puts "Coverage database: $db"
        # XCRG 2022.1 on Windows crashes exporting branch pages. Use its raw
        # statement and condition hit counts, plus DUT probes in the testbench.
        set options [string trim "$saved_elab -cc_type sc -cc_db $db -cc_dir ."]
        set_property -dict [list xsim.elaborate.xelab.more_options $options] $simset
    }
    launch_simulation -simset sim_1 -mode behavioral
    if {$coverage} { write_xsim_coverage -cov_db_name $db -cov_db_dir . }
} detail]
catch {close_sim}
if {$coverage} {
    set_property -dict [list xsim.elaborate.xelab.more_options $saved_elab incremental $saved_incremental] $simset
}
if {$full} { set_property -dict [list xsim.simulate.xsim.more_options $saved_options] $simset }
close_project
if {$failed} { error $detail }
exit
