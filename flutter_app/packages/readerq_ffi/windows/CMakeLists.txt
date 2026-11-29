cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "readerq_ffi")
project(${PROJECT_NAME} LANGUAGES CXX)

get_filename_component(REAL_WIN_DIR "${CMAKE_CURRENT_SOURCE_DIR}" REALPATH)
set(RUST_DIR "${REAL_WIN_DIR}/../../../rust")
if(CMAKE_VS_PLATFORM_NAME STREQUAL "ARM64")
  set(RUST_WIN_TARGET "aarch64-pc-windows-msvc")
else()
  set(RUST_WIN_TARGET "x86_64-pc-windows-msvc")
endif()

set(RUST_DLL "${RUST_DIR}/target/${RUST_WIN_TARGET}/release/readerq_core.dll")

add_custom_command(
  OUTPUT "${RUST_DLL}"
  COMMAND cargo build --release --manifest-path "${RUST_DIR}/Cargo.toml" --target "${RUST_WIN_TARGET}"
  WORKING_DIRECTORY "${RUST_DIR}"
  COMMENT "Building ReaderQ Rust Core (${RUST_WIN_TARGET})"
)

add_custom_target(readerq_rust_win ALL DEPENDS "${RUST_DLL}")

set(readerq_ffi_bundled_libraries
  "${RUST_DLL}"
  PARENT_SCOPE
)
