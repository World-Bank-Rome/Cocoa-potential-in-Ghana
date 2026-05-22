# ============================================================
# GHSL Building Height Extraction — Ghana Grid
# Dataset : JRC/GHSL/P2023A/GHS_BUILT_H/2018
# Band    : built_height, average building height in meters
# Grid    : projects/ee-emanueleclemente91/assets/ghana_grid_005deg
# Output  : CSV to Google Drive with distinct integer cell_id
# ============================================================

# Required package:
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
GHSL_BUILT_HEIGHT_ASSET = "JRC/GHSL/P2023A/GHS_BUILT_H/2018"

grid_raw = ee.FeatureCollection(GRID_ASSET)


# ── 2. Parameters ────────────────────────────────────────────
# GHSL GHS_BUILT_H has 100 m pixels.
# Use native scale: do not resample to the grid resolution.
SCALE = 100
TILE_SCALE = 2

EXPORT_DESCRIPTION = "ghsl_building_height_ghana_grid_2018"
EXPORT_FOLDER = "GEE_exports"
EXPORT_FILENAME_PREFIX = "ghsl_building_height_ghana_grid_2018"

SELECTORS = [
    "cell_id",
    "ghsl_bheight_mean_all_m_2018",
    "ghsl_bheight_mean_pos_m_2018",
    "ghsl_bheight_max_m_2018",
    "ghsl_bheight_valid_area_m2_2018",
    "ghsl_bheight_pos_area_m2_2018",
    "cell_area_m2",
    "ghsl_bheight_pos_share_2018",
    "ghsl_bheight_pos_percent_2018",
    "ghsl_bheight_volume_proxy_m3_2018",
]


# ── 3. Preserve external cell_id as integer ──────────────────
def cast_cell_id(feature):
    """
    Preserve the external grid cell_id and cast it to integer.
    """
    cid = ee.Number(feature.get("cell_id")).toInt()
    return feature.set("cell_id", cid)


grid = grid_raw.map(cast_cell_id)
grid_geom = grid.geometry()


# ── 4. Load GHSL building height raster ──────────────────────
built_height = (
    ee.Image(GHSL_BUILT_HEIGHT_ASSET)
    .select("built_height")
    .rename("bheight_m")
    .clip(grid_geom)
    .toFloat()
)

built_projection = built_height.projection()


# ── 5. Define valid building-height mask ─────────────────────
# For a building-height covariate, zeros usually mean no/very limited
# built-up height. We calculate two things:
#
# 1. mean height over all valid GHSL pixels in the cell;
# 2. mean height over pixels with bheight_m > 0 only.
#
# The second is often more interpretable as "average height where built
# structures are detected".

valid_mask = built_height.mask()

positive_height = (
    built_height
    .updateMask(built_height.gt(0))
    .rename("bheight_pos_m")
)


# ── 6. Area-weighted components ──────────────────────────────
# Mean over all valid pixels:
#   sum(height × pixel_area) / sum(valid pixel_area)
#
# Mean over positive-height pixels only:
#   sum(height × pixel_area where height > 0) / sum(pixel_area where height > 0)
#
# This avoids resampling the 100 m raster to the 5 km grid.

pixel_area = ee.Image.pixelArea()

valid_area = (
    pixel_area
    .updateMask(valid_mask)
    .rename("valid_area_m2")
)

height_area = (
    built_height
    .multiply(valid_area)
    .rename("bheight_x_area")
)

positive_area = (
    pixel_area
    .updateMask(positive_height.mask())
    .rename("bheight_pos_area_m2")
)

positive_height_area = (
    positive_height
    .multiply(positive_area)
    .rename("bheight_pos_x_area")
)

cell_area = pixel_area.rename("cell_area_m2")

stack = ee.Image.cat([
    height_area,
    valid_area,
    positive_height_area,
    positive_area,
    cell_area,
    built_height,
])


