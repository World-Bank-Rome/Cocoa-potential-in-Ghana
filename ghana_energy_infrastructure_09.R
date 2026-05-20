# =============================================================================
# Ghana Cocoa Potential – Energy Infrastructure Analysis
# =============================================================================
#
# Inputs
#   1. ghana_grid_005deg.shp   – 8,070 grid cells, 0.05° resolution
#   2. grid.gpkg               – Electricity grid lines (3.6M features, gridfinder/OSM)
#   3. GHA_PowerPlants.shp     – 17 power plant points (no embedded CRS → set manually)
#   4. solar-stations-connected-to-the-grid.shp – 24 solar stations (3 with null geom)
#
# Outputs
#   Stata .dta  →  Output/ghana_energy_infrastructure.dta
#
# Per cell variables
#   elec_grid_km    Length of electricity grid clipped to cell (km)
#   dist_pp_km      Distance from cell centroid to nearest power plant (km)
#   dist_solar_km   Distance from cell centroid to nearest solar station (km)
#
# Projection: UTM Zone 30N / WGS84 (EPSG:32630) for all metric calculations
# =============================================================================


# =============================================================================
# 0.  PACKAGES
# =============================================================================

required_pkgs <- c("sf", "dplyr", "haven")
new_pkgs <- required_pkgs[!required_pkgs %in% installed.packages()[, "Package"]]
if (length(new_pkgs)) {
  message("Installing: ", paste(new_pkgs, collapse = ", "))
  install.packages(new_pkgs, repos = "https://cloud.r-project.org")
}
suppressPackageStartupMessages(lapply(required_pkgs, library, character.only = TRUE))

# Increase sf precision for area/length computations
sf_use_s2(FALSE)   # planar geometry after reprojection to UTM


# =============================================================================
# 1.  FILE PATHS  (edit if moved)
# =============================================================================

base_dir   <- "C:/Users/emanu/Documents/ghana_cocoa_potential"

path_grid  <- file.path(base_dir, "Temp/ghana_grid_005deg.shp")
path_elec  <- file.path(base_dir, "Rawdata/grid.gpkg")
path_pp    <- file.path(base_dir, "Rawdata/gha_powerplants/GHA_PowerPlants.shp")
path_solar <- file.path(base_dir,
               "Rawdata/solar-stations-connected-to-the-grid",
               "solar-stations-connected-to-the-grid.shp")
path_out   <- file.path(base_dir, "Temp/ghana_energy_infrastructure.dta")

dir.create(dirname(path_out), showWarnings = FALSE, recursive = TRUE)


# =============================================================================
# 2.  CONSTANTS
# =============================================================================

CRS_UTM  <- 32630   # UTM Zone 30N / WGS84 – metric, accurate for Ghana
CRS_GEO  <- 4326    # WGS84 geographic


# =============================================================================
# 3.  LOAD GRID
# =============================================================================

cat("\n[1/4] Loading grid (ghana_grid_005deg.shp) ...\n")
grid_raw <- st_read(path_grid, quiet = TRUE)

# The shapefile already contains:
#   cell_id  – unique cell identifier
#   lon, lat – cell centroid in WGS84 (verified: match computed centroids exactly)
#   estng_m  – easting (m, UTM)
#   nrthng_  – northing (m, UTM)
#   are_km2  – cell area (km²)
#   is_ntrr  – interior cell flag (TRUE/FALSE)

cat(sprintf("   %d cells | CRS: %s\n", nrow(grid_raw), st_crs(grid_raw)$input))

# Reproject to UTM for metric calculations
grid_utm <- st_transform(grid_raw, CRS_UTM)

# Centroid coordinates already stored in lon/lat columns (WGS84) – use directly
centroid_lon <- grid_raw$lon
centroid_lat <- grid_raw$lat

# UTM centroids (needed for metric distance calculations)
centroids_utm <- st_transform(
  st_set_geometry(grid_raw, st_centroid(st_geometry(grid_raw))),
  CRS_UTM
)


# =============================================================================
# 4.  ELECTRICITY GRID LENGTH PER CELL
# =============================================================================
# Strategy (optimised for 3.6M line features):
#   Step A – st_intersects(grid, elec) builds an STR-tree index and returns
#            a sparse list: for each cell, which line indices overlap it.
#            This is fast (seconds) and avoids a full N×M cross-join.
#   Step B – Loop over cells; for each cell clip only the relevant lines,
#            compute their length, and sum.
# =============================================================================

