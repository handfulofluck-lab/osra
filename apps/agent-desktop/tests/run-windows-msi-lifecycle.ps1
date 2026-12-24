<#
.SYNOPSIS
Installs the unsigned per-machine "OSRA Kids" MSI on a clean Windows runner and checks every product claim:
fresh install with the service running without pairing, the exact service recovery sequence, the full payload,
the visible name, then an update from an older version that keeps pairing data and runs the new files, then a
clean uninstall. Run only on a disposable runner (CI windows-latest); it changes Program Files and services.
#625 acceptance rows.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$MsiPath,

    [Parameter(Mandatory = $true)][string]$PublishDir,

    [string]$OldMsiPath = '',

    [string]$LogDir = ''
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
$installDir = Join-Path $env:ProgramFiles 'OSRA'
$expectedRecovery = @('restart/15000', 'restart/60000', 'restart/300000', 'none')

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

# --- ADR-0072 section 6 recovery-sequence parser and its negative cases ------------------------
function Get-RecoveryConfig {
    param([string[]]$Lines)
    $reset = $null
    $actions = @()
    foreach ($line in $Lines) {
        if ($line -match 'RESET_PERIOD.*:\s*(\d+)') { $reset = [int]$Matches[1] }
        if ($line -match 'RESTART\s*--\s*DELAY:\s*(\d+)\s*milliseconds') { $actions += "restart/$($Matches[1])" }
        elseif ($line -match 'REBOOT\s*--') { $actions += 'reboot' }
        elseif ($line -match 'RUN\s*--\s*COMMAND') { $actions += 'run' }
        elseif ($line -match '(?:^|\s)NONE\s*$') { $actions += 'none' }
    }
    return @{ Reset = $reset; Actions = $actions }
}

function Test-RecoveryConfig {
    param([string[]]$Lines)
    $cfg = Get-RecoveryConfig -Lines $Lines
    if ($cfg.Reset -ne 86400) { return $false }
    if ($cfg.Actions.Count -ne $expectedRecovery.Count) { return $false }
    for ($i = 0; $i -lt $expectedRecovery.Count; $i++) {
        if ($cfg.Actions[$i] -ne $expectedRecovery[$i]) { return $false }
    }
    return $true
}

function Invoke-RecoverySelfTest {
    $resetLine = '        RESET_PERIOD (in seconds)    : 86400'
    $cases = @(
        @{ Name = 'intended sequence (15, 60, 300 s, explicit NONE) passes';
           Lines = @($resetLine, '  FAILURE_ACTIONS : RESTART -- DELAY: 15000 milliseconds', '                    RESTART -- DELAY: 60000 milliseconds', '                    RESTART -- DELAY: 300000 milliseconds', '                    NONE'); Expected = $true },
        @{ Name = 'missing terminal stop is rejected';
           Lines = @($resetLine, '  FAILURE_ACTIONS : RESTART -- DELAY: 15000 milliseconds', '                    RESTART -- DELAY: 60000 milliseconds', '                    RESTART -- DELAY: 300000 milliseconds'); Expected = $false },
        @{ Name = 'extra restart before the stop is rejected';
           Lines = @($resetLine, '  FAILURE_ACTIONS : RESTART -- DELAY: 15000 milliseconds', '                    RESTART -- DELAY: 60000 milliseconds', '                    RESTART -- DELAY: 300000 milliseconds', '                    RESTART -- DELAY: 300000 milliseconds', '                    NONE'); Expected = $false },
        @{ Name = 'swapped delays are rejected';
           Lines = @($resetLine, '  FAILURE_ACTIONS : RESTART -- DELAY: 60000 milliseconds', '                    RESTART -- DELAY: 15000 milliseconds', '                    RESTART -- DELAY: 300000 milliseconds', '                    NONE'); Expected = $false },
        @{ Name = 'three identical 5 s delays are rejected';
           Lines = @($resetLine, '  FAILURE_ACTIONS : RESTART -- DELAY: 5000 milliseconds', '                    RESTART -- DELAY: 5000 milliseconds', '                    RESTART -- DELAY: 5000 milliseconds', '                    NONE'); Expected = $false }
    )
    foreach ($case in $cases) {
        $actual = Test-RecoveryConfig -Lines $case.Lines
        Assert-Ok "recovery self-test: $($case.Name)" ($actual -eq $case.Expected)
    }
}

