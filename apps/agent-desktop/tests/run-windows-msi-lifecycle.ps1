<#
.SYNOPSIS
Installs the unsigned per-machine "OSRA Kids" MSI on a clean Windows runner and checks every product claim:
fresh install with the service running without pairing, the exact service recovery sequence (from the SCM
FailureActions value and sc qfailure), the full payload, the visible name, then an update from an older
version that keeps pairing data and runs the new files, then a clean uninstall.
Run only on a disposable runner (CI windows-latest); it changes Program Files and services. #625 rows.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$MsiPath,

    [Parameter(Mandatory = $true)][string]$PublishDir,

    [string]$OldMsiPath = '',

    [string]$OldChangedFile = 'OSRA.Service.deps.json',

    [string]$OldOnlyFile = 'obsolete-0.0.9-test-only.txt',

    [string]$LogDir = '',

    # Also waits for the third restart, after 300 s, and shows that a fourth crash is the last one.
    [switch]$FourCrashes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$msi = (Resolve-Path -Path $MsiPath).Path
$publish = (Resolve-Path -Path $PublishDir).Path
if ([string]::IsNullOrWhiteSpace($LogDir)) {
    $LogDir = Join-Path (Split-Path -Parent $msi) 'logs'
}
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

$serviceName = 'OSRA Service'
$serviceKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName"
$installDir = Join-Path $env:ProgramFiles 'OSRA'
$expectedRecovery = @('restart/15000', 'restart/60000', 'restart/300000', 'none')
# reset 86400 s; reboot offset 0; command offset 0; 4 actions; actions offset 20;
# RESTART/15000, RESTART/60000, RESTART/300000, NONE/0.
$expectedRecoveryHex = '805101000000000000000000040000001400000001000000983a00000100000060ea000001000000e09304000000000000000000'

function Invoke-Msi {
    param([string[]]$MsiArguments)
    $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList $MsiArguments -Wait -PassThru -NoNewWindow
    return $proc.ExitCode
}

function Assert-Ok {
    param([string]$What, [bool]$Condition)
    if (-not $Condition) { throw "FAILED: $What" }
    Write-Output "PASS: $What"
}

function Get-OsraService {
    return Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
}

function Wait-ServiceState {
    param([string]$State, [int]$Seconds = 60)
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        $svc = Get-OsraService
        if ($null -ne $svc -and $svc.State -eq $State) { return $svc }
        Start-Sleep -Seconds 2
    }
    return Get-OsraService
}

function Get-ArpEntry {
    foreach ($item in @(Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue)) {
        $name = $item.PSObject.Properties['DisplayName']
        if ($null -ne $name -and $name.Value -eq 'OSRA Kids') { return $item }
    }
    return $null
}

function Get-ArpVersion {
    $arp = Get-ArpEntry
    if ($null -eq $arp) { return '' }
    $version = $arp.PSObject.Properties['DisplayVersion']
    if ($null -eq $version) { return '' }
    return [string]$version.Value
}

