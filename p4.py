# ============================================================
# WorldPop Age-Sex Population Extraction — Ghana Grid
# Dataset : projects/sat-io/open-datasets/WORLDPOP/agesex
# Grid    : projects/ee-emanueleclemente91/assets/ghana_grid_005deg
# Output  : CSV to Google Drive with distinct integer cell_id
#           total people per cell by sex-age bracket
#           for current year and projection year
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


# ── 1. Load grid and WorldPop age-sex collection ─────────────
GRID_ASSET = "projects/ee-emanueleclemente91/assets/ghana_grid_005deg"
WORLDPOP_AGESEX_ASSET = "projects/sat-io/open-datasets/WORLDPOP/agesex"

grid_raw = ee.FeatureCollection(GRID_ASSET)
age_sex = ee.ImageCollection(WORLDPOP_AGESEX_ASSET)


# ── 2. Parameters ────────────────────────────────────────────
# 2025 = current/baseline level.
# 2030 = projection.
# Change these if needed.
CURRENT_YEAR = 2025
PROJECTION_YEAR = 2030

# WorldPop age-sex dataset is approximately 100 m.
# Since the bands represent people per source grid cell, use SUM,
# not mean, and do not bilinearly resample.
POP_SCALE = 100
TILE_SCALE = 2

EXPORT_FOLDER = "GEE_exports"
EXPORT_DESCRIPTION = f"worldpop_agesex_ghana_grid_{CURRENT_YEAR}_{PROJECTION_YEAR}"
EXPORT_FILENAME_PREFIX = f"worldpop_agesex_ghana_grid_{CURRENT_YEAR}_{PROJECTION_YEAR}"


# ── 3. Ensure cell_id is treated as integer ──────────────────
# This follows the same logic as your fixed cocoa script.
# It uses your external cell_id column, not system:index.
def cast_cell_id(feature):
    cid = ee.Number(feature.get("cell_id")).toInt()
    return feature.set("cell_id", cid)


grid = grid_raw.map(cast_cell_id)
grid_geom = grid.geometry()


# ── 4. Band definitions ──────────────────────────────────────
# WorldPop age-sex bands:
# f_00/m_00 = under 1 year
# f_01/m_01 = age 1–4
# f_05/m_05 = age 5–9
# ...
# f_90/m_90 = age 90+

female_bands = [
    "f_00", "f_01", "f_05", "f_10", "f_15",
    "f_20", "f_25", "f_30", "f_35", "f_40",
    "f_45", "f_50", "f_55", "f_60", "f_65",
    "f_70", "f_75", "f_80", "f_85", "f_90",
]

male_bands = [
    "m_00", "m_01", "m_05", "m_10", "m_15",
    "m_20", "m_25", "m_30", "m_35", "m_40",
    "m_45", "m_50", "m_55", "m_60", "m_65",
    "m_70", "m_75", "m_80", "m_85", "m_90",
]

age_sex_bands = female_bands + male_bands


# ── 5. Helper functions ──────────────────────────────────────
def age_sex_output_bands(year):
    """
    Build the output band names for one year.

    Example:
    f_00 -> pop_2025_f_00
    m_10 -> pop_2025_m_10
    plus female, male, and total population bands.
    """
    renamed = [f"pop_{year}_{band}" for band in age_sex_bands]

    totals = [
        f"pop_{year}_female_total",
        f"pop_{year}_male_total",
        f"pop_{year}_total",
    ]

    return renamed + totals


