# ============================================================
# SPI-12 + Mann-Kendall Trend Analysis — Ghana Grid
#
# Input  : monthly CSVs in chirps3_rnl_monthly_grid_extracts/
#          (cell_id + rf_YYYYMMDD columns, one file per calendar month)
#
# Pipeline
#   1. Stream monthly CSVs → daily sum → monthly rainfall total per cell
#   2. Compute SPI-12 via gamma fit (SPEI package) on all cells at once
#   3. Annual mean SPI-12 = average of 12 monthly SPI-12 values per year
#   4. Mann-Kendall + Sen's slope on annual SPI-12 series per cell
#
# Output : one row per cell_id
#   spi12_YYYY   annual mean SPI-12 for each year
#   mk_tau       Mann-Kendall rank correlation with time
#   mk_z         standardised Z statistic
#   mk_pvalue    two-sided p-value
#   mk_sig05     1 if trend significant at 5%, else 0
#   mk_sig10     1 if trend significant at 10%, else 0
#   sens_slope   Sen's slope (SPI-12 units per year)
#   trend_dir    "worsening" | "improving" | "none" (human-readable)
#
# Files: .csv (no labels) and .dta (Stata 14, full variable labels)
# ============================================================


# ── 0. Packages ──────────────────────────────────────────────
packages <- c("data.table", "stringr", "SPEI", "haven")

to_install <- packages[!packages %in% rownames(installed.packages())]
if (length(to_install) > 0) install.packages(to_install, quiet = TRUE)
invisible(lapply(packages, library, character.only = TRUE))


# ── 1. Paths ─────────────────────────────────────────────────
base_dir    <- "C:/Users/emanu/Documents/ghana_cocoa_potential/Temp"
monthly_dir <- file.path(base_dir, "chirps3_rnl_monthly_grid_extracts")

out_csv <- file.path(base_dir, "ghana_spi12_mk.csv")
out_dta <- file.path(base_dir, "ghana_spi12_mk.dta")


# ── 2. Parameters ────────────────────────────────────────────
SPI_SCALE   <- 12L          # 12-month accumulation window
SIG_LEVEL   <- 0.05         # primary significance threshold for summary
# Gamma distribution fitted via unbiased probability weighted moments (default).
# Change to distribution = "log-Logistic" for SPEI if needed.


# ── 3. Read monthly CSVs → monthly rainfall totals ───────────
# Each file: cell_id  rf_YYYYMMDD … rf_YYYYMMDD
# We row-sum all daily rf_ columns → monthly total per cell.
# Memory-efficient: one file at a time, keep only three columns.

csv_files <- sort(list.files(monthly_dir, pattern = "\\.csv$", full.names = TRUE))
if (length(csv_files) == 0) stop("No CSV files found in: ", monthly_dir)

message("Reading ", length(csv_files), " monthly CSV files…")

monthly_list <- vector("list", length(csv_files))

for (i in seq_along(csv_files)) {
  f  <- csv_files[i]
  ym <- stringr::str_extract(basename(f), "[0-9]{4}_[0-9]{2}")
  if (is.na(ym)) { warning("Cannot parse YYYY_MM from: ", basename(f)); next }
  
  yr  <- as.integer(substr(ym, 1, 4))
  mon <- as.integer(substr(ym, 6, 7))
  
  dt      <- data.table::fread(f, showProgress = FALSE)
  rf_cols <- grep("^rf_[0-9]{8}$", names(dt), value = TRUE)
  if (length(rf_cols) == 0) { warning("No rf_ columns in ", basename(f)); next }
  
  monthly_list[[i]] <- data.table::data.table(
    cell_id    = dt$cell_id,
    year       = yr,
    month      = mon,
    monthly_rf = rowSums(dt[, rf_cols, with = FALSE], na.rm = TRUE)
  )
  
  if (i %% 120 == 0)
    message("  … ", i, " / ", length(csv_files), " files read")
}

monthly_dt <- data.table::rbindlist(monthly_list[lengths(monthly_list) > 0])
rm(monthly_list); gc()
data.table::setorder(monthly_dt, cell_id, year, month)

