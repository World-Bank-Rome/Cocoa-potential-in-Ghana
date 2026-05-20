
  
# ================================================================================
# ================================================================================


  required_pkgs <- c(
    "sf",
    "terra",
    "exactextractr",
    "dplyr",
    "stringr",
    "readr",
    "tibble",
    "haven"
  )

new_pkgs <- required_pkgs[!required_pkgs %in% rownames(installed.packages())]
if (length(new_pkgs) > 0) {
  install.packages(new_pkgs)
}

invisible(lapply(required_pkgs, library, character.only = TRUE))

sf::sf_use_s2(FALSE)


# ================================================================================
#  1. User paths and settings
# ================================================================================

  base_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential"

grid_shp <- file.path(base_dir, "Temp", "ghana_grid_005deg.shp")

raw_input <- file.path(base_dir, "Rawdata", "20309938")

out_dir <- file.path(base_dir, "Temp")

out_dta <- file.path(out_dir, "ghana_grid_005deg_labour_ilo.dta")
out_xwalk <- file.path(out_dir, "ghana_grid_005deg_labour_ilo_variable_crosswalk.csv")
out_log <- file.path(out_dir, "ghana_grid_005deg_labour_ilo_processing_log.txt")

# Requested statistic: average cell value.
# Alternative for total counts: set EXTRACT_STAT <- "sum"
EXTRACT_STAT <- "mean"

# Assume Ghana grid is lon/lat if CRS is missing.
ASSUME_GRID_CRS_IF_MISSING <- 4326


# ================================================================================
#2. Helper functions
# ================================================================================

  msg <- function(...) {
    cat(format(Sys.time(), "%Y-%m-%d %H:%M:%S"), "-", ..., "\n")
  }

make_stata_name <- function(x) {
  x <- tolower(x)
  x <- stringr::str_replace_all(x, "[^a-z0-9_]", "_")
  x <- stringr::str_replace_all(x, "_+", "_")
  x <- stringr::str_replace_all(x, "^_|_$", "")
  x <- ifelse(stringr::str_detect(x, "^[0-9]"), paste0("v_", x), x)
  x <- substr(x, 1, 32)
  make.unique(x, sep = "_")
}

set_var_label <- function(df, var, lab) {
  if (var %in% names(df)) {
    attr(df[[var]], "label") <- substr(lab, 1, 80)
  }
  df
}

resolve_raw_dir <- function(raw_input, out_dir) {
  # Case 1: raw_input is already a folder
  if (dir.exists(raw_input)) {
    return(normalizePath(raw_input, winslash = "/", mustWork = TRUE))
  }
  
  # Case 2: raw_input is a zip file without .zip in the visible path
  if (file.exists(raw_input) && !dir.exists(raw_input)) {
    unzip_dir <- file.path(out_dir, "20309938_unzipped")
    if (!dir.exists(unzip_dir)) dir.create(unzip_dir, recursive = TRUE)
    utils::unzip(raw_input, exdir = unzip_dir)
    return(normalizePath(unzip_dir, winslash = "/", mustWork = TRUE))
  }
  
  # Case 3: raw_input.zip exists
  zip_candidate <- paste0(raw_input, ".zip")
  if (file.exists(zip_candidate)) {
    unzip_dir <- file.path(out_dir, "20309938_unzipped")
    if (!dir.exists(unzip_dir)) dir.create(unzip_dir, recursive = TRUE)
    utils::unzip(zip_candidate, exdir = unzip_dir)
    return(normalizePath(unzip_dir, winslash = "/", mustWork = TRUE))
  }
  
  stop(
    "Could not find the labour-market data folder or zip. Checked:\n",
    raw_input, "\n",
    zip_candidate
  )
}

