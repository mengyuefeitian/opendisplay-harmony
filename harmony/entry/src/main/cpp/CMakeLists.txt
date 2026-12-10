cmake_minimum_required(VERSION 3.5.0)
project(opendisplay_poc)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -fno-exceptions -fno-rtti -Wall")

add_library(opendisplay_native SHARED
  hevc_decoder.cpp
  napi_decoder.cpp
)

target_include_directories(opendisplay_native PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}
)

target_link_libraries(opendisplay_native
  libace_napi.z.so
  libnative_media_codecbase.so
  libnative_media_vdec.so
  libnative_media_core.so
  libnative_window.so
  libhilog_ndk.z.so
)
