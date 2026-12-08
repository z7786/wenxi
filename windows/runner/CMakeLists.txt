cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "download_power_request.cpp"
  "download_power_bridge.cpp"
  "player_image_bridge.cpp"
  "external_download_bridge.cpp"
  "native_diagnostics.cpp"
  "crash_dump.cpp"
  "diagnostic_bridge.cpp"
  "gpu_preference.cpp"
  "gpu_preference_bridge.cpp"
  "file_actions_bridge.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})
# Filesystem/diagnostic failures must return a normal error, including in
# Release. Disabling STL exceptions would terminate before our boundary catches.
get_target_property(RUNNER_DEFINITIONS ${BINARY_NAME} COMPILE_DEFINITIONS)
list(REMOVE_ITEM RUNNER_DEFINITIONS "_HAS_EXCEPTIONS=0")
set_property(TARGET ${BINARY_NAME} PROPERTY COMPILE_DEFINITIONS "${RUNNER_DEFINITIONS}")
target_compile_options(${BINARY_NAME} PRIVATE /utf-8)

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "advapi32.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "wevtapi.lib" "shell32.lib" "ole32.lib" "dbghelp.lib")
target_compile_options(${BINARY_NAME} PRIVATE $<$<CONFIG:Release>:/Zi>)
target_link_options(${BINARY_NAME} PRIVATE $<$<CONFIG:Release>:/DEBUG:FULL>)
set_target_properties(${BINARY_NAME} PROPERTIES PDB_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}/symbols")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

add_executable(asterlink_crash_helper WIN32 crash_helper_main.cpp crash_dump.cpp)
target_compile_features(asterlink_crash_helper PRIVATE cxx_std_17)
target_compile_definitions(asterlink_crash_helper PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(asterlink_crash_helper PRIVATE /W4 /WX /EHsc /utf-8 $<$<CONFIG:Release>:/Zi>)
target_link_options(asterlink_crash_helper PRIVATE $<$<CONFIG:Release>:/DEBUG:FULL>)
target_link_libraries(asterlink_crash_helper PRIVATE dbghelp shell32)
set_target_properties(asterlink_crash_helper PROPERTIES PDB_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}/symbols")
add_dependencies(${BINARY_NAME} asterlink_crash_helper)
