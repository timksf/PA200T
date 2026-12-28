# Memory test console (src/PA200T_MEMTEST.bsv) over the on-board FT232H. The procedures of blueddr's own test top work here
# as well, after memtest_load or memtest_attach.
#   openocd -f pa200t_memtest.tcl -c "memtest_load; ddr_status; ddr_eye; shutdown"
source [file join [file dirname [info script]] .. libraries blueddr hdl test host pa200t_ddr.tcl]
set memtest_bitstream [file join [file dirname [info script]] .. build memtest PA200T_MEMTEST PA200T_MEMTEST.bit]

# FPGA SRAM only, flash is untouched
proc memtest_load {} {
    global memtest_bitstream
    pld load 0 $memtest_bitstream
    runtest 100
    sleep 100
    memtest_attach
}

# the console top is already running
proc memtest_attach {} {
    global ddr_base
    set ddr_base 0x40010000
}
