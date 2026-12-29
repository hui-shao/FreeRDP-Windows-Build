# FreeRDP Windows Build

[简体中文](README_zh-CN.md) · [Releases](../../releases) · [Builds](../../actions)

Native Windows x64 builds using MSVC, the Windows SDK, CMake, Ninja, and pinned vcpkg ports. Builds resolve the latest official stable FreeRDP release by default and verify its signed tag. Each release links to its build report and records the exact source commit. [FreeRDP upstream releases](https://github.com/FreeRDP/FreeRDP/releases/latest)

## Packages

| Package | Linkage | Intended use |
| --- | --- | --- |
| **Full Static Single File** | Each client has its own EXE with the static MSVC runtime | Run `sdl-freerdp.exe` or `wfreerdp.exe` on its own. Uses native WinMM for playback and input. AAD token support is built in. |
| **Full Portable** | App-local DLLs, MSVC runtime, and the WebView sign-in helper | All stable features, with SDL3 audio and interactive WebView sign-in. Keep the extracted files together. |
| **Experimental** | Portable directory layout | Adds official experimental AV1, AV2, HEVC/Azure GFX, FFmpeg hardware APIs, OpenCL, UDP multitransport and additional audio formats. Published as a separate GitHub prerelease. |

Both clients are built while the corresponding upstream targets are present. The traditional Windows client is marked unmaintained by upstream. SDL3 is the primary client. Standalone EXEs have versioned download names.

## Feature coverage

The table describes the configured modes. The release's `buildconfig-*.json` files report the actual binary flags, local tests and operations requiring a compatible peer.

| Capability | Static | Portable | Experimental |
| --- | --- | --- | --- |
| GFX, H.264, AVC420, AVC444 and AVC444v2, RemoteFX and Progressive | Yes | Yes | Yes |
| FFmpeg, OpenH264, Windows Media Foundation, libyuv and SWScale | Yes | Yes | Yes |
| Native Windows audio output and microphone, FFmpeg AAC and Opus | Yes | Yes | Yes |
| SDL3 audio shared by the client and audio add-ins | WinMM | Yes | Yes |
| WinPR PNG, JPEG and WebP, SDL images and embedded Open Sans | Yes | Yes | Yes |
| SIMD with runtime selection of SSE and AVX2 paths | Yes | Yes | Yes |
| Dynamic resolution, multi-monitor, scaling, fullscreen and input | Upstream client support | Upstream client support | Upstream client support |
| Text clipboard, native Windows file clipboard in wfreerdp | Yes | Yes | Yes |
| RDPDR drive and hotplug, libusb, printer, smart card | Yes | Yes | Yes |
| RAIL, dynamic channels, Gateway, TLS, NLA, CredSSP and native SSPI | Yes | Yes | Yes |
| AAD / Entra token support | Yes | Yes | Yes |
| Interactive WebView2 AAD sign-in helper | Separate process required | Yes | Yes |
| AV1 (libaom and dav1d), AV2 (AVM including 4:4:4), HEVC and Azure GFX | — | — | Yes |
| FFmpeg hardware paths, OpenCL loader, client UDP, experimental DSP | — | — | Yes |

The build selects SWScale for scaling. The official libyuv port omits its assembly optimizations with MSVC. AVM uses the upstream CI profile with TensorFlow Lite encoder search heuristics disabled. [libyuv MSVC limitation](https://github.com/microsoft/vcpkg/issues/28446) · [AVM build profiles](https://github.com/AOMediaCodec/avm/blob/966a7d7cd6fcf60360caf5dc413b2aeeb65e144d/.github/workflows/common-builds-reusable.yaml)

The upstream FFmpeg DSP filters several audio formats in the stable profile. Experimental exposes the available GSM-MS decoder. The FFmpeg package contains MP3 support, but the FreeRDP DSP does not map RDP MP3 to it. The upstream Windows build disables serial and parallel port redirection. Windows camera redirection offers the FFmpeg movie add-in. A native Windows camera capture backend is unavailable in this source.

Media Foundation needs the Windows media components. USB redirection depends on a compatible Windows USB driver and device. Native SSPI supplies Windows Kerberos. Actual authentication, clipboard transfer, hardware decoding, dynamic resolution, and GFX negotiation depend on the workstation and peer. The network-free RDPDR regression test checks repeated and overlapping channel lifetimes. A live redirected login is a separate acceptance test.

Upstream tracks Windows SDL file clipboard compatibility and a fullscreen flash during the startup display probe. [File clipboard issue](https://github.com/FreeRDP/FreeRDP/issues/14341) · [Startup display probe issue](https://github.com/FreeRDP/FreeRDP/issues/14313)

See the [pinned feature policy](config/features.json) and [upstream Windows compilation notes](https://github.com/FreeRDP/FreeRDP/wiki/Compilation) for details.

## Download and run

Use 64-bit Windows 10 or 11. Windows N may require the Media Feature Pack. For interactive Entra sign-in in the portable packages, install the Microsoft Edge WebView2 Evergreen Runtime if it is absent.

Extract the ZIP to a writable directory. Portable and Experimental contain the two clients, the sign-in helper, app-local DLLs, `licenses/`, `sbom.spdx.json`, and `README.txt`. Static clients also work individually in an empty folder.

```powershell
.\sdl-freerdp.exe /help
.\sdl-freerdp.exe /buildconfig
.\sdl-freerdp.exe /v:rdp.example.org /u:username /gfx:AVC444 +dynamic-resolution +clipboard
```

Run the same commands with `wfreerdp.exe` for the native client. Use the client's normal certificate validation.

For a downloaded file, compare its SHA-256 against `SHA256SUMS.txt` from the same release.

```powershell
Get-FileHash .\freerdp-*-windows-x64-static.zip -Algorithm SHA256
Select-String -Path .\SHA256SUMS.txt -Pattern 'freerdp-.*-windows-x64-static\.zip$'
```

If the build report records a GitHub Artifact Attestation, verify it with a GitHub-compatible Sigstore verification tool and bind the expected repository and workflow identity. GitHub documents the verification and required account access. Private attestations require GitHub Enterprise Cloud. The workflow uses hashes, source pins, and run references on unsupported private plans. Provenance describes the build that produced a file. [GitHub artifact attestation documentation](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations)

These builds use FFmpeg under LGPL 2.1 or later. The corresponding source ZIP contains the source archives and port patches, build flags, and static relinking material where applicable. Other licenses and codec patent considerations are in the ZIP notices. [FFmpeg licensing](https://ffmpeg.org/legal.html)

## Maintain or build locally

- **Build FreeRDP for Windows** uses the latest official stable release when the source field is blank. To select a source explicitly, enter a stable tag, the official `master` branch, or a commit on that branch. All sources must pass the current feature requirements. Manual builds have publication off by default. Stable publication requires both stable modes and a verified official release.
- A push to `main` validates all three modes and can publish missing releases. Pull requests validate build changes with read-only permissions. The scheduled workflow builds missing release channels and allows two attempts per upstream tag and build commit while the attempt records are retained. The build workflow supports a manual retry with an explicit source.
- Review changes to `config/versions.json`, `vcpkg.json`, `triplets/` and upstream CMake in a pull request before updating dependency pins. Add coverage or adjust the feature policy with upstream evidence.
- Windows builds can restore vcpkg archives across runner image updates when the runner family, tool versions and triplets match. Experimental can also restore Portable archives. vcpkg validates each package's ABI before reuse. Caches follow GitHub's expiry after seven days of inactivity. A cold build uses the pinned dependency versions.
- On a Windows x64 build machine with Visual Studio C++ tools, PowerShell 7, Git, Python 3.11+, CMake 3.26+ and Ninja, use a path without spaces for the FFmpeg port. Run the build and package scripts in sequence.

```powershell
pwsh -File scripts/build.ps1 -Mode static
pwsh -File scripts/package.ps1 -Mode static
```

Windows CI builds the upstream codec, display, clipboard, WinPR utility, and client test programs. The standalone WinPR `TestPath` suite has an upstream Windows DLL link issue involving the deprecated `PathCchFindExtensionA` symbol and is outside the selected suite. May-be-unused variables in pinned vcpkg ports are reported in the port logs. The FreeRDP configure logs also retain the upstream's optional Cairo, systemd, and V4L detection and GNU compiler-flag probes.

Experimental uses FreeRDP's software decode settings during codec tests on GitHub-hosted Windows runners. The native probe verifies FFmpeg HEVC decoder initialization and the compiled hardware interfaces. The upstream HEVC 4:2:0 and 4:4:4 pixel checks must run and pass. When upstream provides the HEVC encoder round trip, its result is recorded in `ctest-hevc-encoder.xml` and the build report. A completed encoder test failure is recorded as a diagnostic for this client distribution. CTest execution errors and client test failures block publication.

Build logs are in `out/<mode>/logs/` and assets in `out/<mode>/dist/`. Client codec tests and clean-runner startup checks are required for release. A supporting private Enterprise Cloud repository can enable provenance via the Actions variable `ENABLE_PRIVATE_ATTESTATIONS=true`.
