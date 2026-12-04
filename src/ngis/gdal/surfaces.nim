## Build numeric rasters, save GeoTIFFs and read styled previews using GDAL.
import std/[math, options, os, strutils, tempfiles]
import ./[api, datasets, datasetops, processing, raster, rasterio, rendering, vector]
import ../[colorscales, interpolation]
export colorscales, interpolation

type
  RasterMetadata* = object ## Optional identity and provenance of a numeric band.
    name*, units*: string
    attributes*: seq[tuple[key, value: string]]
      ## Dataset metadata such as survey and method.

  GeoTiffOptions* = object ## Lossless output. Creation options override the defaults.
    cloudOptimized*: bool
    creationOptions*: seq[string]

  RasterizedGeometry* = object
    ## A geometry and the numeric value to burn into its cells.
    geometry*: Geometry
    value*: float64

proc initRasterLayout*(
    spec: GridSpec, crs: string, maxCells: Positive = 2_000_000
): RasterLayout =
  ## Create a north-up raster layout from a projected metric grid's outer edges.
  spec.validateGridSpec(maxCells)
  let bounds = initBounds(
    spec.originX,
    spec.originY,
    spec.originX + float64(spec.columns) * spec.cellSize,
    spec.originY + float64(spec.rows) * spec.cellSize,
  )
  result = initRasterLayout(spec.columns, spec.rows, bounds, crs)

proc rasterizeValues*(
    layout: RasterLayout, features: openArray[RasterizedGeometry], allTouched = false
): RasterGrid[float64] =
  ## Burn values in input order. Later geometries replace earlier values on overlap.
  ## Geometries use the layout CRS. Uncovered cells contain NaN.
  if features.len > int(high(cint)):
    raise newException(ValueError, "too many geometries to rasterize")
  var geometries = newSeq[OGRGeometryH](features.len)
  var values = newSeq[float64](features.len)
  for i, feature in features:
    if classify(feature.value) in {fcNan, fcInf, fcNegInf}:
      raise newException(ValueError, "rasterized values must be finite")
    geometries[i] = feature.geometry.rawHandle
    values[i] = feature.value
  let dataset = createRaster(float64, layout)
  defer:
    dataset.close()
  let band = dataset.band()
  if GDALFillRaster(band.rawHandle, NaN, 0) != CE_None:
    raise gdalError("could not initialize rasterized values")
  if features.len > 0:
    var bandNumber = 1.cint
    var options = ["ALL_TOUCHED=TRUE".cstring, nil]
    CPLErrorReset()
    if GDALRasterizeGeometries(
      dataset.rawHandle,
      1,
      addr bandNumber,
      cint(features.len),
      addr geometries[0],
      nil,
      nil,
      addr values[0],
      (if allTouched: cast[cstringArray](addr options[0]) else: nil),
      nil,
      nil,
    ) != CE_None:
      raise gdalError("could not rasterize geometry values")
  result = readGrid[float64](band)

proc createRaster*[T: float32 | float64](
    layout: RasterLayout,
    values: RasterGrid[T],
    metadata = RasterMetadata(),
    clip: Geometry = nil,
    noData = NaN,
): Dataset =
  ## Put top-down values in a georeferenced in-memory dataset of the same precision.
  ## Normalize nonfinite cells to NoData. Clip geometry uses the layout CRS.
  if values.width != layout.width or values.height != layout.height:
    raise newException(ValueError, "raster values do not match layout dimensions")
  if classify(float64(T(noData))) in {fcInf, fcNegInf}:
    raise newException(ValueError, "NoData is outside the raster sample range")
  if '\0' in metadata.name or '\0' in metadata.units:
    raise newException(ValueError, "raster metadata contains a NUL byte")
  for attr in metadata.attributes:
    if attr.key.len == 0 or '\0' in attr.key or '\0' in attr.value or '=' in attr.key:
      raise newException(ValueError, "invalid raster metadata key or value")
  result = createRaster(T, layout)
  let band = result.band()
  band.noData = some(float64(T(noData)))
  band.description = metadata.name
  if metadata.units.len > 0:
    band.units = metadata.units
  for attr in metadata.attributes:
    result.setMetadata(attr.key, attr.value)
  let mask =
    if clip.isNil:
      @[]
    else:
      rasterizeMask(clip, layout)
  var pixels = newSeq[T](values.len)
  for i, value in values.data:
    let missing =
      classify(float64(value)) in {fcNan, fcInf, fcNegInf} or
      (mask.len > 0 and mask[i] == 0)
    pixels[i] =
      if missing:
        T(noData)
      else:
        value
  band.write(pixels)

proc defaultOption(options: var seq[string], key, value: string) =
  for option in options:
    let separator = option.find('=')
    if separator >= 0 and cmpIgnoreCase(option[0 ..< separator], key) == 0:
      return
  options.add(key & "=" & value)

proc writeGeoTiff*(dataset: Dataset, path: string, options = GeoTiffOptions()) =
  ## Write a tiled, DEFLATE-compressed GeoTIFF or COG to a local path. Install
  ## the result only after GDAL closes the output. Concurrent writers can use
  ## independent datasets and temporary files, with the last rename winning.
  if path.len == 0 or '\0' in path:
    raise newException(ValueError, "GeoTIFF output needs a local file path")
  var config =
    TranslateConfig(driver: "GTiff", creationOptions: options.creationOptions)
  config.creationOptions.defaultOption("COMPRESS", "DEFLATE")
  if options.cloudOptimized:
    config.driver = "COG"
    config.creationOptions.defaultOption("OVERVIEW_RESAMPLING", "AVERAGE")
  else:
    config.creationOptions.defaultOption("TILED", "YES")
  let target = absolutePath(path)
  let scratch = createTempDir(".ngis-", "", parentDir(target))
  defer:
    removeDir(scratch)
  let temporary = scratch / "raster.tif"
  let output = translate(dataset, temporary, config)
  output.close()
  moveFile(temporary, target)

proc writeGeoTiff*[T: float32 | float64](
    path: string,
    layout: RasterLayout,
    values: RasterGrid[T],
    options = GeoTiffOptions(),
    metadata = RasterMetadata(),
    clip: Geometry = nil,
    noData = NaN,
) =
  ## Save a georeferenced numeric band, optionally masking it to a boundary.
  let dataset = createRaster(layout, values, metadata, clip, noData)
  defer:
    dataset.close()
  dataset.writeGeoTiff(path, options)

proc readColors*(band: RasterBand, scale: ColorScale): RasterGrid[Rgba8] =
  ## Colorize a whole band using its reported NoData value.
  result = readGrid[float64](band).colorize(scale, band.noData)

proc readColors*(
    band: RasterBand,
    scale: ColorScale,
    window: RasterWindow,
    width, height: Positive,
    resampling = RasterResampling.nearest,
): RasterGrid[Rgba8] =
  ## Read and resample a numeric window before applying the color scale.
  ## Use nearest or mode for categorical source data.
  result = readGrid[float64](band, window, width, height, resampling).colorize(
      scale, band.noData
    )
