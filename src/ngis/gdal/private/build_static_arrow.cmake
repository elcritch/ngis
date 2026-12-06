# Build the Arrow C++ and Parquet archives once for all GDAL GeoParquet profiles.
function(build_static_arrow target_cache profile result)
  if(CMAKE_VERSION VERSION_LESS 3.26)
    message(FATAL_ERROR "The automatic Arrow and Parquet build requires CMake 3.26 or newer")
  endif()
  set(version "26.0.1")
  set(sha256 "1dd1b6701d9de58a4ed82b107539682f46ef6b9e22747e18e03204125c05a987")
  set(component "apache-arrow-${version}")
  string(SUBSTRING "${profile}" 0 12 profile)
  set(cache "${target_cache}/arrow-${version}-${profile}")
  set(prefix "${cache}/install")
  file(MAKE_DIRECTORY "${cache}")
  file(LOCK "${cache}/build.lock" GUARD FUNCTION TIMEOUT 1800)
  if(NOT EXISTS "${cache}/complete" OR NOT EXISTS "${prefix}/lib/libarrow.a"
      OR NOT EXISTS "${prefix}/lib/libparquet.a"
      OR NOT EXISTS "${prefix}/lib/libarrow_bundled_dependencies.a"
      OR NOT EXISTS "${prefix}/lib/cmake/Arrow/ArrowConfig.cmake"
      OR NOT EXISTS "${prefix}/lib/cmake/Parquet/ParquetConfig.cmake")
    prepare_source("${cache}" "${component}"
      "https://archive.apache.org/dist/arrow/arrow-${version}/${component}.tar.gz" "${sha256}")
    set(boost_options)
    if(CMAKE_VERSION VERSION_GREATER_EQUAL 4.5)
      # Boost.Locale 1.92 groups locale.hpp under the adjacent locale directory.
      # CMake 4.5 requires all files in a TREE group to be under its root.
      set(boost_hook "${cache}/boost-locale.cmake")
      file(WRITE "${boost_hook}" [=[
set(locale_project "${CMAKE_CURRENT_SOURCE_DIR}/libs/locale/CMakeLists.txt")
file(READ "${locale_project}" locale_config)
string(REPLACE
  [==[source_group(TREE "${CMAKE_CURRENT_SOURCE_DIR}/include/boost/locale" PREFIX "headers"]==]
  [==[source_group(TREE "${CMAKE_CURRENT_SOURCE_DIR}/include/boost" PREFIX "headers"]==]
  fixed_locale_config "${locale_config}")
if(NOT fixed_locale_config STREQUAL locale_config)
  file(WRITE "${locale_project}" "${fixed_locale_config}")
endif()
]=])
      list(APPEND boost_options "-DCMAKE_PROJECT_Boost_INCLUDE_BEFORE=${boost_hook}")
    endif()
    build_project("${cache}" "arrow" "${cache}/${component}/cpp"
      -DARROW_BUILD_STATIC=ON -DARROW_BUILD_SHARED=OFF -DARROW_BUILD_TESTS=OFF
      -DARROW_PARQUET=ON -DARROW_FILESYSTEM=ON
      -DARROW_MIMALLOC=OFF -DARROW_JEMALLOC=OFF
      -DARROW_DEPENDENCY_SOURCE=BUNDLED -DCMAKE_TLS_VERIFY=ON
      -DARROW_WITH_ZSTD=ON -Dzstd_SOURCE=SYSTEM -DARROW_ZSTD_USE_SHARED=ON
      -DARROW_WITH_SNAPPY=ON -DARROW_WITH_LZ4=ON -DARROW_WITH_BROTLI=ON ${boost_options})
    file(WRITE "${cache}/complete" "${sha256}\n")
  endif()
  set("${result}" "${prefix}" PARENT_SCOPE)
endfunction()
