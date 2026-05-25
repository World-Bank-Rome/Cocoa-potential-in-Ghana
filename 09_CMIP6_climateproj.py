"""
NEX-GDDP-CMIP6 Climate Change Median Extraction — Ghana Grid
============================================================

Grid-cell output with fixed compact integer cell_id.

Dataset : NASA/GDDP-CMIP6
Grid    : projects/ee-emanueleclemente91/assets/ghana_grid_005deg

Metrics:
  pr_* = precipitation change, %, relative to 1995–2014 baseline
  tx_* = tasmax change, °C, relative to 1995–2014 baseline

Scenarios:
  ssp245, ssp585

Periods:
  nt = 2021–2040
  mt = 2041–2060

Output:
  One CSV to Google Drive, one row per Ghana grid cell:

  cell_id
  lon
  lat
  pr_ssp245_nt
  pr_ssp245_mt
  pr_ssp585_nt
  pr_ssp585_mt
  tx_ssp245_nt
  tx_ssp245_mt
  tx_ssp585_nt
  tx_ssp585_mt
"""

import sys
import time
import ee


# ── 0. Earth Engine initialization ───────────────────────────
GEE_PROJECT = "ee-emanueleclemente91"

try:
    ee.Initialize(project=GEE_PROJECT)
    print(f"✓ Earth Engine initialized: {GEE_PROJECT}")
except Exception:
    ee.Authenticate()
    ee.Initialize(project=GEE_PROJECT)
    print(f"✓ Earth Engine authenticated and initialized: {GEE_PROJECT}")


# ── 1. Configuration ─────────────────────────────────────────
GRID_ASSET = "projects/ee-emanueleclemente91/assets/ghana_grid_005deg"
NEX_COLLECTION = "NASA/GDDP-CMIP6"

BASE_START = 1995
BASE_END = 2014

SCENARIOS = ["ssp245", "ssp585"]

PERIODS = [
    {"tag": "nt", "start": 2021, "end": 2040},
    {"tag": "mt", "start": 2041, "end": 2060},
]

MODELS = [
    "ACCESS-CM2",
    "GFDL-ESM4",
    "MPI-ESM1-2-HR",
    "IPSL-CM6A-LR",
    "UKESM1-0-LL",
]

# NEX-GDDP-CMIP6 native resolution is approximately 0.25 degrees.
SCALE = 27830
TILE_SCALE = 2

DRIVE_FOLDER = "GEE_exports"
EXPORT_DESCRIPTION = "nex_gddp_cmip6_ghana_grid_median_fixed_cellid"
EXPORT_FILENAME_PREFIX = "nex_gddp_cmip6_ghana_grid_median_fixed_cellid"


# ── 2. Load grid and fix cell_id ─────────────────────────────
grid_raw = ee.FeatureCollection(GRID_ASSET)


def fix_cell_id_and_add_centroid(feature):
    """
    Create a clean compact integer cell_id and add lon/lat.

    Why this is needed:
    - Some GEE assets use long zero-padded system:index values.
    - Excel and CSV readers can display/convert those badly.
    - This function forces a normal integer ID before export.

    Logic:
    1. If the feature has a cell_id property, use it.
    2. Otherwise, use system:index.
    3. Convert leading-zero strings such as '00000000000000000089' to 89.
    4. Add centroid lon/lat for checking and downstream merge diagnostics.
    """

    prop_names = feature.propertyNames()

    raw_id = ee.Algorithms.If(
        prop_names.contains("cell_id"),
        feature.get("cell_id"),
        feature.get("system:index"),
    )

    # Convert to string, remove leading zeros, and handle the all-zero case.
    raw_id_str = ee.String(raw_id)
    id_no_leading_zeros = raw_id_str.replace("^0+", "")

    id_clean_str = ee.String(
        ee.Algorithms.If(
            id_no_leading_zeros.length().gt(0),
            id_no_leading_zeros,
            "0",
        )
    )

    cell_id = ee.Number.parse(id_clean_str).toInt64()

    centroid = feature.geometry().centroid(1).coordinates()
    lon = ee.Number(centroid.get(0))
    lat = ee.Number(centroid.get(1))

    return feature.set({
        "cell_id": cell_id,
        "lon": lon,
        "lat": lat,
    })


grid = grid_raw.map(fix_cell_id_and_add_centroid)

grid_geom = grid.geometry()


# ── 3. Load NEX-GDDP-CMIP6 ───────────────────────────────────
nex = ee.ImageCollection(NEX_COLLECTION).filterBounds(grid_geom)

print(f"Models: {', '.join(MODELS)}")
print(f"Baseline: {BASE_START}–{BASE_END}")
print("Building grid-cell median climate-change image...")


# ── 4. Helper: model-period mean image ───────────────────────
def period_mean(model, scenario, start_year, end_year, band):
    """
    Temporal mean for one model, scenario, period, and band.

    pr:
      kg m-2 s-1, but percentage change uses a ratio, so units cancel.

    tasmax:
      Kelvin, but future minus baseline gives °C-equivalent change.
    """

    return (
        nex
        .filter(ee.Filter.eq("model", model))
        .filter(ee.Filter.eq("scenario", scenario))
        .filterDate(f"{start_year}-01-01", f"{end_year + 1}-01-01")
        .filter(ee.Filter.listContains("system:band_names", band))
        .select(band)
        .mean()
    )


