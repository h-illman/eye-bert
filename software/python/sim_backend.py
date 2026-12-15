"""Register-accurate model of the v2 map over a behavioural lossy channel.

TX swing/emphasis, CTLE and VGA set the channel quality: residual ISI (closing
the eye and adding dual-Dirac DJ), vertical noise (CTLE peaking amplifies it)
and slicer amplitude. BER at a (phase, threshold) sampling offset follows the
dual-Dirac + Gaussian model with transition density 0.5; slicer noise on the
linear edge adds noise-induced RJ. Window errors are binomial over dwell x W bits.
"""
import math
import time

import numpy as np
from scipy.special import ndtr

import csr_map

LINE_RATE = 10e9
WIDTH = 32
RHO = 0.5           # PRBS transition density
CHANNEL_DB = 9.6    # equalisation the channel needs (CTLE optimum = 12 with no TX emphasis)
RJ_UI = 0.010       # intrinsic random jitter, rms
EDGE_UI = 0.15      # half-width of the linear edge at the slicer
CDR_OFFSET_UI = 0.02

PMA_SIM = {   # made-up addresses: name -> (address, msb, lsb, signed)
    "tx_swing":  (0x1000, 4, 0, False),
    "tx_pre":    (0x1000, 9, 5, False),
    "tx_post":   (0x1000, 14, 10, False),
    "tx_pre2":   (0x1000, 17, 15, False),   # not part of the channel model
    "ctle_gain": (0x2000, 4, 0, False),
    "vga_gain":  (0x2000, 9, 5, False),
    "eye_phase": (0x3000, 7, 0, True),
    "eye_volt":  (0x3004, 6, 0, True),
}
RESET = {"tx_swing": 12, "tx_pre": 0, "tx_post": 0, "tx_pre2": 0, "ctle_gain": 12, "vga_gain": 4,
         "eye_phase": 0, "eye_volt": 0}

R = csr_map.REGS
CTRL_RW = 0b111101   # bert_en, loopback_en, hold_lock, prbs_mode


def _qf(z):
    return ndtr(-np.asarray(z, float))


def channel(swing, pre, post, ctle, vga):
    a = 0.1 + 0.9 * swing / 31
    emph = min(0.01 * pre + 0.02 * post, 0.45)
    dc = 1 - 2 * emph                         # low-frequency loss of the TX FIR
    ctle_db = 0.8 * ctle
    mis = ctle_db - 20 * math.log10(dc) - CHANNEL_DB   # equalisation mismatch, dB
    isi = min(0.04 + (0.06 if mis < 0 else 0.03) * abs(mis), 0.95)
    g = 10 ** (0.5 * vga / 20)
    amp = 0.95 * math.tanh(0.4 * a * dc * g / 0.95) * (1 - isi)
    sig_v = math.hypot(0.0176 * g * 10 ** (ctle_db / 50), 0.01)
    return {"amp": amp, "sigma_v": sig_v, "dj": 0.03 + 0.6 * isi,
            "rj": math.hypot(RJ_UI, sig_v * EDGE_UI / amp), "rj_intrinsic": RJ_UI,
            "cdr_offset": CDR_OFFSET_UI}


def ber_model(ch, phase_ui, volt):
    t = np.asarray(phase_ui, float) + ch["cdr_offset"]
    v = np.asarray(volt, float)
    s, dj, a, sv = ch["rj"], ch["dj"], ch["amp"], ch["sigma_v"]
    xv = v * EDGE_UI / a
    jit = lambda d: 0.5 * (_qf((d - dj / 2) / s) + _qf((d + dj / 2) / s))
    vert = 0.5 * (_qf((a - v) / sv) + _qf((a + v) / sv))
    edge = 0.5 * RHO * (jit(t + 0.5 - xv) + jit(0.5 - t - xv) + jit(t + 0.5 + xv) + jit(0.5 - t + xv))
    return np.minimum(vert + edge, 0.5)


