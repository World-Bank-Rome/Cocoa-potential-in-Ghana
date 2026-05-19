# =============================================================================
# Ghana Agribusiness Reference Grid — Construction Script
# =============================================================================
# Purpose : Build a 0.05° × 0.05° (~5.5 km) spatial reference grid over Ghana
#           as the backbone geodatabase for value chain suitability analysis
#           (cocoa, palm oil, almonds) under the AgriConnect / IED program.
#
# Outputs : ghana_reference_grid_5km.gpkg  — two layers:
#             • ghana_grid_005deg   : the reference grid (WGS84, EPSG:4326)
#             • ghana_boundary      : country boundary (same CRS)
#           ghana_grid_validation.png — quick-look map
#
# CRS notes:
#   • All geometries stored in WGS84 / EPSG:4326 (degree-based, global standard)
#   • Metric calculations (area) done in UTM Zone 30N / EPSG:32630 (Ghana)
#
# Dependencies: sf, terra, rnaturalearth, rnaturalearthdata, dplyr, ggplot2
# =============================================================================

# -----------------------------------------------------------------------------
# 0.  Package management
# -----------------------------------------------------------------------------

required_packages <- c(
  "sf",                  # vector spatial operations
  "terra",               # raster spatial operations (future extraction)
  "rnaturalearth",       # country boundary download
  "rnaturalearthdata",   # data backend for rnaturalearth (medium scale)
  "dplyr",               # data wrangling
  "ggplot2"              # validation plot
)

missing_packages <- required_packages[
  !required_packages %in% rownames(installed.packages())
]

if (length(missing_packages) > 0) {
  message("Installing missing packages: ", paste(missing_packages, collapse = ", "))
  install.packages(missing_packages, dependencies = TRUE)
}

invisible(lapply(required_packages, library, character.only = TRUE))

message("All packages loaded successfully.")

# -----------------------------------------------------------------------------
# S2 override — MUST run before any spatial operation
# -----------------------------------------------------------------------------
# sf >= 1.0 uses the S2 spherical geometry engine by default. S2 is stricter
# than GEOS and rejects certain Natural Earth geometries (tiny slivers,
# self-touching rings), throwing: "!anyNA(x) is not TRUE".
# Switching to GEOS (planar) is safe for country-level work at this resolution.

sf_use_s2(FALSE)
message("S2 disabled — using GEOS (planar) geometry engine.")

# -----------------------------------------------------------------------------
# 1.  Import Ghana national boundary
# -----------------------------------------------------------------------------

# NOTE on scale:
#   "medium" (1:50m) ships with {rnaturalearthdata} — no extra install needed.
#   "large"  (1:10m) requires {rnaturalearthhires}. For a national-level grid
#   construction medium scale is fully adequate; install rnaturalearthhires and
#   change scale = "large" below only if you need sub-district border precision.

# Primary source: rnaturalearth (medium scale, 1:50m).
# Fallback : geodata::gadm() — higher fidelity GADM boundaries.
# The helper function below attempts rnaturalearth first and falls back
# automatically, so the script is robust regardless of which source works
# on your machine.

.get_ghana_boundary <- function() {
  
  # ---- Attempt 1: rnaturalearth ------------------------------------
  tryCatch({
    raw <- ne_countries(scale = "medium", country = "Ghana",
                        returnclass = "sf")
    
    # Subset columns while still in the raw CRS (do NOT transform yet)
    raw <- raw[, intersect(c("name", "iso_a3", "geometry"),
                           names(raw))]
    
    # Clean broken/empty geometries BEFORE any transformation
    # (st_transform() crashes on NA coordinates — this is the root cause
    #  of "!anyNA(x) is not TRUE")
    raw <- raw[!st_is_empty(raw), ]
    raw <- raw[!is.na(st_dimension(raw)), ]
    
    if (nrow(raw) == 0L) stop("No valid features returned by rnaturalearth.")
    
    # Now safe to reproject
    out <- st_transform(raw, crs = 4326)
    
    # Repair post-transform (handles any remaining topology issues)
    if (!all(st_is_valid(out))) out <- st_make_valid(out)
    
    # Dissolve if multiple rows returned
    if (nrow(out) > 1L) {
      out <- st_sf(name = "Ghana", iso_a3 = "GHA",
                   geometry = st_union(out))
    }
    
    message("Boundary source: rnaturalearth (medium scale).")
    return(out)
    
  }, error = function(e) {
    message("rnaturalearth failed (", conditionMessage(e), "). Trying geodata fallback...")
  })
  
  # ---- Attempt 2: geodata::gadm() ----------------------------------
  if (!requireNamespace("geodata", quietly = TRUE)) {
    install.packages("geodata")
  }
  library(geodata)
  
  raw_gadm <- geodata::gadm(country = "GHA", level = 0,
                            path = tempdir(), version = "4.1")
  
  # Convert SpatVector → sf, ensure WGS84
  out <- st_as_sf(raw_gadm) |> st_transform(crs = 4326)
  if (!all(st_is_valid(out))) out <- st_make_valid(out)
  if (nrow(out) > 1L) {
    out <- st_sf(name = "Ghana", iso_a3 = "GHA",
                 geometry = st_union(out))
  }
  
  message("Boundary source: geodata / GADM 4.1.")
  return(out)
}