function Get-ExpectedPayload {
    param([string]$Root)
    $prefix = (Resolve-Path -Path $Root).Path.TrimEnd('\')
    return @(Get-ChildItem -Path $prefix -Recurse -File |
        Where-Object { $_.Extension -ne '.pdb' -and $_.Name -ne 'agent.config.json' } |
        ForEach-Object { $_.FullName.Substring($prefix.Length).TrimStart('\') } | Sort-Object)
}

function Get-InstalledPayload {
    if (-not (Test-Path -Path $installDir)) { return @() }
    $prefix = (Resolve-Path -Path $installDir).Path.TrimEnd('\')
    return @(Get-ChildItem -Path $prefix -Recurse -File |
        ForEach-Object { $_.FullName.Substring($prefix.Length).TrimStart('\') } | Sort-Object)
}

# #626 (lead 8087955081): the builds the updater compares after a restart — the assembly revision of OSRA.Agent.dll
# and the FileVersion revision of OSRA.exe and OSRA.Service.exe (Directory.Build.props stamps all three). 0 = missing
# or unreadable.
function Get-ProgramBuilds {
    param([string]$Directory)
    $agent = 0
    $dll = Join-Path $Directory 'OSRA.Agent.dll'
    if (Test-Path -Path $dll) { try { $agent = [System.Reflection.AssemblyName]::GetAssemblyName($dll).Version.Revision } catch { $agent = 0 } }
    $tray = 0
    $trayExe = Join-Path $Directory 'OSRA.exe'
    if (Test-Path -Path $trayExe) { try { $tray = ([version]([System.Diagnostics.FileVersionInfo]::GetVersionInfo($trayExe).FileVersion)).Revision } catch { $tray = 0 } }
    $service = 0
    $serviceExe = Join-Path $Directory 'OSRA.Service.exe'
    if (Test-Path -Path $serviceExe) { try { $service = ([version]([System.Diagnostics.FileVersionInfo]::GetVersionInfo($serviceExe).FileVersion)).Revision } catch { $service = 0 } }
    return [pscustomobject]@{ Agent = $agent; TrayExe = $tray; ServiceExe = $service }
}

# #626 (Codex 8088751810, lead 8087955081): the real ProductVersion of an MSI (its Property table) as Windows Installer
# and the updater's MsiPackage.ReadProduct see it.
function Get-MsiProductVersion {
    param([string]$Path)
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $database = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @($Path, 0))
    $view = $database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $database, @("SELECT Value FROM Property WHERE Property = 'ProductVersion'"))
    [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
    $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
    $value = $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, 1)
    [void]$view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
    return [string]$value
}

# --- ADR-0072 section 6 recovery: binary value parser, qfailure reader, validator, self-tests ----
function Convert-HexToBytes {
    param([string]$Hex)
    $bytes = New-Object byte[] ($Hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16)
    }
    return $bytes
}

function Get-RecoveryConfigFromBinary {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -lt 20) {
        return @{ Reset = -1; Actions = @(); Error = 'FailureActions value missing or shorter than its header' }
    }
    $reset = [BitConverter]::ToUInt32($Bytes, 0)
    $count = [BitConverter]::ToUInt32($Bytes, 12)
    $offset = [BitConverter]::ToUInt32($Bytes, 16)
    if ($offset -lt 20 -or ($offset + ([long]$count * 8)) -gt $Bytes.Length) {
        return @{ Reset = [int]$reset; Actions = @(); Error = 'action table out of range' }
    }
    $actions = @()
    for ($i = 0; $i -lt $count; $i++) {
        $type = [BitConverter]::ToUInt32($Bytes, [int]$offset + $i * 8)
        $delay = [BitConverter]::ToUInt32($Bytes, [int]$offset + $i * 8 + 4)
        switch ($type) {
            0 { $actions += 'none' }
            1 { $actions += "restart/$delay" }
            2 { $actions += 'reboot' }
            3 { $actions += 'run' }
            default { $actions += "unknown/$type" }
        }
    }
    return @{ Reset = [int]$reset; Actions = $actions; Error = '' }
}

function Get-QFailureConfig {
    param([string[]]$Lines)
    $reset = $null
    $actions = @()
    foreach ($line in $Lines) {
        if ($line -match 'RESET_PERIOD.*:\s*(\d+)') { $reset = [int]$Matches[1] }
        if ($line -match 'RESTART\s*--\s*(?:Delay\s*=\s*|DELAY:\s*)(\d+)\s*milliseconds') { $actions += "restart/$($Matches[1])" }
        elseif ($line -match 'REBOOT\s*--') { $actions += 'reboot' }
        elseif ($line -match 'RUN\s*--') { $actions += 'run' }
    }
    return @{ Reset = $reset; Actions = $actions }
}

function Test-RecoveryConfig {
    param($Config)
    if ($null -eq $Config -or $Config.Reset -ne 86400) { return $false }
    if ($Config.Actions.Count -ne $expectedRecovery.Count) { return $false }
    for ($i = 0; $i -lt $expectedRecovery.Count; $i++) {
        if ($Config.Actions[$i] -ne $expectedRecovery[$i]) { return $false }
    }
    return $true
}

function Invoke-RecoverySelfTest {
    $binaryGood = Get-RecoveryConfigFromBinary -Bytes (Convert-HexToBytes -Hex $expectedRecoveryHex)
    $binaryOld = Get-RecoveryConfigFromBinary -Bytes (Convert-HexToBytes -Hex '805101000400000001000000983a00000100000060ea000001000000e09304000000000000000000')
    $cases = @(
        @{ Name = 'intended binary value decodes to reset 86400 with restart 15, 60, 300 s then none'; Config = $binaryGood; Expected = $true },
        @{ Name = 'the earlier headerless 40-byte value is rejected'; Config = $binaryOld; Expected = $false },
        @{ Name = 'missing terminal stop is rejected'; Config = @{ Reset = 86400; Actions = @('restart/15000', 'restart/60000', 'restart/300000') }; Expected = $false },
        @{ Name = 'extra restart before the stop is rejected'; Config = @{ Reset = 86400; Actions = @('restart/15000', 'restart/60000', 'restart/300000', 'restart/300000', 'none') }; Expected = $false },
        @{ Name = 'swapped delays are rejected'; Config = @{ Reset = 86400; Actions = @('restart/60000', 'restart/15000', 'restart/300000', 'none') }; Expected = $false },
        @{ Name = 'three identical 5 s delays are rejected'; Config = @{ Reset = 86400; Actions = @('restart/5000', 'restart/5000', 'restart/5000', 'none') }; Expected = $false }
    )
    foreach ($case in $cases) {
        $actual = Test-RecoveryConfig -Config $case.Config
        Assert-Ok "recovery self-test: $($case.Name)" ($actual -eq $case.Expected)
    }
}

function Assert-ServiceRecovery {
    $bytes = @((Get-ItemProperty -Path $serviceKey -Name 'FailureActions' -ErrorAction Stop).FailureActions)
    $hex = ([BitConverter]::ToString([byte[]]$bytes) -replace '-', '').ToLowerInvariant()
    $binaryConfig = Get-RecoveryConfigFromBinary -Bytes ([byte[]]$bytes)
    $qLines = @(& sc.exe qfailure $serviceName | ForEach-Object { [string]$_ })
    $qConfig = Get-QFailureConfig -Lines $qLines
    if (-not (Test-RecoveryConfig -Config $binaryConfig) -or $hex -ne $expectedRecoveryHex) {
        Write-Output ("FailureActions hex: {0}" -f $hex)
        Write-Output ("binary parsed: reset={0} actions={1} error={2}" -f $binaryConfig.Reset, ($binaryConfig.Actions -join ','), $binaryConfig.Error)
    }
    Assert-Ok "FailureActions value is the exact ADR-0072 sequence (reset 86400; restart 15 s, 60 s, 300 s; explicit none)" ((Test-RecoveryConfig -Config $binaryConfig) -and $hex -eq $expectedRecoveryHex)
    $expectedQ = @('restart/15000', 'restart/60000', 'restart/300000')
    $qOk = ($qConfig.Reset -eq 86400) -and ($qConfig.Actions.Count -eq $expectedQ.Count)
    if ($qOk) {
        for ($i = 0; $i -lt $expectedQ.Count; $i++) { if ($qConfig.Actions[$i] -ne $expectedQ[$i]) { $qOk = $false } }
    }
    if (-not $qOk) {
        Write-Output '--- sc qfailure output ---'
        $qLines | ForEach-Object { Write-Output $_ }
        Write-Output ("qfailure parsed: reset={0} actions={1}" -f $qConfig.Reset, ($qConfig.Actions -join ','))
    }
    Assert-Ok "SCM reports reset 86400 and exactly restarts at 15000, 60000, 300000 ms (sc qfailure)" $qOk
}

# Only for a service that did not come back, or not at its time: what Windows and the service say about it. It decides nothing.
function Write-RestartEvidence {
    param([datetime]$From, [System.Diagnostics.Stopwatch]$Since, [int]$OldPid, [string[]]$Seen, [switch]$Back)
    function Get-Look {
        $service = Get-OsraService
        if ($null -eq $service) { return 'no service' }
        $process = Get-Process -Id ([int]$service.ProcessId) -ErrorAction SilentlyContinue
        $born = if ([int]$service.ProcessId -gt 0 -and $null -ne $process) { try { $process.StartTime.ToUniversalTime().ToString('HH:mm:ss.f') } catch { 'not readable' } } else { '-' }
        return "$($service.State), exit code $($service.ExitCode), PID $($service.ProcessId), started $born"
    }
    Write-Output '--- the service did not come back at its time ---'
    # A clock that was set meanwhile would show here.
    Write-Output ("ended at {0:HH:mm:ss.f} UTC with PID {1}; now {2:HH:mm:ss.f} UTC, {3:N1} s by the stopwatch, {4:N1} s by the clock" -f $From.ToUniversalTime(), $OldPid, (Get-Date).ToUniversalTime(), $Since.Elapsed.TotalSeconds, ((Get-Date) - $From).TotalSeconds)
    $Seen | ForEach-Object { Write-Output "  $_" }
    Write-Output "now: $(Get-Look)"
    Get-Process 'OSRA*' -ErrorAction SilentlyContinue | ForEach-Object { Write-Output "process: $($_.ProcessName) $($_.Id), session $($_.SessionId), started $(try { $_.StartTime.ToUniversalTime().ToString('HH:mm:ss.f') } catch { 'not readable' })" }
    & sc.exe queryex $serviceName | ForEach-Object { Write-Output $_ }
    & sc.exe qfailure $serviceName | ForEach-Object { Write-Output $_ }
    # From before the first crash, so that Windows' own count of the crashes shows.
    foreach ($log in @(
            @{ Name = 'System'; Of = @('Service Control Manager', 'Microsoft-Windows-Kernel-General', 'Microsoft-Windows-Time-Service') },
            @{ Name = 'Application'; Of = @('OSRA*', '.NET Runtime', 'Application Error', 'Windows Error Reporting') })) {
        Write-Output "--- $($log.Name) ---"
        Get-WinEvent -FilterHashtable @{ LogName = $log.Name; StartTime = $From.AddMinutes(-5) } -ErrorAction SilentlyContinue | Sort-Object RecordId |
            Where-Object { $source = $_.ProviderName; @($log.Of | Where-Object { $source -like $_ }).Count -gt 0 } | Select-Object -Last 60 |
            ForEach-Object { Write-Output ("{0:HH:mm:ss.f} {1} {2}: {3}" -f $_.TimeCreated.ToUniversalTime(), $_.ProviderName, $_.Id, ([string]$_.Message -replace '\s+', ' ')) }
    }
    if ($Back) { return }
    # Late or never? The row is red either way.
    $late = [System.Diagnostics.Stopwatch]::StartNew(); $last = ''
    while ($late.Elapsed.TotalSeconds -lt 120) {
        $look = Get-Look
        if ($look -ne $last) { Write-Output ("{0:N1} s: {1}" -f $Since.Elapsed.TotalSeconds, $look); $last = $look }
        Start-Sleep -Milliseconds 500
    }
}

# Windows gives the number of a program that has ended to a new one: on 29 Dec 2026 the third restart came in time and had the
# number of the program before it (run 52440644860). So a process is its number and its start. One whose start can't be
# read counts as not there.
function Get-ProcessName([int]$Number) {
    if ($Number -le 0) { return '' }
    try { return "$Number $((Get-Process -Id $Number -ErrorAction Stop).StartTime.ToUniversalTime().Ticks)" } catch { return '' }
}
function Test-NewProcess([string]$Before, [string]$Now) { return $Before -ne '' -and $Now -ne '' -and $Now -ne $Before }
# Mutants: compare only the number; take a process that can't be read for a new one.
function Assert-NewProcessSelfTest {
    Assert-Ok 'new process self-test: the same process is not a new one' (-not (Test-NewProcess '1948 100' '1948 100'))
    Assert-Ok 'new process self-test: another number is a new one' (Test-NewProcess '1948 100' '1950 200')
    Assert-Ok 'new process self-test: the same number with another start is a new one' (Test-NewProcess '1948 100' '1948 200')
    Assert-Ok 'new process self-test: one that cannot be read is not a new one' (-not (Test-NewProcess '1948 100' '') -and -not (Test-NewProcess '' '1948 100'))
    $own = Get-ProcessName $PID
    Assert-Ok 'new process self-test: the start of a process can be read, and it stays the same' ($own -match "^$PID \d+$" -and (Get-ProcessName $PID) -eq $own)
}

function Stop-ServiceHardAndWaitForNewProcess {
    param([int]$MinSeconds, [int]$MaxSeconds, [string]$Label)
    $before = Get-OsraService
    if ($null -eq $before -or $before.ProcessId -le 0) {
        throw "FAILED: ${Label} - service or PID missing before the hard stop"
    }
    $oldPid = [int]$before.ProcessId
    $oldProcess = Get-ProcessName $oldPid
    if ($oldProcess -eq '') { throw "FAILED: ${Label} - the start of process $oldPid could not be read" }
    $from = Get-Date
    $seen = [System.Collections.Generic.List[string]]::new()
    $last = ''
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    & taskkill.exe /F /PID $oldPid | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "FAILED: ${Label} - taskkill /F /PID $oldPid exited $LASTEXITCODE" }
    $deadline = (Get-Date).AddSeconds($MaxSeconds + 10)
    $restarted = $null
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        $now = Get-OsraService
        $look = if ($null -eq $now) { 'no service' } else { "$($now.State), PID $($now.ProcessId)" }
        if ($look -ne $last) { $seen.Add(("{0:N1} s: {1}" -f $stopwatch.Elapsed.TotalSeconds, $look)); $last = $look }
        if ($null -ne $now -and $now.State -eq 'Running' -and (Test-NewProcess $oldProcess (Get-ProcessName ([int]$now.ProcessId)))) {
            $restarted = $now
            break
        }
    }
    $elapsed = $stopwatch.Elapsed.TotalSeconds
    if ($null -eq $restarted) {
        try { Write-RestartEvidence -From $from -Since $stopwatch -OldPid $oldPid -Seen $seen } catch { Write-Output "the evidence is not complete: $($_.Exception.Message)" }
        throw "FAILED: ${Label} - service did not come back with a new process within $($MaxSeconds + 10) s"
    }
    Write-Output ("{0}: PID {1} -> {2} after {3:N1} s" -f $Label, $oldPid, [int]$restarted.ProcessId, $elapsed)
    if ($elapsed -lt $MinSeconds -or $elapsed -gt $MaxSeconds) {
        try { Write-RestartEvidence -From $from -Since $stopwatch -OldPid $oldPid -Seen $seen -Back } catch { Write-Output "the evidence is not complete: $($_.Exception.Message)" }
    }
    Assert-Ok "${Label}: new process and restarted not before $MinSeconds s, no later than $MaxSeconds s ($([math]::Round($elapsed, 1)) s)" ($elapsed -ge $MinSeconds -and $elapsed -le $MaxSeconds)
}

function Get-MsiVersionFromName {
    param([string]$Path)
    $name = Split-Path -Leaf $Path
    if ($name -match '^OSRA-Kids-([0-9]+\.[0-9]+\.[0-9]+)-') { return $Matches[1] }
    return ''
}

# #2287: the installer reads the Windows version from the registry, so on this disposable machine the registry can say
# another one while the installer runs. The machine's own values are back afterwards. An update of -1 means: no value.
function Invoke-AsWindows {
    param([int]$Build, [int]$Update, [scriptblock]$Do)
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $own = Get-ItemProperty -Path $key
    try {
        Set-ItemProperty -Path $key -Name 'CurrentBuild' -Value ([string]$Build)
        if ($Update -ge 0) { Set-ItemProperty -Path $key -Name 'UBR' -Value $Update -Type DWord } else { Remove-ItemProperty -Path $key -Name 'UBR' }
        return (& $Do)
    } finally {
        Set-ItemProperty -Path $key -Name 'CurrentBuild' -Value $own.CurrentBuild
        Set-ItemProperty -Path $key -Name 'UBR' -Value $own.UBR -Type DWord
    }
}

# What the service writes down about the child, and a Lock. The service makes the first one itself, and the second once a
# computer is paired, which this one is not. The others are made up here.
$childs = "$([Environment]::SystemDirectory)\config\systemprofile\AppData\Local\OSRA"; $shared = "$env:ProgramData\OSRA"
$childFiles = "$childs\agent.db", "$childs\status.json", "$shared\restrictions.json", "$shared\lock-page.json", "$shared\child-account.json"
$halfWritten = "$childs\status.json.tmp", "$shared\restrictions.json.tmp", "$shared\lock-page.json.tmp", "$shared\child-account.json.tmp"
# The Lock is for a session that no person has. The service is stopped for it, or it writes its own record over this one.
$madeUpSession = 990
function Set-ChildFiles {
    $deadline = (Get-Date).AddSeconds(60)
    while (-not (Test-Path $childFiles[0]) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 1 }
    if (-not (Test-Path $shared)) { New-Item -ItemType Directory -Path $shared | Out-Null; & icacls.exe $shared /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null }
    Stop-Service $serviceName
    if (-not (Test-Path $childFiles[1])) { [IO.File]::WriteAllText($childFiles[1], '{}') }
    [IO.File]::WriteAllText($childFiles[2], "[{`"sessionId`":$madeUpSession,`"locked`":true}]"); [IO.File]::WriteAllText($childFiles[3], '{}'); [IO.File]::WriteAllText($childFiles[4], 'S-1-5-21-1-2-3-1001')
    Start-Service $serviceName
    foreach ($file in $halfWritten) { [IO.File]::WriteAllText($file, 'half') }
    $there = @($childFiles + $halfWritten | Where-Object { Test-Path $_ })
    Assert-Ok "the check itself: all nine files about the child are there, and the Lock ($(($there | Split-Path -Leaf) -join ', '))" ($there.Count -eq 9 -and (Test-MadeUpLock))
}
# The service may write the record again, so what counts is the session and its Lock, not the letters.
function Test-MadeUpLock {
    $record = if (Test-Path $childFiles[2]) { [IO.File]::ReadAllText($childFiles[2]) | ConvertFrom-Json } else { @() }
    return @($record | Where-Object { $_.sessionId -eq $madeUpSession -and $_.locked -eq $true }).Count -eq 1
}
function Assert-ChildFilesGone([string]$What) {
    $left = @($childs, $shared | Where-Object { Test-Path $_ } | ForEach-Object { $_; Get-ChildItem $_ -Recurse -Force | ForEach-Object FullName })
    Assert-Ok "${What}: nothing about the child is left ($($left -join ', '))" (@($childFiles + $halfWritten + "$childs\agent.db-wal" + "$childs\agent.db-shm" + "$childs\agent.db-journal" | Where-Object { Test-Path $_ }).Count -eq 0 -and -not (Test-Path $childs))
    Assert-Ok "${What}: the mark of this start of Windows is gone" (-not (Test-Path 'HKLM:\SOFTWARE\OSRA\ThisStart'))
}

function Assert-RefusedForOldWindows {
    param([string]$What, [int]$Code, [string]$Log, [string]$Numbers)
    $text = Get-Content -Path $Log -Raw
    Assert-Ok "$What is refused (exit $Code)" ($Code -eq 1603)
    Assert-Ok "$What says what to do" ($text.Contains('Update Windows first') -and $text.Contains('OSRA Kids needs Windows 11, or Windows 10 with all its updates. Open Windows Update, install everything it offers, then start this installer again.'))
    Assert-Ok "$What has the numbers in its log ($Numbers)" ($text -match "OSRAWINDOWSBUILD property.*'$($Numbers.Split('.')[0])'")
}

# --- 0. The recovery predicate, with its negative cases ---------------------------------------
Invoke-RecoverySelfTest
Assert-NewProcessSelfTest

# --- 0b. A Windows that is too old is refused, and nothing is left on the computer (#2287) ----
# Mutants: accept 22H2 without its updates; accept an older Windows with a high update number; accept a missing number;
# compare the update numbers only as text; refuse the limit itself; refuse Windows 11.
foreach ($old in @(19045, 6455), @(19045, 1865), @(19045, -1), @(19044, 6456), @(19041, 9999), @(20348, 6456), @(21999, 6456)) {
    $name = "$($old[0]).$($old[1])"
    $log = Join-Path $LogDir "windows-$name.log"
    $code = Invoke-AsWindows -Build $old[0] -Update $old[1] -Do { Invoke-Msi -MsiArguments @('/i', $msi, '/qn', '/norestart', '/l*v', $log) }
    Assert-RefusedForOldWindows -What "an installation on Windows $name" -Code $code -Log $log -Numbers $name
    Assert-Ok "Windows ${name}: nothing is left behind" ($null -eq (Get-OsraService) -and -not (Test-Path $installDir) -and $null -eq (Get-ArpEntry))
}
foreach ($good in @(19045, 6456), @(19045, 10000), @(22000, 1)) {
    $name = "$($good[0]).$($good[1])"
    $code = Invoke-AsWindows -Build $good[0] -Update $good[1] -Do { Invoke-Msi -MsiArguments @('/i', $msi, '/qn', '/norestart', '/l*v', (Join-Path $LogDir "windows-$name.log")) }
    $running = Wait-ServiceState -State 'Running'
    Assert-Ok "OSRA installs on Windows $name and its service runs (exit $code)" ($code -in 0, 3010 -and $null -ne $running -and $running.State -eq 'Running')
    $code = Invoke-Msi -MsiArguments @('/x', $msi, '/qn', '/norestart')
    $deadline = (Get-Date).AddSeconds(60)
    while ($null -ne (Get-OsraService) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 1 }
    Assert-Ok "and is removed again (exit $code)" ($code -in 0, 3010 -and $null -eq (Get-OsraService))
}

# --- 1. Fresh install of the current MSI, without pairing -------------------------------------
$installLog = Join-Path $LogDir 'install.log'
$installCode = Invoke-Msi -MsiArguments @('/i', $msi, '/qn', '/norestart', '/l*v', $installLog)
if ($installCode -ne 0 -and $installCode -ne 3010) {
    throw "msiexec install failed with $installCode; log: $installLog"
}
Write-Output "PASS: msiexec install exited $installCode"

$svc = Wait-ServiceState -State 'Running'
Assert-Ok "service '$serviceName' is installed" ($null -ne (Get-OsraService))
Assert-Ok "service '$serviceName' is running after a fresh install without pairing" ($null -ne $svc -and $svc.State -eq 'Running')
Assert-Ok "service '$serviceName' starts automatically" ($svc.StartMode -eq 'Auto')
Assert-Ok "service '$serviceName' runs as LocalSystem" ($svc.StartName -match '^(LocalSystem|NT AUTHORITY\\SYSTEM)$')

Assert-ServiceRecovery
# Windows must act on the stored value: end the process the hard way twice and time SCM's restarts.
Stop-ServiceHardAndWaitForNewProcess -MinSeconds 15 -MaxSeconds 30 -Label 'first crash (15 s restart)'
Stop-ServiceHardAndWaitForNewProcess -MinSeconds 60 -MaxSeconds 90 -Label 'second crash (60 s restart)'
if ($FourCrashes) {
    Stop-ServiceHardAndWaitForNewProcess -MinSeconds 300 -MaxSeconds 330 -Label 'third crash (300 s restart)'
    $fourth = Get-Date
    & taskkill.exe /F /PID (Get-OsraService).ProcessId | Out-Null
    # Windows writes 7031 when it will restart a service, and 7034 when it will not.
    $event7034 = $null
    $deadline = $fourth.AddSeconds(30)
    while ($null -eq $event7034 -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 1
        $event7034 = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 7034; StartTime = $fourth.AddSeconds(-2) } -ErrorAction SilentlyContinue |
            Where-Object { $_.Message -match [regex]::Escape($serviceName) } | Select-Object -First 1
    }
    Assert-Ok "fourth crash: Windows says that it will not start the service again ($(if ($event7034) { $event7034.Message }))" ($null -ne $event7034)
    Assert-Ok 'fourth crash: the service is stopped' ((Get-OsraService).State -eq 'Stopped')
    Start-Service -Name $serviceName
}

