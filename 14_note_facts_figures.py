"""
Descriptive facts and maps for the cocoa technical note.

Reads selected columns of Temp/assembled_dataset_grid.dta and the stored
TOPSIS scores, assigns each grid cell to a region and district (centroid in
polygon), prints the facts quoted in the note to Output/note_facts.csv and
draws the note's five figures to Output/figures/.

The grid is a regular 0.05 degree lattice, so cells are drawn as a raster
with matplotlib; admin boundaries are read from the OCHA COD GeoJSON files.
Needs: pandas, numpy, matplotlib.
"""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.patheffects as pe
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from matplotlib.colors import BoundaryNorm, ListedColormap, LogNorm
from matplotlib.path import Path as MplPath

ROOT = Path(__file__).resolve().parent.parent
DTA = ROOT / "Temp" / "assembled_dataset_grid.dta"
TOPSIS = ROOT / "Output" / "topsis_outputs" / "ghana_cocoa_value_chain_topsis_map_ready.dta"
ADMIN = ROOT / "Rawdata" / "gha_admin_boundaries.geojson"
FIG = ROOT / "Output" / "figures"
FACTS = ROOT / "Output" / "note_facts.csv"
STEP = 0.05

plt.rcParams.update({"font.family": "DejaVu Sans", "font.size": 8})
SEQ, DIV, WARM, GREY = "viridis", "BrBG", "YlOrRd", "#d9d9d9"


# ---------------------------------------------------------------- data
def load():
    names = list(pd.read_stata(DTA, iterator=True).variable_labels())
    want = ["cell_id", "lon", "lat", "is_ntrr", "are_km2", "area_ha_2020", "area_ha_2023",
            "spam2020_h_coco", "spam2020_p_coco", "spam2020_y_coco", "ph_h2o_0_20", "soc_gkg_0_20",
            "elev_mean_m", "hdf_mode_pct", "sens_slope", "trend_dir", "mk_sig10",
            "pop_2025_total", "avg_empl_agri", "avg_empl_total", "avg_unemployed", "avg_wap_total",
            "avg_neet", "avg_wap_youth", "road_density_km_per_km2",
            "road_km_group_major", "mkt_cnt_mktplace", "dist_near_mkt_km", "urca_mode_class",
            "elec_grid_km", "dist_pp_km", "dist_solar_km", "ntl_mean_2024", "pa_share"]
    want += [v for v in names if v.startswith(("g_si_", "g_ay_y1140", "tx_ssp", "pr_ssp"))]
    want += [v for v in names if v.startswith(("total_", "heatdays_")) and v[-4:].isdigit()]
    want += [v for v in names if v.startswith("pop_2025_") and v[-2:] in ("15", "20", "25", "30", "35", "40", "45", "50", "55", "60")]
    d = pd.read_stata(DTA, columns=want, convert_categoricals=False)
    t = pd.read_stata(TOPSIS, columns=["cell_id", "eligible", "prod_score", "vc_score", "labor_score",
                                       "cocoa_vc_exp_score", "priority_class", "vc_exp_typology",
                                       "highpot_lowenergy", "cocoa_s23"], convert_categoricals=False)
    d = d.merge(t, on="cell_id", how="left", validate="1:1")
    d["interior"] = d.is_ntrr == "T"
    d["cocoa_share"] = d.area_ha_2023 / (d.are_km2 * 100)
    d["gsi_1140"] = d.filter(regex=r"^g_si_y1140").mean(axis=1) / 10000
    d["gsi_4170"] = d.filter(regex=r"^g_si_y4170").mean(axis=1) / 10000
    d["ay_1140"] = d.filter(regex=r"^g_ay_y1140").mean(axis=1)
    d["popdens"] = d.pop_2025_total / d.are_km2
    d["popdens_map"] = d.popdens.clip(lower=5)  # log scale cannot show zero
    # Labour: WorldPop working-age (15-64) density; ILO rates under 2019 ICLS definitions
    d["wap1564"] = d.filter(regex=r"^pop_2025_[fm]_(15|20|25|30|35|40|45|50|55|60)$").sum(axis=1)
    d["wapdens_map"] = (d.wap1564 / d.are_km2).clip(lower=3)
    d["labforce"] = d.avg_empl_total + d.avg_unemployed
    d["lfpr"] = (100 * d.labforce / d.avg_wap_total).clip(upper=100)
    d["urate"] = (100 * d.avg_unemployed / d.labforce).clip(upper=100)
    d["neet_rate"] = (100 * d.avg_neet / d.avg_wap_youth).clip(upper=100)
    return d