ghana_wgs84 <- .get_ghana_boundary()

stopifnot(
  "Ghana boundary must resolve to a single polygon" = nrow(ghana_wgs84) == 1L,
  "CRS must be WGS84"                               = st_crs(ghana_wgs84)$epsg == 4326,
  "Geometry must not be empty"                      = !any(st_is_empty(ghana_wgs84))
)

message(sprintf(
  "Ghana boundary loaded. CRS: EPSG:%s | Geometry type: %s",
  st_crs(ghana_wgs84)$epsg,
  unique(st_geometry_type(ghana_wgs84))
))

# -----------------------------------------------------------------------------
# 2.  Define grid parameters
# -----------------------------------------------------------------------------

# Cell size in decimal degrees
# At Ghana's mean latitude (~7.9°N):
#   0.05° latitude  ≈ 5.56 km  (1° lat ≈ 111.0 km, nearly constant)
#   0.05° longitude ≈ 5.48 km  (1° lon ≈ 109.5 km at 8°N)
CELL_DEG <- 0.05

# Retrieve raw bounding box
bbox_raw <- st_bbox(ghana_wgs84)

# CRITICAL: snap bounding box outward to the nearest CELL_DEG multiple.
# This aligns the grid to a global 0.05° tiling, ensuring seamless overlay
# with GAEZ v4, CHIRPS, SoilGrids, and other datasets that use the same tile.
# NOTE: st_bbox() returns a *named* numeric vector. Using single-bracket
# subsetting [ ] preserves the inner name, so c(xmin = bbox_raw["xmin"])
# would produce an element named "xmin.xmin", making all lookups return NA.
# Double-bracket [[ ]] drops the inner name before the outer one is applied.
bbox_snapped <- c(
  xmin = floor(  bbox_raw[["xmin"]] / CELL_DEG) * CELL_DEG,
  ymin = floor(  bbox_raw[["ymin"]] / CELL_DEG) * CELL_DEG,
  xmax = ceiling(bbox_raw[["xmax"]] / CELL_DEG) * CELL_DEG,
  ymax = ceiling(bbox_raw[["ymax"]] / CELL_DEG) * CELL_DEG
)

message(sprintf(
  "Snapped bounding box: xmin=%.2f  xmax=%.2f  ymin=%.2f  ymax=%.2f",
  bbox_snapped["xmin"], bbox_snapped["xmax"],
  bbox_snapped["ymin"], bbox_snapped["ymax"]
))

# Derive expected cell counts (sanity check before building)
n_cols_expected <- round((bbox_snapped["xmax"] - bbox_snapped["xmin"]) / CELL_DEG)
n_rows_expected <- round((bbox_snapped["ymax"] - bbox_snapped["ymin"]) / CELL_DEG)
message(sprintf(
  "Expected full-bbox grid: %d cols × %d rows = %d cells",
  n_cols_expected, n_rows_expected, n_cols_expected * n_rows_expected
))

# -----------------------------------------------------------------------------
# 3.  Build full bounding-box grid
# -----------------------------------------------------------------------------

# Build an sfc_POLYGON envelope from the snapped bbox.
# bbox_snapped is already a correctly-named xmin/ymin/xmax/ymax vector,
# so pass it directly — reconstructing it via c() causes name-compounding
# ("xmin.xmin") that makes st_bbox() receive NA coordinates.
bbox_polygon <- st_as_sfc(st_bbox(bbox_snapped, crs = 4326))

# st_make_grid: square cells, polygon output, WGS84
grid_full_sfc <- st_make_grid(
  x        = bbox_polygon,
  cellsize = CELL_DEG,
  square   = TRUE,
  what     = "polygons",
  crs      = 4326
)

