package Ili9341;

import BuildList :: *;
import List :: *;

import SpiLcd :: *;

//memory access control for a rotation in quarter turns, 0 is portrait, all with a BGR panel
function Bit#(8) ili9341_madctl(Integer rotation);
    case(rotation)
        0:       return 'h48;
        1:       return 'h28;
        2:       return 'h88;
        3:       return 'he8;
        default: return error("Ili9341: the rotation must lie in 0 to 3");
    endcase
endfunction

/*
 * Power-up of the common 240x320 ILI9341 modules, delays in ms. The commands above 0xc7 and 0xef are the undocumented
 * power and gamma settings every vendor example sends. 16 bits per pixel, about 79 frames/s panel refresh.
 */
function List#(LcdEntry_t) ili9341_boot(Integer rotation) = List::concat(lst(
    lcd_op(LCD_RESET, 0),
    lcd_op(LCD_DELAY, 10),
    lcd_op(LCD_RESET, 1),
    lcd_op(LCD_DELAY, 120),
    lcd_cmd('h01, Nil),                                     //software reset, enough if RESET is not wired
    lcd_op(LCD_DELAY, 150),
    lcd_cmd('hef, lst('h03, 'h80, 'h02)),
    lcd_cmd('hcf, lst('h00, 'hc1, 'h30)),                   //power control B
    lcd_cmd('hed, lst('h64, 'h03, 'h12, 'h81)),             //power on sequence
    lcd_cmd('he8, lst('h85, 'h00, 'h78)),                   //driver timing A
    lcd_cmd('hcb, lst('h39, 'h2c, 'h00, 'h34, 'h02)),       //power control A
    lcd_cmd('hf7, lst('h20)),                               //pump ratio
    lcd_cmd('hea, lst('h00, 'h00)),                         //driver timing B
    lcd_cmd('hc0, lst('h23)),                               //GVDD 4.6 V
    lcd_cmd('hc1, lst('h10)),                               //step-up factor
    lcd_cmd('hc5, lst('h3e, 'h28)),                         //VCOM
    lcd_cmd('hc7, lst('h86)),                               //VCOM offset
    lcd_cmd('h36, lst(ili9341_madctl(rotation))),           //memory access
    lcd_cmd('h3a, lst('h55)),                               //16 bits per pixel
    lcd_cmd('hb1, lst('h00, 'h18)),                         //frame rate
    lcd_cmd('hb6, lst('h08, 'h82, 'h27)),                   //display function
    lcd_cmd('hf2, lst('h00)),                               //3-gamma off
    lcd_cmd('h26, lst('h01)),                               //gamma curve 1
    lcd_cmd('he0, lst('h0f, 'h31, 'h2b, 'h0c, 'h0e, 'h08, 'h4e, 'hf1, 'h37, 'h07, 'h10, 'h03, 'h0e, 'h09, 'h00)),
    lcd_cmd('he1, lst('h00, 'h0e, 'h14, 'h03, 'h11, 'h07, 'h31, 'hc1, 'h48, 'h08, 'h0f, 'h0c, 'h31, 'h36, 'h0f)),
    lcd_cmd('h11, Nil),                                     //sleep out
    lcd_op(LCD_DELAY, 150),
    lcd_cmd('h29, Nil),                                     //display on
    lcd_op(LCD_DELAY, 20),
    lcd_op(LCD_END, 0)
));

//SCK as in the data sheet: a write cycle takes at least 100 ns, a read cycle 150 ns
function LcdPanel_t ili9341_panel(Integer rotation);
    Integer width  = mod(rotation, 2) == 1 ? 320 : 240;
    Integer height = 560 - width;
    return LcdPanel_t {
        width:      width,
        height:     height,
        boot:       ili9341_boot(rotation),
        frame:      lcd_dcs_frame(width, height),
        spi_mode:   0,
        wr_low_ns:  50,
        wr_high_ns: 50,
        rd_half_ns: 100
    };
endfunction

endpackage
