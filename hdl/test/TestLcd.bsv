package TestLcd;

import Connectable :: *;
import GetPut :: *;
import StmtFSM :: *;
import Vector :: *;

import Axi4Lite :: *;
import BlueAXI :: *;
import Ili9341Model :: *;

import PA200T_LCD :: *;
import TestHelper :: *;

typedef 125 TickCycles;    //a shortened millisecond

//expected pixel, written independently of mkLcdPattern
function Bit#(16) expect_pixel(UInt#(32) f, UInt#(32) x, UInt#(32) y);
    Vector#(8, Bit#(16)) bars = cons('hffff, cons('hffe0, cons('h07ff, cons('h07e0, cons('hf81f, cons('hf800, cons('h001f, cons('h0000, nil))))))));
    Bit#(5)  s = truncate(pack(x / 10));
    Bit#(16) p = bars[x / 40];
    if(y >= 120 && y < 150) p = { s, 0 };
    if(y >= 150 && y < 180) p = { 5'd0, s, s[4], 5'd0 };
    if(y >= 180 && y < 210) p = { 0, s };
    if(y >= 210)            p = { s, s, s[4], s };
    if(x / 4 == f % 80) p = ~p;
    if(x == 0 || x == 319 || y == 0 || y == 239) p = 'hffff;
    return p;
endfunction

//AXI4-Lite access to the registers and the display model on the pins
interface LcdBench_ifc;
    interface AXI4_Lite_Master_Rd#(32, 32) rd;
    interface AXI4_Lite_Master_Wr#(32, 32) wr;
    interface LcdModel_ifc                 model;
endinterface

module [Module] mkLcdBench(LcdBench_ifc);
    PA200T_LCD_ifc               dut     <- mkPA200T_LCD(valueOf(TickCycles));
    LcdModel_ifc                 i_model <- mkIli9341Model(dut.pins, valueOf(TickCycles), 320, 240, 'h28, expect_pixel);
    AXI4_Lite_Master_Rd#(32, 32) i_rd    <- mkAXI4_Lite_Master_Rd(2);
    AXI4_Lite_Master_Wr#(32, 32) i_wr    <- mkAXI4_Lite_Master_Wr(2);

    mkConnection(axi4_lite_master_fab(i_rd.fab, i_wr.fab), dut.csr);

    interface rd    = i_rd;
    interface wr    = i_wr;
    interface model = i_model;
endmodule

//boots and compares a frame at the default clock, then another one with the shorter SCK high time
(* synthesize *)
module [Module] mkTestLcd(TestHelper::TestHandler);
    LcdBench_ifc    i_bench <- mkLcdBench;
    Reg#(Bool)      rg_cmp  <- mkReg(False);
    Reg#(Bit#(32))  rg_data <- mkReg(0);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_compare;
        i_bench.model.compare(rg_cmp);
        i_bench.model.min_high(i_bench.model.frames == 0 ? 2 : 1);
    endrule

    function Stmt read(Bit#(32) a) = seq
        axi4_lite_read(i_bench.rd, a);
        action
            let d <- axi4_lite_read_response(i_bench.rd);
            rg_data <= d;
        endaction
    endseq;

    Stmt s = seq
        while(rg_data[0] == 0) read('h10);
        rg_cmp <= True;
        await(i_bench.model.frames == 1);
        axi4_lite_write(i_bench.wr, 'h08, 'h0d0102);
        await(i_bench.model.frames == 2);
        read('h14);
        if(i_bench.model.errors == 0 && rg_data == 2) $display("PASS: boot and 2 frames");
        else                                          $display("ERROR: %0d mismatches, %0d frames counted", i_bench.model.errors, rg_data);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