grid_full_sf <- st_sf(
  geometry = grid_full_sfc,
  crs      = 4326
)

message(sprintf("Full bounding-box grid built: %d cells.", nrow(grid_full_sf)))

# -----------------------------------------------------------------------------
# 4.  Clip grid to Ghana territory
# -----------------------------------------------------------------------------

# Design decision: retain WHOLE cells that intersect Ghana (not clipped shapes).
#
# Rationale: Clipping edge cells to the exact country outline would produce
# irregular polygons. When you later extract raster values (GAEZ, rainfall,
# nighttime lights) with terra::extract(), you want consistent, square cells
# so that zonal statistics are geometrically comparable across the grid.
# Edge cells that straddle the border will still receive raster values — and
# you can weight by the overlap fraction if needed at extraction time.

intersects_ghana <- lengths(st_intersects(grid_full_sf, ghana_wgs84)) > 0
grid_ghana       <- grid_full_sf[intersects_ghana, ]

# Reset to clean sequential index
rownames(grid_ghana) <- NULL
grid_ghana$cell_id   <- seq_len(nrow(grid_ghana))

message(sprintf("Ghana grid: %d cells retained (%.1f%% of bbox).",
                nrow(grid_ghana),
                100 * nrow(grid_ghana) / nrow(grid_full_sf)))

# -----------------------------------------------------------------------------
# 5.  Enrich grid with spatial metadata
# -----------------------------------------------------------------------------

# 5a. Centroid coordinates (WGS84) — useful as extraction point coordinates
centroids_wgs84  <- st_centroid(grid_ghana)           # centroids in WGS84
coords_wgs84     <- st_coordinates(centroids_wgs84)
grid_ghana$lon   <- round(coords_wgs84[, "X"], 6)    # longitude of cell centre
grid_ghana$lat   <- round(coords_wgs84[, "Y"], 6)    # latitude  of cell centre

# 5b. Project to UTM Zone 30N (EPSG:32630) for metric calculations
#     UTM 30N covers 0°–6°E; Ghana spans ~0°–1.2°W / 5.5°N–11.2°N.
#     UTM 30N is the standard metric CRS for Ghana and neighbouring countries.
grid_ghana_utm   <- st_transform(grid_ghana, crs = 32630)

# 5c. Centroid Easting / Northing in UTM 30N (useful for distance calculations)
centroids_utm    <- st_centroid(grid_ghana_utm)
coords_utm       <- st_coordinates(centroids_utm)
grid_ghana$easting_m  <- round(coords_utm[, "X"], 1)
grid_ghana$northing_m <- round(coords_utm[, "Y"], 1)

# 5d. Cell area in km² (computed in UTM, where units are metric)
grid_ghana$area_km2 <- round(
  as.numeric(st_area(grid_ghana_utm)) / 1e6, 4
)

# 5e. Interior vs edge flag
#     Interior  = cell entirely within Ghana boundaries
#     Edge/border cell straddles the country outline
grid_ghana$is_interior <- lengths(st_within(grid_ghana, ghana_wgs84)) > 0

message(sprintf(
  "Cell breakdown — Interior: %d  |  Edge: %d",
  sum(grid_ghana$is_interior),
  sum(!grid_ghana$is_interior)
))

# 5f. Column ordering for readability
grid_ghana <- grid_ghana[, c(
  "cell_id", "lon", "lat", "easting_m", "northing_m",
  "area_km2", "is_interior", "geometry"
)]

# 1. Setup paths
output_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"

# Path for the single GeoPackage
gpkg_path <- file.path(output_dir, "ghana_spatial_data.gpkg")

# Paths for the individual Shapefiles
shp_grid_path  <- file.path(output_dir, "ghana_grid_005deg.shp")
shp_bound_path <- file.path(output_dir, "ghana_boundary.shp")

# -----------------------------------------------------------------------------
# 2. Export as GeoPackage (Multi-layer)
# -----------------------------------------------------------------------------
# Layer 1
st_write(grid_ghana, gpkg_path, layer = "ghana_grid", delete_layer = TRUE)
# Layer 2 (Append to the same .gpkg file)
st_write(ghana_wgs84, gpkg_path, layer = "ghana_boundary", delete_layer = TRUE)

# -----------------------------------------------------------------------------
# 3. Export as Shapefiles (Single-layer per file)
# -----------------------------------------------------------------------------
# Export Grid
st_write(grid_ghana, shp_grid_path, delete_dsn = TRUE)

# Export Boundary
st_write(ghana_wgs84, shp_bound_path, delete_dsn = TRUE)

