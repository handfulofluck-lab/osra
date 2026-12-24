<#
.SYNOPSIS
Installs the unsigned per-machine "OSRA Kids" MSI on a clean Windows runner, checks the installed service,
its recovery actions, the visible name and the payload, then uninstalls it and checks the service is gone.
#625 Done-when row. Run only on a disposable runner (CI windows-latest); it changes Program Files and services.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$MsiPath,

    [string]$LogDir = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$msi = (Resolve-Path -Path $MsiPath).Path
if ([string]::IsNullOrWhiteSpace($LogDir)) {
    $LogDir = Join-Path (Split-Path -Parent $msi) 'logs'
}
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

$serviceName = 'OSRA Service'
$installDir = Join-Path $env:ProgramFiles 'OSRA'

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

function Get-ArpEntry {
    foreach ($item in @(Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue)) {
        $name = $item.PSObject.Properties['DisplayName']
        if ($null -ne $name -and $name.Value -eq 'OSRA Kids') { return $item }
    }
    return $null
}

# --- install silently -------------------------------------------------------------------------
$installLog = Join-Path $LogDir 'install.log'
$installCode = Invoke-Msi -MsiArguments @('/i', $msi, '/qn', '/norestart', '/l*v', $installLog)
if ($installCode -ne 0 -and $installCode -ne 3010) {
    throw "msiexec install failed with $installCode; log: $installLog"
}
Write-Output "PASS: msiexec install exited $installCode"

$svc = Get-OsraService
Assert-Ok "service '$serviceName' is installed" ($null -ne $svc)

try {
    Start-Service -Name $serviceName -ErrorAction Stop
} catch {
    $since = (Get-Date).AddMinutes(-5)
    Write-Output '--- recent Service Control Manager and application events ---'
    try {
        Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since } -ErrorAction Stop |
            Where-Object { $_.ProviderName -match 'Service Control Manager' -or $_.Message -match 'OSRA' } |
            Select-Object -First 10 | ForEach-Object { Write-Output ("{0} [{1}] {2}" -f $_.TimeCreated, $_.Id, $_.Message) }
    } catch { Write-Output "no system events read: $($_.Exception.Message)" }
    try {
        Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $since } -ErrorAction Stop |
            Where-Object { $_.Message -match 'OSRA' -or $_.ProviderName -match 'OSRA|\.NET Runtime' } |
            Select-Object -First 10 | ForEach-Object { Write-Output ("{0} [{1}] {2}" -f $_.TimeCreated, $_.Id, $_.Message) }
    } catch { Write-Output "no application events read: $($_.Exception.Message)" }
    throw "service '$serviceName' did not start: $($_.Exception.Message)"
}

$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline) {
    $svc = Get-OsraService
    if ($null -ne $svc -and $svc.State -eq 'Running') { break }
    Start-Sleep -Seconds 2
}
$svc = Get-OsraService
Assert-Ok "service '$serviceName' is running" ($svc.State -eq 'Running')
Assert-Ok "service '$serviceName' starts automatically" ($svc.StartMode -eq 'Auto')
Assert-Ok "service '$serviceName' runs as LocalSystem" ($svc.StartName -match '^(LocalSystem|NT AUTHORITY\\SYSTEM)$')

$failureText = (& sc.exe qfailure $serviceName | Out-String)
$restartCount = [regex]::Matches($failureText, 'RESTART').Count
Assert-Ok "service '$serviceName' has three restart recovery actions (found $restartCount)" ($restartCount -ge 3)

foreach ($file in @('OSRA.exe', 'OSRA.Service.exe', 'OSRA.Agent.dll')) {
    Assert-Ok "payload $file is installed in $installDir" (Test-Path -Path (Join-Path $installDir $file) -PathType Leaf)
}

$arp = Get-ArpEntry
Assert-Ok "Windows' list of apps shows 'OSRA Kids'" ($null -ne $arp)
$displayVersion = $arp.PSObject.Properties['DisplayVersion']
Assert-Ok "the installed version is recorded" ($null -ne $displayVersion -and -not [string]::IsNullOrWhiteSpace([string]$displayVersion.Value))

$shortcut = Join-Path ([Environment]::GetFolderPath('CommonStartMenu')) 'Programs\OSRA Kids\OSRA Kids.lnk'
Assert-Ok 'Start menu shortcut OSRA Kids is present' (Test-Path -Path $shortcut -PathType Leaf)

# --- uninstall silently -----------------------------------------------------------------------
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

Write-Output 'MSI lifecycle test finished.'
