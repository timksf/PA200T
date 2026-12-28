package PA200T_PADS;

import Clocks :: *;
import Vector :: *;

import TechCells :: *;
import ClockWires :: *;

/*
 * Pad helpers for a top whose logic runs on an internal clock that the synthesized top cannot export.
 * pad_out puts an output buffer per bit and hands the pads out without a clock. pad_in takes the pads in a
 * top-level clock through input buffers and presents them in the current clock, unsynchronized.
 */
module pad_out#(Bit#(n) value)(ReadOnly#(Bit#(n)));
    Clock                          clk    <- exposeCurrentClock;
    ReadOnly#(Bit#(n))             i_buf  <- out_buf(value);
    Vector#(n, ReadOnly#(Bit#(1))) i_pins = newVector;
    for(Integer idx = 0; idx < valueOf(n); idx = idx + 1)
        i_pins[idx] <- mkPinValue(clk, i_buf[idx]);

    function Bit#(1) get_pin(ReadOnly#(Bit#(1)) p) = p;

    method _read = pack(map(get_pin, i_pins));
endmodule

(* always_ready *)
interface PadIn_ifc#(numeric type n);
    (* always_enabled *)
    method Action  pad(Bit#(n) v);      //top-level port, in the pad clock
    method Bit#(n) i;                   //current clock, asynchronous
endinterface

module pad_in#(Clock clk_pad)(PadIn_ifc#(n));
    Clock              clk     <- exposeCurrentClock;
    Wire#(Bit#(n))     w_pad   <- mkDWire(0, clocked_by clk_pad, reset_by noReset);
    ReadOnly#(Bit#(n)) i_buf   <- in_buf(w_pad, clocked_by clk_pad, reset_by noReset);
    ReadOnly#(Bit#(n)) i_cross <- mkNullCrossingWire(clk, i_buf, clocked_by clk_pad, reset_by noReset);

    method Action pad(v);
        w_pad <= v;
    endmethod

    method i = i_cross;
endmodule

endpackage
