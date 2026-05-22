# ============================================================
# Average Nighttime Lights Extraction — Ghana Grid
# Dataset : NOAA/VIIRS/DNB/ANNUAL_V22
# Year    : 2024
# Grid    : projects/ee-emanueleclemente91/assets/ghana_grid_005deg
# Output  : CSV to Google Drive with distinct integer cell_id
# ============================================================

# pip install earthengine-api

import time
import ee


# ── 0. Authenticate and initialize Earth Engine ──────────────
# Replace with your actual Google Cloud / Earth Engine project if needed.
PROJECT = "ee-emanueleclemente91"

try:
    ee.Initialize(project=PROJECT)
except Exception:
    ee.Authenticate()
    ee.Initialize(project=PROJECT)


# ── 1. Load grid ─────────────────────────────────────────────
GRID_ASSET = "projects/ee-emanueleclemente91/assets/ghana_grid_005deg"

grid_raw = ee.FeatureCollection(GRID_ASSET)


# ── 2. Parameters ────────────────────────────────────────────
YEAR = 2024
START = f"{YEAR}-01-01"
END = f"{YEAR + 1}-01-01"

NTL_COLLECTION = "NOAA/VIIRS/DNB/ANNUAL_V22"

# Native VIIRS annual product resolution, approximately 15 arc-seconds.
# This avoids intentionally aggregating at the Ghana grid resolution.
NTL_SCALE = 463.83

EXPORT_DESCRIPTION = f"nightlights_ghana_grid_{YEAR}"
EXPORT_FOLDER = "GEE_exports"
EXPORT_FILENAME_PREFIX = f"nightlights_ghana_grid_{YEAR}"

NTL_MEAN_COL = f"ntl_mean_{YEAR}"
VALID_AREA_COL = f"ntl_valid_area_m2_{YEAR}"
CF_CVG_COL = f"ntl_cf_cvg_mean_{YEAR}"

SELECTORS = [
    "cell_id",
    NTL_MEAN_COL,
    VALID_AREA_COL,
    CF_CVG_COL,
]


# ── 3. Ensure cell_id is treated as integer ──────────────────
def cast_cell_id(feature):
    """Cast external cell_id to integer."""
    cid = ee.Number(feature.get("cell_id")).toInt()
    return feature.set("cell_id", cid)


grid = grid_raw.map(cast_cell_id)
grid_geom = grid.geometry()


# ── 4. Load annual VIIRS nighttime lights image ──────────────
# Band choice:
# - average = annual average DNB radiance.
# - cf_cvg  = number of cloud-free observations contributing to each pixel.

ntl_image = (
    ee.ImageCollection(NTL_COLLECTION)
    .filterBounds(grid_geom)
    .filterDate(START, END)
    .first()
)

ntl_rad = (
    ntl_image
    .select("average")
    .rename("ntl_rad")
)

cf_cvg = (
    ntl_image
    .select("cf_cvg")
    .rename("cf_cvg")
)

ntl_projection = ntl_rad.projection()


# ── 5. Area-weighted components ──────────────────────────────
# Correct aggregation:
#
# mean radiance per cell = sum(radiance × pixel_area) / sum(pixel_area)
#
# This is safer than a simple unweighted mean because the nightlight
# raster and the grid have different resolutions/projections.

pixel_area = (
    ee.Image.pixelArea()
    .updateMask(ntl_rad.mask())
    .rename("valid_area_m2")
)

rad_area = (
    ntl_rad
    .multiply(pixel_area)
    .rename("ntl_rad_x_area")
)

cf_cvg_area = (
    cf_cvg
    .multiply(pixel_area)
    .rename("cf_cvg_x_area")
)

ntl_stack = ee.Image.cat([
    rad_area,
    pixel_area,
    cf_cvg_area,
])


# ── 6. Reduce by grid cell ───────────────────────────────────
# One reduceRegions call, native VIIRS scale, explicit CRS.
# tileScale can help avoid memory issues by reducing aggregation tile size.
reduced = ntl_stack.reduceRegions(
    collection=grid,
    reducer=ee.Reducer.sum(),
    scale=NTL_SCALE,
    crs=ntl_projection,
    tileScale=2,
)

# ── 7. Clean table — preserve external ID and strip geometry ─
def clean_feature(feature):
    """Create geometry-free output feature with area-weighted NTL statistics."""

    cid = ee.Number(feature.get("cell_id")).toInt()

    # Null-safe extraction after reduceRegions.
    sum_rad_area = ee.Number(
        ee.Algorithms.If(
            feature.get("ntl_rad_x_area"),
            feature.get("ntl_rad_x_area"),
            0
        )
    )

    valid_area = ee.Number(
        ee.Algorithms.If(
            feature.get("valid_area_m2"),
            feature.get("valid_area_m2"),
            0
        )
    )

    sum_cf_cvg_area = ee.Number(
        ee.Algorithms.If(
            feature.get("cf_cvg_x_area"),
            feature.get("cf_cvg_x_area"),
            0
        )
    )

    ntl_mean = ee.Number(
        ee.Algorithms.If(
            valid_area.gt(0),
            sum_rad_area.divide(valid_area),
            0
        )
    )

    cf_cvg_mean = ee.Number(
        ee.Algorithms.If(
            valid_area.gt(0),
            sum_cf_cvg_area.divide(valid_area),
            0
        )
    )

    return ee.Feature(
        None,
        {
            "cell_id": cid,
            NTL_MEAN_COL: ntl_mean,
            VALID_AREA_COL: valid_area,
            CF_CVG_COL: cf_cvg_mean,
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


# ── 9. Optional: monitor export status ───────────────────────
# Comment this block out if running in a notebook and you prefer
# checking the Earth Engine Tasks panel manually.

while True:
    status = task.status()
    state = status.get("state")

    print(f"Task state: {state}")

    if state in ["COMPLETED", "FAILED", "CANCELLED"]:
        print(status)
        break

    time.sleep(60)