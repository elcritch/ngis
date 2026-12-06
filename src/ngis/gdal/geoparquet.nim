## Zstandard-compressed GeoParquet and point samples for metric interpolation.
import std/[json, math]
import ./[api, runtime, datasets, datasetops, vector, geometryops, coordinates]
import ./private/resources
import ../metricgrid

proc hasGeoParquet*(): bool =
  ## Reports whether the loaded GDAL library has the Parquet vector driver.
  if not isGdalLoaded():
    return false
  GDALAllRegister()
  GDALGetDriverByName("Parquet") != nil

proc requireGeoParquet() =
  if not hasGeoParquet():
    raise newException(IOError, "GeoParquet requires GDAL with the Parquet driver")

proc openGeoParquet*(path: string, options: openArray[string] = []): Dataset =
  ## Opens a GeoParquet file for reading. GDAL virtual file paths are supported.
  requireGeoParquet()
  openVector(path, allowedDrivers = ["Parquet"], options = options)

proc createGeoParquet*(
    path: string,
    reference: SpatialReference,
    kind = GeometryKind.point,
    name = "readings",
    rowGroupSize: Positive = 65_536,
): Dataset =
  ## Creates a single-layer GeoParquet dataset with Zstandard compression and
  ## WKB geometries. Add fields and features to `layer(0)` and close the dataset
  ## to finalize the file. The CRS describes the coordinates as written.
  requireGeoParquet()
  discard reference.rawHandle
  validateCString(name, "layer name")
  if kind == GeometryKind.none:
    raise newException(ValueError, "GeoParquet needs a geometry column")
  if rowGroupSize > high(cint).int:
    raise newException(ValueError, "GeoParquet row group size exceeds the GDAL range")
  result = createVector("Parquet", path)
  discard result.createLayer(
    name,
    kind,
    reference,
    options =
      ["COMPRESSION=ZSTD", "GEOMETRY_ENCODING=WKB", "ROW_GROUP_SIZE=" & $rowGroupSize],
  )

func finite(value: float64): bool =
  classify(value) notin {fcNan, fcInf, fcNegInf}

proc requireMetres(reference: SpatialReference) =
  let handle = reference.rawHandle
  if OSRIsProjected(handle) == 0 or OSRGetLinearUnits(handle, nil) != 1.0:
    raise
      newException(ValueError, "metric samples need a projected CRS with metre units")

proc geometryColumn(layer: OGRLayerH, definition: OGRFeatureDefnH): cint =
  let count = OGR_FD_GetGeomFieldCount(definition)
  if count == 0:
    raise newException(ValueError, "metric samples need point geometries")
  if count == 1:
    return 0

  let geo = GDALGetMetadataItem(layer, "geo", "_PARQUET_METADATA_")
  if geo != nil:
    let metadata =
      try:
        parseJson($geo)
      except JsonParsingError:
        raise newException(ValueError, "invalid GeoParquet geometry metadata")
    let name = metadata{"primary_column"}.getStr
    for index in 0 ..< count:
      let field = OGR_FD_GetGeomFieldDefn(definition, index)
      if name.len > 0 and $OGR_GFld_GetNameRef(field) == name:
        return index
  raise newException(
    ValueError, "layer has multiple geometry columns without a usable primary column"
  )

proc readMetricSamples*(
    layer: Layer, valueField: string, target: SpatialReference = nil
): seq[MetricSample] =
  ## Reads a numeric analyte from the layer's primary point geometry as x/y
  ## samples. Provide a metre-based projected `target` to reproject, or omit it
  ## when the layer already uses metres. Duplicate locations and row order are
  ## preserved. Rows with missing, empty or non-finite measurements or geometry
  ## are skipped. A non-point geometry or unusable CRS raises ValueError.
  ## Resets and consumes the layer's reading cursor, including any active filters.
  validateCString(valueField, "value field")
  let handle = layer.rawHandle
  let definition = OGR_L_GetLayerDefn(handle)
  let index = OGR_FD_GetFieldIndex(definition, valueField.cstring)
  if index < 0:
    raise newException(KeyError, "field not found: " & valueField)
  let field = OGR_FD_GetFieldDefn(definition, index)
  if OGR_Fld_GetType(field) notin [OFTInteger, OFTInteger64, OFTReal] or
      OGR_Fld_GetSubType(field) == OFSTBoolean:
    raise newException(ValueError, "field is not numeric: " & valueField)
  let geometryIndex = geometryColumn(handle, definition)
  let geometryField = OGR_FD_GetGeomFieldDefn(definition, geometryIndex)
  let kind = OGR_GT_Flatten(OGR_GFld_GetType(geometryField))
  if kind notin [wkbPoint, wkbUnknown]:
    raise newException(ValueError, "metric samples need point geometries")

  let sourceHandle = OGR_GFld_GetSpatialRef(geometryField)
  if sourceHandle == nil:
    raise newException(ValueError, "point geometry column has no spatial reference")
  let source = adoptSpatialReference(OSRClone(sourceHandle))
  var reproject: CoordinateTransform
  if target == nil:
    requireMetres(source)
  else:
    requireMetres(target)
    let output = target.clone()
    source.axisOrder = AxisOrder.traditionalGis
    output.axisOrder = AxisOrder.traditionalGis
    reproject = newCoordinateTransform(source, output)

  CPLErrorReset()
  for feature in layer:
    let row = feature.rawHandle
    if OGR_F_IsFieldSetAndNotNull(row, index) == 0:
      continue
    let value = OGR_F_GetFieldAsDouble(row, index)
    if not finite(value):
      continue
    let geometry = OGR_F_GetGeomFieldRef(row, geometryIndex)
    if geometry == nil or OGR_G_IsEmpty(geometry) != 0:
      continue
    if OGR_GT_Flatten(OGR_G_GetGeometryType(geometry)) != wkbPoint:
      raise newException(ValueError, "metric samples need point geometries")
    var x = OGR_G_GetX(geometry, 0)
    var y = OGR_G_GetY(geometry, 0)
    if not finite(x) or not finite(y):
      continue
    if reproject != nil:
      var z = 0.0
      reproject.transform(x, y, z)
      if not finite(x) or not finite(y):
        raise newException(ValueError, "metric coordinate transformation is non-finite")
    result.add MetricSample(x: x, y: y, value: value)
  if cuint(CPLGetLastErrorType()) >= cuint(CE_Failure):
    raise gdalError("could not read metric samples")
