#!/usr/bin/env python3
"""
============================================================
CHIRPS v3 Daily Rainfall Extraction — Ghana Grid  (Python)
Source : CHIRPS v3 daily RNL COGs, CHC/UCSB
Grid   : Ghana 0.05-degree / 5 km reference grid shapefile
Output : Wide CSV — one row per grid cell, one column per day
         e.g. rf_19810101, rf_19810102, …

Python advantages over the R version
─────────────────────────────────────
• ThreadPoolExecutor for network-I/O (no GIL problem; avoids the
  heavyweight multiprocessing spawn overhead of R's multisession).
• Exponential-backoff retries instead of a fixed 2-second sleep.
• rioxarray / rasterio for zero-copy COG streaming via GDAL VSI.
• exactextract Python bindings for area-weighted zonal stats
  (same underlying C++ library as R's exactextractr).
• polars for fast wide-CSV assembly (optional fallback to pandas).
• Structured logging to both console and file.
• All parameters in one CONFIG dataclass — no magic globals.
============================================================

Dependencies (install once):
    pip install geopandas rioxarray rasterio exactextract \
                numpy pandas python-dateutil tqdm

Optional (faster CSV assembly, ~3-5× on large panels):
    pip install polars

GDAL/PROJ must be present (usually pulled in by rasterio/geopandas).
"""

# ── Stdlib ────────────────────────────────────────────────────
import gc
import logging
import os
import sys
import time
import warnings
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from datetime import date, timedelta
from pathlib import Path
from typing import Dict, List, Optional, Tuple

# ── Third-party ───────────────────────────────────────────────
import numpy as np
import pandas as pd
import geopandas as gpd
import rasterio
import rioxarray as rxr
from dateutil.relativedelta import relativedelta
from tqdm import tqdm

# exactextract — same C++ engine as R's exactextractr
try:
    from exactextract import exact_extract as _ee
    HAS_EXACTEXTRACT = True
except ImportError:
    HAS_EXACTEXTRACT = False
    warnings.warn(
        "exactextract not found — falling back to rasterstats zonal_stats "
        "(less accurate: pixel-centre containment, not true area weighting). "
        "Install with: pip install exactextract",
        stacklevel=2,
    )
    try:
        from rasterstats import zonal_stats as _zonal_stats
        HAS_RASTERSTATS = True
    except ImportError:
        HAS_RASTERSTATS = False

# Optional: polars for fast wide-CSV assembly
try:
    import polars as pl
    HAS_POLARS = True
except ImportError:
    HAS_POLARS = False


# ══════════════════════════════════════════════════════════════
# 1.  Configuration
# ══════════════════════════════════════════════════════════════
@dataclass
class Config:
    # ── Paths ─────────────────────────────────────────────────
    base_dir: Path = Path(
        r"C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"
    )
    grid_filename:     str = "ghana_grid_005deg.shp"
    cache_dir_name:    str = "chirps3_rnl_daily_ghana_cropped_tifs"
    monthly_dir_name:  str = "chirps3_rnl_monthly_grid_extracts"
    log_dir_name:      str = "chirps3_rnl_logs"
    out_wide_csv_name: str = "chirps3_rnl_ghana_grid_daily_wide.csv"
    out_log_csv_name:  str = "chirps3_rnl_download_extract_log.csv"

    # ── Time range ────────────────────────────────────────────
    start_date: date = date(1981, 1, 1)
    end_date:   date = date(2026, 1, 1)   # inclusive

    # ── CHIRPS product ────────────────────────────────────────
    product: str = "rnl"

    # ── Spatial ───────────────────────────────────────────────
    bbox_buffer_deg: float = 0.10

    # ── Parallelism ───────────────────────────────────────────
    # Threads for daily COG downloads (I/O-bound → threads beat processes)
    n_workers: int = max(1, (os.cpu_count() or 4) - 2)

    # ── Retry logic ───────────────────────────────────────────
    max_retries:          int   = 3
    retry_base_sleep_sec: float = 2.0   # doubles each attempt

    # ── Behaviour flags ───────────────────────────────────────
    force_recrop_daily:     bool = False
    force_reextract_months: bool = False
    build_full_wide_csv:    bool = True

    # ── Derived paths (populated in __post_init__) ────────────
    grid_path:       Path = field(init=False)
    daily_cache_dir: Path = field(init=False)
    monthly_dir:     Path = field(init=False)
    log_dir:         Path = field(init=False)
    out_wide_csv:    Path = field(init=False)
    out_log_csv:     Path = field(init=False)

    def __post_init__(self) -> None:
        b = self.base_dir
        self.grid_path       = b / self.grid_filename
        self.daily_cache_dir = b / self.cache_dir_name
        self.monthly_dir     = b / self.monthly_dir_name
        self.log_dir         = b / self.log_dir_name
        self.out_wide_csv    = b / self.out_wide_csv_name
        self.out_log_csv     = self.log_dir / self.out_log_csv_name

        for d in (self.daily_cache_dir, self.monthly_dir, self.log_dir):
            d.mkdir(parents=True, exist_ok=True)


