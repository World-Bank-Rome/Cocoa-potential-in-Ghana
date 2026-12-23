## About this dashboard

This dashboard ranks places in Ghana by their potential to support a competitive, climate-resilient cocoa value chain: areas where cocoa has good agro-ecological prospects and where labour, infrastructure and markets favour processing and integration into value chains. It supports the Ghana Agribusiness Growth Program (Pillar 2) under the World Bank's AgriConnect initiative.

### How to use it

- **Data explorer tab.** One indicator at a time, by region, district or grid cell. The app opens here, on the share of land under cocoa.
- **PTI tab.** The priority map. The default scheme is loaded in the weights table. Change any weight and click the green button to redraw the map; the map does not change until you save. Keep the name to modify the default scheme, or type a new name to add a second scheme next to it. Reset PTI brings the default back. A positive weight means higher values raise priority; a negative weight means they lower it. The blue dot next to an indicator name shows its unit, source and why it matters, and the line above the table shows how the total weight is split across the four domains (see What the weights mean). Use the layer list at the bottom right of the map to switch between regions (admin 1), districts (admin 2) and grid cells (level 3). Ghana's official boundary set (OCHA, 2021) stops at districts, so the grid serves as the third level.
- **PTI comparison tab.** Two schemes side by side; moving one map moves the other. It opens on two ready-made schemes. *Production focus* gives a weight of 1 to cocoa suitability in 2011-2040 and in 2041-2070, topsoil pH and cocoa area, and -1 to drought frequency. *Processing focus* keeps the labour and value-chain weights of the default scheme. Both keep the -1 on protected-area share. The default scheme and any scheme you save in the PTI tab are in the layer list of each map.
- **Click any region, district or cell** to see its profile across the four domains as a radar chart.
- **Layer transparency and satellite view.** Use the slider at the bottom of the map to see the base map through the colours, and the Satellite button at the top left of the map to switch to satellite imagery (Esri World Imagery).
- **Protected areas.** In the two PTI tabs, the box next to the opacity slider excludes from the index every place whose protected-area share reaches the threshold (90 percent by default). Excluded places are not ranked, show as green stripes and do not enter the averages used to standardize the indicators. Untick the box or change the threshold to see the effect.
- **Download tab.** The full-resolution grid (0.05 degree cells), the indicator dictionary and the region and district tables.

### How the priority index works

The index is the World Bank's Project Targeting Index (PTI), built in the order set out by Finn and Masaki (2020) and in the devPTIpack methodology.

1. **Objective.** Find places where cocoa production potential, labour and value-chain conditions combine well, taking into account how the climate is expected to change.
2. **Indicators.** All indicators are built on a 0.05 degree grid (about 5.5 km) and summed or averaged directly from the grid to each district and region, by exact area overlap. They are grouped in four domains: A. cocoa production and climate, B. labour availability, C. value-chain potential and D. safeguards.
3. **Standardization.** Each indicator is converted to a z-score, its difference from the mean divided by the standard deviation, computed separately among the places at each map level. This comes first, so that no indicator counts for more because of its unit or its spread.
4. **Weighting.** Each z-score is multiplied by its weight and the results are added up. The sign of a weight sets the direction of an indicator and its size sets how much it counts: a weight of 2 counts twice as much as a weight of 1.
5. **Priority classes.** Places are ranked and split into equal-sized groups. The highest index is Priority 1. Following the devPTIpack guidance, a place with a missing value for a weighted indicator gets no priority and shows in grey as "No data". An indicator with zero weight never turns a place grey.

### What the weights mean

A weight says how many points the index gains when an indicator is one standard deviation above the average place. In Techiman Municipal, for example, labour force participation is 60.6 percent against a district average of 47.8 percent, which is 1.13 standard deviations above it. With a weight of 2 this adds 2.26 points to the index; with a weight of 1 it would add 1.13.

- **The sign is the direction.** A positive weight raises priority where the indicator is high, a negative weight lowers it, and zero leaves the indicator out.
- **The size is relative.** With weights of 2 and 1, one standard deviation of the first indicator makes up for two of the second. Raising one weight makes every other indicator count for less.
- **Weights do not have to add up to 1 or 100.** Multiplying all of them by the same number gives the same ranking and the same map. To read a weight as a percentage, divide it by the sum of all weights without their signs. That sum is 19 in the default scheme, so a weight of 1 is 5 percent of the total, a weight of 2 is 11 percent and each main domain is 32 percent.
- **The index has no unit.** It is only used to rank places, so a score from one scheme cannot be compared with a score from another.

Weights are a judgement, not a measurement. The devPTIpack guidance is to agree them by experimenting in the dashboard, testing how far the top areas move under other reasonable weights, and settling them with task teams and government counterparts. The index is a first screen: land tenure, local feasibility and field knowledge still decide where an investment can work.

### The default scheme: climate-smart cocoa value-chain priority

The chart below shows the exact weights. Each of the three main domains carries the same total weight (6). Equal totals do not mean equal influence on the ranking, because some indicators move together and others offset each other: at present most of the difference between places comes from labour and value-chain conditions.

<!-- WEIGHTS_CHART -->

