# ============================================================
# NASA POWER Daily Temperature Extraction — Ghana Grid
# Source : NASA POWER Daily POINT API, JSON, no authentication
# Grid   : Ghana 0.05 degree / 5 km reference grid shapefile
# Output : yearly checkpoint CSVs + final wide CSV
#
# Variables:
#   T2M     -> tmean_YYYYMMDD
#   T2M_MIN -> tmin_YYYYMMDD
#   T2M_MAX -> tmax_YYYYMMDD
#
# Method:
#   1. Map each grid-cell centroid to nearest 0.5° POWER point
#   2. Download full-period daily data once per unique POWER point
#   3. Join POWER-point data back to all grid cells
#   4. Save yearly wide CSVs and optional full wide CSV
# ============================================================


# ── 0. Packages ──────────────────────────────────────────────
packages <- c(
  "sf", "data.table", "dplyr", "stringr",
  "httr2", "jsonlite", "lubridate"
)

to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install)

invisible(lapply(packages, library, character.only = TRUE))

sf::sf_use_s2(FALSE)
options(timeout = 7200)


# ── 1. Paths ─────────────────────────────────────────────────
base_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"

grid_path <- file.path(base_dir, "ghana_grid_005deg.shp")

json_dir <- file.path(base_dir, "nasa_power_point_json")
dir.create(json_dir, recursive = TRUE, showWarnings = FALSE)

yearly_dir <- file.path(base_dir, "nasa_power_temp_yearly_grid")
dir.create(yearly_dir, recursive = TRUE, showWarnings = FALSE)

log_dir <- file.path(base_dir, "nasa_power_temp_logs")
dir.create(log_dir, recursive = TRUE, showWarnings = FALSE)

mapping_csv  <- file.path(base_dir, "nasa_power_point_gridcell_mapping.csv")
point_csv    <- file.path(base_dir, "nasa_power_unique_points.csv")
out_log_csv  <- file.path(log_dir, "nasa_power_point_download_log.csv")
out_wide_csv <- file.path(base_dir, "nasa_power_temp_ghana_grid_daily_wide.csv")


# ── 2. Parameters ────────────────────────────────────────────
START_DATE <- as.Date("1981-01-01")
END_DATE   <- as.Date("2024-12-31")

START_YMD <- format(START_DATE, "%Y%m%d")
END_YMD   <- format(END_DATE, "%Y%m%d")

# NASA POWER daily variables.
# POWER T2M variables are already in degrees Celsius.
power_vars <- c(
  "T2M"     = "tmean",
  "T2M_MIN" = "tmin",
  "T2M_MAX" = "tmax"
)

# POWER meteorology grid is 0.5°. We collapse grid cells to unique
# nearest 0.5° request points to avoid thousands of repeated calls.
POWER_RES_DEG <- 0.5

# Re-download point JSON files?
FORCE_REDOWNLOAD_POINTS <- FALSE

# Rebuild yearly grid files even if they already exist?
FORCE_REBUILD_YEARS <- TRUE

# Combine yearly files into one very wide CSV?
BUILD_FINAL_WIDE_CSV <- TRUE

# Debug option.
RUN_TEST_ONLY <- FALSE

if (RUN_TEST_ONLY) {
  START_DATE <- as.Date("1981-01-01")
  END_DATE   <- as.Date("1981-01-31")
  START_YMD  <- format(START_DATE, "%Y%m%d")
  END_YMD    <- format(END_DATE, "%Y%m%d")
  power_vars <- c("T2M" = "tmean")
  FORCE_REDOWNLOAD_POINTS <- TRUE
  FORCE_REBUILD_YEARS <- TRUE
}


# ── 3. Helper functions ──────────────────────────────────────
round_to_power_grid <- function(x, res = POWER_RES_DEG) {
  round(x / res) * res
}

safe_point_id <- function(lon, lat) {
  paste0(
    "p_",
    stringr::str_replace_all(sprintf("%+.2f", lon), "[+.-]", c("+" = "p", "." = "d", "-" = "m")),
    "_",
    stringr::str_replace_all(sprintf("%+.2f", lat), "[+.-]", c("+" = "p", "." = "d", "-" = "m"))
  )
}

# Simpler and safer version of point ID
make_point_id <- function(lon, lat) {
  lon_chr <- sprintf("%.2f", lon)
  lat_chr <- sprintf("%.2f", lat)
  
  lon_chr <- stringr::str_replace_all(lon_chr, "-", "m")
  lon_chr <- stringr::str_replace_all(lon_chr, "\\.", "d")
  
  lat_chr <- stringr::str_replace_all(lat_chr, "-", "m")
  lat_chr <- stringr::str_replace_all(lat_chr, "\\.", "d")
  
  paste0("lon_", lon_chr, "_lat_", lat_chr)
}

