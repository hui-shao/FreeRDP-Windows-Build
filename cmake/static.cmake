include("${CMAKE_CURRENT_LIST_DIR}/common.cmake")
set(BUILD_SHARED_LIBS OFF CACHE BOOL "")
set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreaded CACHE STRING "")
set(CMAKE_INTERPROCEDURAL_OPTIMIZATION OFF CACHE BOOL "Keep ordinary COFF inputs for relinking")
set(OPENSSL_USE_STATIC_LIBS ON CACHE BOOL "")
set(WITH_SDL_LINK_SHARED OFF CACHE BOOL "")
set(WITH_SDL_AUDIO OFF CACHE BOOL "")
set(WITH_WEBVIEW_AAD_AUTH_HELPER OFF CACHE BOOL "")

# WinPR's config-package branch assumes the shared JPEG target. Use its
# pkg-config branch with the pinned static libjpeg-turbo port.
set(CMAKE_DISABLE_FIND_PACKAGE_libjpeg-turbo ON CACHE BOOL "")
