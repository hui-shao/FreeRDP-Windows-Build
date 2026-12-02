[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('static','portable','experimental')][string] $Mode,
    [string] $OutputRoot = (Join-Path $PSScriptRoot '../out'),
    [string] $Commit,
    [string] $Tag,
    [string] $TagObject,
    [string] $SignatureStatus = 'locked',
    [switch] $DependenciesOnly,
    [switch] $UseInstalledDependencies
)

. "$PSScriptRoot/common.ps1"
$paths = Get-BuildPaths $Mode $OutputRoot
$lock = Read-Json "$RepositoryRoot/config/versions.json"
$manifest = Read-Json "$RepositoryRoot/vcpkg.json"
if ($manifest['builtin-baseline'] -ne $lock.vcpkg.commit) { throw 'vcpkg baseline and checkout pin differ.' }
if (-not $Commit) {
    $Commit = $lock.freerdp.commit
    $Tag = $lock.freerdp.tag
    $TagObject = $lock.freerdp.tagObject
}
$historical = $lock.freerdp.historicalArtifacts[[string]$Tag]
if ($historical -and ($Commit -ne $historical.commit -or $TagObject -ne $historical.tagObject -or $Mode -eq 'experimental')) {
    throw "The historical $Tag configuration requires its locked tag and Static or Portable mode."
}
$started = [DateTimeOffset]::UtcNow.ToString('o')
$toolchain = Initialize-Msvc
New-Item -ItemType Directory -Path $paths.Logs -Force | Out-Null
if ($paths.Root -match '\s') { throw 'Use an output path without spaces for the official FFmpeg port.' }

if (-not $UseInstalledDependencies) {
    if (-not (Test-Path -LiteralPath "$($paths.Vcpkg)/.git")) {
        Invoke-Checked git @('clone', '--quiet', '--depth=1', '--branch', $lock.vcpkg.tag, $lock.vcpkg.repository, $paths.Vcpkg)
    }
    $vcpkgCommit = & git -C $paths.Vcpkg rev-parse HEAD
    $vcpkgOrigin = & git -C $paths.Vcpkg remote get-url origin
    if ($vcpkgCommit -ne $lock.vcpkg.commit -or $vcpkgOrigin -cne $lock.vcpkg.repository) {
        throw 'vcpkg does not match the pinned official registry. Use a fresh output root after changing the pin.'
    }
    $trackedChanges = & git -C $paths.Vcpkg status --porcelain=v1 --untracked-files=no
    if ($LASTEXITCODE -ne 0 -or $trackedChanges) { throw 'The vcpkg registry has tracked modifications.' }
    if (-not (Test-Path -LiteralPath "$($paths.Vcpkg)/vcpkg.exe")) {
        Invoke-Checked cmd.exe @('/d','/c',"$($paths.Vcpkg)/bootstrap-vcpkg.bat",'-disableMetrics') "$($paths.Logs)/vcpkg-bootstrap.log"
    }
    New-Item -ItemType Directory -Path $paths.Downloads -Force | Out-Null
    $vcpkgArguments = @(
        'install', "--vcpkg-root=$($paths.Vcpkg)", "--x-manifest-root=$RepositoryRoot", "--x-install-root=$($paths.Installed)",
        "--x-buildtrees-root=$($paths.Buildtrees)", "--x-packages-root=$($paths.Packages)",
        "--downloads-root=$($paths.Downloads)", "--overlay-triplets=$RepositoryRoot/triplets",
        "--overlay-ports=$RepositoryRoot/ports", "--triplet=$($paths.Triplet)", "--host-triplet=$($paths.HostTriplet)",
        '--x-no-default-features', '--clean-packages-after-build'
    )
    if ($Mode -eq 'experimental') { $vcpkgArguments += '--x-feature=experimental' }
    Invoke-Checked "$($paths.Vcpkg)/vcpkg.exe" $vcpkgArguments "$($paths.Logs)/vcpkg-install.log"
}
if ($DependenciesOnly) { return }

