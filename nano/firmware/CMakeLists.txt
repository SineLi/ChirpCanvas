cmake_minimum_required(VERSION 3.21)
project(ChirpCanvasFirmware VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
option(CHIRP_SANITIZERS "Enable AddressSanitizer and UBSan on a Linux host" OFF)

add_library(chirp_core
    src/activity.cpp
    src/asset_pack.cpp
    src/binding.cpp
    src/config_store.cpp
    src/crc.cpp
    src/device_core.cpp
    src/device_runtime.cpp
    src/device_time.cpp
    src/detection_log.cpp
    src/factory_reset.cpp
    src/fuzzy_clock.cpp
    src/hit_log.cpp
    src/hit_log_writer.cpp
    src/inference_worker.cpp
    src/location.cpp
    src/protocol.cpp
    src/recognition_plan.cpp
    src/refresh_scheduler.cpp
    src/session.cpp
    src/sha256.cpp
    src/sun_times.cpp
    src/transport.cpp)
target_include_directories(chirp_core PUBLIC include)
find_package(Threads REQUIRED)
target_link_libraries(chirp_core PUBLIC Threads::Threads)

option(CHIRP_ENABLE_HIT_LOG "Build the SQLite and nanopb hit-window log candidate" OFF)
if(CHIRP_ENABLE_HIT_LOG)
    set(CHIRP_SQLITE_DIR "" CACHE PATH "Directory holding the local SQLite amalgamation")
    set(CHIRP_NANOPB_DIR "" CACHE PATH "Directory holding the local nanopb C runtime")
    if(NOT EXISTS "${CHIRP_SQLITE_DIR}/sqlite3.c" OR NOT EXISTS "${CHIRP_SQLITE_DIR}/sqlite3.h")
        message(FATAL_ERROR "CHIRP_SQLITE_DIR must contain sqlite3.c and sqlite3.h")
    endif()
    if(NOT EXISTS "${CHIRP_NANOPB_DIR}/pb_encode.c" OR NOT EXISTS "${CHIRP_NANOPB_DIR}/pb_decode.c")
        message(FATAL_ERROR "CHIRP_NANOPB_DIR must contain the nanopb runtime sources")
    endif()

    add_library(chirp_hit_log_sqlite STATIC "${CHIRP_SQLITE_DIR}/sqlite3.c")
    target_include_directories(chirp_hit_log_sqlite PUBLIC "${CHIRP_SQLITE_DIR}")
    # Each connection is serialized by its store. Keep SQLite's process-wide initialization safe.
    target_compile_definitions(chirp_hit_log_sqlite PRIVATE SQLITE_THREADSAFE=2
        SQLITE_OMIT_LOAD_EXTENSION SQLITE_OMIT_SHARED_CACHE SQLITE_DEFAULT_MEMSTATUS=1)
    if(NOT WIN32)
        target_link_libraries(chirp_hit_log_sqlite PRIVATE m)
    endif()

    add_library(chirp_hit_log_nanopb STATIC
        "${CHIRP_NANOPB_DIR}/pb_common.c"
        "${CHIRP_NANOPB_DIR}/pb_decode.c"
        "${CHIRP_NANOPB_DIR}/pb_encode.c"
        generated/hit_log.pb.c)
    target_include_directories(chirp_hit_log_nanopb PUBLIC "${CHIRP_NANOPB_DIR}" generated)

    target_sources(chirp_core PRIVATE src/sqlite_config_store.cpp src/sqlite_hit_log.cpp src/hit_log_protocol.cpp)
    target_compile_definitions(chirp_core PUBLIC CHIRP_HAS_HIT_LOG_SQLITE=1)
    target_link_libraries(chirp_core PRIVATE chirp_hit_log_sqlite chirp_hit_log_nanopb)
endif()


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

option(CHIRP_ENABLE_RKNN "Build the real RKNN adapter; requires CHIRP_RKNN_SDK_DIR with local artifacts" OFF)
if(CHIRP_ENABLE_RKNN)
    set(CHIRP_RKNN_SDK_DIR "" CACHE PATH "Directory holding include/rknn_api.h and lib/librknnmrt.so")
    if(NOT EXISTS "${CHIRP_RKNN_SDK_DIR}/include/rknn_api.h" OR
       NOT EXISTS "${CHIRP_RKNN_SDK_DIR}/lib/librknnmrt.so")
        message(FATAL_ERROR "CHIRP_RKNN_SDK_DIR must contain include/rknn_api.h (local SDK artifacts only)")
    endif()
    add_library(chirp_rknn STATIC
        src/rknn/rknn_inference_worker.cpp)
    target_compile_definitions(chirp_rknn PUBLIC CHIRP_HAS_RKNN=1)
    target_include_directories(chirp_rknn PUBLIC include PRIVATE "${CHIRP_RKNN_SDK_DIR}/include")
    target_link_libraries(chirp_rknn PUBLIC chirp_core chirp_frontend)
    find_package(Threads REQUIRED)
    target_link_libraries(chirp_rknn PRIVATE Threads::Threads "${CHIRP_RKNN_SDK_DIR}/lib/librknnmrt.so")

    # Link a real consumer so SDK symbol and target ABI errors fail the build.
    add_executable(chirpcanvas_rknn_probe app/rknn_probe.cpp)
    target_link_libraries(chirpcanvas_rknn_probe PRIVATE chirp_rknn)
    set_target_properties(chirpcanvas_rknn_probe PROPERTIES SKIP_BUILD_RPATH TRUE)
endif()
option(CHIRP_ENABLE_RV1103_SMOKE "Build the RV1103 ALSA/RKNN/SQLite integration diagnostic" OFF)
if(CHIRP_ENABLE_RV1103_SMOKE)
    if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux" OR NOT CHIRP_ENABLE_RKNN OR NOT CHIRP_ENABLE_HIT_LOG)
        message(FATAL_ERROR "The RV1103 diagnostic needs Linux, CHIRP_ENABLE_RKNN and CHIRP_ENABLE_HIT_LOG")
    endif()
    add_executable(chirpcanvas_rv1103_smoke app/rv1103_smoke.cpp app/board_capture.cpp)
    target_link_libraries(chirpcanvas_rv1103_smoke PRIVATE chirp_rknn)
    target_include_directories(chirpcanvas_rv1103_smoke PRIVATE generated)
    target_compile_options(chirpcanvas_rv1103_smoke PRIVATE -Wall -Wextra -Wconversion -Wshadow)
    set_target_properties(chirpcanvas_rv1103_smoke PROPERTIES SKIP_BUILD_RPATH TRUE)
endif()
option(CHIRP_ENABLE_RV1103_BLE_DIAG "Build the first-board UART4 BLE diagnostic service" OFF)
option(CHIRP_ENABLE_RV1103_RESIDENT "Build the first-board capture, BLE and display service" OFF)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    add_library(chirp_panel_frame STATIC app/panel_frame.cpp app/panel_calendar.cpp)
    target_link_libraries(chirp_panel_frame PUBLIC chirp_core)
    target_include_directories(chirp_panel_frame PUBLIC app)
    target_compile_options(chirp_panel_frame PRIVATE -Wall -Wextra -Wconversion -Wshadow)
endif()
if(CHIRP_ENABLE_RV1103_BLE_DIAG OR CHIRP_ENABLE_RV1103_RESIDENT)
    if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux" OR NOT CHIRP_ENABLE_HIT_LOG)
        message(FATAL_ERROR "The BLE diagnostic needs Linux and CHIRP_ENABLE_HIT_LOG")
    endif()
    add_executable(chirpcanvas_rv1103_ble_diag app/rv1103_ble_diag.cpp)
    target_link_libraries(chirpcanvas_rv1103_ble_diag PRIVATE chirp_core)
    target_compile_options(chirpcanvas_rv1103_ble_diag PRIVATE -Wall -Wextra -Wconversion -Wshadow)
endif()
if(CHIRP_ENABLE_RV1103_RESIDENT)
    if(NOT CHIRP_ENABLE_RKNN)
        message(FATAL_ERROR "The first-board resident service needs CHIRP_ENABLE_RKNN")
    endif()
    add_executable(chirpcanvas_rv1103_resident app/rv1103_ble_diag.cpp
        app/board_capture.cpp app/board_rtc.cpp app/board_panel.cpp)
    target_compile_definitions(chirpcanvas_rv1103_resident PRIVATE CHIRP_RV1103_RESIDENT=1)
    target_include_directories(chirpcanvas_rv1103_resident PRIVATE generated)
    target_link_libraries(chirpcanvas_rv1103_resident PRIVATE chirp_rknn chirp_panel_frame)
    target_compile_options(chirpcanvas_rv1103_resident PRIVATE -Wall -Wextra -Wconversion -Wshadow)
    set_target_properties(chirpcanvas_rv1103_resident PROPERTIES SKIP_BUILD_RPATH TRUE)
endif()
if(MSVC)
    target_compile_options(chirp_core PUBLIC /utf-8 PRIVATE /W4)
else()
    target_compile_options(chirp_core PUBLIC -finput-charset=UTF-8 -fexec-charset=UTF-8
        PRIVATE -Wall -Wextra -Wpedantic -Wconversion -Wshadow)
    if(WIN32)
        # Host exes must start regardless of which libstdc++ the shell PATH
        # resolves first; MinGW-w64 distributions ship incompatible runtimes.
        target_link_options(chirp_core PUBLIC -static-libstdc++ -static-libgcc)
    endif()
endif()
if(CHIRP_SANITIZERS)
    if(CMAKE_CROSSCOMPILING OR WIN32)
        message(FATAL_ERROR "Sanitizers are reserved for a native Linux host build")
    endif()
    target_compile_options(chirp_core PUBLIC -fsanitize=address,undefined -fno-omit-frame-pointer)
    target_link_options(chirp_core PUBLIC -fsanitize=address,undefined)
endif()

add_executable(chirpcanvas_sim app/sim_main.cpp)
target_link_libraries(chirpcanvas_sim PRIVATE chirp_core)
target_include_directories(chirpcanvas_sim PRIVATE generated)

include(CTest)
if(BUILD_TESTING)
    add_executable(chirp_runtime_tests tests/runtime_tests.cpp)
    target_link_libraries(chirp_runtime_tests PRIVATE chirp_core)
    add_executable(chirp_hit_log_writer_tests tests/hit_log_writer_tests.cpp)
    target_link_libraries(chirp_hit_log_writer_tests PRIVATE chirp_core)
    if(NOT CMAKE_CROSSCOMPILING)
        add_test(NAME runtime COMMAND chirp_runtime_tests)
        add_test(NAME hit_log_writer COMMAND chirp_hit_log_writer_tests)
        set_tests_properties(runtime hit_log_writer PROPERTIES TIMEOUT 30)
    endif()
endif()
if(BUILD_TESTING AND NOT CMAKE_CROSSCOMPILING)
    if(TARGET chirp_panel_frame)
        add_executable(chirp_panel_frame_probe tests/panel_frame_probe.cpp)
        target_link_libraries(chirp_panel_frame_probe PRIVATE chirp_panel_frame)
    endif()
    add_executable(chirp_core_tests tests/core_tests.cpp)
    target_link_libraries(chirp_core_tests PRIVATE chirp_core)
    add_test(NAME core COMMAND chirp_core_tests)
    add_executable(chirp_inference_tests tests/inference_tests.cpp)
    target_link_libraries(chirp_inference_tests PRIVATE chirp_core chirp_frontend)
    add_test(NAME inference COMMAND chirp_inference_tests)
    add_executable(chirp_config_tests tests/config_tests.cpp)
    target_link_libraries(chirp_config_tests PRIVATE chirp_core)
    add_test(NAME config COMMAND chirp_config_tests)
    add_executable(chirp_log_tests tests/log_tests.cpp)
    target_link_libraries(chirp_log_tests PRIVATE chirp_core)
    add_test(NAME log COMMAND chirp_log_tests)
    add_executable(chirp_integration_tests tests/integration_tests.cpp)
    target_link_libraries(chirp_integration_tests PRIVATE chirp_core)
    add_test(NAME integration COMMAND chirp_integration_tests)
    add_executable(chirp_link_tests tests/link_tests.cpp)
    target_link_libraries(chirp_link_tests PRIVATE chirp_core chirp_frontend)
    add_test(NAME link COMMAND chirp_link_tests)
    set_tests_properties(config log integration link PROPERTIES WORKING_DIRECTORY "${PROJECT_SOURCE_DIR}")
    find_package(Python3 3.10 COMPONENTS Interpreter REQUIRED)
    add_test(NAME catalog_tools
        COMMAND "${Python3_EXECUTABLE}" -m unittest discover -s tests -p test_*.py)
    set_tests_properties(catalog_tools PROPERTIES WORKING_DIRECTORY "${PROJECT_SOURCE_DIR}")
    add_test(NAME catalog_integrity
        COMMAND "${Python3_EXECUTABLE}" scripts/validate_catalog.py)
    set_tests_properties(catalog_integrity PROPERTIES WORKING_DIRECTORY "${PROJECT_SOURCE_DIR}")
    set_tests_properties(core inference catalog_tools catalog_integrity PROPERTIES TIMEOUT 60)
endif()



if(BUILD_TESTING AND CHIRP_ENABLE_HIT_LOG)
    add_executable(chirp_hit_log_tests tests/hit_log_tests.cpp)
    target_link_libraries(chirp_hit_log_tests PRIVATE chirp_core)
    add_executable(chirp_sqlite_config_tests tests/sqlite_config_tests.cpp)
    target_link_libraries(chirp_sqlite_config_tests PRIVATE chirp_core chirp_hit_log_sqlite)
    if(NOT CMAKE_CROSSCOMPILING)
        add_test(NAME hit_log COMMAND chirp_hit_log_tests "${PROJECT_BINARY_DIR}/hit-log-test")
        add_test(NAME sqlite_config COMMAND chirp_sqlite_config_tests "${PROJECT_BINARY_DIR}/sqlite-config-test.db")
    endif()
endif()
