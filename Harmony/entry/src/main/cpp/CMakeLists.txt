cmake_minimum_required(VERSION 3.16)
project(neardesk LANGUAGES CXX)
add_library(neardesk SHARED decoder.cpp)
target_compile_features(neardesk PRIVATE cxx_std_17)
target_compile_options(neardesk PRIVATE -Wall -Wextra -Werror -Wno-unused-command-line-argument -fvisibility=hidden)
target_link_libraries(neardesk PUBLIC libace_napi.z.so libnative_media_vdec.so
    libnative_media_core.so libnative_media_codecbase.so libnative_window.so)
