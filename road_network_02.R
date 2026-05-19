# ============================================================
# Road Network Length Extraction — Ghana 5 km Grid
# Source : Geofabrik / OpenStreetMap Ghana roads shapefile
# Grid   : Ghana 5 km reference grid shapefile
# Output : road length per grid cell, total + by road type
#          CSV + well-labelled Stata .dta + dictionaries
# ============================================================


# ── 0. Packages ──────────────────────────────────────────────
packages <- c(
  "sf", "dplyr", "tidyr", "stringr", "readr", "haven", "tibble"
)

to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install)

invisible(lapply(packages, library, character.only = TRUE))

options(timeout = 7200)
sf::sf_use_s2(FALSE)


# ── 1. Paths ─────────────────────────────────────────────────
grid_path <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp/ghana_grid_005deg.shp"

out_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"

roads_zip <- file.path(out_dir, "ghana-latest-free.shp.zip")
roads_dir <- file.path(out_dir, "geofabrik_ghana_osm_roads")

out_wide_csv <- file.path(out_dir, "road_length_ghana_grid_by_cell.csv")
out_long_csv <- file.path(out_dir, "road_length_ghana_grid_by_cell_long.csv")

out_wide_dta <- file.path(out_dir, "road_length_ghana_grid_by_cell.dta")
out_long_dta <- file.path(out_dir, "road_length_ghana_grid_by_cell_long.dta")

out_wide_dict <- file.path(out_dir, "road_length_ghana_grid_by_cell_dictionary.csv")
out_long_dict <- file.path(out_dir, "road_length_ghana_grid_by_cell_long_dictionary.csv")


# ── 2. Parameters ────────────────────────────────────────────
# EPSG:32630 = WGS 84 / UTM zone 30N.
# Suitable metric CRS for Ghana; lengths are in meters.
work_crs <- 32630

force_download <- FALSE

# For cocoa accessibility, include driveable/rural road classes.
# Set TRUE if you also want paths/footways/cycleways.
include_non_motorized <- FALSE


# ── 3. Helper functions for labelled Stata export ─────────────
stata_label <- function(x) {
  substr(as.character(x), 1, 80)
}

clean_name <- function(x) {
  x |>
    stringr::str_to_lower() |>
    stringr::str_replace_all("[^a-z0-9]+", "_") |>
    stringr::str_replace_all("_+", "_") |>
    stringr::str_replace_all("^_|_$", "")
}

assert_stata_compatible_names <- function(df) {
  too_long <- names(df)[nchar(names(df)) > 32]
  if (length(too_long) > 0) {
    stop(
      "The following variable names exceed Stata's 32-character limit:\n",
      paste(too_long, collapse = "\n")
    )
  }
  
  bad_start <- names(df)[!grepl("^[A-Za-z_]", names(df))]
  if (length(bad_start) > 0) {
    stop(
      "The following variable names do not start with a letter or underscore:\n",
      paste(bad_start, collapse = "\n")
    )
  }
  
  dup_names <- names(df)[duplicated(names(df))]
  if (length(dup_names) > 0) {
    stop(
      "Duplicate variable names found:\n",
      paste(unique(dup_names), collapse = "\n")
    )
  }
  
  invisible(TRUE)
}

road_type_label <- function(x) {
  x <- stringr::str_remove(x, "^road_m_")
  x <- stringr::str_remove(x, "^road_km_")
  x <- stringr::str_replace_all(x, "_", " ")
  x
}

road_group_label <- function(x) {
  x <- stringr::str_remove(x, "^road_m_group_")
  x <- stringr::str_remove(x, "^road_km_group_")
  x <- stringr::str_replace_all(x, "_", " ")
  x
}

