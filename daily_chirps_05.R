# ============================================================
# CHIRPS v3 Daily Rainfall Extraction — Ghana Grid
# Source : CHIRPS v3 daily RNL COGs, CHC/UCSB
# Grid   : Ghana 0.05 degree / 5 km reference grid shapefile
# Output : wide CSV, one row per grid cell, one column per day
#          e.g. rf_19810101, rf_19810102, ...
#
# Strategy:
#  - Directly access CHIRPS v3 daily RNL COGs from CHC via /vsicurl/
#  - Cache Ghana-cropped daily rasters locally (skip if already on disk)
#  - Process month-by-month; parallel daily downloads within each month
#  - Area-weighted mean rainfall per grid cell via exactextractr
#  - Checkpoint monthly CSVs; resume-safe
#  - Combine into final wide CSV with ALL days pre-allocated (NAs for
#    any dates that could not be retrieved → guaranteed no-gaps output)
# ============================================================


# ── 0. Packages ──────────────────────────────────────────────
packages <- c(
  "sf", "terra", "exactextractr",
  "data.table", "lubridate", "stringr",
  "future", "future.apply", "curl", "parallel"
)

to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install)

invisible(lapply(packages, library, character.only = TRUE))

# BUG FIX: dplyr was used in §3 (mutate/select) but never loaded.
# Replaced with data.table / base R equivalents below — no dplyr needed.

sf::sf_use_s2(FALSE)
options(timeout = 7200)

# GDAL / curl settings for remote COG access.
# OMP/GDAL threads are kept at 1 here; our own parallelism is at the
# R process level via future::multisession, which avoids thread over-
# subscription (N_DAILY_WORKERS R sessions × 1 GDAL thread each).
Sys.setenv(
  GDAL_DISABLE_READDIR_ON_OPEN   = "EMPTY_DIR",
  CPL_VSIL_CURL_ALLOWED_EXTENSIONS = ".cog,.tif,.tiff",
  VSI_CACHE                      = "TRUE",
  VSI_CACHE_SIZE                 = "200000000",   # 200 MB VSI cache
  OMP_NUM_THREADS                = "1",
  GDAL_NUM_THREADS               = "1",
  R_GDAL_NUM_THREADS             = "1"
)


# ── 1. Paths ─────────────────────────────────────────────────
base_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"

grid_path        <- file.path(base_dir, "ghana_grid_005deg.shp")
daily_cache_dir  <- file.path(base_dir, "chirps3_rnl_daily_ghana_cropped_tifs")
monthly_dir      <- file.path(base_dir, "chirps3_rnl_monthly_grid_extracts")
log_dir          <- file.path(base_dir, "chirps3_rnl_logs")

for (d in c(daily_cache_dir, monthly_dir, log_dir)) {
  dir.create(d, recursive = TRUE, showWarnings = FALSE)
}

out_wide_csv <- file.path(base_dir, "chirps3_rnl_ghana_grid_daily_wide.csv")
out_log_csv  <- file.path(log_dir,  "chirps3_rnl_download_extract_log.csv")


# ── 2. Parameters ────────────────────────────────────────────
PRODUCT    <- "rnl"

# BUG FIX: was "2024-12-31"; corrected to cover the requested panel.
START_DATE <- as.Date("1981-01-01")
END_DATE   <- as.Date("2026-01-01")

# Testing window (comment out the two lines above and uncomment below):
# START_DATE <- as.Date("1981-01-01")
# END_DATE   <- as.Date("1981-01-31")

BBOX_BUFFER_DEG <- 0.10

# PERFORMANCE FIX: set workers once here; the plan is initialised once
# globally (see §4) rather than rebuilt for every month.
# Defaults to (logical cores - 2), minimum 1. Tune as needed.
N_DAILY_WORKERS <- max(1L, parallel::detectCores() - 2L)

# Retry failed daily downloads once before marking as failed.
MAX_RETRIES <- 1L

