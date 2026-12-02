. "$PSScriptRoot/common.ps1"
$toolchain = Initialize-Msvc
$toolchain | ConvertTo-Json
$cacheMaterial = $toolchain | ConvertTo-Json -Compress
$sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($cacheMaterial))).ToLowerInvariant()
if ($env:GITHUB_OUTPUT) { "abi=$sha" >> $env:GITHUB_OUTPUT }
