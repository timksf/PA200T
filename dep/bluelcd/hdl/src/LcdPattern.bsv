package LcdPattern;

import FIFOF :: *;
import GetPut :: *;

import BlueCSRCore :: *;

typedef struct {
    Bool     solid;    //one colour instead of the pattern
    Bit#(16) color;    //RGB565
} LcdPatternSettings_t deriving(Bits, Eq, FShow);

function Bit#(16) bar_color(Bit#(3) bar);
    case(bar)
        0: return 'hffff;    //white
        1: return 'hffe0;    //yellow
        2: return 'h07ff;    //cyan
        3: return 'h07e0;    //green
        4: return 'hf81f;    //magenta
        5: return 'hf800;    //red
        6: return 'h001f;    //blue
        default: return 'h0000;
    endcase
endfunction

/*
 * RGB565 test pattern in raster order: eight colour bars in the upper half, below them red, green, blue and grey ramps
 * of 32 steps, a one pixel white border and an inverted 4 pixel line that moves to the right with every frame.
 */
module mkLcdPattern#(Integer width, Integer height, LcdPatternSettings_t settings)(Get#(Bit#(16)));
    if(width < 64 || width > 2048 || height < 16 || height > 2048)
        errorM("LcdPattern: the size must lie in 64x16 to 2048x2048");

    Integer          step_w   = width / 32;    //the last step takes the rest

    FIFOF#(Bit#(16)) f_out    <- mkFIFOF;

    Reg#(UInt#(11))  rg_x     <- mkReg(0);
    Reg#(UInt#(11))  rg_y     <- mkReg(0);
    Reg#(UInt#(6))   rg_sub   <- mkReg(0);     //pixel within a step
    Reg#(Bit#(5))    rg_step  <- mkReg(0);     //32 steps per line, four per bar
    Reg#(UInt#(9))   rg_line  <- mkReg(0);     //position of the moving line, 4 pixels

    rule r_pixel;
        Bool     x_last   = rg_x == fromInteger(width - 1);
        Bool     y_last   = rg_y == fromInteger(height - 1);
        Bool     border   = rg_x == 0 || x_last || rg_y == 0 || y_last;
        Bool     sub_last = rg_sub == fromInteger(step_w - 1);
        Bit#(16) p        = bar_color(rg_step[4:2]);
        if(rg_y >= fromInteger(height * 7 / 8))      p = { rg_step, rg_step, rg_step[4], rg_step };
        else if(rg_y >= fromInteger(height * 6 / 8)) p = { 11'd0, rg_step };
        else if(rg_y >= fromInteger(height * 5 / 8)) p = { 5'd0, rg_step, rg_step[4], 5'd0 };
        else if(rg_y >= fromInteger(height * 4 / 8)) p = { rg_step, 11'd0 };
        if(truncate(rg_x >> 2) == rg_line) p = ~p;
        if(border) p = 'hffff;
        f_out.enq(settings.solid ? settings.color : p);

        rg_x   <= x_last ? 0 : rg_x + 1;
        rg_sub <= x_last || sub_last ? 0 : rg_sub + 1;
        if(x_last)                         rg_step <= 0;
        else if(sub_last && rg_step != '1) rg_step <= rg_step + 1;
        if(x_last) begin
            rg_y <= y_last ? 0 : rg_y + 1;
            if(y_last) rg_line <= rg_line == fromInteger(width / 4 - 1) ? 0 : rg_line + 1;
        end
    endrule

    return toGet(f_out);
endmodule

//mkLcdPattern with its settings register at offs, composable like spi_lcd_csrs
module [BlueCSRCtx_t#(32, 32)] lcd_pattern_csrs#(Integer offs, Integer width, Integer height)(Get#(Bit#(16)));
    csr_reg_def(offs, "LCD_PATTERN", "Test pattern");
    let rg_color     <- csr_reg_rw(     offs, Bit#(16)'(0),          0,                   "RGB565",  "Colour",        "Colour for SOLID: red in bits 15:11, green in 10:5, blue in 4:0.");
    let rg_solid     <- csr_reg_rw(     offs, False,                 16,                  "SOLID",   "Solid",         "Draws one colour instead of the test pattern.");

    Get#(Bit#(16)) i_pattern <- mkLcdPattern(width, height, LcdPatternSettings_t { solid: rg_solid, color: rg_color });
    return i_pattern;
endmodule

endpackage
