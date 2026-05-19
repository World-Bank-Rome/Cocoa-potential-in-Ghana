# ============================================================
# FAO GAEZ Cocoa Suitability / Productivity Extraction
# Grid   : Ghana 5 km reference grid shapefile
# Input  : gaez_cocoa_selected_manifest.csv
# Output : well-labelled Stata .dta + CSV + dictionary
# Method : exact area-weighted extraction
# ============================================================


# ── 0. Packages ──────────────────────────────────────────────
packages <- c(
  "sf", "terra", "exactextractr",
  "dplyr", "tidyr", "readr", "stringr",
  "purrr", "curl", "haven", "tibble"
)

to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install)

invisible(lapply(packages, library, character.only = TRUE))

sf::sf_use_s2(FALSE)
options(timeout = 7200)


# ── 1. Paths ─────────────────────────────────────────────────
base_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"

grid_path <- file.path(base_dir, "ghana_grid_005deg.shp")

manifest_path <- file.path(base_dir, "gaez_cocoa_selected_manifest.csv")

download_dir <- file.path(base_dir, "gaez_cocoa_tifs_selected")
dir.create(download_dir, showWarnings = FALSE, recursive = TRUE)

cache_dir <- file.path(base_dir, "gaez_cocoa_extraction_cache")
dir.create(cache_dir, showWarnings = FALSE, recursive = TRUE)

out_csv <- file.path(base_dir, "gaez_cocoa_grid_cell_extraction.csv")
out_dta <- file.path(base_dir, "gaez_cocoa_grid_cell_extraction.dta")
out_dictionary <- file.path(base_dir, "gaez_cocoa_grid_cell_extraction_dictionary.csv")


# ── 2. Parameters ────────────────────────────────────────────
# Use fixed class values to avoid slow/failing terra::freq() calls.
# Extra non-existing classes simply produce zero shares.
SUITABILITY_CLASSES <- 0:8

# Set TRUE only if you want to redownload the GeoTIFFs.
force_download <- FALSE

# Set TRUE only if you want to recompute all layers from scratch.
force_reextract <- FALSE


# ── 3. Helper functions ──────────────────────────────────────
is_url <- function(x) {
  grepl("^https?://", x, ignore.case = TRUE)
}

safe_stata_name <- function(x, max_len = 32) {
  x <- stringr::str_to_lower(as.character(x))
  x <- stringr::str_replace_all(x, "[^a-z0-9_]", "_")
  x <- stringr::str_replace_all(x, "_+", "_")
  x <- stringr::str_replace_all(x, "^_|_$", "")
  if (!grepl("^[a-z_]", x)) x <- paste0("v_", x)
  substr(x, 1, max_len)
}

short_year <- function(x) {
  x <- as.character(x)
  x <- stringr::str_replace_all(x, "[^0-9]", "")
  if (nchar(x) >= 8) {
    paste0("y", substr(x, 3, 4), substr(x, 7, 8))
  } else {
    paste0("y", x)
  }
}

short_rcp <- function(x) {
  x <- stringr::str_to_lower(as.character(x))
  dplyr::case_when(
    stringr::str_detect(x, "8\\.5|85") ~ "r85",
    stringr::str_detect(x, "4\\.5|45") ~ "r45",
    stringr::str_detect(x, "2\\.6|26") ~ "r26",
    stringr::str_detect(x, "6\\.0|60") ~ "r60",
    TRUE ~ safe_stata_name(x, 6)
  )
}

short_model <- function(x) {
  xl <- stringr::str_to_lower(as.character(x))
  dplyr::case_when(
    stringr::str_detect(xl, "miroc") ~ "mi",
    stringr::str_detect(xl, "noresm") ~ "no",
    stringr::str_detect(xl, "hadgem") ~ "ha",
    stringr::str_detect(xl, "ipsl") ~ "ip",
    stringr::str_detect(xl, "gfdl") ~ "gf",
    TRUE ~ safe_stata_name(x, 6)
  )
}

