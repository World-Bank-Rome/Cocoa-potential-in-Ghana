# Ghana Cocoa Potential dashboard.
# Reuses the World Bank devPTIpack modules (priority index, data explorer)
# inside our own page, which adds: domain radar on click, layer transparency,
# an About & methods tab and a Download tab. Data come from prep_data.R.

library(shiny)
library(sf)
library(plotly)
library(ggplot2)
library(devPTIpack)   # remotes::install_github("worldbank/devPTIpack")

options("golem.app.prod" = TRUE)
sf_use_s2(FALSE)      # planar point-in-polygon on the simplified shapes

# Finn and Masaki (2020): standardize each indicator first, then weight, then sum.
# devPTIpack 0.0.0.9981 weights first and standardizes after, which cancels the size of
# the weights and keeps only their sign. Weight the z-scores instead; the package's own
# standardization step then passes them through. Drop this once the package is fixed.
local({
  ns <- asNamespace("devPTIpack")
  standardize <- ns$get_scores_data
  weight_scores <- function(wt_list, vars_dta_list, indicators_list) {
    z <- standardize(list(x = vars_dta_list))$x
    lapply(wt_list, function(ws) {
      if (any(ws$weight != 0, na.rm = TRUE)) ws <- ws[!is.na(ws$weight) & ws$weight != 0, ]
      lapply(z, function(d) {
        d <- dplyr::inner_join(d, ws, by = "var_code")
        d$value <- d$value * dplyr::coalesce(d$weight, 0)
        dplyr::select(d, -dplyr::contains("weight"))
      })
    })
  }
  assignInNamespace("get_weighted_data", weight_scores, ns = "devPTIpack")
  assignInNamespace("get_scores_data", identity, ns = "devPTIpack")

  # The package also drops districts that hold no grid block (20 small urban ones, such as
  # Kumasi and Tema), because its table of parent codes keeps complete rows only. Keep them all.
  assignInNamespace("get_mt", function(country_shapes) {
    codes <- lapply(country_shapes, function(s) dplyr::select(sf::st_drop_geometry(s), dplyr::matches("admin\\dPcod")))
    Reduce(function(x, y) dplyr::full_join(x, y, by = names(x)), unname(codes))
  }, ns = "devPTIpack")
})

app_name <- "Ghana Cocoa Potential"
shp_dta  <- readRDS("app-data/shapes.rds")
inp_dta  <- fct_template_reader("app-data/metadata.xlsx")
profiles <- readRDS("app-data/profiles.rds")
ind      <- read.csv("indicators.csv", stringsAsFactors = FALSE)
levels   <- c(Region = "admin1_Region", District = "admin2_District", Grid = "admin3_Grid")
level_word <- c(admin1_Region = "regions", admin2_District = "districts", admin3_Grid = "grid cells")

# Logos: every image in www/logos is shown in the top bar (none for now).
logos <- list.files("www/logos", pattern = "\\.(png|svg|jpe?g)$", ignore.case = TRUE)
brand <- div(class = "app-brand",
             lapply(logos, function(f) tags$img(src = file.path("logos", f), alt = "", class = "app-logo")),
             span(app_name))

# ---- About & methods: markdown text with the preset-weights chart inserted --------------
about_parts <- strsplit(paste(readLines("about.md", encoding = "UTF-8"), collapse = "\n"),
                        "<!-- WEIGHTS_CHART -->", fixed = TRUE)[[1]]

weights_long <- local({
  w <- ind[!as.logical(ind$exclude_pti) & ind$ws1 != 0, ]
  schemes <- c(ws1 = "Climate-smart cocoa value-chain priority")
  out <- do.call(rbind, lapply(names(schemes), function(s)
    data.frame(indicator = w$var_name, domain = w$pillar_name, scheme = schemes[[s]], weight = w[[s]])))
  out$indicator <- factor(out$indicator, levels = rev(unique(w$var_name)))
  out$scheme <- factor(out$scheme, levels = schemes)
  out
})

# ---- Download tab --------------------------------------------------------------------------
downloads <- data.frame(
  file = c("ghana_cocoa_grid_005deg.csv", "ghana_cocoa_grid_005deg.gpkg",
           "ghana_cocoa_regions_districts.xlsx", "indicator_dictionary.csv"),
  what = c(paste0("Grid dataset, one row per 0.05 degree cell (about 5.5 km): cell id, centre coordinates, region, district and all ", nrow(ind), " indicators."),
           "The same grid with cell polygons, for QGIS or ArcGIS (GeoPackage, WGS84).",
           "Region, district and display-grid values, indicator metadata and the preset weights (the workbook the dashboard reads).",
           "Indicator dictionary: name, domain, unit, note and source."))
