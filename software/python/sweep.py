import argparse
import json
import os
import time

import numpy as np

from bert_ctrl import BertCtrl, MeasurementInvalid

RESULTS_DIR = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "results"))
MODES = ("ber_swing", "ber_ctle", "eye", "bathtub")


def point(ctrl, bits):
    """One gated window of ~bits -> (bits, errs); bits=0 marks an unusable point."""
    dwell = max(1, round(bits / ctrl.width))
    try:
        return ctrl.measure(dwell)
    except MeasurementInvalid:
        try:   # give the checker one chance to relock, then retry once
            ctrl.wait_aligned(0.1)
            return ctrl.measure(dwell)
        except (MeasurementInvalid, TimeoutError):
            return 0, 0


def fmt(bits, errs):
    if not bits:
        return "invalid window"
    if not errs:
        return f"BER < {3 / bits:.2e} (0 errors in {bits:.2e} bits, 95% CL)"
    return f"BER = {errs / bits:.3e} ({errs} errors in {bits:.2e} bits)"


def sweep_setting(ctrl, name, values, bits):
    out = []
    for v in values:
        ctrl.set_pma(name, int(v))
        out.append(point(ctrl, bits))
        print(f"{name}={v:3d}  {fmt(*out[-1])}")
    b, e = np.array(out, dtype=np.int64).T
    return {"param": np.asarray(values), "param_name": name, "bits": b, "errs": e}


def _grid(ctrl):
    S, VS = ctrl.phase_steps_per_ui, ctrl.volt_steps_per_fs
    if S is None or VS is None:
        raise NotImplementedError("PHASE_STEPS_PER_UI / VOLT_STEPS_PER_FS unknown: fill them in "
                                  "software/python/csr_map.py at bring-up")
    return S, VS


def sweep_eye(ctrl, bits):
    S, VS = _grid(ctrl)
    phases = np.arange(-(S // 2), S // 2 + 1, max(1, S // 32))
    vstep = max(1, VS // 16)
    vmax = (VS - 1) // vstep * vstep
    volts = np.arange(-vmax, vmax + 1, vstep)
    b = np.zeros((len(phases), len(volts)), np.int64)
    e = np.zeros_like(b)
    try:
        for i, p in enumerate(phases):
            for j, v in enumerate(volts):
                ctrl.set_sample_offset(int(p), int(v))
                b[i, j], e[i, j] = point(ctrl, bits)
            with np.errstate(invalid="ignore", divide="ignore"):
                print(f"phase {p / S:+.3f} UI  min BER {np.nanmin(np.where(b[i] > 0, e[i] / b[i], np.nan)):.2e}")
    finally:
        ctrl.set_sample_offset(0, 0)
    return {"phase_ui": phases / S, "volt": volts / VS, "phase_steps": phases,
            "volt_steps": volts, "bits": b, "errs": e}


def sweep_bathtub(ctrl, bits, fine_below=1e-2):
    """Phase scan at threshold 0: coarse across the UI, then every PI step on the edges."""
    S, _ = _grid(ctrl)
    span, coarse = int(0.625 * S), max(1, S // 32)
    res = {}

    def at(p):
        if p not in res:
            ctrl.set_sample_offset(int(p), 0)
            res[p] = point(ctrl, bits)
            print(f"phase {p / S:+.4f} UI  {fmt(*res[p])}")
        b, e = res[p]
        return e / b if b else np.nan

    try:
        grid = list(range(-span, span + 1, coarse))
        ber = [at(p) for p in grid]
        for p0, p1, b0, b1 in zip(grid, grid[1:], ber, ber[1:]):
            if np.nanmax([b0, b1]) > 0 and np.nanmin([b0, b1]) < fine_below:
                for p in range(p0 + 1, p1):
                    at(p)
    finally:
        ctrl.set_sample_offset(0, 0)
    steps = np.array(sorted(res))
    b, e = np.array([res[p] for p in steps], dtype=np.int64).T
    return {"phase_ui": steps / S, "phase_steps": steps, "bits": b, "errs": e}


def settings(ctrl):
    out = {}
    for name in ctrl.pma:
        try:
            out[name] = ctrl.get_pma(name)
        except NotImplementedError:
            pass
    return out


def main():
    ap = argparse.ArgumentParser(description="Eyebert sweep runner")
    ap.add_argument("--mode", choices=MODES, required=True)
    ap.add_argument("--bits", type=float, default=1e9, help="bits per point (one gated window)")
    ap.add_argument("--sim", action="store_true", help="behavioural model, no hardware needed")
    ap.add_argument("--seed", type=int, default=None)
    ap.add_argument("--prbs", type=int, choices=(7, 15, 31), default=31)
    ap.add_argument("--set", action="append", default=[], metavar="ATTR=VALUE",
                    help="set a PMA attribute first, e.g. --set tx_swing=24 (repeatable)")
    ap.add_argument("--out", default=RESULTS_DIR, help="results directory")
    args = ap.parse_args()

    backend = None
    if args.sim:
        from sim_backend import SimMem
        backend = SimMem(seed=args.seed)
    with BertCtrl(backend=backend) as ctrl:
        ctrl.set_prbs_mode(args.prbs)
        ctrl.field_write("bert_en", 1)
        ctrl.wait_aligned()
        for kv in args.set:
            k, v = kv.split("=")
            ctrl.set_pma(k.strip(), int(v, 0))
        if args.mode == "ber_swing":
            res = sweep_setting(ctrl, "tx_swing", range(0, 32, 2), args.bits)
        elif args.mode == "ber_ctle":
            res = sweep_setting(ctrl, "ctle_gain", range(0, 32, 2), args.bits)
        elif args.mode == "eye":
            with ctrl.hold_lock():
                res = sweep_eye(ctrl, args.bits)
        else:
            with ctrl.hold_lock():
                res = sweep_bathtub(ctrl, args.bits)
        meta = {"mode": args.mode, "bits_target": args.bits, "width": ctrl.width, "prbs": args.prbs,
                "sim": args.sim, "seed": -1 if args.seed is None else args.seed,
                "settings": json.dumps(settings(ctrl))}
        if args.sim and args.mode in ("eye", "bathtub"):   # model truth, for checking fits
            meta["sim_truth"] = json.dumps(backend.truth())

    os.makedirs(args.out, exist_ok=True)
    stem = os.path.join(args.out, f"{args.mode}_{time.strftime('%Y%m%d_%H%M%S')}")
    path, k = stem + ".npz", 1
    while os.path.exists(path):
        path, k = f"{stem}_{k}.npz", k + 1
    np.savez_compressed(path, **res, **meta)
    print(f"saved {path}")


if __name__ == "__main__":
    main()
