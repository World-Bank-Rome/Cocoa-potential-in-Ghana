"""
Variable inventory for Temp/assembled_dataset_grid.dta.

Reads variable names and Stata labels (metadata only), fills empty labels
from the extraction dictionaries, and tags each variable with source,
domain, dimension, unit and reference year using simple name rules.

Output: Documentation/outputs/12_variable_inventory.csv
Needs: pandas only.
"""
import re
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
DTA = ROOT / "Temp" / "assembled_dataset_grid.dta"
OUT = ROOT / "Documentation" / "outputs" / "12_variable_inventory.csv"

# Source names reused below
FDP = "Forest Data Partnership Cocoa Model 2025a (GEE), pixels with probability >= 0.90"
SPAM = "MapSPAM 2020 V2r2 (IFPRI), all technologies"
GAEZ = "FAO GAEZ v4, rainfed, high input, no CO2 fertilization (CMIP5 models MIROC-ESM-CHEM, NorESM1-M)"
ISDA = "iSDAsoil Africa v1, 30 m (GEE)"
DEM = "Copernicus DEM GLO-30 (GEE)"
CHIRPS = "CHIRPS v3 daily rainfall, summarised with wxsum over Oct-Mar season"
POWER = "NASA POWER daily T2M (0.5 deg points), summarised with wxsum over Oct-Mar season"
SPI = "Derived from CHIRPS v3 monthly totals (SPEI package, gamma fit)"
ASIS = "FAO ASIS Historical Drought Frequency, Season 1, cropland, AL30"
CMIP = "NASA NEX-GDDP-CMIP6, median of 5 models, change vs 1995-2014 (GEE)"
WPOP = "WorldPop age-sex (sat-io GEE collection)"
ILO = "ILO gridded labour market data (Yan et al. 2026, ILO WP 165), 0.005 deg"
OSM = "OpenStreetMap via Geofabrik, extract of 2026-05-09"
URCA = "FAO Urban-Rural Catchment Areas (Cattaneo et al. 2021)"
VIIRS = "VIIRS DNB annual composite V22 (NOAA/EOG, GEE)"
GHSL = "GHSL GHS-BUILT-H R2023A (JRC, GEE)"
WDPA = "WDPA current polygons, status designated/established/inscribed (GEE)"
GRID = "Analytical grid, 0.05 deg (analytical_grid_01.R)"


def gaez_window(v):
    return "2011-2040" if "y1140" in v else "2041-2070" if "y4170" in v else ""


def year_in(v):
    m = re.search(r"(19|20)\d\d", v)
    return m.group(0) if m else ""


def gaez_unit(v):
    if re.match(r"g_sc_c\d_sh", v):
        return "share 0-1"
    if re.match(r"g_sc_c\d_pct", v):
        return "percent"
    if v.startswith("g_sc_dom"):
        return "class 0-8"
    if re.match(r"g_(si|sh[123])_", v):
        return "index 0-10000"
    if re.match(r"g_(ay|od)_", v):
        return "kg DW/ha"
    return "mm"


AGE_BANDS = {"00": "0-1", "01": "1-4", "90": "90+"}


def pop_label(v):
    """pop_2025_f_15 -> 'Female population aged 15-19, 2025'."""
    year, rest = v[4:8], v[9:]
    if rest == "total":
        return f"Total population, {year}"
    sex, age = rest.split("_")
    sex = {"f": "Female", "m": "Male", "female": "Female", "male": "Male"}[sex]
    if age == "total":
        return f"{sex} population, all ages, {year}"
    band = AGE_BANDS.get(age, f"{int(age)}-{int(age) + 4}")
    return f"{sex} population aged {band}, {year}"


SOIL_NAME = {"soc_gkg": "Soil organic carbon", "total_c_gkg": "Total carbon", "total_n_gkg": "Total nitrogen",
             "p_extractable_ppm": "Extractable phosphorus", "k_extractable_ppm": "Extractable potassium",
             "ca_extractable_ppm": "Extractable calcium", "mg_extractable_ppm": "Extractable magnesium",
             "s_extractable_ppm": "Extractable sulphur", "zn_extractable_ppm": "Extractable zinc",
             "ph_h2o": "Soil pH (water)", "ecec_cmolkg": "Effective cation exchange capacity",
             "clay_pct": "Clay content", "sand_pct": "Sand content", "silt_pct": "Silt content",
             "bulk_density": "Bulk density", "stone_pct": "Stone content"}

