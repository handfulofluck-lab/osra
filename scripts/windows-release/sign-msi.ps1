<#
.SYNOPSIS
Signs the Windows "OSRA Kids" release files with the release signing helper on the maintainer's PC (#625).

.DESCRIPTION
Release step only (ADR-0041 D6): CI never signs. The helper is installed on the release computer, always at the
same place, and obtains the signing credential itself. This script never reads, prints or stores a credential.

Only files that were checked are signed: -Expected names each one with its SHA-256. All of them are compared
before the first is signed, and the helper compares once more. In a publish folder every file counts, also those
of others, because all of them go into the installer: one that is missing, changed or not on the list stops it.

Two kinds of file can be given:
- -PublishDir: the publish folder that is packaged. Every executable and library of ours in it (OSRA.*.exe,
  OSRA.*.dll and the culture folders' OSRA.*.resources.dll) is signed before wix builds the MSI; the three
  required files must be present.
- -MsiPath: one or more MSIs. After each is signed it is renamed to drop "-unsigned", so a signed file never
  carries the unsigned name; an existing destination is refused, never overwritten.

For every signed file: calls the helper with -Path, -Sha256 and -Thumbprint, stops at the first error, then checks with
Get-AuthenticodeSignature that the status is Valid, that the signature carries a time stamp, that the
signer's certificate simple name equals -Publisher exactly (case-sensitive) and that it is the certificate with
-Thumbprint. Both values are set on the release PC and never stored here. It prints only the file name (relative
to the publish folder for payload files), its SHA-256 before and after, and the organisation field (O) of the verified signer certificate's subject.

.PARAMETER Publisher
The publisher name our certificate must carry (required, no default in the repository).

.PARAMETER Thumbprint
The whole thumbprint of our certificate, 40 characters (required, no default in the repository).

.PARAMETER Expected
The SHA-256 of every file, by its name: for an MSI the file name, for a publish folder the path in it with "/".

.PARAMETER PublishDir
Publish folder whose own executables and libraries are signed before packaging.

.PARAMETER MsiPath
One or more MSI files to sign.

.EXAMPLE
./scripts/windows-release/sign-msi.ps1 -Publisher "<publisher>" -Thumbprint "<thumbprint>" -Expected @{ 'OSRA-Kids-0.1.0-win-x64-unsigned.msi' = '<sha256>' } -MsiPath out\OSRA-Kids-0.1.0-win-x64-unsigned.msi
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Publisher,

    [Parameter(Mandatory = $true)][string]$Thumbprint,

    [Parameter(Mandatory = $true)][hashtable]$Expected,

    [string]$PublishDir = '',

    [Parameter(ValueFromRemainingArguments = $true)][string[]]$MsiPath = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Fixed on purpose: nobody can name another program here. The helper itself refuses to run from any other folder.
$helper = 'C:\Program Files\OSRA Signing\Sign-OsraFile.ps1'
if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
    throw "Signing helper not found: $helper"
}

if ([string]::IsNullOrWhiteSpace($Publisher)) {
    throw 'Publisher was not given.'
}
$expectedPublisher = $Publisher.Trim()
if ($Thumbprint -notmatch '^[0-9A-Fa-f]{40}$') {
    throw 'Thumbprint must be the whole one: 40 characters, 0-9 and A-F.'
}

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
    if ($signer.Thumbprint -ne $Thumbprint) {
        throw "Signature is from another certificate for $File"
    }
    # The organisation shown in the release log is the O field of the certificate Windows just verified, never a parameter.
    $subject = [string]$signer.Subject
    $match = [regex]::Match($subject, '(?:^|,\s*)O=(?:"([^"]*)"|([^,]*))')
    if (-not $match.Success) { return '' }
    if ($match.Groups[1].Success) { return $match.Groups[1].Value }
    return $match.Groups[2].Value.Trim()
}

function Get-Sha256 {
    param([string]$File)
    return (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant()
}

$compared = @{}
function Assert-Checked {
    param([string]$File, [string]$Name)

    $sum = [string]$Expected[$Name]
    if ($sum -notmatch '^[0-9A-Fa-f]{64}$') { throw "No expected SHA-256 for $Name. Nothing was signed." }
    if ((Get-Sha256 -File $File) -ne $sum) { throw "Not the file that was checked: $Name. Nothing was signed." }
    $compared[$Name] = $sum.ToLowerInvariant()
}

function Invoke-Sign {
    param([string]$file, [string]$Sha256)

    $global:LASTEXITCODE = 0
    $null = & $helper -Path $file -Sha256 $Sha256 -Thumbprint $Thumbprint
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
    foreach ($item in Get-ChildItem -LiteralPath $rootPath -Recurse -Force) {
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw "A link, not a file or folder of its own: $($item.Name). Nothing was signed." }
        if ($item.PSIsContainer) { continue }
        $relative = $item.FullName.Substring($rootPath.Length + 1).Replace('\', '/')
        Assert-Checked -File $item.FullName -Name $relative
        if ($item.Name -notmatch '^OSRA(\..*)?\.(exe|dll)$') { continue }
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
    Assert-Checked -File $resolved -Name (Split-Path -Leaf $resolved)
    $files += $resolved
}
if ($payloadFiles.Count -eq 0 -and $files.Count -eq 0) {
    throw 'No MSI files were given.'
}
foreach ($name in $Expected.Keys) {
    if (-not $compared.ContainsKey($name)) { throw "On the list, but not there: $name. Nothing was signed." }
}

foreach ($entry in $payloadFiles) {
    $before = $compared[$entry.Name]
    $organisation = Invoke-Sign -File $entry.Path -Sha256 $before
    Write-Output ("{0}  SHA256 before {1}  after {2}  Organisation {3}" -f $entry.Name, $before, (Get-Sha256 -File $entry.Path), $organisation)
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

    $before = $compared[$leaf]
    $organisation = Invoke-Sign -File $file -Sha256 $before

    if ($signed -ne $file) {
        Move-Item -Path $file -Destination $signed
    }
    Write-Output ("{0}  SHA256 before {1}  after {2}  Organisation {3}" -f (Split-Path -Leaf $signed), $before, (Get-Sha256 -File $signed), $organisation)
}
