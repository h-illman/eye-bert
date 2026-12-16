# Single source of truth for docs/register_map.md (v2).
VERSION = 2

REGS = {
    "CTRL":        0x00,
    "DWELL":       0x10,
    "SNAP":        0x14,
    "XCVR_ADDR":   0x20,
    "XCVR_WDATA":  0x24,
    "XCVR_CMD":    0x28,
    "STATUS":      0x40,
    "BIT_LO":      0x44,
    "BIT_HI":      0x48,
    "ERR_LO":      0x4C,
    "ERR_HI":      0x50,
    "BURST":       0x54,
    "MEAS_ERR_LO": 0x58,
    "MEAS_ERR_HI": 0x5C,
    "XCVR_RDATA":  0x60,
    "INFO":        0x64,
}

# name: (offset, msb, lsb)
FIELDS = {
    "bert_en":      (0x00, 0, 0),
    "cnt_rst":      (0x00, 1, 1),
    "loopback_en":  (0x00, 2, 2),
    "hold_lock":    (0x00, 3, 3),
    "prbs_mode":    (0x00, 5, 4),
    "meas_start":   (0x00, 6, 6),
    "err_inject":   (0x00, 7, 7),
    "dwell_words":  (0x10, 31, 0),
    "snap":         (0x14, 0, 0),
    "xcvr_addr":    (0x20, 23, 0),
    "xcvr_wdata":   (0x24, 31, 0),
    "xcvr_wr":      (0x28, 0, 0),
    "xcvr_rd":      (0x28, 1, 1),
    "pll_lock":     (0x40, 0, 0),
    "rx_aligned":   (0x40, 1, 1),
    "bert_active":  (0x40, 2, 2),
    "meas_busy":    (0x40, 3, 3),
    "snap_busy":    (0x40, 4, 4),
    "xcvr_busy":    (0x40, 5, 5),
    "meas_invalid": (0x40, 6, 6),
    "bit_lo":       (0x44, 31, 0),
    "bit_hi":       (0x48, 31, 0),
    "err_lo":       (0x4C, 31, 0),
    "err_hi":       (0x50, 31, 0),
    "max_burst":    (0x54, 31, 0),
    "meas_err_lo":  (0x58, 31, 0),
    "meas_err_hi":  (0x5C, 31, 0),
    "xcvr_rdata":   (0x60, 31, 0),
    "dp_width":     (0x64, 7, 0),
    "version":      (0x64, 15, 8),
}

W1P = {"cnt_rst", "meas_start", "err_inject", "snap", "xcvr_wr", "xcvr_rd"}
PRBS_MODES = {7: 0, 15: 1, 31: 2}

# PMA attributes behind the reconfiguration window: name -> (address, msb, lsb, signed).
# Addresses are Avalon-MM WORD addresses (the GTS guide lists byte addresses; word = byte >> 2)
# for lane 0 with one reconfiguration port per lane. Lane n adds 0x100000 bytes (0x40000 words).
# Source: GTS Transceiver PHY User Guide, Agilex 5, doc 817660 v25.3, "Direct Register Method
# Examples" and "Analog Parameter Options". To be confirmed on hardware (docs/bringup_log.md).
# None = no runtime register documented; BertCtrl refuses to touch it.
PMA_GTS = {
    "tx_swing":  (0x9174C >> 2, 13, 8, False),    # TX FIR main tap, 0..55 (amplitude)
    "tx_pre":    (0x91750 >> 2, 9, 5, False),     # TX FIR pre tap 1, 0..15
    "tx_post":   (0x9174C >> 2, 23, 19, False),   # TX FIR post tap 1, 0..19
    "tx_pre2":   (0x9174C >> 2, 29, 27, False),   # TX FIR pre tap 2, 0..7
    "ctle_gain": (None, None, None, False),       # RX high-frequency boost: compile-time only in the guide
    "vga_gain":  (None, None, None, False),       # RX VGA: compile-time only in the guide
    "eye_phase": (None, None, None, True),        # no documented eye-scan sampler on GTS
    "eye_volt":  (None, None, None, True),
}
# GTS attribute mailbox (same guide, "GTS Attribute Access Method"), word addresses, lane 0.
ATTR_CMD = 0xA403C >> 2      # [31:16] data, [15] request, [14] reset, [13] set/get, [11:8] lane, [7:0] opcode
ATTR_STATUS = 0xA4040 >> 2   # [15] done/acknowledged, [14] busy
ATTR_LOOPBACK = 0x40         # opcode; data 6 = internal serial loopback
PHASE_STEPS_PER_UI = None   # eye_phase steps in one UI
VOLT_STEPS_PER_FS = None    # eye_volt steps per normalized full scale (1.0)


def field(name):
    offset, msb, lsb = FIELDS[name]
    mask = ((1 << (msb - lsb + 1)) - 1) << lsb
    return offset, mask, lsb


def reg(name):
    return REGS[name]
