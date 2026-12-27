# ILI9341 on JM1 with the display-only top (hdl/src/PA200T_DISPLAY.bsv) over the on-board FT232H, see docs/lcd.md.
#   openocd -f pa200t_lcd.tcl -c "lcd_load; lcd_check; shutdown"
adapter driver ftdi
ftdi vid_pid 0x0403 0x6014
ftdi layout_init 0x0008 0x000b
adapter speed 5000
transport select jtag
reset_config none

jtag newtap pa200t tap -irlen 6 -expected-id 0x13636093
pld device virtex2 pa200t.tap

source [file join [file dirname [info script]] helpers.tcl]
set lcd_bitstream [file join [file dirname [info script]] .. build display PA200T_DISPLAY PA200T_DISPLAY.bit]

init

# bus over BSCANE2 USER4 (instruction 0x23)
proc lcd_rd {offset} { return [bluej_bus_access pa200t.tap 0x23 0 $offset 0] }
proc lcd_wr {offset value} { bluej_bus_access pa200t.tap 0x23 1 $offset $value }

# FPGA SRAM only, flash is untouched
proc lcd_load {} {
    global lcd_bitstream
    pld load 0 $lcd_bitstream
    runtest 100
    sleep 700
}

proc lcd_status {} {
    set s [lcd_rd 0x10]
    set n [lcd_rd 0x14]
    sleep 1000
    echo [format "id 0x%08x, booted %d, %d frames/s" [lcd_rd 0x00] [expr {$s & 1}] [expr {[lcd_rd 0x14] - $n}]]
}

# drawing on or off, off waits for the end of the frame
proc lcd_frames {on} {
    lcd_wr 0x04 [expr {([lcd_rd 0x04] & ~1) | $on}]
    if {!$on} { while {[lcd_rd 0x10] & 2} { sleep 10 } }
}

# one RGB565 colour over the whole display, lcd_pattern returns to the test pattern
proc lcd_solid {rgb565} { lcd_wr 0x24 [expr {0x10000 | $rgb565}]; lcd_wr 0x04 1 }
proc lcd_pattern {} { lcd_wr 0x24 0; lcd_wr 0x04 1 }

# a command, its parameters and count bytes read, in one CS period
proc lcd_command {cmd {params {}} {count 0}} {
    while {[lcd_rd 0x20] & 0x100} {}
    set xfers [list $cmd]
    foreach p $params { lappend xfers [expr {0x100 | $p}] }
    for {set i 0} {$i < $count} {incr i} { lappend xfers 0x300 }
    set last [expr {[llength $xfers] - 1}]
    for {set i 0} {$i <= $last} {incr i} {
        lcd_wr 0x1c [expr {[lindex $xfers $i] | ($i == $last ? 0x400 : 0)}]
    }
    set bytes {}
    for {set poll 0} {[llength $bytes] < $count && $poll < 200} {incr poll} {
        set d [lcd_rd 0x20]
        if {$d & 0x100} { lappend bytes [expr {$d & 0xff}] }
    }
    return $bytes
}

proc lcd_hex {bytes} {
    set out {}
    foreach b $bytes { lappend out [format "%02x" $b] }
    return [join $out " "]
}

# frame memory at x, y as {r g b}, six bits each in bits 7:2; drawing must be off
proc lcd_pixel {x y} {
    lcd_command 0x2a [list [expr {$x >> 8}] [expr {$x & 0xff}] [expr {$x >> 8}] [expr {$x & 0xff}]]
    lcd_command 0x2b [list 0 $y 0 $y]
    return [lrange [lcd_command 0x2e {} 4] 1 3]
}

# register readback, then sampled pixels of every bar and ramp away from the moving line
proc lcd_check {} {
    lcd_status
    lcd_frames 0
    set bad 0
    foreach {cmd name want} {0x0a "power mode" 0x9c 0x0b "memory access" 0x28 0x0c "pixel format" 0x05} {
        set got [lcd_command $cmd {} 1]
        echo [format "%-14s 0x%s (expected 0x%02x)" $name [lcd_hex $got] $want]
    }
    set line [expr {[lcd_rd 0x14] % 80}]
    set bars {{255 255 255} {255 255 0} {0 255 255} {0 255 0} {255 0 255} {255 0 0} {0 0 255} {0 0 0}}
    set n 0
    foreach y {0 60 135 165 195 225 239} {
        for {set i 0} {$i < 8} {incr i} {
            set x [expr {$i * 40 + 17}]
            set s [expr {$x / 10 * 8}]
            switch $y {
                0       { set want {255 255 255} }
                60      { set want [lindex $bars $i] }
                135     { set want [list $s 0 0] }
                165     { set want [list 0 $s 0] }
                195     { set want [list 0 0 $s] }
                225     { set want [list $s $s $s] }
                default { set want {255 255 255} }
            }
            set near [expr {abs($x / 4 - $line) <= 2}]
            set got [lcd_pixel $x $y]
            set ok [expr {[llength $got] == 3}]
            foreach g $got w $want { if {$g eq "" || abs($g - $w) > 8} { set ok 0 } }
            if {!$near} {
                incr n
                if {!$ok} {
                    incr bad
                    if {$bad <= 8} { echo "pixel $x,$y reads [lcd_hex $got], expected [lcd_hex $want]" }
                }
            }
        }
    }
    echo "frame memory: [expr {$n - $bad}] of $n sampled pixels match"
    lcd_frames 1
}

