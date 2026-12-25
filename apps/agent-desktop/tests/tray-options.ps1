# Trial only: which answer makes Windows Installer stop asking, tried on the installer WITHOUT the repair.
param([string]$MsiPath, [string]$ProbeExe, [string]$LogDir)
$ErrorActionPreference = 'Stop'
$msi = (Resolve-Path $MsiPath).Path; $probe = (Resolve-Path $ProbeExe).Path; $dir = "$env:ProgramFiles\OSRA"
New-Item -ItemType Directory -Force $LogDir | Out-Null; $LogDir = (Resolve-Path $LogDir).Path
$database = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA\agent.db"
$options = [ordered]@{ 'nothing' = @(); 'control=Disable' = @('MSIRESTARTMANAGERCONTROL=Disable'); 'control=DisableShutdown' = @('MSIRESTARTMANAGERCONTROL=DisableShutdown'); 'rmshutdown=0' = @('MSIRMSHUTDOWN=0'); 'rmshutdown=2' = @('MSIRMSHUTDOWN=2') }
$n = 0
foreach ($name in $options.Keys) {
    $n++
    New-Item -ItemType Directory -Force (Split-Path $database), $dir | Out-Null
    & $probe $database 'ci-tray' 'example.org' 'example.com'
    @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-tray' } | ConvertTo-Json | Set-Content "$dir\agent.config.json" -Encoding utf8
    Start-Process msiexec.exe -ArgumentList '/i', $msi, '/qn', '/norestart' -Wait
    foreach ($i in 1..60) { if (Get-Process OSRA -ErrorAction SilentlyContinue) { break }; Start-Sleep 1 }
    $p = Start-Process msiexec.exe -ArgumentList (@('/x', $msi, '/qb', '/norestart', '/l*v', "$LogDir\option-$n.log") + $options[$name]) -PassThru
    $null = $p.Handle; $done = $p.WaitForExit(60000)
    Write-Host "OPTION ${name}: finished = $done, exit = $(if ($done) { $p.ExitCode }), tray programs = $(@(Get-Process OSRA -ErrorAction SilentlyContinue).Count)"
    Select-String "$LogDir\option-$n.log" -Pattern 'RESTART MANAGER|in use|Must reboot|1603' -ErrorAction SilentlyContinue | Select-Object -First 4 | ForEach-Object { Write-Host "   $($_.Line)" }
    if (-not $done) { Get-Process msiexec | Stop-Process -Force; Start-Sleep 5 }
    Get-Process OSRA -ErrorAction SilentlyContinue | Stop-Process -Force
    if (-not $done) { Start-Process msiexec.exe -ArgumentList '/x', $msi, '/qn', '/norestart' -Wait }
    Get-Process OSRA -ErrorAction SilentlyContinue | Stop-Process -Force
}
