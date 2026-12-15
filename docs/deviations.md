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

## Open questions that could change scope

1. **Does the Agilex 5 GTS PMA expose sampler phase and threshold offsets?** The statistical eye and jitter numbers depend on it. If it does not, the BER waterfall still works, and the eye would need another method (TX jitter or amplitude stepping, or an external delay line). Needs the GTS PHY user guide.
2. **Is the XTS-HSMC SMA card usable with the DE25-Standard transceiver pins?** This was the open question for Terasic in the spring. If not, a different SMA breakout is needed before Phase 3.
3. **Second board.** A two-board link (real channel, independent clocks) would make the tool far more convincing. It is a hardware purchase, so it is Drew's call.
