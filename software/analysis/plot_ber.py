"""BER vs a link setting (TX swing waterfall, CTLE bathtub). Zero-error points are 95% upper bounds."""
import glob
import os
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from scipy.stats import chi2

RESULTS_DIR = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "results"))
MODES = ("ber_swing", "ber_ctle")
XLABEL = {"tx_swing": "TX swing (PMA setting)", "ctle_gain": "CTLE gain (PMA setting)"}


def latest(mode):
    files = sorted(glob.glob(os.path.join(RESULTS_DIR, f"{mode}_*.npz")))
    return files[-1] if files else None


def plot(path):
    d = np.load(path)
    mode = str(d["mode"])
    if mode not in MODES:
        sys.exit(f"{path} is mode={mode}, not a BER-vs-setting sweep")
    x, n, k = d["param"], d["bits"].astype(float), d["errs"].astype(float)
    hit, zero = (n > 0) & (k > 0), (n > 0) & (k == 0)
    ber = np.where(hit, k / np.maximum(n, 1), np.nan)
    lo = chi2.ppf(0.025, 2 * k[hit]) / 2 / n[hit]        # exact Poisson 95% interval
    hi = chi2.ppf(0.975, 2 * k[hit] + 2) / 2 / n[hit]
    ub = 3 / n[zero]

    fig, ax = plt.subplots(figsize=(7, 4.6))
    ax.semilogy(x, ber, "-", color="#257de0", lw=1.5, alpha=0.5)
    ax.errorbar(x[hit], ber[hit], yerr=[ber[hit] - lo, hi - ber[hit]], fmt="o", ms=5, color="#257de0",
                elinewidth=1, capsize=0, label="measured (95% CI)")
    if zero.any():
        ax.errorbar(x[zero], ub, yerr=0.6 * ub, uplims=True, fmt="v", ms=5, color="#666666",
                    label="0 errors: 95% upper bound 3/N")
    floor = np.nanmin(np.r_[lo, ub]) if (hit.any() or zero.any()) else 1e-12
    ax.set_ylim(min(floor / 5, 1e-3), 1)
    ax.set_xlabel(XLABEL.get(str(d["param_name"]), str(d["param_name"])))
    ax.set_ylabel("Bit error rate")
    ax.set_title(f"BER vs {d['param_name']}  ({np.median(n):.1e} bits/point)")
    ax.spines[["top", "right"]].set_visible(False)
    ax.grid(axis="y", alpha=0.3)
    ax.legend(frameon=False, fontsize=9)
    fig.tight_layout()
    out = os.path.splitext(path)[0] + ".png"
    fig.savefig(out, dpi=200)
    name = f"{os.path.basename(path)}: {d['param_name']}"
    if zero.any():
        print(f"{name} = {x[zero].tolist()}: 0 errors (BER < {ub.max():.1e}, 95% CL)")
    if hit.any():
        print(f"{name} = {x[np.nanargmin(ber)]}: lowest nonzero BER {np.nanmin(ber):.2e}")
    print(f"saved {out}")


def main():
    paths = sys.argv[1:] or [p for p in map(latest, MODES) if p]
    if not paths:
        sys.exit(f"no {' / '.join(MODES)} results in {RESULTS_DIR}")
    for p in paths:
        plot(p)


if __name__ == "__main__":
    main()
