cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "pocket_flutter")
project(${PROJECT_NAME} LANGUAGES CXX)

# Pocket's Windows FFI runtime is built by sdk/scripts/build_native_windows.ps1
# and bundled beside the Flutter runner as a Dart FFI + Rust wgpu library.
get_filename_component(POCKET_FLUTTER_PACKAGE_DIR "${CMAKE_CURRENT_LIST_DIR}" REALPATH)
set(POCKET_FLUTTER_WINDOWS_DLL "${POCKET_FLUTTER_PACKAGE_DIR}/bin/pocket_flutter.dll")

if(NOT WIN32)
  message(FATAL_ERROR "pocket_flutter/windows can only be configured for Windows")
endif()

if(NOT EXISTS "${POCKET_FLUTTER_WINDOWS_DLL}")
  message(FATAL_ERROR
    "Pocket Windows FFI runtime is missing: ${POCKET_FLUTTER_WINDOWS_DLL}. "
    "Build it with sdk/scripts/build_native_windows.ps1 before building the Flutter app.")
endif()

set(PLUGIN_NAME "pocket_flutter_plugin")

if(TARGET flutter_wrapper_plugin)
  add_library(${PLUGIN_NAME} SHARED
    "include/pocket_flutter/pocket_external_texture_plugin.h"
    "pocket_external_texture_plugin.h"
    "pocket_external_texture_plugin.cpp"
  )

  if(COMMAND apply_standard_settings)
    apply_standard_settings(${PLUGIN_NAME})
  else()
    target_compile_features(${PLUGIN_NAME} PUBLIC cxx_std_17)
  endif()

  set_target_properties(${PLUGIN_NAME} PROPERTIES
    CXX_VISIBILITY_PRESET hidden
  )
  target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL NOMINMAX)
  target_include_directories(${PLUGIN_NAME} INTERFACE
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
  )
  target_link_libraries(${PLUGIN_NAME} PRIVATE
    flutter
    flutter_wrapper_plugin
  )
endif()

set(pocket_flutter_bundled_libraries
  "${POCKET_FLUTTER_WINDOWS_DLL}"
  PARENT_SCOPE
)
