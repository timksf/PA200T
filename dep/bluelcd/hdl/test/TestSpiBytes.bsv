package TestSpiBytes;

import BuildVector :: *;
import FIFOF :: *;
import StmtFSM :: *;
import Vector :: *;

import SpiBytes :: *;
import TestHelper :: *;

interface SpiBytesCheck_ifc;
    method Action    go;
    method Bool      done;
    method UInt#(32) errors;
endinterface

//bytes with several clock timings, MOSI looped back to MISO, every SCK low and high time measured
module mkSpiBytesCheck#(Integer mode)(SpiBytesCheck_ifc);
    Vector#(5, SpiTiming_t) timings = vec(SpiTiming_t { low: 1, high: 2 }, SpiTiming_t { low: 2, high: 1 }, SpiTiming_t { low: 3, high: 3 }, SpiTiming_t { low: 0, high: 9 }, SpiTiming_t { low: 7, high: 2 });
    Bit#(1)                 idle    = mode == 3 ? 1 : 0;

    FIFOF#(Bit#(8))         f_rdata  <- mkGSizedFIFOF(True, False, 4);
    SpiBytes_ifc#(Bit#(2))  dut      <- mkSpiBytes(mode, 0, f_rdata);

    Reg#(UInt#(32))         rg_err   <- mkReg(0);
    Reg#(UInt#(32))         rg_edges <- mkReg(0);       //timing errors
    Reg#(UInt#(8))          rg_i     <- mkReg(0);
    Reg#(UInt#(8))          rg_j     <- mkReg(0);
    Reg#(Bit#(8))           rg_data  <- mkReg('h9d);
    Reg#(SpiTiming_t)       rg_t     <- mkReg(unpack(0));
    Reg#(Bit#(1))           rg_sck   <- mkReg(idle);
    Reg#(UInt#(8))          rg_len   <- mkReg(0);       //cycles since the last edge
    Reg#(UInt#(3))          rg_bit   <- mkReg(0);
    Reg#(Bit#(8))           rg_mosi  <- mkReg(0);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_loop;
        dut.miso(dut.mosi);
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_monitor;
        Bool rise = rg_sck == 0 && dut.sck == 1;
        Bool fall = rg_sck == 1 && dut.sck == 0;
        Bool bad  = False;
        rg_sck <= dut.sck;
        rg_len <= rise || fall ? 1 : rg_len + 1;
        if(rise) begin
            rg_bit  <= rg_bit + 1;
            rg_mosi <= { rg_mosi[6:0], dut.mosi };
            bad = (rg_bit != 0 || mode == 3) && rg_len != max(1, rg_t.low);
        end
        if(fall) bad = (rg_bit != 0 || mode == 0) && rg_len != max(1, rg_t.high);
        if(bad) begin
            $display("ERROR: mode %0d bit %0d, SCK %0d for %0d cycles", mode, rg_bit, rg_sck, rg_len);
            rg_edges <= rg_edges + 1;
        end
    endrule

    Stmt s = seq
        for(rg_i <= 0; rg_i < 5; rg_i <= rg_i + 1)
            for(rg_j <= 0; rg_j < 20; rg_j <= rg_j + 1) seq
                action
                    dut.send(rg_data, truncate(pack(rg_j)), timings[rg_i], True);
                    rg_t <= timings[rg_i];
                endaction
                await(dut.idle);
                noAction;
                action
                    f_rdata.deq;
                    if(f_rdata.first != rg_data || rg_mosi != rg_data || rg_bit != 0 || dut.sck != idle || dut.tag != truncate(pack(rg_j))) begin
                        $display("ERROR: mode %0d byte %02x: sent %02x, received %02x, SCK %0d, tag %0d", mode, rg_data, rg_mosi, f_rdata.first, dut.sck, dut.tag);
                        rg_err <= rg_err + 1;
                    end
                    rg_data <= rg_data * 5 + 'h1b;
                endaction
            endseq
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method done   = i_fsm.done;
    method errors = rg_err + rg_edges;
endmodule

(* synthesize *)
module [Module] mkTestSpiBytes(TestHelper::TestHandler);
    SpiBytesCheck_ifc i_mode0 <- mkSpiBytesCheck(0);
    SpiBytesCheck_ifc i_mode3 <- mkSpiBytesCheck(3);

    Stmt s = seq
        action
            i_mode0.go;
            i_mode3.go;
        endaction
        await(i_mode0.done && i_mode3.done);
        if(i_mode0.errors + i_mode3.errors == 0) $display("PASS: 100 bytes each in modes 0 and 3");
        else                                     $display("ERROR: %0d mismatches", i_mode0.errors + i_mode3.errors);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
