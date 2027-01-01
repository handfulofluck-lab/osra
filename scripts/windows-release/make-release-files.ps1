<#
.SYNOPSIS
Makes the folder that the release computer signs (#625): our programs, the removal's own steps, and the list of them.

.DESCRIPTION
Runs on GitHub (.github/workflows/windows-release-files.yml), with no secret. files.sha256 has four lines that start
with "#" (commit, version, runtime, run) and then one for every file: "<sha256>  <path in the folder, with />".
Whoever could exchange the files could exchange the list as well, so its own SHA-256 is printed here, and the
person who signs compares it by hand (Build-Msi.ps1 -ListSha256).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateSet('win-x64', 'win-arm64')][string]$RuntimeIdentifier,
    [Parameter(Mandatory = $true)][string]$OutputDir,
    [Parameter(Mandatory = $true)][string]$Commit,
    [Parameter(Mandatory = $true)][string]$Run,
    [string]$DotnetPath = 'dotnet'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Commit -notmatch '^[0-9a-f]{40}$') { throw "Not a whole commit: $Commit" }
if (Test-Path -LiteralPath $OutputDir) { throw "There already, and it has to be new: $OutputDir" }
$app = Join-Path $PSScriptRoot '..\..\apps\agent-desktop'
$root = (New-Item -ItemType Directory -Path $OutputDir).FullName
$publish = Join-Path $root 'publish'
foreach ($project in 'OSRA.Service', 'OSRA') {
    & $DotnetPath publish (Join-Path $app "src/$project/$project.csproj") -c Release -r $RuntimeIdentifier --self-contained true -o $publish --nologo | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed for $project ($LASTEXITCODE)" }
}
$built = Join-Path ([System.IO.Path]::GetTempPath()) "osra-way-out-$([Guid]::NewGuid().ToString('N'))"
& $DotnetPath build (Join-Path $app 'installer/WayOut/OSRA.WayOut.csproj') -c Release -o $built --nologo | Out-Host
if ($LASTEXITCODE -ne 0) { throw "dotnet build failed for OSRA.WayOut ($LASTEXITCODE)" }
$null = New-Item -ItemType Directory -Path (Join-Path $root 'way-out')
Copy-Item -LiteralPath (Join-Path $built 'OSRA.WayOut.CA.dll') -Destination (Join-Path $root 'way-out')
Remove-Item -LiteralPath $built -Recurse -Force

$version = [System.Reflection.AssemblyName]::GetAssemblyName((Join-Path $publish 'OSRA.Agent.dll')).Version
$lines = @("# commit $Commit", "# version $version", "# runtime $RuntimeIdentifier", "# run $Run")
$lines += @(Get-ChildItem -LiteralPath $root -Recurse -File -Force | ForEach-Object {
    "$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant())  $($_.FullName.Substring($root.Length + 1).Replace('\', '/'))"
} | Sort-Object { $_.Substring(66) })
$list = Join-Path $root 'files.sha256'
[System.IO.File]::WriteAllLines($list, [string[]]$lines)
Write-Output "$RuntimeIdentifier $version, $($lines.Count - 4) files, SHA-256 of files.sha256: $((Get-FileHash -LiteralPath $list -Algorithm SHA256).Hash.ToLowerInvariant())"