extract_one_raster <- function(raster_path, grid_sf, stat = "mean") {
  r <- terra::rast(raster_path)
  
  if (is.na(terra::crs(r))) {
    stop("Raster has no CRS: ", raster_path)
  }
  
  raster_crs <- sf::st_crs(terra::crs(r))
  grid_use <- sf::st_transform(grid_sf, raster_crs)
  
  # Crop raster to grid extent for speed.
  grid_vect <- terra::vect(grid_use)
  r_crop <- terra::crop(r, grid_vect)
  
  if (stat == "mean") {
    vals <- exactextractr::exact_extract(r_crop, grid_use, "mean", progress = FALSE)
  } else if (stat == "sum") {
    vals <- exactextractr::exact_extract(r_crop, grid_use, "sum", progress = FALSE)
  } else {
    stop("Unsupported EXTRACT_STAT. Use 'mean' or 'sum'.")
  }
  
  as.numeric(vals)
}


# ================================================================================
#3. Resolve raw data folder and list source files
# ================================================================================

  dir.create(out_dir, showWarnings = FALSE, recursive = TRUE)

raw_dir <- resolve_raw_dir(raw_input, out_dir)

tif_files <- list.files(
  raw_dir,
  pattern = "\\.tif$",
  full.names = TRUE,
  ignore.case = TRUE
)

if (length(tif_files) == 0) {
  stop("No .tif files found in: ", raw_dir)
}

readme_file <- file.path(raw_dir, "read_me.txt")
pdf_file <- file.path(raw_dir, "wp165_web.pdf")

msg("Raw data folder:", raw_dir)
msg("Number of GeoTIFF files found:", length(tif_files))

if (file.exists(readme_file)) {
  msg("Found read_me.txt")
} else {
  warning("read_me.txt not found in raw folder.")
}

if (file.exists(pdf_file)) {
  msg("Found wp165_web.pdf")
} else {
  warning("wp165_web.pdf not found in raw folder.")
}


# ================================================================================
#4. Variable dictionary based on read_me.txt and ILO Working Paper 165
# ================================================================================

  # Stems are filenames without ".tif".
  # Labels are kept <= 80 characters for Stata compatibility.
  
  var_dictionary <- tibble::tribble(
    ~stem,                         ~stata_name,                 ~stata_label,
    "AdRF_Et_0.005",               "avg_empl_total",            "Mean predicted total employment per 0.005-deg cell",
    "AdRF_Etag1_0.005",            "avg_empl_agri",             "Mean predicted agriculture employment per 0.005-deg cell",
    "AdRF_Etchild_di_0.005",       "avg_child_labour",          "Mean predicted child labour per 0.005-deg cell",
    "AdRF_Etees_0.005",            "avg_empl_employees",        "Mean predicted employee/wage employment per 0.005-deg cell",
    "AdRF_Eths_0.005",             "avg_empl_high_skill",       "Mean predicted high-skilled employment per 0.005-deg cell",
    "AdRF_Etind1_0.005",           "avg_empl_industry",         "Mean predicted industry employment per 0.005-deg cell",
    "AdRF_Etls_0.005",             "avg_empl_low_skill",        "Mean predicted low-skilled employment per 0.005-deg cell",
    "AdRF_Etm_0.005",              "avg_empl_male",             "Mean predicted male employment per 0.005-deg cell",
    "AdRF_Etma1_0.005",            "avg_empl_manufacturing",    "Mean predicted manufacturing employment per 0.005-deg cell",
    "AdRF_Etmi1_0.005",            "avg_empl_mining",           "Mean predicted mining employment per 0.005-deg cell",
    "AdRF_Etold_0.005",            "avg_empl_older",            "Mean predicted older-worker employment >55 per 0.005-deg cell",
    "AdRF_Etpa_0.005",             "avg_empl_prime_age",        "Mean predicted prime-age employment 25-54 per 0.005-deg cell",
    "AdRF_Etse_0.005",             "avg_empl_self_emp",         "Mean predicted self-employment per 0.005-deg cell",
    "AdRF_Etserv1_di_0.005",       "avg_empl_services",         "Mean predicted services employment per 0.005-deg cell",
    "AdRF_Etw_0.005",              "avg_empl_female",           "Mean predicted female employment per 0.005-deg cell",
    "AdRF_Ety_0.005",              "avg_empl_youth",            "Mean predicted youth employment 15-24 per 0.005-deg cell",
    "AdRF_neet_0.005",             "avg_neet",                  "Mean predicted NEET persons per 0.005-deg cell",
    "AdRF_pop_0.005",              "avg_pop_total",             "Mean predicted total population per 0.005-deg cell",
    "AdRF_popchild_0.005",         "avg_pop_child",             "Mean predicted child population per 0.005-deg cell",
    "AdRF_Ut_0.005",               "avg_unemployed",            "Mean predicted unemployed persons per 0.005-deg cell",
    "AdRF_wap_0.005",              "avg_wap_total",             "Mean predicted working-age population 15+ per 0.005-deg cell",
    "AdRF_wap_m_0.005",            "avg_wap_male",              "Mean predicted male working-age population per 0.005-deg cell",
    "AdRF_wap_old_di_0.005",       "avg_wap_older",             "Mean predicted older working-age population >55 per 0.005-deg cell",
    "AdRF_wap_pa_0.005",           "avg_wap_prime_age",         "Mean predicted prime-age population 25-54 per 0.005-deg cell",
    "AdRF_wap_w_0.005",            "avg_wap_female",            "Mean predicted female working-age population per 0.005-deg cell",
    "AdRF_wap_y_0.005",            "avg_wap_youth",             "Mean predicted youth working-age population 15-24 per 0.005-deg cell"
  )

