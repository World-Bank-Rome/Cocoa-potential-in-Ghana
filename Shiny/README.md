# Ghana Cocoa Potential dashboard

Live at https://eman1991.shinyapps.io/ghana-cocoa-potential/ (public; anyone with the link can open it).

The dashboard reuses the World Bank `devPTIpack` modules (priority index, comparison,
data explorer) inside its own page. That page adds:

- two ready-made schemes in the PTI comparison tab (`ready_made` in `app.R`), with the two maps moving together;
- a domain radar chart (A to D) and a small locator map when you click a place in the two PTI tabs;
- a layer-opacity slider;
- an About & methods tab, with the preset weights and the literature behind them;
- a Download tab with the full-resolution grid;
- layouts for phones and tablets.

## Files

| File | Purpose |
|---|---|
| `indicators.csv` | The 47 indicators in domains A-D: name, domain, unit, aggregation, colour direction, default weight (`ws1`), note and source. Edit this to add, drop or rename indicators. |
| `prep_data.R` | Builds `app-data/` and `www/downloads/` from `Temp/assembled_dataset_grid.dta`, the grid, the OCHA boundaries and the TOPSIS scores. Validates with devPTIpack. |
| `app.R` | The dashboard. |
| `about.md` | Text of the About & methods tab. A locator map and the weights chart are inserted at the `PLACE_MAP` and `WEIGHTS_CHART` markers. |
| `www/app.css`, `www/app.js` | Phone and tablet layout, opacity slider, map-click bridge. |
| `www/logos/` | Logos for the top bar (empty for now; see below). |
| `deploy.R` | Records package versions (`renv.lock`) and publishes to shinyapps.io (account `eman1991`). |
| `app-data/`, `www/downloads/` | Generated. Do not edit by hand. |

## Data and folders

The GitHub repository holds the code only. `app-data/` and `www/downloads/` are left out because they
contain data derived from the ILO gridded labour estimates and other third-party sources. `renv.lock` is
also left out; `deploy.R` writes it.

The scripts expect `Shiny/` to sit next to `Temp/`, `Rawdata/` and `Output/` in the project folder.
`prep_data.R` rebuilds both data folders from there, and the app does not start without them.

## Everyday use

In RStudio, with the project folder as working directory:

```r
source("Shiny/prep_data.R")   # rebuild data after the .dta changes (about 1 minute)
shiny::runApp("Shiny")        # test locally
source("Shiny/deploy.R")      # publish (about 5 minutes); the web address stays the same
```

From a terminal, `Rscript` is not on the PATH on this machine, so use the full path:
`& "C:\Program Files\R\R-4.6.1\bin\Rscript.exe" Shiny\prep_data.R`.

## Adding logos (World Bank, IED, Agora)

Put the image files in `Shiny/www/logos/` (PNG, SVG or JPG). Every image there appears at
the left of the top bar in file-name order, so name them `1_worldbank.png`, `2_ied.png`,
`3_agora.png` to set the order. Then run `deploy.R`. Delete the files to hide them again.

## How values are built

- **Cells.** Values come from the 0.05 degree grid (about 5.5 km).
- **Districts and regions.** These use exact cell-district overlaps:
  - area-weighted means for rates;
  - sums for counts;
  - weighted means where a rate needs them (yield by harvested area, population shares by population).
- **Map levels.** Regions (admin 1) and districts (admin 2) come from OCHA COD 2021, which has no lower level for Ghana, so the grid serves as level 3.
- **Map cells.** The map shows cells merged 2 x 2 into 0.1 degree cells (about 11 km, 1,991 units) because the full 7,850 froze the browser. The Download tab offers the full-resolution grid. To try full resolution on the map, set `CELLS_PER_SIDE <- 1` in `prep_data.R`.
- **Radar scores.** Each domain's score is the average percentile rank (0 to 100) of its indicators among places at the same level. Ranks are flipped where high values are bad (`revert = TRUE` in `indicators.csv`).

## PTI calculation

`app.R` replaces two devPTIpack functions so that indicators are standardized before they are weighted (Finn and Masaki 2020). devPTIpack 0.0.0.9981 does it the other way round, which cancels the size of the weights. The same block keeps the 20 small urban districts that hold no display block, which the package would otherwise leave without a score. Remove the block at the top of `app.R` once the package is fixed.

`pti_page()` in `app.R` replaces `mod_ptipage_newsrv`. In the package, a preset scheme in the workbook (`weights_table`) hides every scheme the user saves, so the map never changes. `pti_page()` calls the same modules but takes the preset out first, loads it into the weights table, and applies the protected-area rule after that table, which would otherwise reset to 0. The lowest threshold is 5 percent, because below that every region is excluded.

## Known limits

- No PDF indicator atlas (needs pandoc, not installed).
- Places with a missing value for a weighted indicator get no score and show in grey ("No data"), as in devPTIpack.
- Places excluded as protected show as green stripes on the PTI map. In the code they carry the score `NaN`, while missing data carry `NA`.
- The package's notice about the country level having no data is hidden on purpose (in `app.css`).
