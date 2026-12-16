# Eyebert Integration Notes

## Wiring bert_top into Platform Designer

1. Create a new Platform Designer system containing the **Agilex 5 HPS**
   component. Enable the **lightweight HPS-to-FPGA bridge** (AXI-Lite, 32-bit)
   and the SDMMC/UART peripherals needed for the Linux boot flow.
2. Add `bert_top` as a custom component (Component Editor → import
   `rtl/*.sv`). Map its `s_axi_*` ports to a single AXI4-Lite slave interface,
   `hps_clk`/`hps_resetn` to clock and reset sinks.
3. Connect `lwhps2fpga.master` → `bert_top.s_axi` at offset `0x0000_0000`
   so the CSR block lands at physical `0xFF200000`.
4. Export `xcvr_refclk_p/n`, `tx_serial_p/n`, `rx_serial_p/n` to the top level.
   Clock `bert_top.hps_clk` from the HPS user clock (100 MHz).
5. `rtl/ip_stubs.sv` is for simulation and lint only and is not in the
   Quartus file list. In Quartus, `native_phy_xcvr` must come from the
   generated transceiver IP: either name the generated IP variant
   `native_phy_xcvr`, or wrap it in a thin module of that name whose ports
   match the stub.

## Transceiver PHY IP parameters

Generate the Agilex 5 **GTS** transceiver PHY IP from the IP catalog
(Agilex 5 has no separate reconfiguration controller; reconfiguration is a
port on the PHY IP itself):

- Data rate: start at **3.125 Gbps** for bring-up, raise after clean BER.
- Reference clock: **156.25 MHz** on AP120, the `HSMC_XCVR_RX_P[6]`
  position on the HSMC connector. The board has no GTS clock of its own
  (see `docs/bringup_checklist.md`; `HSMC_CLKOUT_p1` cannot feed the GTS).
- Parallel data width: **32 bits**, matching `bert_top`'s `W` parameter
  (change `W` if you choose another width). Use a PMA-direct or basic PCS
  mode that passes raw data bits, no 8b/10b or 64b/66b encoding and no
  scrambler, since PRBS is already the payload. Bit 0 of each word is the
  first bit on the wire; if the IP orders bits the other way, the checker
  will still lock (the stream is self-consistent) but note it in the
  bring-up log.
- `tx_coreclkin`/`rx_coreclkin` are driven from `tx_clkout`/`rx_clkout`:
  the generator runs on the TX clock, the checker on the recovered RX clock.
- Internal **serial loopback** on GTS is set through the attribute mailbox
  (opcode 0x40, data 6), not a port; `BertCtrl.set_serial_loopback()` does
  this. CTRL[2] `loopback_en` still drives the wrapper's input for PHYs that
  have one.
- Enable the **Avalon-MM reconfiguration interface**. `bert_top` drives it
  from `hps_clk` (the guide allows 100 to 125 MHz) with `RCFG_AW = 18` word
  address bits: choose a separate Avalon interface per PMA. Writes complete
  when `waitrequest` drops; reads return later with `readdatavalid`, which
  the master waits for. The guide lists byte addresses; `PMA_GTS` stores
  word addresses (byte >> 2).
- `PMA_GTS` in `software/python/csr_map.py` now holds the TX tap
  addresses from the GTS PHY user guide; confirm them at bring-up. Still
  missing: runtime CTLE and VGA registers (the guide only documents them as
  compile-time settings) and any sampler phase or threshold offset (the
  guide documents no eye scan). Those entries stay `None`, so `set_pma`
  refuses them with a clear error; TX sweeps, the waterfall and error
  insertion work.

## First Compile

```
cd sim && make all lint   # every testbench must pass first
cd ../platform
quartus_sh --flow compile bert_top
```

`make all` runs every testbench under Icarus Verilog (unit, stress and the
full-system `tb_bert_top` with the behavioral PHY) and `make lint`
elaborates the full hierarchy. Only then is a multi-hour Quartus compile worth starting. Program
with `scripts/program_fpga.ps1`.

## First BER Check from Linux

1. Build the Buildroot image (`software/hps/`), write to SD, boot the HPS.
   Confirm U-Boot releases the lwhps2fpga bridge from reset.
2. Copy `software/python/` to the target (or NFS-mount the repo).
3. Run:

```python
from bert_ctrl import BertCtrl
with BertCtrl() as c:                 # checks INFO.version == 2
    c.field_write("loopback_en", 1)   # internal serial loopback first
    c.set_prbs_mode(31)
    c.field_write("bert_en", 1)
    print(c.get_status())             # expect pll_lock, then rx_aligned
    c.wait_aligned()
    bits, errs = c.measure(31250 * 100)   # 100 Mbit gated window (W = 32)
    print(f"bits={bits:,} errors={errs} BER<{3/bits:.1e}" if not errs else f"BER={errs/bits:.2e}")
```

Expected: `rx_aligned=True`, `errs=0` in internal loopback. Then move to the
SMA external loopback (`loopback_en=0`, cables on the XTS-HSMC card) and run
`python sweep.py --mode ber_swing`. `software/python/bringup.py` runs
the whole first-session sequence; see `docs/bringup_checklist.md`.

## Signal Tap Probes for Phase 2 Bring-up

Probe in the `xcvr_rx_clk` domain, triggered on `rx_aligned` rising:

- `u_ber_counter.aligned`, `cnt_valid`, `err_pop`: watch lock acquisition.
  An `aligned` that toggles repeatedly means marginal signal integrity, not
  a phase problem; the checker locks from any bit phase.
- `u_ber_window.busy`, `done`, `invalid`: confirm gated windows open and close.
- `u_native_phy.rx_is_lockedtodata` and `pll_locked`: CDR health before
  blaming the digital logic.
- `rx_data`: confirm activity and rough transition density.
- In the `hps_clk` domain, a second instance on the reconfiguration master
  (`rc_read`, `rc_write`, `rc_wait`, `rc_addr`) confirms PMA accesses complete,
  and one on `axi_csr` write traffic confirms registers arrive from Linux.
