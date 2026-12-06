# Analyte rasters and PNG previews

Use the same projected CRS, grid origin, resolution, and extent across a survey. Pass an analyte's valid measurements as `MetricSample` values in that CRS. For GPS inputs, transform coordinates first using `ngis/gdal/coordinates` and traditional GIS axis order. Compute each analyte independently to preserve its coverage.

## Store and reuse raw point readings

Store one row per reading and one column per analyte in a Zstandard-compressed GeoParquet file. Keep the original coordinates and CRS in the file so you can choose a projection and rerun interpolation later. Leave an analyte field unset when it has no measurement for a row.

```nim
import ngis/gdal

let geographic = newSpatialReference(4326)
let output = createGeoParquet("readings.parquet", geographic)
let readings = output.layer(0)
readings.addField(FieldSpec(name: "nitrate", kind: fkReal))
let reading = readings.newFeature()
reading.setGeometry(newPoint(33.38, 35.17))
reading.setField("nitrate", 12.5)
readings.add(reading)
output.close()

let input = openGeoParquet("readings.parquet")
let projected = newSpatialReference(32636)
let samples = input.layer(0).readMetricSamples("nitrate", projected)
input.close()
let model = initInterpolator(samples, maxSamples = 20_000)
```

Use longitude then latitude for geographic points. Omit the target CRS if the file already uses a metre-based projection. The reader skips missing or non-finite observations and preserves exact-position replicates for interpolation. The optional `rowGroupSize` sets the number of rows per Parquet group. To read through HTTP, pass a GDAL `/vsicurl/https://…` path when the library includes the HTTP backend.

`hasGeoParquet()` checks for the GDAL Parquet driver. For a static build, enable the [`geoparquet` feature](static_gdal.md#geoparquet-support).

## Estimate and validate a surface

```nim
import std/options
import ngis/gdal

let spec = GridSpec(originX: 500000, originY: 4500000, cellSize: 5,
  columns: 20, rows: 20)
let samples = [MetricSample(x: 500025, y: 4500025, value: 8),
  MetricSample(x: 500075, y: 4500075, value: 30)]
let model = initInterpolator(samples, InterpolationOptions(
  power: 2, neighbors: 12, coverageRadius: 40))
let surface = model.interpolate(spec)
let score = model.crossValidate(blockSize = 25, threshold = some(20.0))
echo score.predicted, " / ", score.locations
```

IDW uses the original sample locations and averages finite replicates at coincident coordinates. `searchRadius` limits all contributing samples. `coverageRadius` limits the distance to the closest sample. Use `minNeighbors` to require more support away from measured locations. Grid values are stored top-down and missing cells are NaN. The earlier GDAL `gridIdw` still returns a flat bottom-up buffer.

Choose `InterpolationMethod.nearest` for a nearest-neighbor baseline, or use `InterpolationMethod.ordinaryKriging` with an `ExponentialVariogram` calibrated for the analyte. Supply its practical range in projected units and its partial sill and nugget in squared measurement units. The kriging result includes a variance raster. Use a variogram calibrated independently of the points scored by `crossValidate`. With no block size, validation holds out one distinct location at a time. With a positive block size, it holds out one square block at a time. Scores report coverage counts, errors in the measurement units, and optional threshold errors. Use the same held-out locations when comparing settings.

For layers with an existing polygon value, pass `RasterizedGeometry` entries to `rasterizeValues`. Pass a clip geometry to `createRaster` or `writeGeoTiff` to mask the result to the survey footprint. Geometry coordinates use the target layout CRS.

## Store numeric results and style individual previews

```nim
import ngis/pixie

let layout = initRasterLayout(spec, "EPSG:32631")
writeGeoTiff("nitrate.tif", layout, surface.values,
  metadata = RasterMetadata(name: "Nitrate", units: "mg/kg",
    attributes: @[("METHOD", "IDW"), ("SURVEY", "example")]))

let low = Rgba8(b: 180, a: 255)
let high = Rgba8(r: 220, a: 255)
let scale = initLinearScale(0, 40, [low, high])
let raster = openRaster("nitrate.tif")
let pixels = raster.band().readColors(scale, initRasterWindow(0, 0, 20, 20), 320, 320)
raster.close()
writeFile("nitrate.png", pixels.encodePng())
```

Use `atlas install --feature=pixie` in this repository. In a consuming Atlas project that depends on `ngis`, request `--feature=ngis.pixie`. `ngis/pixie` can also be used from an application that already depends on Pixie.

GeoTIFF saves the buffer's `Float32` or `Float64` precision, CRS, affine transform, and band NoData. Use `GeoTiffOptions(cloudOptimized: true)` for a COG. Both formats default to DEFLATE. `writeGeoTiff(dataset, path, ...)` also accepts an existing GDAL dataset. Keep worker-owned datasets independent when handling concurrent writes.

Use fixed limits for comparable maps, logarithmic ramps for positive values spanning orders of magnitude, diverging ramps for signed departures, or thresholds for discrete classes. `percentileColorScale` resolves display limits over supplied valid samples. Resolve it once per survey or analyte and reuse it across windows. Use `scale.stops` and `scale.colors` to render a matching legend. NoData becomes transparent. Use nearest-neighbor or mode resampling when the input values are already categorical.

For reprojected views of aligned grids, build `initRasterLookup(sourceLayout, targetLayout)` once and call `lookup.colorize(values, scale)` per analyte. The output buffer can be passed directly to `encodePng`. For server caching, include the source revision, window or target layout, and style in the cache key. The [complete example](../examples/analyte_map.nim) writes and reopens a GeoTIFF before rendering it.
