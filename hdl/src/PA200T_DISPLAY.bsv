package PA200T_DISPLAY;

import Connectable :: *;

import BlueAXI :: *;
import BlueLcd :: *;
import BlueXilinx :: *;
import Axi4Lite :: *;

import PA200T_JTAG :: *;
import PA200T_LCD :: *;
import PA200T_PADS :: *;
import PA200T_PLL :: *;

/*
 * Display-only top without camera and Ethernet: 200 MHz board clock -> PLL -> 125 MHz logic, the FPGA's own JTAG port
 * -> BSCANE2 (USER3 LEDs, USER4 AXI4-Lite) -> LCD registers at 0 -> ILI9341 on JM1. Build, see docs/lcd.md:
 *   make SIM_TYPE=VERILOG BUILDDIR=build/display MAIN_MODULE=PA200T_DISPLAY TOP_MODULE=mkPA200T_DISPLAY_Top PROJECT_NAME=PA200T_DISPLAY SCRIPT=$PWD/src/script/synth_display.tcl vivado_tcl
 */
interface PA200T_DISPLAY_ifc;
    (* always_ready, result = "LED" *)
    method Bit#(2) leds;
    (* prefix = "lcd" *)
    interface SpiLcdPins_ifc lcd;
endinterface

(* no_default_clock *)
module [Module] mkPA200T_DISPLAY_Top#(Clock clk_p, Clock clk_n)(PA200T_DISPLAY_ifc);
    let inst <- wrap_diff_clk(mkPA200T_DISPLAY_Clocks, clk_p, clk_n);
    return inst;
endmodule

module [Module] mkPA200T_DISPLAY_Clocks(PA200T_DISPLAY_ifc);
    Clock              clk_200 <- exposeCurrentClock;
    PA200T_PLL_ifc     i_pll   <- mkPA200T_PLL(clk_200);
    PA200T_DISPLAY_ifc inst    <- mkPA200T_DISPLAY(clk_200, clocked_by i_pll.clk_125, reset_by i_pll.rst_125);
    return inst;
endmodule

//clk_pad gives the MISO pad a top-level clock domain
module [Module] mkPA200T_DISPLAY#(Clock clk_pad)(PA200T_DISPLAY_ifc);
    PA200T_JTAG_ifc    i_jtag <- mkPA200T_JTAG_BSCANE2;
    PA200T_LCD_ifc     i_lcd  <- mkPA200T_LCD(125000);

    mkConnection(axi4_lite_master_fab(i_jtag.m_axil_rd, i_jtag.m_axil_wr), i_lcd.csr);

    //output registers in the I/O cells (lcd.xdc), so SCK and MOSI leave with equal delays
    Reg#(Bit#(5))      rg_lcd <- mkReg('b01100);
    ReadOnly#(Bit#(2)) p_leds <- pad_out(i_jtag.leds);
    ReadOnly#(Bit#(5)) p_lcd  <- pad_out(rg_lcd);
    PadIn_ifc#(1)      p_miso <- pad_in(clk_pad);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lcd;
        rg_lcd <= { i_lcd.pins.reset_n, i_lcd.pins.dc, i_lcd.pins.cs_n, i_lcd.pins.mosi, i_lcd.pins.sck };
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_miso;
        i_lcd.pins.miso(p_miso.i);
    endrule

    method leds = p_leds;

    interface SpiLcdPins_ifc lcd;
        method sck     = p_lcd[0];
        method mosi    = p_lcd[1];
        method cs_n    = p_lcd[2];
        method dc      = p_lcd[3];
        method reset_n = p_lcd[4];
        method miso    = p_miso.pad;
    endinterface
endmodule

endpackage
