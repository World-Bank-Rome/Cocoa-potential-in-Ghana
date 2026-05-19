# ============================================================
# Filter and Download Relevant FAO GAEZ Cocoa Layers
# Input  : gaez_cocoa_candidates_fast.csv
# Output : selected GeoTIFFs + clean manifest for grid extraction
# ============================================================

packages <- c("dplyr", "readr", "stringr", "curl", "purrr", "tibble")
to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install)
invisible(lapply(packages, library, character.only = TRUE))

options(timeout = 7200)

# ── 1. Paths ─────────────────────────────────────────────────
base_dir <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"

candidate_csv <- file.path(base_dir, "gaez_cocoa_candidates_fast.csv")

download_dir <- file.path(base_dir, "gaez_cocoa_tifs_selected")
dir.create(download_dir, showWarnings = FALSE, recursive = TRUE)

selected_csv <- file.path(base_dir, "gaez_cocoa_selected_layers.csv")
manifest_csv <- file.path(base_dir, "gaez_cocoa_selected_manifest.csv")


# ── 2. Read candidate table ──────────────────────────────────
cand <- readr::read_csv(candidate_csv, show_col_types = FALSE)

needed_cols <- c(
  "name", "variable", "year", "model", "rcp", "crop",
  "water_supply", "input_level", "c02_fertilization",
  "units", "download_url"
)

missing_cols <- setdiff(needed_cols, names(cand))
if (length(missing_cols) > 0) {
  stop("Candidate CSV is missing columns: ", paste(missing_cols, collapse = ", "))
}


# ── 3. Define the core GAEZ cocoa layers to keep ──────────────
# These are the most relevant layers for cocoa suitability/productivity.
# All are rainfed, high-input, without CO2 fertilization.

core_layer_names <- c(
  "sxHr0_coc",   # suitability index, all land
  "siHr0_coc",   # suitability class, all land
  "yxHr0_coc",   # attainable yield, best suitability class
  "ylHr0_coc",   # output density
  "sx1Hr0_coc",  # share VS+S
  "sx2Hr0_coc",  # share VS+S+MS
  "sx3Hr0_coc",  # share VS+S+MS+mS
  "wdlHr0_coc",  # water deficit / net irrigation requirement, total grid cell
  "etlHr0_coc"   # actual crop evapotranspiration, average grid cell
)

# Choose scenarios.
# For a compact workflow:
# - 2011-2040 = near-term / current-ish GAEZ climate window
# - 2041-2070 = mid-century projection
# - RCP4.5 and RCP8.5 give moderate and high-emissions contrast
# - MIROC and NorESM are available for all RCPs in your output
keep_years  <- c("2011-2040", "2041-2070")
keep_rcps   <- c("RCP4.5", "RCP8.5")
keep_models <- c("MIROC-ESM-CHEM", "NorESM1-M")

selected <- cand |>
  dplyr::filter(
    name %in% core_layer_names,
    crop == "Cocoa",
    water_supply == "Rainfed",
    input_level == "High",
    c02_fertilization == "Without CO2 Fertilization",
    year %in% keep_years,
    rcp %in% keep_rcps,
    model %in% keep_models,
    !is.na(download_url),
    download_url != ""
  ) |>
  dplyr::distinct(download_url, .keep_all = TRUE) |>
  dplyr::arrange(year, rcp, model, name)

message("Selected layers: ", nrow(selected))

if (nrow(selected) == 0) {
  stop("No layers selected. Check the candidate CSV and filters.")
}

readr::write_csv(selected, selected_csv)


# ── 4. Build clean variable names ─────────────────────────────
safe_name <- function(x) {
  x |>
    stringr::str_to_lower() |>
    stringr::str_replace_all("[^a-z0-9]+", "_") |>
    stringr::str_replace_all("_+", "_") |>
    stringr::str_replace_all("^_|_$", "")
}

selected <- selected |>
  dplyr::mutate(
    scenario = paste0(
      "y", stringr::str_replace_all(year, "-", "_"),
      "_", safe_name(model),
      "_", safe_name(rcp)
    ),
    
    base_var = dplyr::case_when(
      name == "sxHr0_coc"  ~ "gaez_coc_suitability_index_all_land",
      name == "siHr0_coc"  ~ "gaez_coc_suitability_class_all_land",
      name == "yxHr0_coc"  ~ "gaez_coc_attainable_yield_best_class",
      name == "ylHr0_coc"  ~ "gaez_coc_output_density",
      name == "sx1Hr0_coc" ~ "gaez_coc_share_vs_s",
      name == "sx2Hr0_coc" ~ "gaez_coc_share_vs_s_ms",
      name == "sx3Hr0_coc" ~ "gaez_coc_share_vs_s_ms_ms",
      name == "wdlHr0_coc" ~ "gaez_coc_water_deficit_total_cell",
      name == "etlHr0_coc" ~ "gaez_coc_actual_et_total_cell",
      TRUE ~ paste0("gaez_coc_", safe_name(name))
    ),
    
    var_name = paste(base_var, scenario, sep = "__"),
    
    type = dplyr::case_when(
      name == "siHr0_coc" ~ "categorical",
      TRUE ~ "continuous"
    ),
    
    local_tif = file.path(download_dir, paste0(var_name, ".tif"))
  )


# ── 5. Download GeoTIFFs ──────────────────────────────────────
for (i in seq_len(nrow(selected))) {
  url_i <- selected$download_url[i]
  out_i <- selected$local_tif[i]
  
  if (!file.exists(out_i)) {
    message("Downloading ", i, "/", nrow(selected), ": ", basename(out_i))
    curl::curl_download(
      url = url_i,
      destfile = out_i,
      quiet = FALSE,
      mode = "wb"
    )
  } else {
    message("Already exists: ", basename(out_i))
  }
}


# ── 6. Write extraction manifest ──────────────────────────────
manifest <- selected |>
  dplyr::select(
    var_name,
    type,
    path_or_url = local_tif,
    name,
    variable,
    year,
    model,
    rcp,
    water_supply,
    input_level,
    c02_fertilization,
    units,
    download_url
  )

readr::write_csv(manifest, manifest_csv)

message("Done.")
message("Selected layer table saved to: ", selected_csv)
message("Extraction manifest saved to: ", manifest_csv)
message("GeoTIFFs saved to: ", download_dir)