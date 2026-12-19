[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('static','portable','experimental')][string] $Mode,
    [string] $OutputRoot = (Join-Path $PSScriptRoot '../out'),
    [string] $ExtractedPackage,
    [string] $ExpectedVersion,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string] $ExpectedCommit,
    [string] $Report
)

. "$PSScriptRoot/common.ps1"

function Invoke-HevcEncoderTest([string] $Build, [string] $Logs, [string] $Commit) {
    $report = 'ctest-hevc-encoder.xml'
    $failure = $null
    try {
        Invoke-Checked ctest @('--test-dir', $Build, '--no-tests=error', '--output-on-failure',
            '--timeout', '180', '--test-output-size-failed', '0', '-R', '^TestFreeRDPCodecHEVC$',
            '--output-junit', "$Logs/$report") "$Logs/ctest-hevc-encoder.log" | Out-Host
    } catch {
        if ($LASTEXITCODE -ne 8 -or $Commit -ne '61927fa6a2a2176434cf9135bb70a0081da05e48') { throw }
        $failure = $_
    }

    [xml]$junit = Get-Content -LiteralPath "$Logs/$report" -Raw
    $test = $junit.SelectSingleNode("//testcase[@name='TestFreeRDPCodecHEVC']")
    if (-not $test -or $test.status -eq 'notrun' -or $test.SelectSingleNode('skipped')) {
        throw 'The upstream HEVC encoder test did not run.'
    }
    if ($failure) {
        if (-not $test.SelectSingleNode('failure') -or
            $test.InnerText -notmatch 'HEVC 4:2:0: the stream''s chroma_format_idc is -1, want 1' -or
            $test.InnerText -notmatch 'HEVC 4:4:4: the stream''s chroma_format_idc is -1, want 3') { throw $failure }
        $detail = 'FreeRDP 3.35.0 selects the Media Foundation H.264 encoder for HEVC. The client HEVC decoder fixtures must pass independently.'
        Write-Warning $detail
        return @{ status = 'known-upstream-encoder-failure'; detail = $detail; report = $report }
    }
    $status = if ($test.InnerText -match 'no HEVC encoder|no encoder or decoder|no subsystem takes this profile') {
        'encoder-unavailable-for-at-least-one-profile'
    } else { 'passed' }
    return @{ status = $status; report = $report }
}

$paths = Get-BuildPaths $Mode $OutputRoot
$features = Read-Json "$RepositoryRoot/config/features.json"
$historical = $features.historical[[string]$ExpectedVersion]
$cleanRunner = [bool]$ExtractedPackage
$folder = if ($cleanRunner) { [IO.Path]::GetFullPath($ExtractedPackage) } else { $paths.Package }
$logs = if ($cleanRunner) { Join-Path (Split-Path -Parent $folder) 'clean-logs' } else { $paths.Logs }
New-Item -ItemType Directory -Path $logs -Force | Out-Null
if (-not $Report) { $Report = Join-Path $logs "buildconfig-$Mode.json" }
$cache = if ($cleanRunner) { $null } else { Get-CmakeCache $paths.Build }
$buildFlags = @($features.required.buildconfig)
$cacheFlags = @($features.required.cache)
$offFlags = @($features.required.disabled)
if ($Mode -eq 'static') {
    $offFlags += 'WITH_SDL_AUDIO'
} elseif ($historical) {
    $cacheFlags += @('WITH_SDL_LINK_SHARED', 'WITH_WEBVIEW')
} else {
    $buildFlags += @($features.portable.buildconfig)
    $cacheFlags += @($features.portable.cache)
}
if ($historical) {
    $cacheFlags = @($cacheFlags | Where-Object { $_ -ne 'WITH_RDPECAM_MOVIE' })
    $buildFlags = @($buildFlags | Where-Object { $_ -notin $historical.disabledBuildconfig })
    $offFlags += @($historical.disabledBuildconfig)
}
if ($Mode -eq 'experimental') {
    $buildFlags += @($features.experimental.buildconfig)
    $cacheFlags += @($features.experimental.cache)
}
if (-not $cleanRunner) {
    foreach ($name in $cacheFlags) {
        if ($cache[$name] -notmatch '^(ON|TRUE|1|YES)$') { throw "Required configure check failed: $name=$($cache[$name])." }
    }
}