make_wide_label <- function(v) {
  dplyr::case_when(
    v == "cell_id" ~
      "Grid cell identifier from Ghana 5 km reference grid",
    
    v == "cell_area_km2" ~
      "Grid-cell area in square kilometres, computed in EPSG:32630",
    
    v == "road_length_m" ~
      "Total OSM road length inside the grid cell, metres",
    
    v == "road_length_km" ~
      "Total OSM road length inside the grid cell, kilometres",
    
    v == "road_density_km_per_km2" ~
      "Total OSM road length per square kilometre of grid-cell area",
    
    stringr::str_starts(v, "road_m_group_") ~
      paste0(
        "OSM road length inside grid cell, metres, grouped class: ",
        road_group_label(v)
      ),
    
    stringr::str_starts(v, "road_km_group_") ~
      paste0(
        "OSM road length inside grid cell, kilometres, grouped class: ",
        road_group_label(v)
      ),
    
    stringr::str_starts(v, "road_m_") ~
      paste0(
        "OSM road length inside grid cell, metres, road type: ",
        road_type_label(v)
      ),
    
    stringr::str_starts(v, "road_km_") ~
      paste0(
        "OSM road length inside grid cell, kilometres, road type: ",
        road_type_label(v)
      ),
    
    TRUE ~ v
  )
}

make_long_label <- function(v) {
  dplyr::case_when(
    v == "cell_id" ~
      "Grid cell identifier from Ghana 5 km reference grid",
    
    v == "road_type" ~
      "Detailed OSM road class from Geofabrik fclass field",
    
    v == "road_length_m" ~
      "OSM road length inside the grid cell and road type, metres",
    
    v == "road_length_km" ~
      "OSM road length inside the grid cell and road type, kilometres",
    
    TRUE ~ v
  )
}

make_dictionary <- function(df, label_fun, dataset_name) {
  tibble::tibble(
    dataset = dataset_name,
    variable = names(df),
    stata_label = stata_label(vapply(names(df), label_fun, character(1))),
    full_label = vapply(names(df), label_fun, character(1))
  )
}

apply_labels <- function(df, dictionary) {
  for (i in seq_len(nrow(dictionary))) {
    v <- dictionary$variable[i]
    if (v %in% names(df)) {
      attr(df[[v]], "label") <- dictionary$stata_label[i]
    }
  }
  df
}


# ── 4. Read grid shapefile and preserve integer cell_id ───────
grid <- sf::st_read(grid_path, quiet = FALSE)

if (!"cell_id" %in% names(grid)) {
  stop("The grid shapefile does not contain a 'cell_id' column.")
}

grid <- grid |>
  dplyr::mutate(cell_id = as.integer(cell_id)) |>
  dplyr::select(cell_id, geometry)

if (any(is.na(grid$cell_id))) {
  stop("Some grid cell_id values became NA after integer conversion. Check the grid's cell_id column.")
}

grid <- sf::st_make_valid(grid)
grid_m <- sf::st_transform(grid, work_crs)

cell_area <- grid_m |>
  dplyr::mutate(cell_area_km2 = as.numeric(sf::st_area(geometry)) / 1e6) |>
  sf::st_drop_geometry() |>
  dplyr::select(cell_id, cell_area_km2)


# ── 5. Download Geofabrik Ghana OSM roads shapefile ───────────
geofabrik_url <- "https://download.geofabrik.de/africa/ghana-latest-free.shp.zip"

if (!file.exists(roads_zip) || force_download) {
  message("Downloading Ghana OSM shapefile from Geofabrik...")
  utils::download.file(
    url      = geofabrik_url,
    destfile = roads_zip,
    mode     = "wb"
  )
} else {
  message("Using existing downloaded file: ", roads_zip)
}

if (!dir.exists(roads_dir) || force_download) {
  if (dir.exists(roads_dir)) unlink(roads_dir, recursive = TRUE)
  dir.create(roads_dir, recursive = TRUE)
  message("Unzipping roads shapefile...")
  utils::unzip(roads_zip, exdir = roads_dir)
}

roads_shp <- list.files(
  roads_dir,
  pattern = "gis_osm_roads_free_1\\.shp$",
  recursive = TRUE,
  full.names = TRUE
)

if (length(roads_shp) == 0) {
  stop("Could not find gis_osm_roads_free_1.shp after unzipping the Geofabrik file.")
}

roads_path <- roads_shp[1]
message("Reading roads from: ", roads_path)

roads <- sf::st_read(roads_path, quiet = FALSE)

