package MemtestSoC;

import Clocks :: *;
import Connectable :: *;
import DefaultValue :: *;
import List :: *;
import Vector :: *;

import Axi4Lite :: *;
import Axi4LiteAddrMap :: *;
import Axi4LiteMasterMux :: *;
import BlueAXI :: *;
import BlueAddrMap :: *;
import BlueCSRAXI4LiteAdapter :: *;
import BlueCSRCore :: *;
import BlueDdr :: *;
import BlueUART :: *;
import DdrAxi4Lite :: *;
import DdrMemTest :: *;
import DemoMemory :: *;
import Dilo :: *;
import DiloAxi4Lite :: *;

import PA200T_DDR :: *;

typedef Axi4LiteSlaveFab_ifc#(32, 32)  AxiSlave_t;
typedef Axi4LiteMasterFab_ifc#(32, 32) AxiMaster_t;

typedef 8                              MemtestTagW;    //port and place in the port

Integer memtest_rom_size = 'h4000;

interface MemtestSoC_ifc;
    (* always_ready, always_enabled *)
    method Action  rx(Bit#(1) x);
    (* always_ready *)
    method Bit#(1) tx;
endinterface

/*
 * Test engine in the clock clk_test on a port of the current clock. CLOCKS of its result counts clk_test.
 */
module mkDdrMemTestFar#(Clock clk_test, DdrPort_ifc#(l, addr_w, tag_w) port)(DdrMemTest_ifc#(l)) provisos(
    Add#(addr_w, a__, 32),
    Add#(addr_w, b__, tag_w),
    Add#(1, c__, addr_w),
    Add#(1, d__, TMul#(8, l)),
    Add#(1, e__, TAdd#(TMul#(64, l), tag_w))
);
    Clock                                 clk       <- exposeCurrentClock;
    Reset                                 rst       <- exposeCurrentReset;
    Reset                                 rst_test  <- mkAsyncReset(3, rst, clk_test);

    DdrPort_ifc#(l, addr_w, tag_w)        i_port    <- mkDdrPortSync(16, clk, rst, port, clocked_by clk_test, reset_by rst_test);
    DdrMemTest_ifc#(l)                    i_test    <- mkDdrMemTest(i_port, clocked_by clk_test, reset_by rst_test);
    SyncFIFOIfc#(DdrTestRun_t)            f_start   <- mkSyncFIFO(2, clk, rst, clk_test);
    SyncFIFOIfc#(DdrTestResult_t#(l))     f_result  <- mkSyncFIFO(2, clk_test, rst_test, clk);
    Reg#(Bool)                            rg_run    <- mkReg(False, clocked_by clk_test, reset_by rst_test);
    Reg#(Bool)                            rg_busy   <- mkReg(False);
    Reg#(DdrTestResult_t#(l))             rg_result <- mkReg(unpack(0));

    rule r_start (!rg_run);
        i_test.start(f_start.first);
        f_start.deq;
        rg_run <= True;
    endrule

    rule r_end (rg_run && !i_test.busy);
        f_result.enq(i_test.result);
        rg_run <= False;
    endrule

    rule r_result;
        rg_result <= f_result.first;
        f_result.deq;
        rg_busy   <= False;
    endrule

    method Action start(DdrTestRun_t x) if(!rg_busy);
        f_start.enq(x);
        rg_busy <= True;
    endmethod

    method busy   = rg_busy;
    method result = rg_result;
endmodule

