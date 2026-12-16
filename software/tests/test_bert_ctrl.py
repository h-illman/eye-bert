import json
import os
import subprocess
import sys
import time

import numpy as np
import pytest

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, "..", "python"))
import csr_map
import sweep
from bert_ctrl import MAX_DWELL, BertCtrl, DevMem, MeasurementInvalid
from sim_backend import SimMem


def make(seed=42, en=True):
    c = BertCtrl(backend=SimMem(seed=seed))
    if en:
        c.field_write("bert_en", 1)
    return c


def test_info_and_unmapped():
    c = make(en=False)
    assert c.width == 32 and c.field_read("version") == 2
    assert c.read(0x0C) == 0xDEADBEEF and c.read(0x68) == 0xDEADBEEF
    assert c.field_read("dwell_words") == 31250


def test_w1p_reads_zero_and_rmw_isolation():
    c = make(en=False)
    c.set_prbs_mode(15)
    c.field_write("loopback_en", 1)
    c.field_write("bert_en", 1)
    assert c.field_read("prbs_mode") == 1 and c.field_read("loopback_en") == 1
    for f in ("cnt_rst", "meas_start"):
        c.field_write(f, 1)
        assert c.field_read(f) == 0
    c.set_prbs_mode(31)   # quasi-static: engine restored afterwards
    assert c.field_read("prbs_mode") == 2 and c.field_read("bert_en") == 1


def test_status_dict():
    s = make().get_status()
    assert set(s) == {"pll_lock", "rx_aligned", "bert_active", "meas_busy", "snap_busy",
                      "xcvr_busy", "meas_invalid"}
    assert s["pll_lock"] and s["rx_aligned"] and not s["meas_invalid"]


def test_devmem_word_access():
    d = DevMem.__new__(DevMem)   # no /dev/mem here: exercise the access path on a buffer
    buf = bytearray(0x1000)
    d._words = memoryview(buf).cast("I")
    d.write(0x10, 0x1_2345_6789)
    assert d.read(0x10) == 0x2345_6789 and buf[0x10:0x14] == bytes.fromhex("89674523")


@pytest.mark.parametrize("dwell", [1, 31250, 12_345_677, MAX_DWELL + 5])
def test_measure_bits_exact(dwell):
    bits, errs = make().measure(dwell)
    assert bits == dwell * 32 and 0 <= errs <= bits


def test_measure_invalid_and_bad_dwell():
    c = make(en=False)
    with pytest.raises(MeasurementInvalid):
        c.measure(1000)
    assert c.get_status()["meas_invalid"]
    with pytest.raises(ValueError):
        make().measure(0)


def test_running_counters_and_snapshot():
    with make() as c:
        c.set_tx_cfg(4)   # bad link: errors accumulate
        c.reset_counters()
        time.sleep(0.02)
        b1, e1 = c.get_ber()
        lo = c.read(csr_map.reg("BIT_LO"))
        time.sleep(0.01)
        assert c.read(csr_map.reg("BIT_LO")) == lo   # frozen between snapshots
        b2, e2 = c.get_ber()
        assert b2 > b1 > 0 and e2 >= e1 > 0
        assert c.snapshot()[2] >= 1   # burst length reported


def test_pma_rmw_and_signed():
    c = make()
    c.set_tx_cfg(20, pre=3, post=7)
    c.set_pma("tx_swing", 9)
    assert (c.get_pma("tx_swing"), c.get_pma("tx_pre"), c.get_pma("tx_post")) == (9, 3, 7)
    c.set_sample_offset(-40, -17)
    assert c.get_pma("eye_phase") == -40 and c.get_pma("eye_volt") == -17
    with pytest.raises(ValueError):
        c.set_pma("eye_volt", 64)


def test_unmapped_pma_on_hardware_map_raises():
    class HwLike(SimMem):
        PMA = csr_map.PMA_GTS
    c = BertCtrl(backend=HwLike())
    with pytest.raises(NotImplementedError, match=r"'ctle_gain'.*bringup_log"):
        c.set_rx_cfg(12, 4)


