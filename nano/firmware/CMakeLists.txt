cmake_minimum_required(VERSION 3.21)
project(ChirpCanvasFirmware VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
option(CHIRP_SANITIZERS "Enable AddressSanitizer and UBSan on a Linux host" OFF)

add_library(chirp_core
    src/activity.cpp
    src/fuzzy_clock.cpp
    src/inference_worker.cpp
    src/refresh_scheduler.cpp
    src/sha256.cpp)
target_include_directories(chirp_core PUBLIC include)

# Frozen fixed-point frontend, vendored byte-identical from the inference
# archive (see src/frontend/PROVENANCE.md). C sources shared by the host mock
# chain, host tests and the board RKNN adapter.
add_library(chirp_frontend STATIC
    src/frontend/integer_frontend.c)
target_include_directories(chirp_frontend PUBLIC src/frontend)
if(MSVC)
    target_compile_options(chirp_frontend PRIVATE /utf-8 /W4)
else()
    target_compile_options(chirp_frontend PRIVATE -Wall -Wextra)
endif()

add_executable(chirpcanvas_sim app/sim_main.cpp)
target_link_libraries(chirpcanvas_sim PRIVATE chirp_core)
target_include_directories(chirpcanvas_sim PRIVATE generated)

include(CTest)
if(BUILD_TESTING AND NOT CMAKE_CROSSCOMPILING)
    add_executable(chirp_core_tests tests/core_tests.cpp)
    target_link_libraries(chirp_core_tests PRIVATE chirp_core)
    add_test(NAME core COMMAND chirp_core_tests)
    add_executable(chirp_inference_tests tests/inference_tests.cpp)
    target_link_libraries(chirp_inference_tests PRIVATE chirp_core chirp_frontend)
    add_test(NAME inference COMMAND chirp_inference_tests)
    find_package(Python3 3.10 COMPONENTS Interpreter REQUIRED)
    add_test(NAME catalog_tools
        COMMAND "${Python3_EXECUTABLE}" -m unittest discover -s tests -p test_*.py)
    set_tests_properties(catalog_tools PROPERTIES WORKING_DIRECTORY "${PROJECT_SOURCE_DIR}")
    add_test(NAME catalog_integrity
        COMMAND "${Python3_EXECUTABLE}" scripts/validate_catalog.py)
    set_tests_properties(catalog_integrity PROPERTIES WORKING_DIRECTORY "${PROJECT_SOURCE_DIR}")
    set_tests_properties(core inference catalog_tools catalog_integrity PROPERTIES TIMEOUT 60)
endif()

