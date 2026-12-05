# Static GDAL builds

Enable the Nimble feature named `static` with `atlas install --feature=static` at the `ngis` root. If your application depends on `ngis`, use `atlas install --feature=ngis.static`. `-d:gdalStatic` is the equivalent compiler switch. Import `ngis/gdal` or `ngis/gdal/api` to include the GDAL backend.

## Automatic build

On Linux and macOS, the first static GDAL compilation downloads the official GDAL 3.13.3 source archive over HTTPS, verifies its SHA-256 digest, and builds it with CMake. Install a C/C++ toolchain, CMake, and the PROJ development package first. Ninja is used when available. CMake honors `CMAKE_PREFIX_PATH` when finding dependencies and `CMAKE_BUILD_PARALLEL_LEVEL` when building.

Subsequent builds reuse the installed archive in the platform's user cache under `ngis/gdal`. Use `-d:gdalStaticBuildDir=/path/to/cache` to select a different cache root. Builds sharing a cache wait for its current build. On failure, the compiler reports the path to the configure, build, or install log. An interrupted build can resume when you compile again.

The bundled build includes MEM, VRT, GeoJSON, GeoTIFF/COG, PNG, JPEG, and Zarr. It uses GDAL's internal codec libraries where applicable and links to the installed PROJ library. Linking GDAL into the executable can still leave shared dependencies such as PROJ or the C++ standard library. If deploying to a machine without the build's data directories, provide the GDAL and PROJ data needed by your operations with `GDAL_DATA` and `PROJ_DATA`.

For HTTP range reads and HTTP-hosted Zarr, install libcurl development files and enable `atlas install --feature=static --feature=http`. In a consuming project use `--feature=ngis.static --feature=ngis.http`. `-d:gdalStaticHttp` selects the same build with compiler switches. The HTTP archive is cached separately and can link to the installed shared libcurl. See the [remote raster guide](remote_rasters.md).

## GeoParquet support

Enable `static` and `geoparquet` together to include the Parquet vector driver in the automatic GDAL build.

```sh
atlas install --feature=static --feature=geoparquet
```

In a consuming project, use `--feature=ngis.static --feature=ngis.geoparquet`. The equivalent compiler switches are `-d:gdalStatic -d:gdalGeoParquet`. Add the `http` feature to the same build to read through GDAL's HTTP filesystem.

The first build downloads the official Apache Arrow 26.0.1 source release, verifies its SHA-256 digest, and builds static Arrow C++ and Parquet libraries before building GDAL. Install CMake 3.26 or newer and the system Zstandard development package (`libzstd-dev` on Debian or Ubuntu, `zstd` on macOS with Homebrew). Set `CMAKE_PREFIX_PATH` if Zstandard is installed outside CMake's default search paths.

The Arrow and Parquet archives are cached and reused across the GeoParquet profiles. The build supports Zstandard, Snappy, gzip, LZ4, and Brotli. Zstandard is linked from the installed shared library. The first compilation takes longer while the native dependencies build, and the cache includes separate Arrow configure, build, and install logs. For custom builds, supply the archives and their transitive libraries in `gdalStaticDeps` together with the GDAL archive and headers.

## Custom archive

For additional drivers, cross-compilation, or Windows, build GDAL for your target and point the compiler at its **static** archive and matching headers. For example, on Unix:

```sh
nim c -d:gdalStatic -d:gdalStaticLib=/opt/static-gdal/lib/libgdal.a \
  --passC:-I/opt/static-gdal/include \
  '-d:gdalStaticDeps=-L/opt/proj/lib -lproj -lstdc++' app.nim
```

The example dependency flags are for a GCC C++ runtime. Supply the actual flags for your GDAL build and toolchain. `gdalStaticDeps` is appended after the archive so linkers can resolve its dependencies in order. With MSVC, supply a static `.lib` and its matching CRT and dependency libraries. Providing `gdalStaticLib` skips the automatic download and build.

The linker resolves raw procedures used by the program against the archive. `isGdalLoaded()` returns `true` from startup, `gdalLibraryPath()` returns an empty string, and `loadGdal()` succeeds without a path. Driver availability still depends on the selected GDAL build.

## License

GDAL is primarily MIT-licensed. Preserve its copyright and license notices when distributing it, including the applicable notices in GDAL's `LICENSE.TXT`. The optional drivers and external libraries in the distributed build can have their own licensing terms. [GDAL license](https://gdal.org/en/stable/license.html)
