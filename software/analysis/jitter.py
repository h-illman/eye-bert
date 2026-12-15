"""Dual-Dirac jitter decomposition of a bathtub scan: RJ, DJ, TJ and eye width at 1e-12.

In the tail of each edge BER(t) = rho_eff * Qf(|t - mu| / sigma), where rho_eff = rho / 2:
rho is the transition density (0.5 for PRBS) and each of the two Diracs carries half of the
transitions. Q = sqrt(2) * erfcinv(2 BER / rho_eff) turns the tails into straight lines; a
weighted fit over ber_max > BER > counting floor gives sigma = 1/|slope| and mu = (Q = 0).
Points within 10x of a measured floor inside the eye (amplitude noise, crosstalk) are left out
of the fit and the floor is reported: a jitter extrapolation cannot see such a floor.
DJ = 1 UI - (mu_R - mu_L), TJ(BER) = DJ + Q(BER) (sigma_L + sigma_R), eye width = 1 - TJ.
"""
import argparse
import glob
import json
import os
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from scipy.special import erfcinv, ndtr

RESULTS_DIR = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "results"))
MJSQ_2Q = 14.069   # 2 Q(1e-12) at rho_eff = 1, the conservative convention in FC-MJSQ


def latest(mode):
    files = sorted(glob.glob(os.path.join(RESULTS_DIR, f"{mode}_*.npz")))
    return files[-1] if files else sys.exit(f"no {mode}_*.npz in {RESULTS_DIR}")


def q_of_ber(ber, rho_eff):
    return np.sqrt(2) * erfcinv(2 * np.asarray(ber, float) / rho_eff)


