# ============================================================
# FAO ASIS HDF — Clip to Ghana & Export as GeoTIFF
# Python Earth Engine equivalent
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
ASIS_COLLECTION = "projects/UNFAO/ASIS/HDF"
GRID_ASSET = "projects/ee-emanueleclemente91/assets/ghana_grid_005deg"

asis_hdf = ee.ImageCollection(ASIS_COLLECTION)
grid = ee.FeatureCollection(GRID_ASSET)


# ── 2. Parameters ────────────────────────────────────────────
TARGET_INDEX = "ASIS_HDF_LC-C_GS1_AL30"

EXPORT_DESCRIPTION = "asis_hdf_c_s1_al30_ghana"
EXPORT_FOLDER = "GEE_exports"
EXPORT_FILENAME_PREFIX = "asis_hdf_c_s1_al30_ghana"

EXPORT_CRS = "EPSG:4326"

# GEE scale is always expressed in metres.
EXPORT_SCALE = 1000

MAX_PIXELS = 1e9


# ── 3. Optional: inspect available system:index values ───────
# This mirrors:
# print('All system:index values:', asisHDF.aggregate_array('system:index').sort());
#
# Comment this out if you do not want a client-side metadata call.

all_indexes = asis_hdf.aggregate_array("system:index").sort().getInfo()

print("Available FAO ASIS HDF system:index values:")
for idx in all_indexes:
    print(idx)


# ── 4. Select target HDF image ────────────────────────────────
target_collection = asis_hdf.filter(
    ee.Filter.eq("system:index", TARGET_INDEX)
)

target_count = target_collection.size().getInfo()

if target_count == 0:
    raise ValueError(
        f"Target image not found: {TARGET_INDEX}. "
        "Check the printed system:index values above."
    )

img = ee.Image(target_collection.first())


# ── 5. Define Ghana export region from grid extent ───────────
ghana = grid.geometry().bounds()


# ── 6. Clip selected HDF image to Ghana ──────────────────────
# Equivalent to:
# var clipped = img.select([0]).clip(ghana);

clipped = (
    img
    .select([0])
    .clip(ghana)
)


# ── 7. Optional: basic metadata checks ───────────────────────
print("Selected image:", TARGET_INDEX)
print("Band names:", clipped.bandNames().getInfo())
print("Projection:", clipped.projection().getInfo())


# ── 8. Export clipped image to Google Drive as GeoTIFF ───────
# For image exports in Python, region is safest as client-side coordinates.

export_region = ghana.getInfo()["coordinates"]

task = ee.batch.Export.image.toDrive(
    image=clipped,
    description=EXPORT_DESCRIPTION,
    folder=EXPORT_FOLDER,
    fileNamePrefix=EXPORT_FILENAME_PREFIX,
    region=export_region,
    crs=EXPORT_CRS,
    scale=EXPORT_SCALE,
    fileFormat="GeoTIFF",
    maxPixels=MAX_PIXELS,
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

# Optional visualization in Jupyter / Colab
# pip install geemap

import geemap

Map = geemap.Map()

Map.centerObject(ghana, 7)

Map.addLayer(
    clipped,
    {
        "min": 0,
        "max": 30,
        "palette": ["green", "yellow", "red"],
    },
    "HDF",
)

