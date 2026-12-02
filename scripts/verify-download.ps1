[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('static','portable','experimental')][string] $Mode,
    [Parameter(Mandatory)][string] $ArtifactDirectory
)

. "$PSScriptRoot/common.ps1"
$artifact = [IO.Path]::GetFullPath($ArtifactDirectory)
$metadata = Read-Json "$artifact/build-info.json"
if ($metadata.mode -ne $Mode) { throw "Unexpected artifact mode $($metadata.mode)." }
$checksumNames = @()
foreach ($line in Get-Content -LiteralPath "$artifact/SHA256SUMS.txt") {
    if ($line -notmatch '^([a-f0-9]{64})  ([a-zA-Z0-9_.+-]+)$') { throw "Invalid checksum line: $line" }
    $file = $Matches[2]
    $hash = $Matches[1]
    if ((Get-Sha256 "$artifact/$file") -ne $hash) { throw "Invalid SHA256 for $file." }
    $checksumNames += $file
}
$zip = "freerdp-$($metadata.version)-windows-x64-$Mode.zip"
if ($checksumNames -notcontains $zip -or $checksumNames -notcontains 'build-info.json' -or
    $checksumNames -notcontains "buildconfig-$Mode.json") {
    throw 'Missing required checksum entries.'
}

$extracted = Join-Path (Split-Path -Parent $artifact) "$Mode-client"
Expand-Archive -LiteralPath "$artifact/$zip" -DestinationPath $extracted -Force
$report = Join-Path (Split-Path -Parent $artifact) "clean-$Mode.json"
$configuration = Read-Json "$artifact/buildconfig-$Mode.json"
& "$PSScriptRoot/verify.ps1" -Mode $Mode -ExtractedPackage $extracted -ExpectedVersion $configuration.clients['sdl-freerdp'].version -ExpectedCommit $metadata.freerdp.commit -Report $report
$observation = Read-Json $report
foreach ($name in $configuration.clients.Keys) {
    if (-not $observation.clients.Contains($name) -or
        $observation.clients[$name].sha256 -ne $configuration.clients[$name].sha256) {
        throw "$name in the extracted ZIP differs from the build report."
    }
    if ($Mode -eq 'static') {
        $standalone = "$artifact/$name-$($metadata.version)-windows-x64-static.exe"
        if ((Get-Sha256 $standalone) -ne $observation.clients[$name].sha256) {
            throw "$name standalone file does not match the tested ZIP."
        }
    }
}
