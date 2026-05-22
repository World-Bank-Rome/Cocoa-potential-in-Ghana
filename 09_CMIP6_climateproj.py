"""
NEX-GDDP-CMIP6 Climate Metrics — Ghana Reference Grid
======================================================
Submits all four SSP × period export tasks to Google Drive in one run.

Metrics (ensemble p10 / median / p90 across models):
  pr_chg_pct       annual precipitation change vs baseline, %
  pr_trend_pct_dec linear precipitation trend within period, %/decade
                   (normalised to model's own baseline mean)
  tmax_chg_c       annual mean Tmax change vs baseline, °C
  tmax_trend_c_dec linear Tmax trend within period, °C/decade

Baseline : 1995–2014 (historical)
Periods  : 2021–2040 near-term  |  2041–2060 mid-term
SSPs     : ssp245  |  ssp585

Output   : four CSVs in Google Drive → GEE_exports/
           nex_gddp_cmip6_{ssp}_{nt|mt}_pr_tmax_ghana_grid.csv

Usage
-----
    pip install earthengine-api
    earthengine authenticate          # first time only
    python nex_gddp_ghana_climate_metrics.py

The script submits all tasks and then polls their status every 60 s.
Press Ctrl+C to stop polling — tasks continue running in GEE.
"""

import sys
import time
from itertools import product

import ee

# ─────────────────────────────────────────────────────────────
# 0. Earth Engine initialisation
# ─────────────────────────────────────────────────────────────
# Change the project string to your own GEE cloud project if needed.
GEE_PROJECT = "ee-emanueleclemente91"

try:
    ee.Initialize(project=GEE_PROJECT)
    print(f"Earth Engine initialised  (project: {GEE_PROJECT})\n")
except Exception as exc:
    print(f"[ERROR] Earth Engine initialisation failed: {exc}")
    print("Run:  earthengine authenticate")
    sys.exit(1)


# ─────────────────────────────────────────────────────────────
# 1. Configuration
# ─────────────────────────────────────────────────────────────
BASE_START = 1995
BASE_END   = 2014

PERIODS = [
    {"tag": "nt", "label": "near_term_2021_2040", "startYear": 2021, "endYear": 2040},
    {"tag": "mt", "label": "mid_term_2041_2060",  "startYear": 2041, "endYear": 2060},
]

SSPS = ["ssp245", "ssp585"]

# NEX native resolution (~0.25° ≈ 27.8 km at the equator).  Do not change.
NEX_SCALE  = 27830
TILE_SCALE = 4         # reduce memory pressure during sampleRegions

POLL_INTERVAL_S  = 60  # seconds between status checks
DRIVE_FOLDER     = "GEE_exports"
GRID_ASSET       = f"projects/{GEE_PROJECT}/assets/ghana_grid_005deg"


# ─────────────────────────────────────────────────────────────
# 2. Load Ghana grid
# ─────────────────────────────────────────────────────────────
# cell_id is cast to integer to ensure consistent type in the CSV.
grid = ee.FeatureCollection(GRID_ASSET).map(
    lambda f: f.set("cell_id", ee.Number(f.get("cell_id")).toInt())
)

grid_geom = grid.geometry()

# Centroids used for extraction — sampleRegions at centroids is sufficient
# given the ~25 km NEX pixel size vs 5.5 km grid cells (no sub-pixel signal).
grid_centroids = grid.map(
    lambda f: ee.Feature(
        f.geometry().centroid(100),
        {"cell_id": ee.Number(f.get("cell_id")).toInt()},
    )
)


# ─────────────────────────────────────────────────────────────
# 3. Load NEX-GDDP-CMIP6
# ─────────────────────────────────────────────────────────────
nex = ee.ImageCollection("NASA/GDDP-CMIP6").filterBounds(grid_geom)

# Projection reference derived once from a real image so it stays correct
# even if the catalog metadata ever changes.
nex_proj = (
    ee.Image(
        nex.filter(ee.Filter.eq("scenario", "historical"))
           .filter(ee.Filter.listContains("system:band_names", "pr"))
           .first()
    )
    .select("pr")
    .projection()
)


# ─────────────────────────────────────────────────────────────
# 4. Utility helpers
# ─────────────────────────────────────────────────────────────
def date_start(year):
    """Jan 1 of *year* as an ee.Date (accepts Python int or ee.Number)."""
    return ee.Date.fromYMD(year, 1, 1)


def date_end_exclusive(year):
    """Jan 1 of *year + 1* — exclusive upper bound for filterDate."""
    return ee.Date.fromYMD(ee.Number(year).add(1), 1, 1)


