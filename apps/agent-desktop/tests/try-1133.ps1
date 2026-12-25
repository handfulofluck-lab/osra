# Trial only, never merged. It deletes nothing itself: a folder that stays is renamed, so that the next case starts without one.
$ErrorActionPreference = 'Continue'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Only on a disposable GitHub runner.' }
$dir = "$env:ProgramFiles\OSRA"; $file = "$dir\agent.config.json"; $locks = "$env:ProgramData\OSRA\restrictions.json"
$logs = New-Item -ItemType Directory -Force artifacts/try
function Msi([string]$Set) { (Get-ChildItem "artifacts/$Set/*.msi").FullName }
function Run([string]$Verb, [string]$Package, [string]$Name) {
    $log = "$($logs.FullName)\$Name.log"
    $p = Start-Process msiexec.exe -ArgumentList $Verb, $Package, '/qn', '/norestart', '/l*v', $log -PassThru -Wait
    "   ${Name}: exit $($p.ExitCode)"
    Get-Content $log | Select-String 'FolderRemove\(|FolderCreate\(|RemoveFolder|PairingFolder|agent\.config' | ForEach-Object { "      $("$_".Trim())" } | Select-Object -Unique -First 25
    $known = (Get-Item 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\Folders').Property | Where-Object { $_ -like '*\OSRA*' }
    "      known to Windows Installer: $($known -join ', ')"
}
function Seed { @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-tray' } | ConvertTo-Json | Set-Content $file -Encoding utf8 }
function Folder([string]$Case, [string]$Old, [string]$New, [bool]$WithFile) {
    "=== FOLDER ${Case}"
    if ($Old) { Run '/i' (Msi $Old) "$Case-old" }
    else { Run '/i' (Msi $New) "$Case-new" }
    if ($WithFile) { Stop-Service 'OSRA Service'; Seed }
    if ($Old) { Run '/i' (Msi $New) "$Case-update"; "   pairing kept: $(Test-Path $file)" }
    Run '/x' (Msi $New) "$Case-removal"
    "RESULT ${Case}: folder still there: $(Test-Path $dir); in it: $(@(Get-ChildItem $dir -Force -ErrorAction SilentlyContinue).Name -join ', ')"
    if (Test-Path $dir) { Rename-Item $dir "OSRA-left-$Case" }
}
Folder '1-no-update-no-file' '' 'a-new' $false
Folder '2-no-update-file' '' 'a-new' $true
Folder '3-update-no-file' 'a-old' 'a-new' $false
Folder '4-update-file' 'a-old' 'a-new' $true
Folder '5-repair-no-update-file' '' 'b-new' $true
Folder '6-repair-update-file' 'b-old' 'b-new' $true
Folder '7-old-without-repair-update-file' 'a-old' 'b-new' $true

'=== STOP'
$database = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA\agent.db"
New-Item -ItemType Directory -Force (Split-Path $database) | Out-Null
& artifacts/probe/WebFilterProbe.exe $database 'ci-tray' 'example.org' 'example.com'
Run '/i' (Msi 'a-new') 'stop-install' | Out-Null
Stop-Service 'OSRA Service'; Seed
$salt = [byte[]]::new(16); [Security.Cryptography.RandomNumberGenerator]::Fill($salt)
$config = Get-Content $file -Raw | ConvertFrom-Json
$config | Add-Member parentPin "pbkdf2`$120000`$$([Convert]::ToBase64String($salt))`$$([Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)))"
$config | ConvertTo-Json | Set-Content $file -Encoding utf8
function Stop-Timed([string]$Case, [bool]$Lock, [double]$After) {
    ConvertTo-Json -AsArray @(@{ sessionId = 0; locked = $Lock }) | Set-Content $locks -Encoding utf8
    $begin = Get-Date
    Start-Service 'OSRA Service'; Start-Sleep -Milliseconds ([int]($After * 1000))
    $id = (Get-CimInstance Win32_Service -Filter "Name='OSRA Service'").ProcessId
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & sc.exe stop 'OSRA Service' | Out-Null
    $asked = $false
    while ((Get-Service 'OSRA Service').Status -ne 'Stopped' -and $watch.Elapsed.TotalSeconds -lt 60) {
        if (-not $asked -and $watch.Elapsed.TotalSeconds -gt 6) {
            $asked = $true; "--- stacks, $Case"
            & artifacts/stack/dotnet-stack.exe report -p $id | Select-String 'Thread|OSRA|FamilyShield|Pipes|WaitHandle|Monitor|Management' | Select-Object -First 150
        }
        Start-Sleep -Milliseconds 100
    }
    "RESULT stop ${Case}: $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s"
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $begin } -ErrorAction SilentlyContinue | Where-Object ProviderName -match 'OSRA|NET Runtime' |
        ForEach-Object { "      $($_.TimeCreated.ToString('HH:mm:ss')) $($_.LevelDisplayName): $(($_.Message -replace '\s+', ' '))" } |
        ForEach-Object { $_.Substring(0, [Math]::Min(400, $_.Length)) } | Select-Object -First 12
}
foreach ($round in 1, 2) {
    Stop-Timed "$round no lock, after 2.5 s" $false 2.5
    Stop-Timed "$round lock page open, after 2.5 s" $true 2.5
    Stop-Timed "$round lock page open, after 20 s" $true 20
    Stop-Timed "$round no lock, after 20 s" $false 20
}
exit 0
