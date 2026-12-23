## About this dashboard

This dashboard maps where cocoa production potential, labour and value-chain conditions come together in Ghana. It was prepared for the Ghana Agribusiness Growth Program (Pillar 2), under the World Bank's AgriConnect initiative.

**The maps are exploratory.** The weights are a starting point chosen by the author, and no task team or government counterpart has agreed them yet. The priority classes show how the method behaves under a given set of weights. They do not recommend places for investment.

### Using the dashboard

- **Data explorer.** Shows one indicator at a time by region, district or grid cell. It opens on the share of land under cocoa.
- **PTI.** Shows the priority map for the default weights. To try other weights, edit the table and click the green button; the map changes once you save. Keep the name to overwrite the default scheme, or type a new one to add a second scheme. Reset PTI restores the default. The blue dot next to an indicator gives its unit and source.
- **PTI comparison.** Shows two schemes side by side, and moving one map moves the other. *Production focus* gives a weight of 1 to cocoa suitability in 2011-2040 and in 2041-2070, topsoil pH and cocoa area, and -1 to drought frequency. *Processing focus* keeps the labour and value-chain weights of the default scheme. Both keep -1 on the protected-area share. Schemes saved in the PTI tab also appear in the layer list of each map.
- **Map levels.** The layer list at the bottom right switches between regions, districts and grid cells. Ghana's official boundaries (OCHA, 2021) stop at districts, so the grid is the third level.
- **Finding a place.** Hold the pointer over the map to read the name of a place and its region. In the two PTI tabs, a click opens the profile of the place across the four domains, with a small map of where it is in Ghana.
- **Protected areas.** In the two PTI tabs, places with at least 90 percent of their area under protection are left out of the index and shown with green stripes. Untick the box at the bottom of the map to include them, or change the threshold.
- **Background map.** The slider at the bottom makes the colours more or less transparent. The Satellite button switches to imagery from Esri.
- **Download.** Has the full grid (0.05 degree cells), the indicator dictionary and the region and district tables.

### Method

The dashboard uses the World Bank's Project Targeting Index (PTI). It follows the order set out by Finn and Masaki (2020) and the devPTIpack methodology.

1. **Objective.** Find places where production potential, labour and value-chain conditions combine well, given how the climate is expected to change.
2. **Indicators.** All indicators are built on a 0.05 degree grid (about 5.5 km), then summed or averaged to districts and regions by exact area overlap. They fall in four domains: A. cocoa production and climate, B. labour availability, C. value-chain potential and D. environmental safeguards.
3. **Standardization.** Each indicator becomes a z-score: its difference from the average, divided by the standard deviation. This is done separately for regions, districts and grid cells. It comes before the weights, so that no indicator counts for more because of its unit or its spread.
4. **Weighting.** Each z-score is multiplied by its weight, and the results are added up.
5. **Priority classes.** Places are ranked and split into groups of equal size, with the highest index in Priority 1. As in devPTIpack, a place with a missing value for a weighted indicator gets no class and shows in grey as "No data". Indicators with zero weight have no effect on this.

### Interpretation of the weights

A weight is the number of points the index gains when an indicator is one standard deviation above the average place.

Take Techiman Municipal, a district in Bono East Region, in the middle of the country (map below). Its labour force participation is 60.6 percent and the district average is 47.8 percent, a gap of 1.13 standard deviations. With a weight of 2, this adds 2.26 points to its index. With a weight of 1, it would add 1.13.

<!-- PLACE_MAP -->

- **Sign.** A positive weight raises priority where the indicator is high. A negative weight lowers it. Zero leaves the indicator out.
- **Size.** Only relative size matters. With weights of 2 and 1, one standard deviation of the first indicator makes up for two of the second.
- **Total.** Weights do not have to add up to 1 or 100. Multiplying all of them by the same number gives the same map. To read a weight as a percentage, divide it by the sum of all weights without their signs. That sum is 19 in the default scheme, so a weight of 1 is 5 percent of the total, a weight of 2 is 11 percent and each main domain is 32 percent.
- **Index values.** The index has no unit and only serves to rank places. Scores from two schemes cannot be compared, but ranks and classes can.

The weights reflect judgement. The devPTIpack guidance is to try several sets, see how far the top areas move, and settle the weights with task teams and government counterparts. That step has not been taken for cocoa. Land tenure, local feasibility and field knowledge are outside the index and would have to be checked before any decision.

### Default scheme: climate-smart cocoa value-chain priority

The three main domains carry the same total weight (6 each). They do not have the same influence on the ranking, because some indicators move together and others offset each other. At present most of the difference between places comes from labour and value-chain conditions.

<!-- WEIGHTS_CHART -->

- **Cocoa production and climate.** Current suitability (FAO GAEZ, 2011-2040), its projected change to 2041-2070, topsoil pH, drought frequency, and projected rainfall change and warming (SSP5-8.5, 2041-2060). Climate is in this domain because a place keeps its potential only if cocoa stays viable there (Läderach et al. 2013; Schroth et al. 2016).
- **Labour availability.** Labour force participation and agricultural workers per square kilometre, from the ILO gridded data (weight 2 each), and the working-age and youth shares of the population (weight 1 each). Participation shows whether people work or look for work. The number of agricultural workers shows how many people cocoa farms could hire from; it is on a log scale because a few very dense places would otherwise dominate. The total labour force is available but not weighted, since it moves almost in step with the number of agricultural workers.
- **Value-chain potential.** Cocoa area (the supply of beans), main road density, distance to market, power-line density, distance to a power plant and night-time lights. Firms cluster where market access and infrastructure are good (World Bank 2009), and power shortages cut industrial output (Allcott, Collard-Wexler and O'Connell 2016).
- **Environmental safeguards.** Places with at least 90 percent of their area under protection are left out by default. Below that threshold, the protected-area share has a weight of -1, so partly protected places rank lower. On the grid map the rule applies to the 0.1 degree blocks; few districts and regions reach the threshold.

### Domain profile (radar chart)

For each domain, the score is the average percentile rank (0 to 100) of its indicators among places at the same map level. Ranks are flipped where a high value is unfavourable, such as drought frequency or distance to market, so a higher score is always more favourable. A score of 50 is the median place. The profile does not depend on the weights.

### Data limitations

To keep the map fast, the grid level shows 0.1 degree blocks (about 11 km). The Download tab has the full grid.

- **Cocoa area** comes from a satellite model (Forest Data Partnership) and is about 2.5 times FAO's harvested area. Use it to compare places.
- **Cocoa production and yield** are MapSPAM 2020 model estimates. They are shown for reference and carry no weight until observed production data are available.
- **Labour market indicators** come from gridded data shared by the ILO for this work, downscaled from the 2021 census to about 0.5 km with remote sensing and a random forest model (Jin et al. 2026). The model is less precise for agricultural employment than for other categories.
- **Climate projections, suitability and temperature** are coarser than a grid cell, so neighbouring cells share values.
- **Markets and roads** come from OpenStreetMap, which is less complete in rural areas. **Night-time lights** are a proxy for economic activity and say little about how reliable the power supply is.
- **Missing values.** Five indicators have gaps on the grid map (1,991 blocks). Modelled cocoa yield has no value in 880 blocks, because it is shown only where MapSPAM reports at least 1 hectare of cocoa harvested. Drought frequency has none in 71, because the FAO index covers cropland only. Population growth and the working-age and youth shares have none in 6. A weight on cocoa yield therefore turns much of the north grey. Cocoa production has a value everywhere, close to zero where there is almost no cocoa, and can be weighted without this effect.
- **The rainfall trend** covers 1981 to 2011.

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