if (Test-Path -LiteralPath "$($paths.Source)/.git") {
    $previousCommit = & git -C $paths.Source rev-parse --verify HEAD 2>$null
    if ($LASTEXITCODE -eq 0) {
        $previousProfile = $lock.freerdp.historicalArtifacts.Values | Where-Object { $_.commit -eq $previousCommit }
        & git -C $paths.Source diff --cached --quiet
        if ($LASTEXITCODE -eq 1) {
            # Remove known staged patches before switching or rebuilding a source version.
            foreach ($patch in (Get-SourcePatches $Mode $previousProfile)) {
                $patchPath = Join-Path $RepositoryRoot $patch.file
                & git -C $paths.Source apply --reverse --index --check $patchPath 2>$null
                if ($LASTEXITCODE -eq 0) {
                    Invoke-Checked git @('-C', $paths.Source, 'apply', '--reverse', '--index', $patchPath)
                }
            }
        }
    }
}
& "$PSScriptRoot/fetch-source.ps1" -Destination $paths.Source -Commit $Commit -Tag $Tag -TagObject $TagObject

$appliedPatches = @(
    foreach ($patch in (Get-SourcePatches $Mode $historical)) {
        $patchPath = Join-Path $RepositoryRoot $patch.file
        Invoke-Checked git @('-C', $paths.Source, 'apply', '--index', '--check', $patchPath)
        Invoke-Checked git @('-C', $paths.Source, 'apply', '--index', $patchPath)
        $patch['sha256'] = Get-Sha256 $patchPath
        $patch
    }
)
$sourceTree = & git -C $paths.Source write-tree
if ($LASTEXITCODE -ne 0) { throw 'Cannot record the checked source tree.' }
Assert-CleanSource $paths.Source $Commit $sourceTree

$extras = @()
if ($Mode -ne 'static') {
    $webview = Join-Path $paths.ModeRoot 'webview'
    $sdk = Join-Path $paths.ModeRoot 'webview2-sdk'
    Get-CheckedDownload @($lock.webview.url) "$($paths.Downloads)/webview.tar.gz" $lock.webview.sha512
    Get-CheckedDownload @($lock.webview2.url) "$($paths.Downloads)/webview2.nupkg" $lock.webview2.sha256
    New-Item -ItemType Directory -Path $webview, $sdk -Force | Out-Null
    Invoke-Checked cmake @('-E','tar','tf',"$($paths.Downloads)/webview2.nupkg") "$($paths.Logs)/webview2-files.log" | Out-Null
    [IO.Compression.ZipFile]::ExtractToDirectory("$($paths.Downloads)/webview2.nupkg", $sdk, $true)
    Invoke-Checked tar.exe @('-xf', "$($paths.Downloads)/webview.tar.gz", '-C', $webview, '--strip-components=1')
    $extras += "-DFETCHCONTENT_SOURCE_DIR_WEBVIEW:PATH=$webview"
    $extras += "-DMSWebView2_ROOT:PATH=$sdk"
    if ($historical) { $extras += '-DWITH_WEBVIEW:BOOL=ON' }
}

# The CMake file API records the actual compiled targets and link settings.
$query = Join-Path $paths.Build '.cmake/api/v1/query'
New-Item -ItemType Directory -Path $query -Force | Out-Null
New-Item -ItemType File -Path (Join-Path $query 'codemodel-v2') -Force | Out-Null

