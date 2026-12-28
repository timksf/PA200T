// memory map of the memory test, see hdl/src/MemtestSoC.bsv, pa200t_ddr_regs in PA200T_DDR.bsv and DdrRegs.bsv in blueddr and UartRegs.bsv in blueuart
#ifndef MEMTEST_H
#define MEMTEST_H

#include <stdint.h>

struct uart_regs {
    uint32_t id;
    uint32_t ctrl;
    uint32_t baud;
    uint32_t status;
    uint8_t txdata; // takes byte writes only
    uint8_t reserved[3];
    uint32_t rxdata;
};

#define UART ((volatile struct uart_regs *)0x40000000u)
#define UART_ENABLE 1u
#define UART_TXREADY (1u << 10)
#define UART_RXVALID (1u << 11)

struct ddr_regs {
    uint32_t id;
    uint32_t size;
    uint32_t ctrl;
    uint32_t status;
    uint32_t clocks; // traffic counters, 32 bits that wrap
    uint32_t reads;
    uint32_t writes;
    uint32_t activates;
    uint32_t waiting;
    uint32_t refreshes;
    uint32_t reserved0[54];
    uint32_t tap[64];
    uint32_t eye[2][32]; // one bit per DQ, by delay step
    uint32_t reserved1[64];
};

struct test_regs {
    uint32_t seed;
    uint32_t count;
    uint32_t ctrl;
    uint32_t status;
    uint32_t clocks;
    uint32_t wrong;
    uint32_t dqs;
    uint32_t beats;
    uint32_t first;
    uint32_t reserved[7];
};

#define DDR ((volatile struct ddr_regs *)0x40010000u)
#define DDR_ID 0x42444452u
#define DDR_RESTART 1u
#define DDR_DONE 1u
#define DDR_FAILED 2u

// engine 0 reaches the whole memory, engine 1 the upper half at 80 MHz
#define TEST ((volatile struct test_regs *)0x40010400u)
#define TEST_WRITE 1u
#define TEST_READ 2u
#define TEST_RANDOM 4u
#define TEST_MASKED 8u
#define TEST_BUSY 1u

#define MEMORY ((volatile uint32_t *)0x80000000u)
#define MEMORY_BYTES 0x40000000u
#define BURST_BYTES 32u

#endif
