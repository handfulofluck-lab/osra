<#
.SYNOPSIS
Signs the Windows "OSRA Kids" release files with the release signing helper on the maintainer's PC (#625).

.DESCRIPTION
Release step only (ADR-0041 D6): CI never signs. The helper lives outside this repository on the release
computer and takes one required parameter, -Path <file>; it obtains the signing credential itself. This script
never reads, prints or stores a credential.

Two kinds of file can be given:
- -PublishDir: the publish folder that is packaged. Every executable and library of ours in it (OSRA.*.exe,
  OSRA.*.dll and the culture folders' OSRA.*.resources.dll) is signed before wix builds the MSI; the three
  required files must be present.
- -MsiPath: one or more MSIs. After each is signed it is renamed to drop "-unsigned", so a signed file never
  carries the unsigned name; an existing destination is refused, never overwritten.

For every signed file: calls the helper with -Path, stops at the first error, then checks with
Get-AuthenticodeSignature that the status is Valid, that the signature carries a time stamp, and that the
signer's certificate simple name equals -Publisher exactly (case-sensitive). The publisher's value is set on
the release PC and never stored here. It prints only the file name (relative to the publish folder for payload
files), its SHA-256 and the organisation field (O) of the verified signer certificate's subject.

.PARAMETER HelperPath
Path of the signing helper on the release computer (required, no default in the repository).

.PARAMETER Publisher
The publisher name our certificate must carry (required, no default in the repository).

.PARAMETER PublishDir
Publish folder whose own executables and libraries are signed before packaging.

.PARAMETER MsiPath
One or more MSI files to sign.

.EXAMPLE
./scripts/windows-release/sign-msi.ps1 -HelperPath C:\path\to\Sign-OsraFile.ps1 -Publisher "<publisher>" -PublishDir out\publish-win-x64
./scripts/windows-release/sign-msi.ps1 -HelperPath C:\path\to\Sign-OsraFile.ps1 -Publisher "<publisher>" -MsiPath out\OSRA-Kids-0.1.0-win-x64-unsigned.msi, out\OSRA-Kids-0.1.0-win-arm64-unsigned.msi
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$HelperPath,

    [Parameter(Mandatory = $true)][string]$Publisher,

    [string]$PublishDir = '',

    [Parameter(ValueFromRemainingArguments = $true)][string[]]$MsiPath = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -Path $HelperPath -PathType Leaf)) {
    throw "Signing helper not found: $HelperPath"
}
$helper = (Resolve-Path -Path $HelperPath).Path

if ([string]::IsNullOrWhiteSpace($Publisher)) {
    throw 'Publisher was not given.'
}
$expectedPublisher = $Publisher.Trim()

function Confirm-Signed {
    param([string]$File)

    $signature = Get-AuthenticodeSignature -FilePath $File
    if ($signature.Status -ne 'Valid') {
        throw "Signature is not valid for $File ($($signature.Status))"
    }
    if ($null -eq $signature.TimeStamperCertificate) {
        throw "Signature has no time stamp for $File"
    }
    $signer = $signature.SignerCertificate
    if ($null -eq $signer) {
        throw "Signature has no signer certificate for $File"
    }
    $actual = $signer.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    if ($actual -cne $expectedPublisher) {
        throw "Signature publisher is not ours for $File (found '$actual')"
    }
    # The organisation shown in the release log is the O field of the certificate Windows just verified, never a parameter.
    $subject = [string]$signer.Subject
    $match = [regex]::Match($subject, '(?:^|,\s*)O=(?:"([^"]*)"|([^,]*))')
    if (-not $match.Success) { return '' }
    if ($match.Groups[1].Success) { return $match.Groups[1].Value }
    return $match.Groups[2].Value.Trim()
}

function Invoke-Sign {
    param([string]$file)

    $global:LASTEXITCODE = 0
    $null = & $helper -Path $file
    if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        throw "Signing helper failed for $file (exit $LASTEXITCODE)"
    }
    return (Confirm-Signed -File $file)
}

function Get-PayloadFiles {
    param([string]$Root)

    $required = @('OSRA.Service.exe', 'OSRA.exe', 'OSRA.Agent.dll')
    foreach ($name in $required) {
        $candidate = Join-Path $Root $name
        if (-not (Test-Path -Path $candidate -PathType Leaf)) {
            throw "Missing required publish file: $candidate"
        }
    }

    $rootPath = (Resolve-Path -Path $Root).Path.TrimEnd('\', '/')
    $owned = @()
    foreach ($item in Get-ChildItem -Path $rootPath -Recurse -File) {
        if ($item.Name -notmatch '^OSRA(\..*)?\.(exe|dll)$') { continue }
        $relative = $item.FullName.Substring($rootPath.Length + 1).Replace('\', '/')
        $owned += [pscustomobject]@{ Path = $item.FullName; Name = $relative }
    }
    return @($owned | Sort-Object Name)
}

$payloadFiles = @()
if (-not [string]::IsNullOrWhiteSpace($PublishDir)) {
    if (-not (Test-Path -Path $PublishDir -PathType Container)) { throw "Publish folder not found: $PublishDir" }
    $payloadFiles = Get-PayloadFiles -Root $PublishDir
}

$files = @()
foreach ($candidate in @($MsiPath)) {
    if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
    if (-not (Test-Path -Path $candidate -PathType Leaf)) { throw "MSI not found: $candidate" }
    $resolved = (Resolve-Path -Path $candidate).Path
    if ([System.IO.Path]::GetExtension($resolved) -ne '.msi') { throw "Not an MSI file: $resolved" }
    $files += $resolved
}
if ($payloadFiles.Count -eq 0 -and $files.Count -eq 0) {
    throw 'No MSI files were given.'
}

foreach ($entry in $payloadFiles) {
    $organisation = Invoke-Sign -File $entry.Path
    $sha256 = (Get-FileHash -Path $entry.Path -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output ("{0}  SHA256 {1}  Organisation {2}" -f $entry.Name, $sha256, $organisation)
}

foreach ($file in $files) {
    $signed = $file
    $leaf = Split-Path -Leaf $file
    if ($leaf -match '-unsigned\.msi$') {
        $signed = Join-Path (Split-Path -Parent $file) ($leaf -replace '-unsigned\.msi$', '.msi')
        if (Test-Path -Path $signed) {
            throw "Signed MSI already exists: $signed"
        }
    }

    $organisation = Invoke-Sign -File $file

    if ($signed -ne $file) {
        Move-Item -Path $file -Destination $signed
    }
    $sha256 = (Get-FileHash -Path $signed -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output ("{0}  SHA256 {1}  Organisation {2}" -f (Split-Path -Leaf $signed), $sha256, $organisation)
}
