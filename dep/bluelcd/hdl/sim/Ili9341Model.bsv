package Ili9341Model;

import RegFile :: *;
import Vector :: *;

import SpiLcd :: *;

interface LcdModel_ifc;
    method UInt#(32) errors;
    method UInt#(32) frames;      //complete frames received
    (* always_ready *)
    method Action    compare(Bool en);          //pixels against expect_pixel, while called with True
    (* always_ready *)
    method Action    min_high(UInt#(8) cycles);  //shortest SCK high time accepted, while called
endinterface

/*
 * ILI9341 on the SPI pins, for simulation: samples MOSI and D/C with the rising edge, drives MISO 6 cycles after the
 * falling edge, keeps the frame memory and answers a few register reads and memory reads. It checks the boot delays in
 * ticks of tick_cycles, the memory access control and, on request, full frames of 16 bit pixels.
 */
module mkIli9341Model#(SpiLcdPins_ifc pins, Integer tick_cycles, Integer width, Integer height, Bit#(8) madctl, function Bit#(16) expect_pixel(UInt#(32) f, UInt#(32) x, UInt#(32) y))(LcdModel_ifc);
    RegFile#(UInt#(17), Bit#(16)) i_gram     <- mkRegFileFull;

    Reg#(UInt#(32))               rg_cycle   <- mkReg(0);
    Reg#(UInt#(32))               rg_err     <- mkReg(0);
    Reg#(UInt#(32))               rg_frames  <- mkReg(0);
    Reg#(UInt#(32))               rg_start   <- mkReg(0);        //frames begun
    Wire#(Bool)                   w_compare  <- mkDWire(False);
    Wire#(UInt#(8))               w_min_high <- mkDWire(0);

    Reg#(Bit#(1))                 rg_sck     <- mkReg(0);
    Reg#(Bit#(1))                 rg_cs_n    <- mkReg(1);
    Reg#(Bit#(1))                 rg_reset_n <- mkReg(1);
    Reg#(UInt#(32))               rg_edge    <- mkReg(0);        //cycle of the last SCK edge
    Reg#(UInt#(32))               rg_wake    <- mkReg(0);        //cycle of the last reset release, 0 while in reset
    Reg#(UInt#(32))               rg_slpout  <- mkReg(0);
    Reg#(Bool)                    rg_on      <- mkReg(False);

    Reg#(UInt#(3))                rg_bit     <- mkReg(0);
    Reg#(Bit#(8))                 rg_in      <- mkReg(0);
    Reg#(Bit#(8))                 rg_next    <- mkReg(0);
    Reg#(Bit#(8))                 rg_so      <- mkReg(0);
    Reg#(Bit#(6))                 rg_delay   <- mkReg(0);

    Reg#(Bit#(8))                 rg_cmd     <- mkReg(0);
    Reg#(UInt#(32))               rg_idx     <- mkReg(0);        //parameters received
    Reg#(Bit#(8))                 rg_madctl  <- mkReg(0);
    Reg#(Bit#(8))                 rg_colmod  <- mkReg('h66);
    Reg#(Vector#(4, Bit#(8)))     rg_col     <- mkReg(replicate(0));
    Reg#(Vector#(4, Bit#(8)))     rg_row     <- mkReg(replicate(0));
    Reg#(UInt#(32))               rg_x       <- mkReg(0);
    Reg#(UInt#(32))               rg_y       <- mkReg(0);
    Reg#(UInt#(32))               rg_count   <- mkReg(0);

    function UInt#(32) word(Vector#(4, Bit#(8)) v, Integer i) = unpack({ 0, v[i], v[i + 1] });
    function UInt#(17) addr(UInt#(32) x, UInt#(32) y) = truncate(y * fromInteger(width) + x);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_miso;
        rg_delay <= { rg_delay[4:0], rg_so[7] };
        pins.miso(rg_delay[5]);
    endrule

    rule r_model;
        Bool      rise   = rg_sck == 0 && pins.sck == 1 && pins.cs_n == 0;
        Bool      fall   = rg_sck == 1 && pins.sck == 0;
        UInt#(32) err    = rg_err;

        rg_cycle   <= rg_cycle + 1;
        rg_sck     <= pins.sck;
        rg_cs_n    <= pins.cs_n;
        rg_reset_n <= pins.reset_n;
        if(rise || fall) begin
            if(fall && rg_cycle - rg_edge < zeroExtend(w_min_high)) begin
                $display("ERROR: SCK high for %0d cycles", rg_cycle - rg_edge);
                err = err + 1;
            end
            rg_edge <= rg_cycle;
        end

        if(pins.reset_n == 0) rg_wake <= 0;
        else if(rg_reset_n == 0) begin
            rg_wake <= rg_cycle;
            $display("%0d: RESET released", rg_cycle);
        end

        if(pins.cs_n == 1) begin
            if(rg_cs_n == 0 && rg_bit != 0) begin
                $display("ERROR: CS released within a byte");
                err = err + 1;
            end
            rg_bit <= 0;
        end
        else if(rise) begin
            Bit#(8) b = { rg_in[6:0], pins.mosi };
            rg_in  <= b;
            rg_bit <= rg_bit + 1;
            if(rg_bit == 7 && pins.dc == 0) begin
                //command
                if(!w_compare || (b != 'h2a && b != 'h2b && b != 'h2c)) $display("%0d: command %02x", rg_cycle, b);
                if(rg_wake == 0 || rg_cycle - rg_wake < fromInteger(120 * tick_cycles)) begin
                    $display("ERROR: command %02x less than 120 ms after reset", b);
                    err = err + 1;
                end
                if(rg_cmd == 'h2c && w_compare) begin
                    if(rg_count != fromInteger(width * height)) begin
                        $display("ERROR: %0d pixels in a frame", rg_count);
                        err = err + 1;
                    end
                    rg_frames <= rg_frames + 1;
                    $display("%0d: frame %0d complete, %0d errors so far", rg_cycle, rg_frames, err);
                end
                if(b == 'h11) rg_slpout <= rg_cycle;
                if(b == 'h29) begin
                    if(rg_slpout == 0 || rg_cycle - rg_slpout < fromInteger(120 * tick_cycles) || rg_colmod != 'h55 || rg_madctl != madctl) begin
                        $display("ERROR: display on too early or before the setup");
                        err = err + 1;
                    end
                    rg_on <= True;
                end
                if(b == 'h2c || b == 'h2e) begin
                    rg_x     <= word(rg_col, 0);
                    rg_y     <= word(rg_row, 0);
                    rg_count <= 0;
                end
                if(b == 'h2c) rg_start <= rg_start + 1;
                rg_cmd <= b;
                rg_idx <= 0;
                case(b)
                    'h0a: rg_next <= rg_on ? 'h9c : 'h08;
                    'h0b: rg_next <= rg_madctl;
                    'h0c: rg_next <= rg_colmod;
                    default: rg_next <= 0;
                endcase
            end
            else if(rg_bit == 7) begin
                //parameter, pixel or a byte read
                rg_idx <= rg_idx + 1;
                case(rg_cmd)
                    'h36: rg_madctl <= b;
                    'h3a: rg_colmod <= b;
                    'h2a: rg_col[rg_idx] <= b;
                    'h2b: rg_row[rg_idx] <= b;
                    'h2c: if(rg_idx % 2 == 1) begin
                        Bit#(16) p = { rg_next, b };
                        Bit#(16) e = expect_pixel(rg_start - 1, rg_x, rg_y);
                        if(w_compare && p != e) begin
                            if(err < 10) $display("ERROR: frame %0d pixel %0d,%0d is %04x, expected %04x", rg_start - 1, rg_x, rg_y, p, e);
                            err = err + 1;
                        end
                        i_gram.upd(addr(rg_x, rg_y), p);
                        rg_count <= rg_count + 1;
                        if(rg_x == word(rg_col, 2)) begin
                            rg_x <= word(rg_col, 0);
                            rg_y <= rg_y + 1;
                        end
                        else rg_x <= rg_x + 1;
                    end
                    else rg_next <= b;
                    'h2e: begin
                        //a dummy byte, then three bytes per pixel
                        Bit#(16) p = i_gram.sub(addr(rg_x, rg_y));
                        case(rg_idx % 3)
                            0: rg_next <= { p[15:11], 0 };
                            1: rg_next <= { p[10:5], 0 };
                            default: begin
                                rg_next <= { p[4:0], 0 };
                                rg_x    <= rg_x + 1;
                            end
                        endcase
                    end
                endcase
            end
        end
        if(fall) rg_so <= rg_bit == 0 ? rg_next : rg_so << 1;
        rg_err <= err;
    endrule

    method errors   = rg_err;
    method frames   = rg_frames;
    method compare  = w_compare._write;
    method min_high = w_min_high._write;
endmodule

endpackage
