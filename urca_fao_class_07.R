# ============================================================
# URCA Extraction — Ghana Grid
# Dataset : Urban-Rural Catchment Areas (URCA).tif
# Source  : local GeoTIFF already saved in /Temp
# Grid    : Ghana reference grid shapefile
# Output  : modal URCA class per grid cell
#           + optional class shares
#           + well-labelled Stata .dta files
# ============================================================


# ── 0. Packages ──────────────────────────────────────────────
packages <- c(
  "sf", "terra", "exactextractr",
  "data.table", "dplyr", "stringr",
  "haven", "tibble", "readr"
)

to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install)

invisible(lapply(packages, library, character.only = TRUE))

sf::sf_use_s2(FALSE)
options(timeout = 7200)

# Optional: safer temp folder for terra
base_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"
terra_tmp <- file.path(base_dir, "terra_tmp")
dir.create(terra_tmp, recursive = TRUE, showWarnings = FALSE)
terra::terraOptions(tempdir = terra_tmp)


# ── 1. Paths ─────────────────────────────────────────────────
grid_path <- file.path(base_dir, "ghana_grid_005deg.shp")

urca_tif <- file.path(base_dir, "Urban-Rural Catchment Areas (URCA).tif")

out_mode_csv  <- file.path(base_dir, "urca_mode_ghana_grid.csv")
out_mode_dta  <- file.path(base_dir, "urca_mode_ghana_grid.dta")
out_mode_dict <- file.path(base_dir, "urca_mode_ghana_grid_dictionary.csv")

out_share_csv  <- file.path(base_dir, "urca_class_shares_ghana_grid.csv")
out_share_dta  <- file.path(base_dir, "urca_class_shares_ghana_grid.dta")
out_share_dict <- file.path(base_dir, "urca_class_shares_ghana_grid_dictionary.csv")


# ── 2. Parameters ────────────────────────────────────────────
# URCA raster classes are expected to be 1–30.
URCA_CLASSES <- 1:30

# Common NoData code in the URCA raster.
URCA_NODATA <- 128

# Save full class area/share table as well as modal class table.
EXPORT_ALL_CLASS_SHARES <- TRUE

# Stata value labels for URCA classes.
# haven::write_dta() will export these as Stata value labels attached
# to urca_mode_class in the modal .dta output.
URCA_VALUE_LABELS <- c(
  "Large city (>5 million)" = 1L,
  "Large city (1-5 million)" = 2L,
  "Intermediate city (500,000-1 million)" = 3L,
  "Intermediate city (250,000-500,000)" = 4L,
  "Small city (100,000-250,000)" = 5L,
  "Small city (50,000-100,000)" = 6L,
  "Town (20,000-50,000)" = 7L,
  "<1 hour to large city (>5 million)" = 8L,
  "<1 hour to large city (1-5 million)" = 9L,
  "<1 hour to intermediate city (500,000-1 million)" = 10L,
  "<1 hour to intermediate city (250,000-500,000)" = 11L,
  "<1 hour to small city (100,000-250,000)" = 12L,
  "<1 hour to small city (50,000-100,000)" = 13L,
  "<1 hour to town (20,000-50,000)" = 14L,
  "1-2 hours to large city (>5 million)" = 15L,
  "1-2 hours to large city (1-5 million)" = 16L,
  "1-2 hours to intermediate city (500,000-1 million)" = 17L,
  "1-2 hours to intermediate city (250,000-500,000)" = 18L,
  "1-2 hours to small city (100,000-250,000)" = 19L,
  "1-2 hours to small city (50,000-100,000)" = 20L,
  "1-2 hours to town (20,000-50,000)" = 21L,
  "2-3 hours to large city (>5 million)" = 22L,
  "2-3 hours to large city (1-5 million)" = 23L,
  "2-3 hours to intermediate city (500,000-1 million)" = 24L,
  "2-3 hours to intermediate city (250,000-500,000)" = 25L,
  "2-3 hours to small city (100,000-250,000)" = 26L,
  "2-3 hours to small city (50,000-100,000)" = 27L,
  "2-3 hours to town (20,000-50,000)" = 28L,
  "Dispersed towns (>3 hours to any city)" = 29L,
  "Hinterland (>3 hours to any city)" = 30L
)

