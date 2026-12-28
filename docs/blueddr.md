# DDR3 on the PA200T

The memory controller is the library [blueddr](../dep/blueddr/README.md), its
[design document](../dep/blueddr/docs/design.md) has the structure and all measurements. This page is about the board and
its two test tops.

## Test tops on the PA200T

| Top | Control | Build |
| --- | --- | --- |
| `PA200T_MEMTEST` | Console on the USB serial converter, 115200 baud | `hdl/memtest.mk` |
| `PA200T_DDR` | JTAG only, `hdl/test/host/pa200t_ddr.tcl` in blueddr | `make -C hdl bitstream` in blueddr |

`PA200T_DDR` is part of the library, in `hdl/src/fpga/pa200t`, with the pins of the memory that the console top also uses.

```sh
cd hdl
make -f memtest.mk sim          # the whole design with the DRAM model, commands typed over the UART, 10 to 20 minutes
make -f memtest.mk bitstream    # needs Vivado and bsc in the PATH
make -f memtest.mk load         # FPGA only, flash is untouched
make -f memtest.mk console      # h lists the commands, ctrl-a ctrl-x leaves
```

Both use `mkDdr3` and the register maps of the library. In `PA200T_MEMTEST` a dilo core runs the console from a bootrom.
It starts the test engines for tests at full speed and reads the results. The memory is also in its own address space, for
tests with single words and bytes and for `d` and `w`.

An arbiter shares the memory between three users, and the command `p` lets all of them work at once:

| Port | User | Part of the memory |
| --- | --- | --- |
| 0 | Test engine 0 at 100 MHz | All, the first quarter in `p` |
| 1, level 1 | `mkDdrAxi4Lite`, words of dilo and of JTAG | All, a piece of the second quarter in `p` |
| 2 | Test engine 1 at 80 MHz, behind `mkDdrPortSync` | Upper half, by `ddr_region` |

| Address | Target |
| --- | --- |
| `0x00000000` | Bootrom, 16 KB, `firmware/memtest`, dilo only |
| `0x20000000` | RAM, 16 KB |
| `0x40000000` | UART, registers of blueuart |
| `0x40010000` | Memory, `ddr_regs` |
| `0x40010400` | Test engine 0, `ddr_test_regs` |
| `0x40010440` | Test engine 1, `ddr_test_regs` |
| `0x80000000` | DDR3, 1 GB |

- An access to the DDR3 goes before the requests of the engines. Without a successful training it ends in an access fault.
- `PA200T_DDR` has the registers of the memory at 0 and engine 0 at `0x400`. JTAG reaches them in both tops, in the console
  top after `memtest_attach` of `hdl/test/pa200t_memtest.tcl`: `ddr_status`, `ddr_eye` and the others in `pa200t_ddr.tcl`.
- Every pass relies on the ones before it. Masked writes keep the old bytes, and random passes scatter over the whole
  memory whatever the size.

## Board data

- Two MT41K256M16TW-107 (x16, 4 Gb), 32 bits, 1 GB. 1.35 V, SSTL135, external VREF and VTT.
- DQ in bank 35, command, address and CK in bank 34. The vendor project uses `IN_TERM UNTUNED_SPLIT_50` on DQ and DQS.
- A14 is W5. One block of the vendor's `PL_DDR_XDC.ucf` says V3, which is the bank's VREF pin.
- In CK at 400 MHz: CL 6, CWL 5, tRCD 6, tRP 6, tRAS 14, tRC 20, tRRD 4, tFAW 14, tWR 6, tWTR 4, tRTP 4, tRFC 104,
  tREFI 3120.
