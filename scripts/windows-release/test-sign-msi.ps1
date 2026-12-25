<#
.SYNOPSIS
Tests scripts/windows-release/sign-msi.ps1 with made-up signing helpers and a stubbed signature reader (#625).
Covers: success (two files, name + SHA-256 printed), a helper that fails (stops, no success line), a file that
stays unsigned, and a valid signature without a time stamp. No credentials, certificates or network are used.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$signScript = Join-Path $PSScriptRoot 'sign-msi.ps1'
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("osra-sign-test-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null

$global:sigMode = 'valid'

function Get-AuthenticodeSignature {
    param([string]$FilePath)
    switch ($global:sigMode) {
        'valid' { return [pscustomobject]@{ Status = 'Valid'; TimeStamperCertificate = [pscustomobject]@{ Subject = 'test-tsa' } } }
        'nostamp' { return [pscustomobject]@{ Status = 'Valid'; TimeStamperCertificate = $null } }
        default { return [pscustomobject]@{ Status = 'NotSigned'; TimeStamperCertificate = $null } }
    }
}

function Assert-True {
    param([string]$What, [bool]$Condition)
    if (-not $Condition) { throw "FAILED: $What" }
    Write-Output "PASS: $What"
}

try {
    $goodHelper = Join-Path $tmp 'good-helper.ps1'
    Set-Content -Path $goodHelper -Value @'
param([Parameter(Mandatory = $true)][string]$Path)
exit 0
'@ -Encoding utf8
    $badHelper = Join-Path $tmp 'bad-helper.ps1'
    Set-Content -Path $badHelper -Value @'
param([Parameter(Mandatory = $true)][string]$Path)
exit 5
'@ -Encoding utf8
    $msiOne = Join-Path $tmp 'OSRA-Kids-0.1.0-win-x64-unsigned.msi'
    $msiTwo = Join-Path $tmp 'OSRA-Kids-0.1.0-win-arm64-unsigned.msi'
    [System.IO.File]::WriteAllText($msiOne, 'fake x64 msi')
    [System.IO.File]::WriteAllText($msiTwo, 'fake arm64 msi')
    $hashOne = (Get-FileHash -Path $msiOne -Algorithm SHA256).Hash.ToLowerInvariant()
    $hashTwo = (Get-FileHash -Path $msiTwo -Algorithm SHA256).Hash.ToLowerInvariant()

    # 1. success: both files printed as name + SHA-256, no path or credential text
    $global:sigMode = 'valid'
    $lines = @(& $signScript -HelperPath $goodHelper -MsiPath $msiOne, $msiTwo)
    Assert-True 'success prints one line per file' ($lines.Count -eq 2)
    Assert-True 'success prints x64 name and SHA-256' ($lines[0] -eq "OSRA-Kids-0.1.0-win-x64-unsigned.msi  SHA256 $hashOne")
    Assert-True 'success prints arm64 name and SHA-256' ($lines[1] -eq "OSRA-Kids-0.1.0-win-arm64-unsigned.msi  SHA256 $hashTwo")

    # 2. helper fails: stops at the first error and prints no success line
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $signScript -HelperPath $badHelper -MsiPath $msiOne, $msiTwo)
    } catch {
        $threw = $true
        Assert-True 'helper failure message names the helper failure' ($_.Exception.Message -match 'Signing helper failed')
    }
    Assert-True 'a failing helper throws' $threw
    Assert-True 'a failing helper prints no file line' ($lines.Count -eq 0)

    # 3. file stays unsigned: valid helper, NotSigned result -> throws, no line
    $global:sigMode = 'unsigned'
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $signScript -HelperPath $goodHelper -MsiPath $msiOne)
    } catch {
        $threw = $true
        Assert-True 'unsigned message says the signature is not valid' ($_.Exception.Message -match 'Signature is not valid')
    }
    Assert-True 'an unsigned file throws' $threw
    Assert-True 'an unsigned file prints no file line' ($lines.Count -eq 0)

    # 4. valid signature without a time stamp -> throws
    $global:sigMode = 'nostamp'
    $threw = $false
    try {
        & $signScript -HelperPath $goodHelper -MsiPath $msiOne | Out-Null
    } catch {
        $threw = $true
        Assert-True 'missing time stamp message names the time stamp' ($_.Exception.Message -match 'no time stamp')
    }
    Assert-True 'a signature without a time stamp throws' $threw

    # 5. missing helper path is refused
    $threw = $false
    try {
        & $signScript -HelperPath (Join-Path $tmp 'no-such-helper.ps1') -MsiPath $msiOne | Out-Null
    } catch {
        $threw = $true
        Assert-True 'missing helper message names the helper' ($_.Exception.Message -match 'Signing helper not found')
    }
    Assert-True 'a missing helper throws' $threw

    Write-Output 'sign-msi tests finished.'
} finally {
    Remove-Item -Recurse -Force -Path $tmp -ErrorAction SilentlyContinue
}
