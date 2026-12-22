# Publish the dashboard to shinyapps.io. Run from the project root or from Shiny/:
#   source("Shiny/deploy.R")
#
# One-time setup (already done on this machine):
#   rsconnect::setAccountInfo(name = "eman1991", token = "...", secret = "...")
#
# To update after the grid dataset changes: run prep_data.R, then this script.
# The web address stays the same.

if (!file.exists("app.R")) setwd("Shiny")
stopifnot(file.exists("app-data/metadata.xlsx"), file.exists("app-data/profiles.rds"),
          file.exists("www/downloads/ghana_cocoa_grid_005deg.csv"))

# Record the package versions the app uses (the server installs from this list)
renv::snapshot(project = ".", lockfile = "renv.lock", type = "implicit", prompt = FALSE)

rsconnect::deployApp(
  appDir   = ".",
  appFiles = c("app.R", "about.md", "indicators.csv", "renv.lock",
               "app-data/shapes.rds", "app-data/metadata.xlsx", "app-data/profiles.rds",
               list.files("www", recursive = TRUE, full.names = TRUE)),
  appName  = "ghana-cocoa-potential",
  account  = "eman1991",
  server   = "shinyapps.io",
  forceUpdate = TRUE
)
