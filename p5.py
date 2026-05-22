# ============================================================
# Soil Quality / Nutrient Extraction — Ghana Cocoa Grid
# Dataset : iSDAsoil Africa v1, 30 m
# Grid    : projects/ee-emanueleclemente91/assets/ghana_grid_005deg
# Output  : CSV to Google Drive with distinct integer cell_id
#           area-weighted average soil parameters per grid cell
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

grid_raw = ee.FeatureCollection(GRID_ASSET)


# ── 2. Parameters ────────────────────────────────────────────
# iSDAsoil is 30 m. Use 30 for final extraction.
# If the task is too heavy, test with 60 or 90 first, then rerun at 30.
SOIL_SCALE = 30
TILE_SCALE = 2

EXPORT_DESCRIPTION = "soil_quality_nutrients_ghana_grid_isda"
EXPORT_FOLDER = "GEE_exports"
EXPORT_FILENAME_PREFIX = "soil_quality_nutrients_ghana_grid_isda"


# ── 3. Ensure cell_id is treated as an integer ───────────────
# This follows the same logic as your fixed cocoa extraction.
def cast_cell_id(feature):
    cid = ee.Number(feature.get("cell_id")).toInt()
    return feature.set("cell_id", cid)


grid = grid_raw.map(cast_cell_id)
grid_geom = grid.geometry()


# ── 4. Helper functions for iSDA back-transformation ─────────
# Different iSDA layers use different transforms.
# The transform must be applied before spatial averaging.
def transform_image(raw, transform_type):
    raw = ee.Image(raw)

    if transform_type == "exp10":
        return raw.divide(10).exp().subtract(1)

    if transform_type == "exp100":
        return raw.divide(100).exp().subtract(1)

    if transform_type == "div10":
        return raw.divide(10)

    if transform_type == "div100":
        return raw.divide(100)

    return raw


# ── 5. Define soil parameters relevant for cocoa ─────────────
# Main agronomic relevance:
# - SOC / total C / total N: fertility, organic matter, structure.
# - P, K, Ca, Mg, S, Zn: core macro/micro nutrient constraints.
# - pH and CEC: nutrient availability and retention.
# - texture, bulk density, stone content: rooting, drainage,
#   water-holding capacity and physical soil limitations.
#
# Naming convention:
# param_0_20 = average at 0–20 cm
# param_20_50 = average at 20–50 cm

params = [
    {
        "name": "soc_gkg",
        "asset": "ISDASOIL/Africa/v1/carbon_organic",
        "transform": "exp10",
    },
    {
        "name": "total_c_gkg",
        "asset": "ISDASOIL/Africa/v1/carbon_total",
        "transform": "exp10",
    },
    {
        "name": "total_n_gkg",
        "asset": "ISDASOIL/Africa/v1/nitrogen_total",
        "transform": "exp100",
    },
    {
        "name": "p_extractable_ppm",
        "asset": "ISDASOIL/Africa/v1/phosphorus_extractable",
        "transform": "exp10",
    },
    {
        "name": "k_extractable_ppm",
        "asset": "ISDASOIL/Africa/v1/potassium_extractable",
        "transform": "exp10",
    },
    {
        "name": "ca_extractable_ppm",
        "asset": "ISDASOIL/Africa/v1/calcium_extractable",
        "transform": "exp10",
    },
    {
        "name": "mg_extractable_ppm",
        "asset": "ISDASOIL/Africa/v1/magnesium_extractable",
        "transform": "exp10",
    },
    {
        "name": "s_extractable_ppm",
        "asset": "ISDASOIL/Africa/v1/sulphur_extractable",
        "transform": "exp10",
    },
    {
        "name": "zn_extractable_ppm",
        "asset": "ISDASOIL/Africa/v1/zinc_extractable",
        "transform": "exp10",
    },
    {
        "name": "ph_h2o",
        "asset": "ISDASOIL/Africa/v1/ph",
        "transform": "div10",
    },
    {
        "name": "ecec_cmolkg",
        "asset": "ISDASOIL/Africa/v1/cation_exchange_capacity",
        "transform": "exp10",
    },
    {
        "name": "clay_pct",
        "asset": "ISDASOIL/Africa/v1/clay_content",
        "transform": "exp10",
    },
    {
        "name": "sand_pct",
        "asset": "ISDASOIL/Africa/v1/sand_content",
        "transform": "exp10",
    },
    {
        "name": "silt_pct",
        "asset": "ISDASOIL/Africa/v1/silt_content",
        "transform": "exp10",
    },
    {
        "name": "bulk_density",
        "asset": "ISDASOIL/Africa/v1/bulk_density",
        "transform": "div100",
    },
    {
        "name": "stone_pct",
        "asset": "ISDASOIL/Africa/v1/stone_content",
        "transform": "exp10",
    },
]


