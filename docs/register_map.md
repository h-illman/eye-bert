# Eyebert Register Map (v2)

All registers sit behind the HPS lightweight HPS-to-FPGA AXI-Lite bridge at
base `0xFF200000`. 32-bit data, word-aligned addresses. Unmapped reads return
`0xDEADBEEF`. `W1P` fields are write-one-to-pulse: the write generates one
event and the field reads back 0.

The datapath is `W` bits wide (one transceiver parallel word per recovered
clock, `W = 32` by default). Software reads `W` from `INFO.dp_width` and never
hard-codes it.

## Control (HPS write)

| Offset | Name       | Bits    | Field          | Reset    | R/W | Description |
|--------|------------|---------|----------------|----------|-----|-------------|
| 0x00   | CTRL       | [0]     | `bert_en`      | 0        | RW  | Enable generator and checker |
| 0x00   | CTRL       | [1]     | `cnt_rst`      | 0        | W1P | Clear the running bit/error/burst counters |
| 0x00   | CTRL       | [2]     | `loopback_en`  | 0        | RW  | Drives the PHY wrapper's serial-loopback input. On the Agilex 5 GTS PHY, internal serial loopback is set through the attribute mailbox instead (`BertCtrl.set_serial_loopback`) |
| 0x00   | CTRL       | [3]     | `hold_lock`    | 0        | RW  | Hold off loss-of-lock (set while a sweep moves the sampler between windows) |
| 0x00   | CTRL       | [5:4]   | `prbs_mode`    | 0        | RW  | 00=PRBS7, 01=PRBS15, 10=PRBS31 |
| 0x00   | CTRL       | [6]     | `meas_start`   | 0        | W1P | Start one gated measurement window |
| 0x00   | CTRL       | [7]     | `err_inject`   | 0        | W1P | Flip bit 0 of one transmitted word: exactly one error on the wire |
| 0x10   | DWELL      | [31:0]  | `dwell_words`  | 31250    | RW  | Window length in datapath words (bits = `dwell_words × W`) |
| 0x14   | SNAP       | [0]     | `snap`         | 0        | W1P | Atomic snapshot of the running counters |
| 0x20   | XCVR_ADDR  | [23:0]  | `xcvr_addr`    | 0        | RW  | Transceiver reconfiguration address |
| 0x24   | XCVR_WDATA | [31:0]  | `xcvr_wdata`   | 0        | RW  | Reconfiguration write data |
| 0x28   | XCVR_CMD   | [0]     | `xcvr_wr`      | 0        | W1P | Issue a reconfiguration write |
| 0x28   | XCVR_CMD   | [1]     | `xcvr_rd`      | 0        | W1P | Issue a reconfiguration read |

## Status (HPS read)

| Offset | Name        | Bits    | Field          | Description |
|--------|-------------|---------|----------------|-------------|
| 0x40   | STATUS      | [0]     | `pll_lock`     | Transceiver PLL locked |
| 0x40   | STATUS      | [1]     | `rx_aligned`   | Checker locked to the incoming PRBS |
| 0x40   | STATUS      | [2]     | `bert_active`  | `bert_en` as seen by the CSR |
| 0x40   | STATUS      | [3]     | `meas_busy`    | Window in flight (set by the `meas_start` write itself, so no read-after-write race) |
| 0x40   | STATUS      | [4]     | `snap_busy`    | Snapshot handshake in flight |
| 0x40   | STATUS      | [5]     | `xcvr_busy`    | Reconfiguration access in flight |
| 0x40   | STATUS      | [6]     | `meas_invalid` | Last window unusable (checker not locked at start, or `bert_en` dropped) |
| 0x44   | BIT_LO      | [31:0]  | `bit_lo`       | Snapshot bit count [31:0] |
| 0x48   | BIT_HI      | [31:0]  | `bit_hi`       | Snapshot bit count [63:32] |
| 0x4C   | ERR_LO      | [31:0]  | `err_lo`       | Snapshot error count [31:0] |
| 0x50   | ERR_HI      | [31:0]  | `err_hi`       | Snapshot error count [63:32] |
| 0x54   | BURST       | [31:0]  | `max_burst`    | Snapshot longest error run in bits (spans word boundaries) |
| 0x58   | MEAS_ERR_LO | [31:0]  | `meas_err_lo`  | Errors in the last window [31:0] |
| 0x5C   | MEAS_ERR_HI | [31:0]  | `meas_err_hi`  | Errors in the last window [63:32] |
| 0x60   | XCVR_RDATA  | [31:0]  | `xcvr_rdata`   | Data from the last reconfiguration read |
| 0x64   | INFO        | [7:0]   | `dp_width`     | Datapath width `W` |
| 0x64   | INFO        | [15:8]  | `version`      | Register map version (2) |

## Access notes

- **Running counters** are snapshot-based: write `SNAP`, poll
  `STATUS.snap_busy` low, read `BIT_*`/`ERR_*`/`BURST`. A req/ack toggle
  handshake makes the 64-bit values tear-free.
- **Gated measurement** is the primitive every sweep is built on: write
  `DWELL`, write `CTRL.meas_start`, poll `STATUS.meas_busy` low, read
  `MEAS_ERR_*` and check `STATUS.meas_invalid`. The window covers exactly
  `dwell_words × W` bits. While a window is open the checker's loss-of-lock
  detector is held off, so points far outside the eye (BER near 0.5) are
  measured instead of knocking the checker back into hunt. That is sound
  because a locked checker generates its reference from its own state, not
  from received bits.
- **Reconfiguration window**: write `XCVR_ADDR` (and `XCVR_WDATA` for a
  write), write `XCVR_CMD`, poll `STATUS.xcvr_busy` low, read `XCVR_RDATA`
  after a read. It is a thin Avalon-MM master onto the transceiver's
  reconfiguration port. PMA attribute addresses (TX swing and emphasis, CTLE,
  VGA, sampling phase and threshold offsets) live in software
  (`software/python/csr_map.py`, `PMA_GTS`) so bring-up can fill them in
  without touching RTL.
- **Bit order**: bit 0 of every datapath word is the first bit on the wire
  (LSB-first, the Intel/AMD transceiver convention).
