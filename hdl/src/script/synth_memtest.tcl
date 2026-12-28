# DDR3 memory test with the dilo core (PA200T_MEMTEST.bsv), writes PA200T_MEMTEST.bit
set script_dir [file dirname [file normalize [info script]]]
set constr_dir [file join $script_dir .. constr]
set ddr_dir    [file join $script_dir .. .. libraries blueddr hdl src]
set_param general.maxThreads 4

# the bootrom is read by its bare name
file copy -force [file join $project_dir .. memtest.hex] [pwd]

read_xdc [file join $constr_dir system.xdc]
read_xdc [file join $ddr_dir fpga pa200t constr ddr.xdc]
read_xdc [file join $ddr_dir xilinx series7 constr ddr3.xdc]
read_xdc [file join $constr_dir uart.xdc]

synth_design -top $top_module
write_checkpoint -force $project_dir/../${project_name}_synth.dcp
report_utilization -hierarchical -file $project_dir/${project_name}_util_synth.rpt

# reference clock, JTAG clocks, the clock of the second engine and the other PLL outputs cross only through bsc
# synchronizers, the UART pins have no clock
set pll_pins  [get_pins -of_objects [get_cells -hier -filter {REF_NAME == PLLE2_ADV}] -filter {REF_PIN_NAME =~ CLKOUT*}]
set clk_ddr   [get_clocks -of_objects [filter $pll_pins {REF_PIN_NAME != CLKOUT5}]]
set clk_extra [get_clocks -of_objects [filter $pll_pins {REF_PIN_NAME == CLKOUT5}]]
if {[llength $clk_ddr] < 4 || [llength $clk_extra] != 1} { error "clocks of the PLL: $clk_ddr and $clk_extra" }
set_clock_groups -asynchronous \
    -group [get_clocks clk_200] \
    -group $clk_ddr \
    -group $clk_extra \
    -group [get_clocks {jtag_tck3 jtag_tck4}]
set_false_path -from [get_ports uart_rx]
set_false_path -to [get_ports uart_tx]

opt_design
place_design
phys_opt_design
route_design

report_timing_summary -file $project_dir/${project_name}_tim.rpt
report_timing -max_paths 40 -nworst 1 -file $project_dir/${project_name}_paths.rpt
report_utilization -hierarchical -file $project_dir/${project_name}_util.rpt
report_drc            -file $project_dir/${project_name}_drc.rpt
puts "Final WNS: [get_property SLACK [get_timing_paths -setup]], WHS: [get_property SLACK [get_timing_paths -hold]]"

write_checkpoint -force $project_dir/${project_name}.dcp
write_bitstream -force $project_dir/${project_name}.bit
