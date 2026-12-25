cmake_minimum_required(VERSION 3.18.1)
project(pocket_native_bridge_direct LANGUAGES C)

add_library(pocket_native_bridge_direct SHARED
  pocket_native_bridge_direct_napi.c
)

target_compile_features(pocket_native_bridge_direct PRIVATE c_std_99)

target_link_options(pocket_native_bridge_direct PRIVATE
  "-Wl,-z,max-page-size=16384"
  "-Wl,--gc-sections"
)

target_link_libraries(pocket_native_bridge_direct PUBLIC
  ace_napi.z
  hilog_ndk.z
)
