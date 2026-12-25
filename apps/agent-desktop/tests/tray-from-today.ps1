# Trial only: an update from an installer that does not close its tray yet. Windows asks once; OK is pressed.
$ErrorActionPreference = 'Stop'
$new = (Get-ChildItem artifacts/msi/*.msi).FullName; $today = (Get-ChildItem artifacts/msi-today/*.msi).FullName
$dir = "$env:ProgramFiles\OSRA"; $logs = (New-Item -ItemType Directory -Force artifacts/logs).FullName
$database = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA\agent.db"
New-Item -ItemType Directory -Force (Split-Path $database), $dir | Out-Null
& (Resolve-Path artifacts/probe/WebFilterProbe.exe).Path $database 'ci-tray' 'example.org' 'example.com'
@{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-tray' } | ConvertTo-Json | Set-Content "$dir\agent.config.json" -Encoding utf8
Start-Process msiexec.exe -ArgumentList '/i', $today, '/qn', '/norestart' -Wait
foreach ($i in 1..60) { if (Get-Process OSRA -ErrorAction SilentlyContinue) { break }; Start-Sleep 1 }
$before = @(Get-Process OSRA).Id
$p = Start-Process msiexec.exe -ArgumentList '/i', $new, '/qb', '/norestart', '/l*v', "$logs\from-today.log" -PassThru
$null = $p.Handle; $pressed = 0
foreach ($i in 1..12) {
    if ($p.WaitForExit(10000)) { break }
    $said = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\tray-windows.ps1" -Press OK 2>&1 | Out-String
    Write-Host "after $($i * 10) s: $said"; if ($said -match 'True') { $pressed++ }
}
Write-Host "FROM TODAY: finished = $($p.HasExited), exit = $(if ($p.HasExited) { $p.ExitCode }), OK pressed $pressed times"
Start-Sleep 25
Write-Host "FROM TODAY: tray before = $before, now = $(@(Get-Process OSRA -ErrorAction SilentlyContinue).Id -join ','), service = $((Get-Service 'OSRA Service').Status)"
if (-not $p.HasExited) { Get-Process msiexec | Stop-Process -Force; Start-Sleep 5 }
$q = Start-Process msiexec.exe -ArgumentList '/x', $new, '/qb', '/norestart' -PassThru; $null = $q.Handle; $done = $q.WaitForExit(90000)
Write-Host "FROM TODAY, removal afterwards: finished = $done, exit = $(if ($done) { $q.ExitCode }), tray programs = $(@(Get-Process OSRA -ErrorAction SilentlyContinue).Count)"
