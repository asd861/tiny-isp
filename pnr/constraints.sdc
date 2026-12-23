# Tiny Tapeout SKY130A Timing Constraints (24 MHz nominal -> 41.667 ns period)
# Reusable for full tiny-isp RTL bring-up and signoff.

set CLK_PERIOD_NS 41.667

create_clock -name clk -period $CLK_PERIOD_NS [get_ports clk]

set_clock_uncertainty -setup 0.50 [get_clocks clk]
set_clock_uncertainty -hold  0.20 [get_clocks clk]
set_clock_transition         0.25 [get_clocks clk]

set all_in_no_clk [remove_from_collection [all_inputs] [get_ports clk]]
set_input_delay  -clock clk [expr {$CLK_PERIOD_NS * 0.20}] $all_in_no_clk
set_output_delay -clock clk [expr {$CLK_PERIOD_NS * 0.20}] [all_outputs]

set_driving_cell -lib_cell sky130_fd_sc_hd__inv_2 -pin Y $all_in_no_clk
set_load 0.030 [all_outputs]

set_max_transition 1.5 [current_design]
set_max_fanout     16  [current_design]
