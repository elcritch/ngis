## Run from the repository root after `atlas install --feature=pixie`.
## nim r -d:release examples/analyte_map.nim [output-directory]
import std/os
import ngis/[gdal, pixie]

when isMainModule:
  let destination =
    if paramCount() == 0:
      getCurrentDir()
    else:
      paramStr(1)
  let samples = [
    MetricSample(x: 500025, y: 4500025, value: 8),
    MetricSample(x: 500075, y: 4500025, value: 30),
    MetricSample(x: 500025, y: 4500075, value: 16),
    MetricSample(x: 500075, y: 4500075, value: 38),
  ]
  let spec =
    GridSpec(originX: 500000, originY: 4500000, cellSize: 5, columns: 20, rows: 20)
  let model = initInterpolator(samples, InterpolationOptions(coverageRadius: 40))
  let surface = model.interpolate(spec)
  let layout = initRasterLayout(spec, "EPSG:32631")
  let geotiff = destination / "nitrate.tif"
  writeGeoTiff(
    geotiff,
    layout,
    surface.values,
    metadata = RasterMetadata(
      name: "Nitrate",
      units: "mg/kg",
      attributes: @[("METHOD", "IDW"), ("SURVEY", "example")],
    ),
  )

  let ramp = initLinearScale(
    0,
    40,
    [
      Rgba8(r: 43, g: 38, b: 103, a: 255),
      Rgba8(r: 28, g: 146, b: 140, a: 255),
      Rgba8(r: 246, g: 230, b: 89, a: 255),
    ],
  )
  let dataset = openRaster(geotiff)
  let window = initRasterWindow(0, 0, spec.columns, spec.rows)
  let pixels = dataset.band().readColors(ramp, window, 320, 320)
  dataset.close()
  writeFile(destination / "nitrate.png", pixels.encodePng())
