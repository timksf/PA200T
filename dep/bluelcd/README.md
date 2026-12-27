# bluelcd

SPI displays with a D/C line in native Bluespec: boots the panel, then draws a pixel stream frame after frame without
software. No clock, board or technology assumptions; needs only [BlueCSR](https://github.com/timksf/bluecsr).

| Package | Constructor | Function |
| --- | --- | --- |
| `SpiBytes` | `mkSpiBytes` | SPI master for single bytes, mode 0 or 3, separate SCK low and high times, side signals per byte. Not display specific |
| `SpiLcd` | `mkSpiLcd` | Boot and frame sequences from a panel description, pixels of 1 to 4 bytes, software bytes between frames |
| `SpiLcdCsr` | `spi_lcd_csrs` | `mkSpiLcd` as a composable register block, [register table](docs/registers.md) |
| `Ili9341` | `ili9341_panel` | ILI9341 240x320, RGB565, rotation in quarter turns |
| `LcdPattern` | `mkLcdPattern`, `lcd_pattern_csrs` | Colour bars, ramps and a moving line for any size from 64x16 |
| `Ili9341Model` (`hdl/sim`) | `mkIli9341Model` | Panel model for testbenches |

## Use

Include `BlueLcd.mk` in a BSVTools project and `import BlueLcd :: *;`.

```bsv
LcdPanel_t panel = ili9341_panel(1);    //landscape
SpiLcdCsr_ifc#(16) i_lcd <- spi_lcd_csrs(panel, 100000, 100000);    //logic clock in kHz, cycles per ms

mkConnection(my_pixels, i_lcd.pixels);    //width * height per frame, raster order
```

- SCK times are given in ns and rounded up to whole clock cycles, so a panel description fits any logic clock. They
  default to the data sheet, override `wr_low_ns` and `wr_high_ns` for a panel that takes more
- Another panel is another `LcdPanel_t`: its boot sequence as a list of commands, parameters and delays, and
  `lcd_dcs_frame(width, height)` if it has the usual window commands 0x2a, 0x2b and 0x2c
- Register the outputs in the I/O cells at high SCK rates, MISO may be asynchronous

Verified on hardware: ILI9341 with rotation 1 at a 125 MHz logic clock, SCK up to 41.7 MHz (PA200T-Starlite, see its
`docs/lcd.md`). The other rotations have never run anywhere, mode 3 and 24 bit pixels only in simulation.

```sh
make -C hdl test        # Bluesim
make -C hdl csr_docs    # regenerate docs/registers.md
```
