<#
.SYNOPSIS
Tests the signing part of apps/agent-desktop/installer/Build-Msi.ps1 (#625): what is compared, and when it stops.

.DESCRIPTION
Runs the real Build-Msi.ps1 and sign-msi.ps1 in a made-up repository of their own, with a made-up signing helper, a made-up
WiX and a made-up signature reader. -Payload is a publish folder whose three programs carry a real version; the rest is
made up. No credential, no certificate, no network, and nothing outside the temporary folder is changed.
#>
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$Payload)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$source = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) "osra-package-test-$([Guid]::NewGuid().ToString('N'))"
$repo = Join-Path $tmp 'repo'; $release = Join-Path $tmp 'release'; $out = Join-Path $tmp 'out'
$log = Join-Path $tmp 'calls.log'; $thumb = '0123456789ABCDEF0123456789ABCDEF01234567' # made up
$global:osraTest = @{ Log = $log; During = $null; FailAt = ''; Extension = $true }

function Get-AuthenticodeSignature {
    param([string]$FilePath)
    $signer = [pscustomobject]@{ Subject = 'CN=Test, O=Test, C=AE'; Thumbprint = '0123456789ABCDEF0123456789ABCDEF01234567' }
    $signer | Add-Member -MemberType ScriptMethod -Name GetNameInfo -Value { param($type, $issuer) return 'Test' }
    return [pscustomobject]@{ Status = 'Valid'; TimeStamperCertificate = 'yes'; SignerCertificate = $signer }
}
function Assert-Ok([string]$What, [bool]$Condition) { if (-not $Condition) { throw "FAILED: $What" }; Write-Output "PASS: $What" }
function Get-Sum([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Invoke-Git { & git -C $repo -c user.name=test -c user.email=test@example.invalid -c core.autocrlf=false @args 2>$null; if ($LASTEXITCODE) { throw "git $args" } }
# The list as make-release-files.ps1 writes it. Gives its checksum.
function Set-List([string]$Commit = (Invoke-Git rev-parse HEAD), [string]$Runtime = 'win-x64', [string]$Version = $realVersion) {
    $list = Join-Path $release 'files.sha256'; Remove-Item $list -ErrorAction SilentlyContinue
    $lines = @("# commit $Commit", "# version $Version", "# runtime $Runtime", '# run 1') + @(Get-ChildItem $release -Recurse -File -Force | ForEach-Object { "$(Get-Sum $_.FullName)  $($_.FullName.Substring($release.Length + 1).Replace('\', '/'))" })
    [System.IO.File]::WriteAllLines($list, [string[]]$lines); return (Get-Sum $list)
}
function Invoke-Package([string]$Sum, [hashtable]$More = @{}) {
    Remove-Item $log, $out -Recurse -Force -ErrorAction SilentlyContinue
    & (Join-Path $repo 'apps/agent-desktop/installer/Build-Msi.ps1') -ReleaseFolder $release -ListSha256 $Sum -Publisher 'Test' -Thumbprint $thumb -WixPath (Join-Path $tmp 'wix.ps1') -DotnetPath (Join-Path $tmp 'dotnet.ps1') -OutputDir $out @More
}
# $Calls: what the log of the made-up programs may show. '' is nothing at all: no signature and no package.
function Assert-Stops([string]$What, [string]$Why, [string]$Sum, [string]$Calls = '', [hashtable]$More = @{}) {
    $said = ''
    try { $null = Invoke-Package $Sum $More } catch { $said = $_.Exception.Message }
    $seen = if (Test-Path $log) { (@(Get-Content $log) | ForEach-Object { ($_ -split ' ')[0] } | Select-Object -Unique) -join ',' } else { '' }
    Assert-Ok "${What}: it stops ($said; made-up programs: '$seen')" ($said -match $Why -and $seen -eq $Calls -and @(Get-ChildItem $out -Filter *.msi -ErrorAction SilentlyContinue).Count -eq 0)
}

try {
    foreach ($folder in 'scripts/windows-release', 'apps/agent-desktop/installer') { $null = New-Item -ItemType Directory -Path (Join-Path $repo $folder) -Force }
    Copy-Item (Join-Path $source 'apps/agent-desktop/installer/Build-Msi.ps1') (Join-Path $repo 'apps/agent-desktop/installer')
    [System.IO.File]::WriteAllText((Join-Path $repo 'apps/agent-desktop/installer/OSRA.wxs'), 'made up')
    [System.IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "artifacts/`n")
    $installed = 'C:\Program Files\OSRA Signing\Sign-OsraFile.ps1'; $sign = [System.IO.File]::ReadAllText((Join-Path $source 'scripts/windows-release/sign-msi.ps1'))
    if (-not $sign.Contains($installed)) { throw 'FAILED: sign-msi.ps1 names the installed helper' }
    [System.IO.File]::WriteAllText((Join-Path $repo 'scripts/windows-release/sign-msi.ps1'), $sign.Replace($installed, (Join-Path $tmp 'helper.ps1')))
    [System.IO.File]::WriteAllText((Join-Path $tmp 'helper.ps1'), @'
param([string]$Path, [string]$Sha256, [string]$Thumbprint)
Add-Content $global:osraTest.Log "signed $(Split-Path -Leaf $Path)"
if ($global:osraTest.FailAt -eq (Split-Path -Leaf $Path)) { throw 'made-up failure' }
[System.IO.File]::AppendAllText($Path, ' signed')
if ($global:osraTest.During) { & $global:osraTest.During (Split-Path -Parent $Path) }
'@)
    [System.IO.File]::WriteAllText((Join-Path $tmp 'dotnet.ps1'), @'
Add-Content $global:osraTest.Log 'dotnet'; $to = $args[[array]::IndexOf($args, '-o') + 1]; $null = New-Item -ItemType Directory -Path $to -Force
if ($args[0] -eq 'publish') { Copy-Item "$($global:osraTest.Made)\*" $to -Recurse -Force } else { [System.IO.File]::WriteAllText("$to\OSRA.WayOut.CA.dll", 'way out') }
exit 0
'@)
    [System.IO.File]::WriteAllText((Join-Path $tmp 'wix.ps1'), @'
if ($args[0] -eq 'extension' -and $args[1] -eq 'list') { if ($global:osraTest.Extension) { 'WixToolset.Util.wixext 5.0.2' }; exit 0 }
if ($args[0] -eq 'extension') { Add-Content $global:osraTest.Log 'download'; exit 0 }
Add-Content $global:osraTest.Log "wix $($args -join '|')"
[System.IO.File]::WriteAllText($args[[array]::IndexOf($args, '-o') + 1], 'made-up installer'); exit 0
'@)
    & git init -q $repo; Invoke-Git add -A; Invoke-Git commit -q -m one
    $origin = Join-Path $tmp 'origin.git'; & git init -q --bare $origin; Invoke-Git remote add origin $origin; Invoke-Git push -q origin HEAD:refs/heads/main

    $made = Join-Path $tmp 'made'; $global:osraTest.Made = $made; $null = New-Item -ItemType Directory -Path (Join-Path $made 'ar') -Force
    foreach ($name in 'OSRA.exe', 'OSRA.Service.exe', 'OSRA.Agent.dll') { Copy-Item (Join-Path $Payload $name) $made }
    $runtime = '{"runtimeOptions":{"includedFrameworks":[{"name":"Microsoft.NETCore.App","version":"10.0.99"}]}}'
    foreach ($name in 'OSRA', 'OSRA.Service') { [System.IO.File]::WriteAllText((Join-Path $made "$name.runtimeconfig.json"), $runtime) }
    $third = Join-Path $release 'publish/Others.dll'; $wayOut = Join-Path $release 'way-out/OSRA.WayOut.CA.dll'
    [System.IO.File]::WriteAllText((Join-Path $made 'Others.dll'), 'others'); [System.IO.File]::WriteAllText((Join-Path $made 'ar/OSRA.Agent.resources.dll'), 'words')
    $realVersion = [string][System.Reflection.AssemblyName]::GetAssemblyName((Join-Path $made 'OSRA.Agent.dll')).Version
    # The folder as GitHub makes it, by the real script.
    $line = @(& (Join-Path $source 'scripts/windows-release/make-release-files.ps1') -RuntimeIdentifier win-x64 -OutputDir $release -Commit (Invoke-Git rev-parse HEAD) -Run 1 -DotnetPath (Join-Path $tmp 'dotnet.ps1'))[-1]
    Assert-Ok "the run's log names the kind of computer, the version, the number of files and the list's checksum" ($line -match "^win-x64 $([regex]::Escape($realVersion)), 8 files, SHA-256 of files\.sha256: ([0-9a-f]{64})$")
    $sum = $Matches[1]; $before = @(Get-ChildItem $release -Recurse -File | ForEach-Object { Get-Sum $_.FullName }) -join ' '

    # 1. A whole one. Mutants: sign in the checked folder itself; build the removal's steps here; package the unsigned files.
    $said = @(Invoke-Package $sum); $calls = @(Get-Content $log)
    Assert-Ok "our four files are signed, then packaged, then the installer is signed, and nothing is built here ($(($calls | ForEach-Object { ($_ -split '\|')[0] }) -join ', '))" ($calls.Count -eq 6 -and @($calls[0..3] | Where-Object { $_ -like 'signed OSRA*' }).Count -eq 4 -and $calls[4] -like 'wix *' -and $calls[5] -like 'signed OSRA-Kids-*')
    Assert-Ok 'the package is made from the fresh copy, with its way out' ($calls[4] -match 'PublishDir=([^|]+)' -and $Matches[1] -like (Join-Path $repo 'apps\agent-desktop\artifacts\signing-*') -and $calls[4] -match 'WayOut=[^|]*signing-[^|]*OSRA\.WayOut\.CA\.dll')
    Assert-Ok 'the installer is there, signed' (Test-Path -LiteralPath $said[-1]); Assert-Ok 'the checked files are as before' ($before -eq (@(Get-ChildItem $release -Recurse -File | ForEach-Object { Get-Sum $_.FullName }) -join ' '))

    # 2. Before the first signature
    Assert-Stops 'another list than the one in the log' 'not the list from the log' ('0' * 64)
    Assert-Stops 'another folder beside the checked one' 'takes the files and the version from that folder' $sum -More @{ PublishDir = $tmp }
    Assert-Stops 'a list for the other kind of computer' 'not for win-x64' (Set-List -Runtime 'win-arm64')
    Assert-Stops 'a list of another commit' 'not at the commit' (Set-List -Commit ('a' * 40))
    Assert-Stops 'a list with another version' 'the files say' (Set-List -Version '9.9.9.9')
    # Mutants: no question about main at all; main as it was fetched last time.
    $joined = Invoke-Git rev-parse HEAD; Invoke-Git commit -q --allow-empty -m two; Invoke-Git push -q origin HEAD:refs/heads/main; & git -C $origin update-ref refs/heads/main $joined
    Assert-Stops 'a commit that is not in main' 'not in main' (Set-List)
    Invoke-Git reset -q --hard $joined; Invoke-Git remote set-url origin (Join-Path $tmp 'nowhere')
    Assert-Stops 'main cannot be asked' 'could not be fetched' (Set-List); Invoke-Git remote set-url origin $origin
    $sum = Set-List
    $global:osraTest.Extension = $false; Assert-Stops 'WiX without its extension, and no download' 'nothing is downloaded' $sum; $global:osraTest.Extension = $true
    $wxs = Join-Path $repo 'apps/agent-desktop/installer/OSRA.wxs'
    [System.IO.File]::WriteAllText($wxs, 'changed'); Assert-Stops "a change in the installer's own text" 'has changes' $sum; Invoke-Git checkout -q .
    [System.IO.File]::WriteAllText($wayOut, 'another'); Assert-Stops "another file for the removal's own steps" 'Not the file on the list: way-out' $sum; [System.IO.File]::WriteAllText($wayOut, 'way out')
    $added = Join-Path $release 'publish/added.dll'; [System.IO.File]::WriteAllText($added, 'x'); (Get-Item $added).Attributes = 'Hidden'
    Assert-Stops 'a hidden file that is not on the list' 'Not the file on the list: publish/added' $sum; Remove-Item $added -Force
    Rename-Item $third 'kept'; $kept = Join-Path $release 'publish/kept'; Move-Item $kept (Join-Path $tmp 'kept'); Assert-Stops 'a file that is missing' 'not there: publish/Others' $sum; Move-Item (Join-Path $tmp 'kept') $third
    $elsewhere = (New-Item -ItemType Directory -Path (Join-Path $tmp 'elsewhere')).FullName; $link = Join-Path $release 'publish/link'
    $null = New-Item -ItemType Junction -Path $link -Value $elsewhere; Assert-Stops 'a linked folder, also an empty one' 'A link' $sum; [System.IO.Directory]::Delete($link)

    # 3. Between the first signature and the package
    $global:osraTest.During = { param($folder) $others = Join-Path $folder 'Others.dll'; if (Test-Path $others) { [System.IO.File]::WriteAllText($others, 'changed meanwhile') } }
    Assert-Stops 'a file of others changed while ours were signed' 'Not the file on the list: publish/Others' $sum 'signed'
    $global:osraTest.During = { param($folder) $mine = Join-Path $folder 'OSRA.Agent.dll'; if (Test-Path $mine) { [System.IO.File]::AppendAllText($mine, '+') } }
    Assert-Stops 'one of ours changed after its signature' 'Not the file' $sum 'signed'
    $global:osraTest.During = { [System.IO.File]::WriteAllText($wxs, 'changed meanwhile') }
    Assert-Stops "the installer's text changed while ours were signed" 'has changes' $sum 'signed'; $global:osraTest.During = $null; Invoke-Git checkout -q .

    # 4. Mutant: go on in the folder of the attempt that failed.
    $global:osraTest.FailAt = 'OSRA.Service.exe'; Assert-Stops 'a signature that fails' 'made-up failure' $sum 'signed'; $global:osraTest.FailAt = ''
    $said = @(Invoke-Package $sum); Assert-Ok 'the next attempt starts from the checked files and ends well' (Test-Path -LiteralPath $said[-1])
    Write-Output 'release package tests finished.'
} finally {
    Remove-Variable osraTest -Scope Global -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force -Path $tmp -ErrorAction SilentlyContinue
}
