# ============================================================
# OSM Market Extraction — Ghana 5 km Grid
# Source : Geofabrik / OpenStreetMap Ghana shapefiles
# Grid   : Ghana 5 km reference grid shapefile
# Output : market count + distance to closest market per grid cell
#
# Robust logic:
# - searches all POINT and POLYGON OSM shapefiles
# - detects markets from fclass OR name
# - avoids road/line layers
# - converts polygon markets to representative points
# ============================================================


# ── 0. Packages ──────────────────────────────────────────────
packages <- c(
  "sf", "dplyr", "readr", "stringr", "tidyr", "purrr"
)

to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install)

invisible(lapply(packages, library, character.only = TRUE))

sf::sf_use_s2(FALSE)
options(timeout = 7200)


# ── 1. Paths ─────────────────────────────────────────────────
base_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"

grid_path <- file.path(base_dir, "ghana_grid_005deg.shp")

osm_zip <- file.path(base_dir, "ghana-latest-free.shp.zip")
osm_dir <- file.path(base_dir, "geofabrik_ghana_osm")

out_grid_csv    <- file.path(base_dir, "osm_markets_ghana_grid.csv")
out_markets_csv <- file.path(base_dir, "osm_markets_extracted.csv")
out_diag_csv    <- file.path(base_dir, "osm_market_candidate_diagnostics.csv")


# ── 2. Parameters ────────────────────────────────────────────
# Ghana lies mainly in UTM zone 30N. Distances are in meters.
work_crs <- 32630

force_download <- FALSE

# Strict market detection:
# TRUE  = market-like features only, based on fclass/name containing market terms.
# FALSE = also includes supermarkets, malls, convenience stores, etc.
strict_markets_only <- TRUE

market_fclass_terms <- c(
  "market", "market_place", "marketplace"
)

retail_fclass_terms <- c(
  "supermarket", "mall", "department_store",
  "convenience", "greengrocer"
)

# Name-based search. This catches features named "Central Market",
# "Kejetia Market", etc., even if fclass is not market_place.
market_name_regex <- "\\bmarket\\b|marketplace|market place|\\bmakola\\b|\\bkejetia\\b"

if (!strict_markets_only) {
  market_fclass_terms <- c(market_fclass_terms, retail_fclass_terms)
  market_name_regex <- paste0(
    market_name_regex,
    "|supermarket|shopping mall|shopping centre|shopping center|convenience"
  )
}


# ── 3. Read grid ─────────────────────────────────────────────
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

grid <- sf::st_make_valid(grid)
grid_m <- sf::st_transform(grid, work_crs)

grid_area <- grid_m |>
  dplyr::mutate(grid_area_km2 = as.numeric(sf::st_area(geometry)) / 1e6) |>
  sf::st_drop_geometry() |>
  dplyr::select(cell_id, grid_area_km2)


# ── 4. Download and unzip Ghana OSM shapefile ─────────────────
geofabrik_url <- "https://download.geofabrik.de/africa/ghana-latest-free.shp.zip"

if (!file.exists(osm_zip) || force_download) {
  message("Downloading Ghana OSM shapefile from Geofabrik...")
  utils::download.file(
    url      = geofabrik_url,
    destfile = osm_zip,
    mode     = "wb"
  )
} else {
  message("Using existing OSM zip: ", osm_zip)
}

if (!dir.exists(osm_dir) || force_download) {
  if (dir.exists(osm_dir)) unlink(osm_dir, recursive = TRUE)
  dir.create(osm_dir, recursive = TRUE)
  message("Unzipping Ghana OSM shapefile...")
  utils::unzip(osm_zip, exdir = osm_dir)
}


# ── 5. Locate all OSM shapefiles ──────────────────────────────
all_shp <- list.files(
  osm_dir,
  pattern = "\\.shp$",
  recursive = TRUE,
  full.names = TRUE
)

if (length(all_shp) == 0) {
  stop("No shapefiles found in: ", osm_dir)
}

message("Total shapefiles found: ", length(all_shp))