available_stems <- tools::file_path_sans_ext(basename(tif_files))

available_tbl <- tibble::tibble(
  raster_file = tif_files,
  stem = tools::file_path_sans_ext(basename(tif_files))
) |>
  dplyr::left_join(var_dictionary, by = "stem")

# If unexpected rasters exist, keep them with safe generated names.
unknown <- is.na(available_tbl$stata_name)
if (any(unknown)) {
  available_tbl$stata_name[unknown] <- make_stata_name(
    paste0("avg_", available_tbl$stem[unknown])
  )
  available_tbl$stata_label[unknown] <- paste0(
    "Mean raster value per 0.005-deg cell: ",
    available_tbl$stem[unknown]
  )
}

# Ensure Stata names are valid, unique, and <= 32 chars.
available_tbl$stata_name <- make_stata_name(available_tbl$stata_name)

missing_expected <- setdiff(var_dictionary$stem, available_stems)

if (length(missing_expected) > 0) {
  warning(
    "Some rasters listed in the dictionary/readme were not found and will be skipped:\n",
    paste(missing_expected, collapse = "\n")
  )
}

readr::write_csv(available_tbl, out_xwalk)


#/* ================================================================================
#  5. Import grid shapefile
#================================================================================ */
  
  if (!file.exists(grid_shp)) {
    stop("Grid shapefile not found: ", grid_shp)
  }

msg("Reading grid shapefile:", grid_shp)

grid_sf <- sf::st_read(grid_shp, quiet = TRUE)

if (is.na(sf::st_crs(grid_sf))) {
  warning(
    "Grid shapefile has no CRS. Assigning EPSG:",
    ASSUME_GRID_CRS_IF_MISSING,
    ". Check this if results look spatially wrong."
  )
  sf::st_crs(grid_sf) <- ASSUME_GRID_CRS_IF_MISSING
}

# Validate geometries.
grid_sf <- sf::st_make_valid(grid_sf)

# Create stable feature order.
grid_sf$.__rowid__ <- seq_len(nrow(grid_sf))

# Preserve original attributes but make names Stata-safe.
grid_attrs <- sf::st_drop_geometry(grid_sf)

orig_attr_names <- names(grid_attrs)
new_attr_names <- make_stata_name(orig_attr_names)
names(grid_attrs) <- new_attr_names

# Add/standardize a grid_id.
if ("cell_id" %in% names(grid_attrs)) {
  grid_attrs$grid_id <- as.character(grid_attrs$cell_id)
} else if ("id" %in% names(grid_attrs)) {
  grid_attrs$grid_id <- as.character(grid_attrs$id)
} else {
  grid_attrs$grid_id <- sprintf("grid_%06d", seq_len(nrow(grid_attrs)))
}

# Add centroid coordinates in lon/lat for easy Stata/GIS checks.
grid_cent <- sf::st_centroid(sf::st_transform(grid_sf, 4326))
cent_xy <- sf::st_coordinates(grid_cent)

grid_attrs$grid_lon <- as.numeric(cent_xy[, 1])
grid_attrs$grid_lat <- as.numeric(cent_xy[, 2])

