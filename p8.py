# ============================================================
# Average Elevation + Average Slope Extraction — Ghana Grid
# Dataset : COPERNICUS/DEM/GLO30
# Grid    : projects/ee-emanueleclemente91/assets/ghana_grid_005deg
# Output  : CSV to Google Drive with distinct integer cell_id
# Method  : area-weighted mean elevation and slope per grid cell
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
DEM_COLLECTION = "COPERNICUS/DEM/GLO30"

grid_raw = ee.FeatureCollection(GRID_ASSET)


# ── 2. Parameters ────────────────────────────────────────────
SCALE = 30
TILE_SCALE = 2

EXPORT_DESCRIPTION = "elevation_slope_mean_ghana_grid_copernicus_glo30"
EXPORT_FOLDER = "GEE_exports"
EXPORT_FILENAME_PREFIX = "elevation_slope_mean_ghana_grid_copernicus_glo30"

SELECTORS = [
    "cell_id",
    "elev_mean_m",
    "slope_mean_deg",
    "dem_valid_area_m2",
    "cell_area_m2",
    "dem_valid_share",
    "dem_valid_percent",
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


# ── 4. Load Copernicus DEM GLO-30 ────────────────────────────
dem_ic = (
    ee.ImageCollection(DEM_COLLECTION)
    .filterBounds(grid_geom)
    .select("DEM")
)

# Use the projection of the first DEM tile as the working projection,
# matching the original JavaScript script.
dem_proj = ee.Image(dem_ic.first()).select("DEM").projection()

dem = (
    dem_ic
    .mosaic()
    .rename("elev_m")
    .setDefaultProjection(dem_proj)
    .toFloat()
)


# ── 5. Derive slope from DEM ─────────────────────────────────
# ee.Terrain.slope returns slope in degrees.
slope = (
    ee.Terrain.slope(dem)
    .rename("slope_deg")
    .setDefaultProjection(dem_proj)
    .toFloat()
)


# ── 6. Build area-weighted components ────────────────────────
# Mean elevation:
#   elev_mean_m = sum(elevation × valid pixel area) / sum(valid pixel area)
#
# Mean slope:
#   slope_mean_deg = sum(slope × valid pixel area) / sum(valid pixel area)

pixel_area = ee.Image.pixelArea()

valid_mask = dem.mask().And(slope.mask())

valid_area = (
    pixel_area
    .updateMask(valid_mask)
    .rename("dem_valid_area_m2")
)

elev_area = (
    dem
    .multiply(valid_area)
    .rename("elev_x_area")
)

slope_area = (
    slope
    .multiply(valid_area)
    .rename("slope_x_area")
)

cell_area = pixel_area.rename("cell_area_m2")

stack = ee.Image.cat([
    elev_area,
    slope_area,
    valid_area,
    cell_area,
])


# ── 7. Reduce by grid cell ───────────────────────────────────
# reduceRegions applies the reducer to each feature in the collection.
# Explicit scale and CRS are recommended to avoid unexpected projection defaults.
reduced = stack.reduceRegions(
    collection=grid,
    reducer=ee.Reducer.sum(),
    scale=SCALE,
    crs=dem_proj,
    tileScale=TILE_SCALE,
)

# ── 8. Clean output table ────────────────────────────────────
def clean_feature(feature):
    """
    Create a geometry-free output feature with:
    - area-weighted mean elevation
    - area-weighted mean slope
    - valid DEM/slope area
    - total cell area
    - valid-area share and percent
    """

    cid = ee.Number(feature.get("cell_id")).toInt()

    elev_area_sum = ee.Number(
        ee.Algorithms.If(
            feature.get("elev_x_area"),
            feature.get("elev_x_area"),
            0,
        )
    )

    slope_area_sum = ee.Number(
        ee.Algorithms.If(
            feature.get("slope_x_area"),
            feature.get("slope_x_area"),
            0,
        )
    )

    valid_area_sum = ee.Number(
        ee.Algorithms.If(
            feature.get("dem_valid_area_m2"),
            feature.get("dem_valid_area_m2"),
            0,
        )
    )

    cell_area_sum = ee.Number(
        ee.Algorithms.If(
            feature.get("cell_area_m2"),
            feature.get("cell_area_m2"),
            0,
        )
    )

    elev_mean = ee.Number(
        ee.Algorithms.If(
            valid_area_sum.gt(0),
            elev_area_sum.divide(valid_area_sum),
            None,
        )
    )

    slope_mean = ee.Number(
        ee.Algorithms.If(
            valid_area_sum.gt(0),
            slope_area_sum.divide(valid_area_sum),
            None,
        )
    )

    valid_share = ee.Number(
        ee.Algorithms.If(
            cell_area_sum.gt(0),
            valid_area_sum.divide(cell_area_sum),
            None,
        )
    )

    return ee.Feature(
        None,
        {
            "cell_id": cid,
            "elev_mean_m": elev_mean,
            "slope_mean_deg": slope_mean,
            "dem_valid_area_m2": valid_area_sum,
            "cell_area_m2": cell_area_sum,
            "dem_valid_share": valid_share,
            "dem_valid_percent": valid_share.multiply(100),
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