# -----------------------------------------------------------------------------
# 7.  Validation map
# -----------------------------------------------------------------------------

p_validation <- ggplot() +
  geom_sf(
    data      = grid_ghana,
    aes(fill  = is_interior),
    colour    = "grey45",
    linewidth = 0.08,
    alpha     = 0.65
  ) +
  geom_sf(
    data      = ghana_wgs84,
    fill      = NA,
    colour    = "black",
    linewidth = 0.55
  ) +
  scale_fill_manual(
    values = c("TRUE" = "#27ae60", "FALSE" = "#e67e22"),
    labels = c("TRUE" = "Interior cell", "FALSE" = "Edge / border cell"),
    name   = NULL
  ) +
  labs(
    title    = "Ghana Reference Grid  (0.05° × 0.05°)",
    subtitle = sprintf(
      "%d cells  |  WGS84 / EPSG:4326  |  ~5.5 km resolution",
      nrow(grid_ghana)
    ),
    caption  = paste0(
      "Grid snapped to global 0.05° tiling for alignment with GAEZ, CHIRPS, SoilGrids.\n",
      "Source: Natural Earth (medium scale, 1:50m)."
    ),
    x = "Longitude (°E / °W)",
    y = "Latitude (°N)"
  ) +
  coord_sf(expand = FALSE) +
  theme_minimal(base_size = 11) +
  theme(
    legend.position   = "bottom",
    plot.title        = element_text(face = "bold", size = 13),
    plot.subtitle     = element_text(colour = "grey40", size = 9),
    plot.caption      = element_text(colour = "grey55", size = 7.5, hjust = 0),
    panel.grid.major  = element_line(colour = "grey90", linewidth = 0.3),
    panel.grid.minor  = element_blank()
  )

ggsave(
  filename = "ghana_grid_validation.png",
  plot     = p_validation,
  width    = 6, height = 7.5,
  dpi      = 200,
  bg       = "white"
)

message("Validation map saved: ghana_grid_validation.png")

# -----------------------------------------------------------------------------
# 8.  Console summary
# -----------------------------------------------------------------------------

cat("\n")
cat("╔══════════════════════════════════════════════════════╗\n")
cat("║            GHANA REFERENCE GRID — SUMMARY           ║\n")
cat("╠══════════════════════════════════════════════════════╣\n")
cat(sprintf("║  Storage CRS     : WGS84 / EPSG:4326               ║\n"))
cat(sprintf("║  Metric CRS used : UTM Zone 30N / EPSG:32630        ║\n"))
cat(sprintf("║  Cell size       : %.2f° (lon) × %.2f° (lat)        ║\n",
            CELL_DEG, CELL_DEG))
cat(sprintf("║  Approx. res.    : ~5.48 km (E-W) × ~5.56 km (N-S) ║\n"))
cat(sprintf("║  Total cells     : %-5d                             ║\n",
            nrow(grid_ghana)))
cat(sprintf("║  Interior cells  : %-5d (%.0f%%)                    ║\n",
            sum(grid_ghana$is_interior),
            100 * mean(grid_ghana$is_interior)))
cat(sprintf("║  Edge cells      : %-5d                             ║\n",
            sum(!grid_ghana$is_interior)))
cat(sprintf("║  Mean cell area  : %.2f km²                         ║\n",
            mean(grid_ghana$area_km2)))
cat(sprintf("║  Output file     : %-33s ║\n", output_gpkg))
cat("╚══════════════════════════════════════════════════════╝\n")

# =============================================================================
# NEXT STEPS — raster variable extraction into this grid
# =============================================================================
# Once this grid is built, variable extraction follows this pattern:
#
# library(terra)
#
# grid_vect <- vect(output_gpkg, layer = "ghana_grid_005deg")
#
# # Example: FAO GAEZ cocoa suitability raster
# gaez_cocoa <- rast("gaez_cocoa_suitability.tif")
# gaez_cocoa_proj <- project(gaez_cocoa, crs(grid_vect))   # reproject raster
# grid_values <- extract(gaez_cocoa_proj, grid_vect,
#                        fun = mean, na.rm = TRUE, ID = TRUE)
#
# # Merge back by cell_id (ID column from extract matches row index)
# grid_ghana$gaez_cocoa_mean <- grid_values$mean
#
# Repeat for: WorldPop, CHIRPS, SoilGrids, VIIRS nighttime lights,
#             OpenStreetMap road density, Global Power Plant database, etc.
# =============================================================================