if (!"fclass" %in% names(roads)) {
  stop("The roads layer does not contain the expected 'fclass' road-type column.")
}


# ── 6. Clean and filter road classes ──────────────────────────
driveable_classes <- c(
  "motorway", "motorway_link",
  "trunk", "trunk_link",
  "primary", "primary_link",
  "secondary", "secondary_link",
  "tertiary", "tertiary_link",
  "unclassified",
  "residential",
  "living_street",
  "service",
  "track",
  "road"
)

non_motorized_classes <- c(
  "path",
  "footway",
  "cycleway",
  "bridleway",
  "pedestrian",
  "steps"
)

keep_classes <- driveable_classes

if (include_non_motorized) {
  keep_classes <- c(driveable_classes, non_motorized_classes)
}

roads <- roads |>
  dplyr::filter(!is.na(fclass)) |>
  dplyr::filter(fclass %in% keep_classes) |>
  dplyr::select(fclass, geometry)

if (nrow(roads) == 0) {
  stop("No roads left after filtering by selected road classes.")
}

roads <- sf::st_make_valid(roads)
roads_m <- sf::st_transform(roads, work_crs)


# ── 7. Spatially filter roads to grid extent ──────────────────
message("Filtering roads to grid extent...")

roads_m <- sf::st_filter(
  roads_m,
  grid_m,
  .predicate = sf::st_intersects
)

message("Number of road features after filtering: ", nrow(roads_m))

if (nrow(roads_m) == 0) {
  stop("No road features intersect the grid after spatial filtering.")
}


# ── 8. Road type grouping ─────────────────────────────────────
roads_m <- roads_m |>
  dplyr::mutate(
    road_type = as.character(fclass),
    road_group = dplyr::case_when(
      fclass %in% c(
        "motorway", "motorway_link",
        "trunk", "trunk_link",
        "primary", "primary_link"
      ) ~ "major",
      
      fclass %in% c(
        "secondary", "secondary_link",
        "tertiary", "tertiary_link"
      ) ~ "secondary_tertiary",
      
      fclass %in% c(
        "unclassified", "residential",
        "living_street", "service", "road"
      ) ~ "local",
      
      fclass == "track" ~ "track",
      
      fclass %in% non_motorized_classes ~ "non_motorized",
      
      TRUE ~ "other"
    )
  ) |>
  dplyr::select(road_type, road_group, geometry)


# ── 9. Intersect roads with grid cells ────────────────────────
message("Intersecting roads with grid cells. This may take a few minutes...")

grid_small <- grid_m |>
  dplyr::select(cell_id)

road_grid <- suppressWarnings(
  sf::st_intersection(roads_m, grid_small)
)

road_grid <- road_grid |>
  dplyr::mutate(length_m = as.numeric(sf::st_length(geometry))) |>
  dplyr::filter(length_m > 0)

message("Number of road-cell intersected segments: ", nrow(road_grid))

if (nrow(road_grid) == 0) {
  stop("No positive-length road segments after road-grid intersection.")
}


# ── 10. Total road length per cell ────────────────────────────
all_cells <- grid_m |>
  sf::st_drop_geometry() |>
  dplyr::distinct(cell_id)

total_by_cell <- road_grid |>
  sf::st_drop_geometry() |>
  dplyr::group_by(cell_id) |>
  dplyr::summarise(
    road_length_m  = sum(length_m, na.rm = TRUE),
    road_length_km = road_length_m / 1000,
    .groups = "drop"
  )


# ── 11. Road length by detailed road type ─────────────────────
type_long <- road_grid |>
  sf::st_drop_geometry() |>
  dplyr::group_by(cell_id, road_type) |>
  dplyr::summarise(
    road_length_m  = sum(length_m, na.rm = TRUE),
    road_length_km = road_length_m / 1000,
    .groups = "drop"
  ) |>
  dplyr::arrange(cell_id, road_type)

type_wide_m <- type_long |>
  dplyr::mutate(road_type_col = paste0("road_m_", clean_name(road_type))) |>
  dplyr::select(cell_id, road_type_col, road_length_m) |>
  tidyr::pivot_wider(
    names_from  = road_type_col,
    values_from = road_length_m,
    values_fill = 0
  )

