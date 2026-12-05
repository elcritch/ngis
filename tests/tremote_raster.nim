import std/[options, os, osproc, streams, strutils, tempfiles, unittest]
import ngis/gdal

proc writeCog(path: string) =
  let dataset = createRaster(uint16, 1024, 1024)
  defer:
    dataset.close()
  var values = newSeq[uint16](1024 * 1024)
  for y in 0 ..< 1024:
    for x in 0 ..< 1024:
      values[y * 1024 + x] = uint16(x + 3 * y)
  dataset.band().write(values)
  dataset.writeGeoTiff(
    path,
    GeoTiffOptions(
      cloudOptimized: true,
      creationOptions: @["BLOCKSIZE=128", "COMPRESS=NONE", "OVERVIEWS=NONE"],
    ),
  )

proc writeZarrFixture(path: string, version: ZarrVersion) =
  let dataset = createZarr(path, version)
  defer:
    dataset.close()
  let root = dataset.rootGroup()
  let layout =
    initRasterLayout(8, 8, initBounds(500000, 4500000, 500080, 4500080), "EPSG:32631")
  let axes = root.createRasterDimensions(layout)
  let time = root.createDimension("time", 3, "TEMPORAL", "FUTURE")
  let observations = root.createZarrArray(
    "nitrate", [time, axes.y, axes.x], float32, chunkShape = [1, 4, 4]
  )
  observations.spatialReference =
    newSpatialReference(layout.crs, AxisOrder.traditionalGis)
  observations.noData = some(-9999.0)
  observations.units = "mg/kg"
  var values = newSeq[float32](3 * 8 * 8)
  for t in 0 ..< 3:
    for y in 0 ..< 8:
      for x in 0 ..< 8:
        values[(t * 8 + y) * 8 + x] = float32(1000 * t + 10 * y + x)
  observations.write(values)
  let other = root.createZarrArray(
    "potassium", [time, axes.y, axes.x], float32, chunkShape = [1, 4, 4]
  )
  other.write(values)

proc startOrigin(directory: string): osproc.Process =
  let script = currentSourcePath().parentDir / "fixtures" / "raster_http_origin.py"
  result = startProcess(
    "python3", args = [script, directory], options = {poUsePath, poStdErrToStdOut}
  )

proc stopOrigin(server: osproc.Process) =
  if server.running:
    server.terminate()
    discard server.waitForExit()
  server.close()

proc originUrl(server: osproc.Process): string =
  let port = parseInt(server.outputStream.readLine())
  result = "http://127.0.0.1:" & $port

proc hasZarr(): bool =
  for driver in drivers():
    if driver.name == "Zarr":
      return true

when defined(expectHttpZarr):
  test "the static profile includes HTTP and Zarr":
    check gdalStaticEnabled
    check hasHttpRasterAccess()
    check hasZarr()

proc checkZarr(dataset: Dataset) =
  let root = dataset.rootGroup()
  let nitrate = root["nitrate"]
  check nitrate.shape == @[3'u64, 8, 8]
  check nitrate.units == "mg/kg"
  check nitrate.noData == some(-9999.0)
  check "32631" in nitrate.spatialReference.toWkt.split('"')
  let window = initRasterWindow(5, 5, 2, 2)
  let grid = readGrid[float32](nitrate, window, [1'u64])
  check grid.data == @[1055'f32, 1056, 1065, 1066]
  let axes = nitrate.dimensions
  check axes[1].indexingVariable.get.readSlab([5'u64], [2'u64], float64) ==
    @[4500025.0, 4500015.0]
  expect ValueError:
    discard readGrid[float32](nitrate, window)
  expect ValueError:
    discard readGrid[float32](nitrate, initRasterWindow(7, 7, 2, 2), [1'u64])

suite "remote GDAL raster windows":
  test "invalid HTTP URL syntax fails before GDAL opens a dataset":
    for url in [
      "local.tif", "file:///var/tmp/map.tif", "https:///map.tif", "http://a/\0"
    ]:
      expect ValueError:
        discard openRemoteRaster(url)

  test "sidecar discovery requires a URL without a query or fragment":
    for suffix in ["?key=abc", "#page", "?", "#"]:
      expect ValueError:
        discard openRemoteRaster(
          "https://example.org/field.tif" & suffix,
          http = HttpRasterOptions(sidecars: true),
        )

  if hasHttpRasterAccess():
    test "windowed COG access transfers a fraction of the file and keeps the query":
      let folder = createTempDir("ngis-range-", "")
      defer:
        removeDir(folder)
      let path = folder / "field.tif"
      writeCog(path)
      let server = startOrigin(folder)
      defer:
        stopOrigin(server)
      let url = originUrl(server) & "/field.tif?key=a%2Bb&value=x%20y"
      let dataset = openRemoteRaster(url, allowedDrivers = ["GTiff"])
      defer:
        dataset.close()
      let grid = readGrid[uint16](dataset.band(), initRasterWindow(812, 843, 2, 2))
      check grid.data == @[3341'u16, 3342, 3344, 3345]
      var transferred = 0
      for line in lines(folder / "http.log"):
        let fields = line.split('|')
        check fields[1] == "/field.tif?key=a%2Bb&value=x%20y"
        if fields[0] == "GET":
          check fields[3].startsWith("bytes=")
          transferred += parseInt(fields[2])
      check transferred > 0
      check BiggestInt(transferred) < getFileSize(path) div 4

suite "Zarr geospatial arrays":
  if hasZarr():
    test "local Zarr versions preserve coordinates, metadata, and typed windows":
      let folder = createTempDir("ngis-zarr-", "")
      defer:
        removeDir(folder)
      for version in [ZarrVersion.v2, ZarrVersion.v3]:
        let path = folder / ($version & ".zarr")
        writeZarrFixture(path, version)
        let dataset = openZarr(path)
        checkZarr(dataset)
        dataset.close()

    if hasHttpRasterAccess():
      test "remote Zarr reads a single selected value chunk without directory indexes":
        let folder = createTempDir("ngis-remote-zarr-", "")
        defer:
          removeDir(folder)
        writeZarrFixture(folder / "field.zarr", ZarrVersion.v2)
        let server = startOrigin(folder)
        defer:
          stopOrigin(server)
        let dataset = openRemoteZarr(originUrl(server) & "/field.zarr/")
        defer:
          dataset.close()
        checkZarr(dataset)
        let requests = readFile(folder / "http.log")
        check "/field.zarr/.zmetadata" in requests
        var valueChunks: seq[string]
        for line in requests.splitLines():
          let fields = line.split('|')
          if fields.len > 1 and fields[0] == "GET" and (
            fields[1].startsWith("/field.zarr/nitrate/") or
            fields[1].startsWith("/field.zarr/potassium/")
          ):
            valueChunks.add(fields[1])
        check valueChunks == @["/field.zarr/nitrate/1.1.1"]
