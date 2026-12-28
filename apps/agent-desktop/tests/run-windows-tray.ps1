# #624: an update and a removal of OSRA Kids close its tray program (OSRA.exe) for everybody, and Windows never stops to ask
# about it. With Windows Installer's own small window, as in Windows Settings: a quiet run never asks, so it proves nothing.
# Two accounts run the tray here, on one desktop. Two desktops at once are part of the hand check.
param([string]$MsiPath, [string]$OldMsiPath, [string]$ProbeExe, [string]$LogDir)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:OSRA_WINDOWS_WEB_FILTER_TEST -ne '1') { throw 'It changes DNS, accounts and the firewall. Only on a disposable GitHub runner.' }
$msi = (Resolve-Path $MsiPath).Path; $oldMsi = (Resolve-Path $OldMsiPath).Path; $probe = (Resolve-Path $ProbeExe).Path
New-Item -ItemType Directory -Force $LogDir | Out-Null; $LogDir = (Resolve-Path $LogDir).Path
$installDir = "$env:ProgramFiles\OSRA"; $tray = "$installDir\OSRA.exe"; $account = 'OsraTrayChild'
$database = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA\agent.db"
$failures = [Collections.Generic.List[string]]::new()
function Assert-Ok([string]$What, [bool]$Ok) { if ($Ok) { Write-Host "PASS: $What" } else { Write-Host "FAIL: $What"; $failures.Add($What) } }
function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 500 } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
    return $false
}
function Get-Trays { return @(Get-CimInstance Win32_Process -Filter "Name='OSRA.exe'" | Where-Object ExecutablePath -eq $tray) }
function Get-Owner($Process) { return (Invoke-CimMethod -InputObject $Process -MethodName GetOwner).User }
function Invoke-WithWindow([string[]]$Arguments, [string]$What) {
    $p = Start-Process msiexec.exe -ArgumentList ($Arguments + @('/qb', '/norestart', '/l*v', "$LogDir\tray-$($What.Replace(' ', '-')).log")) -PassThru
    $null = $p.Handle # without it, the exit code is lost
    $done = $p.WaitForExit(120000)
    Assert-Ok "${What}: it finishes without a question, and asks for no restart ($(if ($done) { "exit $($p.ExitCode)" } else { 'still waiting after 2 minutes' }))" ($done -and $p.ExitCode -eq 0)
    if (-not $done) { Get-Process msiexec | Stop-Process -Force; Start-Sleep 5 }
}
function Start-SecondTray([string]$When) {
    Start-Process $tray -Credential $credential -LoadUserProfile -WorkingDirectory $env:PUBLIC
    Start-Sleep 5
    $owners = @(Get-Trays | ForEach-Object { Get-Owner $_ })
    Assert-Ok "${When}: the tray runs for two people ($($owners -join ', '))" ($owners.Count -eq 2 -and $owners -contains $account)
}

$password = ConvertTo-SecureString ('Osra-' + [Guid]::NewGuid().ToString('N').Substring(0, 12) + 'A1!') -AsPlainText -Force
$credential = [PSCredential]::new($account, $password)
New-LocalUser $account -Password $password | Out-Null
Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $account
$other = New-Item -ItemType Directory -Force "$env:TEMP\osra-other"; $stranger = $null
try {
    New-Item -ItemType Directory -Force (Split-Path $database), $installDir | Out-Null
    & $probe $database 'ci-tray' 'example.org' 'example.com'
    if ($LASTEXITCODE -ne 0) { throw 'The rules were not written' }
    @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-tray' } |
        ConvertTo-Json | Set-Content "$installDir\agent.config.json" -Encoding utf8
    Copy-Item "$env:SystemRoot\System32\PING.EXE" "$other\OSRA.exe"
    $stranger = Start-Process "$other\OSRA.exe" -ArgumentList '-n', '900', '127.0.0.1' -WindowStyle Hidden -PassThru

    Invoke-WithWindow @('/i', $oldMsi) 'first installation'
    Assert-Ok 'the service starts the tray' (Wait-Until 60 { @(Get-Trays).Count -eq 1 })
    Start-SecondTray 'before the update'
    $before = @(Get-Trays | ForEach-Object ProcessId)

    # The update removes the old version first, so the old installer closes its own tray.
    Invoke-WithWindow @('/i', $msi) 'update'
    Assert-Ok 'after the update the old tray programs are gone' (@(Get-Trays | Where-Object ProcessId -in $before).Count -eq 0)
    Assert-Ok 'after the update the service starts the new tray' (Wait-Until 60 { @(Get-Trays).Count -ge 1 })
    Start-SecondTray 'before the removal'

    # Mutants: leave CloseTray out; close it only for the person who removes OSRA; let Windows look for open files.
    Invoke-WithWindow @('/x', $msi) 'removal'
    Assert-Ok 'after the removal no tray runs for anybody' (@(Get-Trays).Count -eq 0)
    $left = @(Get-ChildItem $installDir -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object Name)
    Assert-Ok "after the removal only the pairing is left in the folder ($($left -join ', '))" (($left -join ',') -eq 'agent.config.json')
    Remove-Item $installDir -Recurse -Force -ErrorAction SilentlyContinue
    Assert-Ok 'and nothing holds the folder' (-not (Test-Path $installDir))
    Assert-Ok 'another program with the same name still runs' (-not $stranger.HasExited)
}
finally {
    if ($stranger -and -not $stranger.HasExited) { $stranger.Kill(); $stranger.WaitForExit() }
    Remove-Item $other -Recurse -Force -ErrorAction SilentlyContinue
    Remove-LocalUser $account
}
if ($failures.Count) { throw "$($failures.Count) rows failed:`n$($failures -join "`n")" }
Write-Host 'Tray test finished.'