layer_code <- function(name) {
  dplyr::case_when(
    name == "sxHr0_coc"  ~ "si",   # suitability index
    name == "siHr0_coc"  ~ "sc",   # suitability class
    name == "yxHr0_coc"  ~ "ay",   # attainable yield
    name == "ylHr0_coc"  ~ "od",   # output density
    name == "sx1Hr0_coc" ~ "sh1",  # share VS+S
    name == "sx2Hr0_coc" ~ "sh2",  # share VS+S+MS
    name == "sx3Hr0_coc" ~ "sh3",  # share VS+S+MS+mS
    name == "wdlHr0_coc" ~ "wd",   # water deficit / irrigation requirement
    name == "etlHr0_coc" ~ "et",   # evapotranspiration
    TRUE ~ safe_stata_name(name, 8)
  )
}

layer_full_label <- function(name) {
  dplyr::case_when(
    name == "sxHr0_coc"  ~ "GAEZ cocoa suitability index, all land",
    name == "siHr0_coc"  ~ "GAEZ cocoa suitability class, all land",
    name == "yxHr0_coc"  ~ "GAEZ cocoa attainable yield, best suitability class",
    name == "ylHr0_coc"  ~ "GAEZ cocoa output density",
    name == "sx1Hr0_coc" ~ "GAEZ cocoa share of grid cell assessed as VS or S",
    name == "sx2Hr0_coc" ~ "GAEZ cocoa share of grid cell assessed as VS, S or MS",
    name == "sx3Hr0_coc" ~ "GAEZ cocoa share of grid cell assessed as VS, S, MS or mS",
    name == "wdlHr0_coc" ~ "GAEZ cocoa water deficit / net irrigation requirement",
    name == "etlHr0_coc" ~ "GAEZ cocoa actual crop evapotranspiration",
    TRUE ~ paste("GAEZ cocoa layer", name)
  )
}

scenario_code <- function(year, model, rcp) {
  paste(short_year(year), short_model(model), short_rcp(rcp), sep = "_")
}

stata_label <- function(x) {
  substr(as.character(x), 1, 80)
}

make_var_label <- function(full_label, year, model, rcp, water_supply, input_level,
                           co2, units, suffix = NULL) {
  
  lab <- paste(
    full_label,
    paste0("year/window: ", year),
    paste0("model: ", model),
    paste0("scenario: ", rcp),
    paste0("water: ", water_supply),
    paste0("input: ", input_level),
    paste0("CO2: ", co2),
    paste0("units: ", units),
    sep = "; "
  )
  
  if (!is.null(suffix)) lab <- paste(lab, suffix, sep = "; ")
  
  lab
}

download_or_use <- function(path_or_url, var_name) {
  if (!is_url(path_or_url)) {
    if (!file.exists(path_or_url)) {
      stop("Local GeoTIFF does not exist: ", path_or_url)
    }
    return(path_or_url)
  }
  
  out_file <- file.path(download_dir, paste0(safe_stata_name(var_name, 24), ".tif"))
  
  if (!file.exists(out_file) || force_download) {
    message("Downloading: ", var_name)
    curl::curl_download(
      url = path_or_url,
      destfile = out_file,
      mode = "wb",
      quiet = FALSE
    )
  } else {
    message("Using existing file: ", basename(out_file))
  }
  
  out_file
}

clean_raster <- function(r) {
  # Handles possible -9999-style missing values.
  terra::ifel(r <= -9990, NA, r)
}

exact_sum <- function(r, polygons, progress = TRUE) {
  exactextractr::exact_extract(
    r,
    polygons,
    function(values, coverage_fraction) {
      values[is.na(values)] <- 0
      sum(values * coverage_fraction, na.rm = TRUE)
    },
    progress = progress
  )
}

