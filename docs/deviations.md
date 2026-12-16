# Deviations from the original plan

The April and May plan (Phases 0 to 5, module map: `prbs_gen`, `ber_counter`,
`eye_sampler`, `axi_csr`, `bert_top`, Python control and plotting) is the
baseline. Phase 1 was built to that plan and passed in simulation. Reviewing it
against the real Agilex 5 transceiver interface on 2026-12-15 showed that
several parts could not have worked on hardware, so v2 changes them before
bring-up. Each entry says what changed, why, and what it costs.

## Changes

| # | Original plan | v2 | Why |
|---|---|---|---|
| 1 | Bit-serial datapath, 1 bit per `xcvr_rx_clk` | W bits per clock, W = 32 (parameter), bit 0 first on the wire | The PHY hands the fabric a 32 or 64 bit word per clock. A 1-bit datapath would need a gearbox and would check 1/32 of the bits. |
| 2 | PRBS generator on the RX clock | Generator on `xcvr_tx_clk` with its own reset and level syncs | TX data must be launched in the TX clock domain; the RX clock is recovered from the line and only exists once the link works. |
| 3 | `eye_sampler`: on-chip raster FSM filling a BRAM histogram of sampled ones | Deleted. Software sweeps sampler phase and threshold, one gated BER window per point: statistical eye and bathtub | Counting ones at an offset sampler on random data reads about 50% everywhere and shows no eye. BER versus offset does. It is also less RTL and no BRAM. |
| 4 | TX_CFG, RX_CFG, EYE_CFG registers holding swing, CTLE and PI values | A reconfiguration window (XCVR_ADDR, WDATA, CMD, RDATA) onto the PHY; attribute addresses live in a software table (`PMA_GTS`) | The v1 config registers were never connected to the PHY, so nothing software wrote could reach the PMA. A window keeps the RTL small and lets attributes be added in Python. |
| 5 | Separate Transceiver Reconfiguration Controller stub | Removed; `bert_top` drives the PHY IP's own Avalon-MM reconfiguration port | Agilex 5 GTS reconfiguration is a port on the PHY IP. |
| 6 | Free-running counters plus snapshot for every measurement | Gated windows (`DWELL`, `meas_start`) of exactly `dwell × W` bits; snapshots kept for monitoring | Sweeps need a known bit count per point regardless of Linux timing jitter. |
| 7 | Leaky-bucket loss of lock always active | Lock held during each window (`lol_hold`) and on request between windows (`CTRL.hold_lock`) | At the eye edge BER approaches 0.5; without a hold the checker drops lock and reseeds from bad bits, so edge points read garbage. |
| 8 | 1-cycle pulses (`cnt_rst`) crossed with a 2FF sync | Toggle-based event crossings; busy flags set by the CSR write itself | A 1-cycle `hps_clk` pulse can be missed in another clock. Setting busy on the write removes a read-after-write race. |
| 9 | Checker locks on any stream | Dead-link guard: an all-zero stream never counts as locked | A dead or unpowered link otherwise looks like a perfect link (zeros satisfy the PRBS recurrence). |
| 10 | Python `DevMem` | Fixed | The v1 class called a nonexistent attribute, so the hardware path could never have run. |
| 11 | Plots only (waterfall, eye heatmap) | Added `jitter.py`: dual-Dirac fit of the bathtub, RJ, DJ, TJ at 1e-12 with fit warnings; Poisson 95% bounds on all BER points | Turns sweeps into the numbers link engineers actually quote, and keeps extrapolation honest. Not in the original plan. |
| 12 | Register map v1 | Register map v2, `INFO.version = 2`; software refuses a v1 bitstream | Follows from 3, 4 and 6. |

## Choices made without asking (reasonable assumptions)

- **Transition density in the jitter fit.** TJ uses ρ_eff = 0.25 (PRBS has a transition on half the bits, half of those on each edge), so TJ = DJ + 13.68 RJ at 1e-12. The common FC-MJSQ figure (14.07 RJ) is printed alongside.
- **Reconfiguration interface shape.** 18 address bits, Avalon-MM with waitrequest and no `readdatavalid`, clocked from `hps_clk`. To be checked against the generated IP.
- **PHY data path.** A raw mode with no encoding or scrambling, 32 clean data bits per word. Bit order is assumed LSB first; the checker locks either way, but it matters for reading captures.
- **Line rate.** Software timeouts assume at least 1 Gbps; reconfiguration accesses time out after 10 ms.
- **Simulation scale.** 128 phase steps per UI in the behavioral model. The hardware value comes from the GTS guide.
- **Invalid windows.** Sweeps retry once after a relock, then record the point as unusable rather than stopping the sweep.
- **No pattern inversion.** PRBS is sent and checked non-inverted. ITU-T O.150 inverts some patterns; this only matters when talking to a commercial BERT. Easy to add as a CTRL bit if needed.

