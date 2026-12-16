import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "python"))
import csr_map

DOC = os.path.join(os.path.dirname(__file__), "..", "..", "docs", "register_map.md")
ROW = re.compile(r"^\|\s*(0x[0-9A-Fa-f]+)\s*\|\s*(\w+)\s*\|\s*\[(\d+)(?::(\d+))?\]\s*\|\s*`(\w+)`\s*\|(.*)$")


def doc_rows():
    rows = []
    for line in open(DOC):
        m = ROW.match(line.strip())
        if m:
            off, reg, msb, lsb, name, rest = m.groups()
            rows.append((int(off, 16), reg, int(msb), int(lsb if lsb is not None else msb), name,
                         any(c.strip() == "W1P" for c in rest.split("|"))))
    return rows


def test_doc_parsed():
    assert len(doc_rows()) >= 25


def test_fields_match_register_map_doc():
    rows = doc_rows()
    assert {r[4]: (r[0], r[2], r[3]) for r in rows} == csr_map.FIELDS
    assert {r[1]: r[0] for r in rows} == csr_map.REGS
    assert {r[4] for r in rows if r[5]} == csr_map.W1P


def test_field_math():
    assert csr_map.field("prbs_mode") == (0x00, 0x30, 4)
    assert csr_map.field("meas_start") == (0x00, 0x40, 6)
    assert csr_map.field("xcvr_addr") == (0x20, 0xFFFFFF, 0)
    assert csr_map.field("version") == (0x64, 0xFF00, 8)


def test_fields_within_32_bits_and_no_overlap():
    used = {}
    for name, (off, msb, lsb) in csr_map.FIELDS.items():
        assert 0 <= lsb <= msb <= 31, name
        assert off in csr_map.REGS.values() and off % 4 == 0, name
        mask = ((1 << (msb - lsb + 1)) - 1) << lsb
        assert used.get(off, 0) & mask == 0, f"{name} overlaps"
        used[off] = used.get(off, 0) | mask


def test_pma_tables_cover_the_same_attributes():
    from sim_backend import PMA_SIM
    assert set(csr_map.PMA_GTS) == set(PMA_SIM) == {
        "tx_swing", "tx_pre", "tx_post", "tx_pre2", "ctle_gain", "vga_gain", "eye_phase", "eye_volt"}
    for name, (addr, msb, lsb, _) in csr_map.PMA_GTS.items():
        if addr is None:   # no runtime register documented: must stay unmapped, never guessed
            assert name in {"ctle_gain", "vga_gain", "eye_phase", "eye_volt"}
        else:              # lane-0 word address fits the 18-bit per-lane reconfiguration port
            assert 0 <= addr < 1 << 18 and 31 >= msb >= lsb >= 0
    assert csr_map.ATTR_CMD < 1 << 18 and csr_map.ATTR_STATUS == csr_map.ATTR_CMD + 1
    assert csr_map.PMA_GTS["eye_phase"][3] and csr_map.PMA_GTS["eye_volt"][3]
