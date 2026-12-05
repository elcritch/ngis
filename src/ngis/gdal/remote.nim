## Read-only HTTP access to GDAL datasets through its range-capable filesystem.
import std/[strutils, uri]
import ./[api, datasetops, datasets]
import ./private/resources

type HttpRasterOptions* = object ## HTTP options for a single-file raster.
  useHead*: bool = true ## Allow a HEAD request before reading the file.
  sidecars*: bool ## Discover external overviews, masks and other companion files.

proc hasHttpRasterAccess*(): bool =
  ## Report whether the loaded GDAL provides its HTTP random-access handler.
  if isGdalLoaded():
    let prefixes = VSIGetFileSystemsPrefixes()
    defer:
      CSLDestroy(prefixes)
    result = "/vsicurl/" in copyStrings(prefixes)

proc checkHttpUrl(url: string): Uri =
  if url.len == 0 or '\0' in url or '\r' in url or '\n' in url:
    raise newException(ValueError, "expected an HTTP or HTTPS dataset URL")
  result = parseUri(url)
  if result.hostname.len == 0 or result.scheme.toLowerAscii notin ["http", "https"]:
    raise newException(ValueError, "expected an HTTP or HTTPS dataset URL")

proc requireHttpRasterAccess() =
  if not hasHttpRasterAccess():
    raise newException(IOError, "GDAL HTTP raster access requires libcurl support")

proc openRemoteRaster*(
    url: string,
    allowedDrivers: openArray[string] = [],
    driverOptions: openArray[string] = [],
    http = HttpRasterOptions(),
): Dataset =
  ## Open a read-only HTTP(S) raster. The driver and origin determine whether reads
  ## can use byte ranges. With the defaults, GDAL reads the file and its internal
  ## overviews without probing for sibling files. The result supports readGrid.
  ## Sidecar discovery requires a URL without a query or fragment.
  discard checkHttpUrl(url)
  if http.sidecars and ('?' in url or '#' in url):
    # GDAL appends sibling suffixes to the full URL, including its query.
    raise newException(
      ValueError, "raster sidecars require a URL without a query or fragment"
    )
  requireHttpRasterAccess()
  let head = if http.useHead: "yes" else: "no"
  let emptyDir = if http.sidecars: "no" else: "yes"
  let path =
    "/vsicurl?use_head=" & head & "&empty_dir=" & emptyDir & "&url=" &
    encodeUrl(url, usePlus = false)
  result = openRaster(path, allowedDrivers = allowedDrivers, options = driverOptions)

proc openRemoteZarr*(url: string, driverOptions: openArray[string] = []): Dataset =
  ## Open an HTTP(S) Zarr store through the multidimensional API. The base URL has
  ## no query or fragment. Publish consolidated metadata if listings are unavailable.
  let parsed = checkHttpUrl(url)
  if parsed.query.len > 0 or parsed.anchor.len > 0 or '"' in url or '?' in url or
      '#' in url:
    raise
      newException(ValueError, "expected a Zarr store URL without a query or fragment")
  requireHttpRasterAccess()
  let path = "ZARR:\"/vsicurl/" & url.strip(chars = {'/'}, leading = false) & "\""
  result = openDataset(
    path,
    initDatasetOpenOptions(
      kinds = {DatasetKind.multidimensional},
      allowedDrivers = ["Zarr"],
      driverOptions = driverOptions,
    ),
  )
