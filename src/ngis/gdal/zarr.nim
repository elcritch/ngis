## Chunked, multidimensional Zarr stores for geospatial rasters.
import std/strutils
import ./[arrayops, datasetops, datasets, multidim]
import ../rendering

type
  ZarrVersion* {.pure.} = enum
    v2
    v3

  ZarrCompression* {.pure.} = enum
    none
    gzip
    zstd

  RasterDimensions* = object
    ## Spatial axes in raster order, north to south then west to east.
    y*, x*: Dimension

proc createZarr*(path: string, version = ZarrVersion.v2, consolidated = true): Dataset =
  ## Create a local Zarr store. Consolidated metadata supports directory-free HTTP opens.
  if path.len == 0:
    raise newException(ValueError, "a Zarr store needs a path")
  let format = if version == ZarrVersion.v2: "ZARR_V2" else: "ZARR_V3"
  let metadata = if consolidated: "YES" else: "NO"
  result = createMultiDimDataset(
    "Zarr", path, ["FORMAT=" & format, "CREATE_CONSOLIDATED_METADATA=" & metadata]
  )

proc openZarr*(
    path: string, update = false, driverOptions: openArray[string] = []
): Dataset =
  ## Open a local or GDAL virtual-filesystem Zarr store for multidimensional I/O.
  let access = if update: DatasetAccess.readWrite else: DatasetAccess.readOnly
  result = openDataset(
    path,
    initDatasetOpenOptions(
      access = access,
      kinds = {DatasetKind.multidimensional},
      allowedDrivers = ["Zarr"],
      driverOptions = driverOptions,
    ),
  )

proc createZarrArray*[T](
    group: Group,
    name: string,
    dimensions: openArray[Dimension],
    elementType: typedesc[T],
    chunkShape: openArray[int] = [],
    compression = ZarrCompression.gzip,
): MDArray =
  ## Create a typed array. An empty chunk shape uses GDAL's dimension-wise defaults.
  ## Compression availability depends on the loaded Zarr driver.
  if chunkShape.len > 0 and chunkShape.len != dimensions.len:
    raise newException(ValueError, "Zarr chunk shape must match the array rank")
  for length in chunkShape:
    if length <= 0:
      raise newException(ValueError, "Zarr chunk sizes must be positive")
  var options = @["COMPRESS=" & ($compression).toUpperAscii]
  if chunkShape.len > 0:
    options.add("BLOCKSIZE=" & chunkShape.join(","))
  result = group.createArray(name, dimensions, elementType, options)

proc createRasterDimensions*(
    group: Group, layout: RasterLayout, xName = "x", yName = "y"
): RasterDimensions =
  ## Create north-up Y and X dimensions and their coordinate arrays at pixel centers.
  ## Assign a CRS to each georeferenced data array using its spatialReference setter.
  let transform = layout.affineTransform
  if xName.len == 0 or yName.len == 0 or xName == yName or '\0' in xName or '\0' in yName:
    raise newException(ValueError, "raster dimensions need distinct names")
  result.y =
    group.createDimension(yName, uint64(layout.height), "HORIZONTAL_Y", "NORTH")
  result.x = group.createDimension(xName, uint64(layout.width), "HORIZONTAL_X", "EAST")
  let ys = group.createArray(yName, [result.y], float64)
  let xs = group.createArray(xName, [result.x], float64)
  var coordinates = newSeq[float64](layout.height)
  for row in 0 ..< layout.height:
    coordinates[row] = transform.originY + (float64(row) + 0.5) * transform.pixelHeight
  ys.write(coordinates)
  coordinates.setLen(layout.width)
  for column in 0 ..< layout.width:
    coordinates[column] =
      transform.originX + (float64(column) + 0.5) * transform.pixelWidth
  xs.write(coordinates)
  result.y.indexingVariable = ys
  result.x.indexingVariable = xs
