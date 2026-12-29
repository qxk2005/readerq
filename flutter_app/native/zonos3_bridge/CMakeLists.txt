cmake_minimum_required(VERSION 3.18)
project(zonos3_bridge C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

if (NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

set(ZONOS3_UPSTREAM_DIR "" CACHE PATH "Path to Zyphra/ZONOS3-Mini checkout")
option(ZONOS3_BRIDGE_SHARED "Build shared library (.so) instead of static archive (.a)" ON)

if (NOT ZONOS3_UPSTREAM_DIR OR NOT EXISTS "${ZONOS3_UPSTREAM_DIR}/servers/ggml/src/zonos3.cpp")
    message(FATAL_ERROR "ZONOS3_UPSTREAM_DIR must point to a Zyphra/ZONOS3-Mini checkout")
endif()

set(ZGGML_DIR "${ZONOS3_UPSTREAM_DIR}/servers/ggml")

# Idempotently apply upstream ggml patches (same logic as upstream CMakeLists.txt)
find_package(Git REQUIRED)
file(GLOB GGML_PATCHES "${ZGGML_DIR}/patches/*.patch")
list(SORT GGML_PATCHES)
foreach(_patch ${GGML_PATCHES})
    get_filename_component(_name "${_patch}" NAME)
    execute_process(
        COMMAND "${GIT_EXECUTABLE}" -C "${ZGGML_DIR}/ggml" apply --reverse --check "${_patch}"
        RESULT_VARIABLE _applied OUTPUT_QUIET ERROR_QUIET)
    if (_applied EQUAL 0)
        message(STATUS "ggml patch already applied: ${_name}")
    else()
        execute_process(
            COMMAND "${GIT_EXECUTABLE}" -C "${ZGGML_DIR}/ggml" apply "${_patch}"
            RESULT_VARIABLE _rc ERROR_VARIABLE _err)
        if (_rc EQUAL 0)
            message(STATUS "ggml patch applied: ${_name}")
        else()
            message(FATAL_ERROR "Failed to apply ggml patch ${_name}:\n${_err}")
        endif()
    endif()
endforeach()

set(GGML_BUILD_TESTS    OFF CACHE BOOL "" FORCE)
set(GGML_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE         OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP         OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS   OFF CACHE BOOL "" FORCE)
add_subdirectory("${ZGGML_DIR}/ggml" "${CMAKE_CURRENT_BINARY_DIR}/ggml_build")

function(zonos3_embed_json source symbol header)
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${source}")
    file(READ "${source}" hex HEX)
    string(LENGTH "${hex}" hex_len)
    math(EXPR ZONOS3_EMBED_LEN "${hex_len} / 2")
    string(REGEX REPLACE "([0-9a-f][0-9a-f])" "0x\\1," ZONOS3_EMBED_BYTES "${hex}")
    file(RELATIVE_PATH ZONOS3_EMBED_SOURCE "${ZONOS3_UPSTREAM_DIR}" "${source}")
    set(ZONOS3_EMBED_SYMBOL "${symbol}")
    configure_file("${ZGGML_DIR}/src/embed-json.h.in" "${CMAKE_CURRENT_BINARY_DIR}/generated/${header}" @ONLY)
endfunction()

find_package(Threads REQUIRED)

add_library(zonos3-text STATIC "${ZGGML_DIR}/src/zonos3-text.cpp")
target_include_directories(zonos3-text PUBLIC "${ZGGML_DIR}/src")

# Minimal LMDB dependency required by zonos3-phonemes.cpp
add_library(zonos3-lmdb STATIC
    "${ZGGML_DIR}/vendor/lmdb/mdb.c"
    "${ZGGML_DIR}/vendor/lmdb/midl.c")
target_include_directories(zonos3-lmdb PUBLIC "${ZGGML_DIR}/vendor/lmdb")
target_link_libraries(zonos3-lmdb PUBLIC Threads::Threads)
target_compile_options(zonos3-lmdb PRIVATE -w)
if (ANDROID)
    # Android Bionic API 26 lacks pthread_mutexattr_setrobust in older headers; POSIX semaphores are clean and safe.
    target_compile_definitions(zonos3-lmdb PUBLIC MDB_USE_POSIX_SEM=1)
endif()

add_library(zonos3 STATIC
    "${ZGGML_DIR}/src/zonos3.cpp"
    "${ZGGML_DIR}/src/zonos3-graph.cpp"
    "${ZGGML_DIR}/src/zonos3-sampler.cpp"
    "${ZGGML_DIR}/src/zonos3-prompt.cpp"
    "${ZGGML_DIR}/src/zonos3-tokenizer.cpp"
    "${ZGGML_DIR}/src/zonos3-steer.cpp"
    "${ZGGML_DIR}/src/zonos3-languages.cpp"
    "${ZGGML_DIR}/src/zonos3-generation.cpp"
    "${ZGGML_DIR}/src/zonos3-phonemes.cpp"
    "${ZGGML_DIR}/src/zonos3-laci.cpp"
    "${ZGGML_DIR}/src/zonos3-span-follow.cpp"
    "${ZGGML_DIR}/src/zonos3-short-text.cpp"
    "${ZGGML_DIR}/src/zonos3-accent.cpp"
    "${ZGGML_DIR}/src/zonos3-edit.cpp")
target_include_directories(zonos3
    PUBLIC "${ZGGML_DIR}/src" "${ZGGML_DIR}/ggml/include"
    PRIVATE "${ZGGML_DIR}/vendor" "${CMAKE_CURRENT_BINARY_DIR}/generated")
zonos3_embed_json("${ZONOS3_UPSTREAM_DIR}/model/src/zonos3/registries/languages.json"
    zonos3_languages_json zonos3-languages-json.h)
zonos3_embed_json("${ZONOS3_UPSTREAM_DIR}/model/src/zonos3/registries/generation.json"
    zonos3_generation_json zonos3-generation-json.h)
zonos3_embed_json("${ZONOS3_UPSTREAM_DIR}/model/src/zonos3/registries/short_text.json"
    zonos3_short_text_json zonos3-short-text-json.h)
target_link_libraries(zonos3 PUBLIC ggml zonos3-text zonos3-lmdb ${CMAKE_DL_LIBS})

# Minimal audio decoder target (excludes audio-decode.cpp which shells out to ffmpeg via popen)
add_library(zonos3-zac-min STATIC
    "${ZGGML_DIR}/src/zac.cpp"
    "${ZGGML_DIR}/src/wav.cpp")
target_include_directories(zonos3-zac-min
    PUBLIC "${ZGGML_DIR}/src" "${ZGGML_DIR}/ggml/include"
    PRIVATE "${ZGGML_DIR}/vendor")
target_link_libraries(zonos3-zac-min PUBLIC ggml zonos3-text)
if (APPLE)
    find_library(ACCELERATE_FRAMEWORK Accelerate REQUIRED)
    target_link_libraries(zonos3-zac-min PRIVATE "${ACCELERATE_FRAMEWORK}")
endif()

if (ZONOS3_BRIDGE_SHARED)
    add_library(zonos3_bridge SHARED zonos3_bridge.cpp)
else()
    add_library(zonos3_bridge STATIC zonos3_bridge.cpp)
endif()

target_include_directories(zonos3_bridge
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}"
    PRIVATE "${ZGGML_DIR}/src" "${ZGGML_DIR}/ggml/include")
target_link_libraries(zonos3_bridge PRIVATE zonos3 zonos3-zac-min ggml)

if (ANDROID AND ZONOS3_BRIDGE_SHARED)
    target_link_options(zonos3_bridge PRIVATE
        "-Wl,-z,max-page-size=16384"
        "-Wl,-z,common-page-size=16384"
        "-static-libstdc++")
    target_link_libraries(zonos3_bridge PRIVATE log m)
endif()

if (APPLE AND ZONOS3_BRIDGE_SHARED)
    target_link_libraries(zonos3_bridge PRIVATE "${ACCELERATE_FRAMEWORK}")
endif()
