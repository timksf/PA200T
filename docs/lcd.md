# ILI9341 display on JM1

240x320 SPI display with a test pattern, native BSV. The controller, the panel description, the register block and the
pattern are in the board-independent [bluelcd](../dep/bluelcd/README.md) ([registers](../dep/bluelcd/docs/registers.md)).
`PA200T_LCD` picks the panel, its SPI timing and the pixel source, `PA200T_DISPLAY` is a top with only PLL, BSCAN
register access and the display.

## Wiring

| Display | FPGA | JM1 pin | GPIO index in `gpio.xdc` |
| --- | --- | --- | --- |
| RESET | B13 | 11 | 7 |
| D/C (RS) | A13 | 13 | 9 |
| CS | A14 | 15 | 11 |
| SDI (MOSI) | A15 | 17 | 13 |
| SDO (MISO) | A16 | 19 | 15 |
| SCK | B17 | 21 | 17 |
| LED | 3.3 V, not an FPGA pin | | |

## Build, load, check

```sh
cd hdl
make SIM_TYPE=VERILOG BUILDDIR=build/display MAIN_MODULE=PA200T_DISPLAY TOP_MODULE=mkPA200T_DISPLAY_Top PROJECT_NAME=PA200T_DISPLAY SCRIPT=$PWD/src/script/synth_display.tcl vivado_tcl
openocd -f test/pa200t_lcd.tcl -c "lcd_load; lcd_check; shutdown"
```

`lcd_load` writes the FPGA SRAM only. `lcd_check` reads display registers and sampled pixels back over MISO; it cannot
see the backlight or the panel itself. `lcd_solid 0xf800` fills the display with one RGB565 colour, `lcd_pattern` returns
to the pattern, `lcd_command` sends any command.

The display boots and draws without software, at 41.7 MHz and 33 frames/s.

## SPI clock (measured 2026-12-27)

`LCD_CLOCK` sets how many 125 MHz cycles SCK stays low and high per bit written. The data sheet allows 10 MHz for
writes. On the module on JM1 (3.3 V, 12 mA, slow slew), each setting drew the pattern and solid colours. Whole rows
were then read back at 4.8 MHz, with the read commands sent at 8.9 MHz, and compared bit by bit:

| Low, high cycles | SCK | Frames/s | Result |
| --- | --- | --- | --- |
| 7, 7 | 8.9 MHz | 7.5 | clean, within the data sheet |
| 6, 6 to 3, 3 | 10.4 to 20.8 MHz | 8 to 17 | clean |
| 2, 2 | 31.3 MHz | 24.5 | clean, 16640 pixels |
| 1, 2 | 41.7 MHz | 33 | clean, 16640 pixels and 20 boots; the default |
| 2, 1 | 41.7 MHz | 32.5 | nothing written |
| 1, 1 | 62.5 MHz | 48 | nothing written |

The limit is the SCK high time: 16 ns works, 8 ns does not, nothing in between was tried, so the margin is unknown.
Fast slew did not change that. Another module or longer
wires may need a slower setting, `lcd_sweep {{7 7} {2 2} {1 2}}` checks it. For the data sheet limit remove the
`wr_low_ns` and `wr_high_ns` lines in `PA200T_LCD.bsv`, or write `0x0d0707` to `LCD_CLOCK` (0x08) at run time.

## Simulation

```sh
make BUILDDIR=build/sim RUN_TEST=TestLcd CXX_NO_OPT= sim       # boot order and delays, every pixel of two frames
make BUILDDIR=build/sim RUN_TEST=TestLcdRegs sim               # register reads, frame memory readback, second boot
make -C ../dep/bluelcd/hdl test                                # the library on its own
```
