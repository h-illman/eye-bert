# Eyebert Technical Report

*Why the project exists, the theory it rests on, how it is built and
verified, what failed along the way, and where it goes next.*

Describes register map v2 (`docs/register_map.md`). `docs/deviations.md`
lists changes from the original plan. Nothing in this report has run on
hardware yet; every result is from simulation.

---

## 1. Purpose and Gap Analysis

### 1.1 The problem space

Every multi-gigabit serial link degrades the signal between transmitter and
receiver: traces attenuate, connectors reflect, crosstalk adds noise. Link
validation asks how often a bit arrives wrong at a given operating point:
the **bit error rate (BER)**, measured by a **BERT**.

A BERT generates a known pseudo-random pattern, compares the received stream
against a locally regenerated copy, and counts disagreements. Two standard
analyses sit on top: the **BER waterfall** (BER versus one swept parameter
such as TX swing or equalizer gain) and the **eye** (BER versus sampling
phase and decision threshold), from which the **bathtub** and jitter
decomposition follow.

### 1.2 The gap

| Option | Cost | Scriptable | Readable | Runs without hardware |
|---|---|---|---|---|
| Bench BERT (Keysight/Anritsu) | $50k to $500k | partially (SCPI) | no | no |
| Intel Transceiver Toolkit | free with Quartus | TCL, awkward | no | no |
| Xilinx IBERT | free with Vivado | TCL, awkward | no | no |
| **Eyebert** | board cost | Python-native | full RTL + docs | **yes (sim mode)** |

The vendor toolkits work but are black boxes that are hard to extend or put
in CI. Eyebert aims to be a working tool for Agilex 5 boards (scriptable BER
sweeps, statistical eye and jitter extrapolation from Python on the HPS;
other FPGAs by porting the PHY wrapper) and a readable reference whose whole
software stack runs on a laptop in sim mode.

### 1.3 Design philosophy

- **Verification before silicon.** Self-checking testbenches per module and
  a system testbench with a behavioral PHY across all three clock domains.
- **No vendor lock below the PHY.** The transceiver PHY IP is the only
  Intel-specific piece, behind a black-box wrapper. PMA attribute addresses
  live in a software table, not in RTL.
- **Honesty about status.** Simulated results are labeled simulated; the
  bring-up log records what has actually been measured.

---

## 2. Background Theory

### 2.1 PRBS sequences

A maximal-length LFSR of degree N with a primitive polynomial cycles through
every nonzero state once, giving period 2ᴺ-1. Eyebert uses the ITU-T O.150
polynomials:

| Pattern | Polynomial | Period | Longest run |
|---|---|---|---|
| PRBS-7 | x⁷ + x⁶ + 1 | 127 | 7 |
| PRBS-15 | x¹⁵ + x¹⁴ + 1 | 32,767 | 15 |
| PRBS-31 | x³¹ + x²⁸ + 1 | ~2.15 × 10⁹ | 31 |

PRBS-31 is the stress pattern (long runs starve the CDR and exercise
baseline wander); PRBS-7 is the bring-up pattern. The generator uses
**Galois form**, where every feedback XOR is two-input.

**The recurrence property.** Every sequence from p(x) = xᴺ + xᴹ + 1
satisfies

> b[n] = b[n-(N-M)] ⊕ b[n-N]

so a receiver that knows the last N received bits can predict the next one
without knowing the transmitter's phase. The checker (§4.2) is built on this.

### 2.2 BER statistics

Errors at a stable operating point are well modeled as Poisson. With T bits
observed and true BER p, the expected count is λ = pT.

**Zero errors.** Zero errors in T bits bounds BER below 3/T at 95%
confidence (P(0 | λ=3) ≈ e⁻³ ≈ 5%):

