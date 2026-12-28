# OV5640 on J4 through the PA200T_CAM registers (bus 0x4000, see hdl/src/PA200T_CAM.bsv and docs/mipi.md).
# Source after pa200t_jlink.tcl, for example:
#   openocd -f pa200t_jlink.tcl -f pa200t_cam.tcl -c "cam_bringup; cam_status; shutdown"

set cam_tap   pa200t.tap
set cam_instr 0x3
set cam_base  0x4000

proc cam_rd {offset} {
    global cam_tap cam_instr cam_base
    return [bluej_bus_access $cam_tap $cam_instr 0 [expr {$cam_base + $offset}] 0]
}

proc cam_wr {offset value} {
    global cam_tap cam_instr cam_base
    bluej_bus_access $cam_tap $cam_instr 1 [expr {$cam_base + $offset}] $value
}

# CAM_CTRL bits
set cam_reset_n   0x1
set cam_stream_en 0x8

proc cam_ctrl {value} { cam_wr 0x04 $value }

# CSI-2 receiver block (csi2_rx_block) at CAM offset 0x400
proc rx_rd {offset} { return [cam_rd [expr {0x400 + $offset}]] }
proc rx_wr {offset value} { cam_wr [expr {0x400 + $offset}] $value }

# RX_CTRL bits, LANES in [6:4]
set rx_enable  0x1
set rx_lp_gate 0x2
set rx_bit_rev 0x4
set rx_axis_en 0x8

# set or clear single RX_CTRL bits, keeping the others
proc rx_ctrl_bits {mask on} {
    set v [rx_rd 0x04]
    rx_wr 0x04 [expr {$on ? ($v | $mask) : ($v & ~$mask)}]
}

# LP gating of the sync search (default on), off is the HS-only receiver
proc cam_lp_gate {on} { global rx_lp_gate; rx_ctrl_bits $rx_lp_gate $on }

# HS settle time in 125 MHz cycles (RX_LP_SETTLE)
proc cam_settle {cycles} { rx_wr 0x0c $cycles }

# SCCB through the bluei2c register block at 0x80 (I2CCsr, docs/registers.md of bluei2c)
set cam_i2c 0x80

proc cam_i2c_wait {{timeout_ms 1000}} {
    global cam_i2c
    for {set t 0} {$t < $timeout_ms} {incr t} {
        set s [cam_rd [expr {$cam_i2c + 0x10}]]
        if {!($s & 1)} { return $s }
    }
    error "I2C busy timeout"
}

proc cam_i2c_access {op reg {value 0}} {
    global cam_i2c
    cam_wr [expr {$cam_i2c + 0x10}] 0x6
    cam_wr [expr {$cam_i2c + 0x04}] [expr {(($reg & 0xffff) << 16) | 0x3c}]
    cam_wr [expr {$cam_i2c + 0x08}] [expr {$value & 0xff}]
    cam_wr [expr {$cam_i2c + 0x0c}] $op
    set s [cam_i2c_wait]
    if {$s & 4} { error [format "SCCB NACK at 0x%04x" $reg] }
    return [expr {[cam_rd [expr {$cam_i2c + 0x14}]] & 0xff}]
}

proc cam_sccb_write {reg value} { cam_i2c_access 2 $reg $value }
proc cam_sccb_read {reg} { return [cam_i2c_access 1 $reg] }

# sequences of bluei2c seq/ov5640.hex, by entry
array set cam_seq_entry {boot 0 pattern_on 257 pattern_off 259 stream_off 261 stream_on 263 fps5 265 fps30 268}

proc cam_seq {name {timeout_ms 5000}} {
    global cam_i2c cam_seq_entry
    set entry [expr {[info exists cam_seq_entry($name)] ? $cam_seq_entry($name) : $name}]
    cam_i2c_wait
    cam_wr [expr {$cam_i2c + 0x24}] $entry
    for {set t 0} {$t < $timeout_ms} {incr t} {
        set s [cam_rd [expr {$cam_i2c + 0x20}]]
        if {!($s & 1)} { break }
    }
    if {$s & 1}      { error "sequence $name still running" }
    if {$s & 4}      { error [format "sequence %s stopped at a NACK at entry %d" $name [expr {$s >> 16}]] }
    if {!($s & 2)}   { error "sequence $name did not finish" }
}

