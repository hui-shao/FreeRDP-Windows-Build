# Included only by project(FreeRDP). Keep the upstream checkout immutable.
function(add_distribution_checks)
  if(NOT WIN32 OR NOT CMAKE_C_COMPILER_ID STREQUAL "MSVC" OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
    message(FATAL_ERROR "This distribution requires Windows x64 and the Microsoft C compiler.")
  endif()

  find_package(PkgConfig REQUIRED)
  pkg_check_modules(DISTRIBUTION_FFMPEG REQUIRED IMPORTED_TARGET GLOBAL
                    libavcodec libavutil libavformat libswresample libswscale)

  if(NOT BUILD_SHARED_LIBS)
    # Supplement the upstream Windows FindFFmpeg module with the complete vcpkg
    # pkg-config link interface, including private dependencies of static FFmpeg.
    target_link_libraries(freerdp PRIVATE "$<BUILD_INTERFACE:PkgConfig::DISTRIBUTION_FFMPEG>")
  endif()

  add_executable(FreeRDPBuildProbe "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../tests/feature-probe.c")
  target_include_directories(FreeRDPBuildProbe PRIVATE "${PROJECT_SOURCE_DIR}/include"
    "${PROJECT_BINARY_DIR}/include" "${PROJECT_SOURCE_DIR}/winpr/include" "${PROJECT_BINARY_DIR}/winpr/include"
    ${OPENH264_INCLUDE_DIR})
  target_link_libraries(FreeRDPBuildProbe PRIVATE freerdp-client freerdp winpr
    PkgConfig::DISTRIBUTION_FFMPEG ${OPENH264_LIBRARIES} mfplat mfuuid ole32)

  add_executable(FreeRDPBuildRdpdrLifecycle "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../tests/rdpdr-lifecycle.c")
  target_include_directories(FreeRDPBuildRdpdrLifecycle PRIVATE "${PROJECT_SOURCE_DIR}/include"
    "${PROJECT_BINARY_DIR}/include" "${PROJECT_SOURCE_DIR}/winpr/include" "${PROJECT_BINARY_DIR}/winpr/include")
  target_link_libraries(FreeRDPBuildRdpdrLifecycle PRIVATE freerdp-client freerdp winpr user32)

  if(WITH_GFX_AV1 AND WITH_GFX_AV2 AND WITH_GFX_AZURE)
    find_package(OpenCL REQUIRED)
    target_compile_definitions(FreeRDPBuildProbe PRIVATE DISTRIBUTION_EXPERIMENTAL CL_TARGET_OPENCL_VERSION=120)
    target_link_libraries(FreeRDPBuildProbe PRIVATE OpenCL::OpenCL)
  endif()
  if(WITH_SDL_AUDIO)
    target_compile_definitions(FreeRDPBuildProbe PRIVATE DISTRIBUTION_SDL_AUDIO)
  endif()
  if(CHANNEL_RDPECAM_CLIENT)
    target_compile_definitions(FreeRDPBuildProbe PRIVATE DISTRIBUTION_RDPECAM_MOVIE)
  endif()

  if(TARGET freerdp-webview-aad-helper OR WITH_WEBVIEW)
    # The WebView project's embedded loader finds the installed Evergreen Runtime.
    # This check prevents a future source from silently using a downloaded SDK.
    if(NOT EXISTS "${MSWebView2_ROOT}/build/native/include/WebView2.h")
      message(FATAL_ERROR "Missing the pinned WebView2 SDK.")
    endif()
  endif()

  if(NOT TARGET sdl3-freerdp)
    message(FATAL_ERROR "FreeRDP did not create the SDL3 client target.")
  endif()
  if(NOT BUILD_SHARED_LIBS)
    # The SDL_ttf/FreeType static dependency graph can emit a bare bz2.lib.
    # Resolve it with the same vcpkg library and make it explicit for relinking.
    find_package(BZip2 REQUIRED)
    target_link_libraries(sdl3-freerdp PRIVATE ${BZIP2_LIBRARIES})
    target_link_directories(sdl3-freerdp PRIVATE "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/lib")
  endif()
  if(EXISTS "${PROJECT_SOURCE_DIR}/client/Windows/cli/CMakeLists.txt" AND NOT TARGET wfreerdp)
    message(FATAL_ERROR "FreeRDP has Windows client sources but did not create the target.")
  endif()
  if(BUILD_SHARED_LIBS AND TARGET wfreerdp-client)
    # Upstream labels its LIBRARY rule but leaves the Windows RUNTIME component
    # unspecified. The distribution installs selected components.
    install(TARGETS wfreerdp-client RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}" COMPONENT client)
  endif()
endfunction()

cmake_language(DEFER CALL add_distribution_checks)
