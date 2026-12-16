"""First-power-on checks, in order, each PASS / FAIL / SKIP with a hint on failure.

    python bringup.py                 # on the board: internal serial loopback
    python bringup.py --external      # SMA cables in place, no internal loopback
    python bringup.py --sim           # behavioural model, no hardware (also run in CI)

Stops at the first failure unless --keep-going. Writes results/bringup_<time>.json.
"""
import argparse
import json
import os
import time

import csr_map
from bert_ctrl import BertCtrl, MeasurementInvalid

RESULTS_DIR = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "results"))


class Fail(Exception):
    def __init__(self, detail, hint):
        super().__init__(detail)
        self.hint = hint


def check(cond, detail, hint):
    if not cond:
        raise Fail(detail, hint)
    return detail


def step_registers(c):
    old = c.read(csr_map.reg("DWELL"))
    c.write(csr_map.reg("DWELL"), 0x1234_5678)
    back = c.read(csr_map.reg("DWELL"))
    c.write(csr_map.reg("DWELL"), old)
    check(back == 0x1234_5678, f"DWELL readback 0x{back:08X}",
          "AXI writes don't land: check the lwhps2fpga bridge is out of reset and the base address")
    hole = c.read(0x08)
    return check(hole == 0xDEADBEEF, f"v{csr_map.VERSION}, W={c.width}, DWELL readback ok, hole reads 0x{hole:08X}",
                 "unmapped offset should read 0xDEADBEEF: wrong base address or another IP at this address")


def step_pll(c):
    t = time.monotonic() + 1.0
    while not c.field_read("pll_lock") and time.monotonic() < t:
        time.sleep(1e-3)
    return check(c.field_read("pll_lock"), "transceiver PLL locked",
                 "no PLL lock: the GTS reference clock is missing or the wrong frequency. On the DE25 it "
                 "enters through the HSMC connector, so the card must supply it (docs/bringup_checklist.md)")


def step_reconfig(c):
    v = c.get_pma("tx_swing")
    c.set_pma("tx_swing", v)
    return check(c.get_pma("tx_swing") == v, f"TX main tap reads {v}, write-back ok",
                 "reconfiguration reads or writes don't round-trip: check the Avalon-MM port wiring, "
                 "readdatavalid, and the PMA_GTS addresses (byte vs word address)")


def step_link(c, args):
    if not args.external:
        c.set_serial_loopback(True)
    c.set_prbs_mode(31)
    c.field_write("bert_en", 1)
    try:
        c.wait_aligned(1.0)
    except TimeoutError:
        raise Fail("checker never locked on PRBS31",
                   "no data: check rx_is_lockedtodata (CDR), loopback setting, and bit order on the "
                   "parallel bus. A dead link never locks, by design")
    return ("internal serial loopback" if not args.external else "external loopback") + ", PRBS31 locked"


def step_clean(c, args):
    bits, errs = c.measure(max(1, round(args.bits / c.width)))
    return check(errs == 0, f"{errs} errors in {bits:.2e} bits (BER < {3 / bits:.1e} at 95%)",
                 "errors on a clean loop: lower the line rate, check the reference clock, or the TX/RX polarity")


def step_inject(c):
    c.write(csr_map.reg("DWELL"), 1_000_000)
    c.field_write("meas_start", 1)
    c.inject_error(5)
    c._wait("meas_busy", 2.0)
    check(not c.field_read("meas_invalid"), "window invalid", "lock dropped during the window")
    errs = c._read64("MEAS_ERR_LO")
    return check(errs == 5, f"5 inserted, {errs} counted",
                 "counting path is off: more than 5 means errors on the link too, fewer means "
                 "the inserted bit isn't reaching the line")


def step_patterns(c):
    out = []
    for order in (7, 15):
        c.set_prbs_mode(order)
        c.wait_aligned(1.0)
        bits, errs = c.measure(31250)
        check(errs == 0, f"PRBS{order}: {errs} errors", f"PRBS{order} fails while PRBS31 passed: generator mode logic")
        out.append(f"PRBS{order} clean")
    c.set_prbs_mode(31)
    return ", ".join(out)


def main():
    ap = argparse.ArgumentParser(description="Eyebert first-power-on checks")
    ap.add_argument("--sim", action="store_true")
    ap.add_argument("--external", action="store_true", help="SMA loopback in place: skip internal loopback")
    ap.add_argument("--bits", type=float, default=1e10, help="bits for the clean-link window")
    ap.add_argument("--keep-going", action="store_true")
    ap.add_argument("--toolkit-eye", nargs=2, metavar=("HEIGHT", "WIDTH"),
                    help="eye height and width read from the Transceiver Toolkit, with units "
                         "(e.g. 48mV 0.42UI); stored in the results file")
    args = ap.parse_args()

    backend = None
    if args.sim:
        from sim_backend import SimMem
        backend = SimMem(seed=1)
        backend._pma_set("tx_swing", 24)   # the model's default swing is marginal on purpose
    steps = [("registers", step_registers), ("pll", step_pll), ("reconfig", step_reconfig),
             ("link", lambda c: step_link(c, args)), ("clean", lambda c: step_clean(c, args)),
             ("inject", step_inject), ("patterns", step_patterns)]
    log, failed = [], False
    try:
        c = BertCtrl(backend=backend)
    except Exception as e:   # wrong bitstream, no /dev/mem, bridge not mapped
        print(f"FAIL connect   {e}")
        return 1
    with c:
        for name, fn in steps:
            if failed and not args.keep_going:
                log.append({"step": name, "result": "SKIP"})
                print(f"SKIP {name}")
                continue
            try:
                detail = fn(c)
                log.append({"step": name, "result": "PASS", "detail": detail})
                print(f"PASS {name:<10} {detail}")
            except (Fail, MeasurementInvalid, TimeoutError, NotImplementedError) as e:
                hint = getattr(e, "hint", "")
                log.append({"step": name, "result": "FAIL", "detail": str(e), "hint": hint})
                print(f"FAIL {name:<10} {e}\n     hint: {hint}" if hint else f"FAIL {name:<10} {e}")
                failed = True
        c.field_write("bert_en", 0)

    os.makedirs(RESULTS_DIR, exist_ok=True)
    path = os.path.join(RESULTS_DIR, f"bringup_{time.strftime('%Y%m%d_%H%M%S')}.json")
    with open(path, "w") as f:
        out = {"sim": args.sim, "external": args.external, "steps": log}
        if args.toolkit_eye:
            out["toolkit_eye"] = {"height": args.toolkit_eye[0], "width": args.toolkit_eye[1]}
        json.dump(out, f, indent=1)
    print(f"saved {path}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
