cmake_minimum_required(VERSION 3.16)
project(spatial_photos LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

add_library(ncnn STATIC IMPORTED)
set(NCNN_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/ncnn/${OHOS_ARCH}")
set_target_properties(ncnn PROPERTIES
    IMPORTED_LOCATION "${NCNN_DIR}/lib/libncnn.a"
    INTERFACE_INCLUDE_DIRECTORIES "${NCNN_DIR}/include/ncnn")

if(OHOS_ARCH STREQUAL "arm64-v8a")
    target_link_libraries(ncnn INTERFACE
        "${NCNN_DIR}/lib/libglslang.a" "${NCNN_DIR}/lib/libSPIRV.a" dl)
endif()

add_library(spatial SHARED bridge.cpp backends.cpp acceleration.cpp nn_graph.cpp npu_models.cpp superres.cpp depth.cpp da3.cpp repair.cpp style.cpp scene.cpp surface.cpp movie.cpp)
target_compile_definitions(spatial PRIVATE SPATIAL_DEVICE=1)
target_compile_options(spatial PRIVATE -Wall -Wextra -Werror -Wno-unused-command-line-argument -fvisibility=hidden -fopenmp -O2)
target_link_options(spatial PRIVATE -fopenmp -static-openmp -Wl,--exclude-libs,ALL)
target_link_libraries(spatial PRIVATE ncnn libhilog_ndk.z.so libneural_network_core.so libneural_network_runtime.so libvulkan.so libace_napi.z.so librawfile.z.so libpixelmap.so
    libnative_media_codecbase.so libnative_media_core.so libnative_media_venc.so libnative_media_avmuxer.so)
