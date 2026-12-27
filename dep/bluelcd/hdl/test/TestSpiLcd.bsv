package TestSpiLcd;

import BuildList :: *;
import FIFOF :: *;
import GetPut :: *;
import List :: *;
import StmtFSM :: *;

import SpiBytes :: *;
import SpiLcd :: *;
import TestHelper :: *;

//a panel unlike the ILI9341: 10x6 pixels of 24 bits, SPI mode 3
LcdPanel_t test_panel = LcdPanel_t {
    width:      10,
    height:     6,
    boot:       List::concat(lst(lcd_op(LCD_RESET, 0), lcd_op(LCD_DELAY, 2), lcd_op(LCD_RESET, 1), lcd_op(LCD_DELAY, 3), lcd_cmd('h36, lst('h5a)), lcd_op(LCD_END, 0))),
    frame:      lcd_dcs_frame(10, 6),
    spi_mode:   3,
    wr_low_ns:  10,
    wr_high_ns: 10,
    rd_half_ns: 10
};

//D/C and byte of the boot sequence and of the bytes before the pixels of a frame
List#(Bit#(9)) boot_bytes  = lst('h036, 'h15a);
List#(Bit#(9)) frame_bytes = lst('h02a, 'h100, 'h100, 'h100, 'h109, 'h02b, 'h100, 'h100, 'h100, 'h105, 'h02c);

function Bit#(24) test_pixel(UInt#(32) n) = truncate(pack(n) * 'h3170a5 + 'h12345);

(* synthesize *)
module [Module] mkTestSpiLcd(TestHelper::TestHandler);
    FIFOF#(LcdXfer_t) f_xfer   <- mkFIFOF;
    FIFOF#(Bit#(8))   f_rdata  <- mkGSizedFIFOF(True, False, 2);
    SpiLcd_ifc#(24)   dut      <- mkSpiLcd(test_panel, 10, f_xfer, f_rdata);

    Reg#(Bool)        rg_run   <- mkReg(True);
    Reg#(UInt#(32))   rg_err   <- mkReg(0);
    Reg#(UInt#(32))   rg_src   <- mkReg(0);        //pixels supplied
    Reg#(UInt#(32))   rg_pixel <- mkReg(0);        //pixels received
    Reg#(UInt#(32))   rg_index <- mkReg(0);        //byte of the sequence
    Reg#(UInt#(32))   rg_done  <- mkReg(0);        //frame_done pulses
    Reg#(UInt#(32))   rg_seqs  <- mkReg(0);        //sequences received, the boot sequence is the first
    Reg#(Bit#(1))     rg_sck   <- mkReg(1);
    Reg#(Bit#(1))     rg_cs_n  <- mkReg(1);
    Reg#(UInt#(3))    rg_bit   <- mkReg(0);
    Reg#(Bit#(7))     rg_in    <- mkReg(0);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_settings;
        dut.settings(SpiLcdSettings_t { frames: rg_run, wr: SpiTiming_t { low: 1, high: 1 }, rd: SpiTiming_t { low: 2, high: 2 } });
        dut.pins.miso(0);
    endrule

    rule r_source;
        dut.pixels.put(test_pixel(rg_src));
        rg_src <= rg_src + 1;
    endrule

    rule r_done (dut.frame_done);
        rg_done <= rg_done + 1;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_monitor;
        UInt#(32) err = rg_err;
        rg_sck  <= dut.pins.sck;
        rg_cs_n <= dut.pins.cs_n;
        if(dut.pins.cs_n == 1 && dut.pins.sck == 0) begin
            $display("ERROR: SCK low without CS");
            err = err + 1;
        end
        if(rg_cs_n == 0 && dut.pins.cs_n == 1) begin
            Integer boot_n  = List::length(boot_bytes);
            Integer frame_n = List::length(frame_bytes) + 180;
            if(rg_index != (rg_seqs == 0 ? fromInteger(boot_n) : fromInteger(frame_n)) || rg_bit != 0) begin
                $display("ERROR: sequence %0d ends after %0d bytes", rg_seqs, rg_index);
                err = err + 1;
            end
            rg_index <= 0;
            rg_seqs  <= rg_seqs + 1;
        end
        else if(dut.pins.cs_n == 0 && rg_sck == 0 && dut.pins.sck == 1) begin
            Bit#(9)   b    = { dut.pins.dc, rg_in, dut.pins.mosi };
            Bit#(9)   want = 0;
            UInt#(32) k    = rg_index - fromInteger(List::length(frame_bytes));
            Bit#(24)  p    = test_pixel(rg_pixel);
            if(rg_seqs == 0)                                         want = boot_bytes[rg_index];
            else if(rg_index < fromInteger(List::length(frame_bytes))) want = frame_bytes[rg_index];
            else case(k % 3)
                0:       want = { 1, p[23:16] };
                1:       want = { 1, p[15:8] };
                default: want = { 1, p[7:0] };
            endcase
            rg_in  <= truncate({ rg_in, dut.pins.mosi });
            rg_bit <= rg_bit + 1;
            if(rg_bit == 7) begin
                rg_index <= rg_index + 1;
                if(rg_seqs != 0 && rg_index >= fromInteger(List::length(frame_bytes)) && k % 3 == 2) rg_pixel <= rg_pixel + 1;
                if(b != want || dut.pins.reset_n == 0) begin
                    $display("ERROR: sequence %0d byte %0d is %03x, expected %03x", rg_seqs, rg_index, b, want);
                    err = err + 1;
                end
            end
        end
        rg_err <= err;
    endrule

    Stmt s = seq
        await(rg_done == 3);
        rg_run <= False;
        await(!dut.busy);
        delay(2000);
        if(rg_err == 0 && rg_done == rg_seqs - 1 && rg_pixel == rg_done * 60 && !dut.busy) $display("PASS: boot and %0d frames of 24 bit pixels in mode 3", rg_done);
        else                                                                               $display("ERROR: %0d mismatches, %0d sequences, %0d pixels", rg_err, rg_seqs, rg_pixel);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
