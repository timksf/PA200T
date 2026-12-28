# BSVTools library integration for the dilo core, soc has its RAM
ifndef DILO_MK_INCLUDED
DILO_MK_INCLUDED := 1

DILO_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))../../../dep/projectarchos/dilo)

EXTRA_BSV_LIBS += $(DILO_ROOT)/hdl/src $(DILO_ROOT)/hdl/src/soc

$(info Adding dilo from $(DILO_ROOT))

endif