$expectedPayload = Get-ExpectedPayload -Root $publish
$installedPayload = Get-InstalledPayload
Assert-Ok "installed payload file count equals the publish folder ($($expectedPayload.Count) files)" ($installedPayload.Count -eq $expectedPayload.Count -and $expectedPayload.Count -gt 0)
$missing = @($expectedPayload | Where-Object { $installedPayload -notcontains $_ })
$extra = @($installedPayload | Where-Object { $expectedPayload -notcontains $_ })
if ($missing.Count -gt 0) { Write-Output ("missing from install: {0}" -f ($missing -join ', ')) }
if ($extra.Count -gt 0) { Write-Output ("extra in install: {0}" -f ($extra -join ', ')) }
Assert-Ok 'every published file is installed (no missing, no extra)' ($missing.Count -eq 0 -and $extra.Count -eq 0)

$arp = Get-ArpEntry
Assert-Ok "Windows' list of apps shows 'OSRA Kids'" ($null -ne $arp)
$msiVersion = Get-MsiVersionFromName -Path $msi
if (-not [string]::IsNullOrWhiteSpace($msiVersion)) {
    Assert-Ok "Windows' list of apps records version $msiVersion" ((Get-ArpVersion) -eq $msiVersion)
} else {
    Assert-Ok "Windows' list of apps records a version" (-not [string]::IsNullOrWhiteSpace((Get-ArpVersion)))
}

