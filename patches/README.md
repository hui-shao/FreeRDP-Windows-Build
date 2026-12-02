# FreeRDP build patches

`0001-winpr-static-image-imports.patch` fixes two static WinPR CMake imports.
FreeRDP 3.31.1 and 3.34.1 test whether the libjpeg-turbo package was found and then
references its shared target. A static vcpkg install provides
`libjpeg-turbo::jpeg-static`. Testing for the target lets WinPR use its
existing pkg-config branch, while SDL3_image continues to use the static
package directly. WinPR exposes WebP's main target globally. The
SDL3_image config then sees that target and skips finding the package again,
leaving the WebP demux target unavailable outside WinPR. Importing the entire
WebP package globally also exposes the demux and decoder targets. The patch
applies only in Static mode. The build report records its hash and source tree.

See the upstream WinPR JPEG selection in [3.31.1](https://github.com/FreeRDP/FreeRDP/blob/3.31.1/winpr/libwinpr/utils/CMakeLists.txt) and [3.34.1](https://github.com/FreeRDP/FreeRDP/blob/3.34.1/winpr/libwinpr/utils/CMakeLists.txt)
and the [libjpeg-turbo vcpkg recipe](https://github.com/microsoft/vcpkg/tree/9eec002df1cd109f8f104cd966a763daf9751489/ports/libjpeg-turbo).
The [SDL3_image port patch](https://github.com/microsoft/vcpkg/blob/9eec002df1cd109f8f104cd966a763daf9751489/ports/sdl3-image/dependencies.diff)
provides the condition in its WebP dependency lookup.
No matching FreeRDP issue or PR was found when investigating the failure.

`0002-freerdp-3.31.1-media-foundation-msvc.patch` is the upstream fix for the
3.31.1 Media Foundation decoder's stray closing brace, missing declaration
types and incorrect stride offset return. Both Windows builds hit MSVC C2059
in `h264_mf.c` with Media Foundation enabled. The patch applies to the pinned
3.31.1 tag only and keeps that decoder enabled. [FreeRDP PR #13389](https://github.com/FreeRDP/FreeRDP/pull/13389) ·
[Upstream commit](https://github.com/FreeRDP/FreeRDP/commit/3b6fa6fb4f5974dcfc663a68acbb7a7747104edd)

The AVM overlay's `install-msvc.patch` adds the public headers and static
library to the native MSVC install target. The pinned AVM's installation
macro skips MSVC, so vcpkg could configure it but could not invoke the
Ninja install target. This affects Experimental packaging only. FreeRDP's
AVM finder can use the installed headers and library directly.
[AVM install macro](https://github.com/AOMediaCodec/avm/blob/966a7d7cd6fcf60360caf5dc413b2aeeb65e144d/cmake/avm_install.cmake) ·
[FreeRDP Findavm](https://github.com/FreeRDP/FreeRDP/blob/3.34.1/cmake/Findavm.cmake)

The dav1d overlay uses the pinned official vcpkg recipe with the upstream
preprocessor fix for MSVC 19.52. The released source references the Clang
`__has_include_next` builtin in a skipped condition, which the newer
Microsoft preprocessor rejects. The backport supplies the same zero fallback
as upstream and preserves the decoder and SIMD implementation.
[dav1d fix](https://github.com/videolan/dav1d/commit/a34e0685b9111b9eb1d7835ea7bea5b425dced73) ·
[Build failure and upstream import](https://bugzilla.mozilla.org/show_bug.cgi?id=2070894)

The remaining Windows build integration is in `cmake/targets.cmake`. It
installs the wfreerdp client DLL in the client component, adds the vcpkg
BZip2 library for SDL3_ttf's static dependencies, and supplements the
static FFmpeg link interface using vcpkg pkg-config metadata. vcpkg
applies its pinned dependency-port patches, which are included with the
distribution source material.

The upstream `TestPath` suite in the 3.34.1 DLL build links to
`PathCchFindExtensionA`, a deprecated WinPR ANSI shim that the Windows DLL does
not export. The codec, display, clipboard, WinPR utilities and client suites
remain part of CI.