# ── 6. Helper: read one shapefile and extract market candidates ─
read_market_candidates <- function(shp_path) {
  
  layer_name <- tools::file_path_sans_ext(basename(shp_path))
  message("Scanning: ", layer_name)
  
  x <- tryCatch(
    sf::st_read(shp_path, quiet = TRUE),
    error = function(e) {
      message("  Could not read: ", shp_path)
      return(NULL)
    }
  )
  
  if (is.null(x) || nrow(x) == 0) {
    return(NULL)
  }
  
  geom_types <- unique(as.character(sf::st_geometry_type(x, by_geometry = TRUE)))
  
  # Keep only point/polygon layers. Skip roads, railways, waterways, etc.
  allowed_geom <- c("POINT", "MULTIPOINT", "POLYGON", "MULTIPOLYGON")
  
  if (!any(geom_types %in% allowed_geom)) {
    message("  Skipping non-point/polygon layer.")
    return(NULL)
  }
  
  # Create missing columns safely.
  if (!"fclass" %in% names(x)) x$fclass <- NA_character_
  if (!"name"   %in% names(x)) x$name   <- NA_character_
  if (!"osm_id" %in% names(x)) x$osm_id <- NA_character_
  
  x <- x |>
    dplyr::mutate(
      source_layer = layer_name,
      fclass_chr = stringr::str_to_lower(as.character(fclass)),
      name_chr   = stringr::str_to_lower(as.character(name)),
      osm_id_chr = as.character(osm_id),
      
      detected_by_fclass = !is.na(fclass_chr) &
        stringr::str_detect(
          fclass_chr,
          paste(market_fclass_terms, collapse = "|")
        ),
      
      detected_by_name = !is.na(name_chr) &
        stringr::str_detect(
          name_chr,
          stringr::regex(market_name_regex, ignore_case = TRUE)
        ),
      
      is_market_candidate = detected_by_fclass | detected_by_name
    ) |>
    dplyr::filter(is_market_candidate)
  
  if (nrow(x) == 0) {
    return(NULL)
  }
  
  x |>
    dplyr::transmute(
      osm_id_chr,
      market_name = as.character(name),
      market_type = as.character(fclass),
      source_layer,
      detected_by_fclass,
      detected_by_name,
      geometry
    )
}


# ── 7. Extract market candidates from all point/polygon layers ─
market_list <- purrr::map(all_shp, read_market_candidates)

markets_raw <- purrr::compact(market_list) |>
  dplyr::bind_rows()

if (nrow(markets_raw) == 0) {
  stop(
    "No market candidates found in any point/polygon OSM shapefile.\n",
    "Try setting strict_markets_only <- FALSE, or inspect fclass/name values."
  )
}

message("Raw market candidates found: ", nrow(markets_raw))


# ── 8. Diagnostics before cleaning ────────────────────────────
diag <- markets_raw |>
  sf::st_drop_geometry() |>
  dplyr::count(
    source_layer,
    market_type,
    detected_by_fclass,
    detected_by_name,
    name = "n"
  ) |>
  dplyr::arrange(desc(n))

readr::write_csv(diag, out_diag_csv)
message("Diagnostics saved to: ", out_diag_csv)


# ── 9. Convert polygon markets to points and clean IDs ────────
# Each market should count once. For polygons we use point_on_surface().
markets_points <- markets_raw |>
  sf::st_make_valid() |>
  dplyr::mutate(
    geom_type = as.character(sf::st_geometry_type(geometry))
  ) |>
  sf::st_point_on_surface() |>
  dplyr::mutate(
    market_id_raw = dplyr::row_number(),
    osm_id_chr = dplyr::if_else(
      is.na(osm_id_chr) | osm_id_chr == "",
      paste0("generated_", market_id_raw),
      osm_id_chr
    ),
    market_name = dplyr::if_else(
      is.na(market_name) | market_name == "",
      NA_character_,
      market_name
    ),
    market_type = dplyr::if_else(
      is.na(market_type) | market_type == "",
      "unknown_market_candidate",
      market_type
    )
  )

# De-duplicate real OSM IDs.
# Generated IDs remain unique.
markets <- markets_points |>
  dplyr::arrange(osm_id_chr, source_layer) |>
  dplyr::distinct(osm_id_chr, .keep_all = TRUE) |>
  dplyr::mutate(market_id = dplyr::row_number()) |>
  dplyr::select(
    market_id,
    osm_id_chr,
    market_name,
    market_type,
    source_layer,
    detected_by_fclass,
    detected_by_name,
    geometry
  )

message("Markets after de-duplication: ", nrow(markets))


# ── 10. Transform markets and keep those inside grid extent ───
markets_m <- sf::st_transform(markets, work_crs)

markets_m <- sf::st_filter(
  markets_m,
  grid_m,
  .predicate = sf::st_intersects
)

