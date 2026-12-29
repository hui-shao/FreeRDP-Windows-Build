Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$RepositoryRoot = Split-Path -Parent $PSScriptRoot

function Read-Json([string] $Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Write-Json([string] $Path, $Value) {
    $Value | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $Path -Encoding utf8
}

function Invoke-Checked([string] $Program, [string[]] $ArgumentList, [string] $Log) {
    if ($Log) {
        & $Program @ArgumentList 2>&1 | Tee-Object -FilePath $Log
    } else {
        & $Program @ArgumentList
    }
    if ($LASTEXITCODE -ne 0) {
        throw "$Program exited with $LASTEXITCODE (log: $Log)"
    }
}

function Resolve-UpstreamSource([string] $Source) {
    $arguments = @("$RepositoryRoot/scripts/github_release.py", 'source')
    if ($Source) { $arguments += @('--source', $Source) }
    Invoke-Checked python $arguments | ConvertFrom-Json -AsHashtable
}

function Get-Sha256([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-CheckedDownload([string[]] $Urls, [string] $Path, [string] $Hash) {
    $algorithm = if ($Hash.Length -eq 128) { 'SHA512' } else { 'SHA256' }
    if ($Hash -notmatch '^(?:[0-9a-f]{64}|[0-9a-f]{128})$') {
        throw 'The download lacks a valid SHA-256 or SHA-512.'
    }
    if (Test-Path -LiteralPath $Path) {
        if ((Get-FileHash -LiteralPath $Path -Algorithm $algorithm).Hash -eq $Hash) { return }
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    $temporary = "$Path.partial"
    foreach ($url in $Urls) {
        try {
            Invoke-WebRequest -Uri $url -OutFile $temporary -TimeoutSec 240 -MaximumRetryCount 2
            if ((Get-FileHash -LiteralPath $temporary -Algorithm $algorithm).Hash -ne $Hash) {
                throw "Hash mismatch for $url"
            }
            Move-Item -LiteralPath $temporary -Destination $Path -Force
            return
        } catch {
            Write-Warning $_.Exception.Message
            Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        }
    }
    throw "Unable to download verified file $Path"
}

function Get-BuildPaths([string] $Mode, [string] $OutputRoot) {
    $root = [IO.Path]::GetFullPath($OutputRoot)
    $modeRoot = Join-Path $root $Mode
    @{
        Root = $root
        ModeRoot = $modeRoot
        Source = Join-Path $modeRoot 'source'
        Build = Join-Path $modeRoot 'build'
        Stage = Join-Path $modeRoot 'install'
        Logs = Join-Path $modeRoot 'logs'
        Package = Join-Path $modeRoot 'package'
        Dist = Join-Path $modeRoot 'dist'
        Vcpkg = Join-Path $root 'vcpkg'
        Installed = Join-Path $modeRoot 'vcpkg-installed'
        Downloads = Join-Path $root 'downloads'
        Buildtrees = Join-Path $modeRoot 'vcpkg-buildtrees'
        Packages = Join-Path $modeRoot 'vcpkg-packages'
        Triplet = if ($Mode -eq 'static') { 'x64-windows-freerdp-static' } else { 'x64-windows-freerdp-portable' }
        HostTriplet = 'x64-windows-freerdp-host'
    }
}

function Initialize-Msvc {
    if (-not $IsWindows) { throw 'This build requires a native Windows x64 host.' }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $visualStudio = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($LASTEXITCODE -ne 0 -or -not $visualStudio) { throw 'Visual Studio C++ x64 tools are missing.' }
    $vcvars = Join-Path $visualStudio 'VC\Auxiliary\Build\vcvarsall.bat'
    $batch = Join-Path ([IO.Path]::GetTempPath()) ("freerdp-vcvars-{0}.cmd" -f [guid]::NewGuid())
    try {
        @('@echo off', ('call "{0}" x64' -f $vcvars), 'if errorlevel 1 exit /b 1', 'set') |
            Set-Content -LiteralPath $batch -Encoding ascii
        $environment = & ${env:ComSpec} /d /c "$batch"
        if ($LASTEXITCODE -ne 0) { throw 'vcvarsall.bat could not initialize the x64 toolchain.' }
        foreach ($line in $environment) {
            if ($line -match '^([^=]+)=(.*)$') {
                [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
            }
        }
    } finally {
        Remove-Item -LiteralPath $batch -Force -ErrorAction SilentlyContinue
    }
    if ($env:VSCMD_ARG_TGT_ARCH -ne 'x64' -or -not $env:WindowsSDKVersion) {
        throw 'vcvarsall did not select x64 and a Windows SDK.'
    }
    $compiler = (Get-Command cl.exe -ErrorAction Stop).Source
    $cmakeVersion = & cmake --version | Select-Object -First 1
    $ninjaVersion = & ninja --version
    if (-not $cmakeVersion -or -not $ninjaVersion) { throw 'CMake and Ninja are required.' }
    [ordered]@{
        msvc = (Get-Item -LiteralPath $compiler).VersionInfo.FileVersion
        vcTools = $env:VCToolsVersion
        windowsSdk = $env:WindowsSDKVersion.TrimEnd('\')
        cmake = $cmakeVersion
        ninja = $ninjaVersion
        runner = $env:ImageOS
        runnerImage = $env:ImageVersion
    }
}

function Assert-CleanSource([string] $Path, [string] $ExpectedCommit, [string] $ExpectedTree) {
    $actualCommit = & git -C $Path rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $actualCommit -ne $ExpectedCommit) {
        throw "Checkout $Path is at $actualCommit instead of $ExpectedCommit"
    }
    if (-not $ExpectedTree) {
        $ExpectedTree = & git -C $Path rev-parse 'HEAD^{tree}'
        if ($LASTEXITCODE -ne 0) { throw 'Cannot identify the pristine upstream tree.' }
    }
    $actualTree = & git -C $Path write-tree
    if ($LASTEXITCODE -ne 0 -or $actualTree -ne $ExpectedTree) {
        throw "Unexpected staged source changes in $Path"
    }
    & git -C $Path diff --quiet
    if ($LASTEXITCODE -ne 0) { throw "Unexpected unstaged source changes in $Path" }
    $untracked = & git -C $Path ls-files --others
    if ($LASTEXITCODE -ne 0 -or $untracked) {
        throw "Unexpected untracked content in the FreeRDP checkout: $untracked"
    }
}

function Get-SourcePatch([string] $Mode) {
    if ($Mode -eq 'static') { Join-Path $RepositoryRoot 'patches/0001-winpr-static-image-imports.patch' }
}

function Get-CmakeCache([string] $Build) {
    $entries = [ordered]@{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $Build 'CMakeCache.txt')) {
        if ($line -match '^([^#/:][^:]*):[^=]+=(.*)$') { $entries[$Matches[1]] = $Matches[2] }
    }
    $entries
}

function Invoke-Probe([string] $File, [string[]] $Arguments, [string] $Directory, [string] $Log, [int] $Seconds = 45) {
    $start = [Diagnostics.ProcessStartInfo]::new($File)
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.WorkingDirectory = $Directory
    # Startup tests use Windows' normal DLL search, with no build/SDK/vcpkg PATH.
    $start.Environment['PATH'] = "$(Join-Path $env:SystemRoot 'System32');$env:SystemRoot"
    foreach ($name in @($start.Environment.Keys)) {
        if ($name -match '^(?:FREERDP|WINPR|VCPKG|OPENSSL|SDL|PKG_CONFIG)_' -or $name -eq 'SSL_CERT_FILE') {
            $start.Environment.Remove($name) | Out-Null
        }
    }
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($Seconds * 1000)) {
            $process.Kill($true)
            $process.WaitForExit()
            throw "Timed out running $File $Arguments"
        }
        $output = $stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult()
        Set-Content -LiteralPath $Log -Value $output -Encoding utf8
        if ($process.ExitCode -ne 0) {
            throw "$File $Arguments exited with $($process.ExitCode). See $Log."
        }
        $output
    } finally {
        $process.Dispose()
    }
}
