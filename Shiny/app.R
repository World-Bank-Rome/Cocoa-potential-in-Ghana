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
pa_colour <- "#1b7837"  # protected places; drawn as green stripes on the PTI map

# Finn and Masaki (2020): standardize each indicator first, then weight, then sum.
# devPTIpack 0.0.0.9981 weights first and standardizes after, which cancels the size of
# the weights and keeps only their sign. Weight the z-scores instead; the package's own
# standardization step then passes them through. Drop this once the package is fixed.
# As in the package, a place with no value for a weighted indicator gets no score ("No data").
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

  # The package also drops districts that hold no cell centre (small urban ones, such as
  # Kumasi and Tema), because its table of parent codes keeps complete rows only. Keep them all.
  assignInNamespace("get_mt", function(country_shapes) {
    codes <- lapply(country_shapes, function(s) dplyr::select(sf::st_drop_geometry(s), dplyr::matches("admin\\dPcod")))
    Reduce(function(x, y) dplyr::full_join(x, y, by = names(x)), unname(codes))
  }, ns = "devPTIpack")

  # Protected places carry the score NaN (set in pti_page), places with missing data carry NA.
  # Give NaN its own colour, legend entry, label and name in the downloads; NA stays "No data".
  finish_labels <- ns$complete_pti_labels
  assignInNamespace("complete_pti_labels", function(dta) {
    if (!isTruthy(dta)) return(dta)
    finish_labels(lapply(dta, function(m) {
      pa  <- is.nan(m$pti_dta$pti_score)
      if (!any(pa)) return(m)
      leg <- m$leg
      if (!anyNA(m$pti_dta$pti_score[!pa])) {      # the package added "No data" for the NaN only
        keep <- !is.na(leg$our_values)
        for (k in c("our_values", "our_labels", "our_labels_category")) m$leg[[k]] <- leg[[k]][keep]
      }
      name <- "Protected area (excluded)"
      m$leg$our_values          <- c(m$leg$our_values, NaN)
      m$leg$our_labels          <- c(m$leg$our_labels, paste(name, sum(pa)))   # the count makes the map redraw
      m$leg$our_labels_category <- c(m$leg$our_labels_category, name)
      m$leg$pal                 <- function(x) ifelse(is.nan(x), pa_colour, leg$pal(x))
      m$leg$recode_function     <- function(x) ifelse(is.nan(x), name, leg$recode_function(x))
      m$pti_dta$pti_label[pa]   <- sub("<strong>No data</strong>", "<strong>none</strong>", m$pti_dta$pti_label[pa])
      m
    }))
  }, ns = "devPTIpack")

  # Hover labels name the place only; add its region (and district for grid cells)
  reshape <- ns$preplot_reshape_wghtd_dta
  assignInNamespace("preplot_reshape_wghtd_dta", function(x) lapply(reshape(x), function(m) {
    d <- m$pti_dta
    where <- if ("admin3Pcod" %in% names(d)) paste0(place_name("admin2", d$admin2Pcod), ", ", place_name("admin1", d$admin1Pcod), " Region")
             else if ("admin2Pcod" %in% names(d)) paste(place_name("admin1", d$admin1Pcod), "Region")
    if (length(where)) {
      end <- regexpr("</strong>", d$pti_label, fixed = TRUE) + 8     # end of the name; a vectorized str_replace takes 40 s here
      m$pti_dta$pti_label <- paste0(substr(d$pti_label, 1, end), ", ", where, substring(d$pti_label, end + 1))
    }
    m
  }), ns = "devPTIpack")

  # The data explorer prepares all indicators at once and gives every visitor the same result. Do it for the
  # first visitor only and share it: later visitors wait less and the server keeps one copy in memory.
  # The package builds one indicator; the others are copies of it with their own values and labels.
  shared  <- NULL
  explore <- ns$reshaped_explorer_dta; place <- ns$structure_pti_data; flatten <- ns$preplot_reshape_wghtd_dta
  assignInNamespace("reshaped_explorer_dta", function(long_dta, ind_list) {
    if (is.null(shared)) {
      one <- flatten(place(explore(lapply(long_dta, function(d) d[d$var_code == ind_list$var_code[1], ]), ind_list), shp_dta))
      shared <<- do.call(c, lapply(unname(one), function(m) {
        adm  <- names(m$admin_level)
        long <- long_dta[[grep(adm, names(long_dta))]]
        code <- paste0(adm, "Pcod")
        name <- sub("<br/>.*", "", m$pti_dta$pti_label)
        setNames(lapply(seq_len(nrow(ind_list)), function(k) {
          v <- long[long$var_code == ind_list$var_code[k], ]
          m$pti_dta$pti_score <- v$value[match(m$pti_dta[[code]], v[[code]])]
          value <- ifelse(is.na(m$pti_dta$pti_score), "No data", round(m$pti_dta$pti_score, 6))
          m$pti_dta$pti_label <- paste0(name, "<br/>Variable: <strong>", ind_list$var_name[k], "</strong><br/>Value: <strong>", value, "</strong><br/>")
          m$pti_codes <- setNames(ind_list$var_name[k], paste0("pti_ind_", k))
          m
        }), paste0(adm, ".pti_ind_", seq_len(nrow(ind_list))))
      }))
    }
    structure(list(), class = "explorer_ready")
  }, ns = "devPTIpack")
  assignInNamespace("structure_pti_data", function(dta, shp_dta) if (inherits(dta, "explorer_ready")) dta else place(dta, shp_dta), ns = "devPTIpack")
  assignInNamespace("preplot_reshape_wghtd_dta", function(x) if (inherits(x, "explorer_ready")) shared else flatten(x), ns = "devPTIpack")

  # Same polygons as in the package, but the outlines come ready-made from `outlines` (below) instead of being
  # rebuilt and re-encoded for every layer, which took about 4 s per layer on the 7,850 cells. Thin cell borders.
  draw_polygons <- ns$plot_pti_polygons
  assignInNamespace("plot_pti_polygons", function(leaf_map, poly_dta) {
    if (!isTruthy(poly_dta)) return(leaf_map)
    # Add the layers hidden and show the first; otherwise the browser draws every one of them in turn
    groups <- unname(vapply(poly_dta, function(y) paste0(y$pti_codes, " (", y$admin_level, ")"), ""))
    leaf_map <- leaflet::hideGroup(leaf_map, groups)
    for (y in poly_dta) {
      lv <- levels[unname(y$admin_level)]
      code <- sub("_.*", "Pcod", lv)
      if (is.na(lv) || !identical(as.character(y$pti_dta[[code]]), shp_dta[[lv]][[code]])) {
        leaf_map <- draw_polygons(leaf_map, list(y))
        next
      }
      cell <- lv == "admin3_Grid"
      leaf_map <- leaflet::invokeMethod(
        leaf_map, NULL, "addPolygons", outlines[[lv]], NULL, paste0(y$pti_codes, " (", y$admin_level, ")"),
        c(leaflet::pathOptions(pane = "polygons"),
          list(stroke = TRUE, color = "white", weight = if (cell) 0.3 else 1, opacity = 1, dashArray = if (!cell) "2", fill = TRUE,
               fillColor = unname(y$leg$pal(y$pti_dta$pti_score)), fillOpacity = 1, smoothFactor = 1, noClip = FALSE)),
        NULL, NULL, as.character(y$pti_dta$pti_label), NULL,
        leaflet::highlightOptions(weight = 2, color = "#666", dashArray = "", bringToFront = TRUE))
    }
    leaflet::showGroup(leaf_map, groups[1])
  }, ns = "devPTIpack")

  # The map module has two observers on the same data: one works out what changed, the next draws it. Shiny runs
  # them in the text order of their ids, so at 10,000 or 100,000 the second can come first and the map stops
  # redrawing for that visitor. Give the first a higher priority.
  leaf  <- ns$mod_plot_poly_leaf_server
  steps <- body(leaf)[[c(2, 3, 3)]]
  first <- which(vapply(as.list(steps), function(e) is.call(e) && identical(e[[1]], quote(observeEvent)), NA))[1]
  body(leaf)[[c(2, 3, 3)]][[first]]$priority <- 10
  assignInNamespace("mod_plot_poly_leaf_server", leaf, ns = "devPTIpack")

  # Exported maps (png, pdf): add the scale bar and north arrow
  make_map <- ns$make_ggmap
  assignInNamespace("make_ggmap", function(...) make_map(...) + scale_north(), ns = "devPTIpack")
})