def centre_index(ber):
    lo = np.flatnonzero(ber == np.nanmin(ber))
    runs = np.split(lo, np.flatnonzero(np.diff(lo) > 1) + 1)
    run = max(runs, key=len)
    return int(run[len(run) // 2])


def fit_edge(t, k, n, rho_eff):
    q = q_of_ber(k / n, rho_eff)
    sq = ndtr(-q) / (np.exp(-q * q / 2) / np.sqrt(2 * np.pi)) / np.sqrt(k)   # Poisson -> Q error
    (b, a), cov = np.polyfit(t, q, 1, w=1 / sq, cov="unscaled")
    chi2 = float(np.sum(((q - (a + b * t)) / sq) ** 2))

    def at(qv):   # phase where the fitted line reaches qv, with its 1-sigma error
        g = np.array([-(qv - a) / b ** 2, -1 / b])
        return (qv - a) / b, float(np.sqrt(g @ cov @ g))

    return {"slope": b, "icpt": a, "sigma": 1 / abs(b), "sigma_err": float(np.sqrt(cov[0, 0])) / b ** 2,
            "at": at, "chi2_dof": chi2 / (len(t) - 2) if len(t) > 2 else np.nan, "n": len(t),
            "ber_min": float((k / n).min()), "t": t, "ber": k / n, "q": q}


def fit_bathtub(phase_ui, bits, errs, rho=0.5, ber_max=1e-3, min_errs=10, target=1e-12):
    t, n, k = (np.asarray(x, float) for x in (phase_ui, bits, errs))
    with np.errstate(invalid="ignore", divide="ignore"):
        ber = np.where(n > 0, k / n, np.nan)
    rho_eff = rho / 2
    c = centre_index(ber)
    out, warn = {"rho_eff": rho_eff, "target": target, "centre": t[c]}, []
    bound = []
    for step in (-1, 1):   # first point outward from the centre at or above ber_max
        i = c
        while 0 <= i + step < len(t) and not ber[i + step] >= ber_max:
            i += step
        bound.append(i + step)
    lo_t = t[max(bound[0], 0)]
    hi_t = t[min(bound[1], len(t) - 1)]
    mid = (np.abs(t - t[c]) < (hi_t - lo_t) / 4) & (n > 0)
    floor = float(np.median(ber[mid])) if mid.any() else 0.0   # non-jitter floor, 0 for a clean eye
    out["floor"] = floor
    for side in ("left", "right"):
        s = (t < t[c]) if side == "left" else (t > t[c])
        s &= (t > lo_t) & (t < hi_t) & (n > 0) & (k >= min_errs) & (ber < rho_eff) & (ber > 10 * floor)
        idx = np.flatnonzero(s)
        if len(idx) < 3:
            raise ValueError(f"{side} edge: {len(idx)} points with {ber_max:g} > BER > 10 x floor and >= "
                             f"{min_errs} errors; need >= 3 (scan finer or measure more bits per point)")
        if len(idx) < 5:
            warn.append(f"{side} edge: only {len(idx)} points in the fit region, extrapolation is fragile")
        e = fit_edge(t[idx], k[idx], n[idx], rho_eff)
        if (e["slope"] > 0) != (side == "left"):
            raise ValueError(f"{side} edge: BER does not fall towards the eye centre, not a jitter tail")
        if e["chi2_dof"] > 3:
            warn.append(f"{side} edge: chi2/dof = {e['chi2_dof']:.1f}, tail not Gaussian over the fit region")
        out[side] = e
    L, R = out["left"], out["right"]
    qt = float(q_of_ber(target, rho_eff))
    (mu_l, mu_l_e), (mu_r, mu_r_e) = L["at"](0), R["at"](0)
    (x_l, x_l_e), (x_r, x_r_e) = L["at"](qt), R["at"](qt)
    inner = (t > L["t"].max()) & (t < R["t"].min()) & (n > 0)
    expect = model(t[inner], {"rho_eff": rho_eff, "left": L, "right": R, "mu_l": mu_l, "mu_r": mu_r}) * n[inner]
    hot = (k[inner] >= 3) & (k[inner] > 3 * expect + 3)
    if hot.any():
        warn.append(f"errors inside the eye well above the dual-Dirac tails (BER up to {(k / n)[inner][hot].max():.1e}): "
                    "a non-jitter floor (amplitude noise, crosstalk) the extrapolation cannot see; "
                    f"TJ and eye width at {target:g} are optimistic")
    decades = np.log10(min(L["ber_min"], R["ber_min"]) / target)
    if decades > 6:
        warn.append(f"extrapolating {decades:.1f} decades below the lowest fitted point")
    out.update(mu_l=mu_l, mu_r=mu_r, x_l=x_l, x_r=x_r, q_target=qt, decades=decades, warnings=warn,
               rj=(L["sigma"] + R["sigma"]) / 2, rj_err=np.hypot(L["sigma_err"], R["sigma_err"]) / 2,
               dj=1 - (mu_r - mu_l), dj_err=np.hypot(mu_l_e, mu_r_e),
               eye_width=x_r - x_l, tj=1 - (x_r - x_l), tj_err=np.hypot(x_l_e, x_r_e))
    return out


def model(t, fit):
    L, R = fit["left"], fit["right"]
    return fit["rho_eff"] * (ndtr(-(t - fit["mu_l"]) / L["sigma"]) + ndtr(-(fit["mu_r"] - t) / R["sigma"]))


def plot(path, d, fit):
    t, n, k = d["phase_ui"], d["bits"], d["errs"]
    ok = n > 0
    hit, zero = ok & (k > 0), ok & (k == 0)
    fig, (ax, aq) = plt.subplots(1, 2, figsize=(11, 4.6))
    for e, lo, hi in ((fit["left"], fit["mu_l"], fit["x_l"]), (fit["right"], fit["x_r"], fit["mu_r"])):
        tt = np.linspace(lo, hi, 200)   # each tail from its Dirac (Q = 0) down to the target BER
        ax.semilogy(tt, model(tt, fit), color="#f47230", lw=2, label="dual-Dirac fit" if lo == fit["mu_l"] else None)
    ax.semilogy(t[hit], k[hit] / n[hit], "o", ms=5, mfc="none", color="#257de0", label="measured")
    ax.semilogy(np.r_[fit["left"]["t"], fit["right"]["t"]], np.r_[fit["left"]["ber"], fit["right"]["ber"]],
                "o", ms=5, color="#257de0", label="fit region")
    if zero.any():
        ub = 3 / n[zero]
        ax.errorbar(t[zero], ub, yerr=0.6 * ub, uplims=True, fmt="none", ecolor="#666666",
                    label="0 errors (95% bound)")
    tgt = fit["target"]
    x_l, x_r = fit["x_l"], fit["x_r"]
    ax.annotate("", (x_l, tgt), (x_r, tgt), arrowprops={"arrowstyle": "<->", "color": "#191919"})
    ax.text((x_l + x_r) / 2, tgt * 4, f"{fit['eye_width']:.3f} UI @ {tgt:.0e}", ha="center", color="#191919")
    ax.set_ylim(tgt / 10, 1)
    ax.set_xlabel("Sampling phase offset (UI)")
    ax.set_ylabel("Bit error rate")
    ax.set_title("Bathtub")
    ax.legend(loc="upper center", fontsize=9, frameon=False)
    for e in (fit["left"], fit["right"]):
        aq.plot(e["t"], e["q"], "o", color="#257de0", ms=5)
        ql = np.array([0, fit["q_target"]])
        aq.plot((ql - e["icpt"]) / e["slope"], ql, color="#f47230", lw=2)
    aq.axhline(fit["q_target"], color="#666666", lw=1, ls="--")
    aq.text(fit["centre"], fit["q_target"] + 0.15, f"Q({tgt:.0e}) = {fit['q_target']:.2f}", ha="center",
            color="#666666")
    aq.set_ylim(0, fit["q_target"] + 1)
    aq.set_xlabel("Sampling phase offset (UI)")
    aq.set_ylabel(f"Q  (rho_eff = {fit['rho_eff']:g})")
    aq.set_title(f"Q-scale: RJ {fit['rj']:.4f} UI rms, DJ {fit['dj']:.3f} UI, TJ {fit['tj']:.3f} UI")
    for a in (ax, aq):
        a.spines[["top", "right"]].set_visible(False)
        a.grid(alpha=0.3)
    fig.tight_layout()
    out = os.path.splitext(path)[0] + "_jitter.png"
    fig.savefig(out, dpi=200)
    return out


def main():
    ap = argparse.ArgumentParser(description="Dual-Dirac RJ/DJ/TJ from a bathtub scan")
    ap.add_argument("path", nargs="?", help="bathtub_*.npz (default: newest in results/)")
    ap.add_argument("--rho", type=float, default=0.5, help="transition density (0.5 for PRBS)")
    ap.add_argument("--ber-max", type=float, default=1e-3, help="upper BER of the fit region")
    ap.add_argument("--min-errs", type=int, default=10, help="fewest errors for a point to be fitted")
    ap.add_argument("--target", type=float, default=1e-12)
    args = ap.parse_args()
    path = args.path or latest("bathtub")
    d = dict(np.load(path))
    if str(d["mode"]) != "bathtub":
        sys.exit(f"{path} is mode={d['mode']}, not a bathtub")
    fit = fit_bathtub(d["phase_ui"], d["bits"], d["errs"], args.rho, args.ber_max, args.min_errs, args.target)
    L, R, tg = fit["left"], fit["right"], f"{args.target:.0e}"
    print(f"{os.path.basename(path)}: {len(d['phase_ui'])} points, {np.median(d['bits']):.1e} bits/point")
    print(f"  fit points       left {L['n']} (to {L['ber_min']:.1e}), right {R['n']} (to {R['ber_min']:.1e}), "
          f"chi2/dof {L['chi2_dof']:.2f} / {R['chi2_dof']:.2f}")
    print(f"  RJ               {fit['rj']:.4f} ± {fit['rj_err']:.1g} UI rms "
          f"(left {L['sigma']:.4f}, right {R['sigma']:.4f})")
    print(f"  DJ(dd)           {fit['dj']:.4f} ± {fit['dj_err']:.1g} UI")
    print(f"  TJ({tg})        {fit['tj']:.4f} ± {fit['tj_err']:.1g} UI  (DJ + {2 * fit['q_target']:.2f} RJ)")
    print(f"  eye width({tg}) {fit['eye_width']:.4f} UI, extrapolated {fit['decades']:.1f} decades")
    if args.target == 1e-12:
        print(f"  [FC-MJSQ convention, DJ + {MJSQ_2Q} RJ: TJ {fit['dj'] + MJSQ_2Q * fit['rj']:.4f} UI]")
    if "sim_truth" in d:
        tr = json.loads(str(d["sim_truth"]))
        print(f"  sim model truth: RJ {tr['rj']:.4f} UI rms, DJ {tr['dj']:.4f} UI")
    for w in fit["warnings"]:
        print(f"WARNING: {w}")
    print(f"saved {plot(path, d, fit)}")


if __name__ == "__main__":
    main()
