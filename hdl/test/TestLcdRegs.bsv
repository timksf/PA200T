package TestLcdRegs;

import GetPut :: *;
import StmtFSM :: *;

import BlueAXI :: *;
import Ili9341Model :: *;

import TestHelper :: *;
import TestLcd :: *;

//software access without drawing: register reads, frame memory write and readback, a second boot
(* synthesize *)
module [Module] mkTestLcdRegs(TestHelper::TestHandler);
    LcdBench_ifc    i_bench <- mkLcdBench;
    Reg#(Bit#(32))  rg_data <- mkReg(0);
    Reg#(UInt#(32)) rg_err  <- mkReg(0);

    function Stmt write(Bit#(32) a, Bit#(32) d) = seq
        axi4_lite_write(i_bench.wr, a, d);
        action
            let r <- axi4_lite_write_response(i_bench.wr);
            if(r != OKAY) begin
                $display("ERROR: write to %02x answered ", a, fshow(r));
                rg_err <= rg_err + 1;
            end
        endaction
    endseq;

    function Stmt read(Bit#(32) a) = seq
        axi4_lite_read(i_bench.rd, a);
        action
            let d <- axi4_lite_read_response(i_bench.rd);
            rg_data <= d;
        endaction
    endseq;

    function Stmt check(Bit#(32) mask, Bit#(32) expected, String what) = seq
        action
            $display("%s: %08x", what, rg_data & mask);
            if((rg_data & mask) != expected) begin
                $display("ERROR: %s, expected %08x", what, expected);
                rg_err <= rg_err + 1;
            end
        endaction
    endseq;

    //the next received byte
    function Stmt receive(Bit#(32) expected, String what) = seq
        read('h20);
        while(rg_data[8] == 0) read('h20);
        check('hff, expected, what);
    endseq;

    //columns 60 to 61, row 50
    function Stmt window() = seq
        write('h1c, 'h02a);
        write('h1c, 'h100);
        write('h1c, 'h13c);
        write('h1c, 'h100);
        write('h1c, 'h13d);
        write('h1c, 'h02b);
        write('h1c, 'h100);
        write('h1c, 'h132);
        write('h1c, 'h100);
        write('h1c, 'h132);
    endseq;

    Stmt s = seq
        read('h00);
        check('hffffffff, 'h534c4344, "identity");
        read('h08);
        check('hffffff, 'h0d0201, "clock");
        read('h0c);
        check('hffffffff, 'h00f00140, "size");
        write('h04, 'h0);
        read('h10);
        check('h1, 'h0, "booted early");
        while(rg_data[0] == 0) read('h10);
        while(rg_data[1] == 1) read('h10);

        write('h1c, 'h00a);
        write('h1c, 'h700);
        receive('h9c, "power mode");
        write('h1c, 'h00b);
        write('h1c, 'h700);
        receive('h28, "memory access");
        write('h1c, 'h00c);
        write('h1c, 'h700);
        receive('h55, "pixel format");

        window;
        write('h1c, 'h02c);
        write('h1c, 'h1ff);
        write('h1c, 'h1e0);
        write('h1c, 'h100);
        write('h1c, 'h51f);
        while(rg_data[1] == 1 || rg_data[8] == 1) read('h10);
        delay(8000);
        window;
        write('h1c, 'h02e);
        write('h1c, 'h300);
        write('h1c, 'h300);
        write('h1c, 'h300);
        write('h1c, 'h300);
        delay(3000);
        write('h1c, 'h300);
        write('h1c, 'h300);
        write('h1c, 'h700);
        receive('h00, "dummy");
        receive('hf8, "red 0");
        receive('hfc, "green 0");
        receive('h00, "blue 0");
        receive('h00, "red 1");
        receive('h00, "green 1");
        receive('hf8, "blue 1");

        read('h14);
        check('hffffffff, 0, "frames");
        write('h18, 'h1);
        read('h10);
        while(rg_data[0] == 1) read('h10);
        while(rg_data[0] == 0) read('h10);
        delay(100);
        if(rg_err + i_bench.model.errors == 0) $display("PASS: registers, frame memory and second boot");
        else                                   $display("ERROR: %0d mismatches", rg_err + i_bench.model.errors);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
