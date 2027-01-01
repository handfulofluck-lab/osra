<#
.SYNOPSIS
Publishes OSRA.Service + OSRA for a target Windows architecture and builds a per-machine WiX v5 MSI named
"OSRA Kids" (#625, #2078). Unsigned by default; with -ReleaseFolder, -ListSha256,
-Publisher and -Thumbprint it signs our own publish files before packaging, then signs the MSI and renames it to drop "-unsigned"
(scripts/windows-release/sign-msi.ps1).

.DESCRIPTION
The MSI is unsigned by design in CI. Signing is a release step on the maintainer's PC (ADR-0041 D6). It takes
the folder that the workflow "Windows release files" made and never builds or downloads anything itself. -ListSha256
is the checksum of its list, typed from the log of that run. This folder of the repository has to be at the commit
in the list, without a change. Every attempt works on a fresh copy, and all files are compared before the first
signature and once more right before packaging. -Publisher is the name that our
certificate must carry and -Thumbprint its whole thumbprint; both are set on the release PC and never stored here.
Version defaults to the first three parts of the build carried by the published OSRA.exe, OSRA.Service.exe and
OSRA.Agent.dll (apps/agent-desktop/Directory.Build.props; MSI ProductVersion accepts at most three numeric fields).
The script stops when the three files do not carry the same build (#626, lead 8087955081).

.EXAMPLE
./installer/Build-Msi.ps1 -RuntimeIdentifier win-x64
./installer/Build-Msi.ps1 -RuntimeIdentifier win-x64 -ReleaseFolder C:\path\to\release-files -ListSha256 "<from the run's log>" -Publisher "<publisher>" -Thumbprint "<thumbprint>"
#>
[CmdletBinding()]
param(
    [ValidateSet('win-x64', 'win-arm64')]
    [string]$RuntimeIdentifier = 'win-x64',

    [string]$Configuration = 'Release',

    [string]$Version = '',

    [string]$PublishDir = '',

    [string]$OutputDir = '',

    [string]$WixPath = 'wix',

    [string]$DotnetPath = 'dotnet',

    [string]$Publisher = '',

    [string]$Thumbprint = '',

    [string]$ReleaseFolder = '',

    [string]$ListSha256 = '',

    [switch]$SkipPublish
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$agentDesktopRoot = Split-Path -Parent $PSScriptRoot
$installerDir = $PSScriptRoot
$serviceProject = Join-Path $agentDesktopRoot 'src/OSRA.Service/OSRA.Service.csproj'
$trayProject = Join-Path $agentDesktopRoot 'src/OSRA/OSRA.csproj'
$wxsPath = Join-Path $installerDir 'OSRA.wxs'
$wayOutProject = Join-Path $installerDir 'WayOut/OSRA.WayOut.csproj'
$signScript = (Resolve-Path -Path (Join-Path $agentDesktopRoot '..\..\scripts\windows-release\sign-msi.ps1')).Path
$given = @($Publisher, $Thumbprint, $ReleaseFolder, $ListSha256 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$signing = $given.Count -gt 0
if ($signing -and ($given.Count -ne 4 -or $SkipPublish -or $PublishDir -or $Version)) {
    throw 'Release signing needs -ReleaseFolder, -ListSha256, -Publisher and -Thumbprint, and takes the files and the version from that folder.'
}

$arch = if ($RuntimeIdentifier -eq 'win-arm64') { 'arm64' } else { 'x64' }
$artifactsRoot = Join-Path $agentDesktopRoot 'artifacts'
if ([string]::IsNullOrWhiteSpace($PublishDir)) {
    $PublishDir = Join-Path $artifactsRoot "publish-$RuntimeIdentifier"
}
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $artifactsRoot 'msi'
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

$extensions = & $WixPath extension list 2>$null
if (-not ($extensions -match 'WixToolset\.Util\.wixext')) {
    if ($signing) { throw 'The WiX extension WixToolset.Util.wixext/5.0.2 is not installed, and nothing is downloaded while signing. Nothing was signed.' }
    & $WixPath extension add WixToolset.Util.wixext/5.0.2
    if ($LASTEXITCODE -ne 0) {
        throw "wix extension add WixToolset.Util.wixext/5.0.2 failed ($LASTEXITCODE)"
    }
}

# The installer's own text, and these scripts, belong to the same commit as the files.
function Assert-Commit {
    $head = & git -C $agentDesktopRoot rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $head -cne $about['commit']) { throw "This folder is not at the commit of the files: $($about['commit'])" }
    $changes = @(& git -C $agentDesktopRoot status --porcelain)
    if ($LASTEXITCODE -ne 0 -or $changes.Count) { throw "This folder has changes: $($changes -join ', ')" }
}
function Assert-Files([string]$Root) {
    $seen = @{}
    foreach ($item in Get-ChildItem -LiteralPath $Root -Recurse -Force) {
        $name = $item.FullName.Substring($Root.Length + 1).Replace('\', '/')
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw "A link, not a file or folder of its own: $name" }
        if ($item.PSIsContainer -or $name -eq 'files.sha256') { continue }
        if ((Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash -ne $expected[$name]) { throw "Not the file on the list: $name" }
        $seen[$name] = $true
    }
    foreach ($name in $expected.Keys) { if (-not $seen.ContainsKey($name)) { throw "On the list, but not there: $name" } }
}

$expected = @{}; $about = @{}
if ($signing) {
    $ReleaseFolder = (Resolve-Path -LiteralPath $ReleaseFolder).Path.TrimEnd('\')
    $list = Join-Path $ReleaseFolder 'files.sha256'
    if ((Get-FileHash -LiteralPath $list -Algorithm SHA256).Hash -ne $ListSha256) { throw 'files.sha256 is not the list from the log of the run. Nothing was signed.' }
    foreach ($line in [System.IO.File]::ReadAllLines($list)) {
        if ($line -match '^# (commit|version|runtime|run) (\S+)$') { $about[$Matches[1]] = $Matches[2] }
        elseif ($line -match '^([0-9a-f]{64})  (\S.*)$' -and -not $expected.ContainsKey($Matches[2])) { $expected[$Matches[2]] = $Matches[1] }
        else { throw "files.sha256 has a line that does not belong there: $line" }
    }
    if ($about.Count -ne 4 -or $about['runtime'] -ne $RuntimeIdentifier) { throw "files.sha256 is not for $RuntimeIdentifier. Nothing was signed." }
    Assert-Commit
    # Only what was reviewed and joined. This question to GitHub is the only connection that signing a package needs here.
    & git -C $agentDesktopRoot fetch --quiet origin refs/heads/main
    if ($LASTEXITCODE -ne 0) { throw 'main could not be fetched. Nothing was signed.' }
    & git -C $agentDesktopRoot merge-base --is-ancestor $about['commit'] FETCH_HEAD
    if ($LASTEXITCODE -ne 0) { throw "The commit of the files is not in main: $($about['commit']). Nothing was signed." }
    Assert-Files $ReleaseFolder
    # A failed attempt leaves files that are signed already. The next one starts from the checked ones again.
    $work = Join-Path $artifactsRoot "signing-$([Guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $work
    Copy-Item -Path (Join-Path $ReleaseFolder '*') -Destination $work -Recurse -Force
    Assert-Files $work
    $PublishDir = Join-Path $work 'publish'
}

if (-not $SkipPublish -and -not $signing) {
    if (Test-Path $PublishDir) {
        Remove-Item -Recurse -Force $PublishDir
    }
    New-Item -ItemType Directory -Force -Path $PublishDir | Out-Null

    $commonArgs = @('-c', $Configuration, '-r', $RuntimeIdentifier, '--self-contained', 'true', '-o', $PublishDir, '--nologo')

    & $DotnetPath publish $serviceProject @commonArgs
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet publish failed for OSRA.Service ($LASTEXITCODE)"
    }

    & $DotnetPath publish $trayProject @commonArgs
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet publish failed for OSRA ($LASTEXITCODE)"
    }
}

foreach ($required in @('OSRA.Service.exe', 'OSRA.exe', 'OSRA.Agent.dll')) {
    $candidate = Join-Path $PublishDir $required
    if (-not (Test-Path -Path $candidate -PathType Leaf)) {
        throw "Missing required publish payload: $candidate"
    }
}

# #626 (lead 8087955081): the updater compares the builds of the running service and, on disk, OSRA.exe and
# OSRA.Service.exe (their FileVersion; OSRA.Agent.dll carries the same AssemblyVersion from Directory.Build.props).
# Stop when the three published files do not carry the same build; take the default -Version from them.
function Get-PayloadVersion {
    param([string]$Name, [string]$Raw)
    try { return [version]$Raw } catch { throw "$Name does not carry a readable version ('$Raw') in $PublishDir" }
}
$agentVersion = Get-PayloadVersion -Name 'OSRA.Agent.dll' -Raw ([System.Reflection.AssemblyName]::GetAssemblyName((Join-Path $PublishDir 'OSRA.Agent.dll')).Version.ToString())
$trayVersion = Get-PayloadVersion -Name 'OSRA.exe' -Raw ([System.Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $PublishDir 'OSRA.exe')).FileVersion)
$serviceVersion = Get-PayloadVersion -Name 'OSRA.Service.exe' -Raw ([System.Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $PublishDir 'OSRA.Service.exe')).FileVersion)
if ($agentVersion -ne $trayVersion -or $agentVersion -ne $serviceVersion) {
    throw "The three published files do not carry the same build: OSRA.Agent.dll $agentVersion, OSRA.exe $trayVersion, OSRA.Service.exe $serviceVersion (Directory.Build.props). Not packaging."
}
Write-Host "Published programs carry build $agentVersion (OSRA.exe, OSRA.Service.exe, OSRA.Agent.dll)"
if ($signing -and $agentVersion -ne [version]$about['version']) { throw "files.sha256 says $($about['version']), the files say $agentVersion. Nothing was signed." }
if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = "$($agentVersion.Major).$($agentVersion.Minor).$($agentVersion.Build)"
}

