# ============================================================
# MAPSPAM Crop Statistics Extraction — Ghana Cocoa Grid
# Dataset : MAPSPAM (mapspam.info), all downloaded year releases
#           (SPAM2000, SPAM2005, SPAM2010, SPAM2017-SSA, SPAM2020, ...)
# Grid    : Temp/ghana_grid_005deg.shp (0.05 deg, cell_id key)
# Output  : Temp/mapspam_ghana_grid.dta + dictionary CSV
#
# MAPSPAM pixels (5 arc-min, ~10 km) are coarser than the 0.05 deg
# analytical grid cells. The representative statistic per cell is
# therefore computed with exactextract, which weights every source
# pixel by the exact fraction of it covered by the grid cell:
#   - Physical area / Harvested area / Production / Value of Production
#     are extensive (additive) quantities -> coverage-weighted SUM
#     (= area-apportioned share of each overlapping pixel's total).
#   - Yield is intensive (a ratio) -> coverage-weighted MEAN.
#
# Required packages (see conda env at ./env):
#   geopandas rasterio pandas exactextract
#   gdal (only for --convert-cog)
# ============================================================

import argparse
import re
import subprocess
import sys
from pathlib import Path

import geopandas as gpd
import pandas as pd
import rasterio
from exactextract import exact_extract

PROJECT_DIR = Path(__file__).resolve().parent.parent
RAW_DIR = PROJECT_DIR / "Rawdata" / "mapspam"
COG_DIR = RAW_DIR / "cog"
GRID_SHP = PROJECT_DIR / "Temp" / "ghana_grid_005deg.shp"
OUT_DTA = PROJECT_DIR / "Temp" / "mapspam_ghana_grid.dta"
OUT_DICT = PROJECT_DIR / "Temp" / "mapspam_ghana_grid_dictionary.csv"

TECH = "A"  # technology = all technologies combined

# variable code -> (meaning, unit, aggregation stat)
VARIABLES = {
    "A": ("Physical area", "ha", "sum"),
    "H": ("Harvested area", "ha", "sum"),
    "P": ("Production", "mt", "sum"),
    "Y": ("Yield", "kg/ha", "mean"),
    "V": ("Value of production", "USD", "sum"),
}

# Standard SPAM crop-code table, used only to label the dictionary and to
# report coverage. Extraction does not require a crop to be in this table.
CROP_NAMES = {
    "WHEA": "Wheat", "RICE": "Rice", "MAIZ": "Maize", "BARL": "Barley",
    "PMIL": "Pearl millet", "SMIL": "Small millet", "SORG": "Sorghum",
    "OCER": "Other cereals", "POTA": "Potato", "SWPO": "Sweet potato",
    "YAMS": "Yams", "CASS": "Cassava", "ORTS": "Other roots and tubers",
    "BEAN": "Bean", "CHIC": "Chickpea", "COWP": "Cowpea",
    "PIGE": "Pigeon pea", "LENT": "Lentil", "OPUL": "Other pulses",
    "SOYB": "Soybean", "GROU": "Groundnut", "CNUT": "Coconut",
    "OILP": "Oil palm fruit", "SUNF": "Sunflower", "RAPE": "Rapeseed",
    "SESA": "Sesame seed", "OOIL": "Other oil crops", "SUGC": "Sugarcane",
    "SUGB": "Sugar beet", "COTT": "Cotton", "OFIB": "Other fibre crops",
    "ACOF": "Arabica coffee", "RCOF": "Robusta coffee", "COCO": "Cocoa",
    "TEA": "Tea", "TOBA": "Tobacco", "BANA": "Banana", "PLNT": "Plantain",
    "TROF": "Tropical fruit", "TEMF": "Temperate fruit",
    "VEGE": "Vegetables", "REST": "Rest of crops",
}

YEAR_RE = re.compile(r"spam(?P<year>\d{4})", re.IGNORECASE)

# Standard naming (SPAM2005/2010/2017/2020): ..._{VAR}_{CROP}_{TECH}.tif
# SPAM2005 additionally inserts a redundant "T<tech>_" token before the crop
# code (e.g. "_H_TA_COCO_A.tif") -- treated as optional and ignored, since it
# always echoes the trailing TECH group.
FILE_RE = re.compile(
    r"_(?P<var>[AHPYV])_(?:T[AIHLRS]_)?(?P<crop>[A-Z]{3,4})_(?P<tech>[AIRHLS])(?:_cog)?\.tif$"
)