function Get-MsiVersionFromName {
    param([string]$Path)
    $name = Split-Path -Leaf $Path
    if ($name -match '^OSRA-Kids-([0-9]+\.[0-9]+\.[0-9]+)-') { return $Matches[1] }
    return ''
}

# --- 0. The recovery predicate, with its negative cases ---------------------------------------
Invoke-RecoverySelfTest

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

$failureLines = @(& sc.exe qfailure $serviceName | ForEach-Object { [string]$_ })
$recoveryCfg = Get-RecoveryConfig -Lines $failureLines
if (-not (Test-RecoveryConfig -Lines $failureLines)) {
    Write-Output ('--- sc qfailure output ---')
    $failureLines | ForEach-Object { Write-Output $_ }
    Write-Output ("parsed: reset={0} actions={1}" -f $recoveryCfg.Reset, ($recoveryCfg.Actions -join ','))
}
Assert-Ok "service '$serviceName' recovery sequence is exactly restart/15000, restart/60000, restart/300000, none" (Test-RecoveryConfig -Lines $failureLines)
Assert-Ok "service '$serviceName' failure-free reset period is 86,400 seconds" ($recoveryCfg.Reset -eq 86400)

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

# --- 2. Uninstall the fresh installation ------------------------------------------------------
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
Assert-Ok 'installed executables are removed' (-not (Test-Path -Path (Join-Path $installDir 'OSRA.Service.exe')))
Assert-Ok "Windows' list of apps no longer shows 'OSRA Kids'" ($null -eq (Get-ArpEntry))
Assert-Ok 'Start menu shortcut is removed' (-not (Test-Path -Path $shortcut))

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

    $configPath = Join-Path $installDir 'agent.config.json'
    [System.IO.File]::WriteAllText($configPath, '{"probe":"kept-across-update"}')
    $configHash = (Get-FileHash -Path $configPath -Algorithm SHA256).Hash

    $updateLog = Join-Path $LogDir 'update-install.log'
    $updateCode = Invoke-Msi -MsiArguments @('/i', $msi, '/qn', '/norestart', '/l*v', $updateLog)
    if ($updateCode -ne 0 -and $updateCode -ne 3010) {
        throw "msiexec update failed with $updateCode; log: $updateLog"
    }
    Write-Output "PASS: msiexec update exited $updateCode"

    $newSvc = Wait-ServiceState -State 'Running'
    Assert-Ok "service '$serviceName' is running after the update, with no restart needed" ($null -ne $newSvc -and $newSvc.State -eq 'Running')
    Assert-Ok "service '$serviceName' still runs as LocalSystem after the update" ($newSvc.StartName -match '^(LocalSystem|NT AUTHORITY\\SYSTEM)$')
    $failureAfterUpdate = @(& sc.exe qfailure $serviceName | ForEach-Object { [string]$_ })
    Assert-Ok 'recovery sequence survives the update unchanged' (Test-RecoveryConfig -Lines $failureAfterUpdate)
    if (-not [string]::IsNullOrWhiteSpace($msiVersion)) {
        Assert-Ok "Windows' list of apps records the new version $msiVersion" ((Get-ArpVersion) -eq $msiVersion)
    }
    $afterPayload = @(Get-InstalledPayload | Where-Object { $_ -ne 'agent.config.json' })
    $missingAfter = @($expectedPayload | Where-Object { $afterPayload -notcontains $_ })
    $extraAfter = @($afterPayload | Where-Object { $expectedPayload -notcontains $_ })
    Assert-Ok "the new version's payload is installed after the update ($($expectedPayload.Count) files)" ($missingAfter.Count -eq 0 -and $extraAfter.Count -eq 0)
    Assert-Ok 'pairing/config file in the install folder survives the update unchanged' ((Test-Path -Path $configPath) -and ((Get-FileHash -Path $configPath -Algorithm SHA256).Hash -eq $configHash))

    $updateUninstallLog = Join-Path $LogDir 'update-uninstall.log'
    $updateUninstallCode = Invoke-Msi -MsiArguments @('/x', $msi, '/qn', '/norestart', '/l*v', $updateUninstallLog)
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
    Assert-Ok "Windows' list of apps no longer shows 'OSRA Kids' after the update run" ($null -eq (Get-ArpEntry))
}

Write-Output 'MSI lifecycle test finished.'
