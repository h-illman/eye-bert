# Eyebert Architecture

Describes register map v2 (`docs/register_map.md`). `docs/deviations.md`
lists changes from the original plan.

## 1. Block Diagram

```
HPS (Linux, Cortex-A55/A76)
  └─ /dev/mem mmap @ 0xFF200000
       └─ lightweight HPS-to-FPGA bridge (AXI-Lite)
            ▼                                        hps_clk domain
     ┌─────────────┐  CTRL / DWELL / SNAP / XCVR_ADDR / XCVR_WDATA / XCVR_CMD
     │  axi_csr.sv │  STATUS / BIT / ERR / BURST / MEAS_ERR / XCVR_RDATA / INFO
     └──┬───────┬──┘
        │       └─ reconfig Avalon-MM master (reconfig_clk = hps_clk) ─────┐
        │ 2FF levels · toggle events · req/ack snapshot                    │
════════╪══════════════════════════ clock domain boundaries ═══════════════╪═══
        │                                                                  │
  xcvr_tx_clk     │          xcvr_rx_clk                                   │
  ┌──────────┐    │   ┌─────────────┐  cnt_valid  ┌────────────┐           │
  │ prbs_gen │    │   │ ber_counter │──err_pop───►│ ber_window │           │
  │   #(W)   │    │   │    #(W)     │◄──lol_hold──│    #(W)    │           │
  └────┬─────┘    │   └──────▲──────┘             └────────────┘           │
       │ tx_data[W-1:0]      │ rx_data[W-1:0]                              │
       ▼                     │                                             │
  ┌──────────────────────────┴──────────────────────────────────────┐      │
  │ Agilex 5 GTS transceiver PHY IP (u_native_phy)                  │◄─────┘
  │ serializer · TX driver · CDR · CTLE · DFE · reconfiguration port│
  └───┬──────────────────────────────────────────────────▲──────────┘
      │ tx_serial_p/n                       rx_serial_p/n │
      ▼                                                   │
     SMA ───────────────[external loopback]───────────────┘
                 (XTS-HSMC breakout card)
```

The datapath is `W` bits per clock (parameter, default 32, read back as
`INFO.dp_width`); bit 0 of each word is first on the wire. The generator runs
on `xcvr_tx_clk`, the checker and window on `xcvr_rx_clk`.

PMA settings (TX swing and emphasis, CTLE, VGA, sampler phase and threshold
offsets) are reached through the reconfiguration window. Each `XCVR_CMD`
write issues one Avalon-MM read or write on the PHY reconfiguration port and
holds it until `waitrequest` drops; `STATUS.xcvr_busy` covers the access. The
port address is `RCFG_AW = 18` bits, so upper bits of the 24-bit `XCVR_ADDR`
are ignored. Attribute addresses live in software (`PMA_GTS` in
`software/python/csr_map.py`), not in RTL.

## 2. Clock Domain Crossing Strategy

Three asynchronous domains: `hps_clk` (CSR and reconfiguration),
`xcvr_tx_clk` (generator) and `xcvr_rx_clk` (checker and window). All
synchronizers are inline in `bert_top.sv`.

- **Quasi-static levels** (`bert_en`, `prbs_mode`, `hold_lock`, `dwell_words`)
  cross through 2FF synchronizers into each domain that uses them. Multi-bit
  values are safe because software changes them only while the consumer is
  idle: `BertCtrl.set_prbs_mode` drops `bert_en` first, and `DWELL` is
  written before `meas_start`, never during a window.
- **Events** (`cnt_rst`, `meas_start`) cross as toggles: the HPS side flips a
  level, the rx side syncs and edge-detects it. A one-cycle pulse synced
  directly could fall between rx edges and be lost.
- **64-bit counters** cross via a req/ack toggle snapshot. Writing `SNAP`
  toggles a request; the rx side latches `{bit_cnt, err_cnt, max_burst}` and
  toggles an acknowledge; the HPS side captures the now-stable values and
  clears `snap_busy`. Window results (`win_errs`, `invalid`) return the same
  way on the window's done toggle.
- **Busy flags** (`meas_busy`, `snap_busy`, `xcvr_busy`) are set in
  `hps_clk` by the CSR write itself, so a `STATUS` read after the write
  response cannot see a stale idle. A second start while busy is ignored.