check_crs <- function(r, tif_path) {
  crs_txt <- terra::crs(r)
  if (is.na(crs_txt) || !nzchar(crs_txt)) {
    stop("Raster has no CRS: ", tif_path)
  }
  crs_txt
}


# ── 4. Read grid ─────────────────────────────────────────────
grid <- sf::st_read(grid_path, quiet = FALSE)

if (!"cell_id" %in% names(grid)) {
  stop("The grid shapefile does not contain a 'cell_id' column.")
}

grid <- grid |>
  dplyr::mutate(
    cell_id = as.integer(cell_id),
    grid_id = cell_id
  ) |>
  dplyr::select(cell_id, grid_id, geometry)

if (any(is.na(grid$cell_id))) {
  stop("Some cell_id values became NA after integer conversion.")
}

grid <- sf::st_make_valid(grid)

grid_m <- sf::st_transform(grid, 32630)

base_table <- grid_m |>
  dplyr::mutate(grid_area_km2 = as.numeric(sf::st_area(geometry)) / 1e6) |>
  sf::st_drop_geometry() |>
  dplyr::select(cell_id, grid_id, grid_area_km2) |>
  dplyr::arrange(cell_id)


# ── 5. Read manifest ─────────────────────────────────────────
if (!file.exists(manifest_path)) {
  stop("Manifest not found: ", manifest_path)
}

manifest <- readr::read_csv(manifest_path, show_col_types = FALSE)

required_cols <- c("var_name", "type", "path_or_url", "name", "year", "model", "rcp")
missing_cols <- setdiff(required_cols, names(manifest))

if (length(missing_cols) > 0) {
  stop("Manifest is missing columns: ", paste(missing_cols, collapse = ", "))
}

optional_cols <- c(
  "variable", "water_supply", "input_level",
  "c02_fertilization", "units", "download_url"
)

for (oc in optional_cols) {
  if (!oc %in% names(manifest)) manifest[[oc]] <- NA_character_
}

manifest <- manifest |>
  dplyr::mutate(
    type = stringr::str_to_lower(type),
    local_tif = purrr::map2_chr(path_or_url, var_name, download_or_use),
    layer_no = dplyr::row_number()
  )

if (!all(manifest$type %in% c("continuous", "categorical"))) {
  stop("Manifest type column must contain only 'continuous' or 'categorical'.")
}


# ── 6. Continuous extraction function ─────────────────────────
extract_continuous_layer <- function(row, grid_sf) {
  
  row <- as.list(row)
  
  code <- layer_code(row$name)
  scen <- scenario_code(row$year, row$model, row$rcp)
  
  out_var <- safe_stata_name(paste("g", code, scen, sep = "_"), 32)
  
  message("\nContinuous layer: ", row$name, " -> ", out_var)
  
  r <- terra::rast(row$local_tif)
  
  if (terra::nlyr(r) > 1) {
    message("  Raster has multiple bands. Using first band.")
    r <- r[[1]]
  }
  
  crs_txt <- check_crs(r, row$local_tif)
  
  r <- clean_raster(r)
  
  grid_r <- sf::st_transform(grid_sf, crs_txt)
  
  r_crop <- terra::crop(r, terra::vect(grid_r), snap = "out")
  
  pixel_area <- terra::cellSize(r_crop, unit = "m")
  valid_area <- terra::ifel(is.na(r_crop), NA, pixel_area)
  
  numerator <- r_crop * valid_area
  
  sum_num <- exact_sum(numerator, grid_r, progress = TRUE)
  sum_den <- exact_sum(valid_area, grid_r, progress = TRUE)
  
  mean_value <- dplyr::if_else(
    sum_den > 0,
    sum_num / sum_den,
    NA_real_
  )
  
  full_label <- make_var_label(
    full_label = layer_full_label(row$name),
    year = row$year,
    model = row$model,
    rcp = row$rcp,
    water_supply = row$water_supply,
    input_level = row$input_level,
    co2 = row$c02_fertilization,
    units = row$units,
    suffix = "exact area-weighted grid-cell mean"
  )
  
  data <- tibble::tibble(
    cell_id = grid_sf$cell_id,
    !!out_var := mean_value
  )
  
  dict <- tibble::tibble(
    stata_name = out_var,
    source_var_name = row$var_name,
    gaez_layer_name = row$name,
    extraction_type = "continuous_area_weighted_mean",
    class_value = NA_character_,
    year = as.character(row$year),
    model = as.character(row$model),
    rcp = as.character(row$rcp),
    water_supply = as.character(row$water_supply),
    input_level = as.character(row$input_level),
    co2_fertilization = as.character(row$c02_fertilization),
    units = as.character(row$units),
    stata_label = stata_label(full_label),
    full_label = full_label,
    local_tif = row$local_tif
  )
  
  list(data = data, dictionary = dict)
}