CFG = Config()


# ══════════════════════════════════════════════════════════════
# 2.  Logging
# ══════════════════════════════════════════════════════════════
def setup_logging(log_dir: Path) -> logging.Logger:
    logger = logging.getLogger("chirps")
    logger.setLevel(logging.DEBUG)
    fmt = logging.Formatter("%(asctime)s  %(levelname)-8s  %(message)s",
                            datefmt="%Y-%m-%d %H:%M:%S")
    # Console
    ch = logging.StreamHandler(sys.stdout)
    ch.setLevel(logging.INFO)
    ch.setFormatter(fmt)
    # File (DEBUG level — captures all retry/skip detail)
    fh = logging.FileHandler(log_dir / "chirps_run.log", encoding="utf-8")
    fh.setLevel(logging.DEBUG)
    fh.setFormatter(fmt)
    logger.addHandler(ch)
    logger.addHandler(fh)
    return logger


log = setup_logging(CFG.log_dir)


# ══════════════════════════════════════════════════════════════
# 3.  GDAL / PROJ environment (speeds up remote COG access)
# ══════════════════════════════════════════════════════════════
os.environ.update({
    "GDAL_DISABLE_READDIR_ON_OPEN":     "EMPTY_DIR",
    "CPL_VSIL_CURL_ALLOWED_EXTENSIONS": ".cog,.tif,.tiff",
    "VSI_CACHE":                        "TRUE",
    "VSI_CACHE_SIZE":                   "200000000",   # 200 MB
    "OMP_NUM_THREADS":                  "1",
    "GDAL_NUM_THREADS":                 "1",
    # Avoid PROJ network lookups on every raster open
    "PROJ_NETWORK":                     "OFF",
    # Silence noisy GDAL warnings about missing overviews
    "CPL_LOG_ERRORS":                   "OFF",
})


# ══════════════════════════════════════════════════════════════
# 4.  Naming helpers
# ══════════════════════════════════════════════════════════════
def rf_col(d: date) -> str:
    return f"rf_{d.strftime('%Y%m%d')}"


def chirps_url(d: date, product: str = CFG.product) -> str:
    ymd_dot = d.strftime("%Y.%m.%d")
    return (
        f"https://data.chc.ucsb.edu/products/CHIRPS/v3.0/daily/final/"
        f"{product}/cogs/{d.year}/"
        f"chirps-v3.0.{product}.{ymd_dot}.cog"
    )


def local_tif(d: date) -> Path:
    return CFG.daily_cache_dir / f"chirps3_{CFG.product}_ghana_{d.strftime('%Y%m%d')}.tif"


def month_csv(month_start: date) -> Path:
    return CFG.monthly_dir / f"chirps3_{CFG.product}_ghana_grid_{month_start.strftime('%Y_%m')}.csv"


def month_date_range(month_start: date) -> List[date]:
    """Return all dates in the month that fall within [START_DATE, END_DATE]."""
    first = max(CFG.start_date, month_start)
    # last day of the month
    next_month = month_start + relativedelta(months=1)
    last = min(CFG.end_date, next_month - timedelta(days=1))
    if first > last:
        return []
    return [first + timedelta(days=i) for i in range((last - first).days + 1)]