$clients = [ordered]@{}
$clientNames = @('sdl-freerdp.exe')
$winPath = Join-Path $folder 'wfreerdp.exe'
if (Test-Path -LiteralPath $winPath) { $clientNames += 'wfreerdp.exe' }
if (-not $cleanRunner -and (Test-Path -LiteralPath "$($paths.Source)/client/Windows/cli/CMakeLists.txt") -and
    $clientNames -notcontains 'wfreerdp.exe') {
    throw 'Upstream contains the Windows client, but wfreerdp.exe is missing.'
}

foreach ($client in $clientNames) {
    $name = [IO.Path]::GetFileNameWithoutExtension($client)
    $workingDirectory = $folder
    try {
        if ($Mode -eq 'static') {
            $workingDirectory = Join-Path ([IO.Path]::GetTempPath()) ("freerdp-smoke-" + [guid]::NewGuid())
            New-Item -ItemType Directory -Path $workingDirectory | Out-Null
            Copy-Item -LiteralPath (Join-Path $folder $client) -Destination $workingDirectory
        }
        $binary = Join-Path $workingDirectory $client
        $versionOutput = Invoke-Probe $binary @('/version') $workingDirectory "$logs/$name-version.txt"
        $versionMatch = [regex]::Match($versionOutput, 'FreeRDP version\s+(?:\[[^\r\n]+\]\s+)?(?<version>\d+\.\d+\.\d+(?:[-+][a-z0-9.]+)?)\s+\((?<revision>[^\r\n]+)\)', 'IgnoreCase')
        if (-not $versionMatch.Success) { throw "No upstream version output from $name" }
        $reportedVersion = $versionMatch.Groups['version'].Value
        $revision = $versionMatch.Groups['revision'].Value
        if ($ExpectedVersion -and $reportedVersion -ne $ExpectedVersion) {
            throw "$name returned $reportedVersion, expected $ExpectedVersion"
        }
        if ($revision -cnotmatch '^[0-9a-f]{7,40}$' -or -not $ExpectedCommit.StartsWith($revision, [StringComparison]::Ordinal)) {
            throw "$name reported revision $revision, expected a prefix of $ExpectedCommit"
        }

        $configOutput = Invoke-Probe $binary @('/buildconfig') $workingDirectory "$logs/$name-buildconfig.txt"
        $helpOutput = Invoke-Probe $binary @('/help') $workingDirectory "$logs/$name-help.txt"
        $values = [ordered]@{}
        $matchesFound = [regex]::Matches($configOutput, '(?<!\S)((?:WITH_[A-Z0-9_]+|BUILD_TESTING[A-Z0-9_]*|WINPR_HAVE_[A-Z0-9_]+))=([^\s]*)')
        foreach ($match in $matchesFound) { $values[$match.Groups[1].Value] = $match.Groups[2].Value }
        foreach ($flag in $buildFlags) {
            if ($values[$flag] -notmatch '^(ON|TRUE|1|YES)$') { throw "$name /buildconfig missing $flag=ON" }
        }
        foreach ($flag in $offFlags) {
            if ($values[$flag] -match '^(ON|TRUE|1|YES)$') { throw "$name /buildconfig enables forbidden $flag" }
        }
        foreach ($feature in $features.required.help) {
            if ($helpOutput -notmatch "\b$([regex]::Escape($feature))\b") { throw "$name /help does not advertise $feature" }
        }
        if ($configOutput -notmatch 'Target architecture:\s*x64\b' -or $configOutput -notmatch 'Compiler:\s*MSVC\b') {
            throw "$name /buildconfig did not report an x64 MSVC build."
        }
        foreach ($iteration in 2..3) {
            Invoke-Probe $binary @('/version') $workingDirectory "$logs/$name-version-$iteration.txt" | Out-Null
        }
        $clients[$name] = @{
            version = $reportedVersion
            revision = $revision
            flags = $values
            commandLineChecks = @('/version','/buildconfig','/help')
            startupIterations = 3
            sha256 = Get-Sha256 $binary
        }
    } finally {
        if ($Mode -eq 'static' -and $workingDirectory -ne $folder) {
            Remove-Item -LiteralPath $workingDirectory -Recurse -Force
        }
    }
}
if (@($clients.Values | ForEach-Object { $_.version } | Select-Object -Unique).Count -ne 1) {
    throw 'Client version outputs differ.'
}
if ($Mode -ne 'static' -and -not $historical -and -not (Test-Path -LiteralPath (Join-Path $folder 'freerdp-webview-aad-helper.exe'))) {
    throw 'The portable WebView authentication helper is missing.'
}
if ($Mode -eq 'static' -and @(Get-ChildItem -LiteralPath $folder -File -Filter '*.dll').Count) {
    throw 'The single-file distribution contains DLLs.'
}

