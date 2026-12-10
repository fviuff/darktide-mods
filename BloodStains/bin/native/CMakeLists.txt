cmake_minimum_required(VERSION 3.24)
project(bloodstains LANGUAGES C CXX)

if(NOT WIN32 OR NOT MSVC OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
    message(FATAL_ERROR "requires windows x64 and msvc")
endif()

set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

add_library(bloodstains SHARED
    bloodstains.cpp
    third_party/hde/hde64.c
)

target_compile_features(bloodstains PRIVATE cxx_std_17)
target_compile_options(bloodstains PRIVATE /W3 /utf-8 $<$<COMPILE_LANGUAGE:CXX>:/EHsc>)
target_link_options(bloodstains PRIVATE /MANIFEST:NO /Brepro)

set_target_properties(bloodstains PROPERTIES PREFIX "" OUTPUT_NAME "bloodstains")