# ── 7. Reduce by grid cell ───────────────────────────────────
# One reduceRegions call.
# Sum is used for area-weighted means; max gives the highest 100 m
# average-height pixel in each grid cell.
#
# reduceRegions applies the reducer over each feature in the collection;
# explicit scale and CRS are recommended to avoid unexpected defaults.
reducer = ee.Reducer.sum().combine(
    reducer2=ee.Reducer.max(),
    sharedInputs=True,
)

reduced = stack.reduceRegions(
    collection=grid,
    reducer=reducer,
    scale=SCALE,
    crs=built_projection,
    tileScale=TILE_SCALE,
)

# ── 8. Clean table — preserve cell_id and strip geometry ─────
def clean_feature(feature):
    """
    Create a geometry-free feature with:
    - mean building height over all valid GHSL pixels
    - mean building height over positive-height pixels only
    - max building height
    - valid area and positive-height area
    - positive-height share and percent
    - simple volume proxy: height × positive-height area
    """

    cid = ee.Number(feature.get("cell_id")).toInt()

    sum_height_area = ee.Number(
        ee.Algorithms.If(
            feature.get("bheight_x_area_sum"),
            feature.get("bheight_x_area_sum"),
            0,
        )
    )

    valid_area_sum = ee.Number(
        ee.Algorithms.If(
            feature.get("valid_area_m2_sum"),
            feature.get("valid_area_m2_sum"),
            0,
        )
    )

    sum_positive_height_area = ee.Number(
        ee.Algorithms.If(
            feature.get("bheight_pos_x_area_sum"),
            feature.get("bheight_pos_x_area_sum"),
            0,
        )
    )

    positive_area_sum = ee.Number(
        ee.Algorithms.If(
            feature.get("bheight_pos_area_m2_sum"),
            feature.get("bheight_pos_area_m2_sum"),
            0,
        )
    )

    cell_area_sum = ee.Number(
        ee.Algorithms.If(
            feature.get("cell_area_m2_sum"),
            feature.get("cell_area_m2_sum"),
            0,
        )
    )

    max_height = ee.Number(
        ee.Algorithms.If(
            feature.get("bheight_m_max"),
            feature.get("bheight_m_max"),
            0,
        )
    )

    mean_height_all = ee.Number(
        ee.Algorithms.If(
            valid_area_sum.gt(0),
            sum_height_area.divide(valid_area_sum),
            0,
        )
    )

    mean_height_positive = ee.Number(
        ee.Algorithms.If(
            positive_area_sum.gt(0),
            sum_positive_height_area.divide(positive_area_sum),
            0,
        )
    )

    positive_share = ee.Number(
        ee.Algorithms.If(
            cell_area_sum.gt(0),
            positive_area_sum.divide(cell_area_sum),
            0,
        )
    )

    return ee.Feature(
        None,
        {
            "cell_id": cid,

            # Main height metrics
            "ghsl_bheight_mean_all_m_2018": mean_height_all,
            "ghsl_bheight_mean_pos_m_2018": mean_height_positive,
            "ghsl_bheight_max_m_2018": max_height,

            # Area / coverage diagnostics
            "ghsl_bheight_valid_area_m2_2018": valid_area_sum,
            "ghsl_bheight_pos_area_m2_2018": positive_area_sum,
            "cell_area_m2": cell_area_sum,
            "ghsl_bheight_pos_share_2018": positive_share,
            "ghsl_bheight_pos_percent_2018": positive_share.multiply(100),

            # Simple morphology proxy: height × positive-height area
            "ghsl_bheight_volume_proxy_m3_2018": sum_positive_height_area,
        },
    )


results = reduced.map(clean_feature)


# ── 9. Export to Google Drive ────────────────────────────────
# ee.batch.Export.table.toDrive() is the Python equivalent of
# Export.table.toDrive() in the JavaScript Code Editor.
# In Python, the task must be explicitly started with task.start().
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


# ── 10. Optional: monitor export status ──────────────────────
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