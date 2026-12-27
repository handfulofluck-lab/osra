<#
.SYNOPSIS
Tests scripts/windows-release/sign-msi.ps1 with made-up signing helpers and a stubbed signature reader (#625).
Covers: success (two MSIs, each renamed to drop "-unsigned", name + SHA-256 + the certificate's organisation
printed), a helper that fails
(stops, no success line, no rename), a file that stays unsigned, a valid signature without a time stamp, a
valid signature from another publisher, a publisher that differs only in letter case (refused), a signature
without a signer certificate, a missing helper, a missing
publisher, an existing signed target (refused, never overwritten), payload signing before packaging (our own
executables, libraries and culture resource libraries only; third-party files left alone), a publish folder
missing a required file, and payload plus MSI in one call. No credentials, certificates or network are used.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$signScript = Join-Path $PSScriptRoot 'sign-msi.ps1'
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("osra-sign-test-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null

$publisher = 'OSRA Test Publisher'
# Fictitious values only: the publisher given by the operator and the organisation read from the certificate.
$global:certOrg = 'Example Organisation Ltd'
$global:sigMode = 'valid'
$global:certName = $publisher

function Get-AuthenticodeSignature {
    param([string]$FilePath)
    $cert = $null
    if ($global:sigMode -ne 'unsigned' -and $global:sigMode -ne 'nocert') {
        $cert = [pscustomobject]@{ Subject = "CN=$($global:certName), O=$($global:certOrg), C=AE" }
        $cert | Add-Member -MemberType ScriptMethod -Name GetNameInfo -Value { param($nameType, $forIssuer) return $global:certName }
    }
    switch ($global:sigMode) {
        'nostamp' { return [pscustomobject]@{ Status = 'Valid'; TimeStamperCertificate = $null; SignerCertificate = $cert } }
        'unsigned' { return [pscustomobject]@{ Status = 'NotSigned'; TimeStamperCertificate = $null; SignerCertificate = $null } }
        default { return [pscustomobject]@{ Status = 'Valid'; TimeStamperCertificate = [pscustomobject]@{ Subject = 'test-tsa' }; SignerCertificate = $cert } }
    }
}

function Assert-True {
    param([string]$What, [bool]$Condition)
    if (-not $Condition) { throw "FAILED: $What" }
    Write-Output "PASS: $What"
}

function Get-HashOf {
    param([string]$Path)
    return (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

try {
    $goodHelper = Join-Path $tmp 'good-helper.ps1'
    Set-Content -Path $goodHelper -Value @'
param([Parameter(Mandatory = $true)][string]$Path)
Add-Content -Path (Join-Path $PSScriptRoot 'calls.log') -Value $Path
exit 0
'@ -Encoding utf8
    $badHelper = Join-Path $tmp 'bad-helper.ps1'
    Set-Content -Path $badHelper -Value @'
param([Parameter(Mandatory = $true)][string]$Path)
exit 5
'@ -Encoding utf8
    $callsLog = Join-Path $tmp 'calls.log'

    $msiOne = Join-Path $tmp 'OSRA-Kids-0.1.0-win-x64-unsigned.msi'
    $msiTwo = Join-Path $tmp 'OSRA-Kids-0.1.0-win-arm64-unsigned.msi'
    [System.IO.File]::WriteAllText($msiOne, 'fake x64 msi')
    [System.IO.File]::WriteAllText($msiTwo, 'fake arm64 msi')
    $hashOne = Get-HashOf $msiOne
    $hashTwo = Get-HashOf $msiTwo

    # 1. success: both signed files are renamed to drop "-unsigned" and printed as name + SHA-256
    $global:sigMode = 'valid'
    $global:certName = $publisher
    if (Test-Path $callsLog) { Remove-Item -Force $callsLog }
    $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -MsiPath $msiOne, $msiTwo)
    $signedOne = Join-Path $tmp 'OSRA-Kids-0.1.0-win-x64.msi'
    $signedTwo = Join-Path $tmp 'OSRA-Kids-0.1.0-win-arm64.msi'
    Assert-True 'success prints one line per file' ($lines.Count -eq 2)
    Assert-True 'success prints x64 signed name and SHA-256' ($lines[0] -eq "OSRA-Kids-0.1.0-win-x64.msi  SHA256 $hashOne  Organisation $($global:certOrg)")
    Assert-True 'success prints arm64 signed name and SHA-256' ($lines[1] -eq "OSRA-Kids-0.1.0-win-arm64.msi  SHA256 $hashTwo  Organisation $($global:certOrg)")
    Assert-True 'success prints the certificate organisation, not the publisher' (($lines[0] -match ("Organisation " + [regex]::Escape($global:certOrg))) -and ($lines[0] -notmatch [regex]::Escape($publisher)))
    Assert-True 'signed MSIs exist under names without unsigned' ((Test-Path $signedOne) -and (Test-Path $signedTwo))
    Assert-True 'no MSI named unsigned remains after signing' (-not (Test-Path $msiOne) -and -not (Test-Path $msiTwo))
    Assert-True 'the helper was called once per MSI' (@(Get-Content $callsLog).Count -eq 2)

    # 2. a name without "-unsigned" is kept as it is; the organisation follows the certificate, not a fixed value
    $global:sigMode = 'valid'
    $global:certOrg = 'Second Example Organisation'
    $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -MsiPath $signedOne)
    Assert-True 'a name without unsigned is kept' ($lines.Count -eq 1 -and $lines[0] -eq "OSRA-Kids-0.1.0-win-x64.msi  SHA256 $hashOne  Organisation $($global:certOrg)")
    $global:certOrg = 'Example Organisation Ltd'

    # 3. an existing signed target is refused before signing: nothing overwritten, nothing renamed
    [System.IO.File]::WriteAllText($msiOne, 'fake x64 msi second build')
    [System.IO.File]::WriteAllText($signedOne, 'existing signed msi')
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -MsiPath $msiOne)
    } catch {
        $threw = $true
        Assert-True 'existing signed target message names the signed file' ($_.Exception.Message -match 'Signed MSI already exists')
    }
    Assert-True 'an existing signed target throws' $threw
    Assert-True 'an existing signed target prints no file line' ($lines.Count -eq 0)
    Assert-True 'an existing signed target is not overwritten' ((Get-Content -Raw $signedOne).Trim() -eq 'existing signed msi')
    Assert-True 'the unsigned input is left in place when refused' (Test-Path $msiOne)
    Remove-Item -Force $msiOne, $signedOne

    # 4. helper fails: stops at the first error, prints no success line, leaves the name unsigned
    [System.IO.File]::WriteAllText($msiOne, 'fake x64 msi')
    [System.IO.File]::WriteAllText($msiTwo, 'fake arm64 msi')
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $signScript -HelperPath $badHelper -Publisher $publisher -MsiPath $msiOne, $msiTwo)
    } catch {
        $threw = $true
        Assert-True 'helper failure message names the helper failure' ($_.Exception.Message -match 'Signing helper failed')
    }
    Assert-True 'a failing helper throws' $threw
    Assert-True 'a failing helper prints no file line' ($lines.Count -eq 0)
    Assert-True 'a failing helper leaves the file unsigned-named' (Test-Path $msiOne)

    # 5. file stays unsigned: valid helper, NotSigned result -> throws, no line, no rename
    $global:sigMode = 'unsigned'
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -MsiPath $msiOne)
    } catch {
        $threw = $true
        Assert-True 'unsigned message says the signature is not valid' ($_.Exception.Message -match 'Signature is not valid')
    }
    Assert-True 'an unsigned file throws' $threw
    Assert-True 'an unsigned file prints no file line' ($lines.Count -eq 0)
    Assert-True 'an unsigned file keeps its unsigned name' (Test-Path $msiOne)

    # 6. valid signature without a time stamp -> throws
    $global:sigMode = 'nostamp'
    $threw = $false
    try {
        & $signScript -HelperPath $goodHelper -Publisher $publisher -MsiPath $msiOne | Out-Null
    } catch {
        $threw = $true
        Assert-True 'missing time stamp message names the time stamp' ($_.Exception.Message -match 'no time stamp')
    }
    Assert-True 'a signature without a time stamp throws' $threw

    # 7. valid signature from another publisher -> throws
    $global:sigMode = 'valid'
    $global:certName = 'Somebody Else'
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -MsiPath $msiOne)
    } catch {
        $threw = $true
        Assert-True 'another publisher message says the publisher is not ours' ($_.Exception.Message -match 'publisher is not ours')
    }
    Assert-True 'a signature from another publisher throws' $threw
    Assert-True 'another publisher prints no file line' ($lines.Count -eq 0)
    Assert-True 'another publisher leaves the name unsigned' (Test-Path $msiOne)

    # 7b. a signer name that differs from -Publisher only in letter case -> refused (-ne would ignore case)
    $global:sigMode = 'valid'
    $global:certName = $publisher.ToLowerInvariant()
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -MsiPath $msiOne)
    } catch {
        $threw = $true
        Assert-True 'a publisher that differs only in case message says the publisher is not ours' ($_.Exception.Message -match 'publisher is not ours')
    }
    Assert-True 'a publisher that differs only in case throws' $threw
    Assert-True 'a publisher that differs only in case prints no file line' ($lines.Count -eq 0)
    Assert-True 'a publisher that differs only in case leaves the name unsigned' (Test-Path $msiOne)
    $global:certName = $publisher

    # 8. valid status but no signer certificate -> throws
    $global:sigMode = 'nocert'
    $threw = $false
    try {
        & $signScript -HelperPath $goodHelper -Publisher $publisher -MsiPath $msiOne | Out-Null
    } catch {
        $threw = $true
        Assert-True 'missing signer message names the signer certificate' ($_.Exception.Message -match 'no signer certificate')
    }
    Assert-True 'a signature without a signer certificate throws' $threw

    # 9. missing helper path is refused
    $global:sigMode = 'valid'
    $global:certName = $publisher
    $threw = $false
    try {
        & $signScript -HelperPath (Join-Path $tmp 'no-such-helper.ps1') -Publisher $publisher -MsiPath $msiOne | Out-Null
    } catch {
        $threw = $true
        Assert-True 'missing helper message names the helper' ($_.Exception.Message -match 'Signing helper not found')
    }
    Assert-True 'a missing helper throws' $threw

    # 10. the publisher is mandatory: no default value anywhere in the script
    $threw = $false
    try {
        & $signScript -HelperPath $goodHelper -MsiPath $msiOne | Out-Null
    } catch {
        $threw = $true
    }
    Assert-True 'a missing publisher throws' $threw

    # 11. neither payload nor MSI given -> refused
    $threw = $false
    try {
        & $signScript -HelperPath $goodHelper -Publisher $publisher | Out-Null
    } catch {
        $threw = $true
        Assert-True 'empty call names the missing MSI files' ($_.Exception.Message -match 'No MSI files were given')
    }
    Assert-True 'an empty call throws' $threw

    # 12. payload folder: only our own exe/dll (and culture resource libraries) are signed, before packaging
    $publish = Join-Path $tmp 'publish-win-x64'
    New-Item -ItemType Directory -Path (Join-Path $publish 'ar') | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $publish 'fr') | Out-Null
    $payloadFiles = @(
        'OSRA.Service.exe', 'OSRA.exe', 'OSRA.Agent.dll', 'OSRA.Service.dll', 'OSRA.dll',
        'ThirdParty.dll', 'OSRA.Service.deps.json', 'agent.config.json', 'reset-proxy.bat',
        'ar/OSRA.Agent.resources.dll', 'fr/OSRA.Agent.resources.dll'
    )
    foreach ($rel in $payloadFiles) {
        $full = Join-Path $publish ($rel.Replace('/', '\'))
        [System.IO.File]::WriteAllText($full, "payload $rel")
    }
    $expected = @(
        'OSRA.Agent.dll', 'OSRA.Service.dll', 'OSRA.Service.exe', 'OSRA.dll', 'OSRA.exe',
        'ar/OSRA.Agent.resources.dll', 'fr/OSRA.Agent.resources.dll'
    )
    if (Test-Path $callsLog) { Remove-Item -Force $callsLog }
    $global:sigMode = 'valid'
    $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -PublishDir $publish)
    Assert-True 'payload prints one line per own file' ($lines.Count -eq $expected.Count)
    $allMatch = $true
    foreach ($name in $expected) {
        $full = Join-Path $publish ($name.Replace('/', '\'))
        $wanted = "{0}  SHA256 {1}  Organisation {2}" -f $name, (Get-HashOf $full), $global:certOrg
        if ($lines -notcontains $wanted) { $allMatch = $false }
    }
    Assert-True 'payload lines are exactly the own files, each with its relative name, SHA-256 and the certificate organisation' $allMatch
    Assert-True 'third-party and non-binary files are not printed' (-not (($lines -join "`n") -match 'ThirdParty|agent\.config|reset-proxy|deps\.json'))
    $calls = @(Get-Content $callsLog)
    Assert-True 'the helper was called for every own payload file' ($calls.Count -eq $expected.Count)
    Assert-True 'the helper was never called for a third-party or data file' (-not (($calls -join "`n") -match 'ThirdParty|agent\.config|reset-proxy|deps\.json'))

    # 13. a payload file with another publisher's signature is refused and nothing is printed
    $global:certName = 'Somebody Else'
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -PublishDir $publish)
    } catch {
        $threw = $true
        Assert-True 'payload publisher mismatch names the publisher' ($_.Exception.Message -match 'publisher is not ours')
    }
    Assert-True 'payload publisher mismatch throws' $threw
    Assert-True 'payload publisher mismatch prints no line' ($lines.Count -eq 0)
    $global:certName = $publisher

    # 14. a publish folder missing a required file is refused before anything is signed
    $broken = Join-Path $tmp 'publish-broken'
    New-Item -ItemType Directory -Path $broken | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $broken 'OSRA.exe'), 'fake tray')
    $threw = $false
    try {
        & $signScript -HelperPath $goodHelper -Publisher $publisher -PublishDir $broken | Out-Null
    } catch {
        $threw = $true
        Assert-True 'missing required publish file message names the required file' ($_.Exception.Message -match 'Missing required publish file')
    }
    Assert-True 'a publish folder missing a required file throws' $threw

    # 15. payload and MSI in one call: payload lines first, then the renamed MSI
    if (Test-Path $callsLog) { Remove-Item -Force $callsLog }
    $global:sigMode = 'valid'
    $lines = @(& $signScript -HelperPath $goodHelper -Publisher $publisher -PublishDir $publish -MsiPath $msiOne)
    Assert-True 'combined call prints payload lines then one MSI line' ($lines.Count -eq ($expected.Count + 1))
    Assert-True 'combined call ends with the signed MSI name, SHA-256 and the certificate organisation' ($lines[-1] -eq "OSRA-Kids-0.1.0-win-x64.msi  SHA256 $hashOne  Organisation $($global:certOrg)")
    Assert-True 'combined call renamed the MSI' ((Test-Path (Join-Path $tmp 'OSRA-Kids-0.1.0-win-x64.msi')) -and -not (Test-Path $msiOne))

    Write-Output 'sign-msi tests finished.'
} finally {
    Remove-Item -Recurse -Force -Path $tmp -ErrorAction SilentlyContinue
}
