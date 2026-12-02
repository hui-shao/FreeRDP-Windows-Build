set(VCPKG_TARGET_ARCHITECTURE x64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE dynamic)
set(VCPKG_BUILD_TYPE release)

# The AVM reference implementation does not export its API as a Windows DLL.
# This library still uses /MD, like all other code in the portable process.
if(PORT STREQUAL "avm")
  set(VCPKG_LIBRARY_LINKAGE static)
endif()
