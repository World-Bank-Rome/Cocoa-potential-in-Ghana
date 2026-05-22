# ============================================================
# Cocoa Probability Area Extraction — Ghana Grid
# Dataset : FDP Cocoa Model 2025a probability 0–1
# Grid    : projects/ee-emanueleclemente91/assets/ghana_grid_005deg
# Output  : CSV to Google Drive with distinct integer cell_id
# ============================================================

# pip install earthengine-api

import time
import ee


# ── 0. Authenticate and initialize Earth Engine ──────────────
# Use your Earth Engine / Google Cloud project ID here.
# If this is not your actual Cloud project ID, replace it.
PROJECT = "ee-emanueleclemente91"

try:
    ee.Initialize(project=PROJECT)
except Exception:
    ee.Authenticate()
    ee.Initialize(project=PROJECT)


# ── 1. Load assets ───────────────────────────────────────────
GRID_ASSET = "projects/ee-emanueleclemente91/assets/ghana_grid_005deg"
COCOA_ASSET = "projects/forestdatapartnership/assets/cocoa/model_2025a"

grid_raw = ee.FeatureCollection(GRID_ASSET)
cocoa = ee.ImageCollection(COCOA_ASSET)


# ── 2. Parameters ────────────────────────────────────────────
THRESHOLD = 0.90
SCALE = 10

EXPORT_DESCRIPTION = "cocoa_area_ghana_grid_fixed"
EXPORT_FOLDER = "GEE_exports"
EXPORT_FILENAME_PREFIX = "cocoa_area_ghana_grid"

SELECTORS = [
    "cell_id",
    "area_m2_2020",
    "area_ha_2020",
    "area_m2_2023",
    "area_ha_2023",
]


# ── 3. Ensure cell_id is treated as integer ──────────────────
def cast_cell_id(feature):
    """Cast external cell_id to integer."""
    cid = ee.Number(feature.get("cell_id")).toInt()
    return feature.set("cell_id", cid)


grid = grid_raw.map(cast_cell_id)
grid_geom = grid.geometry()


# ── 4. Annual probability images ─────────────────────────────
def get_cocoa_probability(start_date, end_date):
    """
    Filter FDP cocoa probability collection by Ghana grid and year,
    select the probability band, and mosaic into one image.
    """
    return (
        cocoa
        .filterBounds(grid_geom)
        .filterDate(start_date, end_date)
        .select("probability")
        .mosaic()
    )


cocoa_2020 = get_cocoa_probability("2020-01-01", "2021-01-01")
cocoa_2023 = get_cocoa_probability("2023-01-01", "2024-01-01")


# ── 5. Pixel-area images masked to threshold ─────────────────
area_2020 = (
    ee.Image.pixelArea()
    .updateMask(cocoa_2020.gte(THRESHOLD))
    .rename("area_m2_2020")
)

area_2023 = (
    ee.Image.pixelArea()
    .updateMask(cocoa_2023.gte(THRESHOLD))
    .rename("area_m2_2023")
)

area_stack = ee.Image.cat([area_2020, area_2023])


# ── 6. Reduce by grid cell ───────────────────────────────────
# Explicit scale and CRS avoid unexpected defaults when reducing composites.
# tileScale=2 reduces aggregation tile size and can help memory-heavy jobs.
reduced = area_stack.reduceRegions(
    collection=grid,
    reducer=ee.Reducer.sum(),
    scale=SCALE,
    crs=cocoa_2020.projection(),
    tileScale=2,
)


# ── 7. Clean table: preserve external ID and strip geometry ──
def clean_feature(feature):
    """Create geometry-free output feature with area in m² and ha."""

    cid = ee.Number(feature.get("cell_id")).toInt()

    # ReduceRegions returns null if no unmasked pixels are found in a cell.
    # Replace null with zero before calculating hectares.
    m2_2020 = ee.Number(
        ee.Algorithms.If(feature.get("area_m2_2020"), feature.get("area_m2_2020"), 0)
    )

    m2_2023 = ee.Number(
        ee.Algorithms.If(feature.get("area_m2_2023"), feature.get("area_m2_2023"), 0)
    )

    return ee.Feature(
        None,
        {
            "cell_id": cid,
            "area_m2_2020": m2_2020,
            "area_ha_2020": m2_2020.divide(10000),
            "area_m2_2023": m2_2023,
            "area_ha_2023": m2_2023.divide(10000),
        },
    )


results = reduced.map(clean_feature)


# ── 8. Export to Google Drive ────────────────────────────────
task = ee.batch.Export.table.toDrive(
    collection=results,
    description=EXPORT_DESCRIPTION,
    folder=EXPORT_FOLDER,
    fileNamePrefix=EXPORT_FILENAME_PREFIX,
    fileFormat="CSV",
    selectors=SELECTORS,
)

task.start()

print("Export task started.")
print(f"Task ID: {task.id}")
print(f"Description: {EXPORT_DESCRIPTION}")
print(f"Drive folder: {EXPORT_FOLDER}")
print(f"File prefix: {EXPORT_FILENAME_PREFIX}")


# ── 9. Optional: simple task-status monitor ──────────────────
# You can comment this out if running from a notebook and prefer checking
# the Earth Engine Tasks tab / console.

while True:
    status = task.status()
    state = status.get("state")

    print(f"Task state: {state}")

    if state in ["COMPLETED", "FAILED", "CANCELLED"]:
        print(status)
        break

    time.sleep(60)