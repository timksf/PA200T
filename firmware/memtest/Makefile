# firmware of the DDR3 memory test, start code and helpers come from the dilo core
#   UART_CLOCKS=n  clock cycles per bit, the simulation uses a short bit

DILO        := ../../dep/projectarchos/dilo/firmware
CC          := clang
OBJCOPY     := $(shell $(CC) -print-prog-name=llvm-objcopy)
OBJDUMP     := $(shell $(CC) -print-prog-name=llvm-objdump)

UART_CLOCKS ?= 868
ROM_SIZE    := 0x4000
BUILD       ?= build

CFLAGS      := --target=riscv32-unknown-elf -march=rv32i -mabi=ilp32 -Os -ffreestanding -fno-builtin -Wall -Wextra -Werror \
               -ffunction-sections -I$(DILO)/common -DUART_CLOCKS=$(UART_CLOCKS)u
LDFLAGS     := -nostdlib -fuse-ld=lld -Wl,--gc-sections -Wl,-T,memtest.ld
SOURCES     := $(DILO)/common/start.S $(DILO)/common/muldiv.c main.c

.PHONY: all clean FORCE
all: $(BUILD)/memtest.hex

# changes when the options do
$(BUILD)/options: FORCE
	@mkdir -p $(BUILD)
	@echo '$(CFLAGS)' | cmp -s - $@ || echo '$(CFLAGS)' > $@

$(BUILD)/memtest.elf: $(SOURCES) memtest.h memtest.ld $(BUILD)/options Makefile
	$(CC) $(CFLAGS) $(LDFLAGS) $(SOURCES) -o $@
	$(OBJDUMP) -d $@ > $(BUILD)/memtest.lst

$(BUILD)/memtest.hex: $(BUILD)/memtest.elf
	$(OBJCOPY) -O binary $< $(BUILD)/memtest.bin
	python3 $(DILO)/bin2hex.py $(BUILD)/memtest.bin $@ $(ROM_SIZE)

clean:
	rm -rf $(BUILD)