def polygons(level):
    feats = json.load(open(ADMIN / f"gha_admin{level}.geojson", encoding="utf8"))["features"]
    out = []
    for f in feats:
        g = f["geometry"]
        rings = [g["coordinates"][0]] if g["type"] == "Polygon" else [p[0] for p in g["coordinates"]]
        out.append((f["properties"].get(f"adm{level}_name"), [np.array(r) for r in rings]))
    return out


def assign(d, polys, col):
    pts = d[["lon", "lat"]].to_numpy()
    d[col] = None
    for name, rings in polys:
        for r in rings:
            inside = MplPath(r).contains_points(pts)
            d.loc[inside, col] = name
    return d


# ---------------------------------------------------------------- facts
def wmean(x, w):
    ok = x.notna() & w.notna()
    return float(np.average(x[ok], weights=w[ok]))


def facts(d):
    i = d[d.interior]
    w = i.area_ha_2023
    years = lambda pre, a, b: [f"{pre}{y}" for y in range(a, b + 1) if f"{pre}{y}" in i]
    rain_old, rain_new = i[years("total_", 1981, 2010)].mean(axis=1), i[years("total_", 2011, 2024)].mean(axis=1)
    heat_old, heat_new = i[years("heatdays_", 1981, 2010)].mean(axis=1), i[years("heatdays_", 2011, 2023)].mean(axis=1)
    reg = i.groupby("region").agg(fdp=("area_ha_2023", "sum"), spam=("spam2020_p_coco", "sum"))
    reg = (reg / reg.sum()).sort_values("fdp", ascending=False)
    e = i[i.eligible == 1]
    top = e[e.priority_class == 5]
    urban_1h = i.urca_mode_class.between(1, 14)
    f = {
        "cells_total": len(d), "cells_interior": int(d.interior.sum()),
        "grid_km2_interior": i.are_km2.sum(), "mean_cell_km2": d.are_km2.mean(),
        "regions": d.region.nunique(), "districts": d.district.nunique(),
        "fdp_ha_2020": i.area_ha_2020.sum(), "fdp_ha_2023": w.sum(),
        "cells_cocoa_share_ge10": int((i.cocoa_share >= 0.10).sum()),
        "spam_harv_ha": i.spam2020_h_coco.sum(), "spam_prod_t": i.spam2020_p_coco.sum(),
        "spam_yield_kgha": 1000 * i.spam2020_p_coco.sum() / i.spam2020_h_coco.sum(),
        "corr_fdp_spam_cells": i[["area_ha_2023", "spam2020_h_coco"]].corr().iloc[0, 1],
        "top3_regions_fdp": "; ".join(f"{k} {v:.0%}" for k, v in reg.fdp.head(3).items()),
        "top3_regions_spam_prod": "; ".join(f"{k} {v:.0%}" for k, v in reg.spam.sort_values(ascending=False).head(3).items()),
        "gsi1140_cocoa_w": wmean(i.gsi_1140, w), "gsi4170_cocoa_w": wmean(i.gsi_4170, w),
        "attainable_kgha_cocoa_w": wmean(i.ay_1140, w),
        "spam_yield_over_attainable": (1000 * i.spam2020_p_coco.sum() / i.spam2020_h_coco.sum()) / wmean(i.ay_1140, i.spam2020_h_coco),
        "ph_topsoil_cocoa_w": wmean(i.ph_h2o_0_20, w), "share_cocoa_ph_lt55": w[i.ph_h2o_0_20 < 5.5].sum() / w.sum(),
        "elev_cocoa_w": wmean(i.elev_mean_m, w),
        "rain_octmar_8110_cocoa_w": wmean(rain_old, w), "rain_octmar_1124_cocoa_w": wmean(rain_new, w),
        "heatdays_octmar_8110_cocoa_w": wmean(heat_old, w), "heatdays_octmar_1123_cocoa_w": wmean(heat_new, w),
        "share_cocoa_hdf_ge10": w[i.hdf_mode_pct >= 10].sum() / w.sum(),
        "share_cocoa_hdf_ge15": w[i.hdf_mode_pct >= 15].sum() / w.sum(),
        "share_cocoa_spi_wetter_8111": w[i.trend_dir == 2].sum() / w.sum(),
        "share_cocoa_spi_drier_8111": w[i.trend_dir == 1].sum() / w.sum(),
        "tx245_mt_cocoa_w": wmean(i.tx_ssp245_mt, w), "tx585_mt_cocoa_w": wmean(i.tx_ssp585_mt, w),
        "pr245_mt_cocoa_w": wmean(i.pr_ssp245_mt, w), "pr585_mt_cocoa_w": wmean(i.pr_ssp585_mt, w),
        "pr245_mt_national": i.pr_ssp245_mt.mean(), "pr585_mt_national": i.pr_ssp585_mt.mean(),
        "popdens_cocoa_w": wmean(i.popdens, w), "popdens_national": i.pop_2025_total.sum() / i.are_km2.sum(),
        "agri_empl_share_cocoa_w": wmean(i.avg_empl_agri / i.avg_empl_total, w),
        "agri_empl_share_noncocoa": (i.avg_empl_agri / i.avg_empl_total)[i.cocoa_share < 0.01].mean(),
        "wapdens_cocoa_w": wmean(i.wap1564 / i.are_km2, w), "wapdens_national": i.wap1564.sum() / i.are_km2.sum(),
        "lfpr_cocoa_w": wmean(i.lfpr, w), "lfpr_national": 100 * i.labforce.sum() / i.avg_wap_total.sum(),
        "urate_cocoa_w": wmean(i.urate, w), "urate_national": 100 * i.avg_unemployed.sum() / i.labforce.sum(),
        "neet_cocoa_w": wmean(i.neet_rate, w), "neet_national": 100 * i.avg_neet.sum() / i.avg_wap_youth.sum(),
        "ilo_missing_interior_cells": int(i.avg_empl_total.isna().sum()),
        "share_cocoa_urca_lt1h": w[urban_1h].sum() / w.sum(),
        "dist_market_cocoa_w_km": wmean(i.dist_near_mkt_km, w),
        "cells_with_marketplace": int((i.mkt_cnt_mktplace > 0).sum()),
        "share_cocoa_no_gridline": w[i.elec_grid_km == 0].sum() / w.sum(),
        "dist_pp_cocoa_w_km": wmean(i.dist_pp_km, w), "dist_solar_cocoa_w_km": wmean(i.dist_solar_km, w),
        "ntl_cocoa_w": wmean(i.ntl_mean_2024, w), "ntl_median_national": i.ntl_mean_2024.median(),
        "share_cocoa_in_pa": (w * i.pa_share).sum() / w.sum(), "pa_km2": (i.pa_share * i.are_km2).sum(),
        "eligible_cells": int((d.eligible == 1).sum()),
        "corr_prod_vc_eligible": e[["prod_score", "vc_score"]].corr().iloc[0, 1],
        "typology_counts": d.vc_exp_typology.value_counts().sort_index().to_dict(),
        "highpot_lowenergy_cells": int(d.highpot_lowenergy.sum()),
        "top_quintile_cells": len(top),
        "top_quintile_regions": "; ".join(f"{k} {v:.0%}" for k, v in top.region.value_counts(normalize=True).head(4).items()),
        "top_quintile_share_cocoa_ge10": float((top.cocoa_share >= 0.10).mean()),
    }
    pd.Series(f).to_csv(FACTS, header=["value"])
    return f


