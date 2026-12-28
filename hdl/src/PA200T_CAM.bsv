package PA200T_CAM;

import BRAM :: *;
import BRAMFIFO :: *;
import Clocks :: *;
import DefaultValue :: *;
import FIFOF :: *;
import GetPut :: *;
import Connectable :: *;
import AXI4_Stream :: *;
import Vector :: *;

import BlueCSRCore :: *;
import BlueCSRAXI4LiteAdapter :: *;
import BlueAXI :: *;
import Axi4Lite :: *;
import BlueXilinx :: *;
import BlueI2C :: *;
import BlueMipi :: *;
import DphyRx7 :: *;

import PA200T_PADS :: *;

/*
 * OV5640 camera on J4: MCLK, reset, SCCB and a two-lane CSI-2 receiver with a capture buffer and the UDP
 * stream. D-PHY pads -> DphyRx7 (byte clock) -> csi2_rx_block (registers at 0x400, AXI4-Stream) -> events:
 * capture buffer, stream FIFO, LP debug counters. Register map: cam_regs.
 */
typedef 2 CamLanes;

(* always_ready *)
interface PA200T_MIPI_ifc;
    (* always_enabled, prefix = "" *)
    method Action data_hs((* port = "data_hs_p" *) Bit#(2) p, (* port = "data_hs_n" *) Bit#(2) n);
    (* always_enabled, prefix = "" *)
    method Action lp((* port = "clk_lp_p" *) Bit#(1) clk_p, (* port = "clk_lp_n" *) Bit#(1) clk_n, (* port = "data_lp_p" *) Bit#(2) data_p, (* port = "data_lp_n" *) Bit#(2) data_n);
    method Bit#(1) cam_clk;
    method Bit#(1) cam_reset_n;
    interface Inout#(Bit#(1)) cam_i2c_scl;
    interface Inout#(Bit#(1)) cam_i2c_sda;
endinterface

interface CamRegs_ifc;
    method Bool                                         sensor_reset_n;
    method Bool                                         stream_enable;
    method Bool                                         irq;
    interface I2CPins_ifc                               i2c;
    interface AXI4_Stream_Wr_Fab#(TMul#(CamLanes, 8), 1) axis;
endinterface

function Bool is_header(Maybe#(Csi2Event_t#(n)) e) = e matches tagged Valid (tagged Header .h) ? True : False;

//the stream takes frame starts, long packet headers, their payload and CRC results
function Bool is_stream(Maybe#(Csi2Event_t#(n)) e);
    case(e) matches
        tagged Valid (tagged Header .h): return h.dt == 'h00 || h.dt >= 'h10;
        tagged Valid (tagged Payload .x): return True;
        tagged Valid (tagged LongEnd .ok): return True;
        default: return False;
    endcase
endfunction

module [BlueCSRCtx_t#(32, 32)] cam_regs#(DphyFrontEnd_ifc#(CamLanes) phy, Bit#(6) lp, FIFOF#(Csi2Event_t#(CamLanes)) f_stream)(CamRegs_ifc);
    BRAM_Configure cfg_cap = defaultValue;
    cfg_cap.memorySize = 1024;

    BRAM2Port#(UInt#(10), Bit#(16))      i_cap        <- mkBRAM2Server(cfg_cap);
    RWire#(Bit#(2))                      w_cap_cmd    <- mkRWire;
    RWire#(Tuple2#(UInt#(10), Bit#(16))) w_cap_wr     <- mkRWire;
    RWire#(Csi2Event_t#(CamLanes))       w_stream     <- mkRWire;
    RWire#(Bit#(16))                     w_run        <- mkRWire;      //an LP run ended: {levels, header seen, length}

    Reg#(Bit#(6))                        rg_lp_meta   <- mkReg(0);
    Reg#(Bit#(6))                        rg_lp_prev   <- mkReg('h3f);
    Reg#(UInt#(16))                      rg_lines_cur <- mkReg(0);
    Reg#(UInt#(3))                       rg_cap_mode  <- mkReg(0);      //0 idle, 1 armed for a long packet, 2 payload, 3 raw, 4 LP
    Reg#(Bit#(6))                        rg_run_lp    <- mkReg(0);      //LP capture: levels, length and header marker of the current run
    Reg#(UInt#(9))                       rg_run_len   <- mkReg(0);
    Reg#(Bool)                           rg_run_hdr   <- mkReg(False);

    PulseWire                            pw_drop      <- mkPulseWire;
    Vector#(3, PulseWire)                pw_sot       <- replicateM(mkPulseWire);
    Vector#(3, PulseWire)                pw_lp_exit   <- replicateM(mkPulseWire);

    csr_regmap_def("PA200T_CAM", "OV5640 MIPI CSI-2 camera on J4");

    csr_reg_def('h00, "CAM_ID", "Map identity");
                        csr_reg_rc(     'h00, Bit#(32)'('h4d495049), 0,                                                     "ID",          "Identity",       "ASCII MIPI.");

    csr_reg_def('h04, "CAM_CTRL", "Sensor controls");
    let rg_reset_n   <- csr_reg_rw(     'h04, True,                  0,                                                     "RESET_N",     "Sensor run",     "Zero holds the sensor in reset; MCLK always runs. Out of reset from configuration, so the boot sequence can set it up.");
    let rg_stream    <- csr_reg_rw(     'h04, False,                 3,                                                     "STREAM_EN",   "Stream",         "Forwards frame starts and long packets to the UDP stream.");

    csr_reg_def('h10, "CAM_LP_STATE", "LP pin levels");
    let rg_lp        <- csr_reg_ro(     'h10, Bit#(6)'(0),           0,                                                     "LEVELS",      "Levels",         "Bits clk_p, clk_n, d0_p, d0_n, d1_p, d1_n from bit 0, sampled at 125 MHz.");

    csr_reg_def('h14, "CAM_LP_SOT_CLK", "LP-11 to LP-01 transitions of the clock lane");
                        csr_reg_counter('h14, UInt#(32)'(0),         0, pw_sot[0],                                          "COUNT",       "Clock lane",     "Writable, e.g. to clear.");
    csr_reg_def('h18, "CAM_LP_SOT_D0", "LP-11 to LP-01 transitions of data lane 0");
                        csr_reg_counter('h18, UInt#(32)'(0),         0, pw_sot[1],                                          "COUNT",       "Lane 0",         "Writable, e.g. to clear.");
    csr_reg_def('h1c, "CAM_LP_SOT_D1", "LP-11 to LP-01 transitions of data lane 1");
                        csr_reg_counter('h1c, UInt#(32)'(0),         0, pw_sot[2],                                          "COUNT",       "Lane 1",         "Writable, e.g. to clear.");

    csr_reg_def('h58, "CAM_CAPTURE", "Fill the capture buffer");

    csr_reg_def('h5c, "CAM_CAPTURE_STATUS", "Capture buffer state");
    let rg_cap_count <- csr_reg_ro(     'h5c, UInt#(11)'(0),         0,                                                     "COUNT",       "Words",          "16-bit words stored by the current or last capture.");
    let rg_cap_busy  <- csr_reg_ro(     'h5c, False,                 16,                                                    "BUSY",        "Busy",           "Armed or capturing.");

    csr_reg_def('h60, "CAM_STREAM_DROPS", "Stream words dropped because the stream FIFO was full");
                        csr_reg_counter('h60, UInt#(32)'(0),         0, pw_drop,                                            "COUNT",       "Drops",          "Writable, e.g. to clear.");

    csr_reg_def('h64, "CAM_CAPTURE_LINE", "Line selected by payload captures");
    let rg_cap_line  <- csr_reg_rw(     'h64, UInt#(16)'('hffff),    0,                                                     "LINE",        "Line",           "Long packet index after the frame start, 0xFFFF takes the next long packet.");

    csr_reg_def('h68, "CAM_LP_EXIT_CLK", "LP-11 exits of the clock lane");
                        csr_reg_counter('h68, UInt#(32)'(0),         0, pw_lp_exit[0],                                      "COUNT",       "Clock lane",     "Any change away from LP-11. Writable, e.g. to clear.");
    csr_reg_def('h6c, "CAM_LP_EXIT_D0", "LP-11 exits of data lane 0");
                        csr_reg_counter('h6c, UInt#(32)'(0),         0, pw_lp_exit[1],                                      "COUNT",       "Lane 0",         "Any change away from LP-11. Writable, e.g. to clear.");
    csr_reg_def('h70, "CAM_LP_EXIT_D1", "LP-11 exits of data lane 1");
                        csr_reg_counter('h70, UInt#(32)'(0),         0, pw_lp_exit[2],                                      "COUNT",       "Lane 1",         "Any change away from LP-11. Writable, e.g. to clear.");

    //snapshot of the last lane timeout
    csr_reg_def('he4, "CAM_TO_WIN0", "Lane 0 raw window at the last lane timeout");
    let rg_to_win0   <- csr_reg_ro(     'he4, Bit#(32)'(0),          0,                                                     "BITS",        "Window",         "Bit 0 the earliest, the current byte in bits 31:24.");
    csr_reg_def('he8, "CAM_TO_WIN1", "Lane 1 raw window at the last lane timeout");
    let rg_to_win1   <- csr_reg_ro(     'he8, Bit#(32)'(0),          0,                                                     "BITS",        "Window",         "Bit 0 the earliest, the current byte in bits 31:24.");
    csr_reg_def('hec, "CAM_TO_INFO", "Lock state at the last lane timeout");
    let rg_to_lock   <- csr_reg_ro(     'hec, Bit#(2)'(0),           0,                                                     "LOCKED",      "Locked",         "Lanes locked in the cycle before, lane 0 in bit 0.");
    let rg_to_arm    <- csr_reg_ro(     'hec, Bit#(2)'(0),           2,                                                     "ARMED",       "Armed",          "Armed lanes, lane 0 in bit 2.");
    let rg_to_off0   <- csr_reg_ro(     'hec, Bit#(3)'(0),           4,                                                     "OFF0",        "Offset 0",       "Lane 0 sync bit offset.");
    let rg_to_off1   <- csr_reg_ro(     'hec, Bit#(3)'(0),           8,                                                     "OFF1",        "Offset 1",       "Lane 1 sync bit offset.");
    let rg_to_since  <- csr_reg_ro(     'hec, UInt#(16)'(0),         16,                                                    "SINCE",       "Since armed",    "Byte clocks since lane 0 was armed, saturating.");

    function Bool cap_valid(Bit#(32) data, Bit#(4) strb) = data >= 1 && data <= 3;

    function ActionValue#(BlueCSRResponse_t) cap_start(Bit#(32) data, Bit#(4) strb);
        actionvalue
            w_cap_cmd.wset(data[1:0]);
            return CSR_OKAY;
        endactionvalue
    endfunction

                        csr_reg_act_wo( 'h58, Bit#(2)'(0),           0, cap_valid, CSR_SLVERR, cap_start,                    "MODE",        "Mode",           "Write 1 to store the payload of the next long packet selected by CAPTURE_LINE, 2 to store 1024 cycles of raw lane bytes, 3 to record the LP pins: runs of {LP levels[15:10], header seen[9], 125 MHz cycles[8:0]}.");

    //SCCB master with the OV5640 sequences of bluei2c (seq/ov5640.hex, copied next to the build by synth.tcl),
    //the boot sequence at entry 0 runs after reset; 312 cycles per quarter SCL period give 100 kHz
    I2CSeqConfig_t#(16, 8, 9) cfg_seq = I2CSeqConfig_t { rom: tagged Valid "ov5640.hex", writable: True, device: 'h3c, tick_cycles: 125000 };
    I2CPins_ifc      i_i2c       <- csr_block('h80, 'h40, "", i2c_csrs(312, cfg_seq));

    //CSI-2 receiver, 13 taps center the error-free window at 111 Mb/s
    Csi2RxCfg_t      cfg_rx      = Csi2RxCfg_t { lp_filter: 2, ms_cycles: 125000, axis_depth: 512, taps: 13, stats: True, debug: True };
    Csi2RxBlock_ifc#(CamLanes) i_rx <- csr_block('h400, 'h100, "", csi2_rx_block(cfg_rx, phy));

    csr_region_bram('h1000, 'h1000, True, CSR_SLVERR, i_cap.portB, "CAPTURE", "Capture buffer, one 16-bit word {lane 1 byte, lane 0 byte} per 32-bit location");

    //LP pads {d1_n, d1_p, d0_n, d0_p, clk_n, clk_p}
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp_in;
        i_rx.data.lp({ lp[1], lp[0] }, cons({ lp[3], lp[2] }, cons({ lp[5], lp[4] }, nil)));
    endrule

    //LP levels: two flops, then LP-11 -> LP-01 and any exit from LP-11 per lane (pair bits {n, p})
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp_levels;
        rg_lp_meta <= lp;
        rg_lp      <= rg_lp_meta;
        rg_lp_prev <= rg_lp;
        for(Integer l = 0; l < 3; l = l + 1) begin
            Bit#(2) prev = rg_lp_prev[2 * l + 1:2 * l];
            Bit#(2) now  = rg_lp[2 * l + 1:2 * l];
            if(prev == 'b11 && now == 'b10) pw_sot[l].send;
            if(prev == 'b11 && now != 'b11) pw_lp_exit[l].send;
        end
    endrule

    //LP runs: a run of equal levels ends on a change, after 511 cycles or with a decoded header
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp_runs;
        Bool hdr     = is_header(i_rx.data.decoded);
        Bool end_run = rg_lp != rg_run_lp || rg_run_len == 511 || hdr;
        if(end_run && rg_run_len != 0) w_run.wset({ rg_run_lp, pack(rg_run_hdr), pack(rg_run_len) });
        rg_run_lp  <= end_run ? rg_lp : rg_run_lp;
        rg_run_len <= end_run ? 1 : rg_run_len + 1;
        rg_run_hdr <= end_run ? hdr : rg_run_hdr;
    endrule

    //index of the current long packet within its frame, for CAPTURE_LINE
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lines;
        if(i_rx.data.decoded matches tagged Valid (tagged Header .h)) begin
            if(h.dt == 'h00)      rg_lines_cur <= 0;
            else if(h.dt >= 'h10) rg_lines_cur <= rg_lines_cur + 1;
        end
    endrule

    //frame starts and long packets to the UDP stream
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_stream_fwd;
        Maybe#(Csi2Event_t#(CamLanes)) rx = i_rx.data.decoded;
        if(rg_stream && is_stream(rx)) begin
            if(f_stream.notFull) w_stream.wset(validValue(rx));
            else                 pw_drop.send;
        end
    endrule

    //lane timeout snapshot
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_timeout (i_rx.data.timeout matches tagged Valid .t);
        rg_to_win0  <= t.win[0];
        rg_to_win1  <= t.win[1];
        rg_to_lock  <= pack(t.locked);
        rg_to_arm   <= pack(t.armed);
        rg_to_since <= t.since;
        rg_to_off0  <= pack(t.offs[0]);
        rg_to_off1  <= pack(t.offs[1]);
    endrule

    //capture buffer: payload of the selected long packet (mode 1 armed, 2 storing), raw lane bytes (3) or LP runs (4)
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_capture;
        Maybe#(Csi2Event_t#(CamLanes)) rx   = i_rx.data.decoded;
        Bool                           pick = rg_cap_line == 'hffff || rg_cap_line == rg_lines_cur;
        Maybe#(Bit#(16))               word = tagged Invalid;
        UInt#(3)                       mode = rg_cap_mode;
        case(rx) matches
            tagged Valid (tagged Header .h) &&& (rg_cap_mode == 1 && h.dt >= 'h10 && pick): mode = 2;
            tagged Valid (tagged Payload .x) &&& (rg_cap_mode == 2):                       word = tagged Valid pack(x.data);
            tagged Valid (tagged Raw .x) &&& (rg_cap_mode == 3):                           word = tagged Valid pack(x);
        endcase
        if(rg_cap_mode == 4) word = w_run.wget;

        UInt#(11) count = rg_cap_count;
        if(word matches tagged Valid .w) begin
            w_cap_wr.wset(tuple2(truncate(count), w));
            count = count + 1;
        end
        Bool line_end = False;
        if(rx matches tagged Valid (tagged Payload .x) &&& (rg_cap_mode == 2)) line_end = x.last;
        if(count == 1024 || line_end) mode = 0;

        if(w_cap_cmd.wget matches tagged Valid .c) begin
            count = 0;
            mode  = c == 1 ? 1 : (c == 2 ? 3 : 4);
            if(c == 2) i_rx.data.capture_raw;
        end
        rg_cap_mode  <= mode;
        rg_cap_count <= count;
        rg_cap_busy  <= mode != 0;
    endrule

    rule r_stream (w_stream.wget matches tagged Valid .x);
        f_stream.enq(x);
    endrule

    rule r_cap_write (w_cap_wr.wget matches tagged Valid { .a, .d });
        i_cap.portA.request.put(BRAMRequest { write: True, responseOnWrite: False, address: a, datain: d });
    endrule

    method sensor_reset_n = rg_reset_n;
    method stream_enable  = rg_stream;
    method irq            = i_rx.irq;
    interface i2c         = i_i2c;
    interface axis        = i_rx.data.axis;
endmodule

interface PA200T_CAM_ifc;
    interface PA200T_MIPI_ifc                mipi;
    interface Axi4LiteSlaveFab_ifc#(32, 32)  csr;
    interface FIFOF#(Csi2Event_t#(CamLanes)) stream;     //frame starts, headers, payload and CRC results of long packets
    method Bool                              stream_enable;
endinterface

// Runs on the system clock. clk_cam is twice the MCLK frequency, clk_lp_pad gives the LP pad methods a top-level domain.
module [Module] mkPA200T_CAM#(Clock clk_mipi_p, Clock clk_mipi_n, Clock clk_cam, Clock clk_lp_pad, Clock clk_200, Reset rst_200, Bool own_idelayctrl)(PA200T_CAM_ifc);
    DphyRx7_ifc#(CamLanes)         i_phy      <- mkDphyRx7(clk_mipi_p, clk_mipi_n);
    PadIn_ifc#(6)                  i_lp       <- pad_in(clk_lp_pad);
    FIFOF#(Csi2Event_t#(CamLanes)) f_stream   <- mkSizedBRAMFIFOF(2048);

    //the request is registered before the decode, the map is too wide to decode in one 125 MHz cycle
    BlueCSRAccess_ifc#(32, 32, 0, CamRegs_ifc) i_csrs <- create_blue_csr(cam_regs(i_phy.fe, i_lp.i, f_stream), True);
    let                                        i_axi  <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);
    CamRegs_ifc                                regs   = i_csrs.internal;

    //the AXI4-Stream video output is drained by an always ready sink here; the receiver counts what it delivers
    AXI4_Stream_Rd#(TMul#(CamLanes, 8), 1) i_axis_rx <- mkAXI4_Stream_Rd(2);

    mkConnection(regs.axis, i_axis_rx.fab);

    rule r_axis_sink;
        let beat <- i_axis_rx.pkg.get;
    endrule

    IOBUF_ifc                    i_scl      <- iobuf(defaultValue);
    IOBUF_ifc                    i_sda      <- iobuf(defaultValue);
    ReadOnly#(Bit#(1))           p_reset_n  <- pad_out(pack(regs.sensor_reset_n));

    //MCLK: a toggle in clk_cam, 23.8 MHz
    Reg#(Bit#(1))                rg_mclk    <- mkReg(0, clocked_by clk_cam, reset_by noReset);
    ReadOnly#(Bit#(1))           p_mclk     <- pad_out(rg_mclk, clocked_by clk_cam, reset_by noReset);

    if(own_idelayctrl) begin
        IDELAYCTRL_ifc i_dly_ctrl <- idelayctrl(clocked_by clk_200, reset_by rst_200);
    end

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_i2c;
        //open drain: a line is pulled low while its out is 0
        i_scl.o(0);
        i_scl.oe(~regs.i2c.scl_out);
        i_sda.o(0);
        i_sda.oe(~regs.i2c.sda_out);
        regs.i2c.lines(i_scl.i, i_sda.i);
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_mclk;
        rg_mclk <= ~rg_mclk;
    endrule

    interface PA200T_MIPI_ifc mipi;
        method Action data_hs(p, n);
            i_phy.data(p, n);
        endmethod

        method Action lp(clk_p, clk_n, data_p, data_n);
            i_lp.pad({ data_n[1], data_p[1], data_n[0], data_p[0], clk_n, clk_p });
        endmethod

        method cam_clk     = p_mclk;
        method cam_reset_n = p_reset_n;
        interface cam_i2c_scl = i_scl.io;
        interface cam_i2c_sda = i_sda.io;
    endinterface

    interface csr    = axi4_lite_slave_fab(i_axi.s_rd, i_axi.s_wr);
    interface stream = f_stream;
    method stream_enable = regs.stream_enable;
endmodule

endpackage
