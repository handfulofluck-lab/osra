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
$thumb = '0123456789ABCDEF0123456789ABCDEF01234567' # made up
$global:certThumb = $thumb
# The installed helper's path is fixed in the script. The tests run a copy of it in which only that one line is another.
function New-SignScript([string]$Name, [string]$Helper) {
    $line = "`$helper = 'C:\Program Files\OSRA Signing\Sign-OsraFile.ps1'"
    $parts = [System.IO.File]::ReadAllText($signScript) -split [regex]::Escape($line)
    if ($parts.Count -ne 2) { throw 'FAILED: the script must name the installed helper exactly once' }
    $copy = Join-Path $tmp "$Name.ps1"; [System.IO.File]::WriteAllText($copy, $parts[0] + "`$helper = '$Helper'" + $parts[1]); return $copy
}
# Fictitious values only: the publisher given by the operator and the organisation read from the certificate.
$global:certOrg = 'Example Organisation Ltd'
$global:sigMode = 'valid'
$global:certName = $publisher

function Get-AuthenticodeSignature {
    param([string]$FilePath)
    $cert = $null
    if ($global:sigMode -ne 'unsigned' -and $global:sigMode -ne 'nocert') {
        $cert = [pscustomobject]@{ Subject = "CN=$($global:certName), O=$($global:certOrg), C=AE" }
        $cert | Add-Member -MemberType NoteProperty -Name Thumbprint -Value $global:certThumb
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

# What a release gives with the files: the checksum of every MSI, and of every file in a publish folder.
function Get-Sums([string[]]$Msi = @(), [string]$Folder = '') {
    $sums = @{}
    foreach ($file in $Msi) { $sums[(Split-Path -Leaf $file)] = Get-HashOf $file }
    if ($Folder) { foreach ($file in Get-ChildItem $Folder -Recurse -File) { $sums[$file.FullName.Substring($Folder.Length + 1).Replace('\', '/')] = Get-HashOf $file.FullName } }
    return $sums
}

try {
    $goodHelper = Join-Path $tmp 'good-helper.ps1'
    Set-Content -Path $goodHelper -Value @'
param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Sha256, [string]$Thumbprint)
Add-Content -Path (Join-Path $PSScriptRoot 'calls.log') -Value "$Path|$Sha256|$Thumbprint"
[System.IO.File]::AppendAllText($Path, ' signed')
exit 0
'@ -Encoding utf8
    $badHelper = Join-Path $tmp 'bad-helper.ps1'
    Set-Content -Path $badHelper -Value @'
param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Sha256, [string]$Thumbprint)
exit 5
'@ -Encoding utf8
    $callsLog = Join-Path $tmp 'calls.log'
    $goodSign = New-SignScript 'good-sign' $goodHelper
    $badSign = New-SignScript 'bad-sign' $badHelper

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
    $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne, $msiTwo) -MsiPath $msiOne, $msiTwo)
    $signedOne = Join-Path $tmp 'OSRA-Kids-0.1.0-win-x64.msi'
    $signedTwo = Join-Path $tmp 'OSRA-Kids-0.1.0-win-arm64.msi'
    Assert-True 'success prints one line per file' ($lines.Count -eq 2)
    Assert-True 'success prints x64 signed name and SHA-256' ($lines[0] -eq "OSRA-Kids-0.1.0-win-x64.msi  SHA256 before $hashOne  after $(Get-HashOf $signedOne)  Organisation $($global:certOrg)")
    Assert-True 'success prints arm64 signed name and SHA-256' ($lines[1] -eq "OSRA-Kids-0.1.0-win-arm64.msi  SHA256 before $hashTwo  after $(Get-HashOf $signedTwo)  Organisation $($global:certOrg)")
    Assert-True 'the made-up helper really changes a file' ($hashOne -ne (Get-HashOf $signedOne))
    Assert-True 'success prints the certificate organisation, not the publisher' (($lines[0] -match ("Organisation " + [regex]::Escape($global:certOrg))) -and ($lines[0] -notmatch [regex]::Escape($publisher)))
    Assert-True 'signed MSIs exist under names without unsigned' ((Test-Path $signedOne) -and (Test-Path $signedTwo))
    Assert-True 'no MSI named unsigned remains after signing' (-not (Test-Path $msiOne) -and -not (Test-Path $msiTwo))
    Assert-True 'the helper was called once per MSI' (@(Get-Content $callsLog).Count -eq 2)
    Assert-True 'the helper gets the checksum and the whole thumbprint' ((@(Get-Content $callsLog) -join ' ') -eq "$msiOne|$hashOne|$thumb $msiTwo|$hashTwo|$thumb")

    # 2. a name without "-unsigned" is kept as it is; the organisation follows the certificate, not a fixed value
    $global:sigMode = 'valid'
    $global:certOrg = 'Second Example Organisation'
    $hashSigned = Get-HashOf $signedOne
    $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $signedOne) -MsiPath $signedOne)
    Assert-True 'a name without unsigned is kept' ($lines.Count -eq 1 -and $lines[0] -eq "OSRA-Kids-0.1.0-win-x64.msi  SHA256 before $hashSigned  after $(Get-HashOf $signedOne)  Organisation $($global:certOrg)")
    $global:certOrg = 'Example Organisation Ltd'

    # 3. an existing signed target is refused before signing: nothing overwritten, nothing renamed
    [System.IO.File]::WriteAllText($msiOne, 'fake x64 msi second build')
    [System.IO.File]::WriteAllText($signedOne, 'existing signed msi')
    $threw = $false
    $lines = @()
    try {
        $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne)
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
        $lines = @(& $badSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne, $msiTwo) -MsiPath $msiOne, $msiTwo)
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
        $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne)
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
        & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne | Out-Null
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
        $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne)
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
        $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne)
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
        & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne | Out-Null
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
        & (New-SignScript 'no-sign' (Join-Path $tmp 'no-such-helper.ps1')) -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne | Out-Null
    } catch {
        $threw = $true
        Assert-True 'missing helper message names the helper' ($_.Exception.Message -match 'Signing helper not found')
    }
    Assert-True 'a missing helper throws' $threw

    # 10. the publisher is mandatory: no default value anywhere in the script
    $threw = $false
    try {
        & $goodSign -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne | Out-Null
    } catch {
        $threw = $true
    }
    Assert-True 'a missing publisher throws' $threw

    # 11. neither payload nor MSI given -> refused
    $threw = $false
    try {
        & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected @{} | Out-Null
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
    $sums = Get-Sums -Folder $publish
    $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected $sums -PublishDir $publish)
    Assert-True 'payload prints one line per own file' ($lines.Count -eq $expected.Count)
    $allMatch = $true
    foreach ($name in $expected) {
        $full = Join-Path $publish ($name.Replace('/', '\'))
        $wanted = "{0}  SHA256 before {1}  after {2}  Organisation {3}" -f $name, $sums[$name], (Get-HashOf $full), $global:certOrg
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
        $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums -Folder $publish) -PublishDir $publish)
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
        & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums -Folder $broken) -PublishDir $broken | Out-Null
    } catch {
        $threw = $true
        Assert-True 'missing required publish file message names the required file' ($_.Exception.Message -match 'Missing required publish file')
    }
    Assert-True 'a publish folder missing a required file throws' $threw

    # 15. payload and MSI in one call: payload lines first, then the renamed MSI
    [System.IO.File]::WriteAllText($msiOne, 'fake x64 msi')
    if (Test-Path $callsLog) { Remove-Item -Force $callsLog }
    $global:sigMode = 'valid'
    $lines = @(& $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne -Folder $publish) -PublishDir $publish -MsiPath $msiOne)
    Assert-True 'combined call prints payload lines then one MSI line' ($lines.Count -eq ($expected.Count + 1))
    Assert-True 'combined call ends with the signed MSI name, SHA-256 and the certificate organisation' ($lines[-1] -eq "OSRA-Kids-0.1.0-win-x64.msi  SHA256 before $hashOne  after $(Get-HashOf (Join-Path $tmp 'OSRA-Kids-0.1.0-win-x64.msi'))  Organisation $($global:certOrg)")
    Assert-True 'combined call renamed the MSI' ((Test-Path (Join-Path $tmp 'OSRA-Kids-0.1.0-win-x64.msi')) -and -not (Test-Path $msiOne))

    # 16. only files that were checked. Every refusal comes before the first signature, also when only the last file is wrong.
    Remove-Item $signedOne
    [System.IO.File]::WriteAllText($msiOne, 'fake x64 msi')
    $third = Join-Path $publish 'ThirdParty.dll'; $other = Join-Path $publish 'added.dll'
    function Assert-Refused([string]$What, [string]$Why, [scriptblock]$Call) {
        if (Test-Path $callsLog) { Remove-Item -Force $callsLog }
        $said = ''; $lines = @()
        try { $lines = @(& $Call) } catch { $said = $_.Exception.Message }
        Assert-True "$What is refused, and nothing was signed ($said)" ($said -match $Why -and $lines.Count -eq 0 -and -not (Test-Path $callsLog))
    }
    $sums = Get-Sums $msiOne -Folder $publish
    [System.IO.File]::WriteAllText($msiOne, 'changed after the check')
    Assert-Refused 'an MSI that is not the checked one' 'Not the file that was checked' { & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected $sums -PublishDir $publish -MsiPath $msiOne }
    Assert-Refused 'an MSI without a checksum' 'No expected SHA-256' { & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected @{} -MsiPath $msiOne }
    $sums = Get-Sums -Folder $publish; $kept = [System.IO.File]::ReadAllText($third)
    [System.IO.File]::WriteAllText($third, 'changed after the check')
    Assert-Refused 'a changed file of others in the publish folder' 'Not the file that was checked: ThirdParty' { & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected $sums -PublishDir $publish }
    Remove-Item $third
    Assert-Refused 'a file that is on the list and not there' 'On the list, but not there: ThirdParty' { & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected $sums -PublishDir $publish }
    [System.IO.File]::WriteAllText($third, $kept); [System.IO.File]::WriteAllText($other, 'added'); (Get-Item $other).Attributes = 'Hidden'
    Assert-Refused 'a hidden file that is not on the list' 'No expected SHA-256 for added' { & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected $sums -PublishDir $publish }

    # 17. the whole thumbprint: too short is refused before, and a signature from another certificate of the same name after
    Assert-Refused 'the end of a thumbprint' '40 characters' { & $goodSign -Publisher $publisher -Thumbprint '4567' -Expected (Get-Sums $msiOne) -MsiPath $msiOne }
    $global:certThumb = 'F' + $thumb.Substring(1); $said = ''
    try { & $goodSign -Publisher $publisher -Thumbprint $thumb -Expected (Get-Sums $msiOne) -MsiPath $msiOne | Out-Null } catch { $said = $_.Exception.Message }
    Assert-True 'another certificate with the same name throws and leaves the name unsigned' ($said -match 'another certificate' -and (Test-Path $msiOne))

    Write-Output 'sign-msi tests finished.'
} finally {
    Remove-Item -Recurse -Force -Path $tmp -ErrorAction SilentlyContinue
}