def list_intersection(a, b):
    """Server-side intersection of two ee.Lists, deduplicated and sorted."""
    return (
        ee.List(a).distinct()
        .filter(ee.Filter.inList("item", ee.List(b).distinct()))
        .sort()
    )


def get_daily_band(model, scenario, start, end, band):
    """Daily images for one model/scenario/window filtered to a single band."""
    return (
        nex.filter(ee.Filter.eq("model", model))
           .filter(ee.Filter.eq("scenario", scenario))
           .filterDate(start, end)
           .filter(ee.Filter.listContains("system:band_names", band))
    )


def pr_to_mm_day(img):
    """Convert precipitation from kg m⁻² s⁻¹ to mm day⁻¹."""
    return (
        img.select("pr").multiply(86400)
        .rename("pr_mm_day").toFloat()
        .copyProperties(img, ["system:time_start"])
    )


def tmax_to_c(img):
    """Convert Tmax from Kelvin to °C."""
    return (
        img.select("tasmax").subtract(273.15)
        .rename("tmax_c").toFloat()
        .copyProperties(img, ["system:time_start"])
    )


# ─────────────────────────────────────────────────────────────
# 5. Model selection
# ─────────────────────────────────────────────────────────────
def model_list_for_run(ssp, period):
    """
    Return models available in both the historical baseline window and the
    chosen SSP future window, with both 'pr' and 'tasmax' bands present.

    Two chained .filter() calls are used instead of ee.Filter.And() to
    avoid the Python reserved-word clash (Python: 'and'; GEE JS: 'and').
    """
    def qualified_models(scenario, start_year, end_year):
        return ee.List(
            nex.filter(ee.Filter.eq("scenario", scenario))
               .filterDate(date_start(start_year), date_end_exclusive(end_year))
               .filter(ee.Filter.listContains("system:band_names", "pr"))
               .filter(ee.Filter.listContains("system:band_names", "tasmax"))
               .aggregate_array("model")
        ).distinct()

    hist_models = qualified_models("historical", BASE_START, BASE_END)
    scen_models = qualified_models(ssp, period["startYear"], period["endYear"])

    return list_intersection(hist_models, scen_models)


# ─────────────────────────────────────────────────────────────
# 6. Annual metric ImageCollections
# ─────────────────────────────────────────────────────────────
# Each IC is built once and passed to BOTH the mean-difference calculation
# and the trend calculation, so data is read only once per model per period.

def annual_precip_ic(model, scenario, start_year, end_year):
    """ImageCollection of annual precipitation totals (mm yr⁻¹)."""

    def make_year(y):
        y = ee.Number(y)
        return (
            get_daily_band(model, scenario, date_start(y), date_end_exclusive(y), "pr")
            .map(pr_to_mm_day)
            .sum()
            .rename("pr_ann_mm")
            .toFloat()
            .set({"year": y, "system:time_start": date_start(y).millis()})
        )

    return ee.ImageCollection.fromImages(
        ee.List.sequence(start_year, end_year).map(make_year)
    )


def annual_tmax_ic(model, scenario, start_year, end_year):
    """ImageCollection of annual mean Tmax (°C)."""

    def make_year(y):
        y = ee.Number(y)
        return (
            get_daily_band(model, scenario, date_start(y), date_end_exclusive(y), "tasmax")
            .map(tmax_to_c)
            .mean()
            .rename("tmax_ann_c")
            .toFloat()
            .set({"year": y, "system:time_start": date_start(y).millis()})
        )

    return ee.ImageCollection.fromImages(
        ee.List.sequence(start_year, end_year).map(make_year)
    )


# ─────────────────────────────────────────────────────────────
# 7. Linear-trend helper (OLS via ee.Reducer.linearFit)
# ─────────────────────────────────────────────────────────────
def trend_per_decade(annual_ic, band_name, ref_year):
    """
    OLS slope of *band_name* across years in *annual_ic*, in units/decade.

    *ref_year* anchors the time axis to t=0 so the intercept is interpretable,
    though only the slope ('scale') is returned.

    Python note: *ref_year* is a plain Python int here.  The lambda captures
    it by reference, but since it does not change after the function is called
    the closure is safe for server-side evaluation.
    """
    def add_time_band(img):
        t = ee.Number(img.get("year")).subtract(ref_year)
        return (
            ee.Image.constant(t).rename("t").toFloat()
            .addBands(img.select(band_name))
        )

    return (
        annual_ic.map(add_time_band)
        .select(["t", band_name])
        .reduce(ee.Reducer.linearFit())
        .select("scale")
        .multiply(10)                       # slope per year → per decade
        .rename(band_name + "_trend_dec")
        .toFloat()
    )


