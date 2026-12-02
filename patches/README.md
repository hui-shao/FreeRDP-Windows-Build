# FreeRDP patches

The build uses an unmodified FreeRDP checkout. vcpkg applies its own pinned dependency-port patches, which are included with the distribution source material.

## Windows build integration

The Windows link checks use the external CMake integration in
`cmake/targets.cmake`. FreeRDP 3.34.1's WinPR JPEG detection expects
`libjpeg-turbo::jpeg`, while the static vcpkg port exports
`libjpeg-turbo::jpeg-static`. The static preload selects WinPR's upstream
pkg-config fallback for the same static port. It also assigns the wfreerdp client DLL to the
installed client component and supplies static FFmpeg's vcpkg link interface.
These changes are confined to the build configuration.

The upstream `TestPath` suite in the 3.34.1 DLL build links to
`PathCchFindExtensionA`, a deprecated WinPR ANSI shim that the Windows DLL does
not export. The codec, display, clipboard, primitives, WinPR utilities and
client suites remain part of CI. See [the failing Windows run](../../actions/runs/46855067547)
and [the pinned WinPR JPEG and path options](https://github.com/FreeRDP/FreeRDP/tree/3.34.1/winpr/libwinpr).
