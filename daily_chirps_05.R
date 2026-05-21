# ============================================================
# CHIRPS v3 Daily Rainfall Extraction — Ghana Grid
# Source : CHIRPS v3 daily RNL TIFs, CHC/UCSB
# Grid   : Ghana 0.05 degree / 5 km reference grid shapefile
# Output : wide CSV + Stata .dta, one row per grid cell,
#          one column per day (rf_19810101, rf_19810102, …)
#
# Per-day state machine
#   A) no TIF, no monthly CSV  → download + crop TIF, then extract
#   B) TIF exists, no CSV      → extract directly (skip download)
#   C) monthly CSV exists      → skip; write Stata .dta if missing
#
# Parallelism
#   Uses parallel::makeCluster (PSOCK) instead of future::multisession.
#   PSOCK works reliably on Windows with terra + /vsicurl/ because each
#   worker is a full R session that receives explicit exports and sets
#   its own GDAL env vars — no invisible state transfer, no cancellations.
#   The bottleneck is network I/O, so even 4-6 workers give good speedup.
# ============================================================


# ── 0. Packages ──────────────────────────────────────────────
packages <- c(
  "sf", "terra", "exactextractr",
  "data.table", "lubridate", "stringr",
  "haven", "parallel"
)

to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install, quiet = TRUE)

invisible(lapply(packages, library, character.only = TRUE))

sf::sf_use_s2(FALSE)
options(timeout = 7200)

# GDAL settings for /vsicurl/ remote TIF access (main session).
# Workers replicate these via worker_init() below.
gdal_env <- list(
  GDAL_DISABLE_READDIR_ON_OPEN     = "EMPTY_DIR",
  CPL_VSIL_CURL_ALLOWED_EXTENSIONS = ".tif,.tiff",
  VSI_CACHE                        = "TRUE",
  VSI_CACHE_SIZE                   = "200000000",   # 200 MB per worker
  OMP_NUM_THREADS                  = "1",
  GDAL_NUM_THREADS                 = "1",
  GDAL_HTTP_TIMEOUT                = "120",          # 2-min per-request timeout
  GDAL_HTTP_MAX_RETRY              = "3",
  GDAL_HTTP_RETRY_DELAY            = "5"
)
do.call(Sys.setenv, gdal_env)


# ── 1. Paths ─────────────────────────────────────────────────
base_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"

grid_path       <- file.path(base_dir, "ghana_grid_005deg.shp")
daily_cache_dir <- file.path(base_dir, "chirps3_rnl_daily_ghana_cropped_tifs")
monthly_dir     <- file.path(base_dir, "chirps3_rnl_monthly_grid_extracts")
log_dir         <- file.path(base_dir, "chirps3_rnl_logs")

for (d in c(daily_cache_dir, monthly_dir, log_dir))
  dir.create(d, recursive = TRUE, showWarnings = FALSE)

out_wide_csv <- file.path(base_dir, "chirps3_rnl_ghana_grid_daily_wide.csv")
out_wide_dta <- file.path(base_dir, "chirps3_rnl_ghana_grid_daily_wide.dta")
out_log_csv  <- file.path(log_dir,  "chirps3_rnl_download_extract_log.csv")


# ── 2. Parameters ────────────────────────────────────────────
PRODUCT  <- "rnl"

START_DATE <- as.Date("1981-01-01")
END_DATE   <- as.Date("2026-01-01")   # inclusive upper bound

BBOX_BUFFER_DEG <- 0.10

# PSOCK workers for parallel daily downloads.
# Keep ≤ 6 to avoid saturating CHC's server.
# Set to 1 to run fully sequential (safest if errors persist).
N_DAILY_WORKERS <- min(6L, max(1L, parallel::detectCores() - 2L))

MAX_RETRIES <- 2L   # per-day download retry attempts

FORCE_RECROP_DAILY     <- FALSE
FORCE_REEXTRACT_MONTHS <- FALSE
BUILD_FULL_WIDE_CSV    <- TRUE


# ── 3. Read & validate grid ──────────────────────────────────
grid <- sf::st_read(grid_path, quiet = FALSE)

if (!"cell_id" %in% names(grid))
  stop("Grid shapefile must contain a 'cell_id' column.")

grid$cell_id <- as.integer(grid$cell_id)
grid         <- grid[, c("cell_id", attr(grid, "sf_column"))]