# Recompute flags — set to TRUE to force re-download / re-extraction.
FORCE_RECROP_DAILY     <- FALSE
FORCE_REEXTRACT_MONTHS <- FALSE

BUILD_FULL_WIDE_CSV <- TRUE


# ── 3. Read grid ─────────────────────────────────────────────
grid <- sf::st_read(grid_path, quiet = FALSE)

if (!"cell_id" %in% names(grid)) {
  stop("The grid shapefile does not contain a 'cell_id' column.")
}

# BUG FIX: dplyr::mutate + dplyr::select replaced with base R / sf ops.
grid$cell_id <- as.integer(grid$cell_id)
grid         <- grid[, c("cell_id", attr(grid, "sf_column"))]   # keep cell_id + geometry only

if (any(is.na(grid$cell_id))) {
  stop("Some grid cell_id values became NA after integer conversion.")
}
if (anyDuplicated(grid$cell_id) > 0) {
  stop("cell_id is not unique in the grid.")
}

grid     <- sf::st_make_valid(grid)
grid_ll  <- sf::st_transform(grid, 4326)
cell_ids <- grid_ll$cell_id

bb <- sf::st_bbox(grid_ll)
ghana_ext <- terra::ext(
  as.numeric(bb["xmin"]) - BBOX_BUFFER_DEG,
  as.numeric(bb["xmax"]) + BBOX_BUFFER_DEG,
  as.numeric(bb["ymin"]) - BBOX_BUFFER_DEG,
  as.numeric(bb["ymax"]) + BBOX_BUFFER_DEG
)


# ── 4. Global future plan (set ONCE, not per month) ──────────
# BUG FIX: original code called future::plan(multisession) and
# future::plan(sequential) inside crop_days_for_month(), meaning
# ~540 worker-pool startups/teardowns across all months. Now the
# plan is set here and left open for the entire run.
if (N_DAILY_WORKERS > 1L) {
  future::plan(future::multisession, workers = N_DAILY_WORKERS)
  message("Parallel plan: multisession with ", N_DAILY_WORKERS, " workers.")
} else {
  future::plan(future::sequential)
  message("Parallel plan: sequential (N_DAILY_WORKERS = 1).")
}

on.exit(future::plan(future::sequential), add = TRUE)   # clean up on exit/error


# ── 5. Helper functions ──────────────────────────────────────
rf_name <- function(date) paste0("rf_", format(date, "%Y%m%d"))

build_chirps_url <- function(date, product = PRODUCT) {
  y       <- format(date, "%Y")
  ymd_dot <- format(date, "%Y.%m.%d")
  paste0(
    "https://data.chc.ucsb.edu/products/CHIRPS/v3.0/daily/final/",
    product, "/cogs/", y,
    "/chirps-v3.0.", product, ".", ymd_dot, ".cog"
  )
}

local_daily_tif <- function(date) {
  file.path(
    daily_cache_dir,
    paste0("chirps3_", PRODUCT, "_ghana_", format(date, "%Y%m%d"), ".tif")
  )
}

month_csv_path <- function(month_date) {
  file.path(
    monthly_dir,
    paste0("chirps3_", PRODUCT, "_ghana_grid_", format(month_date, "%Y_%m"), ".csv")
  )
}

month_date_sequence <- function(month_date) {
  month_date  <- as.Date(month_date)
  month_start <- max(START_DATE, month_date)
  month_end   <- min(
    END_DATE,
    lubridate::ceiling_date(month_date, "month") - lubridate::days(1)
  )
  seq.Date(month_start, month_end, by = "day")
}

# Pre-build the FULL expected column list — used later to guarantee
# every day appears in the output even if its data never arrived.
all_expected_dates <- seq.Date(START_DATE, END_DATE, by = "day")
all_expected_cols  <- rf_name(all_expected_dates)


