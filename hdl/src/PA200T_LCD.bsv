package PA200T_LCD;

import Connectable :: *;
import GetPut :: *;

import Axi4Lite :: *;
import BlueCSRAXI4LiteAdapter :: *;
import BlueCSRCore :: *;
import BlueLcd :: *;

/*
 * ILI9341 on the JM1 header, landscape, with the test pattern of BlueLCD: lcd_pattern_csrs -> spi_lcd_csrs -> pins at
 * 125 MHz. Replace i_pattern to draw something else.
 */
module [BlueCSRCtx_t#(32, 32)] lcd_regs#(Integer tick_cycles)(SpiLcdPins_ifc);
    LcdPanel_t panel = ili9341_panel(1);
    //41.7 MHz, the data sheet allows 10 MHz; the module on JM1 ignores 8 ns high pulses, see docs/lcd.md
    panel.wr_low_ns  = 8;
    panel.wr_high_ns = 16;

    csr_regmap_def("PA200T_LCD", "ILI9341 display on JM1 with a test pattern");

    SpiLcdCsr_ifc#(16) i_lcd     <- spi_lcd_csrs(panel, 125000, tick_cycles);
    Get#(Bit#(16))     i_pattern <- lcd_pattern_csrs('h24, panel.width, panel.height);

    mkConnection(i_pattern, i_lcd.pixels);

    return i_lcd.pins;
endmodule

interface PA200T_LCD_ifc;
    interface SpiLcdPins_ifc                pins;
    interface Axi4LiteSlaveFab_ifc#(32, 32) csr;
endinterface

module [Module] mkPA200T_LCD#(Integer tick_cycles)(PA200T_LCD_ifc);
    BlueCSRAccess_ifc#(32, 32, 0, SpiLcdPins_ifc) i_csrs <- create_blue_csr(lcd_regs(tick_cycles), True);
    let                                           i_axi  <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);

    interface pins = i_csrs.internal;
    interface csr  = axi4_lite_slave_fab(i_axi.s_rd, i_axi.s_wr);
endmodule

endpackage
