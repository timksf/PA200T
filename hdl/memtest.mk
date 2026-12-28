# DDR3 memory test with the dilo core and a UART console (src/PA200T_MEMTEST.bsv, ../firmware/memtest)
#   make -f memtest.mk sim          the whole design with a DRAM model, commands typed over the UART
#   make -f memtest.mk bitstream    Vivado has to be in the PATH
#   make -f memtest.mk load         into the FPGA over the on-board FT232H, flash is untouched
#   make -f memtest.mk console      leave with ctrl-a ctrl-x

# bsc needs more stack than its default for these tops
export GHCRTS := -K1G
# register map, pins and constraints of the memory come from the test top in blueddr
export BLUEDDR_BOARD := pa200t

TTY      ?= /dev/ttyUSB0
BUILD    := build/memtest
SIM      := build/memtest_sim
FIRMWARE := ../firmware/memtest

.PHONY: sim bitstream load console
sim:
	mkdir -p $(SIM)
	$(MAKE) -C $(FIRMWARE) BUILD=$(abspath $(SIM))/firmware UART_CLOCKS=8
	cp $(SIM)/firmware/memtest.hex $(SIM)/memtest.hex
	$(MAKE) BUILDDIR=$(SIM) RUN_TEST=TestMemtest sim

bitstream:
	mkdir -p $(BUILD)
	$(MAKE) -C $(FIRMWARE) BUILD=$(abspath $(BUILD))/firmware
	cp $(BUILD)/firmware/memtest.hex $(BUILD)/memtest.hex
	$(MAKE) SIM_TYPE=VERILOG BUILDDIR=$(BUILD) MAIN_MODULE=PA200T_MEMTEST TOP_MODULE=mkPA200T_MEMTEST_Top PROJECT_NAME=PA200T_MEMTEST SCRIPT=$(CURDIR)/src/script/synth_memtest.tcl vivado_tcl

load:
	openocd -f test/pa200t_memtest.tcl -c "memtest_load; ddr_status; shutdown"

console:
	picocom -b 115200 $(TTY)