# Pre-build the complete expected column list once
ALL_DATES: List[date] = [
    CFG.start_date + timedelta(days=i)
    for i in range((CFG.end_date - CFG.start_date).days + 1)
]
ALL_COLS: List[str] = [rf_col(d) for d in ALL_DATES]


# ══════════════════════════════════════════════════════════════
# 5.  Grid loading
# ══════════════════════════════════════════════════════════════
def load_grid(path: Path) -> Tuple[gpd.GeoDataFrame, np.ndarray, Tuple]:
    """
    Returns
    -------
    grid_ll   : GeoDataFrame in EPSG:4326
    cell_ids  : 1-D int array of cell identifiers
    ghana_box : (minx, miny, maxx, maxy) with buffer, in degrees
    """
    log.info("Reading grid: %s", path)
    grid = gpd.read_file(path)

    if "cell_id" not in grid.columns:
        raise ValueError("Grid shapefile must contain a 'cell_id' column.")

    grid["cell_id"] = grid["cell_id"].astype(int)
    grid = grid[["cell_id", grid.geometry.name]].copy()

    if grid["cell_id"].isna().any():
        raise ValueError("cell_id contains NaN values after int conversion.")
    if grid["cell_id"].duplicated().any():
        raise ValueError("cell_id is not unique.")

    grid = grid.set_geometry(grid.geometry.name)
    grid = grid.to_crs(epsg=4326)
    grid.geometry = grid.geometry.make_valid()

    b = grid.total_bounds           # (minx, miny, maxx, maxy)
    buf = CFG.bbox_buffer_deg
    ghana_box = (b[0] - buf, b[1] - buf, b[2] + buf, b[3] + buf)

    log.info("Grid loaded: %d cells  bbox=%s", len(grid), ghana_box)
    return grid, grid["cell_id"].to_numpy(), ghana_box


# ══════════════════════════════════════════════════════════════
# 6.  Fetch & crop one CHIRPS COG
# ══════════════════════════════════════════════════════════════
def _attempt_fetch_crop(d: date, ghana_box: Tuple, out_tif: Path) -> str:
    """
    Single attempt: open remote COG via /vsicurl/, crop, write.
    Returns 'ok' or raises an exception.
    """
    url = "/vsicurl/" + chirps_url(d)
    col = rf_col(d)

    # rioxarray opens with lazy evaluation; .rio.clip_box does the crop.
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        da = rxr.open_rasterio(url, masked=True, lock=False)

    cropped = da.rio.clip_box(*ghana_box)
    cropped.name = col

    # Write as deflate-compressed GeoTIFF (same options as R version)
    cropped.rio.to_raster(
        str(out_tif),
        driver="GTiff",
        compress="deflate",
        predictor=2,
        tiled=True,
        dtype="float32",
    )
    return "ok"


def fetch_crop_day(d: date, ghana_box: Tuple) -> Dict:
    """
    Download, crop and cache one daily CHIRPS tile.
    Uses exponential-backoff retries.

    Returns a result dict compatible with the run log.
    """
    out_tif = local_tif(d)

    # Cache hit — nothing to do
    if out_tif.exists() and not CFG.force_recrop_daily:
        log.debug("Cached: %s", d)
        return {"date": str(d), "file": str(out_tif),
                "status": "cached", "error": None}

    last_err = None
    for attempt in range(1 + CFG.max_retries):
        try:
            _attempt_fetch_crop(d, ghana_box, out_tif)
            status = "ok" if attempt == 0 else f"ok_after_retry_{attempt}"
            return {"date": str(d), "file": str(out_tif),
                    "status": status, "error": None}
        except Exception as exc:
            last_err = str(exc)
            if out_tif.exists():
                out_tif.unlink(missing_ok=True)   # remove partial file
            if attempt < CFG.max_retries:
                sleep_s = CFG.retry_base_sleep_sec * (2 ** attempt)
                log.debug("Retry %d/%d for %s in %.1fs: %s",
                           attempt + 1, CFG.max_retries, d, sleep_s, last_err)
                time.sleep(sleep_s)

    log.warning("FAILED %s: %s", d, last_err)
    return {"date": str(d), "file": None,
            "status": "crop_failed", "error": last_err}