message("Markets inside/intersecting grid extent: ", nrow(markets_m))

if (nrow(markets_m) == 0) {
  stop("No markets intersect the grid extent after transformation/filtering.")
}


# ── 11. Assign each market to a grid cell ─────────────────────
market_grid_join <- sf::st_join(
  markets_m,
  grid_m,
  join = sf::st_intersects,
  left = FALSE
) |>
  sf::st_drop_geometry() |>
  dplyr::select(
    market_id,
    osm_id_chr,
    market_name,
    market_type,
    source_layer,
    detected_by_fclass,
    detected_by_name,
    cell_id
  ) |>
  dplyr::arrange(market_id, cell_id) |>
  dplyr::distinct(market_id, .keep_all = TRUE)

market_counts_total <- market_grid_join |>
  dplyr::count(cell_id, name = "market_count")

market_counts_by_type <- market_grid_join |>
  dplyr::count(cell_id, market_type, name = "market_count_type") |>
  dplyr::mutate(
    market_type_clean = stringr::str_replace_all(
      stringr::str_to_lower(market_type),
      "[^a-z0-9]+",
      "_"
    ),
    market_type_clean = stringr::str_replace_all(market_type_clean, "^_|_$", ""),
    market_type_col = paste0("market_count_", market_type_clean)
  ) |>
  dplyr::select(cell_id, market_type_col, market_count_type) |>
  tidyr::pivot_wider(
    names_from  = market_type_col,
    values_from = market_count_type,
    values_fill = 0
  )

market_counts_by_source <- market_grid_join |>
  dplyr::count(cell_id, source_layer, name = "market_count_source") |>
  dplyr::mutate(
    source_clean = stringr::str_replace_all(
      stringr::str_to_lower(source_layer),
      "[^a-z0-9]+",
      "_"
    ),
    source_col = paste0("market_count_src_", source_clean)
  ) |>
  dplyr::select(cell_id, source_col, market_count_source) |>
  tidyr::pivot_wider(
    names_from  = source_col,
    values_from = market_count_source,
    values_fill = 0
  )


# ── 12. Distance from grid centroid to closest market ─────────
grid_centroids_m <- grid_m |>
  sf::st_centroid()

nearest_idx <- sf::st_nearest_feature(grid_centroids_m, markets_m)
nearest_market <- markets_m[nearest_idx, ]

nearest_dist_m <- as.numeric(
  sf::st_distance(
    grid_centroids_m,
    nearest_market,
    by_element = TRUE
  )
)

nearest_table <- grid_centroids_m |>
  sf::st_drop_geometry() |>
  dplyr::transmute(
    cell_id,
    nearest_market_id = nearest_market$market_id,
    nearest_market_osm_id = nearest_market$osm_id_chr,
    nearest_market_name = nearest_market$market_name,
    nearest_market_type = nearest_market$market_type,
    nearest_market_source_layer = nearest_market$source_layer,
    dist_nearest_market_m = nearest_dist_m,
    dist_nearest_market_km = nearest_dist_m / 1000
  )


# ── 13. Distance from cell polygon to closest market ──────────
# This equals 0 for cells containing a market.
nearest_poly_idx <- sf::st_nearest_feature(grid_m, markets_m)
nearest_poly_market <- markets_m[nearest_poly_idx, ]

nearest_poly_dist_m <- as.numeric(
  sf::st_distance(
    grid_m,
    nearest_poly_market,
    by_element = TRUE
  )
)

nearest_poly_table <- grid_m |>
  sf::st_drop_geometry() |>
  dplyr::transmute(
    cell_id,
    dist_cell_boundary_nearest_market_m = nearest_poly_dist_m,
    dist_cell_boundary_nearest_market_km = nearest_poly_dist_m / 1000
  )


# ── 14. Build final grid-level output ─────────────────────────
all_cells <- grid_m |>
  sf::st_drop_geometry() |>
  dplyr::distinct(cell_id)

out <- all_cells |>
  dplyr::left_join(grid_area, by = "cell_id") |>
  dplyr::left_join(market_counts_total, by = "cell_id") |>
  dplyr::left_join(market_counts_by_type, by = "cell_id") |>
  dplyr::left_join(market_counts_by_source, by = "cell_id") |>
  dplyr::left_join(nearest_table, by = "cell_id") |>
  dplyr::left_join(nearest_poly_table, by = "cell_id") |>
  dplyr::mutate(
    market_count = tidyr::replace_na(market_count, 0L),
    market_density_per_100km2 = dplyr::if_else(
      grid_area_km2 > 0,
      market_count / grid_area_km2 * 100,
      NA_real_
    )
  )