def make_age_sex_image(year):
    """
    Load and prepare one year of WorldPop age-sex data.

    Steps:
    - filter by Ghana grid extent
    - filter by year
    - mosaic available images
    - select age-sex bands
    - unmask missing pixels to zero
    - add female, male, and total population bands
    """

    img_raw = (
        age_sex
        .filterBounds(grid_geom)
        .filter(ee.Filter.eq("year", year))
        .mosaic()
        .select(age_sex_bands)
        .unmask(0)
        .toFloat()
    )

    renamed_bands = [f"pop_{year}_{band}" for band in age_sex_bands]

    img_renamed = img_raw.rename(renamed_bands)

    female_total = (
        img_raw
        .select(female_bands)
        .reduce(ee.Reducer.sum())
        .rename(f"pop_{year}_female_total")
    )

    male_total = (
        img_raw
        .select(male_bands)
        .reduce(ee.Reducer.sum())
        .rename(f"pop_{year}_male_total")
    )

    total = (
        img_raw
        .select(age_sex_bands)
        .reduce(ee.Reducer.sum())
        .rename(f"pop_{year}_total")
    )

    return ee.Image.cat([
        img_renamed,
        female_total,
        male_total,
        total,
    ])


# ── 6. Build current and projection images ───────────────────
pop_current = make_age_sex_image(CURRENT_YEAR)
pop_future = make_age_sex_image(PROJECTION_YEAR)

# Use the native WorldPop projection for the reduction.
# select([0]) is used because Earth Engine Python expects selectors as
# a list/string pattern more reliably than a bare integer.
pop_projection = pop_current.select([0]).projection()


# ── 7. Stack both years into one image ───────────────────────
# This is ECU-efficient because all bands and both years are
# reduced in a single reduceRegions() operation.
pop_stack = ee.Image.cat([
    pop_current,
    pop_future,
])

# Build the output-band list on the Python side.
# This avoids a client-side getInfo() call just to retrieve band names.
output_band_list = (
    age_sex_output_bands(CURRENT_YEAR)
    + age_sex_output_bands(PROJECTION_YEAR)
)


# ── 8. Reduce by grid cell ───────────────────────────────────
# Correct aggregation:
# - WorldPop bands are estimated number of people per source pixel.
# - Therefore the correct zonal statistic is SUM.
# - No bilinear resampling is used.
# - We explicitly set CRS and scale to avoid unintended defaults.
#
# reduceRegions applies the reducer over each feature in the collection;
# scale, crs, and tileScale are accepted keyword arguments in the Python API.
# tileScale can help memory-heavy reductions. 
reduced = pop_stack.reduceRegions(
    collection=grid,
    reducer=ee.Reducer.sum(),
    scale=POP_SCALE,
    crs=pop_projection,
    tileScale=TILE_SCALE,
)

# ── 9. Clean table — preserve cell_id and strip geometry ─────
def clean_feature(feature):
    """
    Create a geometry-free feature with:
    - integer cell_id
    - all WorldPop age-sex and total population outputs
    - null reduced values replaced by 0
    """

    cid = ee.Number(feature.get("cell_id")).toInt()

    clean_values = ee.Dictionary.fromLists(
        output_band_list,
        [
            ee.Number(
                ee.Algorithms.If(
                    feature.get(band),
                    feature.get(band),
                    0,
                )
            )
            for band in output_band_list
        ],
    )

    return (
        ee.Feature(None)
        .set(clean_values)
        .set("cell_id", cid)
    )


results = reduced.map(clean_feature)


# ── 10. Build selector list ──────────────────────────────────
selectors = ["cell_id"] + output_band_list


# ── 11. Export to Google Drive ───────────────────────────────
# ee.batch.Export.table.toDrive() is the Python equivalent of
# Export.table.toDrive() in the JavaScript Code Editor.
# In Python, the task must be explicitly started with task.start().
task = ee.batch.Export.table.toDrive(
    collection=results,
    description=EXPORT_DESCRIPTION,
    folder=EXPORT_FOLDER,
    fileNamePrefix=EXPORT_FILENAME_PREFIX,
    fileFormat="CSV",
    selectors=selectors,
)

task.start()

print("Export task started.")
print(f"Task ID: {task.id}")
print(f"Description: {EXPORT_DESCRIPTION}")
print(f"Drive folder: {EXPORT_FOLDER}")
print(f"File prefix: {EXPORT_FILENAME_PREFIX}")


# ── 12. Optional: monitor export status ──────────────────────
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