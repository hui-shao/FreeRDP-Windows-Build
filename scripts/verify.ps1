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

function Invoke-HevcEncoderDiagnostic([string] $Build, [string] $Logs) {
    $report = 'ctest-hevc-encoder.xml'
    $reportPath = Join-Path $Logs $report
    $log = 'ctest-hevc-encoder.log'
    $logPath = Join-Path $Logs $log
    if (Test-Path -LiteralPath $reportPath) { Remove-Item -LiteralPath $reportPath }
    $failure = $null
    try {
        Invoke-Checked ctest @('--test-dir', $Build, '--no-tests=error', '--output-on-failure',
            '--timeout', '180', '--test-output-size-failed', '0', '-R', '^TestFreeRDPCodecHEVC$',
            '--output-junit', $reportPath) $logPath | Out-Host
    } catch {
        if ($LASTEXITCODE -ne 8) { throw }
        $failure = $_
    }

    [xml]$junit = Get-Content -LiteralPath $reportPath -Raw
    $test = $junit.SelectSingleNode("//testcase[@name='TestFreeRDPCodecHEVC']")
    if (-not $test -or $test.GetAttribute('status') -notin @('run', 'fail') -or $test.SelectSingleNode('skipped')) {
        throw 'The upstream HEVC encoder test did not run.'
    }
    if ($failure) {
        $result = $test.SelectSingleNode('failure')
        if ($test.GetAttribute('status') -ne 'fail' -or -not $result) { throw $failure }
        $detail = $result.GetAttribute('message')
        # Some CTest releases omit the failure message in JUnit. Use the CTest summary in that case.
        if (-not $detail -and (Select-String -LiteralPath $logPath -Pattern '^\s*\d+\s+-\s+TestFreeRDPCodecHEVC\s+\(Failed\)\s*$' -Quiet)) {
            $detail = 'Failed'
        }
        if ($detail -ne 'Failed') { throw $failure }
        Write-Warning "The HEVC encoder round trip failed. See $log for the encoder diagnostics."
        return @{ status = 'failed'; detail = $detail; report = $report; log = $log }
    }
    if ($test.GetAttribute('status') -ne 'run') { throw 'The HEVC encoder result disagrees with the CTest exit code.' }
    $status = if ($test.InnerText -match 'no HEVC encoder|no encoder or decoder|no subsystem takes this profile') {
        'encoder-unavailable-for-at-least-one-profile'
    } else { 'passed' }
    return @{ status = $status; report = $report }
}

$paths = Get-BuildPaths $Mode $OutputRoot
$features = Read-Json "$RepositoryRoot/config/features.json"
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
} else {
    $buildFlags += @($features.portable.buildconfig)
    $cacheFlags += @($features.portable.cache)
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
if ($Mode -ne 'static' -and -not (Test-Path -LiteralPath (Join-Path $folder 'freerdp-webview-aad-helper.exe'))) {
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
    if ($Mode -eq 'experimental' -and $runtime['decoder.hevc'] -ne '1') {
        throw 'The native probe did not verify the FFmpeg HEVC decoder.'
    }
    Invoke-Probe $lifecycle @() $probeFolder "$logs/rdpdr-lifecycle.txt" 45 | Out-Null

    $env:PATH = "$folder;$($paths.Stage)/bin;$($paths.Installed)/$($paths.Triplet)/bin;$env:PATH"
    $pattern = '^(TestFreeRDPCodec.*|TestFreeRDPRegion|TestSDLDisplayOffsets|TestClipboard.*|TestPrimitives.*|TestCmdline.*|TestClient.*|TestSettings|TestVersion)$'
    $selection = @('-R', $pattern)
    $listed = (Invoke-Checked ctest (@('--test-dir', $paths.Build, '--show-only=json-v1') + $selection) |
        Out-String | ConvertFrom-Json).tests.name
    $mustRun = @('TestFreeRDPCodecH264','TestFreeRDPCodecProgressive','TestFreeRDPCodecRemoteFX',
        'TestClipboardFormats','TestFreeRDPCodecAudio','TestSDLDisplayOffsets')
    $encoderDiagnosticAvailable = $Mode -eq 'experimental' -and $listed -contains 'TestFreeRDPCodecHEVC'
    if ($encoderDiagnosticAvailable) {
        $selection += @('-E', '^TestFreeRDPCodecHEVC$')
        $listed = @($listed | Where-Object { $_ -ne 'TestFreeRDPCodecHEVC' })
    }
    if ($Mode -eq 'experimental') { $mustRun += @('TestFreeRDPCodecAV1','TestFreeRDPCodecAV2') }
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
        [xml]$junit = Get-Content -LiteralPath "$logs/ctest.xml" -Raw
        foreach ($test in $mustRun) {
            $element = $junit.SelectSingleNode("//testcase[@name='$test']")
            if (-not $element -or $element.GetAttribute('status') -ne 'run' -or
                $element.SelectSingleNode('failure|skipped') -or $element.InnerText -match '\bskipping, no\b') {
                throw "Required upstream test did not execute successfully: $test"
            }
        }
        if ($Mode -eq 'experimental') {
            $decoderTest = $junit.SelectSingleNode("//testcase[@name='TestFreeRDPCodecH264']")
            if ($decoderTest.InnerText -match 'no HEVC (?:4:4:4 )?decoder available, skipping') {
                throw 'The upstream test skipped a required HEVC decoder fixture.'
            }
        }
        $hevcEncoder = if ($encoderDiagnosticAvailable) {
            Invoke-HevcEncoderDiagnostic $paths.Build $logs
        } else { @{ status = 'not-registered' } }
    } finally {
        if ($ffmpegConfig) {
            if ($null -ne $previousConfig) { [IO.File]::WriteAllBytes($ffmpegConfig, $previousConfig) }
            else { Remove-Item -LiteralPath $ffmpegConfig -ErrorAction SilentlyContinue }
        }
    }
    $reportData['runtime'] = $runtime
    $reportData['ctest'] = @{ count = @($listed).Count; required = $mustRun; tests = @($listed); report = 'ctest.xml' }
    if ($encoderDiagnosticAvailable -or $Mode -eq 'experimental') { $reportData['ctest']['hevcEncoder'] = $hevcEncoder }
    if ($Mode -eq 'experimental') {
        $reportData['ctest']['hevcDecoder'] = 'HEVC 4:2:0 and 4:4:4 fixtures passed in TestFreeRDPCodecH264.'
        if ($softwareCodecTests) { $reportData['ctest']['ffmpegProfile'] = 'software on GitHub-hosted Windows' }
    }
    $reportData['rdpdrLifecycle'] = @{ status = 'passed'; report = 'rdpdr-lifecycle.txt' }
    $reportData['configureWarnings'] = @(
        Select-String -LiteralPath "$logs/configure.log" -Pattern 'CMake (?:Deprecation )?Warning|^-- .*disabled' |
            ForEach-Object { $_.Line.Trim() }
    )
}
Write-Json $Report $reportData