# ── 7. Categorical extraction function ────────────────────────
extract_categorical_layer <- function(row, grid_sf) {
  
  row <- as.list(row)
  
  code <- layer_code(row$name)
  scen <- scenario_code(row$year, row$model, row$rcp)
  
  message("\nCategorical layer: ", row$name)
  
  r <- terra::rast(row$local_tif)
  
  if (terra::nlyr(r) > 1) {
    message("  Raster has multiple bands. Using first band.")
    r <- r[[1]]
  }
  
  crs_txt <- check_crs(r, row$local_tif)
  
  r <- clean_raster(r)
  
  grid_r <- sf::st_transform(grid_sf, crs_txt)
  
  r_crop <- terra::crop(r, terra::vect(grid_r), snap = "out")
  
  classes <- SUITABILITY_CLASSES
  
  message("  Classes used: ", paste(classes, collapse = ", "))
  
  pixel_area <- terra::cellSize(r_crop, unit = "m")
  valid_area <- terra::ifel(is.na(r_crop), NA, pixel_area)
  
  total_valid_area <- exact_sum(valid_area, grid_r, progress = TRUE)
  
  out <- tibble::tibble(cell_id = grid_sf$cell_id)
  dict_list <- list()
  
  share_matrix <- matrix(
    NA_real_,
    nrow = nrow(grid_sf),
    ncol = length(classes)
  )
  
  colnames(share_matrix) <- paste0("class_", classes)
  
  for (j in seq_along(classes)) {
    
    cls <- classes[j]
    
    class_share_var <- safe_stata_name(
      paste("g", code, paste0("c", cls), "sh", scen, sep = "_"),
      32
    )
    
    class_pct_var <- safe_stata_name(
      paste("g", code, paste0("c", cls), "pct", scen, sep = "_"),
      32
    )
    
    message("  Extracting class ", cls, " -> ", class_share_var)
    
    class_mask <- terra::ifel(
      is.na(r_crop),
      NA,
      terra::ifel(r_crop == cls, 1, 0)
    )
    
    class_area_r <- class_mask * pixel_area
    
    class_area <- exact_sum(class_area_r, grid_r, progress = FALSE)
    
    class_share <- dplyr::if_else(
      total_valid_area > 0,
      class_area / total_valid_area,
      NA_real_
    )
    
    class_pct <- class_share * 100
    
    share_matrix[, j] <- class_share
    
    out[[class_share_var]] <- class_share
    out[[class_pct_var]] <- class_pct
    
    full_label_share <- make_var_label(
      full_label = layer_full_label(row$name),
      year = row$year,
      model = row$model,
      rcp = row$rcp,
      water_supply = row$water_supply,
      input_level = row$input_level,
      co2 = row$c02_fertilization,
      units = "share",
      suffix = paste0("grid-cell share in suitability class ", cls)
    )
    
    full_label_pct <- make_var_label(
      full_label = layer_full_label(row$name),
      year = row$year,
      model = row$model,
      rcp = row$rcp,
      water_supply = row$water_supply,
      input_level = row$input_level,
      co2 = row$c02_fertilization,
      units = "percent",
      suffix = paste0("grid-cell percent in suitability class ", cls)
    )
    
    dict_list[[length(dict_list) + 1]] <- tibble::tibble(
      stata_name = class_share_var,
      source_var_name = row$var_name,
      gaez_layer_name = row$name,
      extraction_type = "categorical_class_share",
      class_value = as.character(cls),
      year = as.character(row$year),
      model = as.character(row$model),
      rcp = as.character(row$rcp),
      water_supply = as.character(row$water_supply),
      input_level = as.character(row$input_level),
      co2_fertilization = as.character(row$c02_fertilization),
      units = "share_0_1",
      stata_label = stata_label(full_label_share),
      full_label = full_label_share,
      local_tif = row$local_tif
    )
    
    dict_list[[length(dict_list) + 1]] <- tibble::tibble(
      stata_name = class_pct_var,
      source_var_name = row$var_name,
      gaez_layer_name = row$name,
      extraction_type = "categorical_class_percent",
      class_value = as.character(cls),
      year = as.character(row$year),
      model = as.character(row$model),
      rcp = as.character(row$rcp),
      water_supply = as.character(row$water_supply),
      input_level = as.character(row$input_level),
      co2_fertilization = as.character(row$c02_fertilization),
      units = "percent",
      stata_label = stata_label(full_label_pct),
      full_label = full_label_pct,
      local_tif = row$local_tif
    )
  }
  
  # Dominant suitability class by area share.
  dom_var <- safe_stata_name(
    paste("g", code, "dom", scen, sep = "_"),
    32
  )
  
  dominant_class <- apply(share_matrix, 1, function(x) {
    if (all(is.na(x)) || sum(x, na.rm = TRUE) == 0) {
      return(NA_integer_)
    }
    classes[which.max(replace(x, is.na(x), -Inf))]
  })
  
  out[[dom_var]] <- as.integer(dominant_class)
  
  full_label_dom <- make_var_label(
    full_label = layer_full_label(row$name),
    year = row$year,
    model = row$model,
    rcp = row$rcp,
    water_supply = row$water_supply,
    input_level = row$input_level,
    co2 = row$c02_fertilization,
    units = "class code",
    suffix = "dominant suitability class by grid-cell area"
  )
  
  dict_list[[length(dict_list) + 1]] <- tibble::tibble(
    stata_name = dom_var,
    source_var_name = row$var_name,
    gaez_layer_name = row$name,
    extraction_type = "categorical_dominant_class",
    class_value = NA_character_,
    year = as.character(row$year),
    model = as.character(row$model),
    rcp = as.character(row$rcp),
    water_supply = as.character(row$water_supply),
    input_level = as.character(row$input_level),
    co2_fertilization = as.character(row$c02_fertilization),
    units = "class_code",
    stata_label = stata_label(full_label_dom),
    full_label = full_label_dom,
    local_tif = row$local_tif
  )
  
  list(
    data = out,
    dictionary = dplyr::bind_rows(dict_list)
  )
}