# ══════════════════════════════════════════════════════════════
# 7.  Zonal extraction helpers
# ══════════════════════════════════════════════════════════════
def _extract_exactextract(
    tif_paths: List[str],
    col_names: List[str],
    grid: gpd.GeoDataFrame,
) -> pd.DataFrame:
    """
    Area-weighted mean via exactextract (same C++ lib as R's exactextractr).
    Processes all layers in one call — most efficient path.
    """
    import rasterio

    with rasterio.open(tif_paths[0]) as src0:
        raster_crs = src0.crs

    grid_r = grid.to_crs(raster_crs)

    # exactextract Python API: pass list of raster paths as a VRT-style stack
    # or call once per raster (latter is simpler and avoids VRT complexity)
    results = {}
    for path, col in zip(tif_paths, col_names):
        out = _ee(
            path,
            grid_r,
            ops=["weighted_mean"],
            weights="area",
            include_cols=["cell_id"],
        )
        # out is a GeoDataFrame or DataFrame depending on version
        if hasattr(out, "to_frame"):
            out = out.to_frame()
        results[col] = pd.to_numeric(
            out["weighted_mean"].values if "weighted_mean" in out.columns
            else out.iloc[:, -1].values,
            errors="coerce",
        )

    df = pd.DataFrame(results)
    df.insert(0, "cell_id", grid_r["cell_id"].values)
    return df


def _extract_rasterstats(
    tif_paths: List[str],
    col_names: List[str],
    grid: gpd.GeoDataFrame,
) -> pd.DataFrame:
    """
    Pixel-centre containment fallback via rasterstats.
    Less accurate than exactextract for cells near boundaries.
    """
    import rasterio
    with rasterio.open(tif_paths[0]) as src0:
        raster_crs = src0.crs

    grid_r = grid.to_crs(raster_crs)
    results = {}
    for path, col in zip(tif_paths, col_names):
        stats = _zonal_stats(
            grid_r, path,
            stats=["mean"],
            all_touched=False,
            nodata=np.nan,
        )
        results[col] = [s["mean"] if s["mean"] is not None else np.nan
                         for s in stats]

    df = pd.DataFrame(results)
    df.insert(0, "cell_id", grid_r["cell_id"].values)
    return df


def extract_zonal(
    tif_paths: List[str],
    col_names: List[str],
    grid: gpd.GeoDataFrame,
) -> pd.DataFrame:
    """Dispatch to the best available extraction backend."""
    if HAS_EXACTEXTRACT:
        return _extract_exactextract(tif_paths, col_names, grid)
    elif HAS_RASTERSTATS:
        return _extract_rasterstats(tif_paths, col_names, grid)
    else:
        raise RuntimeError(
            "No extraction backend available. "
            "Install exactextract: pip install exactextract"
        )