# SPAM2000 naming is structurally different: variable is spelled out (not a
# single letter) and technology is a suffix only for non-"all" cases (absent
# suffix means TECH == "A"). e.g. "spam2000v3r7_harvested-area_COCO_H.tif".
# Also: SPAM2000's 20-crop taxonomy does not include cocoa (COCO) at all --
# it is either absent or folded into a combined category (e.g. "OTHE").
FILE_RE_2000 = re.compile(r"_(?P<crop>[A-Z]{3,4})(?:_(?P<tech>[HILS]))?\.tif$")
VAR_WORD_MAP_2000 = {
    "harvested-area": "H", "physical-area": "A", "production": "P", "yield": "Y",
}


def convert_to_cog():
    """Convert every raw GeoTIFF to a COG using rio-cogeo (bundles its own GDAL via
    rasterio, so no separate conda GDAL install is required). DEFLATE + predictor,
    matching the create-cog skill's compression conventions."""
    COG_DIR.mkdir(parents=True, exist_ok=True)

    env_root = Path(sys.executable).parent
    scripts_dir = env_root / "Scripts" if sys.platform == "win32" else env_root
    rio = str(scripts_dir / ("rio.exe" if sys.platform == "win32" else "rio"))

    tifs = sorted(p for p in RAW_DIR.rglob("*.tif") if COG_DIR not in p.parents)
    if not tifs:
        print(f"No .tif files found under {RAW_DIR}")
        return

    for src in tifs:
        dst = COG_DIR / f"{src.stem}_cog.tif"
        if dst.exists():
            print(f"  skip (already converted): {dst.name}")
            continue

        validate = subprocess.run(
            [rio, "cogeo", "validate", str(src)], capture_output=True, text=True
        )
        if "is a valid cloud optimized GeoTIFF" in validate.stdout:
            print(f"  already a valid COG, copying as-is: {src.name}")
            dst.write_bytes(src.read_bytes())
            continue

        print(f"  converting: {src.name} -> {dst.name}")
        subprocess.run(
            [rio, "cogeo", "create", "-p", "deflate", str(src), str(dst)], check=True
        )


def parse_filename(path, year):
    """Return (variable, crop, tech) for one file, or None if it doesn't match
    any known MAPSPAM naming scheme for its year."""
    file_match = FILE_RE.search(path.name)
    if file_match:
        return file_match.group("var"), file_match.group("crop"), file_match.group("tech")

    if year == "2000":
        var_match = next((v for word, v in VAR_WORD_MAP_2000.items() if word in path.name), None)
        crop_match = FILE_RE_2000.search(path.name)
        if var_match and crop_match:
            tech = crop_match.group("tech") or "A"  # no suffix -> all technologies
            return var_match, crop_match.group("crop"), tech

    return None


def discover_rasters():
    """Find every (path, year, variable, crop) with technology == TECH."""
    search_dir = COG_DIR if any(COG_DIR.glob("*.tif")) else RAW_DIR
    print(f"Scanning for rasters in: {search_dir}")

    found = []
    unparsed = []

    for path in sorted(search_dir.rglob("*.tif")):
        year_match = YEAR_RE.search(path.name)
        if not year_match:
            unparsed.append(path.name)
            continue
        year = year_match.group("year")

        parsed = parse_filename(path, year)
        if parsed is None:
            unparsed.append(path.name)
            continue

        variable, crop, tech = parsed
        if tech != TECH:
            continue

        if variable not in VARIABLES:
            unparsed.append(path.name)
            continue

        found.append((path, year, variable, crop))

    if unparsed:
        print(f"WARNING: {len(unparsed)} file(s) did not match the naming pattern and were skipped:")
        for name in unparsed:
            print(f"  - {name}")

    if not found:
        sys.exit(f"No matching MAPSPAM rasters found under {search_dir}. Nothing to extract.")

    report_coverage(found)
    return found


def report_coverage(found):
    """Print, per year, which crops/variables were found vs. the known SPAM crop table."""
    by_year = {}
    for _, year, variable, crop in found:
        by_year.setdefault(year, {}).setdefault(variable, set()).add(crop)

    for year in sorted(by_year):
        print(f"\nYear {year}:")
        for variable in sorted(by_year[year]):
            crops = by_year[year][variable]
            known = set(CROP_NAMES)
            missing = sorted(known - crops)
            unknown = sorted(crops - known)
            label, unit, _ = VARIABLES[variable]
            print(f"  {variable} ({label}, {unit}): {len(crops)} crop file(s) found")
            if missing:
                print(f"    missing vs. standard crop table: {', '.join(missing)}")
            if unknown:
                print(f"    crop codes not in standard table (kept anyway): {', '.join(unknown)}")