# Lookup vector used for readable string columns in the CSV/DTA.
URCA_LABEL_TEXT <- stats::setNames(
  names(URCA_VALUE_LABELS),
  as.character(unname(URCA_VALUE_LABELS))
)


# ── 3. Helper functions ──────────────────────────────────────
stata_label <- function(x) {
  substr(as.character(x), 1, 80)
}

safe_stata_name <- function(x, max_len = 32) {
  x <- stringr::str_to_lower(as.character(x))
  x <- stringr::str_replace_all(x, "[^a-z0-9_]", "_")
  x <- stringr::str_replace_all(x, "_+", "_")
  x <- stringr::str_replace_all(x, "^_|_$", "")
  x <- ifelse(grepl("^[a-z_]", x), x, paste0("v_", x))
  substr(x, 1, max_len)
}

make_unique_stata_names <- function(nms) {
  out <- safe_stata_name(nms, 32)
  
  for (i in seq_along(out)) {
    if (sum(out[seq_len(i)] == out[i]) > 1) {
      base <- substr(out[i], 1, 28)
      j <- 1
      candidate <- paste0(base, "_", j)
      
      while (candidate %in% out[seq_len(i - 1)]) {
        j <- j + 1
        candidate <- paste0(base, "_", j)
      }
      
      out[i] <- candidate
    }
  }
  
  out
}

apply_stata_labels <- function(df, dictionary) {
  for (i in seq_len(nrow(dictionary))) {
    v <- dictionary$stata_name[i]
    if (v %in% names(df)) {
      attr(df[[v]], "label") <- dictionary$stata_label[i]
    }
  }
  df
}