def centre_ber(c, bits=1e10):
    b, e = sweep.point(c, bits)
    return e / b


def test_ber_falls_with_swing():
    c = make()
    model = []
    for s in range(32):
        c.set_pma("tx_swing", s)
        model.append(c._be.ber())
    assert all(np.diff(model) < 0)
    measured = []
    for s in (0, 6, 12):
        c.set_pma("tx_swing", s)
        measured.append(centre_ber(c))
    assert measured[0] > 10 * measured[1] > 100 * measured[2] > 0


def test_ctle_optimum_is_interior():
    c = make()
    r = sweep.sweep_setting(c, "ctle_gain", range(0, 32, 2), 1e10)
    ber = r["errs"] / r["bits"]
    best = int(np.argmin(ber))
    assert 0 < best < len(ber) - 1
    assert ber[0] > 100 * max(ber[best], 1e-12) and ber[-1] > 100 * max(ber[best], 1e-12)


def test_eye_centre_far_below_edges():
    c = make()
    c.set_pma("tx_swing", 24)
    r = sweep.sweep_eye(c, 1e8)
    ber = r["errs"] / r["bits"]
    ip, iv = np.argmin(abs(r["phase_ui"])), np.argmin(abs(r["volt"]))
    assert ber[ip, iv] < 1e-7
    assert ber[0, iv] > 0.1 and ber[-1, iv] > 0.1        # crossings, +-0.5 UI
    assert ber[ip, 0] > 0.1 and ber[ip, -1] > 0.1        # threshold beyond the rails
    assert c.get_pma("eye_phase") == 0 and c.get_pma("eye_volt") == 0


def test_cli_writes_mode_tagged_file(tmp_path):
    py = os.path.join(HERE, "..", "python", "sweep.py")
    for mode in ("ber_ctle", "bathtub"):
        subprocess.run([sys.executable, py, "--mode", mode, "--sim", "--seed", "1", "--bits", "1e6",
                        "--out", str(tmp_path)], check=True, capture_output=True)
    files = sorted(os.listdir(tmp_path))
    assert [f.split("_2")[0] for f in files] == ["bathtub", "ber_ctle"]
    assert str(np.load(tmp_path / files[0])["mode"]) == "bathtub"


def test_err_inject_counts_exactly_in_a_window():
    from sim_backend import SimMem
    with BertCtrl(backend=SimMem(seed=1)) as c:
        c.field_write("bert_en", 1)
        c.write(csr_map.reg("DWELL"), 31250)
        c.field_write("meas_start", 1)
        c.inject_error(3)
        c._wait("meas_busy", 1.0)
        assert c._read64("MEAS_ERR_LO") == 3
        assert c.field_read("err_inject") == 0   # W1P reads back 0


def test_serial_loopback_goes_through_the_attribute_mailbox():
    from sim_backend import SimMem
    be = SimMem(seed=1)
    with BertCtrl(backend=be) as c:
        c.set_serial_loopback(True)
        assert be.attrs[csr_map.ATTR_LOOPBACK] == 6 and c.field_read("loopback_en") == 1
        c.set_serial_loopback(False)
        assert be.attrs[csr_map.ATTR_LOOPBACK] == 0


def test_bringup_script_passes_in_simulation():
    r = subprocess.run([sys.executable, "bringup.py", "--sim", "--bits", "1e9",
                        "--toolkit-eye", "48mV", "0.42UI"],
                       cwd=os.path.join(HERE, "..", "python"), capture_output=True, text=True, timeout=60)
    assert r.returncode == 0, r.stdout + r.stderr
    assert r.stdout.count("PASS") == 7
    with open(r.stdout.split("saved ")[-1].strip()) as f:
        assert json.load(f)["toolkit_eye"] == {"height": "48mV", "width": "0.42UI"}
