package TestLcdPattern;

import BuildVector :: *;
import GetPut :: *;
import StmtFSM :: *;
import Vector :: *;

import LcdPattern :: *;
import TestHelper :: *;

interface PatternCheck_ifc;
    method UInt#(32) frames;
    method UInt#(32) errors;
endinterface

//every pixel of one size against an independent description
module mkPatternCheck#(Integer width, Integer height)(PatternCheck_ifc);
    Vector#(8, Bit#(16)) bars   = vec('hffff, 'hffe0, 'h07ff, 'h07e0, 'hf81f, 'hf800, 'h001f, 'h0000);
    UInt#(32)            w      = fromInteger(width);
    UInt#(32)            h      = fromInteger(height);

    Get#(Bit#(16))       dut    <- mkLcdPattern(width, height, LcdPatternSettings_t { solid: False, color: 0 });

    Reg#(UInt#(32))      rg_x   <- mkReg(0);
    Reg#(UInt#(32))      rg_y   <- mkReg(0);
    Reg#(UInt#(32))      rg_f   <- mkReg(0);
    Reg#(UInt#(32))      rg_err <- mkReg(0);

    rule r_check;
        let       p    <- dut.get;
        UInt#(32) step = min(31, rg_x / fromInteger(width / 32));
        Bit#(5)   s    = truncate(pack(step));
        Bit#(16)  want = bars[step / 4];
        case(rg_y * 8 / h)
            4: want = { s, 0 };
            5: want = { 5'd0, s, s[4], 5'd0 };
            6: want = { 0, s };
            7: want = { s, s, s[4], s };
        endcase
        if(rg_x / 4 == rg_f % (w / 4)) want = ~want;
        if(rg_x == 0 || rg_x == w - 1 || rg_y == 0 || rg_y == h - 1) want = 'hffff;
        if(p != want) begin
            if(rg_err < 5) $display("ERROR: %0dx%0d frame %0d pixel %0d,%0d is %04x, expected %04x", width, height, rg_f, rg_x, rg_y, p, want);
            rg_err <= rg_err + 1;
        end
        rg_x <= rg_x == w - 1 ? 0 : rg_x + 1;
        if(rg_x == w - 1) begin
            rg_y <= rg_y == h - 1 ? 0 : rg_y + 1;
            if(rg_y == h - 1) rg_f <= rg_f + 1;
        end
    endrule

    method frames = rg_f;
    method errors = rg_err;
endmodule

(* synthesize *)
module [Module] mkTestLcdPattern(TestHelper::TestHandler);
    PatternCheck_ifc i_portrait <- mkPatternCheck(240, 320);
    PatternCheck_ifc i_small    <- mkPatternCheck(135, 240);    //neither the steps nor the line divide the width

    Stmt s = seq
        await(i_portrait.frames >= 2 && i_small.frames >= 36);
        if(i_portrait.errors + i_small.errors == 0) $display("PASS: 240x320 and 135x240 patterns");
        else                                        $display("ERROR: %0d wrong pixels", i_portrait.errors + i_small.errors);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