count_cols <- grep("^market_count_", names(out), value = TRUE)

out <- out |>
  dplyr::mutate(
    dplyr::across(
      dplyr::all_of(count_cols),
      ~ tidyr::replace_na(.x, 0L)
    )
  ) |>
  dplyr::arrange(cell_id)


# ── 15. Export market list + well-labelled Stata datasets ─────

out_grid_csv <- file.path(base_dir, "osm_markets_ghana_grid.csv")
out_grid_dta <- file.path(base_dir, "osm_markets_ghana_grid.dta")
out_grid_dict <- file.path(base_dir, "osm_markets_ghana_grid_dictionary.csv")

out_markets_csv <- file.path(base_dir, "osm_markets_extracted.csv")
out_markets_dta <- file.path(base_dir, "osm_markets_extracted.dta")
out_markets_dict <- file.path(base_dir, "osm_markets_extracted_dictionary.csv")


# Helper: Stata-safe variable names, max 32 chars, unique
make_stata_names <- function(nms) {
  x <- tolower(nms)
  
  x <- stringr::str_replace_all(x, "nearest", "near")
  x <- stringr::str_replace_all(x, "market", "mkt")
  x <- stringr::str_replace_all(x, "boundary", "bnd")
  x <- stringr::str_replace_all(x, "distance", "dist")
  x <- stringr::str_replace_all(x, "source_layer", "src")
  x <- stringr::str_replace_all(x, "density", "dens")
  x <- stringr::str_replace_all(x, "percent", "pct")
  x <- stringr::str_replace_all(x, "count", "cnt")
  x <- stringr::str_replace_all(x, "[^a-z0-9_]", "_")
  x <- stringr::str_replace_all(x, "_+", "_")
  x <- stringr::str_replace_all(x, "^_|_$", "")
  
  x <- ifelse(grepl("^[a-z_]", x), x, paste0("v_", x))
  
  out <- character(length(x))
  
  for (i in seq_along(x)) {
    base <- substr(x[i], 1, 32)
    candidate <- base
    j <- 1
    
    while (candidate %in% out[seq_len(max(i - 1, 0))]) {
      suffix <- paste0("_", j)
      candidate <- paste0(substr(base, 1, 32 - nchar(suffix)), suffix)
      j <- j + 1
    }
    
    out[i] <- candidate
  }
  
  out
}


# Helper: full labels for grid-level dataset
make_grid_label <- function(v) {
  dplyr::case_when(
    v == "cell_id" ~
      "Grid cell identifier from Ghana 5 km reference grid",
    
    v == "grid_area_km2" ~
      "Grid cell area in square kilometres, computed in EPSG:32630",
    
    v == "market_count" ~
      "Number of OSM market candidates located inside the grid cell",
    
    v == "market_density_per_100km2" ~
      "Number of OSM market candidates per 100 square kilometres",
    
    v == "nearest_market_id" ~
      "Internal ID of nearest OSM market candidate to grid-cell centroid",
    
    v == "nearest_market_osm_id" ~
      "OSM ID of nearest market candidate to grid-cell centroid",
    
    v == "nearest_market_name" ~
      "Name of nearest OSM market candidate to grid-cell centroid",
    
    v == "nearest_market_type" ~
      "OSM fclass/type of nearest market candidate to grid-cell centroid",
    
    v == "nearest_market_source_layer" ~
      "Original OSM shapefile layer of nearest market candidate",
    
    v == "dist_nearest_market_m" ~
      "Distance in metres from grid-cell centroid to nearest OSM market candidate",
    
    v == "dist_nearest_market_km" ~
      "Distance in kilometres from grid-cell centroid to nearest OSM market candidate",
    
    v == "dist_cell_boundary_nearest_market_m" ~
      "Distance in metres from grid-cell polygon boundary to nearest OSM market candidate; zero if cell contains a market",
    
    v == "dist_cell_boundary_nearest_market_km" ~
      "Distance in kilometres from grid-cell polygon boundary to nearest OSM market candidate; zero if cell contains a market",
    
    stringr::str_starts(v, "market_count_src_") ~
      paste0(
        "Number of OSM market candidates in grid cell from source layer: ",
        stringr::str_remove(v, "^market_count_src_")
      ),
    
    stringr::str_starts(v, "market_count_") ~
      paste0(
        "Number of OSM market candidates in grid cell with type/class: ",
        stringr::str_remove(v, "^market_count_")
      ),
    
    TRUE ~ v
  )
}