app_name <- "Ghana Cocoa Potential"
shp_dta  <- readRDS("app-data/shapes.rds")
inp_dta  <- fct_template_reader("app-data/metadata.xlsx")
profiles <- readRDS("app-data/profiles.rds")
ind      <- read.csv("indicators.csv", stringsAsFactors = FALSE)
levels   <- c(Region = "admin1_Region", District = "admin2_District", Grid = "admin3_Grid")
# Outlines of every map level as JSON, made once (5 decimals = about 1 m)
outlines <- lapply(shp_dta[levels], function(s) jsonlite::toJSON(leaflet::derivePolygons(s), dataframe = "columns", digits = 5))
# Ready-made schemes for the PTI comparison tab. Production uses suitability now and in 2041-70, not the change
# indicators of the default scheme: on their own, those favour the north, which has no suitability to lose.
# Processing keeps the default weights of domains B, C and D.
ready_made <- list(
  "Production focus" = c(gaez_si_1140 = 1, gaez_si_4170 = 1, soil_ph = 1, drought_freq_pct = -1, cocoa_ha = 1, pa_share_pct = -1),
  "Processing focus" = with(ind[ind$ws1 != 0 & !startsWith(ind$pillar_name, "A"), ], setNames(ws1, var_code)))
place_name <- function(adm, code) {
  s <- shp_dta[[grep(adm, names(shp_dta))]]
  s[[paste0(adm, "Name")]][match(code, s[[paste0(adm, "Pcod")]])]
}
# Scale bar (100 km at 4.8 N) and north arrow for the static maps, in degrees; both sit outside Ghana
scale_north <- function() list(
  annotate("segment", x = 0.2, xend = 1.102, y = 4.8, yend = 4.8, linewidth = 1),
  annotate("text", x = 0.65, y = 4.98, label = "100 km", size = 3),
  annotate("segment", x = 1.05, xend = 1.05, y = 10.45, yend = 10.95, linewidth = 0.7,
           arrow = grid::arrow(length = grid::unit(6, "pt"), type = "closed")),
  annotate("text", x = 1.05, y = 11.1, label = "N", size = 3.6, fontface = "bold"))