- **Status levels** (`pll_lock`, `rx_aligned`) return through 2FF; resets
  into both transceiver domains are async-assert, sync-deassert.

## 3. PRBS Lock Acquisition

The checker in `ber_counter.sv` is self-synchronizing. For
p(x) = xᴺ + xᴹ + 1 every PRBS bit satisfies b[n] = b[n-(N-M)] ⊕ b[n-N], so
the next bit is predictable from the last N received bits with no knowledge
of the transmitter's phase.

1. **Hunt.** A 31-bit history plus the incoming word predicts all `W` bits
   of the word. Any mismatch clears the match counter, and so does an
   all-zero history, because all zeros satisfy every recurrence (dead-link
   guard: a stuck-low link never locks).
2. **Lock.** After `LOCK_THRESH = 64` matched bits (rounded up to whole
   words) `aligned` asserts. Measured in `tb_stress` from eight bit phases:
   W=1 locks in 64 to 95 cycles (64 plus up to N bits of history fill); W=32
   locks in 3 cycles.
3. **Count.** Once locked, the history free-runs on its own predictions, so
   channel errors cannot corrupt the reference. The mismatch word feeds a
   log2(W)-deep segment-merge tree that produces `err_pop` (errors in the
   word) and run summaries, so bursts are tracked across word boundaries.
   Pipeline: `cnt_valid` and `err_pop` at t+2, counters updated at t+3.
4. **Loss of lock.** A leaky bucket rises +4 per error and falls -1 per
   clean bit; at `LOL_THRESH = 96` the checker drops `aligned` and returns
   to hunt. `lol_hold` clears the bucket and holds lock, so a window at the
   eye edge (BER near 0.5) is counted instead of knocking the checker into
   hunt. `lol_hold` is the window's busy flag OR `CTRL.hold_lock`.

## 4. Gated Windows and the Statistical Eye

`ber_window.sv` sums `err_pop` over exactly `dwell_words` counted words
(`dwell_words × W` bits; `DWELL` resets to 31250, i.e. 10⁶ bits at W=32). It
starts on `CTRL.meas_start`, is flagged invalid if the checker is not locked
at start or `bert_en` drops, and holds lock for its whole duration.

There is no on-chip eye histogram. Counting ones at an offset sampler on
random data reads about 50% everywhere and shows no eye; BER against the
known pattern versus sampler offset does. `sweep.py` builds every analysis
from gated windows:

- `ber_swing`, `ber_ctle`: one window per PMA setting (waterfall).
- `eye`: a grid of sampler phase and threshold offsets, one window per point.
- `bathtub`: a phase scan at zero threshold offset, coarse across the UI then
  every PI step on the edges, for jitter extrapolation
  (`software/analysis/jitter.py`).

Eye and bathtub sweeps set `CTRL.hold_lock` so the checker stays locked
between windows while the sampler moves. They assume the GTS PMA exposes
sampler offsets through reconfiguration, which is unverified
(`docs/technical_report.md` §6).

## 5. AXI-Lite Access from Linux

No kernel driver is required. `bert_ctrl.DevMem` opens `/dev/mem` with
`O_SYNC`, `mmap`s a 4 KB page at `0xFF200000` with `MAP_SHARED`, and accesses
it through a 32-bit `memoryview` (one AXI-Lite transaction per access).
`BertCtrl` checks `INFO.version == 2`, reads `W` from `INFO.dp_width`, and is
a context manager that releases the mapping.

This requires root (or `CAP_SYS_RAWIO`) and a kernel built without
`CONFIG_STRICT_DEVMEM`, which the project Buildroot config is to provide.

## 6. HPS-to-FPGA Bridge Address Map

The Agilex 5 HPS exposes the lightweight HPS-to-FPGA bridge window at
physical `0xFF200000` (4 KB used here). In Platform Designer the `axi_csr`
slave is attached to the `lwhps2fpga` master at offset `0x0000_0000`, so CSR
offset `0x00` lands at `0xFF200000`. The full-bandwidth `hps2fpga` bridge is
unused; CSR traffic is low-rate. The bridge must be released from reset by
boot software (the generated U-Boot handoff) before any access, otherwise the
read hangs the AXI master.
