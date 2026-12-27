BlueLCD ILI9341 in landscape at a 125 MHz logic clock, with the test pattern

| Address | Register | Register Description | Field | Bits | Access | Reset | Field Description |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0x00 | LCD_ID | Block identity | ID | [31:00] | RC | 0x534c4344 | ASCII SLCD. |
| 0x04 | LCD_CTRL | Drawing | FRAMES | [00:00] | RW | 0x1 | Redraws continuously. Zero stops after the current frame. |
| 0x08 | LCD_CLOCK | SPI clock, resets to the panel's timing | WR_LOW | [07:00] | RW | 0x7 | Logic clock cycles SCK stays low per bit written. |
|  |  |  | WR_HIGH | [15:08] | RW | 0x7 | Cycles SCK stays high per bit written. |
|  |  |  | RD_HALF | [23:16] | RW | 0xd | Cycles per SCK half period for bytes read. |
| 0x0c | LCD_SIZE | Pixels per frame | WIDTH | [15:00] | RC | 0x140 | Pixels per line. |
|  |  |  | HEIGHT | [31:16] | RC | 0xf0 | Lines. |
| 0x10 | LCD_STATUS | Controller state | BOOTED | [00:00] | RO | 0x0 | The boot sequence is through. |
|  |  |  | BUSY | [01:01] | RO | 0x0 | A sequence, a frame or software bytes are on the bus. |
| 0x14 | LCD_FRAMES | Frames drawn | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x18 | LCD_BOOT | Run the boot sequence again | START | [00:00] | WO | 0x0 | Write 1 to reset and set up the display after the current frame. |
| 0x1c | LCD_XFER | Byte to send | XFER | [31:00] | WO | 0x0 | Bits 7:0 the byte, 8 the D/C level (0 command), 9 keep the received byte, 10 last byte, releases CS. Goes out between frames; 16 bytes deep, SLVERR when full. |
| 0x20 | LCD_RDATA | Received byte | DATA | [07:00] | RO | 0x0 | One byte per LCD_XFER byte with bit 9 set; reading takes it. |
|  |  |  | VALID | [08:08] | RO | 0x0 | A byte was read. |
| 0x24 | LCD_PATTERN | Test pattern | RGB565 | [15:00] | RW | 0x0 | Colour for SOLID: red in bits 15:11, green in 10:5, blue in 4:0. |
|  |  |  | SOLID | [16:16] | RW | 0x0 | Draws one colour instead of the test pattern. |

