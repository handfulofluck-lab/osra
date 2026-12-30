<#
.SYNOPSIS
Publishes OSRA.Service + OSRA for a target Windows architecture and builds a per-machine WiX v5 MSI named
"OSRA Kids" (#625, #2078). Unsigned by default; with -SignHelperPath and -Publisher it signs our own
publish files before packaging, then signs the MSI and renames it to drop "-unsigned"
(scripts/windows-release/sign-msi.ps1).

.DESCRIPTION
The MSI is unsigned by design in CI. Signing is a release step on the maintainer's PC (ADR-0041 D6): both
-SignHelperPath (the helper outside this repository) and -Publisher (the name our certificate must carry,
set on the release PC and never stored here) are required together; the publisher value is never a default.
Version defaults to the first three parts of the build carried by the published OSRA.exe, OSRA.Service.exe and
OSRA.Agent.dll (apps/agent-desktop/Directory.Build.props; MSI ProductVersion accepts at most three numeric fields).
The script stops when the three files do not carry the same build (#626, lead 8087955081).

.EXAMPLE
./installer/Build-Msi.ps1 -RuntimeIdentifier win-x64
./installer/Build-Msi.ps1 -RuntimeIdentifier win-x64 -SignHelperPath C:\path\to\Sign-OsraFile.ps1 -Publisher "<publisher>"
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

    [string]$SignHelperPath = '',

    [string]$Publisher = '',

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
$signing = -not [string]::IsNullOrWhiteSpace($SignHelperPath) -or -not [string]::IsNullOrWhiteSpace($Publisher)
if ($signing -and ([string]::IsNullOrWhiteSpace($SignHelperPath) -or [string]::IsNullOrWhiteSpace($Publisher))) {
    throw 'Release signing needs both -SignHelperPath and -Publisher.'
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

if (-not $SkipPublish) {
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
    & $signScript -HelperPath $SignHelperPath -Publisher $Publisher -PublishDir $PublishDir
}

# #624: the removal's own steps lie inside the installer file, not in the folder of the app.
$wayOutDir = Join-Path $artifactsRoot 'way-out'
& $DotnetPath build $wayOutProject -c $Configuration -o $wayOutDir --nologo
if ($LASTEXITCODE -ne 0) {
    throw "dotnet build failed for OSRA.WayOut ($LASTEXITCODE)"
}
$wayOut = Join-Path $wayOutDir 'OSRA.WayOut.CA.dll'
if (-not (Test-Path -Path $wayOut -PathType Leaf)) {
    throw "Missing the removal's own steps: $wayOut"
}
$wayOut = (Resolve-Path -Path $wayOut).Path

$msiName = "OSRA-Kids-$Version-$RuntimeIdentifier-unsigned.msi"
$msiPath = Join-Path $OutputDir $msiName

$extensions = & $WixPath extension list 2>$null
if (-not ($extensions -match 'WixToolset\.Util\.wixext')) {
    & $WixPath extension add WixToolset.Util.wixext/5.0.2
    if ($LASTEXITCODE -ne 0) {
        throw "wix extension add WixToolset.Util.wixext/5.0.2 failed ($LASTEXITCODE)"
    }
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
    & $signScript -HelperPath $SignHelperPath -Publisher $Publisher -MsiPath $msiPath
    $msiPath = Join-Path $OutputDir "OSRA-Kids-$Version-$RuntimeIdentifier.msi"
    if (-not (Test-Path -Path $msiPath -PathType Leaf)) {
        throw "Signed MSI not found: $msiPath"
    }
}

Write-Output $msiPath
