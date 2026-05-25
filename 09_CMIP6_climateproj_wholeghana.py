"""
NEX-GDDP-CMIP6 Climate Summary — Ghana (Simplified)
====================================================
Ghana-wide national mean. 5 curated models. No grid, no OLS trends.

Metrics (ensemble p10 / median / p90 across 5 models):
  Precip change    %  vs 1995–2014 baseline
  Tmax change      °C vs 1995–2014 baseline

Scenarios: SSP2-4.5 and SSP5-8.5 × near-term (2021–2040) and mid-term (2041–2060)

Output: printed table + one small CSV exported to Google Drive

Estimated runtime: 15–25 minutes  (4 sequential GEE compute calls,
                   each ~3–6 min depending on GEE queue load)
vs original      : 2–6 hours + grid asset required
ECU savings      : ~95%  (no grid sampling, no OLS, 5 models instead of 20+)

Usage
-----
    pip install earthengine-api
    earthengine authenticate   # first time only
    python nex_gddp_ghana_simple.py
"""

import sys
import time
import csv
import io
import ee

# ── Earth Engine init ─────────────────────────────────────────────────────────
GEE_PROJECT = "ee-emanueleclemente91"  # ← change if needed

try:
    ee.Initialize(project=GEE_PROJECT)
    print(f"✓ Earth Engine initialised  (project: {GEE_PROJECT})\n")
except Exception as exc:
    sys.exit(f"[ERROR] {exc}\nRun:  earthengine authenticate")

# ── Configuration ─────────────────────────────────────────────────────────────
BASE_START, BASE_END = 1995, 2014

SCENARIOS = [
    {"ssp": "ssp245", "label": "SSP2-4.5 (moderate)"},
    {"ssp": "ssp585", "label": "SSP5-8.5 (high-end) "},
]

PERIODS = [
    {"tag": "nt", "label": "Near-term 2021–2040", "start": 2021, "end": 2040},
    {"tag": "mt", "label": "Mid-term  2041–2060", "start": 2041, "end": 2060},
]

# 5 diverse, well-validated CMIP6 models available in NEX-GDDP.
# Covers a range of climate sensitivities without blowing the ECU budget.
MODELS = ["ACCESS-CM2", "GFDL-ESM4", "MPI-ESM1-2-HR", "IPSL-CM6A-LR", "UKESM1-0-LL"]

SCALE        = 27830         # NEX native ~0.25° resolution
DRIVE_FOLDER = "GEE_exports"

# ── Ghana boundary — no custom asset required ─────────────────────────────────
ghana = (
    ee.FeatureCollection("FAO/GAUL/2015/level0")
    .filter(ee.Filter.eq("ADM0_NAME", "Ghana"))
    .geometry()
)

nex = ee.ImageCollection("NASA/GDDP-CMIP6").filterBounds(ghana)

print(f"Models  : {', '.join(MODELS)}")
print(f"Baseline: {BASE_START}–{BASE_END}\n")


# ── Helper: temporal mean of one band ────────────────────────────────────────
def period_mean(model, scenario, start_yr, end_yr, band):
    """
    Lazy mean image of *band* across every daily image in the date window.
    For precipitation (kg m⁻² s⁻¹) a mean rate is fine — units cancel in
    the %-change calculation.  For tasmax (K) the mean is the relevant
    climatological average.
    """
    return (
        nex.filter(ee.Filter.eq("model", model))
           .filter(ee.Filter.eq("scenario", scenario))
           .filterDate(f"{start_yr}-01-01", f"{end_yr + 1}-01-01")
           .filter(ee.Filter.listContains("system:band_names", band))
           .select(band)
           .mean()
    )