n_cells  <- data.table::uniqueN(monthly_dt$cell_id)
n_months <- data.table::uniqueN(monthly_dt[, paste(year, month)])
message("Monthly totals: ", n_cells, " cells × ", n_months, " months")


# ── 4. Build month-ordered RF matrix (months × cells) ────────
# SPEI::spi() processes all columns (cells) simultaneously — one call.

# Assign a strict chronological index to every year-month combination
time_lut <- data.table::CJ(
  year  = sort(unique(monthly_dt$year)),
  month = 1:12
)[order(year, month), time_idx := .I][]

monthly_dt <- time_lut[monthly_dt, on = .(year, month)]

wide <- data.table::dcast(
  monthly_dt, time_idx + year + month ~ cell_id,
  value.var = "monthly_rf", fill = NA_real_
)
data.table::setorder(wide, time_idx)

time_meta <- wide[, .(time_idx, year, month)]
cell_cols <- setdiff(names(wide), c("time_idx", "year", "month"))  # character cell IDs

rf_mat <- as.matrix(wide[, cell_cols, with = FALSE])   # n_months × n_cells

# Build a ts object so SPEI knows the calendar start
start_yr  <- time_meta$year[1]
start_mon <- time_meta$month[1]
rf_ts     <- ts(rf_mat, start = c(start_yr, start_mon), frequency = 12)

message("RF matrix: ", nrow(rf_mat), " months × ", ncol(rf_mat), " cells — ready for SPI-12")


# ── 5. SPI-12 via SPEI package ───────────────────────────────
# spi(data, scale=12):
#   For each calendar month j and each cell, takes the 12-month rolling sum
#   ending at j, fits a 2-parameter Gamma via unbiased PWM, maps to SPI.
#   Returns fitted: same dims as input, NAs for first (scale-1) months.

message("Computing SPI-12 for all cells (single vectorised call)…")
spi12_obj <- SPEI::spi(rf_ts, scale = SPI_SCALE, na.rm = TRUE)

# Extract fitted values; coerce ts → plain matrix
spi12_mat <- as.matrix(spi12_obj$fitted)   # n_months × n_cells
colnames(spi12_mat) <- cell_cols
message("SPI-12 computed.")


# ── 6. Annual mean SPI-12 per cell per year ──────────────────
# Attach year labels and melt → average within year (ignoring NAs from
# the 11-month burn-in at the start of the record).

spi12_dt        <- data.table::as.data.table(spi12_mat)
spi12_dt$year   <- time_meta$year
spi12_dt$month  <- time_meta$month

spi12_long <- data.table::melt(
  spi12_dt,
  id.vars       = c("year", "month"),
  variable.name = "cell_id",
  value.name    = "spi12",
  variable.factor = FALSE
)
spi12_long[, cell_id := as.integer(cell_id)]

# Years with at least 6 valid monthly SPI-12 values get an annual mean;
# years where all 12 months are NA (burn-in) yield NA automatically.
annual_spi12 <- spi12_long[
  ,
  .(spi12_annual = if (sum(!is.na(spi12)) >= 6L) mean(spi12, na.rm = TRUE) else NA_real_),
  by = .(cell_id, year)
]
data.table::setorder(annual_spi12, cell_id, year)

years_vec <- sort(unique(annual_spi12$year))
message("Annual SPI-12: ", length(years_vec), " years (",
        min(years_vec), "–", max(years_vec), ")")


# ── 7. Mann-Kendall + Sen's slope (inline, no extra package) ─
#
# Inline implementation avoids the overhead of calling mk.test()
# once per cell.  With ties correction and continuity adjustment.
#
# Returns: mk_tau, mk_z, mk_pvalue, mk_sig05, mk_sig10, sens_slope, trend_dir