# ── 6. Crop/cache one daily CHIRPS COG ───────────────────────
# PERFORMANCE FIX: removed url_exists() HEAD check. That was an extra
# network round-trip per day (~16,000+ requests over the full panel).
# We simply try to open the file and treat any terra error as a failure.
fetch_crop_day <- function(date) {
  
  date    <- as.Date(date)
  out_tif <- local_daily_tif(date)
  
  # Already on disk — no download needed.
  if (file.exists(out_tif) && !FORCE_RECROP_DAILY) {
    return(data.table::data.table(
      date   = as.character(date),
      file   = out_tif,
      status = "cached",
      error  = NA_character_
    ))
  }
  
  url     <- build_chirps_url(date)
  vsi_url <- paste0("/vsicurl/", url)
  
  attempt <- function() {
    tryCatch(
      {
        r       <- terra::rast(vsi_url)
        r_crop  <- terra::crop(r, ghana_ext, snap = "out")
        names(r_crop) <- rf_name(date)
        
        terra::writeRaster(
          r_crop, out_tif,
          overwrite = TRUE,
          gdal = c("COMPRESS=DEFLATE", "PREDICTOR=2", "TILED=YES")
        )
        
        data.table::data.table(
          date   = as.character(date),
          file   = out_tif,
          status = "ok",
          error  = NA_character_
        )
      },
      error = function(e) {
        # Clean up a potentially partial/corrupt file.
        if (file.exists(out_tif)) file.remove(out_tif)
        data.table::data.table(
          date   = as.character(date),
          file   = NA_character_,
          status = "crop_failed",
          error  = conditionMessage(e)
        )
      }
    )
  }
  
  res <- attempt()
  
  # Retry once on failure (handles transient network hiccups).
  if (res$status == "crop_failed" && MAX_RETRIES >= 1L) {
    Sys.sleep(2)
    res <- attempt()
    if (res$status == "ok") res$status <- "ok_after_retry"
  }
  
  res
}


# ── 7. Crop all days for a month (uses global future plan) ────
crop_days_for_month <- function(dates) {
  
  if (N_DAILY_WORKERS <= 1L) {
    return(data.table::rbindlist(lapply(dates, fetch_crop_day), fill = TRUE))
  }
  
  # PERFORMANCE FIX: future::plan() is no longer set/reset here.
  # The global plan (set in §4) is already active.
  tryCatch(
    {
      res <- future.apply::future_lapply(
        dates,
        fetch_crop_day,
        future.seed = TRUE
      )
      data.table::rbindlist(res, fill = TRUE)
    },
    error = function(e) {
      message("Parallel daily cropping failed; falling back to sequential.")
      message("  Error: ", conditionMessage(e))
      data.table::rbindlist(lapply(dates, fetch_crop_day), fill = TRUE)
    }
  )
}


