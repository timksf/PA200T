package DocLcd;

import Connectable :: *;
import GetPut :: *;

import BlueCSRCore :: *;
import BlueCSRExport :: *;

import BlueLcd :: *;
import TestHelper :: *;

module [BlueCSRCtx_t#(32, 32)] doc_lcd_csrs(SpiLcdPins_ifc);
    LcdPanel_t panel = ili9341_panel(1);

    csr_regmap_def("BlueLCD", "ILI9341 in landscape at a 125 MHz logic clock, with the test pattern");

    SpiLcdCsr_ifc#(16) i_lcd     <- spi_lcd_csrs(panel, 125000, 125000);
    Get#(Bit#(16))     i_pattern <- lcd_pattern_csrs('h24, panel.width, panel.height);

    mkConnection(i_pattern, i_lcd.pixels);

    //only the map matters
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_miso;
        i_lcd.pins.miso(0);
    endrule

    return i_lcd.pins;
endmodule

//the register map as Markdown, make csr_docs copies it to docs/registers.md
module [Module] mkDocLcd(TestHelper::TestHandler);
    RegMapDoc_t#(32) doc     <- doc_blue_csr_markdown(doc_lcd_csrs);
    Reg#(Bool)       rg_done <- mkReg(False);

    method Action go;
        File fh <- $fopen("registers.md", "w");
        $fwrite(fh, "%s\n", doc.reg_defs);
        $fclose(fh);
        $display("registers.md written");
        rg_done <= True;
    endmethod

    method done = rg_done;
endmodule

endpackage