mann_kendall_sens <- function(x) {
  x   <- x[!is.na(x)]
  n   <- length(x)
  na_row <- list(mk_tau=NA_real_, mk_z=NA_real_, mk_pvalue=NA_real_,
                 mk_sig05=NA_integer_, mk_sig10=NA_integer_,
                 sens_slope=NA_real_, trend_dir=NA_character_)
  if (n < 4L) return(na_row)
  
  # S statistic (number of concordant minus discordant pairs)
  idx <- combn(n, 2L)           # 2 × choose(n,2)
  diffs  <- x[idx[2L, ]] - x[idx[1L, ]]
  S      <- sum(sign(diffs))
  
  # Variance with ties correction
  tbl    <- table(x)
  t_ties <- as.integer(tbl)
  tie_adj <- sum(t_ties * (t_ties - 1L) * (2L * t_ties + 5L))
  varS   <- (n * (n - 1L) * (2L * n + 5L) - tie_adj) / 18
  
  # Continuity-corrected Z
  z <- if (S > 0L) (S - 1L) / sqrt(varS) else
    if (S < 0L) (S + 1L) / sqrt(varS) else 0
  pvalue <- 2 * pnorm(-abs(z))
  tau    <- S / (n * (n - 1L) / 2L)
  
  # Sen's slope: median of all pairwise slopes
  # reuse idx from combn above; step = difference in time position
  steps  <- idx[2L, ] - idx[1L, ]
  slopes <- diffs / steps
  sens   <- median(slopes)
  
  # Trend direction label (uses primary threshold)
  dir <- if (pvalue >= 0.10) "none" else if (tau < 0) "worsening" else "improving"
  
  list(mk_tau     = tau,
       mk_z       = z,
       mk_pvalue  = pvalue,
       mk_sig05   = as.integer(pvalue < 0.05),
       mk_sig10   = as.integer(pvalue < 0.10),
       sens_slope = sens,
       trend_dir  = dir)
}

message("Running Mann-Kendall + Sen's slope per cell…")

# Pivot annual SPI-12 to matrix: rows = years, cols = cells
annual_wide <- data.table::dcast(
  annual_spi12, year ~ cell_id, value.var = "spi12_annual"
)
data.table::setorder(annual_wide, year)

mk_cell_ids <- setdiff(names(annual_wide), "year")
mk_mat      <- as.matrix(annual_wide[, mk_cell_ids, with = FALSE])

# apply() over columns — fast for ~4,000 cells × ~44 years
mk_raw <- apply(mk_mat, 2L, mann_kendall_sens)

mk_dt <- data.table::data.table(
  cell_id    = as.integer(mk_cell_ids),
  mk_tau     = vapply(mk_raw, `[[`, numeric(1),  "mk_tau"),
  mk_z       = vapply(mk_raw, `[[`, numeric(1),  "mk_z"),
  mk_pvalue  = vapply(mk_raw, `[[`, numeric(1),  "mk_pvalue"),
  mk_sig05   = vapply(mk_raw, `[[`, integer(1),  "mk_sig05"),
  mk_sig10   = vapply(mk_raw, `[[`, integer(1),  "mk_sig10"),
  sens_slope = vapply(mk_raw, `[[`, numeric(1),  "sens_slope"),
  trend_dir  = vapply(mk_raw, `[[`, character(1),"trend_dir")
)
message("Mann-Kendall done.")


# ── 8. Pivot annual SPI-12 to wide (one col per year) ────────
annual_wide_out <- data.table::dcast(
  annual_spi12, cell_id ~ year, value.var = "spi12_annual"
)
spi_col_old <- as.character(years_vec)
spi_col_new <- paste0("spi12_", years_vec)
data.table::setnames(annual_wide_out, spi_col_old, spi_col_new)


# ── 9. Merge everything into final wide table ─────────────────
final_dt <- mk_dt[annual_wide_out, on = "cell_id"]
data.table::setcolorder(
  final_dt,
  c("cell_id", spi_col_new,
    "mk_tau", "mk_z", "mk_pvalue", "mk_sig05", "mk_sig10",
    "sens_slope", "trend_dir")
)
data.table::setorder(final_dt, cell_id)


