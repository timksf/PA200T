package SpiBytes;

import FIFOF :: *;

//logic clock cycles SCK stays low and high per bit, 0 counts as 1
typedef struct {
    UInt#(8) low;     //MOSI setup
    UInt#(8) high;    //MOSI hold
} SpiTiming_t deriving(Bits, Eq, FShow);

//cycles of a clock of khz that last at least ns
function Integer spi_cycles(Integer khz, Integer ns) = max(1, div(khz * ns + 999999, 1000000));

interface SpiBytes_ifc#(type tag_t);
    method Action  send(Bit#(8) data, tag_t tag, SpiTiming_t t, Bool read);    //ready once the previous byte is out
    method Bool    idle;
    method Bit#(1) sck;
    method Bit#(1) mosi;
    method tag_t   tag;
    (* always_ready, always_enabled *)
    method Action  miso(Bit#(1) v);                                            //asynchronous
endinterface

/*
 * SPI master for single bytes in mode 0 or 3, most significant bit first, chip select left to the user. Low and high
 * time of SCK are set per byte and need not be equal. tag is held from the first bit of its byte until the next one,
 * for side signals such as D/C. MISO is taken at the end of each bit, so its round trip including the synchronizer may
 * take almost a bit time. f_rdata needs an unguarded enq side, bytes read while it is full are dropped.
 */
module mkSpiBytes#(Integer mode, tag_t tag_idle, FIFOF#(Bit#(8)) f_rdata)(SpiBytes_ifc#(tag_t)) provisos(Bits#(tag_t, tag_w));
    if(mode != 0 && mode != 3)
        errorM("SpiBytes: the SPI mode must be 0 or 3");

    Bit#(1)           sck_idle = mode == 3 ? 1 : 0;

    Reg#(Bool)        rg_busy <- mkReg(False);
    Reg#(Bool)        rg_read <- mkReg(False);
    Reg#(SpiTiming_t) rg_t    <- mkReg(unpack(0));    //minus one
    Reg#(UInt#(8))    rg_cnt  <- mkReg(0);
    Reg#(UInt#(3))    rg_bit  <- mkReg(0);
    Reg#(Bit#(8))     rg_out  <- mkReg(0);
    Reg#(Bit#(8))     rg_in   <- mkReg(0);
    Reg#(Bit#(1))     rg_sck  <- mkReg(sck_idle);
    Reg#(tag_t)       rg_tag  <- mkReg(tag_idle);
    Reg#(Bit#(2))     rg_miso <- mkReg(0);
    Wire#(Bit#(1))    w_miso  <- mkBypassWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_sync;
        rg_miso <= { rg_miso[0], w_miso };
    endrule

    rule r_bits (rg_busy);
        if(rg_cnt != 0) rg_cnt <= rg_cnt - 1;
        else if(rg_sck == 0) begin
            rg_cnt <= rg_t.high;
            rg_sck <= 1;
        end
        else begin
            Bit#(8) x = { rg_in[6:0], rg_miso[1] };
            rg_cnt <= rg_t.low;
            rg_sck <= rg_bit == 7 ? sck_idle : 0;
            rg_in  <= x;
            rg_out <= rg_out << 1;
            rg_bit <= rg_bit + 1;
            if(rg_bit == 7) begin
                rg_busy <= False;
                if(rg_read && f_rdata.notFull) f_rdata.enq(x);
            end
        end
    endrule

    method Action send(Bit#(8) data, tag_t tag, SpiTiming_t t, Bool read) if(!rg_busy);
        SpiTiming_t t1 = SpiTiming_t { low: max(1, t.low) - 1, high: max(1, t.high) - 1 };
        rg_busy <= True;
        rg_read <= read;
        rg_t    <= t1;
        rg_cnt  <= t1.low;
        rg_sck  <= 0;
        rg_out  <= data;
        rg_tag  <= tag;
    endmethod

    method miso = w_miso._write;
    method idle = !rg_busy;
    method sck  = rg_sck;
    method mosi = rg_out[7];
    method tag  = rg_tag;
endmodule

endpackage