# ── 8. Extract one month ─────────────────────────────────────
extract_month <- function(month_date) {
  
  t0         <- proc.time()["elapsed"]
  month_date <- as.Date(month_date)
  out_csv    <- month_csv_path(month_date)
  
  if (file.exists(out_csv) && !FORCE_REEXTRACT_MONTHS) {
    message("  Already exists, skipping: ", basename(out_csv))
    return(data.table::data.table(
      month            = format(month_date, "%Y-%m"),
      output_csv       = out_csv,
      status           = "already_exists",
      n_days_requested = NA_integer_,
      n_days_available = NA_integer_,
      elapsed_sec      = NA_real_,
      error_message    = NA_character_
    ))
  }
  
  dates <- month_date_sequence(month_date)
  
  message("\n── ", format(month_date, "%Y-%m"),
          " (", length(dates), " days) ─────────────────────────────")
  
  crop_log <- crop_days_for_month(dates)
  
  ok <- crop_log$status %in% c("ok", "cached", "ok_after_retry") &
    !is.na(crop_log$file) &
    file.exists(crop_log$file)
  
  n_failed <- sum(!ok)
  if (n_failed > 0) {
    message("  ⚠  ", n_failed, " day(s) unavailable: ",
            paste(crop_log$date[!ok], collapse = ", "))
  }
  
  if (!any(ok)) {
    warning("No available CHIRPS rasters for month: ", format(month_date, "%Y-%m"))
    return(data.table::data.table(
      month            = format(month_date, "%Y-%m"),
      output_csv       = out_csv,
      status           = "no_available_days",
      n_days_requested = length(dates),
      n_days_available = 0L,
      elapsed_sec      = as.numeric(proc.time()["elapsed"] - t0),
      error_message    = paste(unique(crop_log$error[!ok]), collapse = " | ")
    ))
  }
  
  files_ok <- crop_log$file[ok]
  dates_ok <- as.Date(crop_log$date[ok])
  ord      <- order(dates_ok)
  files_ok <- files_ok[ord]
  dates_ok <- dates_ok[ord]
  
  message("  Stacking ", length(files_ok), " rasters for extraction…")
  
  r_stack <- tryCatch(
    terra::rast(files_ok),
    error = function(e) stop("Could not stack monthly rasters: ", conditionMessage(e))
  )
  names(r_stack) <- rf_name(dates_ok)
  
  r_crs <- terra::crs(r_stack)
  if (is.na(r_crs) || !nzchar(r_crs)) stop("CHIRPS raster stack has no CRS.")
  
  grid_r <- sf::st_transform(grid_ll, r_crs)
  area_w <- terra::cellSize(r_stack[[1]], unit = "m")
  names(area_w) <- "pixel_area_m2"
  
  message("  Extracting area-weighted mean by grid cell…")
  
  vals <- tryCatch(
    exactextractr::exact_extract(
      r_stack, grid_r,
      fun      = "weighted_mean",
      weights  = area_w,
      progress = FALSE        # suppress per-layer progress bar in loops
    ),
    error = function(e) stop("exact_extract failed: ", conditionMessage(e))
  )
  
  vals <- data.table::as.data.table(vals)
  
  if (ncol(vals) != terra::nlyr(r_stack)) {
    stop("Unexpected extraction output: ", ncol(vals), " cols vs ",
         terra::nlyr(r_stack), " layers.")
  }
  
  data.table::setnames(vals, names(vals), names(r_stack))
  
  out <- cbind(data.table::data.table(cell_id = cell_ids), vals)
  data.table::fwrite(out, out_csv)
  
  rm(r_stack, area_w, vals, out); gc()
  
  elapsed <- as.numeric(proc.time()["elapsed"] - t0)
  message("  Saved (", round(elapsed, 1), "s): ", basename(out_csv))
  
  data.table::data.table(
    month            = format(month_date, "%Y-%m"),
    output_csv       = out_csv,
    status           = "ok",
    n_days_requested = length(dates),
    n_days_available = length(files_ok),
    elapsed_sec      = elapsed,
    error_message    = NA_character_
  )
}


# ── 9. Month loop (sequential; parallel daily crops within) ───
months <- seq.Date(
  lubridate::floor_date(START_DATE, "month"),
  lubridate::floor_date(END_DATE,   "month"),
  by = "month"
)

message("\n============================================================")
message("CHIRPS v3 extraction: ", START_DATE, " → ", END_DATE)
message("Months to process  : ", length(months))
message("Daily crop workers : ", N_DAILY_WORKERS)
message("Expected days      : ", length(all_expected_dates))
message("============================================================\n")

log_list <- vector("list", length(months))

for (i in seq_along(months)) {
  
  log_list[[i]] <- tryCatch(
    extract_month(months[i]),
    error = function(e) {
      data.table::data.table(
        month            = format(months[i], "%Y-%m"),
        output_csv       = month_csv_path(months[i]),
        status           = "month_failed",
        n_days_requested = length(month_date_sequence(months[i])),
        n_days_available = NA_integer_,
        elapsed_sec      = NA_real_,
        error_message    = conditionMessage(e)
      )
    }
  )
  
  # Flush log after every month so progress survives crashes.
  log_dt <- data.table::rbindlist(log_list[!sapply(log_list, is.null)],
                                  fill = TRUE)
  data.table::fwrite(log_dt, out_log_csv)
}

