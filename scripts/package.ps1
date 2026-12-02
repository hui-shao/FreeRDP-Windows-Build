[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('static','portable','experimental')][string] $Mode,
    [string] $OutputRoot = (Join-Path $PSScriptRoot '../out')
)

. "$PSScriptRoot/common.ps1"
$paths = Get-BuildPaths $Mode $OutputRoot
$context = Read-Json "$($paths.ModeRoot)/build-context.json"
$lock = Read-Json "$RepositoryRoot/config/versions.json"
$historical = $lock.freerdp.historicalArtifacts[[string]$context.freerdp.tag]
Assert-CleanSource $paths.Source $context.freerdp.commit $context.sourceTree
$toolchain = Initialize-Msvc
if ($toolchain.msvc -ne $context.toolchain.msvc -or $toolchain.windowsSdk -ne $context.toolchain.windowsSdk) {
    throw 'Packaging toolchain differs from the recorded build toolchain.'
}
foreach ($directory in @($paths.Package, $paths.Dist)) {
    if (Test-Path -LiteralPath $directory) { Remove-Item -LiteralPath $directory -Recurse -Force }
    New-Item -ItemType Directory -Path $directory | Out-Null
}

$targetPrefix = Join-Path $paths.Installed $paths.Triplet
$clientFolder = Join-Path $paths.Stage 'bin'
$clients = @('sdl-freerdp.exe')
if (Test-Path -LiteralPath "$($paths.Source)/client/Windows/cli/CMakeLists.txt") { $clients += 'wfreerdp.exe' }
$roots = @($clients)
if ($Mode -ne 'static' -and -not $historical) { $roots += 'freerdp-webview-aad-helper.exe' }
foreach ($file in $roots) {
    Copy-Item -LiteralPath (Join-Path $clientFolder $file) -Destination $paths.Package
}

$imports = @("$PSScriptRoot/pe.py", $paths.Package, '--mode', $Mode, '--report', "$($paths.Logs)/staged-pe.json")
if ($Mode -ne 'static') {
    # vcpkg and FreeRDP install roots are the only non-system providers.
    $redist = Join-Path $env:VCToolsRedistDir 'x64'
    $crt = @(Get-ChildItem -LiteralPath $redist -Directory -Filter 'Microsoft.VC*.CRT')
    if ($crt.Count -ne 1) { throw 'The matching Microsoft x64 app-local runtime is missing or ambiguous.' }
    $imports += @('--from-dir', $clientFolder, '--from-dir', "$targetPrefix/bin", '--from-dir', $crt[0].FullName)
}
Invoke-Checked python $imports

$notices = Join-Path $paths.Package 'licenses'
New-Item -ItemType Directory -Path $notices | Out-Null
Copy-Item -LiteralPath "$($paths.Source)/LICENSE" -Destination "$notices/FreeRDP-Apache-2.0.txt"
Copy-Item -LiteralPath "$($paths.Source)/resources/font/OFL.txt" -Destination "$notices/Open-Sans-OFL.txt"
Copy-Item -LiteralPath "$RepositoryRoot/LICENSE" -Destination "$notices/Build-scripts-Apache-2.0.txt"
Get-ChildItem -LiteralPath "$targetPrefix/share" -Directory | ForEach-Object {
    $notice = Join-Path $_.FullName 'copyright'
    if (Test-Path -LiteralPath $notice) { Copy-Item -LiteralPath $notice -Destination "$notices/$($_.Name).txt" }
}
if ($Mode -ne 'static') {
    Copy-Item -LiteralPath "$($paths.ModeRoot)/webview/LICENSE" -Destination "$notices/WebView.txt"
    Copy-Item -LiteralPath "$($paths.ModeRoot)/webview2-sdk/LICENSE.txt" -Destination "$notices/WebView2-SDK.txt"
}
Copy-Item -LiteralPath "$RepositoryRoot/docs/distribution.txt" -Destination "$($paths.Package)/README.txt"

$reportFile = Join-Path $paths.Dist "buildconfig-$Mode.json"
& "$PSScriptRoot/verify.ps1" -Mode $Mode -OutputRoot $OutputRoot -ExpectedVersion $context.freerdp.tag -ExpectedCommit $context.freerdp.commit -Report $reportFile
$report = Read-Json $reportFile
$version = $report.clients['sdl-freerdp'].version
if (-not $context.freerdp.tag) { $version = "$version-$($context.freerdp.commit.Substring(0, 12))" }
$artifact = "freerdp-$version-windows-x64-$Mode"
$zip = Join-Path $paths.Dist "$artifact.zip"

