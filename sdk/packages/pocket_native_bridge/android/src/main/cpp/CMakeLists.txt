cmake_minimum_required(VERSION 3.18.1)
project(pocket_native_bridge_direct LANGUAGES C)

add_library(pocket_native_bridge_direct SHARED
  pocket_native_bridge_direct_jni.c
)

target_compile_features(pocket_native_bridge_direct PRIVATE c_std_99)

find_library(log-lib log)

target_link_libraries(pocket_native_bridge_direct
  ${log-lib}
)