point_json_path <- function(power_id) {
  file.path(json_dir, paste0(power_id, "_", START_YMD, "_", END_YMD, ".json"))
}

yearly_csv <- function(year) {
  file.path(yearly_dir, paste0("nasa_power_temp_ghana_grid_", year, ".csv"))
}

date_col_name <- function(prefix, ymd) {
  paste0(prefix, "_", ymd)
}

is_good_json <- function(path) {
  file.exists(path) && file.info(path)$size > 1000
}


# ── 4. Read grid and make grid-cell centroids ─────────────────
grid <- sf::st_read(grid_path, quiet = FALSE)

if (!"cell_id" %in% names(grid)) {
  stop("The grid shapefile does not contain a 'cell_id' column.")
}

grid <- grid |>
  dplyr::mutate(cell_id = as.integer(cell_id)) |>
  dplyr::select(cell_id, geometry)

if (any(is.na(grid$cell_id))) {
  stop("Some grid cell_id values became NA after integer conversion.")
}

if (anyDuplicated(grid$cell_id) > 0) {
  stop("cell_id is not unique in the grid.")
}

grid <- sf::st_make_valid(grid)

# Use projected CRS for centroids to avoid lon/lat centroid warnings.
grid_m <- sf::st_transform(grid, 32630)

grid_centroids <- grid_m |>
  sf::st_centroid() |>
  sf::st_transform(4326)

cent_xy <- sf::st_coordinates(grid_centroids)

cell_ids <- grid$cell_id

mapping <- data.table::data.table(
  cell_id = cell_ids,
  centroid_lon = cent_xy[, 1],
  centroid_lat = cent_xy[, 2]
)

mapping[, power_lon := round_to_power_grid(centroid_lon)]
mapping[, power_lat := round_to_power_grid(centroid_lat)]
mapping[, power_id := make_point_id(power_lon, power_lat)]

# Distance from centroid to POWER request point, diagnostic only.
power_sf <- sf::st_as_sf(
  unique(mapping[, .(power_id, power_lon, power_lat)]),
  coords = c("power_lon", "power_lat"),
  crs = 4326,
  remove = FALSE
)

mapping_sf <- sf::st_as_sf(
  mapping,
  coords = c("centroid_lon", "centroid_lat"),
  crs = 4326,
  remove = FALSE
)

mapping_m <- sf::st_transform(mapping_sf, 32630)
power_m   <- sf::st_transform(power_sf, 32630)

nearest_idx <- sf::st_nearest_feature(mapping_m, power_m)

mapping[, dist_centroid_to_power_m := as.numeric(
  sf::st_distance(mapping_m, power_m[nearest_idx, ], by_element = TRUE)
)]

mapping[, dist_centroid_to_power_km := dist_centroid_to_power_m / 1000]

data.table::fwrite(mapping, mapping_csv)

unique_points <- unique(mapping[, .(power_id, power_lon, power_lat)])
data.table::setorder(unique_points, power_lat, power_lon)
data.table::fwrite(unique_points, point_csv)

message("Grid cells: ", nrow(mapping))
message("Unique POWER points to download: ", nrow(unique_points))
message("Mapping saved to: ", mapping_csv)


# ── 5. Download one POWER point JSON ──────────────────────────
download_power_point <- function(power_id, lon, lat) {
  
  out_json <- point_json_path(power_id)
  
  if (is_good_json(out_json) && !FORCE_REDOWNLOAD_POINTS) {
    return(data.table::data.table(
      power_id = power_id,
      power_lon = lon,
      power_lat = lat,
      file = out_json,
      status = "cached",
      error_message = NA_character_
    ))
  }
  
  message("Downloading POWER point: ", power_id, " | lon=", lon, " lat=", lat)
  
  req <- httr2::request("https://power.larc.nasa.gov/api/temporal/daily/point") |>
    httr2::req_url_query(
      parameters = paste(names(power_vars), collapse = ","),
      community = "AG",
      longitude = lon,
      latitude = lat,
      start = START_YMD,
      end = END_YMD,
      format = "JSON",
      `time-standard` = "UTC"
    ) |>
    httr2::req_retry(max_tries = 5)
  
  res <- tryCatch(
    {
      resp <- httr2::req_perform(req)
      
      txt <- httr2::resp_body_string(resp)
      
      if (!stringr::str_detect(txt, "\"properties\"")) {
        stop("Response does not look like a valid POWER JSON. First 300 chars: ",
             substr(txt, 1, 300))
      }
      
      writeLines(txt, out_json, useBytes = TRUE)
      
      # Validate parse immediately.
      js <- jsonlite::fromJSON(out_json, simplifyVector = FALSE)
      
      if (is.null(js$properties$parameter)) {
        stop("POWER JSON lacks properties$parameter.")
      }
      
      data.table::data.table(
        power_id = power_id,
        power_lon = lon,
        power_lat = lat,
        file = out_json,
        status = "ok",
        error_message = NA_character_
      )
    },
    error = function(e) {
      data.table::data.table(
        power_id = power_id,
        power_lon = lon,
        power_lat = lat,
        file = out_json,
        status = "failed",
        error_message = substr(conditionMessage(e), 1, 1000)
      )
    }
  )
  
  Sys.sleep(0.2)
  
  res
}