## Pre-board pass (2026-12-15, second session)

Read against the Agilex 5 GTS PHY user guide (817660 v25.3) and the DE25-Standard user
manual (revD). Branch `preboard-bringup`.

| # | Was | Now | Why |
|---|---|---|---|
| 13 | Reconfiguration reads complete when `waitrequest` drops | The master waits for `readdatavalid` | The GTS reconfiguration port is pipelined; data arrives after the read is accepted. |
| 14 | No way to insert errors | `CTRL[7] err_inject`: one bit flipped on the TX side per write | Proves on hardware that every error on the wire is counted, before trusting any BER. Not in the original plan. |
| 15 | Serial loopback through a PHY port | Through the GTS attribute mailbox (opcode 0x40) from software | GTS has no loopback port; the guide documents the mailbox. |
| 16 | `PMA_GTS` empty | TX main, pre, pre2 and post taps filled from the guide; CTLE, VGA and eye entries stay empty | Only TX taps have documented runtime registers. Addresses are stored as word addresses. |
| 17 | Refclk on `HSMC_CLKOUT_p1`, transceiver pins named in the QSF | Lane 0 on TX AU129 / RX AT135, refclk on AP120 (`HSMC_XCVR_RX_P[6]`), from the DE25 manual Drew supplied | `HSMC_CLKOUT_p1` is a fabric pin and can't feed the GTS. Pins were left unassigned until the manual confirmed them (Dec 15). |
| 18 | Buildroot Linux image | Terasic's DE25-Standard Ubuntu image plus our block in its GHRD | It already boots the HPS and enables the bridge; one less build to maintain. Buildroot stays possible later. |
| 19 | First board session undefined | `bringup.py` (7 ordered checks with hints) and `docs/bringup_checklist.md` | Keeps a borrowed-board session short. |
| 20 | Hardware statistical eye and bathtub from a software phase and threshold sweep | Eye height and width read from the Transceiver Toolkit and recorded with `bringup.py --toolkit-eye`; statistical eye, bathtub and jitter fit stay simulation-only on GTS | Drew's decision (Dec 15) after the guide showed no software eye scan. Works on the first session with no extra hardware. Capturing the toolkit's register traffic or an external delay line stay open as later upgrades. |

## Open questions that could change scope

1. **Answered: the GTS guide documents no software eye scan.** Only the Transceiver Toolkit's eye viewer, which gives eye height and width over JTAG through an undocumented path. So the statistical eye, bathtub and jitter fit run in simulation only, unless (a) we capture the toolkit's register traffic on the board and reproduce it, (b) we add an external variable delay line, or (c) we accept eye height and width from the toolkit. **Decided (Dec 15): (c), toolkit eye height and width** (entry 20). The waterfall, error insertion and TX equalization sweeps are unaffected.
2. **Answered: the reference clock needs its own adapter.** The DE25 user manual Drew supplied (Oct 2025, Figure 3-16) confirms the board has no GTS reference clock: its programmable PLL drives only fabric, HPS, configuration, DDR4 and peripheral clocks. Its two refclk inputs are HSMC lane positions: its two refclk inputs are HSMC lane positions: `HSMC_GTS_REFCLK` (FPGA AP120) at XCVR_RX6, HSMC pins 6/8, and `HSMC_GTS_RX_REFCLK` (AT120) at XCVR_RX7, pins 2/4. The XTS-HSMC leaves HSMC pins 1 to 16 unconnected and only routes lanes 0 to 3 (pins 17 to 32), so it can't supply them. GTS accepts 100 to 380 MHz, CML or HCSL, AC-coupled 0.6 to 1.7 Vppd into 100 ohm on-chip termination (Agilex 5 datasheet 813918). Plan: an HSMC adapter with SMA on pins 6/8 (and 2/4) plus the four lanes, fed by a 156.25 MHz LVPECL or LVDS oscillator with series capacitors, or a lab generator. Whether the DE25 already has AC caps on those lines needs the schematic (Terasic's DE25-Standard resource package).
3. **Second board: not yet (recommendation, Dec 15).** One board with SMA loopback already gives a real channel (connector, cable, added loss), the waterfall, TX equalization and the toolkit eye. What a second board adds is two independent clocks: a ppm offset the CDR has to track, and a link between two systems. The DE25 can get most of that alone, because the TX PLL (`tx_pll_refclk`) and the RX CDR (`rx_cdr_refclk`) take separate refclk ports and the board brings out two refclk pins: feed them from two separate oscillators. That needs a small RTL change (a second refclk input) and a check that GTS allows different TX and RX refclk sources, which the guide doesn't state. A second board costs about US$586 (US$415 academic), plus a second adapter.