# #2210: the package brings its own .NET, so Windows Update does not repair it on the family's computer. The SDK that
# builds decides which one goes in. An older one than the packages in the project files stops the build here.
$minimumRuntime = [version]'10.0.16'
foreach ($name in @('OSRA.Service', 'OSRA')) {
    $settings = Get-Content -Path (Join-Path $PublishDir "$name.runtimeconfig.json") -Raw | ConvertFrom-Json
    $included = @()
    if ($settings.runtimeOptions.PSObject.Properties['includedFrameworks']) {
        $included = @($settings.runtimeOptions.includedFrameworks)
    }
    if ($included.Count -eq 0) {
        throw "$name does not bring its own .NET. The family's computer may not have one."
    }
    foreach ($framework in $included) {
        $runtime = [version]$framework.version
        if ($runtime.Major -ne $minimumRuntime.Major -or $runtime -lt $minimumRuntime) {
            throw "$name brings $($framework.name) $runtime. This build needs $minimumRuntime or a later $($minimumRuntime.Major).x."
        }
        Write-Host "$name brings $($framework.name) $runtime"
    }
}

# WiX v5 resolves the harvested Files glob against the publish directory; an absolute path with
# backslashes avoids a mixed-separator or relative-path glob silently matching nothing (#625).
$PublishDir = (Resolve-Path -Path $PublishDir).Path
$OutputDir = (Resolve-Path -Path $OutputDir).Path

