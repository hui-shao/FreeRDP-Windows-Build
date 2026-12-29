[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Destination,
    [ValidatePattern('^(?:[0-9a-f]{40})?$')][string] $Commit,
    [ValidatePattern('^(?:[0-9]+\.[0-9]+\.[0-9]+)?$')][string] $Tag,
    [ValidatePattern('^(?:[0-9a-f]{40})?$')][string] $TagObject
)

. "$PSScriptRoot/common.ps1"
$repository = (Read-Json "$RepositoryRoot/config/versions.json").freerdp.repository
if (-not $Commit) {
    $source = Resolve-UpstreamSource $Tag
    $Commit = $source.commit
    $Tag = $source.tag
    $TagObject = $source.tag_object
}
if (([bool]$Tag) -ne ([bool]$TagObject)) { throw 'A release requires both its tag and annotated tag object.' }

if (-not (Test-Path -LiteralPath "$Destination/.git")) {
    Invoke-Checked git @('init', '--quiet', '--object-format=sha1', $Destination)
    Invoke-Checked git @('-C', $Destination, 'remote', 'add', 'origin', $repository)
}
$origin = & git -C $Destination remote get-url origin
if ($LASTEXITCODE -ne 0 -or $origin -cne $repository) { throw 'Unexpected FreeRDP Git origin.' }
# Keep patched source paths in the exact form recorded by upstream Git.
Invoke-Checked git @('-C', $Destination, 'config', '--local', 'core.autocrlf', 'false')
Invoke-Checked git @('-C', $Destination, 'config', '--local', 'core.eol', 'lf')

if ($Tag) {
    Invoke-Checked git @('-C', $Destination, 'fetch', '--no-recurse-submodules', '--depth=1', 'origin', "refs/tags/${Tag}:refs/tags/${Tag}")
    $actualTagObject = & git -C $Destination rev-parse "refs/tags/$Tag"
    $tagType = & git -C $Destination cat-file -t "refs/tags/$Tag"
    $actualCommit = & git -C $Destination rev-parse "refs/tags/$Tag^{commit}"
    if ($actualTagObject -ne $TagObject -or $tagType -ne 'tag' -or $actualCommit -ne $Commit) {
        throw "FreeRDP tag $Tag does not match the planned tag object and commit."
    }
} else {
    # The workflow additionally checks ancestry on the upstream development branch.
    Invoke-Checked git @('-C', $Destination, 'fetch', '--no-tags', '--no-recurse-submodules', '--depth=1', 'origin', $Commit)
}
Invoke-Checked git @('-C', $Destination, 'checkout', '--quiet', '--detach', $Commit)
Assert-CleanSource $Destination $Commit
