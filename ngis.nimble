version       = "0.7.0"
author        = "elcritch"
description   = "GIS primitives and mapping tools for Nim, with an opt-in GDAL backend."
license       = "MIT"
srcDir        = "src"

requires "nim >= 2.2.0"

feature "runtime":
  discard

feature "static":
  discard

feature "http":
  discard

feature "geoparquet":
  discard

feature "pixie":
  requires "pixie >= 6.1.0"