# ── 6. Parse one POWER point JSON into a one-row wide table ───
parse_power_point_json <- function(power_id, json_path) {
  
  js <- jsonlite::fromJSON(json_path, simplifyVector = FALSE)
  
  param <- js$properties$parameter
  
  if (is.null(param)) {
    stop("No properties$parameter in JSON: ", json_path)
  }
  
  row_list <- list(power_id = power_id)
  
  for (p in names(power_vars)) {
    
    prefix <- unname(power_vars[[p]])
    
    if (is.null(param[[p]])) {
      warning("Parameter ", p, " missing in ", basename(json_path))
      next
    }
    
    vals <- unlist(param[[p]], use.names = TRUE)
    
    if (length(vals) == 0) next
    
    ymd <- names(vals)
    
    vals <- as.numeric(vals)
    vals[vals <= -900] <- NA_real_
    
    col_names <- paste0(prefix, "_", ymd)
    
    for (i in seq_along(col_names)) {
      row_list[[col_names[i]]] <- vals[i]
    }
  }
  
  data.table::as.data.table(row_list)
}


# ── 7. Download all unique POWER points ───────────────────────
download_logs <- vector("list", nrow(unique_points))

for (i in seq_len(nrow(unique_points))) {
  download_logs[[i]] <- download_power_point(
    power_id = unique_points$power_id[i],
    lon = unique_points$power_lon[i],
    lat = unique_points$power_lat[i]
  )
  
  log_dt <- data.table::rbindlist(download_logs, fill = TRUE)
  data.table::fwrite(log_dt, out_log_csv)
  
  if (i %% 10 == 0 || i == nrow(unique_points)) {
    print(log_dt[, .N, by = status])
  }
}

download_log <- data.table::rbindlist(download_logs, fill = TRUE)
data.table::fwrite(download_log, out_log_csv)

if (!any(download_log$status %in% c("ok", "cached"))) {
  stop("No POWER point downloads succeeded. Check: ", out_log_csv)
}


# ── 8. Parse all successful point JSON files ──────────────────
ok_points <- download_log[
  status %in% c("ok", "cached") & file.exists(file)
]

message("Parsing successful POWER JSON files: ", nrow(ok_points))

point_wide_list <- vector("list", nrow(ok_points))

for (i in seq_len(nrow(ok_points))) {
  point_wide_list[[i]] <- parse_power_point_json(
    power_id = ok_points$power_id[i],
    json_path = ok_points$file[i]
  )
}

point_wide <- data.table::rbindlist(point_wide_list, fill = TRUE)

temp_cols_all <- names(point_wide)[
  stringr::str_detect(names(point_wide), "^(tmean|tmin|tmax)_[0-9]{8}$")
]

if (length(temp_cols_all) == 0) {
  stop("Parsed POWER JSON files, but found zero temperature columns.")
}

message("Temperature columns parsed at POWER-point level: ", length(temp_cols_all))


# ── 9. Build yearly grid-level checkpoint files ───────────────
years <- lubridate::year(START_DATE):lubridate::year(END_DATE)

year_logs <- vector("list", length(years))

