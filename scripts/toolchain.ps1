. "$PSScriptRoot/common.ps1"

function Get-ToolchainHash($Values) {
    $material = $Values | ConvertTo-Json -Compress
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($material))
    [Convert]::ToHexString($hash).ToLowerInvariant()
}

$toolchain = Initialize-Msvc
$toolchain | ConvertTo-Json
if ($env:GITHUB_OUTPUT) {
    "abi=$(Get-ToolchainHash $toolchain)" >> $env:GITHUB_OUTPUT
    $toolchain.Remove('runnerImage')
    "compatible=$(Get-ToolchainHash $toolchain)" >> $env:GITHUB_OUTPUT
}
