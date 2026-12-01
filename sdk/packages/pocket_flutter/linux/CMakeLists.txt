cmake_minimum_required(VERSION 3.10)
project(pocket_flutter_library VERSION 0.0.1 LANGUAGES C)

# Pocket's Linux runtime is built by sdk/scripts/build_native.sh linux and
# bundled beside the Flutter GTK runner as a Dart FFI shared library.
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

set(pocket_flutter_bundled_libraries
  "${POCKET_FLUTTER_LINUX_SO}"
  PARENT_SCOPE
)
