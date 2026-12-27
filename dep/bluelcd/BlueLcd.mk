# BSVTools library integration for BlueLCD.
ifndef BLUELCD_MK_INCLUDED
BLUELCD_MK_INCLUDED := 1

BLUELCD_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

# Prefer the project's library, falling back to a bundled dependency.
BLUELCD_BLUECSR_MK := $(firstword $(wildcard $(CURDIR)/libraries/*/BlueCSR.mk) $(BLUELCD_ROOT)/dep/bluecsr/BlueCSR.mk)
include $(BLUELCD_BLUECSR_MK)

# sim holds the panel model for testbenches
EXTRA_BSV_LIBS += $(BLUELCD_ROOT)/hdl/src $(BLUELCD_ROOT)/hdl/sim

$(info Adding BlueLCD from $(BLUELCD_ROOT))

endif