cat("\n[2/4] Electricity grid length per cell ...\n")
cat("      Loading grid.gpkg (3.6M features – may take ~30 sec) ...\n")
t0 <- proc.time()

elec_raw <- st_read(path_elec, quiet = TRUE)
cat(sprintf("      Loaded %d features in %.1f sec\n",
            nrow(elec_raw), (proc.time() - t0)[3]))

# Reproject to UTM
elec_utm <- st_transform(elec_raw, CRS_UTM)

# Keep only line/multiline geometries (safety check)
line_types <- c("LINESTRING", "MULTILINESTRING")
elec_utm   <- elec_utm[st_geometry_type(elec_utm) %in% line_types, ]
cat(sprintf("      %d line features after geometry-type filter\n", nrow(elec_utm)))

# ---- Step A: sparse intersection index ------------------------------------
cat("      Building spatial index (st_intersects) ...\n")
t0 <- proc.time()
elec_by_cell <- st_intersects(grid_utm, elec_utm)   # list of length nrow(grid)
cat(sprintf("      Index built in %.1f sec\n", (proc.time() - t0)[3]))
cat(sprintf("      Cells with ≥1 grid line: %d / %d\n",
            sum(lengths(elec_by_cell) > 0), nrow(grid_utm)))

# ---- Step B: clip & compute length ----------------------------------------
cat("      Clipping lines to cells and summing lengths ...\n")
n_cells <- nrow(grid_utm)
elec_grid_km <- numeric(n_cells)   # default 0

t0 <- proc.time()
for (i in seq_len(n_cells)) {

  idx <- elec_by_cell[[i]]
  if (length(idx) == 0L) next

  # Clip lines to this cell boundary
  clipped <- suppressWarnings(
    st_intersection(
      st_geometry(elec_utm[idx, ]),
      st_geometry(grid_utm[i, ])
    )
  )
  if (length(clipped) == 0L) next

  # Extract line geometries from any GEOMETRYCOLLECTION results
  gtype <- st_geometry_type(clipped)
  is_gc <- gtype == "GEOMETRYCOLLECTION"

  if (any(is_gc)) {
    gc_lines <- tryCatch(
      st_collection_extract(clipped[is_gc], "LINESTRING"),
      error = function(e) st_sfc(crs = CRS_UTM)
    )
    clipped <- c(clipped[!is_gc], gc_lines)
    gtype   <- st_geometry_type(clipped)
  }

  clipped <- clipped[gtype %in% line_types]
  if (length(clipped) == 0L) next

  elec_grid_km[i] <- sum(as.numeric(st_length(clipped))) / 1000

  # Progress every 500 cells
  if (i %% 500 == 0)
    cat(sprintf("      ... %d / %d cells done (%.0f sec elapsed)\n",
                i, n_cells, (proc.time() - t0)[3]))
}

cat(sprintf("      Done in %.1f sec\n", (proc.time() - t0)[3]))
cat(sprintf("      Total Ghana electricity grid length captured: %.1f km\n",
            sum(elec_grid_km)))


# =============================================================================
# 5.  DISTANCE TO NEAREST POWER PLANT
# =============================================================================

cat("\n[3/4] Distance to nearest power plant ...\n")

pp_raw <- st_read(path_pp, quiet = TRUE)
cat(sprintf("      %d power plants loaded\n", nrow(pp_raw)))

# CRS is missing from this shapefile; coordinates are in WGS84 (verified via
# coordinate ranges and PLANT/LAT/LON attribute columns)
if (is.na(st_crs(pp_raw))) {
  pp_raw <- st_set_crs(pp_raw, CRS_GEO)
  cat("      CRS was NA – assigned EPSG:4326 (WGS84) based on coordinate ranges\n")
}

pp_utm <- st_transform(pp_raw, CRS_UTM)

# Nearest feature + element-wise distance (avoids full N×M matrix)
nearest_pp       <- st_nearest_feature(centroids_utm, pp_utm)
dist_pp_km       <- as.numeric(
  st_distance(centroids_utm, pp_utm[nearest_pp, ], by_element = TRUE)
) / 1000

cat(sprintf("      Distance range: %.1f – %.1f km  |  median: %.1f km\n",
            min(dist_pp_km), max(dist_pp_km), median(dist_pp_km)))