# ─────────────────────────────────────────────────────────────
# 8. Per-model 4-band metric image
# ─────────────────────────────────────────────────────────────
def member_metric_image(model_name, ssp, period):
    """
    Build a 4-band image for one model:
      pr_chg_pct       mean future precip − baseline, %
      pr_trend_pct_dec OLS precip slope within future window, %/decade
      tmax_chg_c       mean future Tmax − baseline, °C
      tmax_trend_c_dec OLS Tmax slope within future window, °C/decade

    *model_name* is a plain Python string (fetched via .getInfo() earlier),
    which is cleaner than passing an ee.String through a Python list.
    """
    model = ee.String(model_name)

    # ── Precipitation ─────────────────────────────────────────────────
    pr_base_ic   = annual_precip_ic(model, "historical", BASE_START, BASE_END)
    pr_future_ic = annual_precip_ic(model, ssp, period["startYear"], period["endYear"])

    # Small epsilon guards against divide-by-zero in arid coastal edge cells.
    pr_base_mean = pr_base_ic.mean().rename("pr_base_mean").max(0.001)

    pr_chg_pct = (
        pr_future_ic.mean()
        .subtract(pr_base_mean)
        .divide(pr_base_mean)
        .multiply(100)
        .rename("pr_chg_pct")
        .toFloat()
    )

    # Raw slope (mm/decade) normalised to baseline mean → %/decade.
    # This makes the trend comparable across cells with different rainfall.
    pr_trend_pct_dec = (
        trend_per_decade(pr_future_ic, "pr_ann_mm", period["startYear"])
        .divide(pr_base_mean)
        .multiply(100)
        .rename("pr_trend_pct_dec")
        .toFloat()
    )

    # ── Temperature ───────────────────────────────────────────────────
    tmax_base_ic   = annual_tmax_ic(model, "historical", BASE_START, BASE_END)
    tmax_future_ic = annual_tmax_ic(model, ssp, period["startYear"], period["endYear"])

    tmax_chg_c = (
        tmax_future_ic.mean()
        .subtract(tmax_base_ic.mean())
        .rename("tmax_chg_c")
        .toFloat()
    )

    tmax_trend_c_dec = (
        trend_per_decade(tmax_future_ic, "tmax_ann_c", period["startYear"])
        .rename("tmax_trend_c_dec")
        .toFloat()
    )

    return (
        ee.Image.cat([pr_chg_pct, pr_trend_pct_dec, tmax_chg_c, tmax_trend_c_dec])
        .set("model", model, "scenario", ssp, "period", period["label"])
    )


# ─────────────────────────────────────────────────────────────
# 9. Ensemble percentiles and export task builder
# ─────────────────────────────────────────────────────────────
def build_and_submit_task(ssp, period):
    """
    For one SSP × period combination:
      1. Fetch the eligible model list (one .getInfo() call).
      2. Build per-model metric images (lazy, server-side).
      3. Compute ensemble p10 / p50 / p90.
      4. Sample at grid centroids.
      5. Submit the export task and return it.

    Why Python loop instead of ee.List.map for the model images:
      member_metric_image() takes three arguments (model, ssp, period).
      ee.List.map() only supports single-argument mapped functions.
      A Python loop produces the same lazy server-side computation graph
      because ee objects are not evaluated until .getInfo() or a task runs.
    """
    tag    = f"{ssp}_{period['tag']}"
    label  = f"{ssp} / {period['label']}"

    # Fetch model names client-side (small, fast — just a list of strings).
    model_names = model_list_for_run(ssp, period).getInfo()
    n_models    = len(model_names)

    print(f"  [{label}]  {n_models} models: {model_names}")

    if n_models == 0:
        print(f"  [WARN] No models found for {label} — skipping.")
        return None, None

    # Build per-model images (lazy computation graph, not evaluated here).
    member_images = [
        member_metric_image(m, ssp, period) for m in model_names
    ]
    member_ic = ee.ImageCollection.fromImages(member_images)

    # Ensemble spread across models.
    pct    = member_ic.reduce(ee.Reducer.percentile([10, 50, 90]))
    prefix = tag

    def rename_pct(raw_band, short):
        """Return three renamed single-band images: p10, median, p90."""
        return [
            pct.select(f"{raw_band}_p10").rename(f"{prefix}_{short}_p10"),
            pct.select(f"{raw_band}_p50").rename(f"{prefix}_{short}_med"),
            pct.select(f"{raw_band}_p90").rename(f"{prefix}_{short}_p90"),
        ]

    out_bands = (
        rename_pct("pr_chg_pct",       "prchg_pct")
        + rename_pct("pr_trend_pct_dec", "prtrend_pctdec")
        + rename_pct("tmax_chg_c",       "tmaxchg_c")
        + rename_pct("tmax_trend_c_dec", "tmaxtrend_cdec")
        + [
            # QA column: how many models contributed to this cell.
            ee.Image.constant(n_models).rename(f"{prefix}_n_models").toFloat()
        ]
    )

    out_image = (
        ee.Image.cat(out_bands)
        .setDefaultProjection(nex_proj)
        .clip(grid_geom)
    )

    # Sample at centroids.  geometries=False strips geometry → smaller CSV.
    sampled = out_image.sampleRegions(
        collection=grid_centroids,
        properties=["cell_id"],
        scale=NEX_SCALE,
        projection=nex_proj,
        geometries=False,
        tileScale=TILE_SCALE,
    )

    # Build the selector list client-side so the export is unambiguous.
    band_names = out_image.bandNames().getInfo()
    selectors  = ["cell_id"] + band_names

    export_name = f"nex_gddp_cmip6_{tag}_pr_tmax_ghana_grid"

    task = ee.batch.Export.table.toDrive(
        collection=sampled,
        description=export_name,
        folder=DRIVE_FOLDER,
        fileNamePrefix=export_name,
        fileFormat="CSV",
        selectors=selectors,
    )
    task.start()

    print(f"  ✓  Task submitted: {export_name}")
    print(f"     Columns ({len(selectors)}): {selectors}\n")

    return task, export_name


