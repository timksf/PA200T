package TestCamUdp;

import FIFOF :: *;
import GetPut :: *;
import Connectable :: *;
import StmtFSM :: *;
import Vector :: *;
import AXI4_Stream :: *;

import TestHelper :: *;
import BlueEthernet :: *;
import BlueMipi :: *;
import CamUdp :: *;

// Frame start, a 2500-byte line (chunks of 1024, 1024, 452) and a 5-byte line through mkCamUdp; checks lengths, headers and payload bytes.
(* synthesize *)
module [Module] mkTestCamUdp(TestHelper::TestHandler);
    FIFOF#(Csi2Event_t#(2)) f_in     <- mkSizedFIFOF(8);
    CamUdp_ifc              dut      <- mkCamUdp(f_in);
    AXI4_Stream_Rd#(8, 1)   i_rx     <- mkAXI4_Stream_Rd(2);
    FIFOF#(UdpTxRequest)    f_req    <- mkSizedFIFOF(8);

    Reg#(UInt#(16))        rg_i     <- mkReg(0);
    Reg#(UInt#(16))        rg_n     <- mkReg(0);       //bytes received in the current datagram
    Reg#(UInt#(16))        rg_len   <- mkReg(0);
    Reg#(UInt#(16))        rg_dgram <- mkReg(0);
    Reg#(UInt#(16))        rg_pos   <- mkReg(0);       //payload byte index within the line
    Reg#(UInt#(32))        rg_err   <- mkReg(0);
    Reg#(Bool)             rg_done  <- mkReg(False);
    Reg#(Bool)             rg_len_ok <- mkReg(False);

    mkConnection(dut.tx_payload, i_rx.fab);

    function Bit#(8) pat(UInt#(16) i) = truncate(pack(i * 7 + 3));

    rule r_req;
        let r <- dut.tx_header.get;
        f_req.enq(r);
    endrule

    //expected datagrams: line 0 of frame 1 in three chunks, then line 1 (5 bytes)
    function UInt#(16) exp_len(UInt#(16) d) = d == 0 ? 1036 : (d == 1 ? 1036 : (d == 2 ? 464 : 17));
    function UInt#(16) exp_off(UInt#(16) d) = d == 1 ? 1024 : (d == 2 ? 2048 : 0);
    function UInt#(16) exp_wc(UInt#(16) d)  = d < 3 ? 2500 : 5;

    //the announced length of the next datagram
    rule r_len (!rg_len_ok);
        UInt#(16) len = unpack(f_req.first.payload_length);
        f_req.deq;
        if(len != exp_len(rg_dgram)) begin
            $display("ERROR: datagram %0d length %0d, expected %0d", rg_dgram, len, exp_len(rg_dgram));
            rg_err <= rg_err + 1;
        end
        rg_len    <= len;
        rg_len_ok <= True;
    endrule

    rule r_rx (rg_len_ok);
        let p <- i_rx.pkg.get;
        UInt#(16) n   = rg_n;
        UInt#(32) err = rg_err;
        Vector#(12, Bit#(8)) hb = vec12('h43, 'h53, 0, 1, 0, rg_dgram < 3 ? 0 : 1,
                                        pack(exp_off(rg_dgram))[15:8], pack(exp_off(rg_dgram))[7:0],
                                        pack(exp_wc(rg_dgram))[15:8], pack(exp_wc(rg_dgram))[7:0],
                                        'h1e, (rg_dgram == 2 || rg_dgram == 3) ? 1 : 0);
        Bit#(8) e = n < 12 ? hb[n] : pat(rg_pos);
        if(p.data != e) begin
            $display("ERROR: datagram %0d byte %0d is %02x, expected %02x", rg_dgram, n, p.data, e);
            err = err + 1;
        end
        Bool last = n + 1 == rg_len;
        if(p.last != last) begin
            $display("ERROR: datagram %0d byte %0d last flag %0d", rg_dgram, n, p.last);
            err = err + 1;
        end
        rg_err <= err;
        if(n >= 12) rg_pos <= (last && rg_dgram == 2) ? 0 : rg_pos + 1;
        rg_n <= last ? 0 : n + 1;
        if(last) begin
            rg_len_ok <= False;
            rg_dgram  <= rg_dgram + 1;
            if(rg_dgram == 3) rg_done <= True;
        end
    endrule

    function Action send_line(UInt#(16) wc) = action
        f_in.enq(tagged Header Csi2Header_t { vc: 0, dt: 'h1e, wc: pack(wc), corrected: False });
    endaction;

    Stmt s = seq
        f_in.enq(tagged Header Csi2Header_t { vc: 0, dt: 'h00, wc: 1, corrected: False });
        send_line(2500);
        for(rg_i <= 0; rg_i < 2500; rg_i <= rg_i + 2)
            f_in.enq(tagged Payload Csi2Payload_t { data: cons(pat(rg_i), cons(pat(rg_i + 1), nil)), count: 2, last: rg_i + 2 >= 2500 });
        f_in.enq(tagged LongEnd True);
        send_line(5);
        for(rg_i <= 0; rg_i < 5; rg_i <= rg_i + 2)
            f_in.enq(tagged Payload Csi2Payload_t { data: cons(pat(rg_i), cons(rg_i + 1 < 5 ? pat(rg_i + 1) : 'hee, nil)), count: rg_i + 1 < 5 ? 2 : 1, last: rg_i + 2 >= 5 });
        f_in.enq(tagged LongEnd True);
        await(rg_done);
        if(rg_err == 0) $display("PASS: 4 datagrams");
        else            $display("ERROR: %0d mismatches", rg_err);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