# ── 8. Cached extraction wrapper ──────────────────────────────
extract_one_layer_cached <- function(row, grid_sf) {
  
  row_list <- as.list(row)
  
  cache_file <- file.path(
    cache_dir,
    paste0(
      sprintf("%03d", as.integer(row_list$layer_no)),
      "_",
      safe_stata_name(row_list$name, 10),
      "_",
      safe_stata_name(row_list$year, 10),
      "_",
      safe_stata_name(row_list$model, 10),
      "_",
      safe_stata_name(row_list$rcp, 10),
      ".rds"
    )
  )
  
  if (file.exists(cache_file) && !force_reextract) {
    message("Using cached extraction: ", basename(cache_file))
    return(readRDS(cache_file))
  }
  
  if (row_list$type == "continuous") {
    res <- extract_continuous_layer(row, grid_sf)
  } else if (row_list$type == "categorical") {
    res <- extract_categorical_layer(row, grid_sf)
  } else {
    stop("Unknown layer type: ", row_list$type)
  }
  
  saveRDS(res, cache_file)
  
  res
}


# ── 9. Run extraction over all manifest layers ────────────────
extracted <- vector("list", nrow(manifest))

for (i in seq_len(nrow(manifest))) {
  
  row_i <- manifest[i, ]
  
  message("\n============================================================")
  message("Layer ", i, " of ", nrow(manifest), ": ", row_i$name)
  message("Type: ", row_i$type)
  message("Year/window: ", row_i$year, " | Model: ", row_i$model, " | RCP: ", row_i$rcp)
  message("============================================================")
  
  extracted[[i]] <- extract_one_layer_cached(row_i, grid)
}