# =============================================================================
# 6.  DISTANCE TO NEAREST SOLAR STATION
# =============================================================================

cat("\n[4/4] Distance to nearest solar station ...\n")

solar_raw <- st_read(path_solar, quiet = TRUE)
cat(sprintf("      %d solar stations loaded\n", nrow(solar_raw)))

# Three stations (rows 22-24) have null geometry – remove them
n_null <- sum(st_is_empty(solar_raw) | is.na(st_dimension(solar_raw)))
solar_raw <- solar_raw[!st_is_empty(solar_raw) & !is.na(st_dimension(solar_raw)), ]
cat(sprintf("      Removed %d null-geometry features → %d usable stations\n",
            n_null, nrow(solar_raw)))

solar_utm <- st_transform(solar_raw, CRS_UTM)

nearest_sol   <- st_nearest_feature(centroids_utm, solar_utm)
dist_solar_km <- as.numeric(
  st_distance(centroids_utm, solar_utm[nearest_sol, ], by_element = TRUE)
) / 1000

cat(sprintf("      Distance range: %.1f – %.1f km  |  median: %.1f km\n",
            min(dist_solar_km), max(dist_solar_km), median(dist_solar_km)))


# =============================================================================
# 7.  ASSEMBLE FINAL DATASET
# =============================================================================

cat("\nAssembling final dataset ...\n")

final_df <- grid_raw %>%
  st_drop_geometry() %>%
  transmute(
    # --- Identifiers & location ---
    cell_id         = cell_id,
    centroid_lon    = lon,         # WGS84 longitude of cell centroid (°)
    centroid_lat    = lat,         # WGS84 latitude  of cell centroid (°)
    cell_easting_m  = estng_m,     # UTM easting of cell centroid (m)
    cell_northing_m = nrthng_,     # UTM northing of cell centroid (m)
    cell_area_km2   = are_km2,     # Cell area (km²)
    cell_interior   = as.integer(is_ntrr),  # 1 = interior cell, 0 = border cell

    # --- Energy infrastructure ---
    elec_grid_km    = elec_grid_km,
    dist_pp_km      = dist_pp_km,
    dist_solar_km   = dist_solar_km
  )


# =============================================================================
# 8.  VARIABLE LABELS & STATA EXPORT
# =============================================================================

cat("Applying Stata variable labels ...\n")

label_map <- list(
  cell_id         = "Grid cell unique identifier",
  centroid_lon    = "Cell centroid longitude, WGS84 (decimal degrees)",
  centroid_lat    = "Cell centroid latitude,  WGS84 (decimal degrees)",
  cell_easting_m  = "Cell centroid UTM easting, Zone 30N / WGS84 (m)",
  cell_northing_m = "Cell centroid UTM northing, Zone 30N / WGS84 (m)",
  cell_area_km2   = "Cell area (km2)",
  cell_interior   = "Interior cell flag: 1 = fully inside Ghana, 0 = border cell",
  elec_grid_km    = "Electricity grid length within cell, clipped (km); source: gridfinder / OSM",
  dist_pp_km      = "Distance from cell centroid to nearest power plant (km)",
  dist_solar_km   = "Distance from cell centroid to nearest grid-connected solar station (km)"
)

for (v in names(label_map)) {
  attr(final_df[[v]], "label") <- label_map[[v]]
}

haven::write_dta(final_df, path = path_out, version = 14)


# =============================================================================
# 9.  SUMMARY REPORT
# =============================================================================

cat("\n", strrep("═", 62), "\n", sep = "")
cat("  ✓  Output: ", path_out, "\n", sep = "")
cat(strrep("═", 62), "\n")
cat(sprintf("  Observations : %d\n",   nrow(final_df)))
cat(sprintf("  Variables    : %d\n\n", ncol(final_df)))

cat("  Variable summary:\n")
print(summary(final_df[, c("elec_grid_km", "dist_pp_km", "dist_solar_km")]),
      digits = 3)

cat("\n  Cells with electricity grid : ",
    sum(final_df$elec_grid_km > 0), " (",
    round(100 * mean(final_df$elec_grid_km > 0), 1), "%)\n", sep = "")
cat("  Total grid length captured  : ",
    round(sum(final_df$elec_grid_km), 0), " km\n", sep = "")
cat(strrep("═", 62), "\n\n")
