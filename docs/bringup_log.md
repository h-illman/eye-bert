# Bring-up Log

## Phase 1 — RTL + verification + sim-mode toolchain (complete, simulation)

- 6/6 SystemVerilog testbenches passing under Icarus Verilog 12
  (`make -C sim all`): unit (prbs/ber/eye/axi), stress, and full-system
  with behavioral PHY and 30-bit serial loopback.
- Key measured-in-sim numbers: lock from any phase in 65 cycles; loss of
  lock after 26 fully-corrupted bits; relock in 65; PRBS7 period verified
  exactly 127; exact error counts through the full AXI→loopback stack.
- 8/8 pytest unit tests; end-to-end `--sim` sweeps and both plot scripts
  green in CI.
- One architecture redesign during verification: slip alignment → self-
  synchronizing checker (see technical report §4.2).

## Phase 1 v2: parallel datapath and measurement rework (2026-12-15, simulation)

Reworked before hardware because v1 could not have run on the real PHY
(details in `docs/deviations.md`):

- Datapath is W = 32 bits per clock to match the PHY parallel bus; the
  generator moved to the TX clock. Lock in 3 cycles at W = 32 from any phase.
- Gated measurement windows (exactly `dwell × 32` bits) replace free-running
  readout for sweeps; lock is held through each window so BER up to 0.5 is
  counted exactly.
- The on-chip eye sampler is gone. Software reaches PMA settings through a
  reconfiguration window and builds a statistical eye and bathtub from
  windows; `jitter.py` fits dual-Dirac RJ/DJ/TJ.
- Event crossings (counter reset, window start) use toggles so a fast HPS
  pulse cannot be missed in a slower domain.
- Fixed `DevMem` in `bert_ctrl.py`, which could never have reached
  `/dev/mem` in v1.
- All testbenches pass at W = 1, 8, 32, 64 where parameterized; 34 pytest
  tests; CI sweeps and plots run end to end. Sim fit recovers the model's
  jitter (RJ 0.0178 vs 0.0179 UI, DJ 0.0541 vs 0.0540 UI).

## Phase 2 — Transceiver bring-up

_Pending hardware. Record GTS PHY IP parameters, PLL lock, data rate,
bit order on the parallel bus, the `PMA_GTS` table and where each entry
came from, and Signal Tap captures here._

## Phase 3 — External SMA loopback

_Pending hardware. First hardware BER waterfall replaces docs/img sim figure._

## Phase 4 — Statistical eye and jitter

_Pending hardware and the GTS sampler-offset attributes. First check:
does the GTS PMA expose sampling phase and threshold offsets to the
reconfiguration interface? If not, record the fallback chosen._