# ── Build ensemble change image for one SSP × period ─────────────────────────
def ensemble_image(ssp, start_yr, end_yr):
    """
    Returns a 6-band image summarising the model ensemble spread:
      pr_p10 / pr_med / pr_p90   precipitation change, %
      tx_p10 / tx_med / tx_p90   mean Tmax change, °C
    """
    pr_imgs, tx_imgs = [], []

    for m in MODELS:
        # Precipitation % change (mean rate change; units cancel in ratio)
        pr_base = period_mean(m, "historical", BASE_START, BASE_END, "pr")
        pr_fut  = period_mean(m, ssp, start_yr, end_yr, "pr")
        pr_imgs.append(
            pr_fut.subtract(pr_base)
                  .divide(pr_base.max(1e-9))  # guard against divide-by-zero
                  .multiply(100)
        )

        # Tmax absolute change (K − K = °C)
        tx_base = period_mean(m, "historical", BASE_START, BASE_END, "tasmax")
        tx_fut  = period_mean(m, ssp, start_yr, end_yr, "tasmax")
        tx_imgs.append(tx_fut.subtract(tx_base))

    pr_pct = ee.ImageCollection(pr_imgs).reduce(ee.Reducer.percentile([10, 50, 90]))
    tx_pct = ee.ImageCollection(tx_imgs).reduce(ee.Reducer.percentile([10, 50, 90]))

    return ee.Image.cat([
        pr_pct.rename(["pr_p10", "pr_med", "pr_p90"]),
        tx_pct.rename(["tx_p10", "tx_med", "tx_p90"]),
    ])


# ── Run all 4 combinations ────────────────────────────────────────────────────
rows = []   # collected for CSV export
t0   = time.time()

print("Computing… (one GEE call per scenario×period, ~3–6 min each)\n")

DIV  = "─" * 88
HDR  = f"{'Scenario':<24} {'Period':<22} {'Precip chg %':>18} {'Tmax chg °C':>20}"
SUB  = f"{'':46} {'p10 / med / p90':>18} {'p10 / med / p90':>20}"

print(DIV)
print(HDR)
print(SUB)
print(DIV)

for sc in SCENARIOS:
    ssp = sc["ssp"]
    for period in PERIODS:
        t1  = time.time()
        img = ensemble_image(ssp, period["start"], period["end"])

        # Single reduceRegion call → one network round-trip per scenario×period
        vals = (
            img.reduceRegion(
                reducer   = ee.Reducer.mean(),
                geometry  = ghana,
                scale     = SCALE,
                maxPixels = 1e8,
            )
            .getInfo()
        )

        def v(key):
            x = vals.get(key)
            return f"{x:+.2f}" if x is not None else " N/A "

        pr_str = f"{v('pr_p10')} / {v('pr_med')} / {v('pr_p90')}"
        tx_str = f"{v('tx_p10')} / {v('tx_med')} / {v('tx_p90')}"

        elapsed = time.time() - t1
        print(f"{sc['label']:<24} {period['label']:<22} {pr_str:>18} {tx_str:>20}  "
              f"[{elapsed:.0f}s]")

        rows.append({
            "ssp"      : ssp,
            "period"   : period["label"].strip(),
            "pr_p10_pct": vals.get("pr_p10"),
            "pr_med_pct": vals.get("pr_med"),
            "pr_p90_pct": vals.get("pr_p90"),
            "tx_p10_c" : vals.get("tx_p10"),
            "tx_med_c" : vals.get("tx_med"),
            "tx_p90_c" : vals.get("tx_p90"),
        })

print(DIV)
print(f"\nDone in {(time.time() - t0)/60:.1f} min")
print(f"Baseline {BASE_START}–{BASE_END} | Models: {', '.join(MODELS)}")
print("p10/med/p90 = model spread (n=5)")


# ── Optional: export summary CSV to Google Drive ──────────────────────────────
# Writes the same 4-row table as a FeatureCollection → CSV.
# Comment this block out if you don't want a Drive export.

features = []
for r in rows:
    props = {k: (v if v is not None else -9999) for k, v in r.items()}
    features.append(ee.Feature(None, props))

fc = ee.FeatureCollection(features)

task = ee.batch.Export.table.toDrive(
    collection     = fc,
    description    = "nex_gddp_cmip6_ghana_summary",
    folder         = DRIVE_FOLDER,
    fileNamePrefix = "nex_gddp_cmip6_ghana_summary",
    fileFormat     = "CSV",
    selectors      = list(rows[0].keys()),
)
task.start()
print(f"\n✓ Summary CSV export submitted → Google Drive / {DRIVE_FOLDER}/")
print( "  Track at: https://code.earthengine.google.com/tasks")