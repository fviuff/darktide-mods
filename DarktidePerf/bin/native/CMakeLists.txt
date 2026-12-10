cmake_minimum_required(VERSION 3.24)
project(darktideperf LANGUAGES C CXX)

if(NOT WIN32 OR NOT MSVC OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
    message(FATAL_ERROR "requires windows x64 and msvc")
endif()

set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

add_library(darktideperf SHARED
    darktideperf.cpp
    third_party/minhook/src/hook.c
    third_party/minhook/src/buffer.c
    third_party/minhook/src/trampoline.c
    third_party/minhook/src/hde/hde64.c
    third_party/mimalloc/src/static.c
)

target_include_directories(darktideperf PRIVATE
    third_party/minhook/include
    third_party/mimalloc/include
)

target_compile_features(darktideperf PRIVATE cxx_std_17)
target_compile_definitions(darktideperf PRIVATE MI_DEBUG=0)
target_compile_options(darktideperf PRIVATE /W3 $<$<COMPILE_LANGUAGE:CXX>:/EHsc>)
target_link_options(darktideperf PRIVATE /MANIFEST:NO /Brepro)
target_link_libraries(darktideperf PRIVATE synchronization advapi32 bcrypt)

set_target_properties(darktideperf PROPERTIES PREFIX "" OUTPUT_NAME "darktideperf")