# ─────────────────────────────────────────────────────────────
# 10. Submit all four tasks
# ─────────────────────────────────────────────────────────────
print("=" * 60)
print("  Submitting all 4 SSP × period export tasks")
print("=" * 60 + "\n")

submitted = []  # list of (task, export_name) pairs

for ssp, period in product(SSPS, PERIODS):
    task, name = build_and_submit_task(ssp, period)
    if task is not None:
        submitted.append((task, name))

if not submitted:
    print("[ERROR] No tasks were submitted.  Check model availability and asset path.")
    sys.exit(1)

print(f"\n{len(submitted)} / 4 tasks submitted successfully.")
print(f"Files will appear in Google Drive → {DRIVE_FOLDER}/\n")


# ─────────────────────────────────────────────────────────────
# 11. Monitor task status
# ─────────────────────────────────────────────────────────────
TERMINAL = {"COMPLETED", "FAILED", "CANCELLED"}

print("=" * 60)
print("  Monitoring task progress")
print("  (Ctrl+C to stop polling — tasks continue in GEE)")
print("=" * 60 + "\n")

try:
    while True:
        timestamp  = time.strftime("%H:%M:%S")
        all_done   = True
        status_lines = []

        for task, name in submitted:
            status    = task.status()
            state     = status["state"]
            short     = name.replace("nex_gddp_cmip6_", "").replace("_ghana_grid", "")
            indicator = {"COMPLETED": "✓", "FAILED": "✗", "CANCELLED": "–"}.get(state, "…")

            line = f"  {indicator}  {short:<35} {state}"
            if state == "RUNNING":
                progress = status.get("progress", 0.0)
                line += f"  ({progress:5.1%})"
            elif state == "FAILED":
                line += f"\n       ↳ {status.get('error_message', 'unknown error')}"
            status_lines.append(line)

            if state not in TERMINAL:
                all_done = False

        print(f"[{timestamp}]")
        print("\n".join(status_lines))

        if all_done:
            n_ok   = sum(1 for t, _ in submitted if t.status()["state"] == "COMPLETED")
            n_fail = len(submitted) - n_ok
            print(f"\n{'─' * 60}")
            print(f"  All tasks finished.  Completed: {n_ok}  Failed: {n_fail}")
            if n_fail:
                print("  Check GEE Tasks panel for error details.")
            print(f"  Results in Google Drive → {DRIVE_FOLDER}/")
            break

        print(f"  (next check in {POLL_INTERVAL_S}s — Ctrl+C to stop monitoring)\n")
        time.sleep(POLL_INTERVAL_S)

except KeyboardInterrupt:
    print("\n\nMonitoring stopped.")
    print("Tasks are still running in Google Earth Engine.")
    print(f"Track them at: https://code.earthengine.google.com/tasks")
    for _, name in submitted:
        print(f"  • {name}")