proc cam_reset {} {
    global cam_reset_n
    cam_ctrl 0
    sleep 20
    cam_ctrl $cam_reset_n
    sleep 30
}

proc cam_id {} {
    return [format "0x%02x%02x" [cam_sccb_read 0x300a] [cam_sccb_read 0x300b]]
}

# {block offset name}: CAM registers and the receiver block
set cam_counters {
    cam 0x10 LP_STATE  cam 0x14 LP_SOT_CLK  cam 0x18 LP_SOT_D0  cam 0x1c LP_SOT_D1  cam 0x5c CAPTURE_STATUS  cam 0x60 STREAM_DROPS
    rx 0x18 BYTE_CLK_KHZ  rx 0x1c DPHY_STATE  rx 0x30 FRAME  rx 0x34 FRAME_LINES  rx 0x38 LAST_HEADER  rx 0x3c LAST_LONG
    rx 0x40 LAST_SHORT  rx 0x44 ECC_BAD  rx 0x48 FRAME_ERROR  rx 0x4c OVERFLOWS  rx 0x50 FRAMES  rx 0x54 FRAME_ENDS
    rx 0x58 LONG  rx 0x5c SHORT  rx 0x60 ECC_CORRECTED  rx 0x64 ECC_ERRORS  rx 0x68 CRC_OK  rx 0x6c CRC_ERRORS
    rx 0x70 LANE_TIMEOUTS  rx 0x74 EOT_ABORTS  rx 0x78 FRAME_ERRORS  rx 0x7c AXIS_DROPS  rx 0x80 HS_BURSTS
    rx 0x84 ESCAPES  rx 0x88 AXIS_FRAMES  rx 0x8c AXIS_LINES  rx 0x90 AXIS_FRAME_LINES
}

proc cam_status {} {
    global cam_counters
    foreach {block offset name} $cam_counters {
        set v [${block}_rd $offset]
        echo [format "%-16s 0x%08x %u" $name $v $v]
    }
}

proc cam_clear {} {
    foreach offset {0x14 0x18 0x1c 0x60 0x68 0x6c 0x70} { cam_wr $offset 0 }
    for {set offset 0x50} {$offset <= 0x8c} {incr offset 4} { rx_wr $offset 0 }
    rx_wr 0x48 0xf
}

proc cam_taps {lane0 lane1} { rx_wr 0x10 [expr {($lane1 << 16) | $lane0}] }

# fills the capture buffer: mode 1 = payload of the next long packet, 2 = raw lane bytes
proc cam_capture {mode {count 64} {timeout_ms 2000}} {
    cam_wr 0x58 $mode
    for {set t 0} {$t < $timeout_ms} {incr t} {
        set s [cam_rd 0x5c]
        if {!($s & 0x10000)} { break }
    }
    set stored [expr {[cam_rd 0x5c] & 0x7ff}]
    set words {}
    for {set i 0} {$i < $count && $i < $stored} {incr i} {
        lappend words [format "%04x" [cam_rd [expr {0x1000 + 4 * $i}]]]
    }
    echo "capture mode $mode: $stored words stored"
    return $words
}

proc cam_dump {words {per_line 16}} {
    for {set i 0} {$i < [llength $words]} {incr i $per_line} {
        echo [format "%4d: %s" $i [join [lrange $words $i [expr {$i + $per_line - 1}]] " "]]
    }
}

# counts per tap setting (both lanes), dwell ms each
proc cam_sweep {{dwell 100}} {
    echo "tap  long  crc_ok  crc_err  ecc_err  timeouts"
    for {set tap 0} {$tap < 32} {incr tap} {
        cam_taps $tap $tap
        cam_clear
        sleep $dwell
        echo [format "%3d %5u %7u %8u %8u %9u" $tap [rx_rd 0x58] [rx_rd 0x68] [rx_rd 0x6c] [rx_rd 0x64] [rx_rd 0x70]]
    }
}