$shortcut = Join-Path ([Environment]::GetFolderPath('CommonStartMenu')) 'Programs\OSRA Kids\OSRA Kids.lnk'
Assert-Ok 'Start menu shortcut OSRA Kids is present' (Test-Path -Path $shortcut -PathType Leaf)
Assert-Ok 'reset-proxy.bat is not installed by the package' (-not (Test-Path -Path (Join-Path $installDir 'reset-proxy.bat')))

# #2210: the app itself starts with the .NET it brings, and shows the window where a family connects the computer.
# Mutants: leave Windows Forms out of the package; end the app before it shows its window.
$app = Start-Process -FilePath (Join-Path $installDir 'OSRA.exe') -PassThru
$deadline = (Get-Date).AddSeconds(30)
do {
    Start-Sleep -Milliseconds 500
    $app.Refresh()
} while (-not $app.HasExited -and $app.MainWindowHandle -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline)
$appState = if ($app.HasExited) { "ended with code $($app.ExitCode)" } else { "window '$($app.MainWindowTitle)'" }
$appWindow = -not $app.HasExited -and $app.MainWindowHandle -ne [IntPtr]::Zero
if (-not $app.HasExited) { $app.Kill(); $app.WaitForExit() }
Assert-Ok "the installed OSRA.exe starts and shows its window ($appState)" $appWindow

