import std/[json, options, strutils, unittest]
import ngis/gdal
import ngis/gdal/api

suite "GeoParquet point observations":
  when gdalRuntimeEnabled:
    doAssert not hasGeoParquet()
    loadGdal()

  test "writes Zstandard row groups and preserves 13,000 readings for IDW":
    when defined(gdalGeoParquet) or defined(feature.ngis.geoparquet) or
        defined(features.ngis.geoparquet):
      require hasGeoParquet()
    if not hasGeoParquet():
      expect IOError:
        discard openGeoParquet("missing.parquet")
      skip()
    else:
      const path = "/vsimem/ngis-geoparquet-readings.parquet"
      defer:
        discard VSIUnlink(path)
      let output =
        createGeoParquet(path, newSpatialReference(32636), rowGroupSize = 4096)
      let readings = output.layer(0)
      readings.addField(FieldSpec(name: "nitrogen", kind: fkReal))
      readings.addField(FieldSpec(name: "potassium", kind: fkInteger64))
      for i in 0 ..< 13_000:
        let row = readings.newFeature()
        row.setGeometry(newPoint(500_000 + float64(i div 2), 3_900_000))
        row.setField("nitrogen", float64(i))
        if i == 0:
          row.setField("potassium", 75'i64)
        readings.add(row)
      output.close()

      let input = openGeoParquet(path)
      defer:
        input.close()
      check input.driver.name == "Parquet"
      let stored = input.layer(0)
      let handle = stored.rawHandle
      check $GDALGetMetadataItem(handle, "NUM_ROW_GROUPS", "_PARQUET_") == "4"
      for group in 0 ..< 4:
        for column in 0 ..< 3:
          let key = "ROW_GROUPS[" & $group & "].COLUMNS[" & $column & "].COMPRESSION"
          check ($GDALGetMetadataItem(handle, key.cstring, "_PARQUET_")).toLowerAscii ==
            "zstd"
      let geo = parseJson($GDALGetMetadataItem(handle, "geo", "_PARQUET_METADATA_"))
      check geo["primary_column"].getStr == "geometry"
      check geo["columns"]["geometry"]["encoding"].getStr == "WKB"

      let samples = stored.readMetricSamples("nitrogen")
      check samples.len == 13_000
      check samples[0] == MetricSample(x: 500_000, y: 3_900_000, value: 0)
      check samples[1] == MetricSample(x: 500_000, y: 3_900_000, value: 1)
      check samples[^1] == MetricSample(x: 506_499, y: 3_900_000, value: 12_999)
      check stored.readMetricSamples("potassium") ==
        @[MetricSample(x: 500_000, y: 3_900_000, value: 75)]
      let model = initInterpolator(samples, maxSamples = 20_000)
      check model.predict(500_000, 3_900_000).get().value == 0.5

  test "uses GeoParquet's declared primary geometry and its CRS":
    if not hasGeoParquet():
      skip()
    else:
      const path = "/vsimem/ngis-geoparquet-primary-geometry.parquet"
      defer:
        discard VSIUnlink(path)
      let projected = newSpatialReference(32636)
      var projJson: cstring
      require OSRExportToPROJJSON(
        projected.rawHandle, cast[cstringArray](addr projJson), nil
      ) == OGRERR_NONE
      defer:
        VSIFree(projJson)
      let metadata = %*{
        "version": "1.1.0",
        "primary_column": "survey",
        "columns": {
          "geometry": {"encoding": "WKB", "geometry_types": ["Point"]},
          "survey": {
            "encoding": "WKB", "geometry_types": ["Point"], "crs": parseJson($projJson)
          },
        },
      }
      const option = "OGR_PARQUET_GEO_METADATA"
      CPLSetThreadLocalConfigOption(option, ($metadata).cstring)
      defer:
        CPLSetThreadLocalConfigOption(option, nil)
      let output = createGeoParquet(path, newSpatialReference(4326))
      let layer = output.layer(0)
      let surveyField = newGeometryFieldDefinition("survey", wkbPoint)
      OGR_GFld_SetSpatialRef(surveyField.rawHandle, projected.rawHandle)
      require OGR_L_CreateGeomField(layer.rawHandle, surveyField.rawHandle, 0) ==
        OGRERR_NONE
      layer.addField(FieldSpec(name: "nitrogen", kind: fkReal))
      let row = layer.newFeature()
      row.setGeometry(newPoint(33, 35))
      let survey = newPoint(500_000, 3_900_000)
      require OGR_F_SetGeomField(row.rawHandle, 1, survey.rawHandle) == OGRERR_NONE
      row.setField("nitrogen", 12.5)
      layer.add(row)
      output.close()

      let input = openGeoParquet(path)
      defer:
        input.close()
      check input.layer(0).readMetricSamples("nitrogen") ==
        @[MetricSample(x: 500_000, y: 3_900_000, value: 12.5)]

  test "reads finite point measurements with explicit CRS transformation":
    let dataset = createVector()
    let layer =
      dataset.createLayer("readings", GeometryKind.point, newSpatialReference(4326))
    layer.addField(FieldSpec(name: "nitrogen", kind: fkReal))
    layer.addField(FieldSpec(name: "label", kind: fkString))
    for i, value in [7.25, NaN, Inf, NegInf, 14.5]:
      let row = layer.newFeature()
      if i < 4:
        row.setGeometry(newPoint(2, 1))
      row.setField("nitrogen", value)
      layer.add(row)
    let target = newSpatialReference(3857)
    let originalAxisOrder = target.axisMappingStrategy
    expect ValueError:
      discard layer.readMetricSamples("nitrogen")
    expect ValueError:
      discard layer.readMetricSamples("nitrogen", newSpatialReference(2263))
    expect ValueError:
      discard layer.readMetricSamples("label", target)
    expect KeyError:
      discard layer.readMetricSamples("missing", target)
    let samples = layer.readMetricSamples("nitrogen", target)
    require samples.len == 1
    check abs(samples[0].x - 222_638.9816) < 0.01
    check abs(samples[0].y - 111_325.1429) < 0.01
    check samples[0].value == 7.25
    check target.axisMappingStrategy == originalAxisOrder

  test "rejects non-point layers even when empty":
    let dataset = createVector()
    let layer =
      dataset.createLayer("lines", GeometryKind.lineString, newSpatialReference(3857))
    layer.addField(FieldSpec(name: "nitrogen", kind: fkReal))
    expect ValueError:
      discard layer.readMetricSamples("nitrogen")
