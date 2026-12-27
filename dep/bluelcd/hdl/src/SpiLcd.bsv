package SpiLcd;

import BuildList :: *;
import FIFOF :: *;
import GetPut :: *;
import List :: *;

import SpiBytes :: *;

typedef enum {
    LCD_CMD,      //data is a command byte, D/C low
    LCD_DATA,     //data is a parameter byte, D/C high
    LCD_RESET,    //drive RESET to data[0]
    LCD_DELAY,    //wait data ticks
    LCD_PIXELS,   //send one frame from the pixel stream
    LCD_END
} LcdOp_t deriving(Bits, Eq, FShow);

typedef struct {
    LcdOp_t op;
    Bit#(8) data;
} LcdEntry_t deriving(Bits, Eq, FShow);

function LcdEntry_t lcd_data(Bit#(8) d) = LcdEntry_t { op: LCD_DATA, data: d };

//a single entry
function List#(LcdEntry_t) lcd_op(LcdOp_t op, Integer value) = List::cons(LcdEntry_t { op: op, data: fromInteger(value) }, Nil);

//a command and its parameters
function List#(LcdEntry_t) lcd_cmd(Bit#(8) cmd, List#(Bit#(8)) params) = List::cons(LcdEntry_t { op: LCD_CMD, data: cmd }, List::map(lcd_data, params));

//frame sequence of controllers with the MIPI DCS commands (ILI9341, ST7789, ...): the window from 0, 0, then its pixels
function List#(LcdEntry_t) lcd_dcs_frame(Integer width, Integer height);
    function List#(Bit#(8)) range(Integer last) = lst(0, 0, fromInteger(div(last, 256)), fromInteger(mod(last, 256)));
    return List::concat(lst(lcd_cmd('h2a, range(width - 1)), lcd_cmd('h2b, range(height - 1)), lcd_cmd('h2c, Nil), lcd_op(LCD_PIXELS, 0), lcd_op(LCD_END, 0)));
endfunction

//display description, fixed at elaboration; both sequences close with LCD_END
typedef struct {
    Integer           width;         //as drawn, after the rotation set in the boot sequence
    Integer           height;
    List#(LcdEntry_t) boot;          //runs once after reset, LCD_DELAY in ms
    List#(LcdEntry_t) frame;         //runs per frame, contains LCD_PIXELS
    Integer           spi_mode;      //0 or 3
    Integer           wr_low_ns;     //shortest SCK low and high times for bytes written
    Integer           wr_high_ns;
    Integer           rd_half_ns;    //shortest SCK half period for bytes read
} LcdPanel_t;

//a bus byte from software, through the CSR map
typedef struct {
    Bit#(21) pad;
    Bool     last;    //release CS after this byte
    Bool     read;    //keep the byte received meanwhile
    Bool     dc;      //D/C level, zero for a command
    Bit#(8)  data;
} LcdXfer_t deriving(Bits, Eq, FShow);

typedef struct {
    Bool        frames;    //redraw continuously
    SpiTiming_t wr;
    SpiTiming_t rd;        //for bytes read
} SpiLcdSettings_t deriving(Bits, Eq, FShow);

(* always_ready, always_enabled *)
interface SpiLcdPins_ifc;
    method Bit#(1) sck;
    method Bit#(1) mosi;
    method Bit#(1) cs_n;
    method Bit#(1) dc;
    method Bit#(1) reset_n;
    (* prefix = "" *)
    method Action  miso((* port = "miso" *) Bit#(1) v);    //asynchronous
endinterface

typedef enum { LCD_ST_IDLE, LCD_ST_FETCH, LCD_ST_EXEC, LCD_ST_DELAY, LCD_ST_PIXELS, LCD_ST_XFER, LCD_ST_RELEASE } LcdState_t deriving(Bits, Eq, FShow);

interface SpiLcd_ifc#(numeric type pixel_w);
    interface Put#(Bit#(pixel_w)) pixels;    //raster order, most significant byte first on the bus
    interface SpiLcdPins_ifc      pins;
    (* always_ready, always_enabled *)
    method Action settings(SpiLcdSettings_t s);
    (* always_ready *)
    method Action boot;                      //run the boot sequence again, after the current frame
    (* always_ready *)
    method Bool   booted;
    (* always_ready *)
    method Bool   busy;
    (* always_ready *)
    method Bool   frame_done;                //pulse
endinterface

/*
 * Display controller for panels with 4-wire SPI: runs the boot sequence after reset, then the frame sequence over and
 * over while frames is set. CS stays low for a whole sequence. Between frames the bytes in f_xfer go out, up to the
 * one marked last, so software can send commands and read registers. tick_cycles is the logic clock in kHz, less only
 * to shorten the delays in simulation.
 */
module mkSpiLcd#(LcdPanel_t panel, Integer tick_cycles, FIFOF#(LcdXfer_t) f_xfer, FIFOF#(Bit#(8)) f_rdata)(SpiLcd_ifc#(pixel_w)) provisos(Add#(8, a__, pixel_w));
    List#(LcdEntry_t)       rom          = List::append(panel.boot, panel.frame);
    Integer                 frame_entry  = List::length(panel.boot);
    Integer                 frame_pixels = panel.width * panel.height;
    Integer                 pixel_bytes  = valueOf(pixel_w) / 8;

    if(List::length(rom) > 256)
        errorM("SpiLcd: the sequences exceed 256 entries");
    if(tick_cycles < 1 || tick_cycles >= 2 ** 20)
        errorM("SpiLcd: tick_cycles must lie in 1 to 2^20 - 1");
    if(frame_pixels < 1 || frame_pixels > 2 ** 20)
        errorM("SpiLcd: a frame must have 1 to 2^20 pixels");
    if(pixel_bytes * 8 != valueOf(pixel_w) || pixel_bytes > 4)
        errorM("SpiLcd: a pixel must have 1 to 4 whole bytes");

    SpiBytes_ifc#(Bit#(1))  i_bus       <- mkSpiBytes(panel.spi_mode, 1, f_rdata);    //the tag is D/C
    FIFOF#(Bit#(pixel_w))   f_pixels    <- mkFIFOF;
    Wire#(SpiLcdSettings_t) w_set       <- mkBypassWire;
    PulseWire               pw_frame    <- mkPulseWire;

    Reg#(Bool)              rg_boot[2]  <- mkCReg(2, True);    //boot sequence requested
    Reg#(Bool)              rg_booted   <- mkReg(False);
    Reg#(LcdState_t)        rg_state    <- mkReg(LCD_ST_IDLE);
    Reg#(UInt#(8))          rg_pc       <- mkReg(0);
    Reg#(LcdEntry_t)        rg_entry    <- mkReg(unpack(0));
    Reg#(UInt#(8))          rg_ticks    <- mkReg(0);
    Reg#(UInt#(20))         rg_cycles   <- mkReg(0);
    Reg#(UInt#(20))         rg_pixel    <- mkReg(0);
    Reg#(UInt#(2))          rg_byte     <- mkReg(0);           //next byte of the pixel
    Reg#(UInt#(4))          rg_release  <- mkReg(0);
    Reg#(Bit#(1))           rg_cs_n     <- mkReg(1);
    Reg#(Bit#(1))           rg_reset_n  <- mkReg(0);

    //software first, then a requested boot, then the next frame
    rule r_idle (rg_state == LCD_ST_IDLE);
        if(rg_booted && f_xfer.notEmpty) begin
            rg_cs_n  <= 0;
            rg_state <= LCD_ST_XFER;
        end
        else if(rg_boot[0]) begin
            rg_boot[0] <= False;
            rg_booted  <= False;
            rg_cs_n    <= 0;
            rg_pc      <= 0;
            rg_state   <= LCD_ST_FETCH;
        end
        else if(w_set.frames) begin
            rg_cs_n  <= 0;
            rg_pc    <= fromInteger(frame_entry);
            rg_state <= LCD_ST_FETCH;
        end
    endrule

    rule r_fetch (rg_state == LCD_ST_FETCH);
        rg_entry <= rom[rg_pc];
        rg_pc    <= rg_pc + 1;
        rg_state <= LCD_ST_EXEC;
    endrule

    //every operation waits for the previous byte
    rule r_exec (rg_state == LCD_ST_EXEC && i_bus.idle);
        LcdState_t next = LCD_ST_FETCH;
        case(rg_entry.op)
            LCD_CMD:    i_bus.send(rg_entry.data, 0, w_set.wr, False);
            LCD_DATA:   i_bus.send(rg_entry.data, 1, w_set.wr, False);
            LCD_RESET:  rg_reset_n <= rg_entry.data[0];
            LCD_DELAY:  next = LCD_ST_DELAY;
            LCD_PIXELS: next = LCD_ST_PIXELS;
            default: begin
                next = LCD_ST_RELEASE;
                if(rg_booted) pw_frame.send;
                rg_booted <= True;
            end
        endcase
        rg_ticks  <= unpack(rg_entry.data);
        rg_cycles <= 0;
        rg_state  <= next;
    endrule

    rule r_delay (rg_state == LCD_ST_DELAY);
        if(rg_ticks == 0) rg_state <= LCD_ST_FETCH;
        else if(rg_cycles == fromInteger(tick_cycles - 1)) begin
            rg_cycles <= 0;
            rg_ticks  <= rg_ticks - 1;
        end
        else rg_cycles <= rg_cycles + 1;
    endrule

    rule r_pixels (rg_state == LCD_ST_PIXELS);
        Bit#(pixel_w) p = f_pixels.first << { pack(rg_byte), 3'd0 };
        i_bus.send(truncateLSB(p), 1, w_set.wr, False);
        if(rg_byte != fromInteger(pixel_bytes - 1)) rg_byte <= rg_byte + 1;
        else begin
            Bool last = rg_pixel == fromInteger(frame_pixels - 1);
            f_pixels.deq;
            rg_byte  <= 0;
            rg_pixel <= last ? 0 : rg_pixel + 1;
            if(last) rg_state <= LCD_ST_FETCH;
        end
    endrule

    rule r_xfer (rg_state == LCD_ST_XFER);
        LcdXfer_t x = f_xfer.first;
        f_xfer.deq;
        i_bus.send(x.data, pack(x.dc), x.read ? w_set.rd : w_set.wr, x.read);
        if(x.last) rg_state <= LCD_ST_RELEASE;
    endrule

    //CS hold, then the minimum CS high time, 8 cycles each
    rule r_release (rg_state == LCD_ST_RELEASE && i_bus.idle);
        rg_release <= rg_release + 1;
        if(rg_release == 7)  rg_cs_n  <= 1;
        if(rg_release == 15) rg_state <= LCD_ST_IDLE;
    endrule

    interface pixels = toPut(f_pixels);

    interface SpiLcdPins_ifc pins;
        method sck     = i_bus.sck;
        method mosi    = i_bus.mosi;
        method cs_n    = rg_cs_n;
        method dc      = i_bus.tag;
        method reset_n = rg_reset_n;
        method miso    = i_bus.miso;
    endinterface

    method settings = w_set._write;
    method Action boot;
        rg_boot[1] <= True;
    endmethod
    method booted     = rg_booted;
    method busy       = rg_state != LCD_ST_IDLE;
    method frame_done = pw_frame;
endmodule

endpackage