add_urca_value_label <- function(df) {
  if ("urca_mode_class" %in% names(df)) {
    df$urca_mode_class <- haven::labelled(
      as.integer(df$urca_mode_class),
      labels = URCA_VALUE_LABELS,
      label = "Modal URCA class within grid cell"
    )
  }
  df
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


# ── 4. Safety checks ─────────────────────────────────────────
if (!file.exists(grid_path)) {
  stop("Grid shapefile not found: ", grid_path)
}

if (!file.exists(urca_tif)) {
  stop("URCA GeoTIFF not found: ", urca_tif)
}


# ── 5. Read grid ─────────────────────────────────────────────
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

if (anyDuplicated(grid$cell_id) > 0) {
  stop("cell_id is not unique in the grid.")
}

grid <- sf::st_make_valid(grid)
grid_ll <- sf::st_transform(grid, 4326)

cell_ids <- grid_ll$cell_id


# ── 6. Read and crop URCA raster ─────────────────────────────
message("Reading URCA raster from: ", urca_tif)

urca <- terra::rast(urca_tif)

if (is.na(terra::crs(urca)) || !nzchar(terra::crs(urca))) {
  stop("URCA raster has no CRS.")
}

grid_r <- sf::st_transform(grid_ll, terra::crs(urca))

bb <- sf::st_bbox(grid_r)
buffer_deg <- 0.05

crop_ext <- terra::ext(
  as.numeric(bb["xmin"]) - buffer_deg,
  as.numeric(bb["xmax"]) + buffer_deg,
  as.numeric(bb["ymin"]) - buffer_deg,
  as.numeric(bb["ymax"]) + buffer_deg
)

message("Cropping URCA raster to Ghana grid extent...")

urca_crop <- terra::crop(urca, crop_ext, snap = "out")

# Set NoData and out-of-range values to NA.
urca_crop <- terra::ifel(
  urca_crop == URCA_NODATA | urca_crop < min(URCA_CLASSES) | urca_crop > max(URCA_CLASSES),
  NA,
  urca_crop
)

names(urca_crop) <- "urca_class"


# ── 7. Compute class areas and shares ─────────────────────────
message("Computing valid URCA raster area inside each grid cell...")

pixel_area <- terra::cellSize(urca_crop, unit = "m")
valid_area <- terra::ifel(is.na(urca_crop), NA, pixel_area)

valid_area_m2 <- exact_sum(valid_area, grid_r, progress = TRUE)

class_area_dt <- data.table::data.table(
  cell_id = cell_ids,
  urca_valid_area_m2 = valid_area_m2,
  urca_valid_area_km2 = valid_area_m2 / 1e6
)

message("Computing URCA class areas and shares...")

for (cls in URCA_CLASSES) {
  message("  URCA class ", cls)
  
  class_mask <- terra::ifel(
    is.na(urca_crop),
    NA,
    terra::ifel(urca_crop == cls, 1, 0)
  )
  
  class_area_r <- class_mask * pixel_area
  
  cls_area <- exact_sum(
    class_area_r,
    grid_r,
    progress = FALSE
  )
  
  area_col  <- paste0("urca_c", sprintf("%02d", cls), "_area_m2")
  share_col <- paste0("urca_c", sprintf("%02d", cls), "_share")
  pct_col   <- paste0("urca_c", sprintf("%02d", cls), "_pct")
  
  class_area_dt[, (area_col) := cls_area]
  
  class_area_dt[, (share_col) := data.table::fifelse(
    urca_valid_area_m2 > 0,
    cls_area / urca_valid_area_m2,
    NA_real_
  )]
  
  class_area_dt[, (pct_col) := data.table::fifelse(
    urca_valid_area_m2 > 0,
    100 * cls_area / urca_valid_area_m2,
    NA_real_
  )]
  
  rm(class_mask, class_area_r, cls_area)
  gc()
}


# ── 8. Compute modal URCA class per grid cell ─────────────────
share_cols <- paste0("urca_c", sprintf("%02d", URCA_CLASSES), "_share")

share_mat <- as.matrix(class_area_dt[, ..share_cols])

mode_class <- apply(share_mat, 1, function(x) {
  if (all(is.na(x)) || sum(x, na.rm = TRUE) == 0) {
    return(NA_integer_)
  }
  URCA_CLASSES[which.max(replace(x, is.na(x), -Inf))]
})

mode_share <- apply(share_mat, 1, function(x) {
  if (all(is.na(x)) || sum(x, na.rm = TRUE) == 0) {
    return(NA_real_)
  }
  max(x, na.rm = TRUE)
})

mode_out <- data.table::data.table(
  cell_id = as.integer(class_area_dt$cell_id),
  grid_id = as.integer(class_area_dt$cell_id),
  urca_mode_class = as.integer(mode_class),
  urca_mode_share = mode_share,
  urca_mode_pct = mode_share * 100,
  urca_valid_area_m2 = class_area_dt$urca_valid_area_m2,
  urca_valid_area_km2 = class_area_dt$urca_valid_area_km2,
  urca_mode_label = ifelse(
    is.na(mode_class),
    NA_character_,
    unname(URCA_LABEL_TEXT[as.character(mode_class)])
  ),
  urca_mode_label_note = ifelse(
    is.na(mode_class),
    NA_character_,
    paste0(
      "Official URCA class label for modal raster code ",
      mode_class
    )
  )
)

data.table::setorder(mode_out, cell_id)
data.table::setorder(class_area_dt, cell_id)


# ── 9. Build modal-output dictionary ──────────────────────────
mode_dictionary <- tibble::tibble(
  original_name = names(mode_out),
  stata_name = make_unique_stata_names(names(mode_out)),
  full_label = dplyr::case_when(
    original_name == "cell_id" ~
      "Grid cell identifier from Ghana reference grid",
    
    original_name == "grid_id" ~
      "Duplicate of cell_id for merge convenience",
    
    original_name == "urca_mode_class" ~
      "Modal URCA class within grid cell",
    
    original_name == "urca_mode_share" ~
      "Area share of the modal URCA class within the grid cell, from 0 to 1",
    
    original_name == "urca_mode_pct" ~
      "Area percentage of the modal URCA class within the grid cell",
    
    original_name == "urca_valid_area_m2" ~
      "Valid URCA raster area intersecting the grid cell, square metres",
    
    original_name == "urca_valid_area_km2" ~
      "Valid URCA raster area intersecting the grid cell, square kilometres",
    
    original_name == "urca_mode_label" ~
      "Official URCA wording for the modal class",
    
    original_name == "urca_mode_label_note" ~
      "Note identifying the URCA modal raster code as officially labelled",
    
    TRUE ~ original_name
  ),
  stata_label = stata_label(full_label)
)

mode_dta <- as.data.frame(mode_out)
names(mode_dta) <- mode_dictionary$stata_name
mode_dta <- apply_stata_labels(mode_dta, mode_dictionary)

# Attach Stata-style value labels to urca_mode_class before exporting.
# In Stata, this is equivalent to:
#   label define urca_lbl ...
#   label values urca_mode_class urca_lbl
#   label variable urca_mode_class "Modal URCA class within grid cell"
mode_dta <- add_urca_value_label(mode_dta)


# ── 10. Build class-share dictionary ──────────────────────────
share_dictionary <- tibble::tibble(
  original_name = names(class_area_dt),
  stata_name = make_unique_stata_names(names(class_area_dt)),
  full_label = dplyr::case_when(
    original_name == "cell_id" ~
      "Grid cell identifier from Ghana reference grid",
    
    original_name == "urca_valid_area_m2" ~
      "Valid URCA raster area intersecting the grid cell, square metres",
    
    original_name == "urca_valid_area_km2" ~
      "Valid URCA raster area intersecting the grid cell, square kilometres",
    
    stringr::str_detect(original_name, "^urca_c[0-9]{2}_area_m2$") ~
      paste0(
        "URCA class ",
        as.integer(stringr::str_extract(original_name, "[0-9]{2}")),
        " area within grid cell, square metres"
      ),
    
    stringr::str_detect(original_name, "^urca_c[0-9]{2}_share$") ~
      paste0(
        "URCA class ",
        as.integer(stringr::str_extract(original_name, "[0-9]{2}")),
        " area share within grid cell, from 0 to 1"
      ),
    
    stringr::str_detect(original_name, "^urca_c[0-9]{2}_pct$") ~
      paste0(
        "URCA class ",
        as.integer(stringr::str_extract(original_name, "[0-9]{2}")),
        " area percentage within grid cell"
      ),
    
    TRUE ~ original_name
  ),
  stata_label = stata_label(full_label)
)

share_dta <- as.data.frame(class_area_dt)
names(share_dta) <- share_dictionary$stata_name
share_dta <- apply_stata_labels(share_dta, share_dictionary)


# ── 11. Export outputs ────────────────────────────────────────
data.table::fwrite(mode_out, out_mode_csv)
readr::write_csv(mode_dictionary, out_mode_dict)

haven::write_dta(
  data = mode_dta,
  path = out_mode_dta,
  version = 15
)

if (EXPORT_ALL_CLASS_SHARES) {
  data.table::fwrite(class_area_dt, out_share_csv)
  readr::write_csv(share_dictionary, out_share_dict)
  
  haven::write_dta(
    data = share_dta,
    path = out_share_dta,
    version = 15
  )
}


# ── 12. Final messages ───────────────────────────────────────
message("\nDone.")
message("Modal URCA CSV saved to:        ", out_mode_csv)
message("Modal URCA labelled DTA:        ", out_mode_dta)
message("Modal URCA dictionary saved to: ", out_mode_dict)

if (EXPORT_ALL_CLASS_SHARES) {
  message("Class-share CSV saved to:       ", out_share_csv)
  message("Class-share labelled DTA:       ", out_share_dta)
  message("Class-share dictionary saved:   ", out_share_dict)
}

message("URCA raster used:               ", urca_tif)
message("Rows in modal dataset:          ", nrow(mode_out))
message("Rows in class-share dataset:    ", nrow(class_area_dt))