GRID_LAB = {"estng_m": "Cell centroid UTM 30N easting (m)", "nrthng_": "Cell centroid UTM 30N northing (m)",
            "are_km2": "Cell area (km2)", "is_ntrr": "Interior cell flag (T = fully inside Ghana)",
            "cell_area_m2": "Cell area from GEE pixel sum (m2)", "lon": "Cell centroid longitude",
            "lat": "Cell centroid latitude", "elev_mean_m": "Mean elevation (m)",
            "slope_mean_deg": "Mean terrain slope (degrees)", "dem_valid_area_m2": "Area with valid DEM pixels (m2)",
            "dem_valid_share": "Share of cell with valid DEM pixels", "dem_valid_percent": "Percent of cell with valid DEM pixels"}


def soil_label(v):
    stem, depth = re.match(r"(.+)_(0_20|20_50)$", v).groups()
    return f"{SOIL_NAME[stem]}, mean {depth.replace('_', '-')} cm"


SOIL_UNIT = {"soc": "g/kg", "total": "g/kg", "ph": "pH", "ecec": "cmol(+)/kg",
             "bulk": "g/cm3", "clay": "percent", "sand": "percent",
             "silt": "percent", "stone": "percent"}

# wxsum seasonal statistics: stem -> unit. Rain vs temperature is read from the label.
WX_STEMS = {"total": "mm", "mean_mo": "mm/month", "skew": "unitless", "nobs": "days",
            "raindays": "days", "norain": "days", "dry": "days", "dry_start": "days", "dry_end": "days",
            "heat": "days", "heat_start": "days", "heat_end": "days", "heatdays": "days",
            "pct_raindays": "share 0-1", "pct_heatdays": "share 0-1",
            "gdd": "degree-days (8-32 C)", "kdd": "degree-days above 29 C"}
WX_RX = r"^(dev_|z_)?(" + "|".join(sorted(WX_STEMS, key=len, reverse=True)) + r"|mean|median|sd|var|max)_\d{4}$"
TEMP_WORDS = ("temp", "gdd", "kdd", "heat")


def wx_is_temp(label):
    return any(w in label.lower() for w in TEMP_WORDS)


def wx_unit(v, label):
    prefix, stem = re.match(WX_RX, v).groups()
    if prefix == "z_":
        return "z-score"
    if stem in WX_STEMS:
        return WX_STEMS[stem]
    if wx_is_temp(f"{v} {label}"):
        return "deg C squared" if stem == "var" else "deg C"
    return "mm squared" if stem == "var" else "mm/day"


