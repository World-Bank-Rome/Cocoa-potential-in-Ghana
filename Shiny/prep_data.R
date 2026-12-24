# =============================================================================
# Ghana cocoa dashboard - data preparation for devPTIpack
#
# Reads  : ../Temp/assembled_dataset_grid.dta   (grid dataset, key = cell_id)
#          ../Temp/ghana_grid_005deg.shp        (0.05 degree grid)
#          ../Rawdata/gha_admin_boundaries.geojson/  (OCHA COD boundaries, 2021)
#          ../Output/topsis_outputs/            (earlier composite index)
#          indicators.csv                       (which indicators to show, and how)
# Writes : app-data/ (shapes, metadata workbook, domain profiles) and www/downloads/
#
# Run    : Rscript Shiny/prep_data.R      (from the project root, or from Shiny/)
# To add or drop an indicator: edit indicators.csv; if it is a new variable,
# add one line to the "cell-level indicators" block below.
# =============================================================================

library(sf)
library(dplyr)
library(haven)
library(devPTIpack)

if (!file.exists("indicators.csv")) setwd("Shiny")
root <- ".."
dir.create("app-data", showWarnings = FALSE)
utm <- 32630  # UTM zone 30N, metres

# Grid shown in the app: 1 = the 0.05 degree cells (about 5.5 km, 7,850 units), the unit of analysis.
# 2 would merge them into 0.1 degree blocks; only useful if the map ever gets too slow.
CELLS_PER_SIDE <- 1

ind <- read.csv("indicators.csv", stringsAsFactors = FALSE)
stopifnot(!anyDuplicated(ind$var_code), all(ind$agg %in% c("mean", "sum", "wmean")),
          !any(grepl(":", c(ind$var_name, ind$pillar_name))))

# ---- 1. Read the grid dataset (only the columns we need) ---------------------
raw <- read_dta(
  file.path(root, "Temp", "assembled_dataset_grid.dta"),
  col_select = c(
    cell_id, are_km2, area_ha_2023, spam2020_h_coco, spam2020_p_coco, spam2020_y_coco,
    matches("^g_(si|ay|wd)_y"), ph_h2o_0_20, soc_gkg_0_20, ecec_cmolkg_0_20,
    p_extractable_ppm_0_20, k_extractable_ppm_0_20, slope_mean_deg,
    matches("^(total|dry|heatdays)_\\d{4}$"), hdf_mode_pct, sens_slope,
    tx_ssp245_mt, tx_ssp585_mt, pr_ssp245_mt, pr_ssp585_mt,
    matches("^pop_2025_[fm]_\\d\\d$"), pop_2025_total, pop_2030_total,
    avg_empl_agri, avg_empl_total, avg_neet, avg_wap_youth, avg_unemployed, avg_wap_total,
    road_density_km_per_km2, road_km_group_major, road_km_group_secondary_tertiary,
    dist_near_mkt_km, urca_mode_class, elec_grid_km, dist_pp_km, dist_solar_km,
    ntl_mean_2024, ghsl_bheight_pos_percent_2018, ghsl_bheight_mean_pos_m_2018, pa_percent
  )
) |> zap_labels() |> zap_formats()


# Row mean / sum over columns picked by a regular expression
rmean <- function(pattern) rowMeans(raw[grepl(pattern, names(raw))], na.rm = TRUE)
rsum  <- function(pattern) rowSums(raw[grepl(pattern, names(raw))], na.rm = TRUE)
yrs   <- function(stem, from, to) paste0("^", stem, "_(", paste(from:to, collapse = "|"), ")$")

# ---- 2. Cell-level indicators -------------------------------------------------
attainable <- rmean("^g_ay_y1140")
has_cocoa  <- raw$spam2020_h_coco >= 1                 # at least 1 ha harvested (MapSPAM)
rain_old   <- rmean(yrs("total", 1981, 2010))
rain_new   <- rmean(yrs("total", 2011, 2024))
urca       <- raw$urca_mode_class