# ---------------------------------------------------------------- maps
def raster(d, col):
    ix = np.round((d.lon - d.lon.min()) / STEP).astype(int)
    iy = np.round((d.lat - d.lat.min()) / STEP).astype(int)
    a = np.full((iy.max() + 1, ix.max() + 1), np.nan)
    a[iy, ix] = d[col]
    x0, y0 = d.lon.min() - STEP / 2, d.lat.min() - STEP / 2
    return a, [x0, x0 + a.shape[1] * STEP, y0, y0 + a.shape[0] * STEP]


def outline(ax, polys, lw=0.4, color="#4d4d4d"):
    for _, rings in polys:
        for r in rings:
            ax.plot(r[:, 0], r[:, 1], color=color, lw=lw)


def scale_north(ax, x=0.2, y=4.8, km=100, north=(1.05, 10.5), size=0.5):
    """Scale bar of `km` at latitude y, and a north arrow; the defaults fall outside Ghana's borders."""
    halo = [pe.withStroke(linewidth=2.5, foreground="white")]
    w = km / (111.32 * np.cos(np.radians(y)))
    ax.plot([x, x + w], [y, y], color="#111111", lw=1.6, solid_capstyle="butt", path_effects=halo, zorder=9)
    ax.text(x + w / 2, y + 0.24 * size, f"{km} km", ha="center", va="bottom", fontsize=6.5, path_effects=halo, zorder=9)
    ax.annotate("N", xy=(north[0], north[1] + size), xytext=north, ha="center", va="top", fontsize=7.5,
                fontweight="bold", arrowprops=dict(arrowstyle="-|>", color="#111111", lw=1), path_effects=halo, zorder=9)