$compliance = Join-Path $paths.ModeRoot 'compliance'
if (Test-Path -LiteralPath $compliance) { Remove-Item -LiteralPath $compliance -Recurse -Force }
New-Item -ItemType Directory -Path "$compliance/archives", "$compliance/recipes" -Force | Out-Null
foreach ($key in $lock.redistributionSources.Keys) {
    $source = $lock.redistributionSources[$key]
    $archive = Get-ChildItem -LiteralPath $paths.Downloads -File -Filter "*$($source.file)" | Where-Object {
        (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA512).Hash -eq $source.sha512
    } | Select-Object -First 1
    if (-not $archive) {
        Get-CheckedDownload @($source.urls) "$($paths.Downloads)/$($source.file)" $source.sha512
        $archive = Get-Item -LiteralPath "$($paths.Downloads)/$($source.file)"
    }
    Copy-Item -LiteralPath $archive.FullName -Destination "$compliance/archives/$($source.file)"
}
Invoke-Checked git @('-C', $paths.Source, 'archive', '--format=tar.gz', "--output=$compliance/archives/FreeRDP-source.tar.gz", $context.freerdp.commit)
Invoke-Checked git @('-C', $RepositoryRoot, 'archive', '--format=tar.gz', "--output=$compliance/archives/build-project-source.tar.gz", $context.repositoryCommit)
Copy-Item -LiteralPath "$RepositoryRoot/docs/distribution.txt" -Destination "$compliance/README.txt"
Copy-Item -LiteralPath "$($paths.Build)/CMakeCache.txt" -Destination "$compliance/CMakeCache.txt"
Copy-Item -LiteralPath "$($paths.Logs)/native-probe.txt" -Destination "$compliance/FFmpeg-configuration.txt"
if ($Mode -ne 'static') {
    Copy-Item -LiteralPath "$($paths.Downloads)/webview.tar.gz" -Destination "$compliance/archives"
}

$context['version'] = $version
$context['cmakeCache'] = Get-CmakeCache $paths.Build
$context['tests'] = @{
    ctest = $report.ctest
    rdpdrLifecycle = $report.rdpdrLifecycle
    runtime = $report.runtime
    startup = $report.clients
    additionalVerification = 'CI runs startup and PE checks again on a fresh runner.'
}
Write-Json "$($paths.ModeRoot)/metadata-input.json" $context
Invoke-Checked python @("$PSScriptRoot/metadata.py", '--mode-root', $paths.ModeRoot,
    '--triplet', $paths.Triplet, '--vcpkg-root', $paths.Vcpkg, '--project', $RepositoryRoot)
Copy-Item -LiteralPath "$($paths.Dist)/sbom.spdx.json" -Destination "$($paths.Package)/sbom.spdx.json"

if ($Mode -eq 'static') {
    Invoke-Checked python @("$PSScriptRoot/relink.py", $paths.Build, "$targetPrefix/lib", "$compliance/relink", $paths.Source)
    Push-Location "$compliance/relink"
    try {
        foreach ($file in $clients) {
            $name = [IO.Path]::GetFileNameWithoutExtension($file)
            Invoke-Checked link.exe @("@$name.rsp") "$($paths.Logs)/relink-$name.log"
            $relinked = Invoke-Probe (Join-Path (Get-Location).Path $file) @('/version') (Get-Location).Path "$($paths.Logs)/relink-$name-version.txt"
            if ($relinked -notmatch 'FreeRDP version') { throw "Relinked $name did not start." }
            Remove-Item -LiteralPath $file -Force
        }
    } finally { Pop-Location }
}
$archiveInputs = @((Get-ChildItem -LiteralPath $paths.Package -Force).FullName)
Compress-Archive -LiteralPath $archiveInputs -DestinationPath $zip -CompressionLevel Optimal
$complianceInputs = @((Get-ChildItem -LiteralPath $compliance -Force).FullName)
Compress-Archive -LiteralPath $complianceInputs -DestinationPath "$($paths.Dist)/$artifact-source.zip" -CompressionLevel Optimal

if ($Mode -eq 'static') {
    foreach ($file in $clients) {
        $name = [IO.Path]::GetFileNameWithoutExtension($file)
        Copy-Item -LiteralPath "$($paths.Package)/$file" -Destination "$($paths.Dist)/$name-$version-windows-x64-static.exe"
    }
}
$context = Read-Json "$($paths.Dist)/build-info.json"
$context['finishedUtc'] = [DateTimeOffset]::UtcNow.ToString('o')
$context['sha256'] = [ordered]@{}
Get-ChildItem -LiteralPath $paths.Dist -File | Where-Object Name -ne 'build-info.json' | Sort-Object Name | ForEach-Object {
    $context['sha256'][$_.Name] = Get-Sha256 $_.FullName
}
Write-Json "$($paths.Dist)/build-info.json" $context
Get-ChildItem -LiteralPath $paths.Dist -File | Sort-Object Name | ForEach-Object {
    "$(Get-Sha256 $_.FullName)  $($_.Name)"
} | Set-Content -LiteralPath "$($paths.Dist)/SHA256SUMS.txt" -Encoding ascii
