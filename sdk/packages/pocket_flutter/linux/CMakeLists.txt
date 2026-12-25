cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "pocket_flutter")
project(${PROJECT_NAME} LANGUAGES C CXX)

# Pocket's Linux FFI runtime is built by sdk/scripts/build_native.sh linux and
# bundled beside the Flutter GTK runner as a Dart FFI + Rust wgpu shared library.
get_filename_component(POCKET_FLUTTER_PACKAGE_DIR "${CMAKE_CURRENT_LIST_DIR}/.." REALPATH)
set(POCKET_FLUTTER_LINUX_SO "${POCKET_FLUTTER_PACKAGE_DIR}/linux/lib/libpocket_flutter.so")

if(NOT UNIX OR APPLE)
  message(FATAL_ERROR "pocket_flutter/linux can only be configured for Linux")
endif()

if(NOT EXISTS "${POCKET_FLUTTER_LINUX_SO}")
  message(FATAL_ERROR
    "Pocket Linux FFI runtime is missing: ${POCKET_FLUTTER_LINUX_SO}. "
    "Build it with `bash sdk/scripts/build_native.sh linux` before building the Flutter Linux app.")
endif()

set(PLUGIN_NAME "pocket_flutter_plugin")

find_package(PkgConfig QUIET)
if(PkgConfig_FOUND)
  pkg_check_modules(GTK QUIET IMPORTED_TARGET gtk+-3.0)
endif()

if(TARGET flutter AND TARGET PkgConfig::GTK)
  add_library(${PLUGIN_NAME} SHARED
    "include/pocket_flutter/pocket_external_texture_plugin.h"
    "pocket_external_texture_plugin.h"
    "pocket_external_texture_plugin.cc"
  )

  if(COMMAND apply_standard_settings)
    apply_standard_settings(${PLUGIN_NAME})
  else()
    target_compile_features(${PLUGIN_NAME} PUBLIC cxx_std_17)
  endif()

  set_target_properties(${PLUGIN_NAME} PROPERTIES
    CXX_VISIBILITY_PRESET hidden
  )
  target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
  target_include_directories(${PLUGIN_NAME} INTERFACE
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
  )
  target_link_libraries(${PLUGIN_NAME} PRIVATE
    flutter
    PkgConfig::GTK
    ${CMAKE_DL_LIBS}
  )
endif()

set(pocket_flutter_bundled_libraries
  "${POCKET_FLUTTER_LINUX_SO}"
  PARENT_SCOPE
)