if (any(is.na(grid$cell_id)))        stop("Some cell_id values are NA after integer coercion.")
if (anyDuplicated(grid$cell_id) > 0) stop("cell_id is not unique in the grid.")

grid    <- sf::st_make_valid(grid)
grid_ll <- sf::st_transform(grid, 4326)
cell_ids <- grid_ll$cell_id

bb <- sf::st_bbox(grid_ll)
ghana_ext <- terra::ext(
  as.numeric(bb["xmin"]) - BBOX_BUFFER_DEG,
  as.numeric(bb["xmax"]) + BBOX_BUFFER_DEG,
  as.numeric(bb["ymin"]) - BBOX_BUFFER_DEG,
  as.numeric(bb["ymax"]) + BBOX_BUFFER_DEG
)

# Pre-build full expected column list (no-gaps guarantee).
all_expected_dates <- seq.Date(START_DATE, END_DATE, by = "day")
all_expected_cols  <- paste0("rf_", format(all_expected_dates, "%Y%m%d"))


# ── 4. Helper functions (defined before cluster export) ──────

rf_name <- function(date) paste0("rf_", format(as.Date(date), "%Y%m%d"))

# Correct CHC URL: plain .tif under /rnl/{year}/, no cogs/ path.
build_chirps_url <- function(date, product) {
  y       <- format(as.Date(date), "%Y")
  ymd_dot <- format(as.Date(date), "%Y.%m.%d")
  paste0(
    "https://data.chc.ucsb.edu/products/CHIRPS/v3.0/daily/final/",
    product, "/", y,
    "/chirps-v3.0.", product, ".", ymd_dot, ".tif"
  )
}

local_daily_tif <- function(date, product, cache_dir)
  file.path(cache_dir,
            paste0("chirps3_", product, "_ghana_", format(as.Date(date), "%Y%m%d"), ".tif"))

month_csv_path <- function(month_date, product, out_dir)
  file.path(out_dir,
            paste0("chirps3_", product, "_ghana_grid_",
                   format(as.Date(month_date), "%Y_%m"), ".csv"))

month_dta_path <- function(month_date, product, out_dir)
  file.path(out_dir,
            paste0("chirps3_", product, "_ghana_grid_",
                   format(as.Date(month_date), "%Y_%m"), ".dta"))

month_date_sequence <- function(month_date, start_date, end_date) {
  md    <- as.Date(month_date)
  start <- max(as.Date(start_date), md)
  end   <- min(as.Date(end_date),
               lubridate::ceiling_date(md, "month") - lubridate::days(1))
  seq.Date(start, end, by = "day")
}

tif_valid <- function(path) !is.na(path) && file.exists(path) && file.size(path) > 0L


# ── 5. Worker initialiser ────────────────────────────────────
# Called once per PSOCK worker via clusterCall().
# Sets GDAL env vars and loads required packages in each worker.
worker_init <- function(env_list) {
  do.call(Sys.setenv, env_list)
  library(terra, quietly = TRUE)
  library(data.table, quietly = TRUE)
  options(timeout = 300)   # 5-min total timeout per worker operation
  invisible(NULL)
}