def panel(ax, d, col, title, cmap, label, norm=None, vmin=None, vmax=None, regions=None, mask=None):
    a, ext = raster(d.assign(_v=d[col].where(mask) if mask is not None else d[col]), "_v")
    ax.set_facecolor("white")
    if mask is not None:  # grey background for masked-out cells
        b, _ = raster(d.assign(_b=1.0), "_b")
        ax.imshow(b, origin="lower", extent=ext, cmap=ListedColormap([GREY]), interpolation="nearest")
    im = ax.imshow(a, origin="lower", extent=ext, cmap=cmap, norm=norm, vmin=None if norm else vmin,
                   vmax=None if norm else vmax, interpolation="nearest")
    if regions:
        outline(ax, regions)
    scale_north(ax)
    ax.set_title(title, fontsize=8.5, loc="left", fontweight="bold")
    ax.set_xticks([]), ax.set_yticks([])
    for s in ax.spines.values():
        s.set_visible(False)
    cb = plt.colorbar(im, ax=ax, orientation="horizontal", fraction=0.045, pad=0.02, aspect=30)
    cb.set_label(label, fontsize=7)
    cb.ax.tick_params(labelsize=6.5)
    return im


def grid4(d, regions, specs, path):
    fig, axes = plt.subplots(1, len(specs), figsize=(2.7 * len(specs), 4.1))
    for ax, s in zip(axes, specs):
        panel(ax, d, regions=regions, **s)
    fig.tight_layout(w_pad=0.6)
    fig.savefig(path, dpi=220, bbox_inches="tight")
    plt.close(fig)


