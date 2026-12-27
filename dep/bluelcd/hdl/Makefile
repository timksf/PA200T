# BSVTools project for BlueLCD.
#   make sim RUN_TEST=TestSpiLcd    one Bluesim test
#   make test                       all Bluesim tests
#   make csr_docs                   regenerate docs/registers.md

PROJECT_NAME     := BlueLcd
TOP_MODULE       := mkTestbench
MAIN_MODULE      := BlueLcd
TESTBENCH_MODULE := mkTestbench
TESTBENCH_FILE   := test/Testbench.bsv
IGNORE_MODULES   := mkTestbench
TEST_DIR         := $(CURDIR)/test
RUN_TEST         ?= TestSpiLcd

BUILDDIR ?= build/$(RUN_TEST)

-include .bsv_tools
# bundled, or next to this library in the project that holds it
BSV_TOOLS ?= $(abspath $(firstword $(wildcard ../dep/BSVTools ../../BSVTools)))

EXTRA_BSV_LIBS  :=
EXTRA_LIBRARIES :=
RUN_FLAGS       :=
CXX_NO_OPT      := 1

EXTRA_FLAGS := -D "RUN_TEST=$(RUN_TEST)" -D "TESTNAME=mk$(RUN_TEST)"
EXTRA_FLAGS += -show-schedule -D "BSV_TIMESCALE=1ns/1ps"

include $(CURDIR)/../BlueLcd.mk
include $(BSV_TOOLS)/scripts/rules.mk

TESTS := TestSpiBytes TestSpiLcd TestLcdPattern

.PHONY: test $(TESTS) csr_docs
test: $(TESTS)

$(TESTS):
	@mkdir -p build/$@
	@$(MAKE) --no-print-directory sim RUN_TEST=$@ > build/$@/sim.log 2>&1 || (tail build/$@/sim.log; exit 1)
	@grep '^PASS' build/$@/sim.log

csr_docs:
	$(MAKE) --no-print-directory sim RUN_TEST=DocLcd
	cp build/DocLcd/registers.md ../docs/registers.md