def extract_all(found, grid):
    """Run exactextract per raster and assemble one wide DataFrame keyed by cell_id.

    Columns are collected first and concatenated once, rather than merged one at a
    time, since a real run covers hundreds of crop x variable x year rasters and
    repeated incremental merges fragment badly at that width."""
    cell_ids = grid["cell_id"].to_numpy()
    columns = {}
    total = len(found)

    print(f"\nExtracting {total} rasters...")
    for i, (path, year, variable, crop) in enumerate(found, start=1):
        _, _, stat = VARIABLES[variable]
        colname = f"spam{year}_{variable.lower()}_{crop.lower()}"

        result = exact_extract(
            str(path), grid, [stat], include_cols=["cell_id"], output="pandas"
        )
        columns[colname] = result.set_index("cell_id")[stat].reindex(cell_ids).to_numpy()

        if i % 25 == 0 or i == total:
            print(f"  {i}/{total} done ({colname})")

    return pd.DataFrame({"cell_id": cell_ids, **columns})


def apply_yield_missing(df, found):
    """Set yield (= production / harvested area) to missing where harvested area is 0,
    since that is yield's actual denominator and the ratio is undefined there."""
    by_year_crop = {}
    for _, year, variable, crop in found:
        by_year_crop.setdefault((year, crop), set()).add(variable)

    for (year, crop), variables in by_year_crop.items():
        yield_col = f"spam{year}_y_{crop.lower()}"
        if yield_col not in df.columns:
            continue

        denom_var = "h" if "H" in variables else ("p" if "P" in variables else None)
        if denom_var is None:
            continue

        denom_col = f"spam{year}_{denom_var}_{crop.lower()}"
        if denom_col not in df.columns:
            continue

        df.loc[df[denom_col].fillna(0) == 0, yield_col] = pd.NA

    return df


def build_dictionary(found):
    rows = [{
        "dataset": "mapspam_ghana_grid",
        "variable": "cell_id",
        "stata_label": "Grid cell identifier from Ghana 5 km reference grid",
        "full_label": "Grid cell identifier from Ghana 5 km reference grid",
    }]

    seen = set()
    for _, year, variable, crop in found:
        colname = f"spam{year}_{variable.lower()}_{crop.lower()}"
        if colname in seen:
            continue
        seen.add(colname)

        label, unit, stat = VARIABLES[variable]
        crop_name = CROP_NAMES.get(crop, f"{crop} (unmapped -- verify)")
        stat_desc = "area-apportioned sum" if stat == "sum" else "coverage-weighted mean"

        full_label = f"{label} ({unit}) for {crop_name}, SPAM{year}, all technologies, {stat_desc} per grid cell"
        rows.append({
            "dataset": "mapspam_ghana_grid",
            "variable": colname,
            "stata_label": full_label[:80],
            "full_label": full_label,
        })

    return pd.DataFrame(rows)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--convert-cog", action="store_true",
                         help="Convert raw GeoTIFFs in Rawdata/mapspam to COGs before extracting")
    args = parser.parse_args()

    if args.convert_cog:
        convert_to_cog()

    found = discover_rasters()

    grid = gpd.read_file(GRID_SHP)[["cell_id", "geometry"]]

    with rasterio.open(found[0][0]) as src:
        raster_crs = src.crs
    if grid.crs != raster_crs:
        print(f"Reprojecting grid from {grid.crs} to {raster_crs}")
        grid = grid.to_crs(raster_crs)

    df = extract_all(found, grid)
    df = apply_yield_missing(df, found)

    extensive_cols = [c for c in df.columns if c != "cell_id"
                       and re.match(r"spam\d{4}_[ahpv]_", c)]
    df[extensive_cols] = df[extensive_cols].fillna(0)

    assert df["cell_id"].is_unique, "Duplicate cell_id in output -- merge will fail"
    assert len(df) == len(grid), "Row count does not match grid feature count"

    df.to_stata(OUT_DTA, write_index=False, version=118)
    print(f"\nWrote {OUT_DTA} ({len(df)} rows, {len(df.columns)} columns)")

    dictionary = build_dictionary(found)
    dictionary.to_csv(OUT_DICT, index=False)
    print(f"Wrote {OUT_DICT} ({len(dictionary)} rows)")


if __name__ == "__main__":
    main()
