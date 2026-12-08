# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(asterlink LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "asterlink")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
# Transitive Android Java bindings are unused by this Windows application.
# An installed development JDK must not add a jvm.dll runtime dependency.
set(CMAKE_DISABLE_FIND_PACKAGE_JNI TRUE)
include(flutter/generated_plugins.cmake)

if(FLUTTER_TARGET_PLATFORM STREQUAL "windows-x64")
  # Dart validates and loads the selected libmpv before any video is created.
  # Use the same module in the renderer instead of preloading the compact DLL.
  target_link_options(media_kit_video_plugin PRIVATE "/DELAYLOAD:libmpv-2.dll")
  target_link_libraries(media_kit_video_plugin PRIVATE delayimp.lib)
endif()


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")
include(player_extractor.cmake)

# Bundle the compiler's redistributable runtime so a clean Windows machine can
# launch the complete release folder without a separate Visual C++ installer.
set(CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS_SKIP TRUE)
include(InstallRequiredSystemLibraries)
if(FLUTTER_TARGET_PLATFORM STREQUAL "windows-arm64")
  # Microsoft's ARM64 redist also carries this x64 emulation DLL. Native
  # ARM64 exception handling uses vcruntime140.dll and does not import it.
  list(FILTER CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS EXCLUDE REGEX "/vcruntime140_1\\.dll$")
endif()
install(PROGRAMS ${CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS}
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)

set(ASTERLINK_GOPEED "${CMAKE_CURRENT_SOURCE_DIR}/../native/bin/asterlink_gopeed.exe")
if(FLUTTER_TARGET_PLATFORM STREQUAL "windows-arm64")
  set(ASTERLINK_GOPEED "${CMAKE_CURRENT_SOURCE_DIR}/../native/bin/arm64/asterlink_gopeed.exe")
endif()
if(NOT EXISTS "${ASTERLINK_GOPEED}")
  message(FATAL_ERROR "Run tool/build-native-windows.ps1 before building Windows.")
endif()
install(FILES "${ASTERLINK_GOPEED}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)

# A rebuild can reuse the output directory from the retired MDK backend.
install(CODE "
  file(REMOVE \"${CMAKE_INSTALL_PREFIX}/fvp.dll\"
    \"${CMAKE_INSTALL_PREFIX}/mdk.dll\"
    \"${CMAKE_INSTALL_PREFIX}/mdk-braw.dll\"
    \"${CMAKE_INSTALL_PREFIX}/mdk-r3d.dll\"
    \"${CMAKE_INSTALL_PREFIX}/ffmpeg-9.dll\"
    \"${CMAKE_INSTALL_PREFIX}/libass.dll\")
  ")
if(FLUTTER_TARGET_PLATFORM STREQUAL "windows-arm64")
  install(DIRECTORY "${CMAKE_BINARY_DIR}/ANGLE/licenses/"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/licenses" COMPONENT Runtime)
endif()

install(TARGETS ${BINARY_NAME} asterlink_crash_helper RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
