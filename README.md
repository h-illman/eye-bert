# Eyebert

**An open-source, fully scriptable SerDes bit error rate tester, with a
simulation mode that runs on any machine, no FPGA required.**

[![CI](https://github.com/h-illman/eye-bert/actions/workflows/ci.yml/badge.svg)](https://github.com/h-illman/eye-bert/actions)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

High-speed link validation today means vendor GUIs (Intel's Transceiver
Toolkit, Xilinx IBERT) or a $50k+ BERT instrument. They work, but they are
closed, hard to script and impossible to learn from: you can't read the
register map, you can't see the lock algorithm, and you can't run any of it
without hardware on your desk.

Eyebert is a complete BERT as readable SystemVerilog, a documented register
map and a small Python toolchain. It generates and checks PRBS at the
transceiver's full parallel width, counts errors in exactly gated windows,
and builds BER waterfalls, statistical eyes and a dual-Dirac jitter
decomposition (RJ, DJ, TJ at 1e-12) from those windows. A behavioral backend
runs the whole software stack on a laptop, so it is a learning tool and
software testbed before the board enters the picture.

| | |
|---|---|
| ![BER vs CTLE gain](docs/img/ber_waterfall_sim.png) | ![Statistical eye](docs/img/eye_diagram_sim.png) |

![Bathtub and jitter fit](docs/img/bathtub_jitter_sim.png)

*Simulation mode (`--sim`, seed 7). The fit recovers the model's jitter:
RJ 0.0178 UI rms (truth 0.0179), DJ 0.0541 UI (truth 0.0540), TJ(1e-12)
0.298 UI. Hardware results will replace these (see `docs/bringup_log.md`). The Agilex 5
GTS transceiver documents no software eye scan, so on this board the eye and jitter fit
stay simulation-only; on hardware the eye is reported as the Transceiver Toolkit's eye height
and width. The waterfall and TX equalization sweeps run on hardware.*

---

## Try it in 60 seconds, no hardware

```bash
git clone https://github.com/h-illman/eye-bert && cd eye-bert
pip install -r requirements.txt
cd software/python
python sweep.py --mode ber_ctle --sim --bits 2e8                 # BER vs CTLE gain
python sweep.py --mode eye      --sim --set tx_swing=24          # statistical eye
python sweep.py --mode bathtub  --sim --set tx_swing=24          # phase bathtub
cd ../analysis
python plot_ber.py && python plot_eye.py && python jitter.py     # renders to results/
```

`--sim` swaps the `/dev/mem` backend for a behavioral model of the register
map and a lossy channel. Same code paths, same register accesses, same plots;
it is also how CI tests the software.

## Run the RTL test suite

```bash
sudo apt install iverilog
make -C sim all     # self-checking testbenches, several datapath widths
make -C sim lint    # elaborate the full hierarchy
```

| Testbench | Covers |
|---|---|
| `tb_prbs_gen` | 98k bits vs golden models, PRBS7/15/31, W = 1, 8, 32, 64, random stalls |
| `tb_ber_counter` | lock from any phase, exact error and burst counts across word boundaries, lock hold under 50% errors |
| `tb_ber_window` | gated window length, invalid on unlocked start or engine off |
| `tb_stress` | lock time from every bit phase, mode switch, loss of lock and relock, eye-edge windows |
| `tb_axi_csr` | AXI4-Lite protocol, byte strobes, write-1-pulse fields, back-to-back |
| `tb_bert_top` | **full system** over three clocks: AXI → CDC → PRBS → PHY model loopback → windows, snapshots, transceiver reconfiguration |

---

## What it is

The FPGA transmits PRBS through a multi-gigabit transceiver, receives it back
over an SMA loopback and compares every bit against a self-synchronizing
local reference. Linux on the HPS drives everything over an AXI-Lite register
map:

- **PRBS generator:** Galois LFSR, PRBS-7/15/31, W bits per clock (W = 32) on the transceiver TX clock
- **Checker:** self-synchronizing (locks in 3 cycles at W = 32), dead-link guard, leaky-bucket loss of lock, 64-bit counters with race-free snapshots, burst tracking
- **Error insertion:** one bit flipped per register write, to prove the counting path on hardware
- **Gated windows:** exactly `dwell × W` bits per measurement, lock held through the window so BER up to 0.5 is counted exactly at the eye edge
- **Transceiver access:** a reconfiguration window onto the PHY, so software sets TX swing and emphasis, CTLE and VGA gain, and sampler offsets
- **Python stack:** `mmap` control, sweeps, statistical eye, bathtub, dual-Dirac jitter fit with confidence bounds

Target hardware: **Terasic DE25-Standard** (Intel Agilex 5 SoC,
A5ED013BB32AE4S) + **XTS-HSMC** SMA breakout. Quartus Pro + Buildroot Linux.

## Documentation

- [Technical report](docs/technical_report.md): theory, design decisions, verification
- [Architecture](docs/architecture.md): block diagram, clock domains, lock algorithm
- [Register map](docs/register_map.md): every field, every offset (v2)
- [Integration notes](docs/integration_notes.md): Platform Designer wiring, first compile, first BER check
- [Bring-up checklist](docs/bringup_checklist.md): what the board needs and the first session, step by step
- [Bring-up log](docs/bringup_log.md): what's measured vs simulated
- [Deviations](docs/deviations.md): where v2 departs from the original plan, and why

## Project status

| Phase | Status |
|---|---|
| Phase 0: environment setup | 🔄 In progress |
| Phase 1: RTL + verification + sim-mode toolchain | ✅ v2 complete: parallel datapath, gated windows, jitter analysis (all TBs, 34 unit tests) |
| Phase 2: transceiver bring-up | ⬜ Next, see [integration notes](docs/integration_notes.md) |
| Phase 3: external SMA loopback | ⬜ |
| Phase 4: hardware eye (toolkit height and width) | ⬜ |
| Phase 5: measured results and writeup | ⬜ |

## Repository layout

```
rtl/               SystemVerilog: prbs_gen, ber_counter, ber_window, axi_csr, bert_top, IP stubs
rtl/tb/            Self-checking testbenches + behavioral PHY model
platform/          Quartus QSF/SDC
software/python/   Control stack: csr_map, bert_ctrl, sweep, sim_backend
software/analysis/ plot_ber, plot_eye, jitter
software/tests/    pytest unit tests
docs/              Technical report, architecture, register map, deviations, bring-up log
.github/           CI: RTL testbenches + Python tests + end-to-end sim sweeps on every push
```

## License

MIT