proc cam_bringup {} {
    global cam_reset_n
    echo [format "CAM_ID 0x%08x RX_ID 0x%08x" [cam_rd 0x00] [rx_rd 0x00]]
    cam_reset
    echo "sensor id [cam_id]"
    cam_seq boot
    cam_taps 13 13
    cam_ctrl $cam_reset_n
    sleep 200
}

# Small color picture over JTAG, every step-th pixel of every step-th line, written as a plain PPM.
# Needs a free running YUV422 (YUYV) stream; about 10 s for the default 80x60.
proc cam_thumbnail {file {step 8} {width 640} {height 480}} {
    set f [open $file w]
    set w [expr {$width / $step}]
    set h [expr {$height / $step}]
    puts $f "P3\n$w $h\n255"
    for {set y 0} {$y < $height} {incr y $step} {
        cam_wr 0x64 $y
        cam_wr 0x58 1
        for {set t 0} {$t < 1000} {incr t} {
            if {!([cam_rd 0x5c] & 0x10000)} { break }
        }
        set row {}
        for {set x 0} {$x < $width} {incr x $step} {
            # words are {byte 1, byte 0}: an even pixel pair gives Y0 U and Y1 V
            set pair [expr {($x / 2) * 2}]
            set a [cam_rd [expr {0x1000 + 4 * $pair}]]
            set b [cam_rd [expr {0x1000 + 4 * ($pair + 1)}]]
            set yy [expr {$a & 0xff}]
            set u  [expr {(($a >> 8) & 0xff) - 128}]
            set v  [expr {(($b >> 8) & 0xff) - 128}]
            set r  [expr {int($yy + 1.402 * $v)}]
            set g  [expr {int($yy - 0.344 * $u - 0.714 * $v)}]
            set bl [expr {int($yy + 1.772 * $u)}]
            foreach c {r g bl} {
                if {[set $c] < 0}   { set $c 0 }
                if {[set $c] > 255} { set $c 255 }
            }
            lappend row $r $g $bl
        }
        puts $f [join $row " "]
    }
    close $f
    cam_wr 0x64 0xffff
    echo "wrote $file (${w}x${h})"
}

# UDP streaming (run pa200t_udp_setup.tcl first): long packets go out as datagrams, see cam_udp_rx.py
proc cam_stream_on {} {
    global cam_reset_n cam_stream_en
    cam_ctrl [expr {$cam_reset_n | $cam_stream_en}]
}

proc cam_stream_off {} {
    global cam_reset_n
    cam_ctrl $cam_reset_n
}

proc cam_pattern {on} {
    cam_seq [expr {$on ? "pattern_on" : "pattern_off"}]
}

# LP pin recorder (CAM_CAPTURE mode 3): runs of {levels, header marker, length in 8 ns cycles}, written to a file
# as one line per run: start_ns length_ns clk(pn) d0(pn) d1(pn) [H when a CSI-2 header was decoded in the run]
proc cam_lp_capture {file {timeout_ms 3000}} {
    cam_wr 0x58 3
    for {set t 0} {$t < $timeout_ms} {incr t} {
        if {!([cam_rd 0x5c] & 0x10000)} { break }
    }
    set n [expr {[cam_rd 0x5c] & 0x7ff}]
    set f [open $file w]
    set ns 0
    for {set i 0} {$i < $n} {incr i} {
        set e   [cam_rd [expr {0x1000 + 4 * $i}]]
        set lp  [expr {($e >> 10) & 0x3f}]
        set len [expr {($e & 0x1ff) * 8}]
        set pair {}
        foreach l {0 1 2} { lappend pair [format "%d%d" [expr {($lp >> (2 * $l)) & 1}] [expr {($lp >> (2 * $l + 1)) & 1}]] }
        puts $f [format "%9d %6d clk %s d0 %s d1 %s %s" $ns $len {*}$pair [expr {($e >> 9) & 1 ? "H" : ""}]]
        incr ns $len
    }
    close $f
    echo "LP capture: $n runs, [expr {$ns / 1000}] us, written to $file"
}