class SimMem:
    PMA = PMA_SIM
    HAS_ATTR_MAILBOX = True   # modelled: acknowledges every request, records the attribute
    PHASE_STEPS_PER_UI = 128
    VOLT_STEPS_PER_FS = 64

    def __init__(self, seed=None):
        self._rng = np.random.default_rng(seed)        # gated windows: repeatable for a seed
        self._run_rng = np.random.default_rng(None if seed is None else seed + 1)   # wall-clock counters
        self._regs = {R["CTRL"]: 0, R["DWELL"]: 31250, R["XCVR_ADDR"]: 0, R["XCVR_WDATA"]: 0}
        self._pma = {}
        self.attrs = {}   # opcode -> last data written through the attribute mailbox
        for n, v in RESET.items():
            self._pma_set(n, v)
        self._busy = {"meas": 0, "snap": 0, "xcvr": 0}
        self._invalid = 0
        self._meas_err = 0
        self._rdata = 0
        self._snap = (0, 0, 0)
        self._cnt = [0, 0, 0]
        self._t = time.monotonic()

    def _pma_set(self, name, value):
        addr, msb, lsb, _ = PMA_SIM[name]
        mask = ((1 << (msb - lsb + 1)) - 1) << lsb
        self._pma[addr] = (self._pma.get(addr, 0) & ~mask) | ((value << lsb) & mask)

    def pma_get(self, name):
        addr, msb, lsb, signed = PMA_SIM[name]
        w = msb - lsb + 1
        v = (self._pma.get(addr, 0) >> lsb) & ((1 << w) - 1)
        return v - (1 << w) if signed and v >> (w - 1) else v

    def truth(self):
        return channel(*(self.pma_get(n) for n in ("tx_swing", "tx_pre", "tx_post", "ctle_gain", "vga_gain")))

    def ber(self):
        return float(ber_model(self.truth(), self.pma_get("eye_phase") / self.PHASE_STEPS_PER_UI,
                               self.pma_get("eye_volt") / self.VOLT_STEPS_PER_FS))

    @property
    def _en(self):
        return self._regs[R["CTRL"]] & 1

    def _advance(self):   # running counters at LINE_RATE, at the BER of the current setting
        now = time.monotonic()
        if self._en:
            n = int((now - self._t) * LINE_RATE)
            p = self.ber()
            e = int(self._run_rng.binomial(n, p)) if n else 0
            self._cnt[0] += n
            self._cnt[1] += e
            if e:   # expected longest error run in n bits
                run = max(1, int(math.log(n * (1 - p)) / -math.log(p))) if p < 0.5 else 30
                self._cnt[2] = max(self._cnt[2], run)
        self._t = now

    def read(self, offset):
        if offset == R["STATUS"]:
            b = self._busy
            s = (1 | self._en << 1 | self._en << 2 | bool(b["meas"]) << 3 | bool(b["snap"]) << 4
                 | bool(b["xcvr"]) << 5 | self._invalid << 6)
            for k in b:            # each access completes once it has been seen busy
                b[k] = max(0, b[k] - 1)
            return s
        ro = {R["BIT_LO"]: self._snap[0], R["BIT_HI"]: self._snap[0] >> 32,
              R["ERR_LO"]: self._snap[1], R["ERR_HI"]: self._snap[1] >> 32, R["BURST"]: self._snap[2],
              R["MEAS_ERR_LO"]: self._meas_err, R["MEAS_ERR_HI"]: self._meas_err >> 32,
              R["XCVR_RDATA"]: self._rdata, R["INFO"]: csr_map.VERSION << 8 | WIDTH,
              R["SNAP"]: 0, R["XCVR_CMD"]: 0}
        if offset in ro:
            return ro[offset] & 0xFFFFFFFF
        return self._regs.get(offset, 0xDEADBEEF)

    def write(self, offset, value):
        value &= 0xFFFFFFFF
        self._advance()
        if offset == R["CTRL"]:
            self._regs[offset] = value & CTRL_RW
            if value & 0x2:
                self._cnt = [0, 0, 0]
            if not self._en and self._busy["meas"]:
                self._invalid = 1
            if value & 0x80 and self._en:   # err_inject: one error, seen by any open window too
                self._cnt[1] += 1
                if self._busy["meas"]:
                    self._meas_err += 1
            if value & 0x40:
                self._busy["meas"] = 1
                self._invalid = int(not self._en)
                n = max(self._regs[R["DWELL"]], 1) * WIDTH   # RTL counts dwell 0 as 1 word
                self._meas_err = 0 if self._invalid else int(self._rng.binomial(n, self.ber()))
        elif offset == R["SNAP"]:
            if value & 1:
                self._snap = tuple(self._cnt)
                self._busy["snap"] = 1
        elif offset == R["XCVR_CMD"]:
            addr = self._regs[R["XCVR_ADDR"]]
            if value & 1:
                self._pma[addr] = self._regs[R["XCVR_WDATA"]]
                if addr == csr_map.ATTR_CMD:   # mailbox: acknowledge a request, go idle on release
                    w = self._pma[addr]
                    self._pma[csr_map.ATTR_STATUS] = w & 0x8000
                    if w & 0x8000:
                        self.attrs[w & 0xFF] = w >> 16
            if value & 2:
                self._rdata = self._pma.get(addr, 0)
            if value & 3:
                self._busy["xcvr"] = 1
        elif offset == R["XCVR_ADDR"]:
            self._regs[offset] = value & 0xFFFFFF
        elif offset in (R["DWELL"], R["XCVR_WDATA"]):
            self._regs[offset] = value

    def close(self):
        pass