type_wide_km <- type_long |>
  dplyr::mutate(road_type_col = paste0("road_km_", clean_name(road_type))) |>
  dplyr::select(cell_id, road_type_col, road_length_km) |>
  tidyr::pivot_wider(
    names_from  = road_type_col,
    values_from = road_length_km,
    values_fill = 0
  )


# ── 12. Road length by grouped road category ──────────────────
group_long <- road_grid |>
  sf::st_drop_geometry() |>
  dplyr::group_by(cell_id, road_group) |>
  dplyr::summarise(
    group_length_m  = sum(length_m, na.rm = TRUE),
    group_length_km = group_length_m / 1000,
    .groups = "drop"
  )

group_wide_m <- group_long |>
  dplyr::mutate(group_col = paste0("road_m_group_", clean_name(road_group))) |>
  dplyr::select(cell_id, group_col, group_length_m) |>
  tidyr::pivot_wider(
    names_from  = group_col,
    values_from = group_length_m,
    values_fill = 0
  )

group_wide_km <- group_long |>
  dplyr::mutate(group_col = paste0("road_km_group_", clean_name(road_group))) |>
  dplyr::select(cell_id, group_col, group_length_km) |>
  tidyr::pivot_wider(
    names_from  = group_col,
    values_from = group_length_km,
    values_fill = 0
  )


# ── 13. Build final wide table ────────────────────────────────
out <- all_cells |>
  dplyr::left_join(cell_area, by = "cell_id") |>
  dplyr::left_join(total_by_cell, by = "cell_id") |>
  dplyr::left_join(type_wide_m, by = "cell_id") |>
  dplyr::left_join(type_wide_km, by = "cell_id") |>
  dplyr::left_join(group_wide_m, by = "cell_id") |>
  dplyr::left_join(group_wide_km, by = "cell_id") |>
  dplyr::mutate(
    road_length_m  = tidyr::replace_na(road_length_m, 0),
    road_length_km = tidyr::replace_na(road_length_km, 0),
    road_density_km_per_km2 = dplyr::if_else(
      cell_area_km2 > 0,
      road_length_km / cell_area_km2,
      0
    )
  )

road_cols <- grep("^road_", names(out), value = TRUE)

out <- out |>
  dplyr::mutate(
    dplyr::across(
      dplyr::all_of(road_cols),
      ~ tidyr::replace_na(.x, 0)
    )
  ) |>
  dplyr::arrange(cell_id)


# ── 14. Prepare labels and dictionaries ───────────────────────
assert_stata_compatible_names(out)
assert_stata_compatible_names(type_long)

wide_dictionary <- make_dictionary(
  df = out,
  label_fun = make_wide_label,
  dataset_name = "road_length_ghana_grid_by_cell"
)

long_dictionary <- make_dictionary(
  df = type_long,
  label_fun = make_long_label,
  dataset_name = "road_length_ghana_grid_by_cell_long"
)

out_labelled <- apply_labels(out, wide_dictionary)
type_long_labelled <- apply_labels(type_long, long_dictionary)


# ── 15. Export CSVs and labelled Stata .dta files ─────────────
readr::write_csv(out, out_wide_csv)
readr::write_csv(type_long, out_long_csv)

haven::write_dta(
  data = out_labelled,
  path = out_wide_dta,
  version = 15
)

haven::write_dta(
  data = type_long_labelled,
  path = out_long_dta,
  version = 15
)

readr::write_csv(wide_dictionary, out_wide_dict)
readr::write_csv(long_dictionary, out_long_dict)


message("Done.")
message("Wide CSV saved to:          ", out_wide_csv)
message("Wide labelled DTA saved to: ", out_wide_dta)
message("Wide dictionary saved to:   ", out_wide_dict)

message("Long CSV saved to:          ", out_long_csv)
message("Long labelled DTA saved to: ", out_long_dta)
message("Long dictionary saved to:   ", out_long_dict)

message("Rows in wide grid dataset:  ", nrow(out))
message("Columns in wide dataset:    ", ncol(out))
message("Rows in long road dataset:  ", nrow(type_long))