module [AddrMapCtx_t#(32, AxiSlave_t)] memtest_map#(AxiSlave_t ram, AxiSlave_t uart, AxiSlave_t ddr_regs, AxiSlave_t ddr)(Empty);
    addr_map_def("PA200T memory test");
    addr_map_target('h2000_0000, valueOf(DemoRamSize), "RAM",      ram);
    addr_map_target('h4000_0000, 'h1000,               "UART",     uart);
    addr_map_target('h4001_0000, 'h1000,               "DDR_REGS", ddr_regs);
    addr_map_target('h8000_0000, 'h4000_0000,          "DDR",      ddr);
endmodule

/*
 * dilo with its firmware in a bootrom at 0 -> AXI4-Lite -> RAM, UART, registers of the DDR3 test and the DDR3 itself.
 * A second master, the JTAG port of the board, reaches everything but the bootrom. The memory has three ports: an engine
 * over all of it, single words of the bus, and an engine in clk_far on the upper half.
 */
module [Module] mkMemtestSoC#(String firmware, DdrMemory_ifc#(DdrLanes, DdrAddrBits, MemtestTagW) memory, Clock clk_far, AxiMaster_t debug)(MemtestSoC_ifc);
    //DDR3, a word of the core goes before the engines
    Vector#(3, DdrPortCfg_t)                              cfg_ports =  Vector::replicate(ddr_port_cfg);
    cfg_ports[1].level    = 1;
    cfg_ports[1].rd_depth = 4;
    Vector#(3, DdrPort_ifc#(DdrLanes, DdrAddrBits, 25))   i_ports   <- mkDdrArbiter(cfg_ports, memory.port, reset_by memory.rst);
    DdrPort_ifc#(DdrLanes, 24, 25)                        half      =  ddr_region(2 ** 24, i_ports[2]);
    DdrMemTest_ifc#(DdrLanes)                             i_test    <- mkDdrMemTest(i_ports[0], reset_by memory.rst);
    DdrMemTest_ifc#(DdrLanes)                             i_far     <- mkDdrMemTestFar(clk_far, half, reset_by memory.rst);
    AxiSlave_t                                            i_words   <- mkDdrAxi4Lite(2, memory.control.status.done, i_ports[1], reset_by memory.rst);

    //peripherals
    BlueCSRAccess_ifc#(32, 32, 0, Empty)                  i_csrs    <- create_blue_csr(pa200t_ddr_regs(memory.control, List::cons(i_test, List::cons(i_far, List::nil))), True);
    let                                                   i_regs    <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);
    UartCsr_ifc                                           i_uart    <- mkUartCsr(16, 16);
    AxiSlave_t                                            i_ram     <- mkDemoRam;

    //core
    DiloConfig_t                                          cfg_core  =  defaultValue;
    Dilo_ifc                                              i_dilo    <- mkDiloBootrom(cfg_core, DiloBootromConfig_t { file: firmware, base: 0, size: memtest_rom_size, external_fetch: False });
    DiloAxi4Lite_ifc                                      i_axi     <- mkDiloAxi4Lite(i_dilo.imem, i_dilo.dmem);
    AXI4_Lite_Slave_Rd#(32, 32)                           i_no_imem <- mkAXI4_Lite_Slave_Rd_Dummy;

    //bus
    Axi4LiteBusCfg_t                                      cfg_bus   =  defaultValue;
    cfg_bus.local_addr = True;
    AddrMapCollected_t#(4, AxiSlave_t, Empty)             addr_map  <- collect_addr_map(memtest_map(i_ram, axi4_lite_slave_fab(i_uart.s_rd, i_uart.s_wr), axi4_lite_slave_fab(i_regs.s_rd, i_regs.s_wr), i_words));
    AddrMapBus_ifc#(4, AxiSlave_t, Empty)                 i_bus     <- mkAddrMapBus(cfg_bus, addr_map);
    Axi4LiteMasterMux_ifc#(32, 32)                        i_masters <- mkAxi4LiteMasterMux;

    messageM(doc_addr_map(addr_map).text);

    mkConnection(i_axi.imem,                                           i_no_imem.fab);
    mkConnection(i_axi.dmem,                                           axi4_lite_slave_fab(i_masters.s_rd[0], i_masters.s_wr[0]));
    mkConnection(debug,                                                axi4_lite_slave_fab(i_masters.s_rd[1], i_masters.s_wr[1]));
    mkConnection(axi4_lite_master_fab(i_masters.m_rd, i_masters.m_wr), i_bus.up);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_interrupts;
        i_dilo.timer_irq(False);
        i_dilo.external_irq(False);
    endrule

    method rx = i_uart.rx;
    method tx = i_uart.tx;
endmodule

endpackage
