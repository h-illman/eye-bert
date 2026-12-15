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

W1P = {"cnt_rst", "meas_start", "snap", "xcvr_wr", "xcvr_rd"}
PRBS_MODES = {7: 0, 15: 1, 31: 2}

# PMA attributes behind the reconfiguration window: name -> (address, msb, lsb, signed).
# Addresses and bit positions come from the Agilex 5 GTS PHY user guide at bring-up
# (record them in docs/bringup_log.md). None = not mapped yet; BertCtrl refuses to touch it.
PMA_GTS = {
    "tx_swing":  (None, None, None, False),
    "tx_pre":    (None, None, None, False),
    "tx_post":   (None, None, None, False),
    "ctle_gain": (None, None, None, False),
    "vga_gain":  (None, None, None, False),
    "eye_phase": (None, None, None, True),   # sampling-phase offset, PI steps
    "eye_volt":  (None, None, None, True),   # sampling-threshold offset, DAC steps
}
PHASE_STEPS_PER_UI = None   # eye_phase steps in one UI
VOLT_STEPS_PER_FS = None    # eye_volt steps per normalized full scale (1.0)


def field(name):
    offset, msb, lsb = FIELDS[name]
    mask = ((1 << (msb - lsb + 1)) - 1) << lsb
    return offset, mask, lsb


def reg(name):
    return REGS[name]
