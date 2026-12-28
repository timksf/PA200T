package TestMemtest;

import Clocks :: *;
import GetPut :: *;
import List :: *;
import Vector :: *;

import Axi4Lite :: *;
import BlueAXI :: *;
import BlueDdr :: *;
import BlueUART :: *;
import DdrSystemSim :: *;

import MemtestSoC :: *;
import PA200T_DDR :: *;
import TestHelper :: *;

typedef 8  BitClocks;       //UART_CLOCKS of the firmware
typedef 14 Commands;

//every line and how often it must end in PASS
function Vector#(Commands, Tuple2#(String, Integer)) commands();
    Vector#(Commands, Tuple2#(String, Integer)) x = newVector;
    x[0]  = tuple2("h", 0);
    x[1]  = tuple2("e", 0);
    x[2]  = tuple2("t 64k", 1);
    x[3]  = tuple2("c 256", 1);
    x[4]  = tuple2("w 0x80001234 0xdeadbeef", 0);
    x[5]  = tuple2("d 0x80001220 12", 0);
    x[6]  = tuple2("r 2", 0);
    x[7]  = tuple2("d 0xc0000000", 0);
    x[8]  = tuple2("t 8k", 1);
    x[9]  = tuple2("nonsense", 0);
    x[10] = tuple2("c 32", 1);
    x[11] = tuple2("p 16k", 1);
    x[12] = tuple2("p 1k", 1);
    x[13] = tuple2("s", 0);
    return x;
endfunction

//last character in the low byte
function Bit#(n) ascii(String text);
    function Bit#(n) append(Bit#(n) x, Char c) = (x << 8) | fromInteger(charToInteger(c));
    return List::foldl(append, 0, stringToCharList(text));
endfunction

/*
 * The memory test behind its UART pins, with the PHY and DRAM models of blueddr. Types a command at every prompt,
 * prints what comes back, and wants PASS after every test and no FAIL or WRONG.
 */
(* synthesize *)
module [Module] mkTestMemtest(TestHelper::TestHandler);
    DdrCfg_t                                           cfg_ddr  =  ddr_cfg;
    cfg_ddr.fast_start = True;

    AXI4_Lite_Master_Rd#(32, 32)                       i_no_rd  <- mkAXI4_Lite_Master_Rd_Dummy;
    AXI4_Lite_Master_Wr#(32, 32)                       i_no_wr  <- mkAXI4_Lite_Master_Wr_Dummy;
    DdrMemory_ifc#(DdrLanes, DdrAddrBits, MemtestTagW) i_memory <- mkDdrSystemSim(cfg_ddr, ddr_sim_wires);
    Clock                                              clk_far  <- mkAbsoluteClock(3, 13);    //10 is the period of the current clock
    MemtestSoC_ifc                                     i_dut    <- mkMemtestSoC("memtest.hex", i_memory, clk_far, axi4_lite_master_fab(i_no_rd.fab, i_no_wr.fab));

    UartRx#(8)                                         i_rx     <- mkUartRx(1, fromInteger(valueOf(BitClocks)), 0);
    UartTx#(8)                                         i_tx     <- mkUartTx(1, fromInteger(valueOf(BitClocks)), 0);

    Reg#(Bool)                            rg_run    <- mkReg(False);
    Reg#(Bool)                            rg_done   <- mkReg(False);
    Reg#(UInt#(32))                       rg_time   <- mkReg(0);
    Reg#(Bit#(40))                        rg_text   <- mkReg(0);  //last five characters
    Reg#(UInt#(8))                        rg_line   <- mkReg(0);  //next command
    Reg#(UInt#(8))                        rg_char   <- mkReg(0);
    Reg#(Bool)                            rg_type   <- mkReg(False);
    PulseWire                             pw_prompt <- mkPulseWire;
    PulseWire                             pw_typed  <- mkPulseWire;
    Reg#(UInt#(8))                        rg_pass   <- mkReg(0);
    Reg#(UInt#(8))                        rg_bad    <- mkReg(0);

    function Bit#(8) char_of(Integer line, Integer at);
        List#(Char) text = stringToCharList(tpl_1(commands[line]));
        return at < List::length(text) ? fromInteger(charToInteger(text[at])) : 'h0d;
    endfunction

    function Vector#(32, Bit#(8)) line_of(Integer line)   = Vector::genWith(char_of(line));
    function UInt#(8)             length_of(Integer line) = fromInteger(stringLength(tpl_1(commands[line])));

    Vector#(Commands, Vector#(32, Bit#(8))) chars   = Vector::genWith(line_of);
    Vector#(Commands, UInt#(8))             lengths = Vector::genWith(length_of);
    Integer                                 passes  = Vector::foldl(\+ , 0, Vector::map(tpl_2, commands));

    rule r_time (rg_run && !rg_done);
        rg_time <= rg_time + 1;
        if(rg_time == 6000000) begin
            $display("\nFAILED: no end after 6000000 clocks");
            $finish(1);
        end
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_serial;
        i_dut.rx(i_tx.tx);
        i_rx.rx(i_dut.tx);
    endrule

    rule r_print (rg_run);
        let      c    <- i_rx.receive.get;
        Bit#(40) text =  { rg_text[31:0], c };
        if(c != 'h0d) $write("%c", c);
        rg_text <= text;
        if(text[31:0] == ascii("PASS"))                              rg_pass <= rg_pass + 1;
        if(text[31:0] == ascii("FAIL") || text == ascii("WRONG"))           rg_bad  <= rg_bad + 1;
        if(text[23:0] == ascii("\n> "))                       pw_prompt.send;
    endrule

    rule r_type (rg_type && rg_line != fromInteger(valueOf(Commands)));
        i_tx.transmit.put(chars[rg_line][rg_char]);
        if(rg_char == lengths[rg_line]) begin
            rg_char <= 0;
            rg_line <= rg_line + 1;
            pw_typed.send;
        end
        else rg_char <= rg_char + 1;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_typing (pw_prompt || pw_typed);
        rg_type <= pw_prompt;
    endrule

    (* descending_urgency = "r_end, r_time" *)
    rule r_end (rg_type && rg_line == fromInteger(valueOf(Commands)) && !rg_done);
        rg_done <= True;
        if(rg_bad == 0 && rg_pass == fromInteger(passes)) $display("\nPASS: %0d commands, %0d clocks", valueOf(Commands), rg_time);
        else                                                                $display("\nFAILED: %0d of %0d tests passed, %0d errors", rg_pass, passes, rg_bad);
    endrule

    method Action go if(!rg_run);
        rg_run <= True;
    endmethod

    method done = rg_done;
endmodule

endpackage