# expected test pattern pixel as {r g b} like lcd_pixel, line is the position of the moving line (frame modulo 80)
proc lcd_expect {x y line} {
    if {$x == 0 || $x == 319 || $y == 0 || $y == 239} { return {252 252 252} }
    set s [expr {$x / 10}]
    if {$y < 120} {
        set p [lindex {0xffff 0xffe0 0x07ff 0x07e0 0xf81f 0xf800 0x001f 0x0000} [expr {$x / 40}]]
    } elseif {$y < 150} { set p [expr {$s << 11}]
    } elseif {$y < 180} { set p [expr {($s << 6) | (($s >> 4) << 5)}]
    } elseif {$y < 210} { set p $s
    } else { set p [expr {($s << 11) | ($s << 6) | (($s >> 4) << 5) | $s}] }
    if {$x / 4 == $line} { set p [expr {$p ^ 0xffff}] }
    return [lcd_rgb $p]
}

# the display keeps 18 bits: red and blue get their top bit as sixth bit
proc lcd_rgb {p} { return [list [expr {(($p >> 8) & 0xf8) | (($p >> 13) & 4)}] [expr {($p >> 3) & 0xfc}] [expr {(($p << 3) & 0xf8) | (($p >> 2) & 4)}]] }

# count pixels of row y from x on, as a flat list of r g b bytes; drawing must be off
proc lcd_row {y x count} {
    set last [expr {$x + $count - 1}]
    lcd_command 0x2a [list [expr {$x >> 8}] [expr {$x & 0xff}] [expr {$last >> 8}] [expr {$last & 0xff}]]
    lcd_command 0x2b [list 0 $y 0 $y]
    lcd_wr 0x1c 0x02e
    set bytes {}
    set left [expr {3 * $count + 1}]
    while {$left > 0} {
        set n [expr {$left < 15 ? $left : 15}]
        incr left -$n
        for {set i 1} {$i <= $n} {incr i} { lcd_wr 0x1c [expr {$left == 0 && $i == $n ? 0x700 : 0x300}] }
        for {set i 0} {$i < $n} {incr i} {
            for {set d 0; set poll 0} {!($d & 0x100) && $poll < 100} {incr poll} { set d [lcd_rd 0x20] }
            lappend bytes [expr {$d & 0xff}]
        }
    }
    return [lrange $bytes 1 end]
}

# draw for ms with SCK low and high for so many 125 MHz cycles, then compare rows read back at the slow clock
# color: test pattern if empty, else solid RGB565; returns {pixels wrong}
proc lcd_try {low high ms rows {color ""}} {
    set clock [lcd_rd 0x08]
    lcd_wr 0x08 [expr {0x0d0000 | ($high << 8) | $low}]
    if {$color eq ""} { lcd_pattern } else { lcd_solid $color }
    sleep $ms
    lcd_frames 0
    lcd_wr 0x08 0x0d0707
    set line [expr {([lcd_rd 0x14] - 1) % 80}]
    set n 0
    set bad 0
    foreach y $rows {
        set got [lcd_row $y 0 320]
        for {set x 0} {$x < 320} {incr x} {
            incr n
            set want [expr {$color eq "" ? [lcd_expect $x $y $line] : [lcd_rgb $color]}]
            set px [lrange $got [expr {3 * $x}] [expr {3 * $x + 2}]]
            foreach g $px w $want {
                if {($g & 0xfc) != $w} {
                    incr bad
                    if {$bad <= 3} { echo "    $x,$y reads [lcd_hex $px], expected [lcd_hex $want]" }
                    break
                }
            }
        }
    }
    lcd_wr 0x08 $clock
    return [list $n $bad]
}

# all patterns at each {low high} write timing, e.g. lcd_sweep {{7 7} {2 2} {2 1}}
proc lcd_sweep {timings {ms 400}} {
    foreach t $timings {
        set low  [lindex $t 0]
        set high [lindex $t 1]
        set n 0
        set bad 0
        foreach {rows color} {{1 60 135 165 195 225} "" {120} 0x5555 {120} 0xaaaa {120} 0x00ff {120} 0xff00} {
            set r [lcd_try $low $high $ms $rows $color]
            incr n [lindex $r 0]
            incr bad [lindex $r 1]
        }
        echo [format "low %d high %d, %5.2f MHz: %d of %d pixels wrong" $low $high [expr {125.0 / ($low + $high)}] $bad $n]
    }
    lcd_pattern
}

# reset and boot the display count times at the current clock, then read the registers the boot sequence sets
proc lcd_reboot {{count 1}} {
    set bad 0
    lcd_frames 0
    for {set i 0} {$i < $count} {incr i} {
        lcd_wr 0x18 1
        sleep 600
        while {([lcd_rd 0x10] & 3) != 1} { sleep 10 }
        foreach {cmd want} {0x0a 0x9c 0x0b 0x28 0x0c 0x05} {
            set got [lcd_command $cmd {} 1]
            if {$got != $want} { incr bad; echo "register $cmd reads [lcd_hex $got] after boot $i" }
        }
    }
    lcd_frames 1
    echo "$count boots, $bad registers wrong"
}
