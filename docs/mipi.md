# MIPI CSI-2 camera on J4

Notes on the PA200T-Starlite MIPI connector, the OV5640 module (Puzhi PZ5640-M) and the receiver in
`hdl/src`.

## Hardware

- J4 is entirely in bank 13. The clock lane is on IO_L13 (MRCC), data lane 0 on IO_L12 (MRCC), data
  lane 1 on IO_L11 (SRCC), so BUFIO/BUFR clocking reaches all ISERDESE2 of the lanes.
- The board implements the XAPP894 Figure 11 receiver: per lane a 150 Ω shunt across P/N at the HS
  pins (LVDS_25, DIFF_TERM must stay FALSE) and 100 Ω series resistors from each line to a separate
  single-ended LP pin (HSUL_12). Pinout and standards: `PA200T-Starlite/pa200t_starlite_mipi_rx.xdc`,
  copied into `hdl/src/constr/mipi.xdc` with the project's port names.
- Bank 13 VCCO is 3.3 V (R161 fitted, the 1.8 V/2.5 V options R162/R163 not fitted). Nothing else on
  the board uses bank 13.
- CAM_I2C SCL/SDA have 4.7 k pull-ups to 3.3 V on the carrier and 4.7 k to 2.8 V on the module.
- The PZ5640-M has no oscillator fitted (Y1 "NC"): the FPGA must drive CAM_CLK (T14). CAM_GPIO (T15)
  is the sensor RESETB. The module makes 2.8 V and 1.5 V from 3.3 V; the sensor I/O runs at 2.8 V.

## Raspberry Pi cameras on J4 (not tried)

J4 and the PZ5640-M connector (J3) are 15-pin FPC connectors with 0.5 mm pitch: the mechanical drawing
(`PA-StarLite-DXF-V1.1`) has one row of 15 pads, 0.3 x 1.25 mm, 0.5 mm apart. Raspberry Pi cameras (v1.3 OV5647,
v2 IMX219, HQ IMX477, Camera Module 3 IMX708) have the 15-pin 1.0 mm connector, and the Pi Zero/Pi 5 cable is 22-pin
0.5 mm with a different order after pin 10, so neither cable fits J4.

The signal order of J4 is the Raspberry Pi 15-pin order apart from pins 11 and 12:

| Pin | J4 / PZ5640-M | Raspberry Pi camera |
| --- | --- | --- |
| 1, 4, 7, 10 | GND | GND |
| 2, 3 | D0_N, D0_P | D0_N, D0_P |
| 5, 6 | D1_N, D1_P | D1_N, D1_P |
| 8, 9 | CLK_N, CLK_P | CLK_N, CLK_P |
| 11 | CAM_GPIO (MIPI_CAM_nRST, FPGA T15) | CAM_IO0, power enable, active high |
| 12 | CAM_CLK (MIPI_CAM_CLK, FPGA T14) | CAM_IO1, LED or unused |
| 13, 14 | SCL, SDA (4.7 k to 3.3 V on the board) | SCL, SDA |
| 15 | 3.3 V | 3.3 V |

So a pitch adapter that keeps the pin order (15-pin 0.5 mm FFC to 15-pin 1.0 mm FFC, pin n to pin n, mind the
contact side so pin 1 stays pin 1) connects a Pi camera electrically, and nothing on the PA200T has to change:

- Pin 11: CAM_CTRL.RESET_N (default 1) drives the camera's power enable high, so the camera powers up.
- Pin 12: the FPGA drives MCLK (23.8 MHz) there, but Pi cameras have their own oscillator and use the pin for an
  LED or not at all. The FPGA should drive it low instead: a CAM_CTRL bit to switch MCLK off is needed.
- Lanes, I2C and 3.3 V match. Pi cameras send two lanes with proper LP states, which DphyLp and LP gating handle.
- Sensor setup: the boot ROM holds OV5640 sequences for address 0x3c. A Pi camera needs its own sequence and
  address in bluei2c `seq/` (16-bit registers, 8-bit data, as I2CSequencer already supports): IMX219 0x10, OV5647
  0x36, IMX477 and IMX708 0x1a. The IMX219 (Camera v2) is the best documented choice and also the camera for the
  KV260, so one sequence serves both boards.
- Lane rate: start the sensor at or below 672 Mb/s per lane, the highest rate verified on J4. The Linux imx219
  driver uses a 456 MHz link frequency (912 Mb/s per lane, to be confirmed), so its PLL settings need a slower
  variant first.
- Output is RAW10 Bayer (DT 0x2B): the AXI4-Stream carries it unchanged, the JTAG thumbnail and UDP scripts would
  need a demosaic step for colour pictures.

## LP signals (investigated 2026-11-28)