if ($signing) {
    $ours = @{}
    foreach ($name in $expected.Keys) { if ($name.StartsWith('publish/')) { $ours[$name.Substring(8)] = $expected[$name] } }
    foreach ($line in & $signScript -Publisher $Publisher -Thumbprint $Thumbprint -Expected $ours -PublishDir $PublishDir) {
        Write-Output $line
        if ($line -notmatch '^(\S+)  SHA256 before [0-9a-f]{64}  after ([0-9a-f]{64})  ') { throw "The signing script said something else: $line" }
        $expected["publish/$($Matches[1])"] = $Matches[2]
    }
}

# #624: the removal's own steps lie inside the installer file, not in the folder of the app.
$wayOutDir = if ($signing) { Join-Path $work 'way-out' } else { Join-Path $artifactsRoot 'way-out' }
if (-not $signing) {
    & $DotnetPath build $wayOutProject -c $Configuration -o $wayOutDir --nologo
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet build failed for OSRA.WayOut ($LASTEXITCODE)"
    }
}
$wayOut = Join-Path $wayOutDir 'OSRA.WayOut.CA.dll'
if (-not (Test-Path -Path $wayOut -PathType Leaf)) {
    throw "Missing the removal's own steps: $wayOut"
}
$wayOut = (Resolve-Path -Path $wayOut).Path

$msiName = "OSRA-Kids-$Version-$RuntimeIdentifier-unsigned.msi"
$msiPath = Join-Path $OutputDir $msiName

if ($signing) {
    Assert-Commit
    Assert-Files $work
}

& $WixPath build $wxsPath `
    -ext WixToolset.Util.wixext `
    -arch $arch `
    -d "PublishDir=$PublishDir" `
    -d "ProductVersion=$Version" `
    -d "WayOut=$wayOut" `
    -o $msiPath

if ($LASTEXITCODE -ne 0 -or -not (Test-Path -Path $msiPath -PathType Leaf)) {
    throw "wix build failed for $msiPath ($LASTEXITCODE)"
}

if ($signing) {
    # Nobody can know this checksum beforehand: the installer was made one step ago, from the signed files.
    $made = @{ $msiName = (Get-FileHash -LiteralPath $msiPath -Algorithm SHA256).Hash }
    & $signScript -Publisher $Publisher -Thumbprint $Thumbprint -Expected $made -MsiPath $msiPath
    $msiPath = Join-Path $OutputDir "OSRA-Kids-$Version-$RuntimeIdentifier.msi"
    if (-not (Test-Path -Path $msiPath -PathType Leaf)) {
        throw "Signed MSI not found: $msiPath"
    }
    Remove-Item -LiteralPath $work -Recurse -Force
}

Write-Output $msiPath
