clear all
set more off 
set maxvar 80000

**# Run R scripts for running geoprocesses and extracting variables
global run_r 0 
if $run_r==1 {
	rscript using "${gsdDo}/analytical_grid_01.R" //create analytical grid
	rscript using "${gsdDo}/road_network_02.R" //road length within each cell
	rscript using "${gsdDo}/gaez_suitability_fao_03.R" //FAO cocoa suitability within each cell
	rscript using "${gsdDo}/market_detection_04.R" //markets count within each cell
	rscript using "${gsdDo}/daily_chirps_05.R" //rainfall time series extraction for each cell
	rscript using "${gsdDo}/daily_nasa_temp_06.R" //daily temperature time series within each cell
	rscript using "${gsdDo}/urca_fao_class_07.R" //FAO urban/rural areas within each cell
	rscript using "${gsdDo}/asis_fao_class_08.R" //FAO drought historical recurrence within each cell
	rscript using "${gsdDo}/ghana_energy_infrastructure_09.R" //energy grid and power plant availability
	rscript using "${gsdDo}/labour_stats_ilo_10.R" //labor stats from ILO (https://zenodo.org/records/20309938)
	rscript using "${gsdDo}/spi_trend_11.R" // dry conditions history and trend, for each cell
}

**# Import analytical grid
qui cd "${gsdTemp}"
spshape2dta "${gsdTemp}\ghana_grid_005deg.shp", replace 

*Open analytical grid
use "${gsdTemp}\ghana_grid_005deg.dta", clear 

**# Import and merge further analytical datasets created with Google Earth Engine scripts
local gee_data cocoa_area_ghana_grid          /// cocoa coverage within each cell
               nightlights_ghana_grid_2024     /// nightlights intensity within each cell
               protected_area_ghana_grid       /// protected areas within each cell
               worldpop_agesex_ghana_grid_2025_2030 /// sex and gender and age count by cell
               soil_quality_nutrients_ghana_grid_isda ///soil nutrients average by cell
			   elevation_slope_mean_ghana_grid_copernicus_glo30 ///elevation and slope
			   nex_gddp_cmip6_ghana_grid_median_fixed_cellid ///median climate projections by cell
               ghsl_building_height_ghana_grid_2018 //average building height by cell

foreach g of local gee_data {
    preserve 
    qui import delimited "G:/My Drive/GEE_exports/`g'.csv", clear
    qui save "${gsdTemp}/`g'.dta", replace 
    restore 
    merge 1:1 cell_id using "${gsdTemp}/`g'.dta", nogen keep(3) assert(3)
}

**# Merge data from R scripts
clonevar grid_id = cell_id
merge 1:1 cell_id using "${gsdTemp}\osm_markets_ghana_grid.dta",              nogen keep(3) assert(3)
merge 1:1 cell_id using "${gsdTemp}\gaez_cocoa_grid_cell_extraction.dta",     nogen keep(3) assert(3)
merge 1:1 cell_id using "${gsdTemp}\road_length_ghana_grid_by_cell.dta",      nogen keep(3) assert(3)
merge 1:1 cell_id using "${gsdTemp}\urca_mode_ghana_grid.dta",                nogen keep(3) assert(3)
merge 1:1 cell_id using "${gsdTemp}\asis_hdf_c_s1_al30_mode_ghana_grid.dta",  nogen keep(3) assert(3)
merge 1:1 cell_id using "${gsdTemp}\ghana_energy_infrastructure.dta",  nogen keep(3) assert(3)
qui tostring grid_id, replace
merge 1:1 grid_id using "${gsdTemp}\ghana_grid_005deg_labour_ilo.dta",  nogen keep(3) assert(3) keepusing(avg_*)
qui destring grid_id, replace
merge 1:1 cell_id using "${gsdTemp}\ghana_spi12_mk.dta",  nogen keep(3) assert(3)
merge 1:1 cell_id using "${gsdTemp}\spam2020_ghana_grid.dta",  nogen keep(3) assert(3) //merge data from SPAM (IFPRI) on crops


**# Run historical weather stats within each cell
global run_wxsum 0 
if $run_wxsum==1 {
	*Temperature
	qui import delimited "${gsdTemp}\nasa_power_temp_ghana_grid_daily_wide.csv", clear
	keep cell_id tmean_*
	wxsum tmean_, ini_month(10) fin_month(03) type(temp) heat_threshold(29) gdd_lo(8) gdd_hi(32) keep(cell_id) lr_years(30) shape(wide)
	qui save "${gsdTemp}\temperature_vars.dta", replace 
	
	*Rainfall
	qui use "${gsdTemp}\chirps3_rnl_ghana_grid_daily_wide.dta", clear
	wxsum rf_, ini_month(10) fin_month(03) type(rain) keep(cell_id) lr_years(30) shape(wide)
	qui save "${gsdTemp}\rainfall_vars.dta", replace 
}
merge 1:1 cell_id using "${gsdTemp}\temperature_vars.dta", nogen keep(3) assert(3)
merge 1:1 cell_id using "${gsdTemp}\rainfall_vars.dta", nogen keep(3) assert(3)

*Label variables
lab var pr_ssp245_nt "Precipitation change (%), SSP2-4.5, 2021-2040 vs 1995-2014 baseline, median of 5 CMIP6 models"
lab var pr_ssp245_mt "Precipitation change (%), SSP2-4.5, 2041-2060 vs 1995-2014 baseline, median of 5 CMIP6 models"
lab var pr_ssp585_nt "Precipitation change (%), SSP5-8.5, 2021-2040 vs 1995-2014 baseline, median of 5 CMIP6 models"
lab var pr_ssp585_mt "Precipitation change (%), SSP5-8.5, 2041-2060 vs 1995-2014 baseline, median of 5 CMIP6 models"

lab var tx_ssp245_nt "Mean daily Tmax change (°C), SSP2-4.5, 2021-2040 vs 1995-2014 baseline, median of 5 CMIP6 models"
lab var tx_ssp245_mt "Mean daily Tmax change (°C), SSP2-4.5, 2041-2060 vs 1995-2014 baseline, median of 5 CMIP6 models"
lab var tx_ssp585_nt "Mean daily Tmax change (°C), SSP5-8.5, 2021-2040 vs 1995-2014 baseline, median of 5 CMIP6 models"
lab var tx_ssp585_mt "Mean daily Tmax change (°C), SSP5-8.5, 2041-2060 vs 1995-2014 baseline, median of 5 CMIP6 models"

qui save "${gsdTemp}\assembled_dataset_grid.dta", replace