# A standard account repair (msiexec /fa) must be refused, and the recovery step must not run on repair:
# the stored FailureActions value and sc qfailure stay exactly as installed.
$probeUser = 'OsraMsiProbe'
$plainProbePassword = 'Osra-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + 'A1!'
$secureProbePassword = ConvertTo-SecureString -String $plainProbePassword -AsPlainText -Force
$probeCreated = $false
$createDetails = ''
try {
    $existingProbe = Get-LocalUser -Name $probeUser -ErrorAction SilentlyContinue
    if ($null -ne $existingProbe) { Remove-LocalUser -Name $probeUser -ErrorAction Stop }
    New-LocalUser -Name $probeUser -Password $secureProbePassword -PasswordNeverExpires -AccountNeverExpires -ErrorAction Stop | Out-Null
    $probeCreated = $true
} catch {
    $createDetails = "New-LocalUser: $($_.Exception.Message)"
    $netOut = & net.exe user $probeUser $plainProbePassword /add /expires:never /passwordchg:no 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0) { $probeCreated = $true } else { $createDetails = "$createDetails; net user exit $LASTEXITCODE : $netOut" }
}
if (-not $probeCreated) {
    throw "FAILED: could not create the temporary standard account for the repair row ($createDetails)"
}
try {
    $repairLog = Join-Path $LogDir 'repair-standard-account.log'
    $productCode = [string](Get-ArpEntry).PSChildName
    if ($productCode -notmatch '^\{[0-9A-Fa-f-]{36}\}$') {
        throw "FAILED: could not read the installed product code for the repair row (got '$productCode')"
    }
    $probeCred = New-Object System.Management.Automation.PSCredential($probeUser, $secureProbePassword)
    # Start the repair with the product code so Windows uses its own stored copy, not the MSI file path.
    $repairProc = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/fa', $productCode, '/qn', '/norestart', '/l*v', $repairLog) -Credential $probeCred -LoadUserProfile -Wait -PassThru -NoNewWindow
    Write-Output ("standard-account repair by product code {0}: exit code {1}" -f $productCode, $repairProc.ExitCode)
    if (Test-Path -Path $repairLog -PathType Leaf) {
        Write-Output '--- last lines of the repair log ---'
        Get-Content -Path $repairLog -Tail 15 | ForEach-Object { Write-Output $_ }
    } else {
        Write-Output 'repair log was not written'
    }
    $notFoundCodes = @(1605, 1608, 1612, 1619)
    Assert-Ok "the repair did not fail because the file or product was not found (exit $($repairProc.ExitCode))" ($notFoundCodes -notcontains $repairProc.ExitCode)
    $postRepairSvc = Get-OsraService
    Assert-Ok "service '$serviceName' is still running after the repair attempt" ($null -ne $postRepairSvc -and $postRepairSvc.State -eq 'Running')
} finally {
    try { Remove-LocalUser -Name $probeUser -ErrorAction Stop } catch { & net.exe user $probeUser /delete 2>&1 | Out-Null }
}
Assert-ServiceRecovery