| Claim | Bits required (95% CL, 0 errors) | Time at 10 Gbps |
|---|---|---|
| BER < 10⁻⁹ | 3 × 10⁹ | 0.3 s |
| BER < 10⁻¹² | 3 × 10¹² | 5 min |
| BER < 10⁻¹⁵ | 3 × 10¹⁵ | 3.5 days |

Hence 64-bit counters, and a window length (`DWELL`) that is a register.
Plots show exact Poisson 95% intervals and plot zero-error points as 3/N
upper bounds.

A Poisson count has standard deviation √λ, so ±10% BER needs about 100
errors at the point.

### 2.3 The statistical eye

The eye is the region of (sampling phase, decision threshold) where bits
are decided correctly. Moving an offset sampler and counting the ones it
sees (Eyebert's v1 design) reads about 50% everywhere on random data and
shows no eye. What works is BER versus sampler offset: at each (phase,
threshold) point, compare the sampler's decisions with the known pattern for
a fixed number of bits. BER is near zero inside the eye and rises toward 0.5
at the edges; constant-BER contours give eye width and height at that BER. A
phase-only scan at zero threshold offset is the **bathtub**.

### 2.4 Jitter extrapolation (dual-Dirac)

Measuring BER down to 10⁻¹² at every point takes minutes per point, so the
bathtub tails are extrapolated. The dual-Dirac model treats jitter as two
Diracs (deterministic jitter, DJ) convolved with a Gaussian (random jitter,
RJ). In each tail

> BER(t) = ρ_eff · Q_f(|t - μ| / σ)

where Q_f is the Gaussian tail function. ρ_eff = 0.25: the PRBS transition
density is 0.5 and each Dirac carries half of the transitions. Mapping BER to
Q = √2 · erfcinv(2·BER/ρ_eff) turns each tail into a straight line; a
weighted linear fit gives σ (RJ) and μ (Dirac position, Q = 0). Then

DJ = 1 UI - (μ_R - μ_L), TJ(BER) = DJ + Q(BER) · (σ_L + σ_R) and eye
width = 1 UI - TJ.

With ρ_eff = 0.25, Q(10⁻¹²) = 6.84, so TJ(10⁻¹²) = DJ + 13.68 RJ.
`jitter.py` also prints the FC-MJSQ convention (ρ_eff = 1, DJ + 14.07 RJ),
which is more conservative. All such numbers are extrapolations, not
measurements at 10⁻¹².

### 2.5 Clock domain crossing

The design spans three unrelated clocks: `hps_clk` (CSR, reconfiguration),
`xcvr_tx_clk` (generator) and `xcvr_rx_clk` (checker). Signals crossing
between them risk metastability. Four patterns are used:

- **Quasi-static levels** (enables, PRBS mode, dwell, hold): 2FF
  synchronizer. Multi-bit values are safe only because software changes them
  while the consumer is idle.
- **Events** (`cnt_rst`, `meas_start`): toggle crossing. A one-cycle pulse
  in a faster clock can fall between edges of the slower one, which was a
  latent bug in v1. The source flips a level; the destination syncs it and
  edge-detects.
- **Free-running multi-bit values** (64-bit counters): per-bit 2FF would
  tear. A req/ack toggle handshake latches a snapshot on the far side and
  captures it only after the acknowledge returns, when it is stable by
  construction.
- **Busy flags** are set in `hps_clk` by the CSR write that starts the
  operation, so a `STATUS` poll after the write never sees a stale idle.

---

## 3. System Architecture

```
HPS (Linux, Cortex-A55/A76)
  └─ Python: bert_ctrl.py → /dev/mem mmap @ 0xFF200000
       └─ lightweight HPS-to-FPGA bridge (AXI4-Lite)
            ▼                                     hps_clk
     ┌─────────────┐  16 registers, docs/register_map.md
     │  axi_csr.sv │──── reconfig Avalon-MM master ───────────────┐
     └──────┬──────┘                                              │
            │ 2FF levels · toggle events · req/ack snapshot       │
════════════╪═══════════════ clock domain boundaries ═════════════╪═══
  xcvr_tx_clk   │          xcvr_rx_clk                            │
  ┌──────────┐  │  ┌─────────────┐   err_pop   ┌────────────┐     │
  │ prbs_gen │  │  │ ber_counter │────────────►│ ber_window │     │
  │ Galois×3 │  │  │ self-sync,  │◄──lol_hold──│ gated      │     │
  │ W/clock  │  │  │ LOL, bursts │             │ dwell×W    │     │
  └────┬─────┘  │  └──────▲──────┘             └────────────┘     │
       │ tx_data[W-1:0]   │ rx_data[W-1:0]                        │
       ▼                  │                                       │
  ┌───────────────────────┴───────────────────────────────┐       │
  │ GTS transceiver PHY IP (black box → Quartus IP)       │◄──────┘
  │ serializer · TX FFE · CDR · CTLE · DFE · reconfig     │
  └───┬───────────────────────────────────────────▲───────┘
      │ tx_serial_p/n               rx_serial_p/n │
      ▼                                           │
     SMA ──────────[loopback cable]───────────────┘
              XTS-HSMC breakout card
```

**RTL owns time**: bit-exact counting, exact window length, lock and loss
of lock. **Software owns policy**: which points to sweep, PMA settings
through the reconfiguration window, statistics, fitting and plotting. The
register map is the contract.

---

## 4. Module Design and Key Decisions

### 4.1 prbs_gen: three LFSRs, W bits per clock

`prbs_gen #(W)` holds three Galois LFSRs (7/15/31 bits); `mode` selects the
output. Each clock advances every LFSR W steps; the loop is written serially
(bit 0 first in time) and synthesis flattens it into the matrix-power XOR
network. Seeds reset to 1, since the all-zero state never escapes. The
generator runs on `xcvr_tx_clk` with its own reset synchronizer and 2FF sync
of `bert_en` and `prbs_mode`.

### 4.2 ber_counter: the self-synchronization story

**v1, slip alignment.** The first checker held its reference LFSR one cycle
per mismatch until 64 consecutive matches. Module tests passed because
generator and checker were reset together. The system testbench's
loss-of-lock-then-recover scenario showed lock dropping and never returning:
slipping only converges when the reference leads the received stream, and
after a long corruption event it lags and must slip through the rest of the
2³¹-1 sequence.

**Self-synchronizing checker (current).** History plus the incoming word
predicts every bit via the recurrence (§2.1). After `LOCK_THRESH = 64`
matched bits, rounded up to whole words, `aligned` asserts. Once locked the
history free-runs on its own predictions, so channel errors cannot poison
the reference. Measured lock time in `tb_stress` from eight bit phases, all
three modes: W=1 in 64 to 95 cycles (64 matches plus up to N bits to fill
the history), W=32 in 3 cycles.

v2 additions:

- **Parallel datapath.** All W bits of a word are predicted in one cycle;
  when locked, later bits in the word chain on predictions, never on
  received bits.
- **Dead-link guard.** An all-zero history satisfies every recurrence, so a
  stuck-low link would otherwise lock and read error-free. All-zero history
  blocks lock.
- **err_pop and bursts.** The mismatch word feeds a log2(W)-deep tree of an
  associative merge over segment summaries (length, error count, leading
  run, trailing run, longest run). It yields `err_pop` (errors per word) and
  carries error runs across word boundaries into `max_burst`.
- **Pipeline.** Word at t, `cnt_valid` and `err_pop` at t+2, counters at t+3.
- **Loss of lock.** Leaky bucket +4 per error, -1 per clean bit, threshold
  96, updated per word. Sustained error density above 20% crosses it.
- **lol_hold.** Clears the bucket and holds lock. Because a locked reference
  does not depend on received bits, BER near 0.5 at the eye edge is counted
  correctly instead of forcing a relock from bad data.

### 4.3 ber_window: gated measurement

`ber_window #(W)` is the primitive every sweep uses. `CTRL.meas_start`
opens a window of exactly `max(dwell_words, 1)` counted words, i.e.
`dwell_words × W` bits (`DWELL` reset 31250, 10⁶ bits at W=32). It sums
`err_pop`, asserts `lol_hold` for its whole duration, and reports invalid
if the checker is not locked at start or `bert_en` drops. Software can also
hold lock between windows with `CTRL.hold_lock`, which the eye and bathtub
sweeps set while they move the sampler.

### 4.4 axi_csr: AXI4-Lite slave

Write address and data accepted in either order, byte strobes, single-cycle
W1P pulses (read back 0), `0xDEADBEEF` on unmapped reads, `INFO` with
`dp_width` and `version = 2`, no combinational valid-to-ready path.

### 4.5 bert_top: CDC and the reconfiguration window

All synchronizers are inline in the top level: per-domain reset
synchronizers, 2FF for levels, toggles for events, req/ack for the counter
snapshot and the window result, busy flags set by the CSR write.

The reconfiguration window is a thin Avalon-MM master on `hps_clk` (also
`reconfig_clk`): one access per `XCVR_CMD` write, held until `waitrequest`
drops, read data latched into `XCVR_RDATA`, `xcvr_busy` high meanwhile. The
port is `RCFG_AW = 18` bits wide. There is no separate reconfiguration
controller module.

The PHY is a black box (`ip_stubs.sv` for elaboration, `rtl/tb/phy_bfm.sv`
for simulation), so no vendor IP is needed to compile or simulate.

### 4.6 Software stack

- **`csr_map.py`** mirrors `docs/register_map.md` and holds the PMA tables:
  `PMA_GTS` (hardware, every address `None` until filled from the Agilex 5
  GTS PHY user guide at bring-up) plus `PHASE_STEPS_PER_UI` and
  `VOLT_STEPS_PER_FS`. `BertCtrl` refuses to touch an unmapped attribute.
- **`bert_ctrl.py`**: `BertCtrl` over a pluggable backend, `DevMem` (32-bit
  `/dev/mem` mmap) or `SimMem`. It checks `INFO.version == 2` and reads W
  from `INFO.dp_width`. `measure()` splits windows longer than 2³²-1 words;
  `hold_lock()` is a context manager; `set_pma()`/`get_pma()` do
  read-modify-write through the reconfiguration window. The v1 `DevMem`
  forwarded to a nonexistent `self._be` and could never have worked on
  hardware; it is fixed.
- **`sweep.py`**: modes `ber_swing`, `ber_ctle`, `eye`, `bathtub`. One gated
  window per point, one relock-and-retry on an invalid window (then saved as
  `bits = 0`). Results go to `.npz` with PMA settings and, in sim, model truth.
- **`analysis/`**: `plot_ber.py` (waterfall with Poisson intervals),
  `plot_eye.py` (statistical eye, BER contours, width/height at a BER),
  `jitter.py` (dual-Dirac fit, §2.4). `jitter.py` excludes points near a
  measured floor and warns on a floor inside the eye, chi²/dof > 3, fewer
  than 5 fit points per edge, or more than 6 decades of extrapolation.

Dependencies: stdlib, numpy, scipy, matplotlib.

---

## 5. Verification

### 5.1 Methodology

All benches are self-checking (`$error`/`$fatal`) and run under Icarus
Verilog by `make -C sim all`; `make -C sim lint` elaborates the synthesis
hierarchy with the IP stubs. CI runs both plus pytest and the sim sweeps on
every push.

| Level | Testbench | What it proves |
|---|---|---|
| Unit | `tb_prbs_gen` (W=1,8,32,64) | 98,304 bits per width match a golden serial model, all 3 polynomials, random stalls |
| Unit | `tb_ber_counter` (W=1,32) | lock through a 37-bit loopback; 10⁶ clean bits, 0 errors; exact counts and `max_burst` for single, mid-word, word-straddling and multi-word bursts; 50% errors under `lol_hold` counted exactly; LOL after hold release; relock; all-zero link never locks |
| Unit | `tb_ber_window` | exact word and error counts, start while busy ignored, invalid on no lock or `en` drop, result held |
| Stress | `tb_stress` (W=1,32) | PRBS7 period 127; lock from 8 bit phases in all modes; mode-switch relock; atomic `cnt_rst`; counters kept across `en` toggle; LOL under full corruption and relock; window counts clean, 5/5 injected, and ~50% eye-edge errors with lock held; start while unlocked flagged invalid; counter invariant checked every cycle |
| Unit | `tb_axi_csr` | reset values and `INFO`, CTRL fields, five W1P pulses, byte strobes, 8 back-to-back pairs, unmapped sentinel |
| System | `tb_bert_top` | AXI → CSR → three clock domains → PHY model with 45-bit loop delay (not a multiple of W) → checker → window and snapshot; busy visible right after the write; `cnt_rst` as toggle; 6 injected errors counted by window and running counters, burst across a word boundary; 50% corruption inside a window; LOL and relock; `hold_lock`; invalid window with checker off; PRBS7; reconfiguration write and read-back with waitstates |
| Software | `pytest` (34 tests) | field map, version check, exact window bits including split windows, invalid handling, PMA read-modify-write, jitter fit against known truth and its warnings |
| E2E | CI sim sweeps | all four sweep modes, both plot scripts and `jitter.py` |

All pass, and lint passes.

### 5.2 Bugs found by the process

1. **Testbench stimulus race.** Blocking drives at `posedge` let instances
   sample different values on one edge. Stimulus now drives on `negedge`.
2. **Slip alignment cannot recover.** Found only at system level (§4.2).
3. **Counter tearing across CDC.** Early v1 2FF-synced the free-running
   counters; replaced with the snapshot handshake.
4. **Plot script grabbed the wrong file.** Now picks the newest file of the
   matching mode.

Fixed in v2:

5. **Pulse CDC.** v1 2FF-synced one-cycle `cnt_rst` into the recovered
   clock, which can miss it. Now a toggle.
6. **Read-after-write race.** v1 `eye_busy` was synced back from the
   recovered-clock domain, so a `STATUS` read right after a start could see
   idle. All busy flags are now set by the write.
7. **Dead link reads as locked.** All zeros satisfy every recurrence; now
   guarded.
8. **Eye that could not show an eye.** The v1 eye module counted ones at an
   offset sampler (§2.3). Replaced by the statistical eye.
9. **Broken `DevMem`.** The v1 hardware backend called a nonexistent
   attribute. Fixed and covered by tests.

### 5.3 The simulation backend

`sim_backend.py` is a register-accurate model of the v2 map (including the
reconfiguration window with `PMA_SIM` addresses) over a behavioral lossy
channel. TX swing, emphasis, CTLE and VGA set residual ISI, noise and
amplitude; BER at a sampling offset follows the dual-Dirac plus Gaussian
model with transition density 0.5; window errors are binomial over
`dwell × W` bits. It is for software development, teaching and CI, not a
model of the RTL; the two meet at the register map. Running counters advance with wall-clock time
from their own random stream, so gated windows (every sweep point) repeat exactly for a given seed.

### 5.4 Results (simulation, seed 7, `tx_swing = 24` for eye and bathtub)

| Quantity | Fit | Model truth |
|---|---|---|
| RJ | 0.0178 UI rms | 0.0179 |
| DJ (dual-Dirac) | 0.0541 UI | 0.0540 |
| TJ(10⁻¹²) | 0.298 UI | |
| Eye width at 10⁻¹² | 0.702 UI | |
| Statistical eye at 10⁻⁶ | 0.787 UI × 0.400 FS | |

- `docs/img/ber_waterfall_sim.png`: BER vs CTLE gain, minimum near gain 12,
  rising over four decades toward either end.
- `docs/img/eye_diagram_sim.png`: statistical eye, log10 BER with contours.
- `docs/img/bathtub_jitter_sim.png`: bathtub with dual-Dirac fit and Q-scale
  plot.

Hardware figures will replace these as the roadmap phases complete.

---

## 6. Known Limitations

1. **No hardware results.** Everything above is simulation.
2. **PMA addresses unknown.** `PMA_GTS`, `PHASE_STEPS_PER_UI` and
   `VOLT_STEPS_PER_FS` are `None` until filled from the Agilex 5 GTS PHY
   user guide. Until then only `bert_en`, loopback, counters and windows
   work on hardware; PMA sweeps raise `NotImplementedError`.
3. **Sampler offsets unverified.** Whether the GTS PMA exposes sampler phase
   and threshold offsets through reconfiguration is not confirmed. If it does
   not, the eye and bathtub need another method (for example TX jitter
   injection or an external delay line). The waterfall does not depend on it.
4. **XTS-HSMC compatibility unverified.** Whether the XTS-HSMC breakout
   reaches the DE25-Standard transceiver pins is not yet confirmed.
5. **Jitter numbers are extrapolations.** RJ/DJ/TJ come from a dual-Dirac
   fit typically 4 or more decades below the lowest measured point, and are
   optimistic if a non-jitter floor exists.
6. **Quasi-static CDC is a software contract.** Changing PRBS mode or
   `DWELL` while the engine or a window is running is undefined; `BertCtrl`
   and the sweeps respect this.
7. **No pattern inversion.** O.150 specifies inverted output for some
   patterns; Eyebert sends and checks the non-inverted sequence. Fine for
   its own loopback, but third-party equipment may need an inversion option.
8. **Pin locations** come from Terasic's baseline QSF, not redistributed
   here; `bert_top.qsf` carries IO standards and names only.

---

## 7. Roadmap

| Phase | Work | Exit criterion |
|---|---|---|
| 0: tools | Quartus Pro with Agilex 5 support; Buildroot image and device tree with the lightweight bridge enabled | Linux boots on the DE25 and Python reads `INFO` |
| 1: system and IP | Generate the Platform Designer system and GTS PHY IP at 3.125 Gbps, W=32 | design compiles and meets timing |
| 2: PMA map | Fill `PMA_GTS` and step sizes from the GTS PHY user guide; record in `docs/bringup_log.md` | reconfiguration reads return documented values |
| 3: internal loopback | `loopback_en`, PRBS31 | BER = 0 over a long window, measured from Python |
| 4: SMA loopback | Cable loopback on XTS-HSMC, TX swing and CTLE sweeps | first hardware waterfall replaces the sim figure |
| 5: eye and jitter | Hardware statistical eye and bathtub, dual-Dirac fit | hardware eye and RJ/DJ/TJ, or a documented alternative if sampler offsets are not exposed |
| 6: publication | Measured-results README, write-up | a stranger reproduces a sweep from the README |
| 7: two-board link | Far-end link between two boards | BER measured across boards |

---

## 8. Reproducing Everything in This Report

```bash
# RTL (Icarus Verilog >= 12)
make -C sim lint
make -C sim all

# Software unit tests
pytest software/tests/

# End-to-end without hardware
cd software/python
python sweep.py --mode ber_ctle --sim --seed 7 --bits 2e8
python sweep.py --mode eye      --sim --seed 7 --bits 1e9 --set tx_swing=24
python sweep.py --mode bathtub  --sim --seed 7 --bits 1e9 --set tx_swing=24
cd ../analysis && python plot_ber.py && python plot_eye.py && python jitter.py
```

CI (`.github/workflows/ci.yml`) runs the same sequence, plus `ber_swing`, on
every push.
