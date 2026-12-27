# ILI9341 display on JM1 (bank 16, 3.3 V). LED of the display module goes to 3.3 V, not to the FPGA.
set_property -dict {PACKAGE_PIN B13 IOSTANDARD LVCMOS33} [get_ports {lcd_reset_n}]
set_property -dict {PACKAGE_PIN A13 IOSTANDARD LVCMOS33} [get_ports {lcd_dc}]
set_property -dict {PACKAGE_PIN A14 IOSTANDARD LVCMOS33} [get_ports {lcd_cs_n}]
set_property -dict {PACKAGE_PIN A15 IOSTANDARD LVCMOS33} [get_ports {lcd_mosi}]
set_property -dict {PACKAGE_PIN A16 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {lcd_miso}]
set_property -dict {PACKAGE_PIN B17 IOSTANDARD LVCMOS33} [get_ports {lcd_sck}]

# MOSI is launched 8 ns before SCK rises: equal delays through the output registers of the I/O cells
set_property IOB TRUE [get_ports {lcd_reset_n lcd_dc lcd_cs_n lcd_mosi lcd_sck}]

# all outputs leave from I/O cell registers, MISO is synchronized
set_false_path -to   [get_ports {lcd_reset_n lcd_dc lcd_cs_n lcd_mosi lcd_sck}]
set_false_path -from [get_ports {lcd_miso}]