# (regex, source, domain, dimension, unit, year, default label)
# unit/year/label may be callables of (var, label). First match wins.
RULES = [
    (r"^(_ID|_CX|_CY|cell_id|grid_id|lon|lat|estng_m|nrthng_|are_km2|is_ntrr|grid_area_km2|cell_area_km2|centroid_lon|centroid_lat|cell_easting_m|cell_northing_m|cell_interior|cell_area_m2)$",
     GRID, "0. Grid and identifiers", "Identifiers and cell geometry", "id / deg / m / km2", "", None),
    (r"^area_(m2|ha)_(2020|2023)$", FDP, "A. Cocoa production geography", "Cocoa footprint (remote sensing)",
     lambda v, l: "ha" if "_ha_" in v else "m2", lambda v, l: year_in(v),
     lambda v: f"Cocoa area ({'ha' if '_ha_' in v else 'm2'}) at FDP probability >= 0.90, {year_in(v)}"),
    (r"^spam2020_[ahpy]_coco$", SPAM, "A. Cocoa production geography", "Cocoa area, production and yield (statistical)",
     lambda v, l: {"a": "ha", "h": "ha", "p": "t", "y": "kg/ha"}[v[9]], "2020", None),
    (r"^spam2020_", SPAM, "A. Cocoa production geography", "Other crops: area, production and yield",
     lambda v, l: {"a": "ha", "h": "ha", "p": "t", "y": "kg/ha"}[v[9]], "2020", None),
    (r"^g_(si|sc|sh[123])_", GAEZ, "B. Agro-ecological potential", "Crop suitability (GAEZ)",
     lambda v, l: gaez_unit(v), lambda v, l: gaez_window(v), None),
    (r"^g_(ay|od)_", GAEZ, "B. Agro-ecological potential", "Attainable yield and output density (GAEZ)",
     lambda v, l: gaez_unit(v), lambda v, l: gaez_window(v), None),
    (r"^g_(wd|et)_", GAEZ, "B. Agro-ecological potential", "Crop water balance (GAEZ)",
     lambda v, l: gaez_unit(v), lambda v, l: gaez_window(v), None),
    (r"^(soc|total_c|total_n)_gkg_", ISDA, "B. Agro-ecological potential", "Soil organic matter and nitrogen",
     "g/kg", "static", None),
    (r"^(p|k|ca|mg|s|zn)_extractable_ppm_", ISDA, "B. Agro-ecological potential", "Soil nutrients (extractable)",
     "ppm (mg/kg)", "static", None),
    (r"^(ph_h2o|ecec_cmolkg)_", ISDA, "B. Agro-ecological potential", "Soil chemistry",
     lambda v, l: SOIL_UNIT[v.split("_")[0]], "static", None),
    (r"^(clay|sand|silt|stone)_pct_|^bulk_density_", ISDA, "B. Agro-ecological potential", "Soil texture and structure",
     lambda v, l: SOIL_UNIT[v.split("_")[0]], "static", None),
    (r"^soil_valid_area_m2$", ISDA, "B. Agro-ecological potential", "Soil (QA)", "m2", "static",
     lambda v: "Area with valid iSDAsoil pixels in cell"),
    (r"^(elev_mean_m|slope_mean_deg|dem_valid_)", DEM, "B. Agro-ecological potential", "Terrain",
     lambda v, l: "m" if "elev" in v else "degrees" if "slope" in v else "m2 / share / percent", "static", None),
    (r"^spi12_\d{4}$", SPI, "C. Climate", "Drought trend (SPI-12)", "SPI (std. dev.)",
     lambda v, l: year_in(v), None),
    (r"^(mk_|sens_slope$|trend_dir$)", SPI, "C. Climate", "Drought trend (SPI-12)",
     lambda v, l: "SPI per year" if v == "sens_slope" else "statistic / flag", "1981-2011", None),
    (r"^hdf_", ASIS, "C. Climate", "Drought recurrence (ASIS)",
     lambda v, l: {"hdf_mode_pct": "percent of seasons", "hdf_class": "class 1-7",
                   "hdf_valid_pixels": "count"}.get(v, "share 0-1"), "1984-2024", None),
    (r"^(pr|tx)_ssp(245|585)_(nt|mt)$", CMIP, "C. Climate", "Climate projections",
     lambda v, l: "percent change" if v.startswith("pr") else "deg C change",
     lambda v, l: "2021-2040" if v.endswith("nt") else "2041-2060", None),
    (WX_RX, None, "C. Climate", None, wx_unit, lambda v, l: year_in(v), None),
    (r"^pop_(2025|2030)_", WPOP, "D. People and labour", "Population by age and sex", "persons",
     lambda v, l: year_in(v),
     lambda v: pop_label(v)),
    (r"^avg_", ILO, "D. People and labour", "Labour market (employment, NEET, working-age)",
     "mean persons per 0.005-deg pixel", "2021 (census base)", None),
    (r"^road_", OSM, "E. Connectivity and markets", "Road network",
     lambda v, l: "km/km2" if "density" in v else "km" if "_km" in v else "m", "2026", None),
    (r"^(mkt_|near_mkt|dist_near_mkt|dist_cell_bnd)", OSM, "E. Connectivity and markets", "Markets",
     lambda v, l: "km" if v.endswith("_km") else "m" if v.endswith("_m") else "per 100 km2" if "dens" in v
     else "count" if v.startswith("mkt_cnt") else "id / text", "2026", None),
    (r"^urca_", URCA, "E. Connectivity and markets", "Urban-rural catchment",
     lambda v, l: "class 1-30" if v == "urca_mode_class" else "text" if "label" in v
     else "m2" if v.endswith("m2") else "km2" if v.endswith("km2") else "share 0-1" if "share" in v else "percent",
     "2015 (GHS-SMOD base)", None),
    (r"^elec_grid_km$", "GridFinder predicted MV/HV network plus OSM lines (grid.gpkg)", "F. Energy",
     "Transmission and distribution lines", "km", "2020 (GridFinder release)", None),
    (r"^dist_pp_km$", "Ghana power plants point file (17 plants)", "F. Energy", "Generation sources", "km", "n.d.", None),
    (r"^dist_solar_km$", "Grid-connected solar stations point file (21 with geometry)", "F. Energy",
     "Generation sources", "km", "n.d.", None),
    (r"^ntl_", VIIRS, "G. Economic activity and built form", "Night-time lights",
     lambda v, l: "nW/cm2/sr" if "mean_2024" in v and "cf" not in v else "m2" if "area" in v else "cloud-free obs.",
     "2024",
     lambda v: {"ntl_mean_2024": "Mean VIIRS night-time radiance, 2024",
                "ntl_valid_area_m2_2024": "Area with valid VIIRS pixels, 2024",
                "ntl_cf_cvg_mean_2024": "Mean number of cloud-free VIIRS observations, 2024"}[v]),
    (r"^ghsl_", GHSL, "G. Economic activity and built form", "Built form (building height)",
     lambda v, l: "m3" if "volume" in v else "m2" if "area" in v else "share 0-1" if "share" in v
     else "percent" if "percent" in v else "m", "2018", None),
    (r"^pa_", WDPA, "H. Environmental safeguards", "Protected areas",
     lambda v, l: {"pa_area_m2": "m2", "pa_area_ha": "ha", "pa_share": "share 0-1"}.get(v, "percent"),
     "2026 (extraction date)",
     lambda v: {"pa_area_m2": "Protected area in cell (m2)", "pa_area_ha": "Protected area in cell (ha)",
                "pa_share": "Share of cell under WDPA protection", "pa_percent": "Percent of cell under WDPA protection"}[v]),
]

