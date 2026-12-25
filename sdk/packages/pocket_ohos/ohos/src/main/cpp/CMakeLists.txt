cmake_minimum_required(VERSION 3.18)
project(pocket_archive_ohos LANGUAGES C CXX)

set(POCKET_ARCHIVE_NATIVE_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../../../../pocket_archive/ios/pocket_archive/Sources/pocket_archive/native")
add_subdirectory(
  "${POCKET_ARCHIVE_NATIVE_ROOT}"
  "${CMAKE_CURRENT_BINARY_DIR}/pocket_archive_core")

add_library(pocket_archive_napi SHARED pocket_archive_napi.cpp)
target_compile_features(pocket_archive_napi PRIVATE cxx_std_17)
target_compile_options(pocket_archive_napi PRIVATE
  -O2
  -pthread
  -ffunction-sections
  -fdata-sections
)
target_include_directories(pocket_archive_napi PRIVATE
  "${POCKET_ARCHIVE_NATIVE_ROOT}/src"
)

# Keep static-constructor ZIP codec registrations from pocket_archive_core when
# folding the shared 7-Zip / ZIP core into the OpenHarmony N-API shared library.
target_link_libraries(pocket_archive_napi PRIVATE
  "-Wl,--whole-archive"
  pocket_archive_core
  "-Wl,--no-whole-archive"
  ace_napi.z
  hilog_ndk.z
)
target_link_options(pocket_archive_napi PRIVATE
  "-pthread"
  "-Wl,--gc-sections"
  "-Wl,-z,max-page-size=16384"
)
