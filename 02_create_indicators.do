use "${gsdTemp}\assembled_dataset_grid.dta", clear

qui grmap, activate
qui grmap  g_sc_c1_sh_y1140_mi_r45, title("Land cover with cereals", size(*0.8)) subtitle("Source ESA",size(*0.6)) fcolor(BuYlRd) legstyle(3) cln(4) legtitle(Variable) legenda(on) legend(ring(1) position(2))