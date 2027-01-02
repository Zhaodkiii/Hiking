cmake_minimum_required(VERSION 3.5)
project(hiker LANGUAGES CXX)

add_library(hiker SHARED hiker/bridge.cpp hiker/renderer.cpp)
target_compile_features(hiker PRIVATE cxx_std_17)
target_compile_options(hiker PRIVATE -O3 -fvisibility=hidden)
target_link_libraries(hiker PRIVATE libace_napi.z.so)