GHSL_LAB = {"mean_all": "Mean building height over all valid pixels", "mean_pos": "Mean building height over built pixels",
            "max": "Maximum building height", "valid_area": "Area with valid GHSL pixels",
            "pos_area": "Area with positive building height", "pos_share": "Share of cell with positive building height",
            "pos_percent": "Percent of cell with positive building height", "volume_proxy": "Built volume proxy (height x built area)"}

NOTES = {
    "temp_collision": "Oct-Mar daily mean temperature stat; the rainfall stat of the same name was dropped at merge (name collision)",
    "rain_2024": "Rainfall stat; only survives for 2024 because 1981-2023 names collided with temperature",
    "spi": "Current file ends 2011; rerun spi_trend_11.R and the merge to extend to 2024",
    "fdp": "FDP area at p>=0.90 sums to ~3.9 Mha, about 2.5x FAO harvested area; treat as relative intensity",
    "ilo": "Mean of 0.005-deg pixels; multiply by ~100 for an approximate cell total",
    "mkt": "Name-matched OSM features include non-markets (toilets, bus stops); mkt_cnt_mktplace is the clean count",
    "gaez": "Future windows only; no 1981-2010 baseline was downloaded",
}


def note_for(v, label):
    if re.match(r"^(mean|median|sd|var|skew)_\d{4}$", v):
        return NOTES["rain_2024"] if not wx_is_temp(f"{v} {label}") else NOTES["temp_collision"]
    if re.match(r"^(spi12_|mk_|sens_slope|trend_dir)", v):
        return NOTES["spi"]
    if re.match(r"^area_(m2|ha)_", v):
        return NOTES["fdp"]
    if v.startswith("avg_"):
        return NOTES["ilo"]
    if v.startswith("mkt_cnt") and v != "mkt_cnt_mktplace":
        return NOTES["mkt"]
    if v.startswith("g_"):
        return NOTES["gaez"]
    return ""