# Small map showing where a place is in Ghana, for readers who do not know the districts
place_map <- function(place) {
  at <- as.data.frame(suppressWarnings(st_coordinates(st_point_on_surface(st_geometry(place)))))
  towns <- data.frame(X = c(-0.19, -1.62, -0.84), Y = c(5.56, 6.69, 9.40), name = c("Accra", "Kumasi", "Tamale"))
  ggplot() +
    geom_sf(data = shp_dta$admin1_Region, fill = "#f3f3f3", colour = "#a8a8a8", linewidth = 0.3) +
    geom_sf(data = place, fill = "#d7191c", colour = "#d7191c") +
    geom_point(data = at, aes(X, Y), shape = 1, size = 7, stroke = 1, colour = "#d7191c") +
    geom_point(data = towns, aes(X, Y), size = 1.6) +
    geom_text(data = towns, aes(X, Y, label = name), size = 3.4, fontface = "bold", vjust = 1.7) +
    scale_north() + coord_sf(clip = "off") + theme_void()
}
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
           "Region, district and grid values, indicator metadata and the preset weights (the workbook the dashboard reads).",
           "Indicator dictionary: name, domain, unit, note and source."))
downloads$size <- sprintf("%.1f MB", file.size(file.path("www/downloads", downloads$file)) / 1e6)

# ---- Page ------------------------------------------------------------------------------------
fresh <- function(f) paste0(f, "?v=", as.integer(file.mtime(file.path("www", f))))   # reload after an update