# --- 2. Uninstall the fresh installation ------------------------------------------------------
# Mutants: leave one of the files behind, also a half-written one; look for them in the folder of the person who removes OSRA.
Set-ChildFiles
$uninstallLog = Join-Path $LogDir 'uninstall.log'
$uninstallCode = Invoke-Msi -MsiArguments @('/x', $msi, '/qn', '/norestart', '/l*v', $uninstallLog)
if ($uninstallCode -ne 0 -and $uninstallCode -ne 3010) {
    throw "msiexec uninstall failed with $uninstallCode; log: $uninstallLog"
}
Write-Output "PASS: msiexec uninstall exited $uninstallCode"

$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline) {
    if ($null -eq (Get-OsraService) -and -not (Test-Path -Path (Join-Path $installDir 'OSRA.Service.exe'))) { break }
    Start-Sleep -Seconds 2
}
Assert-Ok "service '$serviceName' is removed" ($null -eq (Get-OsraService))
Assert-Ok "the service registry key 'Services\$serviceName' is gone after removal" (-not (Test-Path -Path $serviceKey))
Assert-Ok 'installed executables are removed' (-not (Test-Path -Path (Join-Path $installDir 'OSRA.Service.exe')))
Assert-Ok "Windows' list of apps no longer shows 'OSRA Kids'" ($null -eq (Get-ArpEntry))
Assert-Ok 'Start menu shortcut is removed' (-not (Test-Path -Path $shortcut))
Assert-ChildFilesGone 'a removal'