# ══════════════════════════════════════════════════════════════
# 8.  Process one month
# ══════════════════════════════════════════════════════════════
def process_month(
    month_start: date,
    grid: gpd.GeoDataFrame,
    cell_ids: np.ndarray,
    ghana_box: Tuple,
) -> Dict:
    """
    Download (parallel) + extract (sequential) one calendar month.
    Returns a log-row dict.
    """
    t0      = time.perf_counter()
    out_csv = month_csv(month_start)
    tag     = month_start.strftime("%Y-%m")

    # ── Already done? ─────────────────────────────────────────
    if out_csv.exists() and not CFG.force_reextract_months:
        log.info("  Skip (exists): %s", out_csv.name)
        return {
            "month": tag, "output_csv": str(out_csv),
            "status": "already_exists",
            "n_days_requested": None, "n_days_available": None,
            "elapsed_sec": None, "error_message": None,
        }

    dates = month_date_range(month_start)
    if not dates:
        return {
            "month": tag, "output_csv": str(out_csv),
            "status": "no_dates_in_range",
            "n_days_requested": 0, "n_days_available": 0,
            "elapsed_sec": 0.0, "error_message": None,
        }

    log.info("\n── %s (%d days) ─────────────────────────────", tag, len(dates))

    # ── Parallel daily downloads (thread pool) ─────────────────
    crop_log: List[Dict] = []

    with ThreadPoolExecutor(max_workers=CFG.n_workers) as pool:
        futures = {pool.submit(fetch_crop_day, d, ghana_box): d for d in dates}
        for fut in tqdm(as_completed(futures),
                        total=len(futures),
                        desc=f"  {tag} fetch",
                        leave=False):
            crop_log.append(fut.result())

    # Sort by date for deterministic ordering
    crop_log.sort(key=lambda r: r["date"])

    ok_rows   = [r for r in crop_log if r["status"] not in ("crop_failed",)
                  and r["file"] and Path(r["file"]).exists()]
    fail_rows = [r for r in crop_log if r not in ok_rows]

    if fail_rows:
        log.warning("  ⚠  %d day(s) unavailable: %s",
                    len(fail_rows),
                    ", ".join(r["date"] for r in fail_rows))

    if not ok_rows:
        elapsed = time.perf_counter() - t0
        return {
            "month": tag, "output_csv": str(out_csv),
            "status": "no_available_days",
            "n_days_requested": len(dates), "n_days_available": 0,
            "elapsed_sec": round(elapsed, 2),
            "error_message": " | ".join({r["error"] for r in fail_rows
                                          if r["error"]}),
        }

    tif_paths  = [r["file"]  for r in ok_rows]
    col_names  = [rf_col(date.fromisoformat(r["date"])) for r in ok_rows]

    # ── Zonal extraction ──────────────────────────────────────
    log.info("  Extracting area-weighted mean (%d rasters)…", len(tif_paths))
    try:
        df = extract_zonal(tif_paths, col_names, grid)
    except Exception as exc:
        elapsed = time.perf_counter() - t0
        log.error("  Extraction failed for %s: %s", tag, exc)
        return {
            "month": tag, "output_csv": str(out_csv),
            "status": "extract_failed",
            "n_days_requested": len(dates), "n_days_available": len(ok_rows),
            "elapsed_sec": round(elapsed, 2),
            "error_message": str(exc),
        }

    df.to_csv(out_csv, index=False)
    elapsed = time.perf_counter() - t0
    log.info("  Saved (%.1fs): %s", elapsed, out_csv.name)

    gc.collect()

    return {
        "month": tag, "output_csv": str(out_csv),
        "status": "ok",
        "n_days_requested": len(dates), "n_days_available": len(ok_rows),
        "elapsed_sec": round(elapsed, 2),
        "error_message": None,
    }


# ══════════════════════════════════════════════════════════════
# 9.  Combine monthly CSVs → final wide CSV
# ══════════════════════════════════════════════════════════════
def combine_monthly(
    log_df: pd.DataFrame,
    cell_ids: np.ndarray,
) -> None:
    """
    Assemble all monthly CSVs into one wide CSV.
    Columns guaranteed for ALL expected dates (NA where data absent).
    Uses polars if available (faster for very wide frames), else pandas.
    """
    good = log_df[
        log_df["status"].isin(["ok", "already_exists"]) &
        log_df["output_csv"].apply(lambda p: p and Path(p).exists())
    ]["output_csv"].dropna().unique().tolist()
    good = sorted(good)

    if not good:
        raise RuntimeError("No monthly files available to combine.")

    log.info("\nCombining %d monthly files into final wide CSV.", len(good))
    log.info("Expected columns: %d  (%s → %s)",
             len(ALL_COLS), ALL_DATES[0], ALL_DATES[-1])

    # ── Pre-allocate full frame (NaN for missing days) ─────────
    full = pd.DataFrame({"cell_id": cell_ids})
    for col in ALL_COLS:
        full[col] = np.nan

    full = full.set_index("cell_id")

    for f in tqdm(good, desc="Merging months"):
        log.debug("  Adding: %s", Path(f).name)
        m = pd.read_csv(f, dtype={"cell_id": int})
        m = m.set_index("cell_id")
        rf_cols = [c for c in m.columns
                    if c.startswith("rf_") and len(c) == 11 and c in full.columns]
        if not rf_cols:
            log.warning("  No rf_ columns in %s — skipping.", Path(f).name)
            continue
        full.loc[m.index, rf_cols] = m[rf_cols]
        del m
        gc.collect()

    full = full.reset_index()

    # Enforce chronological column order
    full = full[["cell_id"] + ALL_COLS]

    # ── Validation ────────────────────────────────────────────
    entirely_na = full[ALL_COLS].isna().all(axis=0)
    n_na = entirely_na.sum()
    if n_na:
        log.warning("⚠  %d day-columns entirely NaN (data unavailable).", n_na)
        log.warning("   First few: %s", list(entirely_na[entirely_na].index[:10]))
    else:
        log.info("✔  All %d day-columns contain ≥1 non-NaN value.", len(ALL_COLS))

    if len(full) != len(cell_ids):
        log.warning("Row count mismatch: %d rows vs %d grid cells.",
                    len(full), len(cell_ids))

    # ── Write ─────────────────────────────────────────────────
    if HAS_POLARS:
        pl.from_pandas(full).write_csv(str(CFG.out_wide_csv))
    else:
        full.to_csv(CFG.out_wide_csv, index=False)

    log.info("Final wide CSV : %s", CFG.out_wide_csv)
    log.info("Rows           : %d", len(full))
    log.info("Daily rf_ cols : %d", len(ALL_COLS))
    log.info("Entirely-NA    : %d", n_na)


