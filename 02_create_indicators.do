use "${gsdTemp}\assembled_dataset_grid.dta", clear

qui grmap, activate
local my_label : variable label mean_mo_total_2023
qui grmap  mean_mo_total_2023, title("`my_label'", size(*0.45)) subtitle("Source ESA",size(*0.6)) fcolor(BuYlRd) legstyle(3) cln(4) legtitle(Variable) legenda(on) legend(ring(1) position(2))