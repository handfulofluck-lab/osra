<#
.SYNOPSIS
Signs the Windows "OSRA Kids" MSI files with the release signing helper on the maintainer's PC (#625).

.DESCRIPTION
Release step only (ADR-0041 D6): CI never signs. The helper lives outside this repository on the release
computer and takes one required parameter, -Path <file>; it obtains the signing credential itself. This script
never reads, prints or stores a credential.

For each MSI: calls the helper with -Path, stops at the first error, then checks with Get-AuthenticodeSignature
that the status is Valid and that the signature carries a time stamp. It prints only the file name and its
SHA-256.

.PARAMETER HelperPath
Path of the signing helper on the release computer (required, no default in the repository).

.PARAMETER MsiPath
One or more MSI files to sign.

.EXAMPLE
./scripts/windows-release/sign-msi.ps1 -HelperPath C:\path\to\Sign-OsraFile.ps1 -MsiPath out\OSRA-Kids-0.1.0-win-x64-unsigned.msi, out\OSRA-Kids-0.1.0-win-arm64-unsigned.msi
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$HelperPath,

    [Parameter(Mandatory = $true, ValueFromRemainingArguments = $true)][string[]]$MsiPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -Path $HelperPath -PathType Leaf)) {
    throw "Signing helper not found: $HelperPath"
}
$helper = (Resolve-Path -Path $HelperPath).Path

$files = @()
foreach ($candidate in @($MsiPath)) {
    if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
    if (-not (Test-Path -Path $candidate -PathType Leaf)) { throw "MSI not found: $candidate" }
    $resolved = (Resolve-Path -Path $candidate).Path
    if ([System.IO.Path]::GetExtension($resolved) -ne '.msi') { throw "Not an MSI file: $resolved" }
    $files += $resolved
}
if ($files.Count -eq 0) {
    throw 'No MSI files were given.'
}

foreach ($file in $files) {
    $global:LASTEXITCODE = 0
    & $helper -Path $file
    if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        throw "Signing helper failed for $file (exit $LASTEXITCODE)"
    }

    $signature = Get-AuthenticodeSignature -FilePath $file
    if ($signature.Status -ne 'Valid') {
        throw "Signature is not valid for $file ($($signature.Status))"
    }
    if ($null -eq $signature.TimeStamperCertificate) {
        throw "Signature has no time stamp for $file"
    }

    $sha256 = (Get-FileHash -Path $file -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output ("{0}  SHA256 {1}" -f (Split-Path -Leaf $file), $sha256)
}
