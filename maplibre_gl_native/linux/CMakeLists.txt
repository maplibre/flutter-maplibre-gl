# Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
# Adapted from flutter-maplibre (packages/maplibre_native/linux), under the
# BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

cmake_minimum_required(VERSION 3.10)

set(PROJECT_NAME "maplibre_gl_native")
project(${PROJECT_NAME} LANGUAGES CXX)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "maplibre_gl_native_plugin")

# The C API, shared with the Windows plugin.
set(MLN_DESKTOP_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../desktop")

# OpenGL, through the libepoxy that GTK and Flutter already load, imports the
# memory of the images that the C library exports for zero-copy textures.
find_package(PkgConfig REQUIRED)
pkg_check_modules(EPOXY REQUIRED IMPORTED_TARGET epoxy)

add_library(${PLUGIN_NAME} SHARED
  "include/maplibre_gl_native/map_libre_gl_native_plugin.h"
  "maplibre_gl_native_plugin.cc"
  "gl_texture.cc"
  "gl_texture.h"
  "pixel_texture.cc"
  "pixel_texture.h"
  "${MLN_DESKTOP_DIR}/desktop_plugin.h"
  "${MLN_DESKTOP_DIR}/maplibre_gl_native_api.cpp"
)

apply_standard_settings(${PLUGIN_NAME})
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_17)

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${MLN_DESKTOP_DIR}" "${MLN_DESKTOP_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter PkgConfig::GTK PkgConfig::EPOXY)

# libmaplibre-native-c.so reaches the application as a Dart code asset
# declared by the maplibre_native_ffi build hook, which Flutter bundles in
# lib/, so nothing is listed here.
set(maplibre_gl_native_bundled_libraries
  ""
  PARENT_SCOPE
)
