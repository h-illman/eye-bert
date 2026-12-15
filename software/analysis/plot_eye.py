"""Statistical eye: log10 BER over (phase, threshold) offsets, BER contours, eye width/height at a BER."""
import argparse
import glob
import os
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

RESULTS_DIR = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "results"))
CONTOURS = (1e-3, 1e-6, 1e-9, 1e-12)


def latest(mode="eye"):
    files = sorted(glob.glob(os.path.join(RESULTS_DIR, f"{mode}_*.npz")))
    return files[-1] if files else sys.exit(f"no {mode}_*.npz in {RESULTS_DIR}")


def _opening(x, lb, target):
    """Span of x around the lowest-BER point where log10 BER < target (linear interp in log BER)."""
    lt = np.log10(target)
    c = int(np.nanargmin(lb))
    if not lb[c] < lt:
        return np.nan, np.nan
    ends = []
    for step in (-1, 1):
        i = c
        while 0 <= i + step < len(x) and lb[i + step] < lt:
            i += step
        j = i + step
        if not 0 <= j < len(x):   # open to the edge of the scan
            ends.append(x[i])
        else:
            ends.append(x[i] + (x[j] - x[i]) * (lt - lb[i]) / (lb[j] - lb[i]))
    return ends[0], ends[1]


def eye_opening(phase, volt, logber, target):
    v0 = int(np.argmin(np.abs(volt)))
    p_l, p_r = _opening(phase, logber[:, v0], target)
    if np.isnan(p_l):
        return dict(width=0.0, height=0.0, p=(np.nan,) * 2, v=(np.nan,) * 2, pc=np.nan)
    pc = (p_l + p_r) / 2
    v_l, v_h = _opening(volt, logber[int(np.argmin(np.abs(phase - pc))), :], target)
    return dict(width=p_r - p_l, height=v_h - v_l, p=(p_l, p_r), v=(v_l, v_h), pc=pc)


def main():
    ap = argparse.ArgumentParser(description="Statistical eye from an eye sweep")
    ap.add_argument("path", nargs="?", help="eye_*.npz (default: newest in results/)")
    ap.add_argument("--ber", type=float, default=1e-6, help="BER at which eye width/height are reported")
    args = ap.parse_args()
    path = args.path or latest()
    d = np.load(path)
    if str(d["mode"]) != "eye":
        sys.exit(f"{path} is mode={d['mode']}, not an eye sweep")
    phase, volt = d["phase_ui"], d["volt"]
    n, k = d["bits"].astype(float), d["errs"].astype(float)
    nmin = n[n > 0].min()
    floor = 3 / nmin                              # 95% bound for a zero-error point
    with np.errstate(divide="ignore", invalid="ignore"):
        logber = np.where(n > 0, np.log10(np.where(k > 0, k / n, 1 / n)), np.nan)   # 0 errors drawn at 1/N
    if args.ber <= floor:
        print(f"WARNING: --ber {args.ber:g} is at or below the 95% measurement floor 3/N = {floor:.1e}; "
              "the opening is optimistic. Measure more bits per point.")
    eye = eye_opening(phase, volt, logber, args.ber)

    fig, ax = plt.subplots(figsize=(7.5, 5.5))
    dp, dv = np.diff(phase).mean() / 2, np.diff(volt).mean() / 2
    im = ax.imshow(logber.T, origin="lower", aspect="auto", cmap="Blues", vmin=np.log10(1 / nmin), vmax=np.log10(0.5),
                   extent=[phase[0] - dp, phase[-1] + dp, volt[0] - dv, volt[-1] + dv], interpolation="nearest")
    fig.colorbar(im, ax=ax, label=f"log10 BER  (bottom = 0 errors in {nmin:.0e} bits)")
    levels = [c for c in sorted(CONTOURS) if c > floor]
    if levels:
        cs = ax.contour(phase, volt, logber.T, levels=np.log10(levels), colors="#191919", linewidths=1, linestyles="solid")
        ax.clabel(cs, fmt={np.log10(c): f"{c:.0e}" for c in levels}, fontsize=8)
    if eye["width"] > 0:
        ax.plot(eye["p"], [0, 0], color="#f47230", lw=2)
        ax.plot([eye["pc"]] * 2, eye["v"], color="#f47230", lw=2)
    ax.set_xlabel("Sampling phase offset (UI)")
    ax.set_ylabel("Threshold offset (normalized full scale)")
    ax.set_title(f"Statistical eye: {eye['width']:.3f} UI x {eye['height']:.3f} FS at BER {args.ber:.0e}")
    fig.tight_layout()
    out = os.path.splitext(path)[0] + ".png"
    fig.savefig(out, dpi=200)
    skipped = [f"{c:.0e}" for c in CONTOURS if c <= floor]
    print(f"eye_width={eye['width']:.3f} UI  eye_height={eye['height']:.3f} FS  at BER {args.ber:.0e}"
          + (f"  (contours below the 3/N floor not drawn: {', '.join(skipped)})" if skipped else ""))
    print(f"saved {out}")


if __name__ == "__main__":
    main()
