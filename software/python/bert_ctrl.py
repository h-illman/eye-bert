import contextlib
import mmap
import os
import time

import csr_map

MAP_SIZE = 0x1000
MAX_DWELL = 0xFFFFFFFF


class MeasurementInvalid(RuntimeError):
    pass


class DevMem:
    """Real hardware: 32-bit accesses to the lightweight bridge through /dev/mem."""
    PMA = csr_map.PMA_GTS
    HAS_ATTR_MAILBOX = True
    PHASE_STEPS_PER_UI = csr_map.PHASE_STEPS_PER_UI
    VOLT_STEPS_PER_FS = csr_map.VOLT_STEPS_PER_FS

    def __init__(self, base):
        self._fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
        self._mem = mmap.mmap(self._fd, MAP_SIZE, mmap.MAP_SHARED,
                              mmap.PROT_READ | mmap.PROT_WRITE, offset=base)
        self._words = memoryview(self._mem).cast("I")   # word-sized loads/stores, no byte lanes

    def read(self, offset):
        return self._words[offset >> 2]

    def write(self, offset, value):
        self._words[offset >> 2] = value & 0xFFFFFFFF

    def close(self):
        self._words.release()
        self._mem.close()
        os.close(self._fd)


class BertCtrl:
    def __init__(self, base=0xFF200000, backend=None):
        self._be = backend if backend is not None else DevMem(base)
        self.pma = self._be.PMA
        self.phase_steps_per_ui = self._be.PHASE_STEPS_PER_UI
        self.volt_steps_per_fs = self._be.VOLT_STEPS_PER_FS
        ver = self.field_read("version")
        if ver != csr_map.VERSION:
            raise RuntimeError(f"register map version {ver}, software expects {csr_map.VERSION} "
                               f"(INFO=0x{self.read(csr_map.reg('INFO')):08X}): wrong bitstream?")
        self.width = self.field_read("dp_width")

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
        return False

    def read(self, offset):
        return self._be.read(offset)

    def write(self, offset, value):
        self._be.write(offset, value)

    def field_read(self, name):
        offset, mask, shift = csr_map.field(name)
        return (self.read(offset) & mask) >> shift

    def field_write(self, name, value):
        # W1P fields read back 0, so the RMW never re-fires a neighbouring pulse
        offset, mask, shift = csr_map.field(name)
        self.write(offset, (self.read(offset) & ~mask) | ((value << shift) & mask))

    def _wait(self, name, timeout):
        deadline = time.monotonic() + timeout
        while self.field_read(name):
            if time.monotonic() > deadline:
                raise TimeoutError(f"STATUS.{name} stuck high after {timeout:.3g} s")
            time.sleep(1e-4)

    def _read64(self, lo):
        return self.read(csr_map.reg(lo)) | (self.read(csr_map.reg(lo[:-2] + "HI")) << 32)

    def get_status(self):
        s = self.read(csr_map.reg("STATUS"))
        return {n: bool(s >> lsb & 1) for n, (off, _, lsb) in csr_map.FIELDS.items()
                if off == csr_map.reg("STATUS")}

    def reset_counters(self):
        self.field_write("cnt_rst", 1)

    def snapshot(self, timeout=0.1):
        self.field_write("snap", 1)
        self._wait("snap_busy", timeout)
        return self._read64("BIT_LO"), self._read64("ERR_LO"), self.read(csr_map.reg("BURST"))

    def get_ber(self):
        bits, errs, _ = self.snapshot()
        return bits, errs

    def set_prbs_mode(self, order):
        en = self.field_read("bert_en")   # quasi-static CDC contract: change with the engine off
        self.field_write("bert_en", 0)
        self.field_write("prbs_mode", csr_map.PRBS_MODES[order])
        self.field_write("bert_en", en)

    @contextlib.contextmanager
    def hold_lock(self):
        """Keep the checker locked while a sweep moves the sampler to high-BER offsets.

        Without it, ~50% errors at the eye edge trip loss-of-lock between windows and the
        reference reseeds from bad bits. The RTL also holds lock inside every window."""
        self.field_write("hold_lock", 1)
        try:
            yield
        finally:
            self.field_write("hold_lock", 0)

    def wait_aligned(self, timeout=1.0):
        deadline = time.monotonic() + timeout
        while not self.field_read("rx_aligned"):
            if time.monotonic() > deadline:
                raise TimeoutError("checker not aligned (STATUS.rx_aligned=0)")
            time.sleep(1e-3)

    def measure(self, dwell_words, timeout=None):
        """Gated window(s) of exactly dwell_words x W bits -> (bits, errs)."""
        dwell_words = int(dwell_words)
        if dwell_words < 1:
            raise ValueError("dwell_words must be >= 1")
        bits = errs = 0
        while dwell_words:
            n = min(dwell_words, MAX_DWELL)
            dwell_words -= n
            self.write(csr_map.reg("DWELL"), n)
            self.field_write("meas_start", 1)
            # default assumes a line rate of at least 1 Gbps
            self._wait("meas_busy", timeout or 1.0 + n * self.width / 1e9)
            if self.field_read("meas_invalid"):
                raise MeasurementInvalid("window invalid: checker not locked at start or bert_en dropped")
            errs += self._read64("MEAS_ERR_LO")
            bits += n * self.width
        return bits, errs

    def xcvr_read(self, addr, timeout=0.01):
        self.write(csr_map.reg("XCVR_ADDR"), addr & 0xFFFFFF)
        self.field_write("xcvr_rd", 1)
        self._wait("xcvr_busy", timeout)
        return self.read(csr_map.reg("XCVR_RDATA"))

    def xcvr_write(self, addr, data, timeout=0.01):
        self.write(csr_map.reg("XCVR_ADDR"), addr & 0xFFFFFF)
        self.write(csr_map.reg("XCVR_WDATA"), data)
        self.field_write("xcvr_wr", 1)
        self._wait("xcvr_busy", timeout)

    def _pma(self, name):
        addr, msb, lsb, signed = self.pma[name]
        if addr is None and name.startswith("eye_"):
            raise NotImplementedError(
                "GTS has no documented software eye scan: read eye height and width from the "
                "Transceiver Toolkit and pass them to bringup.py --toolkit-eye")
        if addr is None:
            raise NotImplementedError(
                f"PMA attribute {name!r} has no reconfiguration address yet: fill PMA_GTS in "
                "software/python/csr_map.py from the Agilex 5 GTS PHY user guide and record it "
                "in docs/bringup_log.md (Phase 4)")
        return addr, msb - lsb + 1, lsb, signed

    def set_pma(self, name, value):
        addr, w, lsb, signed = self._pma(name)
        lo, hi = (-(1 << w - 1), (1 << w - 1) - 1) if signed else (0, (1 << w) - 1)
        if not lo <= value <= hi:
            raise ValueError(f"{name}={value} outside [{lo}, {hi}]")
        mask = ((1 << w) - 1) << lsb
        self.xcvr_write(addr, (self.xcvr_read(addr) & ~mask) | ((value << lsb) & mask))

    def get_pma(self, name):
        addr, w, lsb, signed = self._pma(name)
        v = (self.xcvr_read(addr) >> lsb) & ((1 << w) - 1)
        return v - (1 << w) if signed and v >> (w - 1) else v

    def inject_error(self, n=1):
        """Insert n single-bit errors on the TX side (CTRL.err_inject), one per write."""
        for _ in range(n):
            self.field_write("err_inject", 1)

    def attr(self, opcode, data=0, lane=0, timeout=0.1):
        """GTS attribute mailbox write: request, wait for acknowledge, release, wait for idle.

        Sequence from the GTS PHY user guide (817660, attribute access method); the guide gives
        no timeout, so 100 ms per phase is an assumption. Confirm at bring-up."""
        cmd = (data & 0xFFFF) << 16 | (lane & 0xF) << 8 | (opcode & 0xFF)
        for word, want in ((cmd | 1 << 15, 1 << 15), (cmd, 0)):
            self.xcvr_write(csr_map.ATTR_CMD, word)
            deadline = time.monotonic() + timeout
            while self.xcvr_read(csr_map.ATTR_STATUS) & 0xC000 != want:
                if time.monotonic() > deadline:
                    raise TimeoutError(f"attribute opcode 0x{opcode:02X}: mailbox did not answer")

    def set_serial_loopback(self, on):
        """Internal serial loopback. On GTS hardware this is an attribute mailbox call;
        the guide documents data 6 for serial loopback; 0 to clear is assumed."""
        self.field_write("loopback_en", int(bool(on)))
        if self._be.HAS_ATTR_MAILBOX:
            self.attr(csr_map.ATTR_LOOPBACK, 6 if on else 0)

    def set_tx_cfg(self, swing, pre=0, post=0):
        self.set_pma("tx_swing", swing)
        self.set_pma("tx_pre", pre)
        self.set_pma("tx_post", post)

    def set_rx_cfg(self, ctle, vga):
        self.set_pma("ctle_gain", ctle)
        self.set_pma("vga_gain", vga)

    def set_sample_offset(self, phase, volt):
        self.set_pma("eye_phase", phase)
        self.set_pma("eye_volt", volt)

    def close(self):
        self._be.close()