ui <- navbarPage(
  title = brand, windowTitle = app_name, id = "tabpan", collapsible = TRUE,
  header = tagList(
    golem_add_external_resources(),
    tags$head(tags$link(rel = "stylesheet", href = fresh("app.css")), tags$script(src = fresh("app.js"))),
    # Green stripes for protected places; places with no data keep the package's grey
    HTML('<svg width="0" height="0" style="position:absolute" aria-hidden="true"><pattern id="pa-stripes" width="5" height="5"
      patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><rect width="5" height="5" fill="#e3f3e4"/>
      <rect width="2.4" height="5" fill="#1b7837"/></pattern></svg>
      <style>:is([id^="pagepti"], [id^="pticompare"]) path[fill="#1b7837"] { fill: url(#pa-stripes); }</style>'),
    div(id = "opacity-ctrl", title = "Colour layer opacity",
        tags$label(`for` = "layer-opacity", "Layer opacity"),
        tags$input(id = "layer-opacity", type = "range", min = 10, max = 100, value = 85, step = 5,
                   `aria-label` = "Colour layer opacity, percent"),
        span(id = "layer-opacity-val", "85%"),
        span(id = "pa-ctrl", title = "Places at or above this protected share are not ranked and show as green stripes",
             tags$input(id = "pa_excl", type = "checkbox", checked = NA),
             tags$label(`for` = "pa_excl", "Exclude protected areas from"),
             tags$input(id = "pa_thr", type = "number", value = 90, min = 5, max = 100, step = 5,
                        `aria-label` = "Protected-area share threshold, percent"),
             span("% of area"), textOutput("pa_note", inline = TRUE))),
    div(id = "click-hint", "Tip: click a place to see its profile and where it is in Ghana.")
  ),
  tabPanel("Data explorer", mod_dta_explorer2_ui("explorer_page", multi_choice = FALSE,
                                                 map_dwnld_options = c("data", "shapes"),
                                                 height = "calc(100vh - 52px)")),
  tabPanel("PTI", cicerone::use_cicerone(),
           fluidRow(mod_ptipage_twocol_ui("pagepti", wt_dwnld_options = c("data", "weights", "shapes"),
                                          map_dwnld_options = "shapes", map_height = "calc(100vh - 52px)",
                                          show_waiter = FALSE, dt_style = "zoom:1; height: calc(95vh - 250px);"))),
  tabPanel("PTI comparison",
           fluidRow(lapply(c("first_leaf", "second_leaf"), function(m) column(6, class = "cmp-map",
             mod_map_pti_leaf_ui(NS("pticompare", m), map_dwnld_options = "shapes", height = "calc(100vh - 52px)"))))),
  tabPanel("Download",
           div(class = "doc-page",
               h2("Download the data"),
               p("These are the values used in the dashboard. Definitions and limitations are in About & methods."),
               tags$table(class = "table dl-table",
                          tags$thead(tags$tr(tags$th("File"), tags$th("Contents"), tags$th("Size"))),
                          tags$tbody(lapply(seq_len(nrow(downloads)), function(i) tags$tr(
                            tags$td(tags$a(href = file.path("downloads", downloads$file[i]), download = NA,
                                           downloads$file[i])),
                            tags$td(downloads$what[i]), tags$td(downloads$size[i]))))),
               p("Scores for your own scheme can be downloaded from the PTI tab, with the links above the indicator list."))),
  tabPanel("About & methods",
           div(class = "doc-page",
               HTML(markdown(about_parts[1])),
               plotOutput("weights_plot", height = "480px"),
               p(class = "fig-note", "Default weights, with the share of the total in brackets. Green raises priority and red lowers it. Other indicators can be added in the PTI tab."),
               HTML(markdown(about_parts[2]))))
)

# ---- PTI page ---------------------------------------------------------------------------------
# Same modules, in the same order, as devPTIpack::mod_ptipage_newsrv, which fails when the
# workbook holds a preset scheme (weights_table): it appends the saved weights to a list that
# already has the preset under the same name, so the calculation always reads the preset.
# Here the preset is taken out first and then:
# - it is loaded into the weights table, so users edit the scheme they see on the map;
# - saved schemes replace it or are added next to it, and the scheme just saved is shown;
# - protected places are blanked after the weights table, which otherwise resets to 0.
# The PTI comparison tab gets the same schemes plus the two in `ready_made`.
# Returns `note` (how many places are protected and how many have no data) and what the
# comparison maps need (`cmp_scores`, `cmp_wt`).
pti_page <- function(id, base, excluded, active_tab, shapes_path) moduleServer(id, function(input, output, session) {
  pkg    <- asNamespace("devPTIpack")
  shp    <- reactive(shp_dta)
  preset <- base$weights_clean
  base$weights_clean <- NULL

  seen   <- reactiveValues()      # each tab's scores are first computed when the tab is opened
  observeEvent(active_tab(), seen[[active_tab()]] <- TRUE)
  edited <- pkg$mod_wt_inp_server(NULL, input_dta = reactive(base), shapes_path = shapes_path, mtdtpdf_path = NULL,
                                  plotted_dta = reactive(plotted()$pre_map_dta()))

  load_preset <- function() {
    updateTextInput(session, "existing.weights.name", value = names(preset)[1])
    Map(function(v, w) updateNumericInput(session, v, value = w), preset[[1]]$var_code, preset[[1]]$weight)
  }
  observeEvent(input[[preset[[1]]$var_code[1]]], load_preset(), once = TRUE)       # table is on screen
  observeEvent(input$weights.reset, session$onFlushed(load_preset, once = TRUE))   # after the package's own reset

  with_schemes <- function(extra = NULL) {
    x <- edited()
    schemes <- c(preset, extra)
    schemes[names(x$weights_clean)] <- x$weights_clean
    x$weights_clean <- schemes
    for (lv in names(excluded())) x[[lv]][excluded()[[lv]], intersect(ind$var_code, names(x[[lv]]))] <- NA
    x
  }
  score <- function(name, wt) {
    calc <- pkg$mod_calc_pti2_server(name, shp_dta = shp, input_dta = reactive(base), wt_dta = wt)
    reactive(if (!is.null(calc())) lapply(calc(), function(m) {        # NaN marks protected, NA stays "no data"
      lv  <- levels[unname(m$admin_level)]
      if (is.na(lv)) return(m)                              # the empty country level
      key <- sub("_.*", "Pcod", lv)
      out <- m$pti_data[[key]] %in% base[[lv]][[key]][excluded()[[lv]]]
      for (s in grep("^pti_score", names(m$pti_data), value = TRUE)) m$pti_data[[s]][out] <- NaN
      m
    }))
  }
  as_scheme <- function(w) transform(preset[[1]], weight = dplyr::coalesce(unname(w[var_code]), 0))
  wt     <- reactive({ req(seen[["PTI"]]); with_schemes() })
  cmp_wt <- reactive({ req(seen[["PTI comparison"]]); with_schemes(lapply(ready_made, as_scheme)) })
  scores <- score("pti", wt)
  plotted <- pkg$mod_plot_pti2_srv(NULL, shp_dta = shp, map_dta = scores, wt_dta = wt, active_tab = active_tab,
                                   target_tabs = "PTI", metadata_path = NULL, shapes_path = shapes_path)

  # Show the scheme just saved, at the map level on screen
  level_shown <- reactive({
    hit <- regmatches(g <- as.character(tail(unlist(input$leaf_id_groups), 1)), regexpr("[A-Za-z]+(?=\\)$)", g, perl = TRUE))
    if (length(hit)) hit else "Grid"
  })
  saved <- reactiveVal(NULL)
  observeEvent(input$weights.save, saved(input$existing.weights.name))
  observeEvent(plotted()$pre_map_dta(), {
    groups <- vapply(plotted()$pre_map_dta(), function(m) sprintf("%s (%s)", m$pti_codes, m$admin_level), "")
    target <- sprintf("%s (%s)", req(saved()), level_shown())
    if (target %in% groups)
      leaflet::leafletProxy("leaf_id") |> leaflet::hideGroup(setdiff(groups, target)) |> leaflet::showGroup(target)
    saved(NULL)
  }, priority = -10)

  # Weights need not add up to 1: show each domain's share of the total as the user edits them
  insertUI("#step_5_downalod_upload2", "afterEnd", immediate = TRUE,
           ui = div(id = "wt_share", title = "Weights of each domain, without the sign, as a share of all weights. Only relative size matters: multiplying every weight by the same number does not change the map.",
                    textOutput(session$ns("wt_share"))))
  output$wt_share <- renderText({
    w <- edited()$curr_wt
    s <- tapply(abs(w$weight), substr(ind$pillar_name[match(w$var_code, ind$var_code)], 1, 1), sum, na.rm = TRUE)
    req(sum(s) > 0)
    paste("Share of total weight:", paste0(names(s), " ", round(100 * s / sum(s)), "%", collapse = ", "))
  })

  note <- reactive({
    lv <- levels[[level_shown()]]
    m  <- Filter(function(m) m$admin_level == level_shown(), req(plotted()$pre_map_dta()))
    on <- vapply(m, function(m) sprintf("%s (%s)", m$pti_codes, m$admin_level), "") %in% unlist(input$leaf_id_groups)
    s  <- m[[if (any(on)) which(on)[1] else 1]]$pti_dta$pti_score
    sprintf("%d of %s %s protected, %d with no data", sum(is.nan(s)), format(nrow(base[[lv]]), big.mark = ","),
            level_word[[lv]], sum(is.na(s) & !is.nan(s)))
  })
  list(note = note, cmp_scores = score("cmp", cmp_wt), cmp_wt = cmp_wt)
})

# ---- Server ---------------------------------------------------------------------------------
server <- function(input, output, session) {
  active_tab <- reactive(input$tabpan)
  shapes_path <- normalizePath("app-data/shapes.rds")

  # Protected-area exclusion: TRUE for places whose protected share reaches the threshold (5% at least:
  # below that every region drops out, and the package would fill them with grid averages)
  excluded <- reactive({
    thr <- if (isTRUE(input$pa_excl)) suppressWarnings(as.numeric(input$pa_thr)) else NA
    lapply(inp_dta[unname(levels)], function(d) !is.na(thr) & !is.na(d$pa_share_pct) & d$pa_share_pct >= max(thr, 5))
  }) |> debounce(800)

  pti <- pti_page("pagepti", inp_dta, excluded, active_tab, shapes_path)
  output$pa_note <- renderText(pti$note())

  mod_pti_comparepage_newsrv("pticompare", shp_dta = reactive(shp_dta), map_dta = pti$cmp_scores, wt_dta = pti$cmp_wt,
                             active_tab = active_tab, target_tabs = "PTI comparison",
                             mtdtpdf_path = NULL, shapes_path = shapes_path)
  # Open each side on one of the ready-made schemes, at grid level
  Map(function(m, scheme) {
    map_id <- paste0("pticompare-", m, "-leaf_id")
    observeEvent(input[[paste0(map_id, "_groups")]], {
      all <- as.vector(outer(c(names(inp_dta$weights_clean), names(ready_made)), names(levels), sprintf, fmt = "%s (%s)"))
      show <- sprintf("%s (Grid)", scheme)
      leaflet::leafletProxy(map_id) |> leaflet::hideGroup(setdiff(all, show)) |> leaflet::showGroup(show)
    }, once = TRUE)
  }, c("first_leaf", "second_leaf"), names(ready_made))

  mod_dta_explorer2_server("explorer_page", shp_dta = reactive(shp_dta), input_dta = reactive(inp_dta),
                           active_tab = active_tab, target_tabs = "Data explorer",
                           mtdtpdf_path = NULL, shapes_path = shapes_path,
                           data_path = normalizePath("app-data/metadata.xlsx"))

  output$weights_plot <- renderPlot({
    ggplot(weights_long, aes(scheme, indicator, fill = ifelse(weight == 0, NA, weight))) +
      geom_tile(colour = "white", linewidth = 0.8) +
      geom_text(aes(label = sprintf("%+d  (%.0f%%)", weight, 100 * abs(weight) / sum(abs(weight)))), size = 4) +
      scale_fill_gradient2(low = "#c0392b", mid = "#f7f7f7", high = "#1a9850", midpoint = 0,
                           na.value = "#fbfbfb", guide = "none") +
      scale_x_discrete(position = "top", labels = function(x) gsub(" ", "\n", sub(" ", "\n", x, fixed = TRUE))) +
      labs(x = NULL, y = NULL) +
      theme_minimal(base_size = 13) +
      theme(panel.grid = element_blank(), axis.text.x = element_text(face = "bold"))
  }, res = 96)

  # Map click -> domain profile, in the two PTI tabs only. Shapes have no layer id, so the clicked level is read from
  # the layer group name, e.g. "Value-addition hubs (District)", and the place from the point.
  observeEvent(input$poly_click, {
    req(startsWith(input$tabpan, "PTI"))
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
      reg <- place_name("admin1", shp_dta[[lv]]$admin1Pcod[idx[1]])
      dis <- if (lv == "admin3_Grid") place_name("admin2", shp_dta[[lv]]$admin2Pcod[idx[1]])
      where <- paste(c(if (lv == "admin3_Grid") sprintf("Grid cell at %.2f N, %.2f E", cl$lat, cl$lng) else row$name,
                       dis, paste(reg, "Region")), collapse = ", ")
    }
    doms <- sort(setdiff(names(row), c("pcode", "name")))
    scores <- unlist(row[doms])
    short <- c(A = "A. Production and climate", B = "B. Labour", C = "C. Value chain", D = "D. Environmental<br>safeguards")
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
    output$place <- renderPlot(place_map(shp_dta[[lv]][idx[1], ]), res = 96)
    showModal(modalDialog(
      title = where, easyClose = TRUE, footer = modalButton("Close"), size = "l",
      fluidRow(column(8, plotlyOutput("radar", height = "380px")), column(4, plotOutput("place", height = "360px"))),
      p(class = "fig-note", sprintf(
        "Each score is the average percentile rank of the indicators in that domain among all %s, from 0 to 100. The median place scores 50 and higher is more favourable: ranks are flipped for indicators such as drought, where a high value is bad. The profile does not depend on the weights. A domain with no data is left blank.",
        level_word[[lv]]))
    ))
  })
}

golem::with_golem_options(app = shinyApp(ui = ui, server = server),
                          golem_opts = list(pti.name = app_name))
