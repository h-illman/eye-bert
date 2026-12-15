import os
import sys

import numpy as np
import pytest
from scipy.optimize import brentq
from scipy.special import ndtr

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, "..", "python"))
sys.path.insert(0, os.path.join(HERE, "..", "analysis"))
import sweep
from bert_ctrl import BertCtrl
from jitter import fit_bathtub
from sim_backend import SimMem, ber_model

# Tolerances the fit is held to (worst seen over 15-30 seeds: 0.3% RJ, 0.0003 UI DJ and width)
RJ_TOL = 0.02      # relative
DJ_TOL = 0.003     # UI
EW_TOL = 0.005     # UI, eye width at 1e-12


def dual_dirac(t, rj, dj, off=0.0, rho=0.5):
    """Textbook dual-Dirac bathtub: Gaussian RJ on two half-weight Diracs at each crossing."""
    t = np.asarray(t, float) + off
    tail = lambda d: 0.5 * (ndtr(-(d - dj / 2) / rj) + ndtr(-(d + dj / 2) / rj))
    return np.minimum(rho * (tail(t + 0.5) + tail(0.5 - t)), 0.5)


def true_width(f, target=1e-12):
    g = lambda p: np.log10(max(f(p), 1e-300)) - np.log10(target)
    c = 0.0
    return brentq(g, c, 0.6) - brentq(g, -0.6, c)


GRID = np.arange(-77, 78) / 128


def test_exact_analytic_recovery():
    rj, dj, off = 0.02, 0.10, 0.03
    n = np.full(GRID.size, 1e15)
    fit = fit_bathtub(GRID, n, dual_dirac(GRID, rj, dj, off) * n)
    assert fit["rj"] == pytest.approx(rj, rel=0.005)
    assert fit["dj"] == pytest.approx(dj, abs=1e-3)
    assert fit["eye_width"] == pytest.approx(true_width(lambda p: dual_dirac(p, rj, dj, off)), abs=2e-3)
    assert fit["mu_l"] == pytest.approx(-0.5 + dj / 2 - off, abs=1e-3)


@pytest.mark.parametrize("seed", [0, 1, 2])
@pytest.mark.parametrize("rj,dj", [(0.012, 0.05), (0.025, 0.20)])
def test_noisy_analytic_recovery(seed, rj, dj):
    rng = np.random.default_rng(seed)
    n = np.full(GRID.size, 10 ** 9, dtype=np.int64)
    k = rng.binomial(n, dual_dirac(GRID, rj, dj, -0.01))
    fit = fit_bathtub(GRID, n, k)
    assert fit["rj"] == pytest.approx(rj, rel=RJ_TOL)
    assert fit["dj"] == pytest.approx(dj, abs=DJ_TOL)
    assert fit["eye_width"] == pytest.approx(true_width(lambda p: dual_dirac(p, rj, dj, -0.01)), abs=EW_TOL)


def test_rho_normalisation_matters():
    # rho_eff = rho/2 is the unbiased choice for the dual-Dirac model; rho_eff = 0.5 inflates RJ by ~3%
    rj, dj = 0.016, 0.06
    n = np.full(GRID.size, 1e15)
    k = dual_dirac(GRID, rj, dj) * n
    assert fit_bathtub(GRID, n, k)["rj"] == pytest.approx(rj, rel=0.002)
    assert fit_bathtub(GRID, n, k, rho=1.0)["rj"] > 1.02 * rj


def test_sparse_data_is_flagged():
    coarse = np.arange(-9, 10) / 16
    n = np.full(coarse.size, 10 ** 9, dtype=np.int64)
    with pytest.raises(ValueError, match="need >= 3"):
        fit_bathtub(coarse, n, np.random.default_rng(0).binomial(n, dual_dirac(coarse, 0.01, 0.05)))
    mid = np.arange(-38, 39) / 64
    k = np.random.default_rng(0).binomial(10 ** 9, dual_dirac(mid, 0.02, 0.05))
    fit = fit_bathtub(mid, np.full(mid.size, 10 ** 9), k)
    assert any("only" in w for w in fit["warnings"])


# operating points whose amplitude-noise floor is far below 1e-12 (see sim_backend: the v=0
# dual-Dirac extrapolation cannot see a vertical-noise floor that sits under the measurement floor)
@pytest.mark.parametrize("swing,ctle,seed", [(24, 12, 7), (20, 8, 3), (31, 4, 11)])
def test_sim_bathtub_recovers_model_jitter(swing, ctle, seed):
    sim = SimMem(seed=seed)
    c = BertCtrl(backend=sim)
    c.field_write("bert_en", 1)
    c.set_tx_cfg(swing)
    c.set_rx_cfg(ctle, 4)
    r = sweep.sweep_bathtub(c, 1e9)
    fit = fit_bathtub(r["phase_ui"], r["bits"], r["errs"])
    tr = sim.truth()
    assert fit["rj"] == pytest.approx(tr["rj"], rel=RJ_TOL)
    assert fit["dj"] == pytest.approx(tr["dj"], abs=DJ_TOL)
    assert fit["eye_width"] == pytest.approx(true_width(lambda p: ber_model(tr, p, 0.0)), abs=EW_TOL)
    assert not [w for w in fit["warnings"] if "chi2" in w]


def test_floor_is_excluded_and_flagged():
    # swing 12: the amplitude-noise floor (~1.5e-9 at the centre) sits above 1e-12
    sim = SimMem(seed=3)
    c = BertCtrl(backend=sim)
    c.field_write("bert_en", 1)
    r = sweep.sweep_bathtub(c, 1e10)
    fit = fit_bathtub(r["phase_ui"], r["bits"], r["errs"])
    assert fit["rj"] == pytest.approx(sim.truth()["rj"], rel=RJ_TOL)
    assert fit["dj"] == pytest.approx(sim.truth()["dj"], abs=DJ_TOL)
    assert any("non-jitter floor" in w for w in fit["warnings"])