**Resolved:** the LP path works. The OV5640 only produces LP-11 between packets with the undocumented register
`0x302e = 0x08`, which is in Digilent's Pcam 5C init but not in the vendor's DVP table this setup started from.
With it, our 640x480 YUV422 mode shows exactly one LP-11 -> LP-01 transition and one LP-11 exit per packet on
both data lanes, no bouncing, the data lanes resting in LP-11 about a third of the time, zero CRC errors. The
boot sequence in `dep/bluei2c/seq/ov5640.hex` now writes it. Replicating Digilent's 720p RAW10 mode (PLL adapted
to the 23.8 MHz MCLK) showed the same, and bisecting their settings in our mode isolated `0x302e`. The notes
below record how this was found; conclusions there that LP is unusable on this board are superseded, and the
low (~0.34 V) LP-11 readings from earlier were most likely right for the sensor without `0x302e = 0x08`.

Question: can the 1.2 V D-PHY low-power levels be received with bank 13 at 3.3 V, or does that need
R161 moved to R162 (1.8 V)?

Result: **LP can be received as built, no board change needed.**

- The vendor XDC (LP pins HSUL_12 with `INTERNAL_VREF 0.600` on bank 13, LVCMOS33 for clock, reset
  and I2C, LVDS_25 HS inputs) passes full DRC including the bitstream rule deck and writes a bitstream
  in Vivado 2025.2. Checked with a small test design in clean run folders, with LVCMOS33, LVCMOS25 and
  LVCMOS18 aux pins; `report_io` confirms HSUL_12 with internal VREF next to LVCMOS33 outputs.
- XAPP894 (p. 14) explains why: an HSUL_12 receiver compares against VREF and uses 1.2 V levels
  regardless of the other standards in the bank. That is the receiver it recommends for LP, because
  LVCMOS_18 only just trips at 1.2 V and LVCMOS33/LVCMOS25 cannot see a 1.2 V high at all.
- One early test run reported DRC BIVC-1 (HSUL_12 "requiring VCCO=1.2"). It could not be reproduced in
  four clean runs. Several later runs in the same folder were corrupted by a leftover
  `.Xil/top_propImpl.xdc` from earlier `set_property` experiments, so use a fresh folder per Vivado
  experiment.
- Moving to 1.8 V (R162) would not help: HSUL_12 is legal either way, and 1.8 V would put the 3.3 V
  and 2.8 V I2C pull-ups above the bank's limits and weaken the 2.8 V sensor inputs.

The receiver build includes the LP pins as inputs and exposes their levels (`CAM_LP_STATE`), LP-11
-> LP-01 transitions (`CAM_LP_SOT_*`) and any exit from LP-11 (`CAM_LP_EXIT_*`).

First hardware observations (2026-11-28, HS-only receiver build, sensor streaming 640x480 at 30 fps):

- With the sensor idle after reset (before configuration) `LP_STATE` reads 0x3f, LP-11 on all six
  inputs. That is weak evidence on its own: the lines could also float high.
- While streaming, 500 random samples of `LP_STATE` were all 0x00, although vertical blanking is half
  of the frame time and the lanes should rest in LP-11 there.
- Per second while streaming: clock lane LP-11 exits ~5200, data lane LP-11 exits 2, LP-11 -> LP-01
  transitions 0, against ~14600 packets that each started with their own HS sync sequence.
- A raw capture of the HS receivers between packets shows a near constant level per lane (lane 0
  mostly 0, lane 1 mostly 1) with sparse single-bit glitches: zero differential voltage, as in an LP
  state, not a driven HS-0/HS-1.

So the data lanes do leave HS between packets, but the HSUL_12 inputs do not report LP-11 there.
Open explanations: LP-01 and the transition levels are pulled down by the 150 Ω shunt (the high line
sits at about 1.2 V × 150/(150 + R_driver), near the ~0.7 V HSUL threshold); the sensor's LP high
level is lower than 1.2 V while streaming; or the stop state between packets is shorter than the
two-flop sampling at 125 MHz resolves (16 ns), which would not explain the blanking samples.

Sensor state experiments (2026-11-28, SCCB writes while sampling `LP_STATE` 200 times):

| Sensor state | `LP_STATE` | Meaning |
| --- | --- | --- |
| streaming 640x480 at 30 fps, any 0x4800 idle setting (0x00, 0x04, 0x14, 0x24, 0x34, 0x44) | 0x00 always | no lane ever reads LP-11 while streaming |
| software standby (0x3008 = 0x42) | 0x3f | all lanes LP-11 |
| frame output stopped (0x4202 = 0x0f) | 0x3c | data lanes LP-11 while the clock lane keeps running in HS |
| MIPI interface off (0x300e = 0x40) | 0x00 | |
| sensor in hardware reset | 0x3f | lanes undriven or pulled high |