grid_attrs <- grid_attrs |>
  dplyr::relocate(grid_id, grid_lon, grid_lat)

grid_attrs <- grid_attrs |>
  dplyr::select(-dplyr::any_of("rowid"))


#/* ================================================================================
#  6. Extract average raster-cell value for each grid polygon
#================================================================================ */
  
  msg("Starting zonal extraction with statistic:", EXTRACT_STAT)

result_df <- grid_attrs

for (i in seq_len(nrow(available_tbl))) {
  f <- available_tbl$raster_file[i]
  v <- available_tbl$stata_name[i]
  
  msg("[", i, "/", nrow(available_tbl), "] Extracting:", basename(f), "->", v)
  
  result_df[[v]] <- extract_one_raster(
    raster_path = f,
    grid_sf = grid_sf,
    stat = EXTRACT_STAT
  )
}

msg("Extraction completed.")


#/* ================================================================================
#  7. Apply variable labels for Stata
#================================================================================ */
  
  result_df <- set_var_label(result_df, "grid_id",  "Unique 0.05-deg grid-cell identifier")
result_df <- set_var_label(result_df, "grid_lon", "Grid-cell centroid longitude EPSG:4326")
result_df <- set_var_label(result_df, "grid_lat", "Grid-cell centroid latitude EPSG:4326")

for (i in seq_len(nrow(available_tbl))) {
  result_df <- set_var_label(
    result_df,
    available_tbl$stata_name[i],
    available_tbl$stata_label[i]
  )
}

attr(result_df, "label") <- paste0(
  "Ghana 0.05-deg grid with mean ILO gridded labour-market values; stat=", 
  EXTRACT_STAT
)


#/* ================================================================================
#  8. Basic QA checks
#================================================================================ */
  
  qa_vars <- available_tbl$stata_name

qa_summary <- result_df |>
  dplyr::summarise(
    dplyr::across(
      dplyr::all_of(qa_vars),
      list(
        n_nonmiss = ~sum(!is.na(.x)),
        mean = ~mean(.x, na.rm = TRUE),
        min = ~min(.x, na.rm = TRUE),
        max = ~max(.x, na.rm = TRUE)
      ),
      .names = "{.col}_{.fn}"
    )
  )

qa_file <- file.path(out_dir, "ghana_grid_005deg_labour_ilo_QA_summary.csv")
readr::write_csv(qa_summary, qa_file)

# Processing log
log_lines <- c(
  paste0("Run time: ", Sys.time()),
  paste0("Grid shapefile: ", grid_shp),
  paste0("Raw data folder: ", raw_dir),
  paste0("Statistic extracted: ", EXTRACT_STAT),
  paste0("Number of grid polygons: ", nrow(grid_sf)),
  paste0("Number of rasters processed: ", nrow(available_tbl)),
  "",
  "Rasters processed:",
  paste0(" - ", basename(available_tbl$raster_file), " -> ", available_tbl$stata_name),
  "",
  "Expected rasters not found:",
  if (length(missing_expected) == 0) " - none" else paste0(" - ", missing_expected),
  "",
  paste0("Output DTA: ", out_dta),
  paste0("Variable crosswalk: ", out_xwalk),
  paste0("QA summary: ", qa_file)
)

writeLines(log_lines, out_log)


#/* ================================================================================
#  9. Export final Stata dataset
#================================================================================ */
  
  # haven writes Stata variable labels from the "label" attribute of each column.
  haven::write_dta(
    data = result_df,
    path = out_dta,
    version = 14,
    label = attr(result_df, "label")
  )

msg("Done. Stata dataset saved to:", out_dta)
msg("Variable crosswalk saved to:", out_xwalk)
msg("QA summary saved to:", qa_file)
msg("Processing log saved to:", out_log)


#/* ================================================================================
#  10. Optional: quick Stata-label verification inside R
#================================================================================ */
  
  test_dta <- haven::read_dta(out_dta)

msg("Export verification:")
msg("Rows:", nrow(test_dta))
msg("Columns:", ncol(test_dta))
msg("Example variable label for avg_empl_total:")
print(attr(test_dta$avg_empl_total, "label"))