cells <- tibble(
  cell_id = raw$cell_id,
  # weights used when averaging up to districts and regions
  spam_h_coco = raw$spam2020_h_coco, pop_2025 = raw$pop_2025_total,
  empl_total = raw$avg_empl_total, wap_youth = raw$avg_wap_youth,
  lab_force = raw$avg_empl_total + raw$avg_unemployed, wap_total = raw$avg_wap_total,
  # A. cocoa production (MapSPAM production and yield are model estimates, not weighted in any scheme)
  cocoa_share_pct  = raw$area_ha_2023 / raw$are_km2,   # ha per km2 equals percent
  cocoa_ha         = raw$area_ha_2023,
  cocoa_prod_t     = raw$spam2020_p_coco,
  cocoa_yield_kgha = ifelse(has_cocoa, raw$spam2020_y_coco, NA),
  # B. agro-ecological potential (GAEZ index is 0-10000 in the source)
  gaez_si_1140      = rmean("^g_si_y1140") / 100,
  gaez_si_4170      = rmean("^g_si_y4170") / 100,
  gaez_si_change    = gaez_si_4170 - gaez_si_1140,
  attain_yield_kgha = attainable,
  water_deficit_mm  = rmean("^g_wd_y1140"),
  soil_ph = raw$ph_h2o_0_20, soil_soc = raw$soc_gkg_0_20, soil_ecec = raw$ecec_cmolkg_0_20,
  soil_p = raw$p_extractable_ppm_0_20, soil_k = raw$k_extractable_ppm_0_20,
  slope_deg = raw$slope_mean_deg,
  # C. climate
  rain_octmar_mm   = rain_new,
  rain_change_pct  = 100 * (rain_new / rain_old - 1),
  dry_spell_days   = rmean(yrs("dry", 2011, 2024)),
  heat_days        = rmean(yrs("heatdays", 2011, 2023)),
  drought_freq_pct = raw$hdf_mode_pct,
  spi_slope        = raw$sens_slope,
  tmax_chg_245 = raw$tx_ssp245_mt, tmax_chg_585 = raw$tx_ssp585_mt,
  rain_chg_245 = raw$pr_ssp245_mt, rain_chg_585 = raw$pr_ssp585_mt,
  # D. people and labour
  pop_dens        = raw$pop_2025_total / raw$are_km2,
  pop_growth_pct  = 100 * (raw$pop_2030_total / raw$pop_2025_total - 1),
  workage_share   = 100 * rsum("^pop_2025_[fm]_(15|20|25|30|35|40|45|50|55|60)$") / raw$pop_2025_total,
  youth_share     = 100 * rsum("^pop_2025_[fm]_(15|20|25|30)$") / raw$pop_2025_total,
  workage_dens    = rsum("^pop_2025_[fm]_(15|20|25|30|35|40|45|50|55|60)$") / raw$are_km2,
  # ILO labour force = employed + unemployed (2019 ICLS definitions, 2021 census base)
  unemp_rate      = pmin(100, 100 * raw$avg_unemployed / (raw$avg_empl_total + raw$avg_unemployed)),
  lf_part_rate    = pmin(100, 100 * (raw$avg_empl_total + raw$avg_unemployed) / raw$avg_wap_total),
  # ILO layers hold people per 0.005 degree pixel, 100 pixels to a grid cell. Log scale: see indicators.csv
  agri_worker_dens  = log10(100 * raw$avg_empl_agri / raw$are_km2),
  labour_force_dens = log10(100 * (raw$avg_empl_total + raw$avg_unemployed) / raw$are_km2),
  # ILO layers are modelled separately, so a few ratios exceed 100; cap them
  agri_empl_share = pmin(100, 100 * raw$avg_empl_agri / raw$avg_empl_total),
  neet_rate       = pmin(100, 100 * raw$avg_neet / raw$avg_wap_youth),
  # E. connectivity and markets
  road_dens         = raw$road_density_km_per_km2,
  main_road_dens    = (raw$road_km_group_major + raw$road_km_group_secondary_tertiary) / raw$are_km2,
  dist_market_km    = raw$dist_near_mkt_km,
  urban_travel_band = case_when(urca <= 7 ~ 0, urca <= 14 ~ 1, urca <= 21 ~ 2, urca <= 28 ~ 3, urca <= 30 ~ 4),
  # F. energy
  grid_line_dens = raw$elec_grid_km / raw$are_km2,
  dist_plant_km = raw$dist_pp_km, dist_solar_km = raw$dist_solar_km,
  # G. economic activity
  ntl = raw$ntl_mean_2024, builtup_share_pct = raw$ghsl_bheight_pos_percent_2018,
  bheight_m = raw$ghsl_bheight_mean_pos_m_2018,
  # D. environmental safeguards
  pa_share_pct = raw$pa_percent
) |>
  # iSDAsoil has no estimate over Lake Volta; the extraction stored 0 there, so treat it as missing
  mutate(across(starts_with("soil_"), ~ ifelse(soil_ph == 0, NA, .x), .names = "{.col}")) |>
  mutate(across(everything(), ~ ifelse(is.finite(.x), .x, NA)))