# Helper: full labels for extracted market-list dataset
make_market_label <- function(v) {
  dplyr::case_when(
    v == "market_id" ~
      "Internal sequential market ID created by the extraction script",
    
    v == "osm_id_chr" ~
      "OpenStreetMap feature ID where available; generated ID otherwise",
    
    v == "market_name" ~
      "Market name from OSM name field, where available",
    
    v == "market_type" ~
      "OSM fclass/type used to classify the market candidate",
    
    v == "source_layer" ~
      "Original Geofabrik OSM shapefile layer containing the feature",
    
    v == "detected_by_fclass" ~
      "Indicator equal to 1 if market was detected from OSM fclass/type",
    
    v == "detected_by_name" ~
      "Indicator equal to 1 if market was detected from OSM name text",
    
    v == "cell_id" ~
      "Grid cell identifier containing the market candidate",
    
    v == "lon" ~
      "Longitude of market candidate point, WGS84",
    
    v == "lat" ~
      "Latitude of market candidate point, WGS84",
    
    v == "x_utm" ~
      "Easting of market candidate point in EPSG:32630",
    
    v == "y_utm" ~
      "Northing of market candidate point in EPSG:32630",
    
    TRUE ~ v
  )
}


# Helper: write labelled Stata file and dictionary
write_labelled_dta <- function(df, dta_path, dict_path, label_fun) {
  
  original_names <- names(df)
  stata_names <- make_stata_names(original_names)
  
  dictionary <- tibble::tibble(
    original_name = original_names,
    stata_name = stata_names,
    stata_label = substr(vapply(original_names, label_fun, character(1)), 1, 80),
    full_label = vapply(original_names, label_fun, character(1))
  )
  
  df_dta <- df
  
  # Stata prefers 0/1 over logical TRUE/FALSE
  df_dta <- df_dta |>
    dplyr::mutate(
      dplyr::across(
        dplyr::where(is.logical),
        ~ as.integer(.x)
      )
    )
  
  names(df_dta) <- stata_names
  
  for (i in seq_len(nrow(dictionary))) {
    attr(df_dta[[dictionary$stata_name[i]]], "label") <- dictionary$stata_label[i]
  }
  
  haven::write_dta(df_dta, dta_path, version = 15)
  readr::write_csv(dictionary, dict_path)
  
  invisible(df_dta)
}


# Rebuild market-list export table
markets_export <- markets_m |>
  dplyr::left_join(
    market_grid_join |>
      dplyr::select(market_id, cell_id),
    by = "market_id"
  ) |>
  dplyr::mutate(
    x_utm = sf::st_coordinates(geometry)[, 1],
    y_utm = sf::st_coordinates(geometry)[, 2]
  ) |>
  sf::st_transform(4326) |>
  dplyr::mutate(
    lon = sf::st_coordinates(geometry)[, 1],
    lat = sf::st_coordinates(geometry)[, 2]
  ) |>
  sf::st_drop_geometry() |>
  dplyr::select(
    market_id,
    osm_id_chr,
    market_name,
    market_type,
    source_layer,
    detected_by_fclass,
    detected_by_name,
    cell_id,
    lon,
    lat,
    x_utm,
    y_utm
  ) |>
  dplyr::arrange(market_id)


# Save CSV versions too
readr::write_csv(out, out_grid_csv)
readr::write_csv(markets_export, out_markets_csv)


# Save labelled Stata datasets
write_labelled_dta(
  df = out,
  dta_path = out_grid_dta,
  dict_path = out_grid_dict,
  label_fun = make_grid_label
)

write_labelled_dta(
  df = markets_export,
  dta_path = out_markets_dta,
  dict_path = out_markets_dict,
  label_fun = make_market_label
)


message("Done.")
message("Grid-level CSV saved to:      ", out_grid_csv)
message("Grid-level labelled DTA:      ", out_grid_dta)
message("Grid-level dictionary saved:  ", out_grid_dict)

message("Market-list CSV saved to:     ", out_markets_csv)
message("Market-list labelled DTA:     ", out_markets_dta)
message("Market-list dictionary saved: ", out_markets_dict)

message("Total markets used: ", nrow(markets_export))