$peReport = Join-Path $logs 'package-pe.json'
$peArguments = @("$PSScriptRoot/pe.py", $folder, '--mode', $Mode, '--report', $peReport)
if (-not $cleanRunner) {
    $resources = @('font/OpenSans-VariableFont_wdth,wght.ttf', 'FreeRDP_Icon.svg',
                   'icon_info.svg', 'icon_warning.svg', 'icon_error.svg')
    foreach ($resource in $resources) {
        $peArguments += @('--sdl-resource', "$($paths.Source)/resources/$resource")
    }
}
Invoke-Checked python $peArguments

$reportData = [ordered]@{
    mode = $Mode
    clients = $clients
    windowsClient = if ($clientNames -contains 'wfreerdp.exe') { 'present' } else { 'upstream target absent' }
    testedOnFreshRunner = $cleanRunner
    pe = Read-Json $peReport
    configureChecks = $cacheFlags
    expected = $features.expected
    incompatible = $features.incompatible
    unavailable = $features.unavailable
    experimental = if ($Mode -eq 'experimental') { $features.experimental } else { $null }
    requiresRemoteSession = @(
        'GFX negotiation including AVC444', 'display scaling and keyboard/mouse capture',
        'audio capture and playback', 'clipboard transfer', 'device redirection and RemoteApp',
        'Gateway, domain and Entra sign-in', 'server redirection across a live session'
    )
}
if ($historical) {
    $reportData['historical'] = $historical
    $reportData['expected']['avc444v2'] = $historical.avc444v2
    $reportData['expected']['mediaFoundation'] = $historical.mediaFoundation
    $reportData['expected']['audio'] = $historical.audio
    $reportData['unavailable']['nativeWindowsCamera'] = $historical.windowsCamera
    $reportData['unavailable']['mediaFoundation'] = $historical.mediaFoundation
}