missing_cols <- setdiff(c(ind$var_code, ind$weight_col[ind$weight_col != ""]), names(cells))
if (length(missing_cols)) stop("In indicators.csv but not computed: ", paste(missing_cols, collapse = ", "))

# ---- 3. Boundaries -------------------------------------------------------------
adm_dir <- file.path(root, "Rawdata", "gha_admin_boundaries.geojson")
read_adm <- function(level) st_read(file.path(adm_dir, sprintf("gha_admin%d.geojson", level)), quiet = TRUE) |>
  st_make_valid() |> st_transform(utm)
km2 <- function(x) as.numeric(st_area(x)) / 1e6

adm0 <- read_adm(0) |> transmute(admin0Pcod = "GH", admin0Name = "Ghana")
adm1 <- read_adm(1) |> transmute(admin0Pcod = "GH", admin1Pcod = adm1_pcode, admin1Name = adm1_name)
adm2 <- read_adm(2) |> transmute(admin0Pcod = "GH", admin1Pcod = adm1_pcode, admin2Pcod = adm2_pcode,
                                 admin2Name = make.unique(adm2_name, sep = " "))
grid <- st_read(file.path(root, "Temp", "ghana_grid_005deg.shp"), quiet = TRUE) |>
  transmute(cell_id = as.integer(cell_id)) |> st_transform(utm)
grid$cell_km2 <- km2(grid)

# ---- 4. District and region values, from exact cell-district overlaps ----------
pieces <- suppressWarnings(st_intersection(grid, adm2[, c("admin1Pcod", "admin2Pcod")]))
pieces$overlap_km2 <- km2(pieces)
long <- st_drop_geometry(pieces) |>
  mutate(share = overlap_km2 / cell_km2) |>      # share of the cell that lies in the district
  left_join(cells, by = "cell_id")

# Combine cell values into larger units. `df` has one row per cell (or cell piece)
# with `overlap_km2` (area of the piece) and `share` (piece as a share of its cell).
# mean  = area-weighted mean; sum = total, cells split by overlap share;
# wmean = mean weighted by another variable (for example yield weighted by harvested area)
aggregate_to <- function(df, key) {
  rows <- lapply(split(df, df[[key]]), function(g) {
    vals <- vapply(seq_len(nrow(ind)), function(i) {
      x <- g[[ind$var_code[i]]]
      w <- switch(ind$agg[i], mean = g$overlap_km2, sum = g$share, wmean = g$share * g[[ind$weight_col[i]]])
      ok <- !is.na(x) & !is.na(w)
      if (!any(ok) || sum(w[ok]) == 0) return(NA_real_)
      if (ind$agg[i] == "sum") sum(x[ok] * w[ok]) else sum(x[ok] * w[ok]) / sum(w[ok])
    }, numeric(1))
    as.list(setNames(vals, ind$var_code))
  })
  bind_rows(rows, .id = key)
}
val1 <- aggregate_to(long, "admin1Pcod")
val2 <- aggregate_to(long, "admin2Pcod")

# Check: cocoa hectares add up the same at every level (cells inside Ghana only)
tot <- c(region = sum(val1$cocoa_ha), district = sum(val2$cocoa_ha), pieces = sum(long$cocoa_ha * long$share))
stopifnot(max(abs(tot - tot[["pieces"]])) < 1)
message(sprintf("Cocoa area inside Ghana: %.0f ha at region, district and cell-overlap level", tot[["region"]]))