So the HSUL_12 inputs can see LP-11 on the data lanes, even next to a running HS clock lane. While the sensor
streams they never do, also not during vertical blanking, and no LP-11 exit or LP-11 -> LP-01 transition is
counted. Between packets the HS receivers see zero differential voltage. The data lanes apparently idle in a
state where both lines are low (LP-00 or released drivers into the 150 Ω shunt) and only send HS-zero plus the
sync byte before each packet, unless the LP-11 phases are shorter or weaker than the sampling can see. The
LP-11 seen in standby could also come from idle pull-ups instead of the LP drivers.

LP recorder (build with `CAM_CAPTURE` mode 3, `cam_lp_capture` in `pa200t_cam.tcl`): runs of the six LP pins at
125 MHz with a marker for decoded packet headers. While streaming, 4.1 ms (about 120 packets) were recorded:
all pins 00 the whole time, not one 8 ns sample of LP-11 or LP-01, while headers kept arriving. D-PHY requires
at least ~150 ns of LP-11 between HS bursts, so the inputs do not see any stop state in streaming. In standby,
0x3019 (which should select LP-11 or LP-00 for sleeping lanes) does not change the LP-11 reading, so it remains
open whether that LP-11 is driven by the sensor or floats.

Gated clock test: 0x4800 = 0x20/0x24 (clock lane gated between packets) followed by streaming off/on makes the
clock lane leave HS for over half of the time. The byte clock frequency counter rises from 13.89 to ~19.65 MHz,
because the idle clock-lane IBUFDS then picks up the 23.8 MHz MCLK. Still no LP pin ever reads high, also not on
the clock lane, and the HS-only receiver decodes without CRC errors through the gaps. So the lanes do leave HS,
but the HSUL_12 inputs never see LP-11 while the PHY is active, only in standby or reset (where the lines may
simply float or be pulled up).

UG471 settles the input side: HSUL_12 inputs may sit in a bank of any VCCO (Table 1-55: input VCCO "Any",
VREF 0.6 V), the internal VREF is sourced from VCCAUX, and VCCAUX also powers the VREF and differential input
buffers. The threshold is therefore the nominal ~0.6 V (VIH VREF + 0.13 V) even at 3.3 V VCCO, and a 1.2 V LP-11
would read as 1. A 1.8 V bank would not change the threshold. Since LP-11 draws no current through the 150 Ω
shunt, the shunt cannot pull it down either. So while streaming, the lines between packets really stay below
~0.7 V: the OV5640 (in this configuration) apparently does not drive a 1.2 V LP-11 there. Only LP-01/LP-10 could
be weakened by the shunt (high line around 1.2 V × (150 + R) / (150 + 2R) for an LP driver impedance R, about
0.72 V at R = 300 Ω), which LVDS_25 comparators on the LP pairs would still detect.

Reference receivers: gatecat's tested Kintex-7 core (CSI2Rx, `vhdl_rx`, OV13850 at 4K) uses no LP at all, the
same sync search plus word count as here. Its iCE40 variant uses one LP line on an LVDS comparator only to end
packets early. circuitvalley's MachXO3/IMX219 receiver reads the LP lines as LVCMOS12 and holds the byte aligner
in reset while lane 0's LP-N line is high, which needs a visible LP-11 between packets.

Why an LVDS comparator on the LP pairs does not help: the LP pins are the same two wires as the HS pins,
only behind 100 Ω, so a differential comparator there just duplicates the HS receiver. It sees the sign of
the difference, not its size, and cannot tell LP-01 (about -1.2 V, less with the shunt) from HS-0 (-0.2 V).
Only a single-ended level separates LP from HS, which is what the HSUL_12 inputs measure. XAPP894 does not
explain the missing LP-11 either: it states that LP lines are unterminated (the fixed 150 Ω shunt only matters
for LP-01/LP-10, where the two lines differ) and its receiver simulation covers HS mode only.

Raw HS bits around the sync (eight `cam_capture 2` snapshots, 18 syncs): between packets lane 1 reads mostly 1
with sparse 0 glitches and lane 0 reads mostly 0, the comparator offset at zero differential voltage, so the
idle state is not driven HS. Every sync is preceded by exactly 36 clean zero bits (324 ns at 111 Mb/s), which
matches the minimum D-PHY start sequence (LP-01 + HS-prepare + HS-zero, about 290 ns here), but the LP-00
phase between LP-01 and HS-zero (zero differential, at least 8 bits) does not show up as an idle-looking gap,
so the HS bits cannot separate LP-01 from HS-zero either.