if (-not $cleanRunner) {
    $probeFolder = Join-Path $paths.ModeRoot 'test-runtime'
    New-Item -ItemType Directory -Path $probeFolder -Force | Out-Null
    Get-ChildItem -LiteralPath $folder -File -Filter '*.dll' | Copy-Item -Destination $probeFolder
    $probe = Join-Path $probeFolder 'FreeRDPBuildProbe.exe'
    $lifecycle = Join-Path $probeFolder 'FreeRDPBuildRdpdrLifecycle.exe'
    Copy-Item -LiteralPath "$($paths.Build)/FreeRDPBuildProbe.exe", "$($paths.Build)/FreeRDPBuildRdpdrLifecycle.exe" -Destination $probeFolder
    $capabilities = Invoke-Probe $probe @() $probeFolder "$logs/native-probe.txt" 100
    $runtime = [ordered]@{}
    foreach ($line in ($capabilities -split '\r?\n')) {
        if ($line -match '^([a-z][a-z0-9_.]+)=(.*)$') { $runtime[$Matches[1]] = $Matches[2] }
    }
    if (-not $runtime['ffmpeg.license'] -or -not $runtime['decoder.h264'] -or -not $runtime['channel.rdpdr']) {
        throw 'Actual backend output is missing from the native probe.'
    }
    $lifecycleLog = Join-Path $logs 'rdpdr-lifecycle.txt'
    $lifecycleResult = @{ status = 'passed'; report = 'rdpdr-lifecycle.txt' }
    try {
        Invoke-Probe $lifecycle @() $probeFolder $lifecycleLog 45 | Out-Null
    } catch {
        if (-not $historical -or $_.Exception.Message -notmatch ' exited with 1\. ' -or
            -not (Test-Path -LiteralPath $lifecycleLog)) { throw }
        $lifecycleOutput = Get-Content -LiteralPath $lifecycleLog -Raw
        if ($lifecycleOutput -notmatch 'Timed out waiting for 2 drive notification windows' -or
            $lifecycleOutput -notmatch 'PostMessage failed with error 1400') { throw }
        $lifecycleResult = @{
            status = 'known-failure'
            report = 'rdpdr-lifecycle.txt'
            detail = $historical.rdpdrLifecycle
        }
        Write-Warning $lifecycleResult.detail
    }

    $env:PATH = "$folder;$($paths.Stage)/bin;$($paths.Installed)/$($paths.Triplet)/bin;$env:PATH"
    $pattern = '^(TestFreeRDPCodec.*|TestFreeRDPRegion|TestSDLDisplayOffsets|TestClipboard.*|TestPrimitives.*|TestCmdline.*|TestClient.*|TestSettings|TestVersion)$'
    $selection = @('-R', $pattern)
    $mustRun = @('TestFreeRDPCodecH264','TestFreeRDPCodecProgressive','TestFreeRDPCodecRemoteFX','TestClipboardFormats')
    if (-not $historical) { $mustRun += @('TestFreeRDPCodecAudio','TestSDLDisplayOffsets') }
    if ($Mode -eq 'experimental') {
        $mustRun += @('TestFreeRDPCodecAV1','TestFreeRDPCodecAV2')
        $selection += @('-E', '^TestFreeRDPCodecHEVC$')
    }
    $listed = (Invoke-Checked ctest (@('--test-dir', $paths.Build, '--show-only=json-v1') + $selection) |
        Out-String | ConvertFrom-Json).tests.name
    foreach ($test in $mustRun) {
        if ($listed -notcontains $test) { throw "Upstream test is absent: $test" }
    }
    $softwareCodecTests = $Mode -eq 'experimental' -and $env:RUNNER_ENVIRONMENT -eq 'github-hosted'
    $ffmpegConfig = $null
    $previousConfig = $null
    try {
        if ($softwareCodecTests) {
            # FreeRDP reads the Windows user profile for its FFmpeg settings.
            $configDirectory = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'freerdp'
            New-Item -ItemType Directory -Path $configDirectory -Force | Out-Null
            $configPath = Join-Path $configDirectory 'ffmpeg.json'
            if (Test-Path -LiteralPath $configPath) { $previousConfig = [IO.File]::ReadAllBytes($configPath) }
            $ffmpegConfig = $configPath
            Write-Json $ffmpegConfig @{ useHwDecoder = $false; useHwEncoder = $false }
            Copy-Item -LiteralPath $ffmpegConfig -Destination "$logs/ctest-ffmpeg.json"
        }
        Invoke-Checked ctest (@('--test-dir', $paths.Build, '--no-tests=error', '--output-on-failure',
            '--timeout', '180', '--test-output-size-passed', '0', '--output-junit', "$logs/ctest.xml") + $selection) "$logs/ctest.log"
        if ($Mode -eq 'experimental') { $hevcEncoder = Invoke-HevcEncoderTest $paths.Build $logs $ExpectedCommit }
    } finally {
        if ($ffmpegConfig) {
            if ($null -ne $previousConfig) { [IO.File]::WriteAllBytes($ffmpegConfig, $previousConfig) }
            else { Remove-Item -LiteralPath $ffmpegConfig -ErrorAction SilentlyContinue }
        }
    }
    [xml]$junit = Get-Content -LiteralPath "$logs/ctest.xml" -Raw
    foreach ($test in $mustRun) {
        $element = $junit.SelectSingleNode("//testcase[@name='$test']")
        if (-not $element -or $element.SelectSingleNode('failure|skipped') -or $element.InnerText -match '\bskipping, no\b') {
            throw "Required upstream test did not execute successfully: $test"
        }
    }
    $reportData['runtime'] = $runtime
    $reportData['ctest'] = @{ count = @($listed).Count; required = $mustRun; tests = @($listed); report = 'ctest.xml' }
    if ($Mode -eq 'experimental') {
        $decoderTest = $junit.SelectSingleNode("//testcase[@name='TestFreeRDPCodecH264']")
        if ($decoderTest.InnerText -match 'no HEVC (?:4:4:4 )?decoder available, skipping') {
            throw 'The upstream test skipped a required HEVC decoder fixture.'
        }
        $reportData['ctest']['hevcDecoder'] = 'HEVC 4:2:0 and 4:4:4 fixtures passed in TestFreeRDPCodecH264.'
        $reportData['ctest']['hevcEncoder'] = $hevcEncoder
        if ($softwareCodecTests) { $reportData['ctest']['ffmpegProfile'] = 'software on GitHub-hosted Windows' }
    }
    $reportData['rdpdrLifecycle'] = $lifecycleResult
    $reportData['configureWarnings'] = @(
        Select-String -LiteralPath "$logs/configure.log" -Pattern 'CMake (?:Deprecation )?Warning|^-- .*disabled' |
            ForEach-Object { $_.Line.Trim() }
    )
}
Write-Json $Report $reportData