# ---- 4b. Grid shown in the app ---------------------------------------------------
# With CELLS_PER_SIDE = 1 each block is one 0.05 degree cell. District and region values
# above always come from the original cells.
centre <- st_coordinates(st_centroid(st_geometry(st_transform(grid, 4326))))
size   <- 0.05 * CELLS_PER_SIDE
grid$block <- paste(floor(centre[, 1] / size), floor(centre[, 2] / size))

blocks <- grid |> group_by(block) |> summarise(.groups = "drop") |> mutate(unit_id = row_number())
block_values <- cells |>
  left_join(st_drop_geometry(grid), by = "cell_id") |>
  mutate(overlap_km2 = cell_km2, share = 1) |>
  aggregate_to("block")
stopifnot(abs(sum(block_values$cocoa_ha) - sum(cells$cocoa_ha, na.rm = TRUE)) < 1)  # nothing lost in merging

# Each block belongs to the district that contains its centre; blocks centred outside Ghana are dropped
home <- suppressWarnings(st_join(st_centroid(blocks), adm2[, c("admin1Pcod", "admin2Pcod")], join = st_within)) |>
  st_drop_geometry() |> filter(!is.na(admin2Pcod)) |> distinct(unit_id, .keep_all = TRUE)
adm3 <- blocks |> inner_join(select(home, unit_id, admin1Pcod, admin2Pcod), by = "unit_id") |>
  transmute(admin0Pcod = "GH", admin1Pcod, admin2Pcod,
            admin3Pcod = sprintf("GHC%05d", unit_id), admin3Name = paste("Cell", unit_id), block)

# ---- 5. Shapes for the app (simplified, WGS84) ----------------------------------
finish <- function(x, tolerance_m = 0) {
  x$area <- km2(x)
  if (tolerance_m > 0) x <- st_simplify(x, preserveTopology = TRUE, dTolerance = tolerance_m)
  x <- suppressWarnings(st_collection_extract(st_make_valid(x), "POLYGON")) |>
    st_cast("MULTIPOLYGON") |> st_transform(4326)
  st_geometry(x) <- "geometry"
  tibble::as_tibble(x) |> st_as_sf()
}
shapes <- list(
  admin0_Country  = finish(adm0, 300),
  admin1_Region   = finish(adm1, 300),
  admin2_District = finish(adm2, 150),
  admin3_Grid     = finish(select(adm3, -block))
)
validate_geometries(shapes)
saveRDS(shapes, "app-data/shapes.rds", compress = "gzip")

# ---- 6. Metadata workbook --------------------------------------------------------
sheet <- function(shape, values, key) {
  st_drop_geometry(shape) |> mutate(year = NA_real_) |>
    left_join(values, by = key) |>
    mutate(across(all_of(ind$var_code), ~ signif(.x, 5)))
}
cell_values <- adm3 |> st_drop_geometry() |> select(admin3Pcod, block) |>
  left_join(block_values, by = "block") |> select(admin3Pcod, all_of(ind$var_code))

metadata <- ind |> transmute(
  var_code, var_name,
  var_description = paste0(why, " Source: ", source, "."),
  var_order = seq_len(n()), var_units, spatial_level = "admin3_Grid",
  pillar_group, pillar_name, pillar_description = pillar_name,
  fltr_exclude_pti = as.logical(exclude_pti), fltr_exclude_explorer = FALSE,
  fltr_overlay_pti = FALSE, fltr_overlay_explorer = FALSE,
  legend_revert_colours = as.logical(revert)
)

# Default weighting scheme (equal weight per domain; climate sits inside the production domain).
# Users can change any weight in the app.
in_pti <- ind[!as.logical(ind$exclude_pti), ]
weights_table <- tibble(
  var_code = in_pti$var_code,
  `ws1..name` = "Climate-smart cocoa value-chain priority", `ws1..weight` = in_pti$ws1
)

# Data check from the devPTIpack guidance: a weighted indicator with zero variance cannot be z-scored
used <- in_pti$var_code[in_pti$ws1 != 0]
sds <- sapply(list(val1, val2, cell_values), function(v) sapply(v[used], sd, na.rm = TRUE))
if (any(!(sds > 0))) stop("Zero variance at some level: ", paste(used[rowSums(!(sds > 0)) > 0], collapse = ", "))