# --- 3. Update from an older version: service runs the new files, pairing data kept -----------
if (-not [string]::IsNullOrWhiteSpace($OldMsiPath)) {
    $oldMsi = (Resolve-Path -Path $OldMsiPath).Path
    $oldVersion = Get-MsiVersionFromName -Path $oldMsi
    $oldInstallLog = Join-Path $LogDir 'update-old-install.log'
    $oldCode = Invoke-Msi -MsiArguments @('/i', $oldMsi, '/qn', '/norestart', '/l*v', $oldInstallLog)
    if ($oldCode -ne 0 -and $oldCode -ne 3010) {
        throw "msiexec install of the older MSI failed with $oldCode; log: $oldInstallLog"
    }
    Write-Output "PASS: older MSI installed (exit $oldCode)"
    $oldSvc = Wait-ServiceState -State 'Running'
    Assert-Ok "service '$serviceName' is running after the older install" ($null -ne $oldSvc -and $oldSvc.State -eq 'Running')
    if (-not [string]::IsNullOrWhiteSpace($oldVersion)) {
        Assert-Ok "older version $oldVersion is recorded before the update" ((Get-ArpVersion) -eq $oldVersion)
    }

    # #626 (leads 8087955081, 8087889331): the two input builds must really differ before the upgrade starts, and the
    # three published programs must carry the same new build.
    $newBuilds = Get-ProgramBuilds -Directory $publish
    $oldBuildsBefore = Get-ProgramBuilds -Directory $installDir
    Assert-Ok "the three published programs carry the same new build (agent $($newBuilds.Agent), OSRA.exe $($newBuilds.TrayExe), OSRA.Service.exe $($newBuilds.ServiceExe))" ($newBuilds.Agent -gt 0 -and $newBuilds.Agent -eq $newBuilds.TrayExe -and $newBuilds.Agent -eq $newBuilds.ServiceExe)
    Assert-Ok "the older installed programs differ from the new build before the upgrade (old agent $($oldBuildsBefore.Agent), OSRA.exe $($oldBuildsBefore.TrayExe), OSRA.Service.exe $($oldBuildsBefore.ServiceExe) vs new $($newBuilds.Agent))" ($oldBuildsBefore.Agent -ne $newBuilds.Agent -and $oldBuildsBefore.TrayExe -ne $newBuilds.TrayExe -and $oldBuildsBefore.ServiceExe -ne $newBuilds.ServiceExe)

    # #626 (Codex 8088751810): the normally packaged MSIs (no -Version override) carry ProductVersion major.minor.<build>
    # from the shared build number; that is the same string a manifest for that build must say (UpdateManifest: three
    # parts, third == build), so the updater's WrongPackage check passes for the real package.
    $newMsiVersion = Get-MsiProductVersion -Path $msi
    $oldMsiVersion = Get-MsiProductVersion -Path $oldMsi
    $expectedNewMsi = "0.1.$($newBuilds.Agent)"
    $expectedOldMsi = "0.1.$($oldBuildsBefore.Agent)"
    Write-Output "MSI PRODUCT VERSION: older $oldMsiVersion (expected $expectedOldMsi), new $newMsiVersion (expected $expectedNewMsi; the manifest version for build $($newBuilds.Agent))"
    Assert-Ok "the new MSI ProductVersion $newMsiVersion is major.minor.<build> = $expectedNewMsi, the version a manifest for build $($newBuilds.Agent) must carry" ($newMsiVersion -eq $expectedNewMsi)
    Assert-Ok "the older MSI ProductVersion $oldMsiVersion is major.minor.<build> = $expectedOldMsi" ($oldMsiVersion -eq $expectedOldMsi)
    Assert-Ok "the older MSI ProductVersion $oldMsiVersion is lower than the new $newMsiVersion" ([version]$oldMsiVersion -lt [version]$newMsiVersion)
    $newTrayFileVersion = [System.Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $publish 'OSRA.exe')).FileVersion
    $newServiceFileVersion = [System.Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $publish 'OSRA.Service.exe')).FileVersion
    $newAgentVersionText = [System.Reflection.AssemblyName]::GetAssemblyName((Join-Path $publish 'OSRA.Agent.dll')).Version.ToString()
    $expectedFileVersion = "$expectedNewMsi.$($newBuilds.Agent)"
    Assert-Ok "the published files carry major.minor.<build>.<build> = $expectedFileVersion (OSRA.exe $newTrayFileVersion, OSRA.Service.exe $newServiceFileVersion, OSRA.Agent.dll $newAgentVersionText)" ($newTrayFileVersion -eq $expectedFileVersion -and $newServiceFileVersion -eq $expectedFileVersion -and $newAgentVersionText -eq $expectedFileVersion)

    $changedPath = Join-Path $installDir $OldChangedFile
    $oldOnlyPath = Join-Path $installDir $OldOnlyFile
    Assert-Ok "older package installed the probe file $OldChangedFile" (Test-Path -Path $changedPath -PathType Leaf)
    $oldChangedHash = (Get-FileHash -Path $changedPath -Algorithm SHA256).Hash
    $newChangedHash = (Get-FileHash -Path (Join-Path $publish $OldChangedFile) -Algorithm SHA256).Hash
    Assert-Ok "the probe file differs between the older and the new package" ($oldChangedHash -ne $newChangedHash)
    Assert-Ok "older package installed its extra file $OldOnlyFile" (Test-Path -Path $oldOnlyPath -PathType Leaf)

    $configPath = Join-Path $installDir 'agent.config.json'
    [System.IO.File]::WriteAllText($configPath, '{"probe":"kept-across-update"}')
    $configHash = (Get-FileHash -Path $configPath -Algorithm SHA256).Hash

    # #2287. Mutant: ask for the Windows version after the older OSRA has been stopped or removed.
    $beforeRefusal = [int](Get-OsraService).ProcessId
    $refusedLog = Join-Path $LogDir 'update-refused.log'
    $refusedCode = Invoke-AsWindows -Build 19045 -Update 6455 -Do { Invoke-Msi -MsiArguments @('/i', $msi, '/qn', '/norestart', '/l*v', $refusedLog) }
    Assert-RefusedForOldWindows -What 'an update on a Windows that is too old' -Code $refusedCode -Log $refusedLog -Numbers '19045.6455'
    $afterRefusal = Get-OsraService
    Assert-Ok 'the older OSRA was not even stopped: its service has the same process' ($null -ne $afterRefusal -and $afterRefusal.State -eq 'Running' -and [int]$afterRefusal.ProcessId -eq $beforeRefusal)
    Assert-Ok 'the older OSRA is still the installed one, with its files and its pairing' ((Get-ArpVersion) -eq $oldVersion -and (Test-Path -Path $oldOnlyPath -PathType Leaf) -and
        (Get-FileHash -Path $changedPath -Algorithm SHA256).Hash -eq $oldChangedHash -and (Get-FileHash -Path $configPath -Algorithm SHA256).Hash -eq $configHash)

    # Mutants: take the files in an update too; empty the record of the Lock. The time of making tells a kept file of the service from a new one.
    Set-ChildFiles
    $made = (Get-Item $childFiles[0]).CreationTimeUtc
    $updateLog = Join-Path $LogDir 'update-install.log'
    $updateCode = Invoke-Msi -MsiArguments @('/i', $msi, '/qn', '/norestart', '/l*v', $updateLog)
    if ($updateCode -ne 0 -and $updateCode -ne 3010) {
        throw "msiexec update failed with $updateCode; log: $updateLog"
    }
    Write-Output "PASS: msiexec update exited $updateCode"

    $newSvc = Wait-ServiceState -State 'Running'
    Assert-Ok "service '$serviceName' is running after the update, with no restart needed" ($null -ne $newSvc -and $newSvc.State -eq 'Running')
    Assert-Ok "service '$serviceName' still runs as LocalSystem after the update" ($newSvc.StartName -match '^(LocalSystem|NT AUTHORITY\\SYSTEM)$')
    Assert-ServiceRecovery
    Assert-Ok 'an update keeps the record about the child' ((Test-Path $childFiles[0]) -and (Get-Item $childFiles[0]).CreationTimeUtc -eq $made)
    Assert-Ok "an update keeps a Lock, and the child's account" ((Test-MadeUpLock) -and (Test-Path $childFiles[3]) -and [IO.File]::ReadAllText($childFiles[4]) -eq 'S-1-5-21-1-2-3-1001')
    if (-not [string]::IsNullOrWhiteSpace($msiVersion)) {
        Assert-Ok "Windows' list of apps records the new version $msiVersion" ((Get-ArpVersion) -eq $msiVersion)
    }
    $afterPayload = @(Get-InstalledPayload | Where-Object { $_ -ne 'agent.config.json' })
    $missingAfter = @($expectedPayload | Where-Object { $afterPayload -notcontains $_ })
    $extraAfter = @($afterPayload | Where-Object { $expectedPayload -notcontains $_ })
    Assert-Ok "the new version's payload is installed after the update ($($expectedPayload.Count) files)" ($missingAfter.Count -eq 0 -and $extraAfter.Count -eq 0)
    Assert-Ok 'pairing/config file in the install folder survives the update unchanged' ((Test-Path -Path $configPath) -and ((Get-FileHash -Path $configPath -Algorithm SHA256).Hash -eq $configHash))
    $changedAfterHash = (Get-FileHash -Path $changedPath -Algorithm SHA256).Hash
    Assert-Ok "the probe file kept its path and now holds the new package content ($OldChangedFile)" ((Test-Path -Path $changedPath -PathType Leaf) -and ($changedAfterHash -eq $newChangedHash))
    Assert-Ok "the file present only in the older package is gone after the update ($OldOnlyFile)" (-not (Test-Path -Path $oldOnlyPath))
    Assert-Ok 'reset-proxy.bat is not installed by the package after the update' (-not (Test-Path -Path (Join-Path $installDir 'reset-proxy.bat')))

    # #626 (lead 8087955081 point 4): with two really different builds, after the update all three installed files must
    # carry the new number — here it shows whether Windows Installer really replaces OSRA.exe and OSRA.Service.exe too.
    $afterBuilds = Get-ProgramBuilds -Directory $installDir
    Write-Output "UPDATE BUILDS: old agent $($oldBuildsBefore.Agent) / OSRA.exe $($oldBuildsBefore.TrayExe) / OSRA.Service.exe $($oldBuildsBefore.ServiceExe) -> new $($newBuilds.Agent) / $($newBuilds.TrayExe) / $($newBuilds.ServiceExe) -> installed $($afterBuilds.Agent) / $($afterBuilds.TrayExe) / $($afterBuilds.ServiceExe)"
    Assert-Ok "after the update OSRA.exe carries the new build $($newBuilds.TrayExe) (installed $($afterBuilds.TrayExe))" ($afterBuilds.TrayExe -eq $newBuilds.TrayExe)
    Assert-Ok "after the update OSRA.Service.exe carries the new build $($newBuilds.ServiceExe) (installed $($afterBuilds.ServiceExe))" ($afterBuilds.ServiceExe -eq $newBuilds.ServiceExe)
    Assert-Ok "after the update OSRA.Agent.dll carries the new build $($newBuilds.Agent) (installed $($afterBuilds.Agent))" ($afterBuilds.Agent -eq $newBuilds.Agent)

    # #626 (leads 8086921417 point 3, 8087955081; Codex 8087889331): the update run where somebody starts OSRA.exe from
    # the install folder while the update is under way. Windows Installer cannot be made to lose this race on purpose,
    # so this row starts OSRA.exe repeatedly during one older -> new update and writes down: the msiexec exit code, the
    # builds of the three programs (OSRA.Agent.dll assembly revision, OSRA.exe and OSRA.Service.exe FileVersion
    # revision), and which tray process runs afterwards. A file still in use makes msiexec return 3010 and schedule it
    # for the next restart; the updater's handling of 3010 is the row in WindowsUpdate626Tests. When msiexec returns 0
    # all three installed files must carry the new build; the row fails if the update leaves no usable service.
    $relaunchSetupLog = Join-Path $LogDir 'relaunch-old-install.log'
    $gone = Invoke-Msi -MsiArguments @('/x', $msi, '/qn', '/norestart')
    $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
        if ($null -eq (Get-OsraService) -and -not (Test-Path -Path (Join-Path $installDir 'OSRA.Service.exe'))) { break }
        Start-Sleep -Seconds 1
    }
    $relaunchOldCode = Invoke-Msi -MsiArguments @('/i', $oldMsi, '/qn', '/norestart', '/l*v', $relaunchSetupLog)
    Assert-Ok "the older MSI is installed again for the OSRA.exe-during-update row (exit $relaunchOldCode)" ($relaunchOldCode -in 0, 3010)
    $null = Wait-ServiceState -State 'Running'
    $relaunchOldBuilds = Get-ProgramBuilds -Directory $installDir
    $relaunchNewBuilds = Get-ProgramBuilds -Directory $publish
    Assert-Ok "the OSRA.exe-during-update row starts from two really different builds (old agent $($relaunchOldBuilds.Agent) / exe $($relaunchOldBuilds.TrayExe) / service $($relaunchOldBuilds.ServiceExe), new $($relaunchNewBuilds.Agent) / $($relaunchNewBuilds.TrayExe) / $($relaunchNewBuilds.ServiceExe))" ($relaunchOldBuilds.Agent -ne $relaunchNewBuilds.Agent -and $relaunchOldBuilds.TrayExe -ne $relaunchNewBuilds.TrayExe -and $relaunchOldBuilds.ServiceExe -ne $relaunchNewBuilds.ServiceExe)
    $relaunchLog = Join-Path $LogDir 'update-relaunch.log'
    $updateProc = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$relaunchLog`"") -PassThru -WindowStyle Hidden
    $startedPids = New-Object System.Collections.Generic.List[int]
    $attempts = 0
    $deadline = (Get-Date).AddSeconds(180)
    while (-not $updateProc.HasExited -and (Get-Date) -lt $deadline -and $attempts -lt 12) {
        $exe = Join-Path $installDir 'OSRA.exe'
        if (Test-Path -Path $exe) {
            try {
                $attempts += 1
                $p = Start-Process -FilePath $exe -PassThru
                $startedPids.Add($p.Id)
            } catch { }
        }
        Start-Sleep -Milliseconds 250
    }
    if (-not $updateProc.HasExited) {
        if (-not $updateProc.WaitForExit(180000)) { throw 'msiexec did not finish in the OSRA.exe-during-update row' }
    }
    $relaunchCode = $updateProc.ExitCode
    $relaunchSvc = Wait-ServiceState -State 'Running'
    $trayAfter = @(Get-Process -Name 'OSRA' -ErrorAction SilentlyContinue)
    $traySummary = @($trayAfter | ForEach-Object {
        $mine = if ($startedPids -contains $_.Id) { 'started-during-update' } else { 'other' }
        "PID $($_.Id) started $($_.StartTime.ToString('HH:mm:ss')) [$mine]"
    }) -join '; '
    $relaunchInstalled = Get-ProgramBuilds -Directory $installDir
    Write-Output "RELAUNCH ROW: msiexec exit $relaunchCode; OSRA.exe start attempts $attempts (PIDs $($startedPids -join ',')); builds old agent $($relaunchOldBuilds.Agent) / OSRA.exe $($relaunchOldBuilds.TrayExe) / OSRA.Service.exe $($relaunchOldBuilds.ServiceExe) -> new $($relaunchNewBuilds.Agent) / $($relaunchNewBuilds.TrayExe) / $($relaunchNewBuilds.ServiceExe) -> installed after update agent $($relaunchInstalled.Agent) / OSRA.exe $($relaunchInstalled.TrayExe) / OSRA.Service.exe $($relaunchInstalled.ServiceExe); service $(if ($null -ne $relaunchSvc) { $relaunchSvc.State } else { 'absent' }); tray processes after: $(if ($traySummary) { $traySummary } else { 'none' })"
    Assert-Ok 'the OSRA.exe-during-update row left a running service and the installed OSRA.Agent.dll' ($null -ne $relaunchSvc -and (Test-Path -Path (Join-Path $installDir 'OSRA.Agent.dll')))
    if ($relaunchCode -eq 3010) {
        Write-Output 'RELAUNCH ROW: msiexec returned 3010 — a file in use was scheduled for the next restart (the updater then waits for the restart; see WindowsUpdate626Tests)'
    }
    if ($relaunchCode -eq 0) {
        Assert-Ok "the relaunch row ended with exit 0, so all three installed files carry the new build (agent $($relaunchInstalled.Agent), OSRA.exe $($relaunchInstalled.TrayExe), OSRA.Service.exe $($relaunchInstalled.ServiceExe); new $($relaunchNewBuilds.Agent))" ($relaunchInstalled.Agent -eq $relaunchNewBuilds.Agent -and $relaunchInstalled.TrayExe -eq $relaunchNewBuilds.TrayExe -and $relaunchInstalled.ServiceExe -eq $relaunchNewBuilds.ServiceExe)
    } else {
        Write-Output "RELAUNCH ROW: msiexec exited $relaunchCode; installed builds agent $($relaunchInstalled.Agent) / OSRA.exe $($relaunchInstalled.TrayExe) / OSRA.Service.exe $($relaunchInstalled.ServiceExe) against new $($relaunchNewBuilds.Agent) - recorded, not asserted"
    }

    $updateUninstallLog = Join-Path $LogDir 'update-uninstall.log'
    # #2287: on a Windows that is too old, OSRA can still be removed. Mutant: leave "Installed" out of the condition.
    $updateUninstallCode = Invoke-AsWindows -Build 19045 -Update 6455 -Do { Invoke-Msi -MsiArguments @('/x', $msi, '/qn', '/norestart', '/l*v', $updateUninstallLog) }
    if ($updateUninstallCode -ne 0 -and $updateUninstallCode -ne 3010) {
        throw "msiexec uninstall after the update failed with $updateUninstallCode; log: $updateUninstallLog"
    }
    Write-Output "PASS: msiexec uninstall after the update exited $updateUninstallCode"
    $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
        if ($null -eq (Get-OsraService) -and -not (Test-Path -Path (Join-Path $installDir 'OSRA.Service.exe'))) { break }
        Start-Sleep -Seconds 2
    }
    Assert-Ok "service '$serviceName' is removed after the update run" ($null -eq (Get-OsraService))
    Assert-Ok "the service registry key 'Services\$serviceName' is gone after the update removal" (-not (Test-Path -Path $serviceKey))
    Assert-Ok "Windows' list of apps no longer shows 'OSRA Kids' after the update run" ($null -eq (Get-ArpEntry))
    # #1133. Mutants: leave the file behind; delete it in an update too (the row above, "survives the update", is red then).
    Assert-Ok 'a removal takes the pairing file with it' (-not (Test-Path -Path $configPath))
    Assert-ChildFilesGone 'a removal after an update'
}

Write-Output 'MSI lifecycle test finished.'