def figures(d, regions, districts):
    FIG.mkdir(parents=True, exist_ok=True)

    # Figure 1: grid nested in regions and districts, with a zoom on the cocoa belt
    fig, (a1, a2) = plt.subplots(1, 2, figsize=(9, 4.8), gridspec_kw={"width_ratios": [1, 1.25]})
    outline(a1, districts, lw=0.15, color="#9e9e9e")
    outline(a1, regions, lw=0.6, color="#1f1f1f")
    box = (-2.3, -1.3, 6.4, 7.2)  # lon0, lon1, lat0, lat1 (Ashanti/Western North/Ahafo border)
    a1.add_patch(plt.Rectangle((box[0], box[2]), box[1] - box[0], box[3] - box[2], fill=False, ec="#c0392b", lw=1.2))
    a1.set_title("(a) 16 regions and 260 districts", fontsize=8.5, loc="left", fontweight="bold")
    z = d[d.lon.between(box[0], box[1]) & d.lat.between(box[2], box[3])]
    a, ext = raster(z, "cocoa_share")
    im = a2.imshow(a, origin="lower", extent=ext, cmap=SEQ, vmin=0, vmax=0.6, interpolation="nearest")
    for x in np.arange(ext[0], ext[1] + 1e-9, STEP):
        a2.axvline(x, color="white", lw=0.35)
    for y in np.arange(ext[2], ext[3] + 1e-9, STEP):
        a2.axhline(y, color="white", lw=0.35)
    outline(a2, districts, lw=0.9, color="#f39c12")
    outline(a2, regions, lw=1.8, color="#1f1f1f")
    a2.set_xlim(box[0], box[1]), a2.set_ylim(box[2], box[3])
    scale_north(a1)
    a2.add_patch(plt.Rectangle((-1.54, 6.42), 0.22, 0.07, color="white", zorder=8))  # the zoom has no empty corner
    a2.add_patch(plt.Rectangle((-1.39, 7.02), 0.06, 0.14, color="white", zorder=8))
    scale_north(a2, x=-1.52, y=6.44, km=20, north=(-1.36, 7.06), size=0.08)
    a2.set_title("(b) Zoom: 0.05 degree cells, district (orange) and region (black) lines",
                 fontsize=8.5, loc="left", fontweight="bold")
    cb = plt.colorbar(im, ax=a2, orientation="horizontal", fraction=0.045, pad=0.03, aspect=35)
    cb.set_label("Cocoa share of cell, 2023 (FDP, p >= 0.90)", fontsize=7)
    for ax in (a1, a2):
        ax.set_aspect("equal"), ax.set_xticks([]), ax.set_yticks([])
        for s in ax.spines.values():
            s.set_visible(False)
    fig.tight_layout()
    fig.savefig(FIG / "fig1_grid_nesting.png", dpi=220, bbox_inches="tight")
    plt.close(fig)

    i = d[d.interior | d.region.notna()]
    grid4(i, regions, [
        dict(col="cocoa_share", title="(a) Cocoa footprint, 2023", cmap=SEQ, vmin=0, vmax=0.6,
             label="Share of cell (FDP, p >= 0.90)"),
        dict(col="spam2020_y_coco", title="(b) Cocoa yield, 2020 (modelled)", cmap=SEQ, vmin=200, vmax=900,
             label="kg/ha (MapSPAM model estimate; grey: cocoa < 1% of cell)", mask=i.spam2020_h_coco >= i.are_km2),
        dict(col="gsi_1140", title="(c) GAEZ suitability, 2011-40", cmap=SEQ, vmin=0, vmax=1,
             label="Index 0-1 (ensemble mean)"),
        dict(col="ph_h2o_0_20", title="(d) Topsoil pH, 0-20 cm", cmap=SEQ, vmin=4.5, vmax=7.5,
             label="pH in water (iSDAsoil)"),
    ], FIG / "fig2_production_agroecology.png")

    grid4(i, regions, [
        dict(col="hdf_mode_pct", title="(a) Drought recurrence, 1984-2024", cmap=WARM, vmin=0, vmax=20,
             label="% of seasons (FAO ASIS)"),
        dict(col="sens_slope", title="(b) SPI-12 trend, 1981-2011", cmap=DIV, vmin=-0.06, vmax=0.06,
             label="SPI per year (Sen's slope; >0 wetter)"),
        dict(col="tx_ssp585_mt", title="(c) Tmax change, 2041-60, SSP5-8.5", cmap=WARM, vmin=1.2, vmax=2.0,
             label="deg C vs 1995-2014"),
        dict(col="pr_ssp585_mt", title="(d) Rainfall change, 2041-60, SSP5-8.5", cmap=DIV, vmin=-15, vmax=15,
             label="% vs 1995-2014"),
    ], FIG / "fig3_climate.png")

    grid4(i, regions, [
        dict(col="road_density_km_per_km2", title="(a) Road density, all classes", cmap=SEQ, vmin=0, vmax=1.5,
             label="km per km2 (OSM, May 2026)"),
        dict(col="dist_near_mkt_km", title="(b) Distance to nearest OSM market", cmap=SEQ + "_r", vmin=0, vmax=40,
             label="km (OSM)"),
        dict(col="elec_grid_km", title="(c) Electricity lines in cell", cmap=SEQ, vmin=0, vmax=30,
             label="km (GridFinder/OSM)"),
        dict(col="ntl_mean_2024", title="(d) Night-time lights, 2024", cmap=SEQ, norm=LogNorm(0.3, 20),
             label="nW/cm2/sr (VIIRS, log)"),
    ], FIG / "fig4_people_connectivity_energy.png")

    grid4(i, regions, [
        dict(col="wapdens_map", title="(a) Working-age population, 2025", cmap=SEQ, norm=LogNorm(3, 1500),
             label="people aged 15-64 per km2 (WorldPop, log)"),
        dict(col="lfpr", title="(b) Labour force participation", cmap=SEQ, vmin=15, vmax=65,
             label="% of people aged 15+ (ILO, 2021 census base)"),
        dict(col="urate", title="(c) Unemployment rate", cmap=WARM, vmin=0, vmax=12,
             label="% of labour force (ILO, 2021 census base)"),
        dict(col="neet_rate", title="(d) Youth not in work or school", cmap=WARM, vmin=15, vmax=65,
             label="% of people aged 15-24 (ILO, NEET)"),
    ], FIG / "fig6_labour.png")

    fig, axes = plt.subplots(1, 2, figsize=(8, 4.6))
    panel(axes[0], i, "cocoa_vc_exp_score", "(a) Balanced priority score", "viridis",
          "TOPSIS score (0.5 land potential + 0.5 value chain)", vmin=0.1, vmax=0.6,
          regions=regions, mask=i.eligible == 1)
    cols = ["#1a9850", "#91cf60", "#4575b4", "#fee08b"]
    typ = i.vc_exp_typology.where(i.vc_exp_typology <= 4)
    a, ext = raster(i.assign(_t=typ), "_t")
    b, _ = raster(i.assign(_b=1.0), "_b")
    ax = axes[1]
    ax.imshow(b, origin="lower", extent=ext, cmap=ListedColormap([GREY]), interpolation="nearest")
    ax.imshow(a, origin="lower", extent=ext, cmap=ListedColormap(cols), norm=BoundaryNorm([0.5, 1.5, 2.5, 3.5, 4.5], 4),
              interpolation="nearest")
    outline(ax, regions)
    ax.set_title("(b) Policy typology", fontsize=8.5, loc="left", fontweight="bold")
    ax.set_xticks([]), ax.set_yticks([])
    for s in ax.spines.values():
        s.set_visible(False)
    names = ["High land-potential and value-chain scores", "Land potential, weak value chain",
             "Value-chain readiness, weaker land potential", "Lower priority", "Excluded (protected or unsuitable)"]
    handles = [plt.Rectangle((0, 0), 1, 1, color=c) for c in cols + [GREY]]
    ax.legend(handles, names, loc="upper center", bbox_to_anchor=(0.5, -0.02), fontsize=6.5, frameon=False, ncol=1)
    fig.tight_layout()
    fig.savefig(FIG / "fig5_topsis.png", dpi=220, bbox_inches="tight")
    plt.close(fig)


def main():
    d = load()
    regions, districts = polygons(1), polygons(2)
    d = assign(d, regions, "region")
    d = assign(d, districts, "district")
    f = facts(d)
    for k, v in f.items():
        print(f"{k}: {v:.3f}" if isinstance(v, float) else f"{k}: {v}")
    assert f["cells_total"] == 8070 and f["regions"] == 16, "unexpected grid or region count"
    figures(d, regions, districts)
    print(f"Figures in {FIG}")


if __name__ == "__main__":
    main()