log_dt <- data.table::rbindlist(log_list, fill = TRUE)
data.table::fwrite(log_dt, out_log_csv)

message("\nMonthly extraction complete. Log: ", out_log_csv)


# ── 10. Combine monthly files into final wide CSV ─────────────
if (BUILD_FULL_WIDE_CSV) {
  
  month_files <- log_dt[
    status %in% c("ok", "already_exists") & file.exists(output_csv),
    output_csv
  ]
  month_files <- sort(unique(month_files))
  
  if (length(month_files) == 0) stop("No monthly files available to combine.")
  
  message("\nCombining ", length(month_files), " monthly files into final wide CSV.")
  message("Total expected columns: ", length(all_expected_cols))
  
  # ── Pre-allocate: ALL expected days present, NA until filled ──
  # NO-GAPS GUARANTEE: even completely-failed months appear as NA
  # columns rather than being absent from the output.
  full <- data.table::data.table(cell_id = cell_ids)
  full[, (all_expected_cols) := NA_real_]
  data.table::setkey(full, cell_id)
  
  # ── Fill values month by month via keyed join (vectorised) ────
  # PERFORMANCE FIX: replaced the per-column set() loop
  # (O(n_months × n_cols_per_month) iterations) with a single
  # data.table join update per monthly file.
  for (f in month_files) {
    message("  Adding: ", basename(f))
    
    m <- data.table::fread(f)
    
    if (!"cell_id" %in% names(m)) {
      warning("Skipping file with no cell_id column: ", basename(f))
      next
    }
    
    data.table::setkey(m, cell_id)
    
    rf_cols <- intersect(
      names(m)[stringr::str_detect(names(m), "^rf_[0-9]{8}$")],
      all_expected_cols   # only update columns in the expected set
    )
    
    if (length(rf_cols) == 0) {
      warning("No rf_ columns in: ", basename(f), " — skipping.")
      next
    }
    
    # Vectorised in-place update: one join per monthly file.
    # Equivalent to: full[m, (rf_cols) := m[.GRP, rf_cols], on="cell_id"]
    full[m, (rf_cols) := mget(paste0("i.", rf_cols)), on = "cell_id"]
    
    rm(m); gc()
  }
  
  # ── Enforce chronological column order ────────────────────────
  data.table::setcolorder(full, c("cell_id", all_expected_cols))
  
  # ── Validation ────────────────────────────────────────────────
  entirely_na <- vapply(
    full[, all_expected_cols, with = FALSE],
    function(x) all(is.na(x)),
    logical(1)
  )
  n_na_days <- sum(entirely_na)
  
  if (n_na_days > 0) {
    na_dates <- all_expected_dates[entirely_na]
    message("\n⚠  ", n_na_days, " day-columns are entirely NA ",
            "(data unavailable for those dates).")
    message("   First few: ", paste(head(na_dates, 10), collapse = ", "))
  } else {
    message("\n✔  All ", length(all_expected_cols),
            " day-columns contain at least some non-NA values.")
  }
  
  # Confirm row count matches grid exactly.
  if (nrow(full) != length(cell_ids)) {
    warning("Row count mismatch: ", nrow(full), " rows vs ",
            length(cell_ids), " grid cells.")
  }
  
  data.table::fwrite(full, out_wide_csv)
  
  message("\nFinal wide CSV saved : ", out_wide_csv)
  message("Rows (grid cells)    : ", nrow(full))
  message("Daily rf_ columns    : ", length(all_expected_cols))
  message("Entirely-NA days     : ", n_na_days)
}


# ── 11. Shutdown & summary ─────────────────────────────────────
future::plan(future::sequential)

message("\n============================================================")
message("Done.")
message("Monthly extracts  : ", monthly_dir)
message("Daily raster cache: ", daily_cache_dir)
message("Run log           : ", out_log_csv)
if (BUILD_FULL_WIDE_CSV) message("Final wide CSV    : ", out_wide_csv)
message("============================================================\n")