# ── 6. Build converted soil image stack ──────────────────────
soil_images = []
out_names = []

for p in params:
    raw = (
        ee.Image(p["asset"])
        .select(["mean_0_20", "mean_20_50"])
    )

    converted = (
        transform_image(raw, p["transform"])
        .rename([
            f"{p['name']}_0_20",
            f"{p['name']}_20_50",
        ])
    )

    soil_images.append(converted)

    out_names.append(f"{p['name']}_0_20")
    out_names.append(f"{p['name']}_20_50")


soil_stack = ee.Image.cat(soil_images).toFloat()


# ── 7. Area-weighted mean setup ──────────────────────────────
# Correct aggregation:
#
# mean per grid cell = sum(parameter_value × pixel_area) / sum(pixel_area)
#
# This avoids forcing the 30 m soil raster to the 5 km grid and avoids
# bilinear interpolation. It also handles the fact that raster pixels
# and grid cells do not align perfectly.

soil_projection = soil_stack.select(out_names[0]).projection()

valid_area = (
    ee.Image.pixelArea()
    .updateMask(soil_stack.select(out_names[0]).mask())
    .rename("soil_valid_area_m2")
)

weighted_images = []

for band_name in out_names:
    weighted = (
        soil_stack
        .select(band_name)
        .multiply(valid_area)
        .rename(f"{band_name}_x_area")
    )

    weighted_images.append(weighted)


weighted_stack = (
    ee.Image.cat(weighted_images)
    .addBands(valid_area)
)


# ── 8. Reduce by grid cell ───────────────────────────────────
# One reduceRegions call for all soil variables.
# This is much more ECU-efficient than exporting one variable at a time.
#
# reduceRegions applies the reducer to each feature in the collection.
# Explicit scale, CRS, and tileScale help control memory and avoid
# unintended projection defaults.
reduced = weighted_stack.reduceRegions(
    collection=grid,
    reducer=ee.Reducer.sum(),
    scale=SOIL_SCALE,
    crs=soil_projection,
    tileScale=TILE_SCALE,
)


# ── 9. Clean output table ────────────────────────────────────
def clean_feature(feature):
    cid = ee.Number(feature.get("cell_id")).toInt()

    valid_area_sum = ee.Number(
        ee.Algorithms.If(
            feature.get("soil_valid_area_m2"),
            feature.get("soil_valid_area_m2"),
            0,
        )
    )

    out_dict = ee.Dictionary({
        "cell_id": cid,
        "soil_valid_area_m2": valid_area_sum,
    })

    for band_name in out_names:
        weighted_name = f"{band_name}_x_area"

        sum_weighted = ee.Number(
            ee.Algorithms.If(
                feature.get(weighted_name),
                feature.get(weighted_name),
                0,
            )
        )

        mean_value = ee.Number(
            ee.Algorithms.If(
                valid_area_sum.gt(0),
                sum_weighted.divide(valid_area_sum),
                0,
            )
        )

        out_dict = out_dict.set(band_name, mean_value)

    return ee.Feature(None).set(out_dict)


results = reduced.map(clean_feature)


# ── 10. Export to Drive ──────────────────────────────────────
selectors = ["cell_id", "soil_valid_area_m2"] + out_names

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


# ── 11. Optional: monitor export status ──────────────────────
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