- **Cocoa production and climate.** Current suitability (FAO GAEZ, 2011-2040), the projected change in suitability to 2041-2070, topsoil pH, drought frequency, projected rainfall change and projected warming (SSP5-8.5, 2041-2060). Climate enters here because a place only has lasting potential if cocoa stays viable there (Läderach et al. 2013; Schroth et al. 2016).
- **Labour availability.** Labour force participation and the number of agricultural workers per square kilometre, both from the ILO gridded data (weight 2 each), with the working-age and youth shares of the population (weight 1 each). Participation shows whether people work or look for work; the number of agricultural workers shows how large the pool is that cocoa farms can hire from. That number is on a log scale, because a few very dense places would otherwise dominate the z-scores. The size of the total labour force is available but not weighted, since it moves almost in step with the number of agricultural workers.
- **Value-chain potential.** Mapped cocoa area (the supply catchment), main road density, distance to market, power-line density, distance to a power plant and night-time lights. Firms cluster where market access and infrastructure are good (World Bank 2009), and power shortages cut industrial output (Allcott, Collard-Wexler and O'Connell 2016).
- **Safeguards.** Places with at least 90 percent of their area in protected areas are excluded from the index by default (see How to use it). Below that threshold, protected-area share carries a weight of -1, so partly protected places rank lower. At the grid level the rule applies to the 0.1 degree display blocks; districts and regions rarely reach the threshold.

### The domain profile (radar chart)

For each domain, the score is the average percentile rank (0 to 100) of that domain's indicators among places at the same map level. Ranks are flipped where a high value is unfavourable (for example drought frequency or distance to market), so a higher score always reads as more favourable. A score of 50 is the median place. The profile describes a place; it does not depend on the weights.

### Data and how to read it with care

To keep the map fast, the grid level shows 0.1 degree blocks (about 11 km); the Download tab has the full-resolution grid.

- **Cocoa area** comes from a satellite model (Forest Data Partnership) and is about 2.5 times FAO's harvested area. Use it to compare places.
- **Cocoa production and yield** are MapSPAM 2020 model estimates, shown for reference and not weighted until observed production data are available.
- **Labour market indicators** come from gridded data shared by the ILO for this work, downscaled from the 2021 census to about 0.5 km with remote sensing and a random forest model (Jin et al. 2026). The model is less precise for agricultural employment than for other categories.
- **Climate projections, suitability and temperature** are coarser than a grid cell, so neighbouring cells share values.
- **Markets and roads** come from OpenStreetMap, which is less complete in rural areas. **Night-time lights** proxy economic activity, not reliable power supply.
- **Missing values.** Five of the indicators have gaps on the grid map (1,991 cells). Modelled cocoa yield has no value in 880 cells, because it is only shown where MapSPAM reports at least 1 hectare of cocoa harvested. Drought frequency has none in 71 cells, because the FAO index covers cropland only. Population growth and the working-age and youth shares have none in 6 cells. Giving weight to cocoa yield therefore turns much of the north grey; cocoa production has a value in every cell, close to zero where there is almost no cocoa, and can be weighted without this effect.
- **The rainfall trend** currently covers 1981 to 2011.

### Sources

**Data.** FAO GAEZ v4; Forest Data Partnership cocoa model 2025a; MapSPAM 2020 (IFPRI); iSDAsoil; Copernicus DEM; CHIRPS v3; NASA POWER; FAO ASIS; NASA NEX-GDDP-CMIP6; WorldPop; ILO gridded labour market data (Working Paper 165); OpenStreetMap; FAO Urban-Rural Catchment Areas; GridFinder; VIIRS night lights; GHSL; World Database on Protected Areas; OCHA administrative boundaries (2021).

**References.**

- Allcott, H., Collard-Wexler, A., O'Connell, S. D. (2016). How do electricity shortages affect industry? Evidence from India. *American Economic Review* 106(3), 587-624.
- Finn, A., Masaki, T. (2020). Subnational targeting of project sites using Project Targeting Index (PTI). Poverty and Equity Notes 33. World Bank.
- Jin, Y., Charpe, M., Mei, Y., Li, Z. (2026). Gridded-labour market data in Ghana using remote sensing and random forest. ILO Working Paper 165. Geneva: ILO. https://doi.org/10.54394/00033744
- Läderach, P., Martinez-Valle, A., Schroth, G., Castro, N. (2013). Predicting the future climatic suitability for cocoa farming of the world's leading producer countries, Ghana and Côte d'Ivoire. *Climatic Change* 119, 841-854.
- Schroth, G., Läderach, P., Martinez-Valle, A. I., Bunn, C., Jassogne, L. (2016). Vulnerability to climate change of cocoa in West Africa: patterns, opportunities and limits to adaptation. *Science of the Total Environment* 556, 231-241.
- World Bank (2009). *World Development Report 2009: Reshaping Economic Geography*. Washington, DC.

Built with the World Bank [devPTIpack](https://worldbank.github.io/devPTIpack/) package; method described at [worldbank.github.io/devPTIpack/articles/methodology](https://worldbank.github.io/devPTIpack/articles/methodology.html). Data version: December 2026.
