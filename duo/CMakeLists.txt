# SPDX-License-Identifier: GPL-3.0-only
# Community build entry point, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
cmake_minimum_required(VERSION 3.25)
project(HorizonDuo LANGUAGES CXX OBJCXX)

option(FH2_LAYERED_HAPTICS "Use the iPhone for controller rumble" ON)
option(FH2_NATIVE_COPY "Generate the guarded ARM64 memory copy hook" ON)

# Reuse the original packaging, runtime libraries and optional Metal driver.
add_subdirectory(../ios-app ios-app)
set_target_properties(fh2 PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}")
target_compile_definitions(fh2 PRIVATE FH2_DUO_OPTIONS=1)
target_sources(fh2 PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../ios-app/duo_options.mm")
if(FH2_LAYERED_HAPTICS)
  target_sources(fh2 PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../ios-app/haptics/FH2Haptic.mm")
  target_compile_definitions(fh2 PRIVATE FH2_LAYERED_HAPTICS=1)
  target_link_libraries(fh2 PRIVATE "-framework CoreHaptics")
endif()

if(FH2_NATIVE_COPY)
  find_program(FH2_HOST_PYTHON NAMES python3 NO_CMAKE_FIND_ROOT_PATH REQUIRED)
  set(copy_dir "${CMAKE_CURRENT_SOURCE_DIR}/copy")
  set(copy_out "${CMAKE_CURRENT_BINARY_DIR}/private/bulk_copy.cpp")
  add_custom_command(
    OUTPUT "${copy_out}"
    COMMAND "${FH2_HOST_PYTHON}" "${copy_dir}/generate.py" "${FH2_GENERATED_DIR}" "${copy_out}"
    DEPENDS "${copy_dir}/generate.py" "${copy_dir}/neon.inc"
            "${FH2_GENERATED_DIR}/fh2_recomp.138.cpp"
    COMMENT "Generating ARM64 copy hook from local ReXGlue output"
    VERBATIM)
  add_custom_target(fh2_copy_source DEPENDS "${copy_out}")
  add_dependencies(fh2 fh2_copy_source)
  set_source_files_properties("${copy_out}" TARGET_DIRECTORY fh2
    PROPERTIES GENERATED TRUE COMPILE_OPTIONS "-O3;-fno-strict-aliasing")
  target_sources(fh2 PRIVATE "${copy_out}")
endif()