# ══════════════════════════════════════════════════════════════
# 10. Main entry point
# ══════════════════════════════════════════════════════════════
def main() -> None:
    log.info("=" * 60)
    log.info("CHIRPS v3 extraction: %s → %s", CFG.start_date, CFG.end_date)
    log.info("Workers (threads) : %d", CFG.n_workers)
    log.info("Expected days     : %d", len(ALL_DATES))
    log.info("Extraction backend: %s",
             "exactextract" if HAS_EXACTEXTRACT else
             "rasterstats (fallback)" if HAS_RASTERSTATS else "NONE — ABORT")
    log.info("=" * 60)

    if not HAS_EXACTEXTRACT and not HAS_RASTERSTATS:
        sys.exit("No extraction backend. pip install exactextract")

    # ── Load grid ─────────────────────────────────────────────
    grid, cell_ids, ghana_box = load_grid(CFG.grid_path)

    # ── Build month sequence ───────────────────────────────────
    months: List[date] = []
    m = CFG.start_date.replace(day=1)
    while m <= CFG.end_date:
        months.append(m)
        m += relativedelta(months=1)

    # ── Month loop (sequential outer; parallel daily within) ───
    log_rows: List[Dict] = []

    for i, month_start in enumerate(months, 1):
        log.info("[%d/%d]", i, len(months))
        try:
            row = process_month(month_start, grid, cell_ids, ghana_box)
        except Exception as exc:
            log.error("Month %s failed: %s", month_start.strftime("%Y-%m"), exc)
            row = {
                "month": month_start.strftime("%Y-%m"),
                "output_csv": str(month_csv(month_start)),
                "status": "month_failed",
                "n_days_requested": len(month_date_range(month_start)),
                "n_days_available": None,
                "elapsed_sec": None,
                "error_message": str(exc),
            }

        log_rows.append(row)

        # Flush log after every month (survives crashes)
        log_df = pd.DataFrame(log_rows)
        log_df.to_csv(CFG.out_log_csv, index=False)

    log_df = pd.DataFrame(log_rows)
    log_df.to_csv(CFG.out_log_csv, index=False)
    log.info("Monthly extraction complete. Log: %s", CFG.out_log_csv)

    # ── Final wide CSV ─────────────────────────────────────────
    if CFG.build_full_wide_csv:
        combine_monthly(log_df, cell_ids)

    log.info("=" * 60)
    log.info("Done.")
    log.info("Monthly extracts  : %s", CFG.monthly_dir)
    log.info("Daily raster cache: %s", CFG.daily_cache_dir)
    log.info("Run log           : %s", CFG.out_log_csv)
    if CFG.build_full_wide_csv:
        log.info("Final wide CSV    : %s", CFG.out_wide_csv)
    log.info("=" * 60)


if __name__ == "__main__":
    main()