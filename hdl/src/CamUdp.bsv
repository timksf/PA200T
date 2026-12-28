package CamUdp;

import FIFOF :: *;
import GetPut :: *;
import Connectable :: *;
import Vector :: *;
import AXI4_Stream :: *;

import BlueEthernet :: *;
import BlueMipi :: *;

/*
 * Packs the camera stream into UDP datagrams, one per line chunk of at most 1024 bytes.
 * Every datagram starts with a 12-byte big-endian header: magic 0x4353, frame, line, byte offset,
 * line length, data type, flags (bit 0: last chunk of the line). A frame start packet advances the
 * frame counter and restarts the line counter. A line that ends early is padded with zeros so every
 * datagram matches its announced length. Host side: hdl/test/cam_udp_rx.py.
 */
typedef 1024 CamUdpChunk;

typedef enum {
    CU_IDLE,
    CU_HEADER,
    CU_DATA
} CamUdpState_t deriving(Bits, Eq, FShow);

interface CamUdp_ifc;
    interface Get#(UdpTxRequest)       tx_header;
    interface EthernetStreamSource_ifc tx_payload;
endinterface

module mkCamUdp#(FIFOF#(Csi2Event_t#(2)) f_in)(CamUdp_ifc);
    FIFOF#(UdpTxRequest)   f_hdr       <- mkFIFOF;
    AXI4_Stream_Wr#(8, 1)  i_tx        <- mkAXI4_Stream_Wr(2);

    Reg#(CamUdpState_t)    rg_state    <- mkReg(CU_IDLE);
    Reg#(UInt#(16))        rg_frame    <- mkReg(0);
    Reg#(UInt#(16))        rg_line     <- mkReg(0);
    Reg#(UInt#(16))        rg_wc       <- mkReg(0);        //bytes of the current line
    Reg#(UInt#(16))        rg_off      <- mkReg(0);        //line offset of the current chunk
    Reg#(UInt#(16))        rg_rest     <- mkReg(0);        //line bytes after the current chunk
    Reg#(UInt#(11))        rg_left     <- mkReg(0);        //bytes left in the current chunk
    Reg#(Bit#(6))          rg_dt       <- mkReg(0);
    Reg#(UInt#(4))         rg_hbyte    <- mkReg(0);
    Reg#(Maybe#(Bit#(8)))  rg_pend     <- mkReg(tagged Invalid);
    Reg#(Bool)             rg_short    <- mkReg(False);    //the line ended early, pad the chunk

    function Action start_chunk(UInt#(16) off, UInt#(16) line_left) = action
        UInt#(16) chunk = min(line_left, fromInteger(valueOf(CamUdpChunk)));
        f_hdr.enq(UdpTxRequest { payload_length: pack(chunk + 12), checksum: 0 });
        rg_off   <= off;
        rg_rest  <= line_left - chunk;
        rg_left  <= truncate(chunk);
        rg_hbyte <= 0;
        rg_state <= CU_HEADER;
    endaction;

    rule r_idle (rg_state == CU_IDLE);
        let x = f_in.first;
        f_in.deq;
        if(x matches tagged Header .h) begin
            if(h.dt == 'h00) begin
                rg_frame <= rg_frame + 1;
                rg_line  <= 0;
            end else if(h.dt >= 'h10 && h.wc != 0) begin
                rg_wc    <= unpack(h.wc);
                rg_dt    <= h.dt;
                rg_pend  <= tagged Invalid;
                rg_short <= False;
                start_chunk(0, unpack(h.wc));
            end
        end
    endrule

    rule r_header (rg_state == CU_HEADER);
        Vector#(12, Bit#(8)) hb = vec12(
            'h43, 'h53,
            pack(rg_frame)[15:8], pack(rg_frame)[7:0],
            pack(rg_line)[15:8],  pack(rg_line)[7:0],
            pack(rg_off)[15:8],   pack(rg_off)[7:0],
            pack(rg_wc)[15:8],    pack(rg_wc)[7:0],
            zeroExtend(rg_dt),    rg_rest == 0 ? 1 : 0);
        i_tx.pkg.put(AXI4_Stream_Pkg { data: hb[rg_hbyte], user: 0, keep: 1, dest: 0, id: 0, last: False });
        rg_hbyte <= rg_hbyte + 1;
        if(rg_hbyte == 11) rg_state <= CU_DATA;
    endrule

    //one payload byte: put it and close the chunk on its last byte
    function Action put_byte(Bit#(8) b, Bool short) = action
        Bool last = rg_left == 1;
        i_tx.pkg.put(AXI4_Stream_Pkg { data: b, user: 0, keep: 1, dest: 0, id: 0, last: last });
        if(!last) begin
            rg_left <= rg_left - 1;
        end else if(rg_rest != 0 && !short) begin
            start_chunk(rg_off + fromInteger(valueOf(CamUdpChunk)), rg_rest);
        end else begin
            rg_line  <= rg_line + 1;
            rg_state <= CU_IDLE;
        end
    endaction;

    rule r_data_pend (rg_state == CU_DATA &&& rg_pend matches tagged Valid .p);
        rg_pend <= tagged Invalid;
        put_byte(p, False);
    endrule

    rule r_data_word (rg_state == CU_DATA && !isValid(rg_pend) && !rg_short);
        let x = f_in.first;
        if(x matches tagged Payload .w) begin
            f_in.deq;
            if(w.count == 2) rg_pend <= tagged Valid w.data[1];
            put_byte(w.data[0], False);
        end else begin
            //the line ended before its word count, leave the event for r_idle and pad
            rg_short <= True;
            put_byte(0, True);
        end
    endrule

    rule r_data_pad (rg_state == CU_DATA && !isValid(rg_pend) && rg_short);
        put_byte(0, True);
    endrule

    interface tx_header  = toGet(f_hdr);
    interface tx_payload = i_tx.fab;
endmodule

function Vector#(12, t) vec12(t a0, t a1, t a2, t a3, t a4, t a5, t a6, t a7, t a8, t a9, t a10, t a11);
    Vector#(12, t) v = newVector;
    v[0] = a0;  v[1] = a1;  v[2] = a2;  v[3]  = a3;
    v[4] = a4;  v[5] = a5;  v[6] = a6;  v[7]  = a7;
    v[8] = a8;  v[9] = a9;  v[10] = a10; v[11] = a11;
    return v;
endfunction

interface UdpTxMux_ifc;
    interface Get#(UdpTxRequest)       tx_header;
    interface EthernetStreamSource_ifc tx_payload;
endinterface

//per datagram choice between two UDP transmitters, b while sel_b holds; the other source waits
module mkUdpTxMux#(Bool sel_b, Get#(UdpTxRequest) a_hdr, EthernetStreamSource_ifc a_pay, Get#(UdpTxRequest) b_hdr, EthernetStreamSource_ifc b_pay)(UdpTxMux_ifc);
    AXI4_Stream_Rd#(8, 1)    i_a      <- mkAXI4_Stream_Rd(2);
    AXI4_Stream_Rd#(8, 1)    i_b      <- mkAXI4_Stream_Rd(2);
    AXI4_Stream_Wr#(8, 1)    i_out    <- mkAXI4_Stream_Wr(2);
    FIFOF#(UdpTxRequest)     f_hdr    <- mkFIFOF;
    Reg#(Maybe#(Bool))       rg_owner <- mkReg(tagged Invalid);   //Valid True: b owns the payload

    mkConnection(a_pay, i_a.fab);
    mkConnection(b_pay, i_b.fab);

    rule r_grant_a (!isValid(rg_owner) && !sel_b);
        let h <- a_hdr.get;
        f_hdr.enq(h);
        rg_owner <= tagged Valid False;
    endrule

    rule r_grant_b (!isValid(rg_owner) && sel_b);
        let h <- b_hdr.get;
        f_hdr.enq(h);
        rg_owner <= tagged Valid True;
    endrule

    rule r_pass_a (rg_owner == tagged Valid False);
        let p <- i_a.pkg.get;
        i_out.pkg.put(p);
        if(p.last) rg_owner <= tagged Invalid;
    endrule

    rule r_pass_b (rg_owner == tagged Valid True);
        let p <- i_b.pkg.get;
        i_out.pkg.put(p);
        if(p.last) rg_owner <= tagged Invalid;
    endrule

    interface tx_header  = toGet(f_hdr);
    interface tx_payload = i_out.fab;
endmodule

endpackage
