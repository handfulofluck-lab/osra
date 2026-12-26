<#
.SYNOPSIS
#626 (Ahmed 8089783458 point 2): the real signed-package check. Makes two throw-away code-signing certificates on this
disposable CI machine, trusts them, signs copies of the freshly built MSI with each, makes an unsigned copy and a
one-byte-changed copy, and runs WindowsUpdateSignedPackage626Tests against them.
#>
param(
    [Parameter(Mandatory = $true)][string]$MsiPath,
    [Parameter(Mandatory = $true)][string]$LogDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
# The workflow passes -LogDir and -MsiPath relative to apps/agent-desktop (kept as a regression case, Codex
# 8090292906): everything handed to the rows is resolved to an absolute path here, because dotnet test runs from the
# test's own bin folder (run 51930428568 found the work folder relative to that folder instead).
$MsiPath = [System.IO.Path]::GetFullPath($MsiPath)
$work = [System.IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $LogDir) 'signed-package-check'))
if (Test-Path $work) { Remove-Item -Recurse -Force $work }
New-Item -ItemType Directory -Force -Path $work | Out-Null

$signtool = @(
    Get-ChildItem -Path (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin') -Recurse -Filter 'signtool.exe' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
        Sort-Object FullName
) | Select-Object -Last 1
if ($null -eq $signtool) { throw 'signtool.exe (x64) was not found under Windows Kits\10\bin.' }
Write-Output "SIGNED PACKAGE: using $($signtool.FullName)"

$created = @()
function New-TestSigner {
    param([string]$Name)
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=$Name" -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter (Get-Date).AddDays(3)
    $cer = Join-Path $work "$Name.cer"
    Export-Certificate -Cert $cert -FilePath $cer -Force | Out-Null
    Import-Certificate -FilePath $cer -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
    Import-Certificate -FilePath $cer -CertStoreLocation 'Cert:\LocalMachine\TrustedPublisher' | Out-Null
    $script:created += $cert.Thumbprint
    $secure = ConvertTo-SecureString -String 'osra-test-only' -AsPlainText -Force
    $pfx = Join-Path $work "$Name.pfx"
    Export-PfxCertificate -Cert $cert -FilePath $pfx -Password $secure | Out-Null
    $sha256 = $cert.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256).ToLowerInvariant()
    return [pscustomobject]@{ Name = $Name; Pfx = $pfx; Password = 'osra-test-only'; Sha256 = $sha256 }
}

try {
    $signerA = New-TestSigner -Name 'OSRA Test Signer A'
    $signerB = New-TestSigner -Name 'OSRA Test Signer B'

    $signed = Join-Path $work 'signed.msi'
    $other = Join-Path $work 'other-signed.msi'
    $unsigned = Join-Path $work 'unsigned.msi'
    $tampered = Join-Path $work 'tampered.msi'
    Copy-Item -Path $MsiPath -Destination $unsigned -Force
    Copy-Item -Path $MsiPath -Destination $signed -Force
    Copy-Item -Path $MsiPath -Destination $other -Force

    & $signtool.FullName sign /fd SHA256 /f $signerA.Pfx /p $signerA.Password /q $signed
    if ($LASTEXITCODE -ne 0) { throw "signtool sign with signer A failed ($LASTEXITCODE)" }
    & $signtool.FullName sign /fd SHA256 /f $signerB.Pfx /p $signerB.Password /q $other
    if ($LASTEXITCODE -ne 0) { throw "signtool sign with signer B failed ($LASTEXITCODE)" }

    # One byte changed in the middle of the signed file: the signature no longer matches; the size stays the same.
    Copy-Item -Path $signed -Destination $tampered -Force
    $bytes = [System.IO.File]::ReadAllBytes($tampered)
    $index = [int]($bytes.Length / 2)
    $bytes[$index] = [byte]($bytes[$index] -bxor 0xFF)
    [System.IO.File]::WriteAllBytes($tampered, $bytes)

    $signedCheck = Get-AuthenticodeSignature -FilePath $signed
    if ($signedCheck.Status -ne 'Valid') { throw "the signed copy is not valid: $($signedCheck.Status) $($signedCheck.StatusMessage)" }

    $name = Split-Path -Leaf $MsiPath
    if ($name -notmatch '^OSRA-Kids-([0-9]+\.[0-9]+\.[0-9]+)-') { throw "Unexpected MSI name '$name'." }
    $version = $Matches[1]
    $build = [int](($version -split '\.')[2])
    Write-Output "SIGNED PACKAGE: MSI $name, version $version, build $build; signer A $($signerA.Sha256); signer B $($signerB.Sha256)"

    # Every path the rows read is absolute and an existing file before the test process starts (Codex 8090292906).
    foreach ($rowPath in $signed, $other, $unsigned, $tampered) {
        if (-not [System.IO.Path]::IsPathRooted($rowPath)) { throw "signed-package path is not absolute: $rowPath" }
        if (-not (Test-Path -LiteralPath $rowPath -PathType Leaf)) { throw "signed-package file is missing: $rowPath" }
    }
    $env:OSRA_REQUIRE_SIGNED_PACKAGE = '1'
    $env:OSRA_TEST_MSI_SIGNED = $signed
    $env:OSRA_TEST_MSI_OTHER_SIGNED = $other
    $env:OSRA_TEST_MSI_UNSIGNED = $unsigned
    $env:OSRA_TEST_MSI_TAMPERED = $tampered
    $env:OSRA_TEST_SIGNER_A = $signerA.Sha256
    $env:OSRA_TEST_SIGNER_B = $signerB.Sha256
    $env:OSRA_TEST_VERSION = $version
    $env:OSRA_TEST_BUILD = "$build"

    & dotnet test tests/FamilyShield.Agent.Tests -c Release --nologo --filter 'FullyQualifiedName~WindowsUpdateSignedPackage626Tests'
    if ($LASTEXITCODE -ne 0) { throw "the signed-package rows failed ($LASTEXITCODE)" }
    Write-Output 'SIGNED PACKAGE: rows passed (right signer accepted; other trusted signer, unsigned and one-byte-changed refused)'
}
finally {
    foreach ($thumb in $created) {
        foreach ($store in 'Cert:\LocalMachine\My', 'Cert:\LocalMachine\Root', 'Cert:\LocalMachine\TrustedPublisher') {
            try {
                Get-ChildItem -Path $store | Where-Object { $_.Thumbprint -eq $thumb } | Remove-Item -Force -ErrorAction SilentlyContinue
            } catch { }
        }
    }
}