downloads$size <- sprintf("%.1f MB", file.size(file.path("www/downloads", downloads$file)) / 1e6)

# ---- Page ------------------------------------------------------------------------------------
map_tabs <- c("PTI", "Data explorer")

ui <- navbarPage(
  title = brand, windowTitle = app_name, id = "tabpan", selected = "PTI", collapsible = TRUE,
  header = tagList(
    golem_add_external_resources(),
    tags$head(tags$link(rel = "stylesheet", href = "app.css"), tags$script(src = "app.js")),
    div(id = "opacity-ctrl", title = "Colour layer opacity",
        tags$label(`for` = "layer-opacity", "Layer opacity"),
        tags$input(id = "layer-opacity", type = "range", min = 10, max = 100, value = 85, step = 5,
                   `aria-label` = "Colour layer opacity, percent"),
        span(id = "layer-opacity-val", "85%"),
        span(id = "pa-ctrl", title = "Places whose protected-area share reaches the threshold get no priority",
             tags$input(id = "pa_excl", type = "checkbox", checked = NA),
             tags$label(`for` = "pa_excl", "Exclude protected areas from"),
             tags$input(id = "pa_thr", type = "number", value = 90, min = 0, max = 100, step = 5,
                        `aria-label` = "Protected-area share threshold, percent"),
             span("% of area"))),
    div(id = "click-hint", "Tip: click a place on the map to see its profile across the four domains.")
  ),
  tabPanel("PTI", cicerone::use_cicerone(),
           fluidRow(mod_ptipage_twocol_ui("pagepti", wt_dwnld_options = c("data", "weights", "shapes"),
                                          map_dwnld_options = "shapes", map_height = "calc(100vh - 52px)",
                                          show_waiter = TRUE, dt_style = "zoom:1; height: calc(95vh - 250px);"))),
  tabPanel("Data explorer", mod_dta_explorer2_ui("explorer_page", multi_choice = FALSE,
                                                 height = "calc(100vh - 52px)")),
  tabPanel("About & methods",
           div(class = "doc-page",
               HTML(markdown(about_parts[1])),
               plotOutput("weights_plot", height = "480px"),
               p(class = "fig-note", "Weights in the default scheme. Green raises priority, red lowers it. Indicators with zero weight are not shown but can be added in the PTI tab."),
               HTML(markdown(about_parts[2])))),
  tabPanel("Download",
           div(class = "doc-page",
               h2("Download the data"),
               p("Files are refreshed each time the dashboard data are rebuilt. Values are those used in the dashboard; see About & methods for definitions and caveats."),
               tags$table(class = "table dl-table",
                          tags$thead(tags$tr(tags$th("File"), tags$th("Contents"), tags$th("Size"))),
                          tags$tbody(lapply(seq_len(nrow(downloads)), function(i) tags$tr(
                            tags$td(tags$a(href = file.path("downloads", downloads$file[i]), download = NA,
                                           downloads$file[i])),
                            tags$td(downloads$what[i]), tags$td(downloads$size[i]))))),
               p("The priority scores for a scheme you build can be downloaded from the PTI tab (links above the indicator list).")))
)