$env:PKG_CONFIG_LIBDIR = "$($paths.Installed)/$($paths.Triplet)/lib/pkgconfig;$($paths.Installed)/$($paths.Triplet)/share/pkgconfig"
$env:PKG_CONFIG_PATH = ''
$pkgConfig = "$($paths.Installed)/$($paths.HostTriplet)/tools/pkgconf/pkgconf.exe"
if (-not (Test-Path -LiteralPath $pkgConfig)) { throw "Missing vcpkg host pkgconf: $pkgConfig." }
$preloads = @('-C', "$RepositoryRoot/cmake/$Mode.cmake")
if ($historical) { $preloads += @('-C', "$RepositoryRoot/cmake/historical-$Tag.cmake") }
$arguments = @('--fresh', '-S', $paths.Source, '-B', $paths.Build, '-G', 'Ninja') + $preloads + @(
    "-DCMAKE_TOOLCHAIN_FILE:FILEPATH=$($paths.Vcpkg)/scripts/buildsystems/vcpkg.cmake",
    "-DCMAKE_PROJECT_FreeRDP_INCLUDE:FILEPATH=$RepositoryRoot/cmake/targets.cmake",
    "-DCMAKE_INSTALL_PREFIX:PATH=$($paths.Stage)",
    "-DVCPKG_MANIFEST_DIR:PATH=$RepositoryRoot",
    '-DVCPKG_MANIFEST_INSTALL:BOOL=OFF',
    "-DVCPKG_INSTALLED_DIR:PATH=$($paths.Installed)",
    "-DVCPKG_TARGET_TRIPLET:STRING=$($paths.Triplet)",
    "-DVCPKG_HOST_TRIPLET:STRING=$($paths.HostTriplet)",
    "-DPKG_CONFIG_EXECUTABLE:FILEPATH=$pkgConfig"
) + $extras
Invoke-Checked cmake $arguments "$($paths.Logs)/configure.log"
$configureLog = Get-Content -LiteralPath "$($paths.Logs)/configure.log" -Raw
if ($configureLog -match 'Manually-specified variables were not used|No SDL library detected|was requested but could not be found|backend disabled|too old\..*Deactivating') {
    throw 'An option was ignored or an enabled dependency failed detection. Inspect configure.log.'
}

$cache = Get-CmakeCache $paths.Build
if ($cache.CMAKE_BUILD_TYPE -ne 'Release' -or $cache.CMAKE_GENERATOR -ne 'Ninja' -or
    $cache.CMAKE_C_COMPILER -notmatch '[/\\]cl\.exe$') {
    throw 'CMake did not select MSVC, Ninja and Release.'
}
$runtime = if ($Mode -eq 'static') { 'MultiThreaded' } else { 'MultiThreadedDLL' }
if ($cache.CMAKE_MSVC_RUNTIME_LIBRARY -ne $runtime) { throw 'MSVC CRT configuration mismatch.' }
$targetNames = @(
    'sdl3-freerdp', 'FreeRDPBuildProbe', 'FreeRDPBuildRdpdrLifecycle',
    'TestFreeRDPCodec', 'TestClient', 'TestCore', 'TestWinPRUtils'
)
if (-not $historical) { $targetNames += @('TestSDLDisplayOffsets', 'TestClipboard') }
if (Test-Path -LiteralPath "$($paths.Source)/client/Windows/cli/CMakeLists.txt") {
    $targetNames += 'wfreerdp'
}
if ($Mode -ne 'static' -and -not $historical) { $targetNames += 'freerdp-webview-aad-helper' }
# Build the client targets and the test programs selected by verify.ps1.
Invoke-Checked cmake (@('--build', $paths.Build, '--parallel', '--verbose', '--target') + $targetNames) "$($paths.Logs)/compile.log"
foreach ($component in @('libraries', 'client')) {
    Invoke-Checked cmake @('--install', $paths.Build, '--prefix', $paths.Stage, '--component', $component) "$($paths.Logs)/install-$component.log"
}
Assert-CleanSource $paths.Source $Commit $sourceTree

$buildRepositoryCommit = & git -C $RepositoryRoot rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'Cannot identify the build repository commit.' }
$runUrl = if ($env:GITHUB_RUN_ID) { "$env:GITHUB_SERVER_URL/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID" } else { $null }
Write-Json "$($paths.ModeRoot)/build-context.json" ([ordered]@{
    mode = $Mode
    freerdp = @{ repository = $lock.freerdp.repository; tag = $Tag; tagObject = $TagObject; commit = $Commit; signature = $SignatureStatus }
    vcpkg = $lock.vcpkg
    repositoryCommit = $buildRepositoryCommit
    buildStartedUtc = $started
    toolchain = $toolchain
    triplet = $paths.Triplet
    sourceTree = $sourceTree
    patches = $appliedPatches
    cmakeArguments = $arguments
    githubActionsRun = $runUrl
})