Voltage measurements (2026-11-28, DC multimeter against the HDMI shell, checked on J4 pin 15 = 3.3 V and the
module's TP1/TP3 rails):

| State | `LP_STATE` | FPC pins 3/4 (lane 0) | FPC pin 9 (clock) |
| --- | --- | --- | --- |
| transmitter on, frame output stopped (0x4202 = 0x0f) | 0x3c, data lanes high | ~340 mV | ~200 mV (HS clock running, common mode) |
| software standby (0x3008 = 0x42) | 0x3f, all high | ~460-550 mV | |

So the OV5640 module drives its LP-11 at about 0.34 V, roughly a third of the D-PHY minimum (1.1 V), and the
FPGA still reads it as high. The effective HSUL_12 switching point on this bank therefore lies around
0.25-0.34 V, below the nominal VREF of 0.6 V, while a running HS line (common mode ~0.2 V) reads low. With
LP-11 that low, the 30 fps observations make sense as well: whatever idle the sensor uses between packets
stays under this threshold, and LP-01 (one line high, loaded by the shunt) barely reaches it. (Superseded: these
readings describe the sensor without `0x302e = 0x08`.)

Also seen at 5 fps (VTS 5904): the data lanes rest in LP-11 during the long vertical blanking and stay low
between the packets of a frame, with LP-11 exits bouncing around the threshold (3-7 per packet).

Conclusion at that point (superseded, see the top of this section): with this sensor configuration there are
no LP transitions to detect while streaming. The
HS-only receiver already does what the HS side of a D-PHY RX does (sync detection, word alignment, lane
merge, end of packet from the word count).

References for this very circuit (2026-11-28):

- Digilent's open `MIPI_D_PHY_RX` IP (vivado-library) for Zybo Z7 + Pcam 5C, which is an OV5640, uses the same
  input stage (LVDS_25 HS with DIFF_TERM FALSE, HSUL_12 LP, `INTERNAL_VREF 0.6` in a 3.3 V HR bank) and per a
  Digilent forum post the same network (150 Ω shunt, 100 Ω to the LP pins). Its user guide states it was
  verified with passive termination and that it "allows 3.3V-supplied HR banks to interface with D-PHY
  transmitters using external on-board terminations and internal voltage reference". Its lane FSM requires
  LP-11 -> LP-01 -> LP-00 -> 85 ns settle -> HS for every packet and returns to stop on LP-11, so with their
  setup the OV5640 shows LP-11 between packets. It also has a `kNoLP` option for boards without LP pins.
- Digilent's OV5640 settings (Zybo-Z7-20-pcam-5c, `OV5640.h`): 12 MHz camera oscillator, MIPI at 280-672 Mb/s
  (init `0x3035 = 0x11`, `0x3036 = 0x38`, `0x3037 = 0x11`), `0x4800 = 0x14`, `0x4837` per mode (14-48), RAW10.
- An AMD forum thread on an Artix-7 with the XAPP894 network quotes the HSUL_12 thresholds as below about 0.47 V
  for low and above about 0.73 V for high, notes the Xilinx D-PHY IP needs the LP-11 -> LP-01 -> LP-11 handshake,
  and calls the network not compliant.

Tried here without success (LP-11 never seen between packets, receiver kept working): lane rate 111 and
222 Mb/s (`0x3035` 0x14/0x12), `0x4800` 0x14/0x34/0x24 (Digilent's value included), `0x4837` 0x22 to 0xff.
At 222 Mb/s the receiver runs without errors and without lane timeouts. At 444 Mb/s (`0x3035 = 0x11`) headers
still pass ECC but almost every long packet fails CRC at every tap, to be investigated with the lane rate work.

Remaining differences to Digilent's working setup: the camera module (PZ5640-M without oscillator, MCLK
23.8 MHz from the FPGA, vs. the Pcam 5C with its own 12 MHz oscillator), output format and resolution (RAW10
720p/1080p vs YUV422 VGA), and board layout. A next LP experiment would replicate one of Digilent's modes as
closely as the 23.8 MHz MCLK allows, or try a different camera on J4.

How to proceed with LP later:

1. Put a scope on an LP pin (e.g. V10, MIPI_LP_DATA_P0) and the matching HS pin while streaming to
   see the actual level between packets and during blanking: LP-00, released lines, or an LP-11 below the
   ~0.73 V HSUL_12 threshold. This is the only open question left for LP.
2. If the LP-11 level reaches about 0.8 V or more, look for an FPGA-side cause (VREF setting,
   sampling). If it stays below, the threshold cannot go lower from the FPGA side: 0.60 V is already
   the lowest 7-series INTERNAL_VREF value (to my knowledge 0.60/0.675/0.75/0.90 V, check UG471), so
   it would take an external VREF on the bank's VREF pin or a different input circuit.
3. With working LP detection, gate the HS sync search with the LP-11 exit of the data lanes, which
   removes false syncs while the lanes idle, and allows a gated clock lane. The Xilinx
   `mipi_dphy`/`mipi_csi2_rx_subsystem` IP (no license needed in 2025.2 for Artix-7) would then
   become an option too.

Until then the HS-only receiver below needs no LP information and works.

## Receiver (D-PHY with LP gating)

The receiver is its own library, bluemipi (`dep/bluemipi`, linked into `hdl/libraries`, included through
`BlueMipi.mk`); its `docs/receiver.md` and `docs/registers.md` are the reference, its tests run with
`make -C dep/bluemipi/hdl test`. `PA200T_CAM` instantiates `csi2_rx_block` with `DphyRx7` at CAM offset 0x400,
with statistics and the debug snapshot on. Summary:

    HS pads -> front end (DphyFrontEnd_ifc, byte clock)          DphyRx7: IBUFDS -> IDELAYE2 -> ISERDESE2 1:8
            -> Csi2Core.mkCsi2Core#(n) (byte clock, 8 stages)      lanes, sync, lock/deskew, header, ECC, decode, CRC
            -> SyncBRAMFIFO -> classify -> frame checks, VC/DT filter -> mkCsi2Axis -> AXI4-Stream video
                                        -> decoded (every event, no backpressure: capture buffer, UDP stream)
    LP levels -> DphyLp (control clock): stop / HS request / HS / escape, armed per lane -> core
                                         hs_enable per lane (termination control for UltraScale+)

- `mkCsi2Rx#(cfg, front_end)` is the component: data interface (`lp`, `hs_enable`, `capture_raw`,
  `decoded`, `axis`), `settings` in and single-cycle event strobes (`events`) out, no software visible
  state. `csi2_rx_regs` is its register map and `csi2_rx_block` connects the two as one 256 byte CSR
  block. `Csi2RxCfg_t`: LP glitch filter, control clock cycles per
  millisecond, AXI4-Stream FIFO depth, reset taps, and `stats`.
- `stats = False` builds the low utilization variant: only controls, byte clock, lane states, frame check
  flags and the interrupt; the 21 counters and the last packet registers (0x30-0x44, 0x4c-0x90) are not
  built and read as zero. `TestCsi2RxMin` covers it.
- `mkCsi2Core#(n)`, n = 1, 2 or 4 built lanes, is a rigid pipeline of short stage rules, each register
  written by one stage: input (lane map, polarity, bit order), sync search per lane, lock and deskew (the
  only loop: the decoder releases the lanes), header assembly, ECC syndrome, decode (header verdict, then
  each body word against a down counter of the remaining payload and CRC bytes), CRC, output. With LP gating
  a lane locks only inside an armed burst and once per burst (CSI-2 1.3 section 9.7: every packet is its
  own HS transmission); a burst that ends inside a packet is an EoT abort. Without it the search runs freely.
- Run-time lane configuration: active lanes (`LANES`, 1/2/4 up to the build), logical to physical lane map
  and per-lane polarity (inverts the HS bits and swaps the LP pair; the clock lane only swaps LP).
- `DphyLp` (generic lane count): a lane leaves stop on LP-01 (or directly on LP-00, since the 150 Ω
  shunt weakens LP-01) and is armed once LP-00 has lasted the settle time, until it returns to LP-11;
  LP-10 is an escape entry and does not arm. The structure follows Digilent's MIPI_D_PHY_RX lane FSM.
- AXI4-Stream video (UG934): tdata = n bytes per beat, first byte in bits 7:0, tkeep, tlast at the end of
  every line, tuser[0] on the first beat of a frame, tid = data type, tdest = virtual channel. The filter
  passes frame starts and long packets of the enabled virtual channels whose data type matches DT in the
  DT_MASK bits (mask 0 passes all, e.g. DT 0x2B mask 0x3F for RAW10 video only).
- Frame checks on the enabled channels: frame start inside a frame, frame end without start, line count
  (`EXPECT.LINES`), line length (`EXPECT.WC`, or equal to the first line of the frame). Lines are the long
  packets that pass the filter, so filter embedded data out before using the length check.
- Interrupt: `RX_IRQ_STATUS` (write one to clear) and `RX_IRQ_ENABLE` with frame start, frame end, ECC
  error, CRC error, frame error, lane timeout, EoT abort and overflow; `irq` on the block interface.

Receiver registers (PA200T: CAM offset 0x400, bus 0x4400; `rx_rd`/`rx_wr` in `pa200t_cam.tcl`):

| Offset | Register | Fields |
| --- | --- | --- |
| 0x00 | RX_ID | 'CSI2' |
| 0x04 | RX_CTRL | ENABLE 0 (1), LP_GATE 1 (1), BIT_REVERSE 2, AXIS_EN 3 (1), LANES 6:4 (built count) |
| 0x08 | RX_LANE_CFG | MAP0..MAP3 (2 bits each, identity), INVERT 11:8, CLK_INVERT 12 |
| 0x0c | RX_LP_SETTLE | control clock cycles of LP-00 before arming (12) |
| 0x10, 0x14 | RX_TAPS01, RX_TAPS23 | 9-bit delay per physical lane at bits 0 and 16 |
| 0x18 | RX_BYTE_CLK | byte clock kHz |
| 0x1c | RX_DPHY_STATE | 3 bits per physical lane at 4l, CLK_HS 16 |
| 0x20 | RX_FILTER | VC_EN 3:0 (0xF), DT 13:8, DT_MASK 21:16 (0) |
| 0x24 | RX_EXPECT | LINES 15:0, WC 31:16 (0 = off / first line) |
| 0x28, 0x2c | RX_IRQ_STATUS, RX_IRQ_ENABLE | 8 sources, see above |
| 0x48 | RX_FRAME_CHECK | FS_IN_FRAME, FE_NO_FS, LINE_COUNT, LINE_LENGTH (write one to clear) |
| 0x30-0x44 | stats | FRAME (number, VC), FRAME_LINES, LAST_HEADER, LAST_LONG, LAST_SHORT, ECC_BAD |
| 0x4c-0x90 | stats | counters: OVERFLOWS, FRAMES, FRAME_ENDS, LONG, SHORT, ECC_CORRECTED, ECC_ERRORS, CRC_OK, CRC_ERRORS, LANE_TIMEOUTS, EOT_ABORTS, FRAME_ERRORS, AXIS_DROPS, HS_BURSTS, ESCAPES, AXIS_FRAMES, AXIS_LINES, AXIS_FRAME_LINES |

The CAM map keeps the board debug: `CAM_CTRL` (RESET_N 0, STREAM_EN 3), LP pin levels and edge counters
(0x10-0x1c, 0x68-0x70), the capture buffer controls (0x58-0x64), stream drops (0x60), the timeout snapshot
`CAM_TO_*` (0xe4-0xec), SCCB at 0x80 and the capture buffer at 0x1000.

- Tests: the receiver tests are in bluemipi (`make -C dep/bluemipi/hdl test`), `TestCamUdp` stays here:

      make RUN_TEST=TestCamUdp BUILDDIR=build/sim_camudp sim

Pipelined receiver package on hardware (2026-11-28, `PA200T_out_0.258ns.bit`, WNS +0.258 ns; the monolithic
version of the same features closed at +0.032 ns): 0 CRC/ECC errors, 0 timeouts and aborts at 111, 420 and
672 Mb/s with 480 / 1080 lines per frame on the AXI4-Stream output; `EXPECT.LINES` 480 gives no frame errors,
479 flags LINE_COUNT once per frame; filter DT 0x1E passes 480 lines per frame, DT 0x2B none; HS-only mode
(LP gating off) shows lane timeouts as before (163 in 0.7 s), LP gated none; payload capture works.

Hardware results (2026-11-28, `PA200T_out_0.366ns.bit`, 640x480 YUV422 30 fps, 111 Mb/s per lane):

| Mode | per 2 s | CRC/ECC errors | lane timeouts | EoT aborts | AXI4-Stream |
| --- | --- | --- | --- | --- | --- |
| LP gated, continuous clock | ~29000 packets | 0 | 0 | 0 | 60 frames, 480 lines/frame, 0 drops |
| HS only, continuous clock | ~29000 packets | 0 | 34 | - | same |
| LP gated, gated clock (`0x4800 = 0x24`) | ~29000 packets | 0 | 2092 | 0 | 480 lines/frame |
| HS only, gated clock | ~29000 packets | 0 | 1811 | - | 480 lines/frame |

HS bursts per lane match the packet count (long plus frame start/end). The gated clock lane works: the byte
clock pauses between packets and every line still arrives. UDP streaming unchanged (147 of 147 frames).

Lane timeouts (resolved): with the first version some FPGA loads, and every load after a gated-clock run,
showed lane timeouts in about 14% of bursts, even with LP gating, without losing lines. A debug snapshot per
timeout (`CAM_TO_WIN0/WIN1/INFO`, 0xe4-0xec: both raw windows, lock state, byte clocks since arming) showed
the same event every time: 5 byte clocks after arming, lane 1 matched zero byte + 0xB8 in its LP-01 -> LP-00
bridge. LP-01's large negative differential reads as clean zeros, and lane 1's receiver resolves the
zero-differential start of LP-00 as `1,1,1,0,1,1,...`, which completes the sync pattern. Lane 0 resolves
LP-00 as zeros and stays silent, so which lane (and load) is affected depends on how each comparator
settles. The cause was arming at the HS request; the D-PHY receiver must ignore the bridge for
T_HS-SETTLE, as Digilent's FSM does.

Fix: `DphyLp` arms a lane only after LP-00 has lasted the settle time (now `RX_LP_SETTLE`, first 20 = 160 ns
after the 24 ns glitch filter, now 12, see below). Sweep at 111 Mb/s: 10 to 60 cycles give zero timeouts and no lost lines,
below 10 the bridge still produces false syncs, from 70 the sync byte is missed. With 20 cycles: three fresh
loads and the gated clock lane all run with zero timeouts, zero CRC errors and 480 lines per frame. At
higher lane rates the window shifts (shorter HS-zero, faster byte clock crossing): 20 misses the sync byte at
420 and 672 Mb/s, which work from 2 to 16. The default is therefore 12, verified at all three rates.

Higher lane rates (2026-11-28, Digilent's 1080p30 RAW10 modes with the PLL pre-divider adapted to the
23.8 MHz MCLK, `0x3037` 0x05 -> 0x03 and 0x15 -> 0x13; generated from their `OV5640.h`):

| Lane rate | Byte clock | Format | Result | Error-free taps (both lanes) | LP settle |
| --- | --- | --- | --- | --- | --- |
| 111 Mb/s | 13.9 MHz | 640x480 YUV422, 1280 B lines | 0 errors | 8-19 (timeout-free) | 10-60 |
| 417 Mb/s | 52.1 MHz | 1920x1080 RAW10 (DT 0x2B), 2400 B lines | 0 errors, 1080 lines/frame | 0-18, 31 (24 fails) | 2-16 (20 misses the sync) |
| 667 Mb/s | 83.3 MHz | 1920x1080 RAW10 | 0 errors, 1080 lines/frame | 4-16, 22-31 (0-2, 18-20 fail) | 2-16 |

![Eye and bathtub at 672 Mb/s](cam_eye_672.png)

The bathtub uses the packet CRC counts of the 672 Mb/s sweep (BER = -ln(1 - PER) / 19248 bits per packet): taps 4 to 16
and 22 to 31 had no errors in about 18 400 packets each (BER < 8.5e-9), tap 2 8.1e-6, tap 20 3.0e-4, taps 0 and 18
decode nothing. Tap 20 lies one UI (19.2 taps of 78 ps) after tap 0.8, between the closed tap 0 and tap 2, so the
two edges agree with the nominal tap size. The eye above it is a synthetic persistence plot on those crossings, its
vertical scale is not measured (`hdl/test/eye_plot.py`).

The 1080p modes (`hdl/test/ov5640_1080p.tcl`) need `digilent_init` before the mode sequence; applied on top of the VGA boot setup the
sensor sends ~2600 lines per frame with wrong CRCs.

The failing tap ranges at 667 Mb/s are about 18 taps (1.4 ns) apart, one bit period. Tap 13 works at every
rate tested. Changing only `0x3035` to 0x11 in the VGA mode (444 Mb/s) breaks the sensor's own timing: it then
sends ~2600 lines per frame with stretched content and wrong CRCs, which the receiver decodes faithfully.

## Receiver (HS only, first version)

Data path, all in `hdl/src`:

    pads -> DphyRx (IBUFDS -> IDELAYE2 VAR_LOAD -> ISERDESE2 DDR 1:8, BUFIO/BUFR /4)
         -> Csi2Rx.mkCsi2Core (byte clock)                       sync search, lane merge, ECC, CRC
         -> SyncBRAMFIFO -> PA200T_CAM.cam_regs (125 MHz)        counters, capture buffer
         -> stream FIFO -> CamUdp.mkCamUdp -> mkUdpTxMux -> UDP/IP endpoint

- Without LP the core searches each lane for a zero byte followed by the sync byte 0xB8 at any bit
  offset. When both lanes lock (at most one byte clock apart) it decodes the header; an
  uncorrectable ECC drops it (that is how false syncs die), short packets end there, long packets
  end after word count + 2 CRC bytes. The clock lane must run continuously (OV5640 0x4800 = 0x04).
- Bluesim tests: see the D-PHY section above (the two-lane core test is now `TestCsi2L2`).
  `make RUN_TEST=TestCamUdp BUILDDIR=build/sim_camudp sim` checks the UDP packing.
- Camera registers at bus address 0x4000 (map in `cam_regs`), SCCB master at 0x4080 (bluei2c
  `i2c_csrs`, its register table is in `dep/bluei2c/docs/registers.md`), capture buffer at 0x5000
  (1024 × 16 bit, one word per 32-bit location). Host helpers: `hdl/test/pa200t_cam.tcl`.
- MCLK is 23.8 MHz (PLL 1000 MHz / 21, toggled). OV5640 settings: `dep/bluei2c/seq/ov5640.hex`, the
  vendor DVP table with MIPI output, 640×480 YUV422, colour bar pattern, plus small sequences (test
  pattern, streaming on/off, 5/30 fps) started by entry (`cam_seq <name>`).
- The sensor leaves reset at configuration and the boot sequence (ROM image of the sequencer, copied
  next to the build by `synth.tcl`) sets it up, so the camera streams after configuration without any
  JTAG access. `cam_bringup` repeats the reset and boot sequence.
- Libraries: bluetech for the Xilinx primitives (BUFIO, BUFR, ISERDESE2 and the VAR_LOAD IDELAYE2 were
  added there on the local `mipi` branch), bluei2c for SCCB, blueethernet for UDP. BlueJ still brings
  its own bluexlnx for BSCANE2/BUFGCE, PA200T itself no longer uses `dep/bluexlnx`.

Bring-up results:

- Sensor ID 0x5640 over SCCB. Lane rate 111 Mb/s (byte clock 13.89 MHz), 30 frames/s, 480 lines of
  1280 bytes (DT 0x1E) per frame.
- 15752 frames / 7.56 M long packets without a single CRC or ECC error.
- IDELAY sweep (both lanes, 0..31 taps, 50 ms per tap): zero CRC errors at every tap; lane timeouts
  (one lane locking without the other) only outside taps 8..19 in that sweep, so the default is 13.
  Over longer runs taps 13 still shows ~1600 timeouts/s; they come from noise while the lanes idle
  and cost no packets (every frame 480 lines, all CRCs good).
- Final build (`PA200T_out_0.121ns.bit`, timing met): 149 frames in 5 s, 72066 good lines, 0 CRC,
  ECC or overflow errors.
- After the switch to bluetech/bluei2c/blueethernet (`PA200T_out_0.403ns.bit`): the camera boots on
  its own, 10 s with 298 frames and 143004 good lines without errors, UDP 148 of 148 frames complete.
- Payload capture shows the colour bars (white Y=0xff U=V=0x80 first, black last), and real image
  data with the test pattern off (`cam_pattern 0`). 80×60 thumbnails grabbed over JTAG:
  `cam_bars_thumb.png` and `cam_scene_thumb.png` (unfocused, no white balance tuning yet).
- Raw capture (`cam_capture 2`) only stores lane bytes in cycles without a decoded event, so during a
  packet it skips the payload; it is meant for looking at sync and idle patterns.

Usage:

    cd hdl/test
    openocd -f pa200t_jlink.tcl -f pa200t_cam.tcl -c "cam_bringup; cam_status; shutdown"
    openocd -f pa200t_jlink.tcl -f pa200t_cam.tcl -c "cam_pattern 0; cam_thumbnail /tmp/cam.ppm; shutdown"

Streaming over UDP, tested on a point-to-point link (host 10.0.50.1, FPGA 10.0.50.2). On the host
the NetworkManager profile `fpga-p2p` (manual 10.0.50.1/24, no default route, autoconnect off)
provides the address; the normal `Wired connection 1` profile stays on DHCP for the usual network.

    nmcli con up fpga-p2p
    cd hdl/test
    openocd -c "set udp_local_ip 10.0.50.2; set udp_gateway 10.0.50.1; set udp_peer_ip 10.0.50.1" -f pa200t_udp_setup.tcl
    openocd -f pa200t_jlink.tcl -f pa200t_cam.tcl -c "cam_stream_on; shutdown"
    python3 -u cam_udp_rx.py --out frames --frames 0 --every 30

Results (2026-11-28, `PA200T_out_0.121ns.bit`):

- 30 frames/s 640×480 YUV422: 148 of 148 frames complete (480 lines each) in 5 s, 18.6 MB/s,
  `CAM_STREAM_DROPS` 0, no host socket drops. `cam_udp_frame.png` is one received frame.
- Saving a PNG per frame is slower than 30 frames/s, hence `--every`.
- The first stream after the UDP setup once dropped 953 words in the FPGA (likely the ARP lookup at
  the start); later runs dropped none.
- Over Wi-Fi (board on the LAN switch, host on Wi-Fi) most lines were lost; at 5 frames/s
  (VTS 0x380e/0x380f = 5904) the FPGA side dropped nothing.
- The traffic generator still works through the new TX mux (`udp_bitrate.py`): TX 957 Mb/s, no loss,
  echo correct. RX (host -> FPGA) loses 5 to 11 of 50000 packets at line rate with no host, FCS or
  RX FIFO errors; the receive path is unchanged by the camera work, not investigated further.
- A power cycle boots the flash image, which has no camera: load the bitstream again (openocd 0.12:
  `pld device virtex2 xc7.tap; init; pld load 0 <bit>`, the `pld create` line in
  `pa200t_load.tcl` needs a newer openocd).