# ── 10. Merge extracted variables to cell_id-level table ──────
data_tables <- purrr::map(extracted, "data")
dict_tables <- purrr::map(extracted, "dictionary")

gaez_data <- data_tables |>
  purrr::reduce(dplyr::left_join, by = "cell_id")

dictionary <- dict_tables |>
  dplyr::bind_rows()

out <- base_table |>
  dplyr::left_join(gaez_data, by = "cell_id") |>
  dplyr::arrange(cell_id)


# ── 11. Add dictionary rows for base columns ──────────────────
base_dict <- tibble::tibble(
  stata_name = c("cell_id", "grid_id", "grid_area_km2"),
  source_var_name = c("cell_id", "grid_id", "grid_area_km2"),
  gaez_layer_name = NA_character_,
  extraction_type = c("grid identifier", "grid identifier duplicate", "grid area"),
  class_value = NA_character_,
  year = NA_character_,
  model = NA_character_,
  rcp = NA_character_,
  water_supply = NA_character_,
  input_level = NA_character_,
  co2_fertilization = NA_character_,
  units = c("integer", "integer", "km2"),
  stata_label = c(
    "Grid cell ID used across all Ghana cocoa-potential outputs",
    "Duplicate of cell_id for grid-level merge convenience",
    "Grid-cell area in square kilometres"
  ),
  full_label = c(
    "Grid cell ID used across all Ghana cocoa-potential outputs",
    "Duplicate of cell_id for grid-level merge convenience",
    "Grid-cell area in square kilometres, computed in EPSG:32630"
  ),
  local_tif = NA_character_
)

dictionary <- dplyr::bind_rows(base_dict, dictionary)


# ── 12. Safety checks before Stata export ─────────────────────
too_long <- names(out)[nchar(names(out)) > 32]
if (length(too_long) > 0) {
  stop(
    "Some variable names exceed Stata's 32-character limit:\n",
    paste(too_long, collapse = "\n")
  )
}

dup_names <- names(out)[duplicated(names(out))]
if (length(dup_names) > 0) {
  stop(
    "Duplicate variable names found in output table:\n",
    paste(unique(dup_names), collapse = "\n")
  )
}

# Apply variable labels.
label_lookup <- dictionary |>
  dplyr::select(stata_name, stata_label) |>
  dplyr::distinct() |>
  tibble::deframe()

for (v in names(out)) {
  if (v %in% names(label_lookup)) {
    attr(out[[v]], "label") <- label_lookup[[v]]
  }
}


# ── 13. Export CSV, Stata .dta, and dictionary ────────────────
readr::write_csv(out, out_csv)

haven::write_dta(
  data = out,
  path = out_dta,
  version = 15
)

readr::write_csv(dictionary, out_dictionary)

message("\nDone.")
message("CSV saved to:        ", out_csv)
message("Stata .dta saved to: ", out_dta)
message("Dictionary saved to: ", out_dictionary)
message("Cache saved in:      ", cache_dir)
message("Rows: ", nrow(out))
message("Columns: ", ncol(out))