# ── 6. Per-day fetch function (runs in workers) ───────────────
# All globals it needs are passed as explicit arguments so the function
# is fully self-contained and safe to serialise to a PSOCK worker.
fetch_crop_day <- function(date, product, cache_dir, ext_vec,
                           force_recrop, max_retries) {
  date    <- as.Date(date)
  out_tif <- file.path(cache_dir,
                       paste0("chirps3_", product, "_ghana_",
                              format(date, "%Y%m%d"), ".tif"))
  
  # Re-build terra::ext from the named numeric vector passed from the main session.
  # terra::as.vector() returns names: xmin, xmax, ymin, ymax.
  ghana_ext <- terra::ext(ext_vec["xmin"], ext_vec["xmax"],
                          ext_vec["ymin"], ext_vec["ymax"])
  
  # Already on disk → return immediately.
  if (!is.na(out_tif) && file.exists(out_tif) &&
      file.size(out_tif) > 0L && !force_recrop) {
    return(data.table::data.table(
      date   = as.character(date),
      file   = out_tif,
      status = "cached",
      error  = NA_character_
    ))
  }
  
  y       <- format(date, "%Y")
  ymd_dot <- format(date, "%Y.%m.%d")
  url <- paste0(
    "https://data.chc.ucsb.edu/products/CHIRPS/v3.0/daily/final/",
    product, "/", y, "/chirps-v3.0.", product, ".", ymd_dot, ".tif"
  )
  vsi_url <- paste0("/vsicurl/", url)
  
  attempt <- function() {
    tryCatch(
      {
        r      <- terra::rast(vsi_url)
        r_crop <- terra::crop(r, ghana_ext, snap = "out")
        names(r_crop) <- paste0("rf_", format(date, "%Y%m%d"))
        terra::writeRaster(
          r_crop, out_tif,
          overwrite = TRUE,
          gdal = c("COMPRESS=DEFLATE", "PREDICTOR=2",
                   "TILED=YES", "BLOCKXSIZE=256", "BLOCKYSIZE=256")
        )
        data.table::data.table(
          date   = as.character(date),
          file   = out_tif,
          status = "ok",
          error  = NA_character_
        )
      },
      error = function(e) {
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
  for (retry in seq_len(max_retries)) {
    if (res$status != "crop_failed") break
    Sys.sleep(3 * retry)   # back-off: 3s, 6s, …
    res <- attempt()
    if (res$status == "ok") res$status <- "ok_after_retry"
  }
  res
}


# ── 7. PSOCK cluster management ──────────────────────────────
# Build a serialisable numeric vector for terra::ext (terra objects
# cannot cross PSOCK boundaries).
ext_vec <- c(xmin = terra::xmin(ghana_ext), xmax = terra::xmax(ghana_ext),
             ymin = terra::ymin(ghana_ext), ymax = terra::ymax(ghana_ext))

cl <- NULL
if (N_DAILY_WORKERS > 1L) {
  message("Starting PSOCK cluster with ", N_DAILY_WORKERS, " workers…")
  cl <- parallel::makeCluster(N_DAILY_WORKERS, type = "PSOCK")
  # Initialise every worker: GDAL env + packages.
  parallel::clusterCall(cl, worker_init, gdal_env)
  message("Cluster ready.")
} else {
  message("Running sequentially (N_DAILY_WORKERS = 1).")
}

# Clean up cluster on any exit (normal or error).
on.exit({
  if (!is.null(cl)) {
    parallel::stopCluster(cl)
    cl <- NULL
  }
}, add = TRUE)


# ── 8. Parallel daily TIF fetch for one month ─────────────────
crop_days_for_month <- function(dates) {
  
  fetch_args <- list(
    product      = PRODUCT,
    cache_dir    = daily_cache_dir,
    ext_vec      = ext_vec,
    force_recrop = FORCE_RECROP_DAILY,
    max_retries  = MAX_RETRIES
  )
  
  if (is.null(cl)) {
    # Sequential path.
    res <- lapply(dates, function(d) do.call(fetch_crop_day, c(list(date = d), fetch_args)))
    return(data.table::rbindlist(res, fill = TRUE))
  }
  
  # Parallel path via PSOCK cluster.
  tryCatch(
    {
      res <- parallel::parLapply(cl, dates, function(d)
        do.call(fetch_crop_day, c(list(date = d), fetch_args)))
      data.table::rbindlist(res, fill = TRUE)
    },
    error = function(e) {
      message("  Parallel fetch error; falling back to sequential.\n  Reason: ",
              conditionMessage(e))
      res <- lapply(dates, function(d) do.call(fetch_crop_day, c(list(date = d), fetch_args)))
      data.table::rbindlist(res, fill = TRUE)
    }
  )
}


# ── 9. Extract one month ──────────────────────────────────────
extract_month <- function(month_date) {
  
  t0         <- Sys.time()
  month_date <- as.Date(month_date)
  out_csv    <- month_csv_path(month_date, PRODUCT, monthly_dir)
  out_dta    <- month_dta_path(month_date, PRODUCT, monthly_dir)
  
  # ── State C: CSV already exists ──────────────────────────────
  if (file.exists(out_csv) && !FORCE_REEXTRACT_MONTHS) {
    if (!file.exists(out_dta)) {
      message("  Writing .dta from existing CSV: ", basename(out_dta))
      tryCatch(
        haven::write_dta(data.table::fread(out_csv), out_dta),
        error = function(e) warning("  .dta write failed: ", conditionMessage(e))
      )
    }
    message("  CSV exists, skipping extraction: ", basename(out_csv))
    return(data.table::data.table(
      month            = format(month_date, "%Y-%m"),
      output_csv       = out_csv,
      output_dta       = out_dta,
      status           = "already_exists",
      n_days_requested = NA_integer_,
      n_days_ok        = NA_integer_,
      elapsed_sec      = NA_real_,
      error_message    = NA_character_
    ))
  }
  
  # ── States A & B: fetch TIFs then extract ────────────────────
  dates  <- month_date_sequence(month_date, START_DATE, END_DATE)
  n_days <- length(dates)
  
  message("\n── ", format(month_date, "%Y-%m"),
          " (", n_days, " days) ─────────────────────────────")
  
  crop_log <- crop_days_for_month(dates)
  
  ok <- crop_log$status %in% c("ok", "cached", "ok_after_retry") &
    vapply(crop_log$file, tif_valid, logical(1))
  
  n_failed <- sum(!ok)
  if (n_failed > 0)
    message("  ⚠  ", n_failed, " day(s) unavailable: ",
            paste(crop_log$date[!ok], collapse = ", "))
  
  if (!any(ok)) {
    warning("No available rasters for: ", format(month_date, "%Y-%m"))
    return(data.table::data.table(
      month            = format(month_date, "%Y-%m"),
      output_csv       = out_csv,
      output_dta       = out_dta,
      status           = "no_available_days",
      n_days_requested = n_days,
      n_days_ok        = 0L,
      elapsed_sec      = as.numeric(difftime(Sys.time(), t0, units = "secs")),
      error_message    = paste(unique(crop_log$error[!ok]), collapse = " | ")
    ))
  }
  
  # Sort by date before stacking.
  ord      <- order(as.Date(crop_log$date[ok]))
  files_ok <- crop_log$file[ok][ord]
  dates_ok <- as.Date(crop_log$date[ok])[ord]
  
  message("  Stacking ", length(files_ok), " rasters…")
  r_stack <- tryCatch(
    terra::rast(files_ok),
    error = function(e) stop("Stack failed: ", conditionMessage(e))
  )
  names(r_stack) <- paste0("rf_", format(dates_ok, "%Y%m%d"))
  
  if (is.na(terra::crs(r_stack)) || !nzchar(terra::crs(r_stack)))
    stop("CHIRPS raster stack has no CRS.")
  
  grid_r <- sf::st_transform(grid_ll, terra::crs(r_stack))
  area_w <- terra::cellSize(r_stack[[1]], unit = "m")
  
  message("  Extracting area-weighted means…")
  vals <- tryCatch(
    exactextractr::exact_extract(
      r_stack, grid_r,
      fun      = "weighted_mean",
      weights  = area_w,
      progress = FALSE
    ),
    error = function(e) stop("exact_extract failed: ", conditionMessage(e))
  )
  
  vals <- data.table::as.data.table(vals)
  if (ncol(vals) != terra::nlyr(r_stack))
    stop("Extraction has ", ncol(vals), " cols vs ", terra::nlyr(r_stack), " layers.")
  
  data.table::setnames(vals, names(r_stack))
  out <- cbind(data.table::data.table(cell_id = cell_ids), vals)
  
  data.table::fwrite(out, out_csv)
  tryCatch(haven::write_dta(out, out_dta),
           error = function(e) warning("  .dta write failed: ", conditionMessage(e)))
  
  rm(r_stack, area_w, vals, out); gc()
  
  elapsed <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
  message("  Saved CSV + DTA (", round(elapsed, 1), "s): ", basename(out_csv))
  
  data.table::data.table(
    month            = format(month_date, "%Y-%m"),
    output_csv       = out_csv,
    output_dta       = out_dta,
    status           = "ok",
    n_days_requested = n_days,
    n_days_ok        = length(files_ok),
    elapsed_sec      = elapsed,
    error_message    = NA_character_
  )
}


# ── 10. Month loop ────────────────────────────────────────────
months <- seq.Date(
  lubridate::floor_date(START_DATE, "month"),
  lubridate::floor_date(END_DATE,   "month"),
  by = "month"
)

message("\n============================================================")
message("CHIRPS v3 extraction: ", START_DATE, " to ", END_DATE)
message("Months to process   : ", length(months))
message("PSOCK workers       : ", N_DAILY_WORKERS)
message("Expected days       : ", length(all_expected_dates))
message("============================================================\n")

log_list <- vector("list", length(months))

for (i in seq_along(months)) {
  log_list[[i]] <- tryCatch(
    extract_month(months[i]),
    error = function(e) {
      data.table::data.table(
        month            = format(months[i], "%Y-%m"),
        output_csv       = month_csv_path(months[i], PRODUCT, monthly_dir),
        output_dta       = month_dta_path(months[i], PRODUCT, monthly_dir),
        status           = "month_failed",
        n_days_requested = length(month_date_sequence(months[i], START_DATE, END_DATE)),
        n_days_ok        = NA_integer_,
        elapsed_sec      = NA_real_,
        error_message    = conditionMessage(e)
      )
    }
  )
  
  # Flush log after each month so crashes don't lose progress.
  log_dt <- data.table::rbindlist(
    log_list[!vapply(log_list, is.null, logical(1))], fill = TRUE)
  data.table::fwrite(log_dt, out_log_csv)
}

log_dt <- data.table::rbindlist(log_list, fill = TRUE)
data.table::fwrite(log_dt, out_log_csv)
message("\nMonthly extraction complete. Log: ", out_log_csv)


# ── 11. Combine into final wide CSV + DTA ────────────────────
if (BUILD_FULL_WIDE_CSV) {
  
  month_files <- log_dt[
    status %in% c("ok", "already_exists") & file.exists(output_csv),
    output_csv
  ]
  month_files <- sort(unique(month_files))
  
  if (length(month_files) == 0) stop("No monthly files to combine.")
  
  message("\nCombining ", length(month_files), " monthly files.")
  
  # Pre-allocate all expected days as NA (no-gaps guarantee).
  full <- data.table::data.table(cell_id = cell_ids)
  full[, (all_expected_cols) := NA_real_]
  data.table::setkey(full, cell_id)
  
  for (f in month_files) {
    message("  Merging: ", basename(f))
    m <- data.table::fread(f)
    if (!"cell_id" %in% names(m)) { warning("No cell_id in ", basename(f)); next }
    data.table::setkey(m, cell_id)
    
    rf_cols <- intersect(
      grep("^rf_[0-9]{8}$", names(m), value = TRUE),
      all_expected_cols
    )
    if (length(rf_cols) == 0) { warning("No rf_ cols in ", basename(f)); next }
    
    full[m, (rf_cols) := mget(paste0("i.", rf_cols)), on = "cell_id"]
    rm(m); gc()
  }
  
  data.table::setcolorder(full, c("cell_id", all_expected_cols))
  
  # Validation.
  entirely_na <- vapply(full[, all_expected_cols, with = FALSE],
                        function(x) all(is.na(x)), logical(1))
  n_na_days <- sum(entirely_na)
  
  if (n_na_days > 0) {
    message("\n⚠  ", n_na_days, " day-column(s) entirely NA.")
    message("   First few: ", paste(head(all_expected_dates[entirely_na], 10), collapse = ", "))
  } else {
    message("\n✔  All ", length(all_expected_cols), " day-columns have data.")
  }
  
  if (nrow(full) != length(cell_ids))
    warning("Row count mismatch: ", nrow(full), " vs ", length(cell_ids), " cells.")
  
  data.table::fwrite(full, out_wide_csv)
  message("Final wide CSV : ", out_wide_csv)
  
  # Stata DTA — requires Stata/SE or MP for >2,047 variables.
  message("Writing final wide .dta …")
  tryCatch(
    {
      haven::write_dta(full, out_wide_dta)
      message("Final wide DTA : ", out_wide_dta)
    },
    error = function(e)
      warning("Final .dta failed: ", conditionMessage(e),
              "\n  Tip: Stata/IC is limited to 2,047 vars; use SE or MP for this dataset.")
  )
  
  message("Grid cells     : ", nrow(full))
  message("rf_ columns    : ", length(all_expected_cols))
  message("All-NA days    : ", n_na_days)
}


# ── 12. Shutdown ──────────────────────────────────────────────
if (!is.null(cl)) { parallel::stopCluster(cl); cl <- NULL }

message("\n============================================================")
message("Done.")
message("Monthly extracts   : ", monthly_dir)
message("Daily raster cache : ", daily_cache_dir)
message("Run log            : ", out_log_csv)
if (BUILD_FULL_WIDE_CSV) {
  message("Final wide CSV     : ", out_wide_csv)
  message("Final wide DTA     : ", out_wide_dta)
}
message("============================================================\n")