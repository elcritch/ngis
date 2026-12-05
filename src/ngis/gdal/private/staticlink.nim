## Build-time GDAL linking. Always specify an archive instead of using -lgdal.
import std/[os, strutils]

const
  gdalStaticLib {.strdefine.} = ""
  gdalStaticDeps {.strdefine.} = ""
  gdalStaticBuildDir {.strdefine.} = ""

when gdalStaticLib.len > 0:
  const archive = gdalStaticLib
  const dependencies = gdalStaticDeps
elif defined(windows):
  {.
    error:
      "Static GDAL requires -d:gdalStaticLib=<path to the static GDAL library> on Windows"
  .}
else:
  const cacheRoot =
    if gdalStaticBuildDir.len > 0:
      gdalStaticBuildDir
    else:
      getCacheDir() / "ngis" / "gdal"
  const script = currentSourcePath().parentDir / "build_static_gdal.cmake"
  const withHttp =
    defined(gdalStaticHttp) or defined(feature.ngis.http) or defined(features.ngis.http)
  const withGeoParquet =
    defined(gdalGeoParquet) or defined(feature.ngis.geoparquet) or
    defined(features.ngis.geoparquet)
  const provision = gorgeEx(
    "cmake " & quoteShell("-DNGIS_GDAL_CACHE=" & cacheRoot) & " " &
      quoteShell("-DNGIS_GDAL_TARGET=" & hostOS & "-" & hostCPU) &
      (if withHttp: " -DNGIS_GDAL_HTTP=ON" else: " -DNGIS_GDAL_HTTP=OFF") & (
      if withGeoParquet: " -DNGIS_GDAL_GEOPARQUET=ON" else: " -DNGIS_GDAL_GEOPARQUET=OFF"
    ) & " -P " & quoteShell(script)
  )
  when provision.exitCode != 0:
    const arrowHint =
      if withGeoParquet:
        " For GeoParquet, also install static Apache Arrow and Parquet with Zstandard."
      else:
        ""
    {.
      error:
        "Could not build static GDAL. Install CMake, a C/C++ toolchain and PROJ " &
        "development files (also libcurl development files with the http feature), " &
        "or supply -d:gdalStaticLib." & arrowHint & "\n" & provision.output
    .}
  const prefix = provision.output.strip
  const archive = prefix / "lib" / "libgdal.a"
  const includeFlag = quoteShell("-I" & (prefix / "include"))
  {.passC: includeFlag.}
  const config = quoteShell(prefix / "bin" / "gdal-config")
  const libs = staticExec(config & " --libs").replace("-L" & (prefix / "lib") & " ", "")
  const privateLibs = staticExec(config & " --dep-libs")
  const dependencies = block:
    var flags: seq[string]
    for token in parseCmdLine(libs & " " & privateLibs):
      if token != "-lgdal" and token != archive:
        flags.add(quoteShell(token))
    flags.join(" ") & " " & gdalStaticDeps

when declared(archive):
  when archive.splitFile.ext.toLowerAscii notin [".a", ".lib"] or not fileExists(
    archive
  ):
    {.
      error:
        "Static GDAL archive not found at " & archive &
        "; supply an existing archive with -d:gdalStaticLib"
    .}
  const linkFlags = quoteShell(archive) & " " & dependencies
  {.passL: linkFlags.}
