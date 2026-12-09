"""
Recover the entropy weights behind the stored cocoa TOPSIS scores.

The original weights file (Output/topsis_outputs/ghana_cocoa_entropy_weights.dta)
is empty. This script rebuilds the weights from the normalised criteria kept in
ghana_cocoa_value_chain_topsis_full.dta and checks that they reproduce the
stored block scores.

Specification recovered from the stored data:
  - Sample: eligible cells (protected-area share < 0.25, GAEZ suitability
    index 2011-2040 >= 0.25 on a 0-1 scale, drought and soil data present).
  - Each block: Shannon entropy weights on the 0-1 criteria, then TOPSIS with
    ideal and anti-ideal points taken over eligible cells (no extra
    normalisation).
  - Composites are linear: balanced = 0.5 prod + 0.5 vc,
    production-led = 0.65 prod + 0.35 vc, value-chain-led = 0.35 prod + 0.65 vc.
    The labour block is computed but carries no weight in any composite.

Output: Output/topsis_outputs/ghana_cocoa_entropy_weights_recomputed.csv
Needs: pandas, numpy.
"""
from pathlib import Path

import numpy as np
import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
TOPSIS = ROOT / "Output" / "topsis_outputs"
OUT = TOPSIS / "ghana_cocoa_entropy_weights_recomputed.csv"

BLOCKS = {
    "prod_score": ["n_gsi1140", "n_gsi4170", "n_underuse", "n_temp", "n_drought", "n_soil"],
    "labor_score": ["n_work", "n_youth", "n_popdens"],
    "vc_score": ["n_cocoa23", "n_road_core", "n_road_all", "n_mktdens", "n_mktdist",
                 "n_ntl", "n_bheight", "n_urca"],
}
COMPOSITES = {"cocoa_vc_exp_score": 0.5, "prod_led_score": 0.65, "vc_led_score": 0.35}  # weight on prod
TOL = 0.005  # stored inputs are Stata floats, so exact equality is not expected


def entropy_weights(x):
    """Shannon entropy weights for a cells x criteria array of non-negative values."""
    p = x / x.sum(axis=0)
    plogp = np.where(p > 0, p * np.log(np.where(p > 0, p, 1)), 0)
    entropy = -plogp.sum(axis=0) / np.log(len(x))
    divergence = 1 - entropy
    return entropy, divergence / divergence.sum()


def topsis(x, w):
    v = x * w
    d_best = np.sqrt(((v - v.max(axis=0)) ** 2).sum(axis=1))
    d_worst = np.sqrt(((v - v.min(axis=0)) ** 2).sum(axis=1))
    return d_worst / (d_best + d_worst)


def main():
    cols = ["cell_id", "eligible"] + sorted({c for v in BLOCKS.values() for c in v}) + list(BLOCKS) + list(COMPOSITES)
    d = pd.read_stata(TOPSIS / "ghana_cocoa_value_chain_topsis_full.dta", columns=cols, convert_categoricals=False)
    d = d[d.eligible == 1]

    rows, scores = [], {}
    for block, crit in BLOCKS.items():
        sub = d[crit].dropna()
        x = sub.clip(lower=0).to_numpy(float)
        entropy, w = entropy_weights(x)
        s = pd.Series(topsis(x, w), index=sub.index)
        gap = (s - d.loc[sub.index, block]).abs().max()
        assert gap < TOL, f"{block}: recomputed scores differ from stored by {gap:.4f}"
        scores[block] = s
        corr = sub.corr().abs().to_numpy()
        np.fill_diagonal(corr, np.nan)
        for c, e, wt, r in zip(crit, entropy, w, np.nanmean(corr, axis=0)):
            rows.append({"block": block, "criterion": c, "entropy": e, "weight": wt,
                         "mean_abs_corr_in_block": r, "n_cells": len(sub), "max_abs_gap_vs_stored": gap})

    for comp, wp in COMPOSITES.items():
        s = wp * scores["prod_score"] + (1 - wp) * scores["vc_score"]
        gap = (s - d.loc[s.index, comp]).abs().max()
        assert gap < TOL, f"{comp}: differs from stored by {gap:.4f}"
        print(f"{comp}: {wp:.2f} x prod + {1 - wp:.2f} x vc, max gap {gap:.4f}")

    out = pd.DataFrame(rows)
    out.to_csv(OUT, index=False)
    print(out[["block", "criterion", "weight", "max_abs_gap_vs_stored"]].round(4).to_string(index=False))
    print(f"Wrote {OUT}")


if __name__ == "__main__":
    main()
