# First board session: checklist

Goal: walk up to the DE25-Standard with everything prepared, run one script, and leave
with a clean internal-loopback BER, proof that errors are counted, and the facts that
only the board can give. Everything here was prepared without the board; items marked
**confirm** are from documents, not yet seen on hardware.

## What the documents say about this board (read before buying anything)

Sources: DE25-Standard user manual (October 7, 2025 edition), Terasic XTS user manual,
Altera GTS Transceiver PHY User Guide 817660 v25.3.

- **The only transceiver access is the HSMC connector.** All four GTS lanes go there,
  rated up to 10 Gbps NRZ. No SMA, SFP or other path on the board.
- **The GTS reference clock also comes in through the HSMC connector**, at the
  `HSMC_XCVR_RX_P[6]` position (FPGA pin AP120, "GTS Reference Clock"). AT120 at
  `HSMC_XCVR_RX_P[7]` is a second refclk input ("GTS RX Reference Clock"). **Confirmed
  in the manual:** the board's programmable PLL (Figure 3-16) drives only the 50, 25,
  125 and 150 MHz fabric, HPS, configuration and DDR4 clocks and the peripheral clocks,
  nothing to the GTS. So nothing runs, not even internal loopback, until a card on the
  HSMC connector puts a clock on AP120.
- **The XTS-HSMC card breaks out lanes 0 to 3 to SMA** on matching pins, but leaves the
  reference-clock pins unconnected and has no oscillator. Its clock SMAs go to fabric
  clock pins, which cannot feed the GTS PLL. On its own it is not enough.
- **No software eye scan on GTS.** The guide documents no way to move the receiver's
  sampling phase or threshold; the Transceiver Toolkit eye viewer reports eye height and
  width only, over JTAG, through an undocumented path. The BER waterfall, error
  insertion and TX equalization sweeps all work without it.

## Before the session (no board needed)

1. **Reference clock.** The GTS refclk inputs sit on HSMC pins 6/8 (`HSMC_GTS_REFCLK`,
   AP120) and 2/4 (`HSMC_GTS_RX_REFCLK`, AT120); the XTS leaves pins 1 to 16 open.
   Needed: an HSMC adapter with the four lanes on SMA and 156.25 MHz on pins 6/8
   (100 to 380 MHz allowed, AC-coupled, 0.6 to 1.7 Vppd). Read the schematic first for
   AC caps on those lines. Decision for Drew.
2. **Pins.** Lane 0 and the refclk are assigned in `platform/bert_top.qsf` from the
   manual (TX AU129, RX AT135, refclk AP120). Check them against the Quartus pin
   planner when the GTS PHY IP is generated.
3. **Quartus project.** Quartus Prime Pro 25.1 or later (Terasic's Linux image uses a
   25.1 GHRD; Agilex 5 E-series needs no paid license). Generate the GTS PHY IP:
   PMA Direct, 32-bit, 3.125 Gbps, 156.25 MHz refclk, "Enable Avalon MM interface"
   with a separate interface per PMA (18-bit word address), and the debug endpoint on
   for the Transceiver Toolkit. Wrap it as `native_phy_xcvr` (port list in
   `rtl/ip_stubs.sv`). Note the GTS bus is an 80-bit slice per lane: data in [31:0],
   data-valid bit 38 and write-enable bit 79 must be driven high in PMA Direct mode.
4. **Compile and check timing** on a machine with Quartus. Keep the `.sof` and the
   timing summary.
5. **Linux.** Use Terasic's DE25-Standard SD image (Ubuntu 22.04, kernel 6.12, GHRD
   from Quartus 25.1) rather than building Buildroot: it already boots the HPS and
   enables the lightweight HPS-to-FPGA bridge. Add `bert_top` to the GHRD's Platform
   Designer system on the bridge at offset 0, so the registers sit at `0xFF200000`.
   Access is through `/dev/mem` as root for now.
6. **Pack:** SD card with the image, `software/python/` copied onto it, USB-Blaster
   cable, the HSMC card and clock solution, two matched SMA cables, laptop with
   Quartus Programmer and Transceiver Toolkit.

## At the board

| Step | Do | Pass means |
|---|---|---|
| 1 | Power on, boot Linux, program the `.sof` over JTAG (or from the SD card) | Linux prompt, FPGA configured |
| 2 | `python3 bringup.py` | all seven checks PASS |
| 3 | If `pll` fails: probe the refclk with the toolkit or a scope | 156.25 MHz present on the refclk pins |
| 4 | If `link` fails: check `rx_is_lockedtodata`, then try `--external` with SMA cables | CDR locked, checker locked |
| 5 | Connect SMA TX0 to RX0, `python3 bringup.py --external` | all PASS over the cable |
| 6 | `python3 sweep.py --mode ber_swing --bits 1e10` | a waterfall against TX main tap |
| 7 | Toolkit eye viewer on the same lane, then `python3 bringup.py --external --toolkit-eye <height> <width>` (with units, e.g. `48mV 0.42UI`) | eye height and width saved in the results file |

`bringup.py` checks, in order: register access through the bridge, PLL lock,
reconfiguration read and write of the TX main tap, lock on PRBS31 in internal serial
loopback (set through the GTS attribute mailbox), a clean 1e10-bit window, five
inserted errors counted exactly, then PRBS7 and PRBS15. Each failure prints a hint.

## Facts to record in docs/bringup_log.md

- Whether the reconfiguration addresses in `PMA_GTS` are right (main-tap readback
  in range 0 to 55), and whether the port takes word or byte addresses.
- Bit order on the parallel bus (the checker locks either way; capture a known word in
  Signal Tap).
- Attribute mailbox timing, and the value that turns serial loopback off.
- Whether changing a TX tap needs a reset or recalibration.
- Clean-link BER, line rate, refclk solution used.