# ---- Server ---------------------------------------------------------------------------------
server <- function(input, output, session) {
  active_tab <- reactive(input$tabpan)
  shapes_path <- normalizePath("app-data/shapes.rds")

  # Protected-area exclusion: places whose protected share reaches the threshold get all
  # indicator values set to NA, so devPTIpack leaves them out of the z-scores and gives them no priority.
  pti_dta <- reactive({
    thr <- suppressWarnings(as.numeric(input$pa_thr))
    if (!isTRUE(input$pa_excl) || is.na(thr)) return(inp_dta)
    x <- inp_dta
    for (lv in unname(levels)) {
      drop <- !is.na(x[[lv]]$pa_share_pct) & x[[lv]]$pa_share_pct >= thr
      x[[lv]][drop, intersect(ind$var_code, names(x[[lv]]))] <- NA
    }
    x
  }) |> debounce(800)

  plt_dta <- mod_ptipage_newsrv("pagepti", inp_dta = pti_dta, shp_dta = reactive(shp_dta),
                                show_waiter = TRUE, shapes_path = shapes_path, mtdtpdf_path = NULL,
                                active_tab = active_tab, target_tabs = "PTI")
  mod_dta_explorer2_server("explorer_page", shp_dta = reactive(shp_dta), input_dta = reactive(inp_dta),
                           active_tab = active_tab, target_tabs = "Data explorer",
                           mtdtpdf_path = NULL, shapes_path = shapes_path,
                           data_path = normalizePath("app-data/metadata.xlsx"))

  output$weights_plot <- renderPlot({
    ggplot(weights_long, aes(scheme, indicator, fill = ifelse(weight == 0, NA, weight))) +
      geom_tile(colour = "white", linewidth = 0.8) +
      geom_text(aes(label = ifelse(weight == 0, "", sprintf("%+d", weight))), size = 4) +
      scale_fill_gradient2(low = "#c0392b", mid = "#f7f7f7", high = "#1a9850", midpoint = 0,
                           na.value = "#fbfbfb", guide = "none") +
      scale_x_discrete(position = "top", labels = function(x) gsub(" ", "\n", sub(" ", "\n", x, fixed = TRUE))) +
      labs(x = NULL, y = NULL) +
      theme_minimal(base_size = 13) +
      theme(panel.grid = element_blank(), axis.text.x = element_text(face = "bold"))
  }, res = 96)

  # Map click -> domain profile. Shapes have no layer id, so the clicked level is read from
  # the layer group name, e.g. "Value-addition hubs (District)", and the place from the point.
  observeEvent(input$poly_click, {
    cl <- input$poly_click
    hit <- regmatches(cl$group, regexpr("\\((Region|District|Grid)\\)\\s*$", cl$group))
    try_levels <- if (length(hit)) levels[[gsub("[() ]", "", hit)]] else rev(unname(levels))
    pt <- st_sfc(st_point(c(cl$lng, cl$lat)), crs = 4326)
    for (lv in try_levels) {
      idx <- st_intersects(pt, shp_dta[[lv]])[[1]]
      if (length(idx)) break
    }
    if (!length(idx)) return()
    key <- sub("_.*", "Pcod", lv)
    pcode <- shp_dta[[lv]][[key]][idx[1]]
    row <- profiles[[lv]][profiles[[lv]]$pcode == pcode, ]
    if (!nrow(row)) return()
    where <- row$name
    if (lv != "admin1_Region") {
      reg <- shp_dta$admin1_Region$admin1Name[shp_dta$admin1_Region$admin1Pcod == shp_dta[[lv]]$admin1Pcod[idx[1]]]
      dis <- if (lv == "admin3_Grid")
        shp_dta$admin2_District$admin2Name[shp_dta$admin2_District$admin2Pcod == shp_dta[[lv]]$admin2Pcod[idx[1]]]
      where <- paste(c(if (lv == "admin3_Grid") sprintf("Grid cell at %.2f N, %.2f E", cl$lat, cl$lng) else row$name,
                       dis, paste(reg, "Region")), collapse = ", ")
    }
    doms <- sort(setdiff(names(row), c("pcode", "name")))
    scores <- unlist(row[doms])
    short <- c(A = "A. Production and climate", B = "B. Labour", C = "C. Value chain", D = "D. Safeguards")
    labs <- unname(short[substr(doms, 1, 1)])
    output$radar <- renderPlotly({
      th <- c(labs, labs[1])
      plot_ly(type = "scatterpolar", mode = "lines+markers") |>
        add_trace(r = c(rep(50, length(doms)), 50), theta = th, name = "Median place",
                  line = list(color = "#9e9e9e", dash = "dash"), marker = list(size = 1), hoverinfo = "skip") |>
        add_trace(r = c(scores, scores[1]), theta = th, name = "This place", fill = "toself",
                  fillcolor = "rgba(31,92,153,0.25)", line = list(color = "#1f5c99"),
                  hovertemplate = "%{theta}: %{r:.0f}<extra></extra>") |>
        layout(polar = list(domain = list(x = c(0.25, 0.75), y = c(0.06, 0.94)),  # room for labels on phones
                            radialaxis = list(range = c(0, 100), tickvals = c(25, 50, 75), angle = 90,
                                              tickfont = list(size = 10)),
                            angularaxis = list(rotation = 90, direction = "clockwise",
                                               tickfont = list(size = 11))),
               legend = list(orientation = "h", x = 0.5, xanchor = "center", y = -0.08),
               margin = list(l = 10, r = 10, t = 30, b = 30)) |>
        config(displayModeBar = FALSE, responsive = TRUE)
    })
    showModal(modalDialog(
      title = where, easyClose = TRUE, footer = modalButton("Close"), size = "m",
      plotlyOutput("radar", height = "380px"),
      p(class = "fig-note", sprintf(
        "Score for each domain: average percentile rank of its indicators among all %s (0 to 100). 50 is the median place; higher is more favourable (ranks are flipped where high values are bad, such as drought or distance to market). The profile describes the place and does not depend on your weights. Missing domains have no data here.",
        level_word[[lv]]))
    ))
  })
}

golem::with_golem_options(app = shinyApp(ui = ui, server = server),
                          golem_opts = list(pti.name = app_name))