writexl::write_xlsx(list(
  general         = tibble(country = "Ghana"),
  metadata        = metadata,
  admin1_Region   = sheet(shapes$admin1_Region, val1, "admin1Pcod"),
  admin2_District = sheet(shapes$admin2_District, val2, "admin2Pcod"),
  admin3_Grid     = sheet(shapes$admin3_Grid, cell_values, "admin3Pcod"),
  weights_table   = weights_table
), "app-data/metadata-user.xlsx")

# ---- 7. Validate and compile (writes metadata.xlsx and the download files) -------
compile_pti_data(shp_path = "app-data/shapes.rds",
                 metadata_paths = "app-data/metadata-user.xlsx",
                 output_dir = "app-data")

# ---- 8. Domain profiles for the radar chart -----------------------------------------
# For each place and each domain A-H: the average percentile rank (0-100) of the domain's
# indicators among places at the same map level. Ranks are flipped where a high value is
# unfavourable (revert = TRUE), so a higher score always reads as "more favourable".
dom <- ind[ind$pillar_group <= 8, ]
profile <- function(values, key, shape, name_col) {
  pct <- sapply(seq_len(nrow(dom)), function(i) {
    x <- values[[dom$var_code[i]]]
    p <- 100 * (rank(x, na.last = "keep") - 0.5) / sum(!is.na(x))
    if (as.logical(dom$revert[i])) 100 - p else p
  })
  scores <- sapply(split(seq_len(nrow(dom)), dom$pillar_name), function(j) rowMeans(pct[, j, drop = FALSE], na.rm = TRUE))
  scores[!is.finite(scores)] <- NA
  out <- data.frame(pcode = values[[key]], round(scores, 1), check.names = FALSE)
  merge(data.frame(pcode = shape[[key]], name = shape[[name_col]]), out, by = "pcode")
}
saveRDS(list(
  admin1_Region   = profile(val1, "admin1Pcod", shapes$admin1_Region, "admin1Name"),
  admin2_District = profile(val2, "admin2Pcod", shapes$admin2_District, "admin2Name"),
  admin3_Grid     = profile(cell_values, "admin3Pcod", shapes$admin3_Grid, "admin3Name")
), "app-data/profiles.rds")

# ---- 9. Files offered on the Download tab ---------------------------------------------
# Full-resolution grid (0.05 degree cells) with the dashboard indicators.
dir.create("www/downloads", recursive = TRUE, showWarnings = FALSE)
cell_home <- suppressWarnings(st_join(st_centroid(grid[, "cell_id"]),
                                      adm2[, c("admin1Pcod", "admin2Pcod", "admin2Name")], join = st_within)) |>
  st_drop_geometry() |> distinct(cell_id, .keep_all = TRUE) |>
  left_join(st_drop_geometry(adm1)[, c("admin1Pcod", "admin1Name")], by = "admin1Pcod")
grid_out <- grid |> select(cell_id) |>
  mutate(lon = round(centre[, 1], 3), lat = round(centre[, 2], 3)) |>
  left_join(select(cell_home, cell_id, region = admin1Name, district = admin2Name), by = "cell_id") |>
  left_join(cells |> select(cell_id, all_of(ind$var_code)) |>
              mutate(across(all_of(ind$var_code), ~ signif(.x, 5))), by = "cell_id") |>
  st_transform(4326)
write.csv(st_drop_geometry(grid_out), "www/downloads/ghana_cocoa_grid_005deg.csv", row.names = FALSE, na = "")
unlink("www/downloads/ghana_cocoa_grid_005deg.gpkg")
st_write(grid_out, "www/downloads/ghana_cocoa_grid_005deg.gpkg", quiet = TRUE)
write.csv(transmute(ind, variable = var_code, name = var_name, domain = pillar_name, unit = var_units,
                    period, resolution, note = why, source, url), "www/downloads/indicator_dictionary.csv", row.names = FALSE)
file.copy("app-data/metadata.xlsx", "www/downloads/ghana_cocoa_regions_districts.xlsx", overwrite = TRUE)

message(sprintf("Done: %d regions, %d districts, %d cells, %d indicators.",
                nrow(shapes$admin1_Region), nrow(shapes$admin2_District),
                nrow(shapes$admin3_Grid), nrow(ind)))
