**# Open analytical dataset
use "${gsdTemp}\assembled_dataset_grid.dta", clear

**# Import analytical grid
qui cd "${gsdTemp}"
spshape2dta "${gsdTemp}\ghana_grid_005deg.shp", replace 

qui grmap, activate
local my_label : variable label ghsl_bheight_max_m_2018
qui grmap  ghsl_bheight_max_m_2018, title("`my_label'", size(*0.45)) subtitle("Source ESA",size(*0.6)) fcolor(BuYlRd) legstyle(3) cln(4) legtitle(Variable) legenda(on) legend(ring(1) position(2))