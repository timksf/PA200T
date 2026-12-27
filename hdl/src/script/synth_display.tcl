# Display-only top (PA200T_DISPLAY.bsv), writes PA200T_DISPLAY.bit
set script_dir [file dirname [file normalize [info script]]]
set constr_dir [file join $script_dir .. constr]
set_param general.maxThreads 8

read_xdc [file join $constr_dir system.xdc]
read_xdc [file join $constr_dir lcd.xdc]

synth_design -top $top_module

# system clock and the two BSCAN clocks cross only through bsc synchronizers
set_clock_groups -asynchronous \
    -group [get_clocks clk_200] \
    -group [get_clocks -of_objects [get_pins -of_objects [get_cells -hier -filter {REF_NAME == PLLE2_ADV}] -filter {REF_PIN_NAME =~ CLKOUT*}]] \
    -group [get_clocks {jtag_tck3 jtag_tck4}]

opt_design
place_design
route_design

report_timing_summary -file $project_dir/${project_name}_tim.rpt
report_utilization    -file $project_dir/${project_name}_util.rpt
report_drc            -file $project_dir/${project_name}_drc.rpt
report_io             -file $project_dir/${project_name}_io.rpt
puts "Final WNS: [get_property SLACK [get_timing_paths -setup]], WHS: [get_property SLACK [get_timing_paths -hold]]"

write_bitstream -force $project_dir/${project_name}.bit
write_checkpoint -force $project_dir/${project_name}.dcp
