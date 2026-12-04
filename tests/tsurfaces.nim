import std/[math, options, os, strutils, tempfiles, unittest]
import ngis/gdal
import ngis/gdal/api

suite "analyte GeoTIFF workflow":
  let spec =
    GridSpec(originX: 500000, originY: 4500000, cellSize: 10, columns: 2, rows: 2)
  let layout = initRasterLayout(spec, "EPSG:32631")

  test "write clipped numeric samples and recover georeferencing, units and pixels":
    let scratch = createTempDir("ngis-surfaces-", "")
    defer:
      removeDir(scratch)
    let path = scratch / "analyte.tif"
    let clip = geometryFromWkt(
      "POLYGON ((500000 4500000, 500010 4500000, 500010 4500020, " &
        "500000 4500020, 500000 4500000))"
    )
    let values = initRasterGrid(2, 2, @[0'f32, 99, 14, 99])
    writeGeoTiff(
      path,
      layout,
      values,
      clip = clip,
      noData = -9999,
      metadata =
        RasterMetadata(name: "nitrate", units: "mg/kg", attributes: @[("SURVEY", "1")]),
    )
    let dataset = openRaster(path)
    defer:
      dataset.close()
    let band = dataset.band()
    check GDALGetRasterDataType(band.rawHandle) == GDT_Float32
    check dataset.geoTransform == [500000.0, 10, 0, 4500020, 0, -10]
    check "32631" in dataset.spatialReference.toWkt.split("\"")
    check band.description == "nitrate"
    check band.units == "mg/kg"
    check band.noData == some(-9999.0)
    check dataset.metadata("SURVEY") == some("1")
    check readGrid[float32](band).data == @[0'f32, -9999, 14, -9999]
    let scale =
      initThresholdScale([10.0], [Rgba8(b: 255, a: 255), Rgba8(r: 255, a: 255)])
    let preview = band.readColors(scale, initRasterWindow(0, 1, 2, 1), 2, 1)
    check preview.data == @[Rgba8(r: 255, a: 255), Rgba8()]

  test "COG output retains nodata and a failed replacement leaves the original":
    let scratch = createTempDir("ngis-surfaces-", "")
    defer:
      removeDir(scratch)
    let path = scratch / "analyte.tif"
    let values = initRasterGrid(2, 2, @[1.0, NaN, 3.0, 4.0])
    writeGeoTiff(path, layout, values, GeoTiffOptions(cloudOptimized: true))
    let before = readFile(path)
    let dataset = openRaster(path)
    check dataset.metadata("LAYOUT", "IMAGE_STRUCTURE") == some("COG")
    check classify(readGrid[float64](dataset.band())[1, 0]) == fcNan
    dataset.close()
    expect ValueError:
      dataset.writeGeoTiff(path)
    check readFile(path) == before

  test "geometry values burn in order and leave uncovered cells missing":
    let all = geometryFromWkt(
      "POLYGON ((500000 4500000, 500020 4500000, 500020 4500020, " &
        "500000 4500020, 500000 4500000))"
    )
    let northwest = geometryFromWkt(
      "POLYGON ((500000 4500010, 500010 4500010, 500010 4500020, " &
        "500000 4500020, 500000 4500010))"
    )
    let burned = rasterizeValues(
      layout,
      [
        RasterizedGeometry(geometry: all, value: 2),
        RasterizedGeometry(geometry: northwest, value: 7),
      ],
    )
    check burned.data == @[7.0, 2, 2, 2]
    let one =
      rasterizeValues(layout, [RasterizedGeometry(geometry: northwest, value: 0)])
    check one[0, 0] == 0
    check classify(one[1, 0]) == fcNan
