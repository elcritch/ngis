cmake_minimum_required(VERSION 3.18)

function(prepare_source cache component url sha256)
  get_filename_component(filename "${url}" NAME)
  set(archive "${cache}/${filename}")
  set(source "${cache}/${component}")
  if(EXISTS "${archive}")
    file(SHA256 "${archive}" actual)
    if(NOT actual STREQUAL sha256)
      file(REMOVE "${archive}")
    endif()
  endif()
  if(NOT EXISTS "${archive}")
    file(DOWNLOAD "${url}" "${archive}.part"
      TLS_VERIFY ON EXPECTED_HASH "SHA256=${sha256}"
      STATUS download_status INACTIVITY_TIMEOUT 60)
    list(GET download_status 0 download_code)
    if(NOT download_code EQUAL 0)
      message(FATAL_ERROR "${component} download failed: ${download_status}")
    endif()
    file(RENAME "${archive}.part" "${archive}")
  endif()
  if(NOT IS_DIRECTORY "${source}")
    file(REMOVE_RECURSE "${cache}/extracting")
    file(MAKE_DIRECTORY "${cache}/extracting")
    file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${cache}/extracting")
    file(RENAME "${cache}/extracting/${component}" "${source}")
    file(REMOVE_RECURSE "${cache}/extracting")
  endif()
endfunction()

function(run_step cache step)
  set(log "${cache}/${step}.log")
  execute_process(COMMAND ${ARGN} RESULT_VARIABLE code OUTPUT_FILE "${log}" ERROR_FILE "${log}")
  if(NOT code STREQUAL "0")
    message(FATAL_ERROR "Static ${step} failed (${code}). See ${log}")
  endif()
endfunction()

function(build_project cache component source)
  set(build "${cache}/build")
  set(generator)
  find_program(ninja ninja)
  if(ninja AND NOT DEFINED ENV{CMAKE_GENERATOR} AND NOT EXISTS "${build}/CMakeCache.txt")
    set(generator -G Ninja)
  endif()
  set(parallel)
  if(NOT DEFINED ENV{CMAKE_BUILD_PARALLEL_LEVEL})
    include(ProcessorCount)
    ProcessorCount(processors)
    if(processors GREATER 8)
      set(processors 8)
    elseif(processors LESS 1)
      set(processors 1)
    endif()
    set(parallel --parallel "${processors}")
  endif()
  run_step("${cache}" "${component}-configure"
    "${CMAKE_COMMAND}" -S "${source}" -B "${build}" ${generator}
    "-DCMAKE_INSTALL_PREFIX=${cache}/install" -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_BUILD_TYPE=Release ${ARGN})
  run_step("${cache}" "${component}-build"
    "${CMAKE_COMMAND}" --build "${build}" --config Release ${parallel})
  run_step("${cache}" "${component}-install"
    "${CMAKE_COMMAND}" --install "${build}" --config Release)
endfunction()

set(version "3.13.3")
set(sha256 "a3348c2102dd91962290007d7c293b467bb1b0cd89f086f24bb97b9b653a9804")
get_filename_component(target_cache "${NGIS_GDAL_CACHE}/${NGIS_GDAL_TARGET}" ABSOLUTE)
file(SHA256 "${CMAKE_SCRIPT_MODE_FILE}" profile)
set(geoparquet)
if(NGIS_GDAL_GEOPARQUET)
  set(arrow_script "${CMAKE_CURRENT_LIST_DIR}/build_static_arrow.cmake")
  include("${arrow_script}")
  file(SHA256 "${arrow_script}" arrow_profile)
  string(SHA256 profile "${profile}${arrow_profile}")
  build_static_arrow("${target_cache}" "${profile}" arrow_prefix)
  # Preserve absolute archive paths when exporting the link flags to Nim.
  list(APPEND geoparquet -DOGR_ENABLE_DRIVER_PARQUET=ON -DGDAL_USE_ARROW=ON
    -DGDAL_USE_PARQUET=ON -DARROW_USE_STATIC_LIBRARIES=ON -DGDAL_SPLIT_EXPORTED_LIBS=OFF
    "-DArrow_DIR=${arrow_prefix}/lib/cmake/Arrow"
    "-DParquet_DIR=${arrow_prefix}/lib/cmake/Parquet")
endif()
string(SUBSTRING "${profile}" 0 12 profile)
if(NGIS_GDAL_HTTP)
  string(APPEND profile "-http")
endif()
if(NGIS_GDAL_GEOPARQUET)
  string(APPEND profile "-geoparquet")
endif()
set(cache "${target_cache}/${version}-${profile}")
set(prefix "${cache}/install")

file(MAKE_DIRECTORY "${cache}")
file(LOCK "${cache}/build.lock" GUARD PROCESS TIMEOUT 1200)
if(NOT EXISTS "${cache}/complete" OR NOT EXISTS "${prefix}/lib/libgdal.a"
    OR NOT EXISTS "${prefix}/bin/gdal-config" OR NOT EXISTS "${prefix}/include/gdal.h")
  set(component "gdal-${version}")
  prepare_source("${cache}" "${component}"
    "https://download.osgeo.org/gdal/${version}/${component}.tar.xz" "${sha256}")
  build_project("${cache}" "gdal" "${cache}/${component}"
    -DBUILD_SHARED_LIBS=OFF -DBUILD_APPS=OFF -DBUILD_TESTING=OFF
    -DBUILD_PYTHON_BINDINGS=OFF -DBUILD_JAVA_BINDINGS=OFF -DBUILD_CSHARP_BINDINGS=OFF
    -DGDAL_USE_EXTERNAL_LIBS=OFF -DGDAL_BUILD_OPTIONAL_DRIVERS=OFF
    -DOGR_BUILD_OPTIONAL_DRIVERS=OFF -DGDAL_ENABLE_DRIVER_GTIFF=ON
    -DGDAL_ENABLE_DRIVER_PNG=ON -DGDAL_ENABLE_DRIVER_JPEG=ON
    -DGDAL_ENABLE_DRIVER_ZARR=ON "-DGDAL_USE_CURL=${NGIS_GDAL_HTTP}" ${geoparquet})
  file(WRITE "${cache}/complete" "${sha256}\n")
endif()

execute_process(COMMAND "${CMAKE_COMMAND}" -E echo "${prefix}")
