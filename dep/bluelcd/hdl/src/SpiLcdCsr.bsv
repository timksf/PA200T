package SpiLcdCsr;

import FIFOF :: *;
import GetPut :: *;

import BlueCSRCore :: *;

import SpiBytes :: *;
import SpiLcd :: *;

interface SpiLcdCsr_ifc#(numeric type pixel_w);
    interface Put#(Bit#(pixel_w)) pixels;
    interface SpiLcdPins_ifc      pins;
endinterface

/*
 * Composable register block (0x00 to 0x20) around one mkSpiLcd, the enclosing design owns csr_regmap_def. It boots and
 * draws without software. clk_khz turns the panel's SCK times into the reset values of LCD_CLOCK, tick_cycles is the
 * same number, less only to shorten the delays in simulation.
 */
module [BlueCSRCtx_t#(32, 32)] spi_lcd_csrs#(LcdPanel_t panel, Integer clk_khz, Integer tick_cycles)(SpiLcdCsr_ifc#(pixel_w)) provisos(Add#(8, a__, pixel_w));
    FIFOF#(LcdXfer_t)    f_xfer  <- mkSizedFIFOF(16);
    FIFOF#(Bit#(8))      f_rdata <- mkGSizedFIFOF(True, False, 16);
    SpiLcd_ifc#(pixel_w) i_lcd   <- mkSpiLcd(panel, tick_cycles, f_xfer, f_rdata);

    UInt#(8) wr_low  = fromInteger(spi_cycles(clk_khz, panel.wr_low_ns));
    UInt#(8) wr_high = fromInteger(spi_cycles(clk_khz, panel.wr_high_ns));
    UInt#(8) rd_half = fromInteger(spi_cycles(clk_khz, panel.rd_half_ns));

    csr_reg_def('h00, "LCD_ID", "Block identity");
                        csr_reg_rc(     'h00, Bit#(32)'('h534c4344), 0,                   "ID",      "Identity",      "ASCII SLCD.");

    csr_reg_def('h04, "LCD_CTRL", "Drawing");
    let rg_frames    <- csr_reg_rw(     'h04, True,                  0,                   "FRAMES",  "Frames",        "Redraws continuously. Zero stops after the current frame.");

    csr_reg_def('h08, "LCD_CLOCK", "SPI clock, resets to the panel's timing");
    let rg_wr_low    <- csr_reg_rw(     'h08, wr_low,                0,                   "WR_LOW",  "Write low",     "Logic clock cycles SCK stays low per bit written.");
    let rg_wr_high   <- csr_reg_rw(     'h08, wr_high,               8,                   "WR_HIGH", "Write high",    "Cycles SCK stays high per bit written.");
    let rg_rd_half   <- csr_reg_rw(     'h08, rd_half,               16,                  "RD_HALF", "Read half",     "Cycles per SCK half period for bytes read.");

    csr_reg_def('h0c, "LCD_SIZE", "Pixels per frame");
                        csr_reg_rc(     'h0c, UInt#(16)'(fromInteger(panel.width)),  0,   "WIDTH",   "Width",         "Pixels per line.");
                        csr_reg_rc(     'h0c, UInt#(16)'(fromInteger(panel.height)), 16,  "HEIGHT",  "Height",        "Lines.");

    csr_reg_def('h10, "LCD_STATUS", "Controller state");
    let rg_booted    <- csr_reg_ro(     'h10, False,                 0,                   "BOOTED",  "Booted",        "The boot sequence is through.");
    let rg_busy      <- csr_reg_ro(     'h10, False,                 1,                   "BUSY",    "Busy",          "A sequence, a frame or software bytes are on the bus.");

    csr_reg_def('h14, "LCD_FRAMES", "Frames drawn");
                        csr_reg_counter('h14, UInt#(32)'(0),         0, i_lcd.frame_done, "COUNT",   "Frames",        "Writable, e.g. to clear.");

    function Bool boot_valid(Bit#(32) data, Bit#(4) strb) = data == 1;

    function ActionValue#(BlueCSRResponse_t) boot_start(Bit#(32) data, Bit#(4) strb);
        actionvalue
            i_lcd.boot;
            return CSR_OKAY;
        endactionvalue
    endfunction

    csr_reg_def('h18, "LCD_BOOT", "Run the boot sequence again");
                        csr_reg_act_wo( 'h18, Bit#(1)'(0),           0, boot_valid, CSR_SLVERR, boot_start, "START", "Start", "Write 1 to reset and set up the display after the current frame.");

    csr_reg_def('h1c, "LCD_XFER", "Byte to send");
                        csr_reg_fifo_wo('h1c, f_xfer,                                     "XFER",    "Transfer",      "Bits 7:0 the byte, 8 the D/C level (0 command), 9 keep the received byte, 10 last byte, releases CS. Goes out between frames; 16 bytes deep, SLVERR when full.");

    csr_reg_def('h20, "LCD_RDATA", "Received byte");
                        csr_reg_fifo_ro_valid('h20, f_rdata,                              "DATA",    "Data",          "One byte per LCD_XFER byte with bit 9 set; reading takes it.", "VALID", "Valid", "A byte was read.");

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_status;
        i_lcd.settings(SpiLcdSettings_t { frames: rg_frames, wr: SpiTiming_t { low: rg_wr_low, high: rg_wr_high }, rd: SpiTiming_t { low: rg_rd_half, high: rg_rd_half } });
        rg_booted <= i_lcd.booted;
        rg_busy   <= i_lcd.busy;
    endrule

    interface pixels = i_lcd.pixels;
    interface pins   = i_lcd.pins;
endmodule

endpackage
