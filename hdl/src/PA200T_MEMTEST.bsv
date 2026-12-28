package PA200T_MEMTEST;

import Axi4Lite :: *;
import BlueDdr :: *;
import BlueXilinx :: *;
import Ddr3 :: *;

import MemtestSoC :: *;
import PA200T_DDR :: *;
import PA200T_JTAG :: *;
import PA200T_PADS :: *;

/*
 * DDR3 memory test with a console: USB serial converter of the board -> UART, 115200 baud -> dilo at 100 MHz -> two test
 * engines and single words on a port arbiter -> mkDdr3 -> two MT41K256M16. The second engine runs at 80 MHz. Build and
 * use with memtest.mk.
 */
interface PA200T_MEMTEST_ifc;
    (* always_ready, always_enabled, prefix = "" *)
    method Action                rx((* port = "uart_rx" *) Bit#(1) x);
    (* always_ready, result = "uart_tx" *)
    method Bit#(1)               tx;
    (* always_ready, result = "LED" *)
    method Bit#(2)               leds;
    (* prefix = "ddr3" *)
    interface PA200T_DdrPins_ifc ddr3;
endinterface

(* no_default_clock *)
module [Module] mkPA200T_MEMTEST_Top#(Clock clk_p, Clock clk_n)(PA200T_MEMTEST_ifc);
    let inst <- wrap_diff_clk(mkPA200T_MEMTEST, clk_p, clk_n);
    return inst;
endmodule

module [Module] mkPA200T_MEMTEST(PA200T_MEMTEST_ifc);
    Clock                                        clk_200 <- exposeCurrentClock;
    Ddr3Cfg_t                                    cfg     =  ddr3_cfg;
    cfg.extra_div = 20;    //80 MHz

    Ddr3_ifc#(DdrLanes, 15, 10, 3, MemtestTagW)  i_ddr   <- mkDdr3(cfg);
    PA200T_MEMTEST_ifc                           inst    <- mkPA200T_MEMTEST_System(i_ddr, clk_200, clocked_by i_ddr.clk, reset_by i_ddr.rst);
    return inst;
endmodule

module [Module] mkPA200T_MEMTEST_System#(Ddr3_ifc#(DdrLanes, 15, 10, 3, MemtestTagW) i_ddr, Clock clk_200)(PA200T_MEMTEST_ifc);
    PA200T_JTAG_ifc        i_jtag <- mkPA200T_JTAG_BSCANE2;
    MemtestSoC_ifc         i_soc  <- mkMemtestSoC("memtest.hex", i_ddr.memory, i_ddr.clk_extra, axi4_lite_master_fab(i_jtag.m_axil_rd, i_jtag.m_axil_wr));

    DdrStatus_t#(DdrLanes) status =  i_ddr.memory.control.status;
    ReadOnly#(Bit#(2))     p_leds <- pad_out(leds_of(status));
    ReadOnly#(Bit#(1))     p_tx   <- pad_out(i_soc.tx);
    PadIn_ifc#(1)          p_rx   <- pad_in(clk_200);

    //the UART synchronizes it
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_rx;
        i_soc.rx(p_rx.i);
    endrule

    method rx      = p_rx.pad;
    method tx      = p_tx;
    method leds    = p_leds;
    interface ddr3 = i_ddr.pins;
endmodule

endpackage