for (iy in seq_along(years)) {
  
  year <- years[iy]
  out_year <- yearly_csv(year)
  
  if (file.exists(out_year) && !FORCE_REBUILD_YEARS) {
    check_dt <- data.table::fread(out_year, nrows = 1)
    n_temp <- sum(stringr::str_detect(names(check_dt), "^(tmean|tmin|tmax)_[0-9]{8}$"))
    
    if (n_temp > 0) {
      message("Yearly file exists with temperature columns, skipping: ", basename(out_year))
      
      year_logs[[iy]] <- data.table::data.table(
        year = year,
        output_csv = out_year,
        status = "already_exists",
        n_temp_cols = n_temp,
        error_message = NA_character_
      )
      
      next
    }
  }
  
  message("\nBuilding yearly grid file: ", year)
  
  year_pattern <- paste0("^(tmean|tmin|tmax)_", year, "[0-9]{4}$")
  
  year_temp_cols <- names(point_wide)[
    stringr::str_detect(names(point_wide), year_pattern)
  ]
  
  year_temp_cols <- sort(year_temp_cols)
  
  if (length(year_temp_cols) == 0) {
    year_logs[[iy]] <- data.table::data.table(
      year = year,
      output_csv = out_year,
      status = "failed",
      n_temp_cols = 0L,
      error_message = "No temperature columns found for this year in point_wide"
    )
    next
  }
  
  pw_year <- point_wide[, c("power_id", year_temp_cols), with = FALSE]
  
  grid_year <- merge(
    mapping[, .(cell_id, power_id)],
    pw_year,
    by = "power_id",
    all.x = TRUE,
    sort = FALSE
  )
  
  data.table::setkey(grid_year, cell_id)
  grid_year <- grid_year[data.table::J(cell_ids)]
  
  if (!identical(grid_year$cell_id, cell_ids)) {
    stop("cell_id mismatch while building year ", year)
  }
  
  grid_year[, power_id := NULL]
  
  data.table::setcolorder(grid_year, c("cell_id", year_temp_cols))
  
  data.table::fwrite(grid_year, out_year)
  
  year_logs[[iy]] <- data.table::data.table(
    year = year,
    output_csv = out_year,
    status = "ok",
    n_temp_cols = length(year_temp_cols),
    error_message = NA_character_
  )
  
  message("Saved: ", out_year)
  message("Columns: ", length(year_temp_cols))
}

year_log <- data.table::rbindlist(year_logs, fill = TRUE)
data.table::fwrite(
  year_log,
  file.path(log_dir, "nasa_power_yearly_build_log.csv")
)

print(year_log[, .N, by = status])


# ── 10. Combine yearly files into final wide CSV ──────────────
if (BUILD_FINAL_WIDE_CSV) {
  
  year_files <- year_log[
    status %in% c("ok", "already_exists") & file.exists(output_csv),
    output_csv
  ]
  
  year_files <- unique(year_files)
  year_files <- year_files[order(year_files)]
  
  if (length(year_files) == 0) {
    stop("No valid yearly files found in: ", yearly_dir)
  }
  
  message("\nCombining yearly files into final wide CSV...")
  
  full <- data.table::data.table(cell_id = cell_ids)
  
  for (f in year_files) {
    
    message("Adding: ", basename(f))
    
    ydt <- data.table::fread(f)
    
    temp_cols <- names(ydt)[
      stringr::str_detect(names(ydt), "^(tmean|tmin|tmax)_[0-9]{8}$")
    ]
    
    temp_cols <- sort(temp_cols)
    
    if (length(temp_cols) == 0) {
      warning("Skipping yearly file with no temperature columns: ", f)
      next
    }
    
    data.table::setkey(ydt, cell_id)
    ydt <- ydt[data.table::J(cell_ids)]
    
    if (!identical(ydt$cell_id, cell_ids)) {
      stop("cell_id mismatch in: ", f)
    }
    
    full <- cbind(full, ydt[, ..temp_cols])
    
    rm(ydt)
    gc()
  }
  
  final_temp_cols <- names(full)[
    stringr::str_detect(names(full), "^(tmean|tmin|tmax)_[0-9]{8}$")
  ]
  
  final_temp_cols <- sort(final_temp_cols)
  
  if (length(final_temp_cols) == 0) {
    stop("Final dataset has zero temperature columns.")
  }
  
  data.table::setcolorder(full, c("cell_id", final_temp_cols))
  
  data.table::fwrite(full, out_wide_csv)
  
  message("\nFinal wide CSV saved to: ", out_wide_csv)
  message("Rows: ", nrow(full))
  message("Temperature columns: ", length(final_temp_cols))
}


# ── 11. Final messages ───────────────────────────────────────
message("\nDone.")
message("POWER point JSON folder:       ", json_dir)
message("Grid-to-POWER mapping file:    ", mapping_csv)
message("Unique POWER points file:      ", point_csv)
message("Point download log:            ", out_log_csv)
message("Yearly grid files folder:      ", yearly_dir)

if (BUILD_FINAL_WIDE_CSV) {
  message("Final wide CSV:                ", out_wide_csv)
}