# ============================================================
# Protected Area Coverage Extraction — Ghana Grid
# Dataset : WCMC/WDPA/current/polygons
# Grid    : projects/ee-emanueleclemente91/assets/ghana_grid_005deg
# Output  : CSV to Google Drive with distinct integer cell_id
#           protected-area area per grid cell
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


# ── 1. Load assets ───────────────────────────────────────────
GRID_ASSET = "projects/ee-emanueleclemente91/assets/ghana_grid_005deg"
WDPA_ASSET = "WCMC/WDPA/current/polygons"

grid_raw = ee.FeatureCollection(GRID_ASSET)
wdpa_raw = ee.FeatureCollection(WDPA_ASSET)


# ── 2. Parameters ────────────────────────────────────────────
# EPSG:6933 can sometimes trigger CRS parsing issues in GEE workflows.
# EPSG:4326 is safely supported in Earth Engine.
# Area is still computed in m² through ee.Image.pixelArea().
AREA_CRS = "EPSG:4326"

# Rasterization scale.
# 100 m is an ECU-efficient default for 0.05° grid cells.
# Use 30 m only for a finer final sensitivity run.
PA_SCALE = 100

EXPORT_DESCRIPTION = "protected_area_ghana_grid"
EXPORT_FOLDER = "GEE_exports"
EXPORT_FILENAME_PREFIX = "protected_area_ghana_grid"

SELECTORS = [
    "cell_id",
    "pa_area_m2",
    "pa_area_ha",
    "cell_area_m2",
    "pa_share",
    "pa_percent",
]


# ── 3. Ensure cell_id is treated as integer ──────────────────
def cast_cell_id(feature):
    """
    Pull the external cell_id from the grid and cast it to integer.
    """
    cid = ee.Number(feature.get("cell_id")).toInt()
    return feature.set("cell_id", cid)


grid = grid_raw.map(cast_cell_id)
grid_geom = grid.geometry()


# ── 4. Filter WDPA polygons to Ghana grid extent ─────────────
# Keep current/established protected areas.
# This excludes proposed records.
wdpa = (
    wdpa_raw
    .filterBounds(grid_geom)
    .filter(
        ee.Filter.inList(
            "STATUS",
            [
                "Designated",
                "Established",
                "Inscribed",
            ],
        )
    )
)

# Optional: keep terrestrial and coastal only.
# MARINE is usually coded as:
# 0 = terrestrial, 1 = coastal, 2 = marine.
#
# Uncomment this block if you want to exclude fully marine areas.
#
# wdpa = wdpa.filter(
#     ee.Filter.Or(
#         ee.Filter.eq("MARINE", 0),
#         ee.Filter.eq("MARINE", 1),
#         ee.Filter.eq("MARINE", "0"),
#         ee.Filter.eq("MARINE", "1"),
#     )
# )


# ── 5. Rasterize protected areas to binary mask ──────────────
# Important:
# - value 1 means protected.
# - non-protected pixels are masked.
# - overlapping WDPA polygons are counted only once.
#
# The Python API mirrors the JavaScript Image.paint() method:
# image.paint(featureCollection, color, width).
# Here color=1 assigns value 1 to all protected-area pixels.
pa_mask = (
    ee.Image(0)
    .byte()
    .paint(
        featureCollection=wdpa,
        color=1,
    )
    .selfMask()
    .rename("pa_mask")
)


# ── 6. Build area images ─────────────────────────────────────
# pa_area_m2   = area of protected pixels.
# cell_area_m2 = total cell area at the same working scale/CRS.

pixel_area = ee.Image.pixelArea()

pa_area = (
    pixel_area
    .updateMask(pa_mask)
    .rename("pa_area_m2")
)

cell_area = pixel_area.rename("cell_area_m2")

area_stack = ee.Image.cat([
    pa_area,
    cell_area,
])


# ── 7. Reduce by grid cell ───────────────────────────────────
# One reduceRegions call.
# This is much more ECU-efficient than polygon intersection.
#
# reduceRegions applies the reducer independently to each feature in the
# FeatureCollection. Explicit scale, CRS, and tileScale help control the
# reduction workload and avoid unexpected defaults.
reduced = area_stack.reduceRegions(
    collection=grid,
    reducer=ee.Reducer.sum(),
    scale=PA_SCALE,
    crs=AREA_CRS,
    tileScale=2,
)


# ── 8. Clean table — preserve external ID and strip geometry ─
def clean_feature(feature):
    """
    Create geometry-free output feature with:
    - protected-area area in m²
    - protected-area area in ha
    - total grid-cell area in m²
    - protected-area share
    - protected-area percent
    """

    cid = ee.Number(feature.get("cell_id")).toInt()

    pa_m2 = ee.Number(
        ee.Algorithms.If(
            feature.get("pa_area_m2"),
            feature.get("pa_area_m2"),
            0,
        )
    )

    cell_m2 = ee.Number(
        ee.Algorithms.If(
            feature.get("cell_area_m2"),
            feature.get("cell_area_m2"),
            0,
        )
    )

    pa_share = ee.Number(
        ee.Algorithms.If(
            cell_m2.gt(0),
            pa_m2.divide(cell_m2),
            0,
        )
    )

    return ee.Feature(
        None,
        {
            "cell_id": cid,
            "pa_area_m2": pa_m2,
            "pa_area_ha": pa_m2.divide(10000),
            "cell_area_m2": cell_m2,
            "pa_share": pa_share,
            "pa_percent": pa_share.multiply(100),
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