# ── 5. Helper: ensemble median image for one SSP × period ────
def ensemble_median_change(ssp, period):
    """
    Returns two single-band images:
      pr_{ssp}_{period_tag}
      tx_{ssp}_{period_tag}

    Each band is the ensemble median across MODELS.
    """

    pr_change_images = []
    tx_change_images = []

    for model in MODELS:
        # Precipitation percentage change
        pr_base = period_mean(
            model=model,
            scenario="historical",
            start_year=BASE_START,
            end_year=BASE_END,
            band="pr",
        )

        pr_future = period_mean(
            model=model,
            scenario=ssp,
            start_year=period["start"],
            end_year=period["end"],
            band="pr",
        )

        pr_change = (
            pr_future
            .subtract(pr_base)
            .divide(pr_base.max(1e-9))
            .multiply(100)
            .rename("pr")
        )

        pr_change_images.append(pr_change)

        # Tmax absolute change: K - K = °C
        tx_base = period_mean(
            model=model,
            scenario="historical",
            start_year=BASE_START,
            end_year=BASE_END,
            band="tasmax",
        )

        tx_future = period_mean(
            model=model,
            scenario=ssp,
            start_year=period["start"],
            end_year=period["end"],
            band="tasmax",
        )

        tx_change = (
            tx_future
            .subtract(tx_base)
            .rename("tx")
        )

        tx_change_images.append(tx_change)

    pr_median = (
        ee.ImageCollection(pr_change_images)
        .median()
        .rename(f"pr_{ssp}_{period['tag']}")
    )

    tx_median = (
        ee.ImageCollection(tx_change_images)
        .median()
        .rename(f"tx_{ssp}_{period['tag']}")
    )

    return ee.Image.cat([pr_median, tx_median])


# ── 6. Build output image stack ──────────────────────────────
image_list = []
output_bands = []

for ssp in SCENARIOS:
    for period in PERIODS:
        img = ensemble_median_change(ssp, period)

        pr_band = f"pr_{ssp}_{period['tag']}"
        tx_band = f"tx_{ssp}_{period['tag']}"

        image_list.append(img)
        output_bands.extend([pr_band, tx_band])

climate_stack = ee.Image.cat(image_list).toFloat()


# Reorder bands exactly as requested:
# first all precipitation columns, then all Tmax columns.
ordered_bands = [
    "pr_ssp245_nt",
    "pr_ssp245_mt",
    "pr_ssp585_nt",
    "pr_ssp585_mt",
    "tx_ssp245_nt",
    "tx_ssp245_mt",
    "tx_ssp585_nt",
    "tx_ssp585_mt",
]

climate_stack = climate_stack.select(ordered_bands)


# ── 7. Reduce climate stack by grid cell ─────────────────────
# Since grid cells are smaller than NEX pixels, mean gives the value
# intersecting/covering the cell at native NEX scale.
reduced = climate_stack.reduceRegions(
    collection=grid,
    reducer=ee.Reducer.mean(),
    scale=SCALE,
    tileScale=TILE_SCALE,
)


# ── 8. Clean output table and strip geometry ─────────────────
def clean_feature(feature):
    """
    Export a geometry-free feature with:
      cell_id, lon, lat, climate columns.

    Missing climate values are set to -9999 so Stata/R/Python can
    identify them cleanly after import.
    """

    cid = ee.Number(feature.get("cell_id")).toInt64()
    lon = ee.Number(feature.get("lon"))
    lat = ee.Number(feature.get("lat"))

    out = ee.Dictionary({
        "cell_id": cid,
        "lon": lon,
        "lat": lat,
    })

    for band in ordered_bands:
        val = ee.Algorithms.If(
            feature.get(band),
            feature.get(band),
            -9999,
        )
        out = out.set(band, ee.Number(val))

    return ee.Feature(None).set(out)


results = reduced.map(clean_feature)


# ── 9. Export to Google Drive ────────────────────────────────
selectors = [
    "cell_id",
    "lon",
    "lat",
] + ordered_bands

task = ee.batch.Export.table.toDrive(
    collection=results,
    description=EXPORT_DESCRIPTION,
    folder=DRIVE_FOLDER,
    fileNamePrefix=EXPORT_FILENAME_PREFIX,
    fileFormat="CSV",
    selectors=selectors,
)

task.start()

print("\n✓ Export submitted")
print(f"Task ID     : {task.id}")
print(f"Description : {EXPORT_DESCRIPTION}")
print(f"Drive folder: {DRIVE_FOLDER}")
print(f"File prefix : {EXPORT_FILENAME_PREFIX}")
print("Track task  : https://code.earthengine.google.com/tasks")


# ── 10. Optional task monitor ────────────────────────────────
# Comment this block out if you prefer checking the GEE Tasks tab.

while True:
    status = task.status()
    state = status.get("state")

    print(f"Task state: {state}")

    if state in ["COMPLETED", "FAILED", "CANCELLED"]:
        print(status)
        break

    time.sleep(60)