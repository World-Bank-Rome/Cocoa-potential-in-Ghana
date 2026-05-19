# ============================================================
# ASIS HDF — Zonal Statistics (Mode) per grid cell
# Input:  Ghana 0.05° grid shapefile + ASIS GeoTIFF
# Output: Stata .dta with labelled HDF frequency class
# ============================================================
#
# ASIS LEGEND (from FAO portal map, Season 1, Cropland, AL30):
#   Class 1 → < 5%       "Very rare"
#   Class 2 → 5–10%      "Rare"
#   Class 3 → 10–15%     "Occasional"
#   Class 4 → 15–20%     "Frequent"
#   Class 5 → 20–25%     "Very frequent"
#   Class 6 → 25–30%     "Extreme"
#   Class 7 → ≥ 30%      "Very extreme"
#   NA      → no cropland / no season / no data
# ============================================================

library(sf)
library(terra)
library(exactextractr)
library(dplyr)
library(haven)

# ── PATHS ────────────────────────────────────────────────────
grid_path  <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp/ghana_grid_005deg.shp"
tiff_path  <- "G:/My Drive/GEE_exports/asis_hdf_c_s1_al30_ghana.tif"
out_folder <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"
out_file   <- file.path(out_folder, "asis_hdf_c_s1_al30_mode_ghana_grid.dta")

# ── LOAD DATA ────────────────────────────────────────────────
cat("Loading grid...\n")
grid <- st_read(grid_path, quiet = TRUE)

cat("Loading raster...\n")
rast <- rast(tiff_path)

# ── ALIGN CRS ────────────────────────────────────────────────
if (!st_crs(grid) == crs(rast, describe = TRUE)$code) {
  cat("Reprojecting grid to raster CRS...\n")
  grid <- st_transform(grid, crs = crs(rast))
}

# ── MASK FLAG PIXELS ─────────────────────────────────────────
# 252 = no data | 253 = no season | 254 = no cropland
rast[rast >= 252] <- NA

# ── ZONAL STATISTICS — MODE + COUNT + SHARE ──────────────────
cat("Computing mode (majority)...\n")
res_mode <- exact_extract(rast, grid, fun = "majority", append_cols = "cell_id")

cat("Computing pixel count and value fractions...\n")
res_extra <- exact_extract(rast, grid, fun = c("count", "frac"), append_cols = "cell_id")

# ── COMBINE ──────────────────────────────────────────────────
results <- res_mode %>%
  rename(hdf_mode_pct = majority) %>%
  mutate(hdf_mode_pct = as.integer(hdf_mode_pct)) %>%
  left_join(res_extra, by = "cell_id") %>%
  rowwise() %>%
  mutate(
    hdf_valid_pixels = as.integer(count),
    hdf_mode_share   = {
      col <- paste0("frac_", hdf_mode_pct)
      if (!is.na(hdf_mode_pct) && col %in% names(cur_data())) round(get(col), 4)
      else NA_real_
    }
  ) %>%
  ungroup()

# ── CLASSIFY INTO ASIS LEGEND CLASSES ────────────────────────
# Breaks mirror the FAO portal legend exactly:
#   [0,5)  → 1 Very rare
#   [5,10) → 2 Rare
#   [10,15)→ 3 Occasional
#   [15,20)→ 4 Frequent
#   [20,25)→ 5 Very frequent
#   [25,30)→ 6 Extreme
#   [30,∞) → 7 Very extreme

results <- results %>%
  mutate(
    hdf_class = case_when(
      is.na(hdf_mode_pct)              ~ NA_integer_,
      hdf_mode_pct <  5                ~ 1L,
      hdf_mode_pct >= 5  & hdf_mode_pct < 10 ~ 2L,
      hdf_mode_pct >= 10 & hdf_mode_pct < 15 ~ 3L,
      hdf_mode_pct >= 15 & hdf_mode_pct < 20 ~ 4L,
      hdf_mode_pct >= 20 & hdf_mode_pct < 25 ~ 5L,
      hdf_mode_pct >= 25 & hdf_mode_pct < 30 ~ 6L,
      hdf_mode_pct >= 30                ~ 7L
    )
  )

# ── APPLY STATA-STYLE VALUE LABELS VIA HAVEN ─────────────────
class_labels <- c(
  "Very rare"     = 1L,
  "Rare"          = 2L,
  "Occasional"    = 3L,
  "Frequent"      = 4L,
  "Very frequent" = 5L,
  "Extreme"       = 6L,
  "Very extreme"  = 7L
)

results <- results %>%
  mutate(
    hdf_class = labelled(
      hdf_class,
      labels = class_labels,
      label  = "ASIS HDF frequency class (FAO legend, Season 1, Cropland, AL30)"
    )
  )

# ── APPLY VARIABLE LABELS ─────────────────────────────────────
results <- results %>%
  select(
    cell_id,
    hdf_mode_pct,
    hdf_class,
    hdf_valid_pixels,
    hdf_mode_share
  ) %>%
  mutate(
    cell_id          = labelled(cell_id,          label = "Grid cell identifier (0.05 degree)"),
    hdf_mode_pct     = labelled(hdf_mode_pct,     label = "Modal drought frequency (%), 1984-2024"),
    hdf_valid_pixels = labelled(hdf_valid_pixels, label = "Number of valid cropland pixels used for mode"),
    hdf_mode_share   = labelled(hdf_mode_share,   label = "Share of pixels matching the modal class (0-1)")
  )

# ── EXPORT AS STATA .DTA ──────────────────────────────────────
cat("Exporting .dta...\n")
write_dta(results, out_file, version = 14)
cat("Done! Saved to:", out_file, "\n")

# ── QUICK SUMMARY ─────────────────────────────────────────────
cat("\n── Summary ──────────────────────────────────────────\n")
cat("Total grid cells:       ", nrow(results), "\n")
cat("Cells with valid data:  ", sum(!is.na(results$hdf_mode_pct)), "\n")
cat("Cells with no cropland: ", sum( is.na(results$hdf_mode_pct)), "\n")
cat("\nClass distribution:\n")
print(table(as.integer(results$hdf_class), useNA = "ifany",
            dnn = "hdf_class (1=Very rare … 7=Very extreme)"))