FAMILY_RULES = [  # collapse variables that differ only by year, scenario, crop, age band, class or depth
    (r"^spam2020_([ahpy])_(?!coco$)\w+$", r"spam2020_\1_[crop]"),
    (r"(?<!spam)(19|20)\d\d", "YYYY"),
    (r"_y(1140|4170)_(mi|no)_r(45|85)$", "_[window]_[model]_[rcp]"),
    (r"^g_sc_c\d_", "g_sc_c[0-8]_"),
    (r"^pop_YYYY_(f|m)_\d\d$", "pop_YYYY_[f|m]_[age]"),
    (r"^road_(m|km)_(?!group|length|density)\w+$", r"road_\1_[type]"),
    (r"^road_(m|km)_group_\w+$", r"road_\1_group_[class]"),
    (r"^mkt_cnt_src_\w+$", "mkt_cnt_src_[layer]"),
    (r"^mkt_cnt_(?!src|mktplace)\w+$", "mkt_cnt_[type]"),
    (r"_(0_20|20_50)$", "_[depth]"),
    (r"^(pr|tx)_ssp(245|585)_(nt|mt)$", r"\1_[ssp]_[period]"),
]


def family(v):
    for rx, rep in FAMILY_RULES:
        v = re.sub(rx, rep, v)
    return v


def year_span(y):
    u = list(dict.fromkeys(y))
    if len(u) == 1:
        return u[0]
    if all(re.fullmatch(r"\d{4}", s) for s in u):
        return f"{min(u)}-{max(u)}"
    return "; ".join(u)


def write_families(inv):
    """One row per variable family, for the note's annex and the dashboard dictionary."""
    inv = inv.assign(family=inv.variable.map(family))
    years = inv.year.astype(str).replace("nan", "")
    out = (inv.assign(year=years)
           .groupby(["domain", "dimension", "family"], sort=False)
           .agg(n_vars=("variable", "size"), example_label=("label", "first"), unit=("unit", "first"),
                years=("year", year_span), source=("source", "first"))
           .reset_index())
    out = out.sort_values(["domain", "dimension"], kind="stable")  # group rows by domain for the annex
    generic = out.family.str.contains("YYYY")
    out.loc[generic, "example_label"] = out.loc[generic, "example_label"].str.replace(r"(19|20)\d\d", "[year]", regex=True)
    crop = out.family.str.contains(r"\[crop\]")
    out.loc[crop, "example_label"] = out.loc[crop, "example_label"].str.replace("Banana", "[crop]")
    out.to_csv(OUT.with_name("12b_variable_families.csv"), index=False, encoding="utf-8")
    return out


def dictionary_labels():
    labels = {}
    for f in (ROOT / "Temp").glob("*_dictionary.csv"):
        d = pd.read_csv(f)
        name = "stata_name" if "stata_name" in d else "variable"
        if name in d and "full_label" in d:
            labels.update(dict(zip(d[name], d["full_label"])))
    return labels


def main():
    labels = pd.read_stata(DTA, iterator=True).variable_labels()
    full = dictionary_labels()
    rows = []
    for v, lab in labels.items():
        for rx, src, dom, dim, unit, year, deflab in RULES:
            if re.match(rx, v):
                break
        else:
            raise ValueError(f"No rule for variable {v}")
        if src is None:  # wxsum temperature block, label decides rain vs temp
            src, dim = (CHIRPS, "Historical rainfall, Oct-Mar season") if not wx_is_temp(f"{v} {lab}") else (POWER, "Historical temperature, Oct-Mar season")
        label = full.get(v) if (not lab or len(lab) >= 79 or lab == v) and v in full else lab
        if not label or label.startswith(v[:25]):
            if deflab:
                label = deflab(v)
            elif v.startswith("ghsl_"):
                label = GHSL_LAB[next(k for k in GHSL_LAB if k in v)] + ", 2018"
            elif dom.startswith("B.") and re.search(r"_(0_20|20_50)$", v):
                label = soil_label(v)
            else:
                label = GRID_LAB.get(v, label or v)
        rows.append({
            "variable": v, "label": label, "source": src, "domain": dom, "dimension": dim,
            "unit": unit(v, lab) if callable(unit) else unit,
            "year": year(v, lab) if callable(year) else year,
            "note": note_for(v, lab),
        })
    out = pd.DataFrame(rows)
    out.to_csv(OUT, index=False, encoding="utf-8")
    print(f"{len(write_families(out))} variable families")
    print(out.groupby(["domain", "dimension"]).size().to_string())
    print(f"Wrote {OUT} ({len(out)} variables)")


if __name__ == "__main__":
    main()
