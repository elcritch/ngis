# Remote raster windows and Zarr

## Read a window from an HTTP raster

`openRemoteRaster` accepts an HTTP or HTTPS URL for any raster format supported by the loaded GDAL build. Use `readGrid` with a zero-based pixel window to fetch a typed band. For a Cloud Optimized GeoTIFF on a range-capable server, GDAL can read just the byte ranges needed for the metadata and tiles. Other drivers can require access to more of the file.

```nim
import ngis/gdal

let dataset = openRemoteRaster("https://example.org/survey/nitrate.tif")
let window = initRasterWindow(512, 768, 256, 256)
let values = readGrid[float32](dataset.band(), window)
dataset.close()
```

Set `HttpRasterOptions(useHead: false)` for a signed GET URL without HEAD permission. For a URL without a query or fragment, set `sidecars: true` to discover external overviews, masks, or other companion files served alongside it. Supply `allowedDrivers` and `driverOptions` to control format detection. GDAL virtual paths such as `/vsis3/...` also work through the existing `openRaster` API on builds that provide those handlers.

## Read an analyte and time window from Zarr

Store each analyte in a named array, with Y and X as the last two dimensions. Put time or other dimensions before those axes. The remote URL identifies the store directory. Publish consolidated metadata so GDAL can open the store when the server does not list directories.

```nim
import ngis/gdal

let dataset = openRemoteZarr("https://example.org/surveys/field.zarr")
let group = dataset.rootGroup()
let nitrate = group["nitrate"]
let window = initRasterWindow(512, 768, 256, 256)
let values = readGrid[float32](nitrate, window, indices = [2'u64])
dataset.close()
```

`indices` contains one zero-based index for each dimension before Y and X. For an array ordered `[time, depth, y, x]`, pass a time and depth index. Use `readArrayData` with an `ArraySlice` to read more than one index along those dimensions or when your array uses another axis order. The window preserves the stored row order. Query each dimension's `indexingVariable` to read its coordinates. The Zarr driver fetches the chunks needed by the requested slice.

## Create a georeferenced Zarr store

```nim
import std/options
import ngis/gdal

proc saveSurvey(path: string, layout: RasterLayout, timeCount: Positive,
    values: openArray[float32]) =
  let dataset = createZarr(path, version = ZarrVersion.v2)
  defer: dataset.close()
  let group = dataset.rootGroup()
  let axes = group.createRasterDimensions(layout)
  let time = group.createDimension("time", uint64(timeCount), "TEMPORAL", "FUTURE")
  let nitrate = group.createZarrArray("nitrate", [time, axes.y, axes.x], float32,
    chunkShape = [1, 128, 128])
  nitrate.units = "mg/kg"
  nitrate.noData = some(NaN)
  nitrate.spatialReference = newSpatialReference(layout.crs, AxisOrder.traditionalGis)
  nitrate.write(values)
```

Write values in row-major dimension order. Use `writeSlab` or the typed slice `write` overload to write individual time slices. `createRasterDimensions` stores pixel-center coordinates. For named time coordinates, create a one-dimensional `time` array and assign it to `time.indexingVariable`. Let GDAL release all dataset, group, dimension, and array handles before publishing the directory so it can finish consolidated metadata. GDAL supports both Zarr v2 and v3. Gzip is the default chunk compression in `createZarrArray`.

`hasHttpRasterAccess()` reports whether the loaded GDAL includes its libcurl filesystem. For the downloaded static build, enable both `static` and `http`. [Static GDAL guide](static_gdal.md)