# ── 10. Stata variable labels ─────────────────────────────────
# haven::labelled() attaches a label attribute; write_dta() writes it
# as a Stata variable label.  trend_dir is stored as Stata value-labelled
# string via factor → labelled integer.

lbl <- function(x, lab) haven::labelled(x, label = lab)

final_dt[, cell_id := lbl(cell_id,
                          "Grid cell ID (0.05 deg / ~5 km Ghana reference grid)")]

for (yr in years_vec) {
  col <- paste0("spi12_", yr)
  final_dt[[col]] <- lbl(final_dt[[col]],
                         paste0("Annual mean SPI-12 ", yr,
                                " (avg of up to 12 monthly SPI-12 values; gamma fit, 12-month window)"))
}

final_dt[, mk_tau := lbl(mk_tau,
                         "Mann-Kendall tau: normalised rank correlation of annual SPI-12 with time [-1,1]")]
final_dt[, mk_z := lbl(mk_z,
                       "Mann-Kendall Z statistic (continuity-corrected standard normal)")]
final_dt[, mk_pvalue := lbl(mk_pvalue,
                            "Mann-Kendall two-sided p-value (H0: no monotonic trend in annual SPI-12)")]
final_dt[, mk_sig05 := lbl(mk_sig05,
                           "Trend significant at 5% level (1=yes, 0=no)")]
final_dt[, mk_sig10 := lbl(mk_sig10,
                           "Trend significant at 10% level (1=yes, 0=no)")]
final_dt[, sens_slope := lbl(sens_slope,
                             "Sen's slope: median pairwise SPI-12 change per year (trend magnitude)")]

# Encode trend_dir as a Stata value-labelled integer
dir_map   <- c("worsening" = 1L, "improving" = 2L, "none" = 0L)
dir_int   <- dir_map[final_dt$trend_dir]
dir_int[is.na(final_dt$trend_dir)] <- NA_integer_
final_dt[, trend_dir := haven::labelled(
  dir_int,
  labels = c("no significant trend" = 0L,
             "worsening (drier)"    = 1L,
             "improving (wetter)"   = 2L),
  label  = "MK trend direction at 10% level: worsening=drier SPI-12 over time"
)]


# ── 11. Write outputs ─────────────────────────────────────────

# CSV: strip haven_labelled wrappers so fwrite works cleanly
csv_dt <- data.table::copy(final_dt)
for (col in names(csv_dt)) {
  v <- csv_dt[[col]]
  if (inherits(v, "haven_labelled"))
    data.table::set(csv_dt, j = col, value = unclass(v))
}
# trend_dir back to character for CSV
data.table::set(csv_dt, j = "trend_dir",
                value = names(dir_map)[match(csv_dt$trend_dir, dir_map)])
data.table::fwrite(csv_dt, out_csv)
message("CSV saved : ", out_csv)

# DTA: write with full labels (Stata 14 = dta version 118)
haven::write_dta(final_dt, out_dta, version = 14)
message("DTA saved : ", out_dta)


# ── 12. Summary ───────────────────────────────────────────────
n_sig05      <- sum(final_dt$mk_sig05 == 1L, na.rm = TRUE)
n_worsening  <- sum(unclass(final_dt$trend_dir) == 1L, na.rm = TRUE)
n_improving  <- sum(unclass(final_dt$trend_dir) == 2L, na.rm = TRUE)
med_slope    <- round(median(final_dt$sens_slope, na.rm = TRUE), 4)

message("\n════════════════════════════════════════════════════")
message("Grid cells analysed   : ", nrow(final_dt))
message("SPI-12 years          : ", min(years_vec), "–", max(years_vec),
        " (", length(years_vec), " years)")
message("Significant trends (p<0.05): ", n_sig05, " cells (",
        round(100 * n_sig05 / nrow(final_dt), 1), "%)")
message("  Worsening (drier)   : ", n_worsening, " cells")
message("  Improving (wetter)  : ", n_improving, " cells")
message("Median Sen's slope    : ", med_slope, " SPI units/year")
message("Output CSV            : ", out_csv)
message("Output DTA            : ", out_dta)
message("════════════════════════════════════════════════════\n")