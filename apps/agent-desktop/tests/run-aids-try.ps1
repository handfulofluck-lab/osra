# #624: the lock page on a desktop of its own, on a real Windows. The service locks, and a helper that runs as SYSTEM in the
# session looks at that desktop, types and presses there as a person would. The programs that try to get in the way run as the
# person at the computer, who is an administrator here: a child's standard account can do less.
param([string]$MsiPath, [string]$ProbeExe, [string]$LogDir)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:OSRA_WINDOWS_WEB_FILTER_TEST -ne '1') { throw 'It locks the computer and changes accounts. Only on a disposable GitHub runner.' }
$msi = (Resolve-Path $MsiPath).Path; $probe = (Resolve-Path $ProbeExe).Path
New-Item -ItemType Directory -Force $LogDir | Out-Null; $LogDir = (Resolve-Path $LogDir).Path
$installDir = "$env:ProgramFiles\OSRA"; $tray = "$installDir\OSRA.exe"; $service = 'OSRA Service'
$database = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA\agent.db"
$pairing = "$installDir\agent.config.json"; $locks = "$env:ProgramData\OSRA\restrictions.json"; $hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
$hostsBefore = [IO.File]::ReadAllBytes($hosts); $commands = "$LogDir\commands.json"; $program = "$installDir\OSRA.runtimeconfig.json"; $hook = "$env:ProgramData\osra-test-language"; $api = $null; $started = [Collections.Generic.List[object]]::new()
$failures = [Collections.Generic.List[string]]::new(); $looks = 0
function Assert-Ok([string]$What, [bool]$Ok) { if ($Ok) { Write-Host "PASS: $What" } else { Write-Host "FAIL: $What"; $failures.Add($What); Show-Look } }
function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 300 } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
    return $false
}
$pipeName = 'osra-test-' + [Guid]::NewGuid().ToString('N')
function Ask([string]$Question, [int]$Seconds = 60) {
    $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', $pipeName, 'InOut')
    try {
        $pipe.Connect($Seconds * 1000)
        $writer = [IO.StreamWriter]::new($pipe); $writer.AutoFlush = $true; $writer.WriteLine($Question)
        $answer = [IO.StreamReader]::new($pipe).ReadLine() | ConvertFrom-Json
    }
    finally { $pipe.Dispose() }
    if ($answer.PSObject.Properties['error']) { throw "${Question}: $($answer.error)" }
    return $answer
}
function Show-Look {
    # What a person would see there now, and which program it is.
    $script:looks++; $file = "$LogDir\pictures\red-$($script:looks).png"
    try {
        New-Item -ItemType Directory -Force "$LogDir\pictures" | Out-Null
        $null = Ask "picture $file"; Write-Host "  picture: $(Split-Path $file -Leaf)"
        if ($quiet) { return }
        Get-CimInstance Win32_Process -Filter "Name='$((Get-Front).program).exe'" | ForEach-Object { Write-Host "  in front: $($_.ProcessId) $($_.CommandLine)" }
    } catch { Write-Host "  no picture: $_" }
    try { Write-Host "  now: $(Ask 'look' | ConvertTo-Json -Depth 5 -Compress)" } catch { Write-Host "  the desktop can't be read now: $_" }
    Get-CimInstance Win32_Process -Filter "Name LIKE 'OSRA%'" | ForEach-Object { Write-Host "  $($_.ProcessId) $($_.CommandLine)" }
}
function Get-Programs([string]$Name, [string]$Word) { return @(Get-CimInstance Win32_Process -Filter "Name='$Name'" | Where-Object CommandLine -like "*$Word*") }
function Get-Pages { return @(Get-Programs 'OSRA.exe' '--lock-page') }
function Get-Helpers { return @(Get-Programs 'OSRA.Service.exe' '--lock-screen') }
# Which page the service has written down, and what the parent's phone goes by.
function Get-Record {
    foreach ($again in 1..20) {
        try { $all = @(Get-Content "$env:ProgramData\OSRA\lock-page.json" -Raw -ErrorAction Stop | ConvertFrom-Json); break } catch { $all = @(); Start-Sleep -Milliseconds 100 }
    }
    if ($all.Count -eq 1) { return $all[0] }
    return [pscustomobject]@{ session = 0; page = '(none)'; inFront = $null }
}
# Our page is the only one in front, and it can be typed into. Mutant: let the tray's page pass for it.
function Test-Page {
    try {
        $look = Ask 'look'
        $front = @($look.windows | Where-Object front)
        return $look.input -like 'osra-*' -and $front.Count -eq 1 -and $front[0].program -eq 'OSRA' -and $front[0].pid -in @(Get-Pages | ForEach-Object ProcessId) -and @($front[0].fields).Count -eq 1 -and (Get-Record).page -eq 'own'
    }
    catch { return $false } # between two desktops
}
function Assert-Page([string]$When, [int]$Seconds = 30) {
    $watch = [Diagnostics.Stopwatch]::StartNew(); $ok = Wait-Until $Seconds { Test-Page }
    Assert-Ok "${When}: the lock page is in front on its own desktop ($([Math]::Round($watch.Elapsed.TotalSeconds, 1)) seconds)" $ok
}
# At some moments no window is in front. Then this is a window without a name, and no row takes it for ours.
function Get-Front {
    $front = (Ask 'look').windows | Where-Object front | Select-Object -First 1
    if ($front) { return $front }
    return [pscustomobject]@{ program = '(none)'; words = ''; fields = @('-'); buttons = @() }
}
# One switch to the ordinary desktop. True when Windows let it through.
function Switch-Once {
    $one = Start-Other @('switch', '1', '0'); $null = $one.WaitForExit(15000)
    Write-Host "  one switch: $($one.ExitCode) (1: it came through)"
    return $one.ExitCode -eq 1
}
function Send-Command([string]$Type) {
    $id = [Guid]::NewGuid().ToString(); Set-Content $commands "[{`"id`":`"$id`",`"type`":`"$Type`"}]" -Encoding ascii
    return $id
}
function Get-Receipts([string]$Id) { return @(Get-Content "$LogDir\api.out.txt" | Where-Object { $_ -like "receipt=$Id *" }) }
function Wait-Receipt([string]$Id, [string]$Status, [int]$Seconds = 90) {
    $ok = Wait-Until $Seconds { @(Get-Receipts $Id | Where-Object { $_ -like "*`"$Status`"*" }).Count -ge 1 }
    Set-Content $commands '[]' -Encoding ascii
    return $ok
}
function Get-Alerts([string]$Word) { return @(Get-Content "$LogDir\api.out.txt" | Where-Object { $_ -like 'alert=*' -and $_ -like "*$Word*" }).Count }
# The service's own record, and a new start of the service.
function Set-Lock([string]$Record = '[{"sessionId":0,"locked":true}]') {
    Stop-Service $service; Set-Content $locks $Record -Encoding utf8; Start-Service $service
}
# OSRA's own words, from the same files as the app's.
function Get-Word([string]$Language, [string]$Name) {
    $file = if ($Language -eq 'en') { 'AgentStrings.resx' } else { "AgentStrings.$Language.resx" }
    return [string](([xml](Get-Content "$PSScriptRoot/../Resources/$file" -Raw -Encoding utf8)).root.data | Where-Object name -eq $Name).value
}
# Windows' own list of its programs for accessibility that are switched on in this session. It brings back what is on it.
$aidList = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Accessibility\Session$((Get-Process -Id $PID).SessionId)"
function Get-AidList {
    $key = Get-Item $aidList -ErrorAction SilentlyContinue
    if (-not $key) { return '' }
    return @(([string]$key.GetValue('Configuration')).Split(',') | ForEach-Object Trim | Where-Object { $_ } | Sort-Object) -join ','
}
Add-Type -Namespace Lock -Name Mouse -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);
'@
# What a person reads on the screen, and a click on one of those words. Windows gives the parts of its own first page to nobody.
function Get-Words {
    $file = "$LogDir\words.png"
    try { $null = Ask "picture $file"; return @(powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\read-words.ps1" $file | ConvertFrom-Json | ForEach-Object { $_ }) }
    catch { Write-Host "  the screen can't be read: $_"; return @() }
}
function Push-Word([string[]]$Names) {
    $word = Get-Words | Where-Object text -in $Names | Select-Object -First 1
    if (-not $word) { return '' }
    $null = [Lock.Mouse]::SetCursorPos($word.x, $word.y); Start-Sleep -Milliseconds 200
    [Lock.Mouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 60; [Lock.Mouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    return $word.text
}
# Our page on the ordinary desktop is the one in front.
function Test-TrayPage { $front = Get-Front; return $front.program -eq 'OSRA' -and @($front.fields).Count -eq 1 -and @(Get-Pages).Count -eq 0 }
# As a person ends it, so Windows takes it off the list.
function Stop-Keyboard {
    Get-Process osk -ErrorAction SilentlyContinue | ForEach-Object { $null = $_.CloseMainWindow() }
    if (-not (Wait-Until 10 { @(Get-Process osk -ErrorAction SilentlyContinue).Count -eq 0 })) { Get-Process osk -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
    $null = Wait-Until 5 { (Get-AidList) -notlike '*osk*' }
}
# Which kinds of sign-in Windows refuses this account. Only on this runner, and it is taken back.
function Set-Refused([string]$Account) {
    Set-Content "$LogDir\rights.inf" "[Unicode]`r`nUnicode=yes`r`n[Version]`r`nsignature=`"`$CHICAGO`$`"`r`nRevision=1`r`n[Privilege Rights]`r`nSeDenyNetworkLogonRight = $Account" -Encoding unicode
    & secedit.exe /configure /db "$LogDir\rights.sdb" /cfg "$LogDir\rights.inf" /areas USER_RIGHTS /quiet | Out-Null
}
function ConvertTo-Keys([string]$Digits) { return ($Digits.ToCharArray() | ForEach-Object { '3' + $_ }) -join ' ' }
function Start-Other([string[]]$Arguments) {
    $p = Start-Process $probe -ArgumentList (@('screen') + $Arguments) -PassThru -WindowStyle Hidden; $started.Add($p); return $p
}
function Unlock([string]$When) {
    Assert-Ok "${When}: the PIN field can be typed into" (Wait-Until 10 { (Test-Page) -and (Get-Front).words -notlike '*type the PIN again*' })
    $null = Ask "type 120 $(ConvertTo-Keys $digits) 0D"
    $took = (Ask 'until Default 10').took
    Assert-Ok "${When}: the right PIN leads to the ordinary desktop ($took ms)" ($took -ge 0)
    Assert-Ok "${When}: the page and its helper have ended" (Wait-Until 10 { @(Get-Pages).Count -eq 0 -and @(Get-Helpers).Count -eq 0 })
}

try {
    do { $digits = '{0:D6}' -f (Get-Random -Maximum 1000000) } while ($digits -in '123456', '654321' -or @($digits.ToCharArray() | Select-Object -Unique).Count -lt 3)
    $wrong = -join ($digits.ToCharArray() | ForEach-Object { 9 - [int][string]$_ })
    $task = New-ScheduledTaskAction -Execute $probe -Argument "screen host $((Get-Process -Id $PID).SessionId) $pipeName"
    Register-ScheduledTask 'osra-test-screen' -Action $task -User 'S-1-5-18' -RunLevel Highest | Out-Null
    Start-ScheduledTask 'osra-test-screen'
    Assert-Ok 'the check itself: the ordinary desktop is in front' ((Ask 'input').input -eq 'Default')

    # This runner answers for OSRA's server, with a certificate that only this runner trusts.
    Set-Content $commands '[]' -Encoding ascii
    $certificate = New-SelfSignedCertificate -DnsName 'api.osratech.com' -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter (Get-Date).AddDays(1)
    $trusted = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine'); $trusted.Open('ReadWrite')
    $trusted.Add([Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate.RawData)); $trusted.Close()
    Add-Content $hosts "`r`n127.0.0.1 api.osratech.com`r`n::1 api.osratech.com"; Clear-DnsClientCache
    $api = Start-Process $probe @('api', $certificate.Thumbprint, "`"$commands`"") -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\api.out.txt" -RedirectStandardError "$LogDir\api.err.txt"

    New-Item -ItemType Directory -Force (Split-Path $database) | Out-Null
    & $probe $database 'ci-screen' '' ''; if ($LASTEXITCODE) { throw 'The rules were not written' }
    & $probe "$env:LOCALAPPDATA\OSRA\agent.db" 'ci-screen' '' ''; if ($LASTEXITCODE) { throw "The tray's rules were not written" }
    # A variable of the person. The page must not get it.
    Set-ItemProperty HKCU:\Environment OSRA_TEST_VARIABLE 'x'
    $p = Start-Process msiexec.exe -ArgumentList '/i', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$LogDir\screen-install.log`"" -PassThru -Wait
    if ($p.ExitCode) { throw "The installation ended with $($p.ExitCode)" }
    Stop-Service $service
    $salt = [byte[]]::new(16); [Security.Cryptography.RandomNumberGenerator]::Fill($salt)
    $hash = [Security.Cryptography.Rfc2898DeriveBytes]::Pbkdf2($digits, $salt, 120000, [Security.Cryptography.HashAlgorithmName]::SHA256, 32)
    @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-screen'
        parentPin = "pbkdf2`$120000`$$([Convert]::ToBase64String($salt))`$$([Convert]::ToBase64String($hash))" } | ConvertTo-Json | Set-Content $pairing -Encoding utf8
    Start-Service $service
    Assert-Ok 'without a lock there is only the tray' ((Wait-Until 60 { @(Get-Programs 'OSRA.exe' '').Count -eq 1 }) -and @(Get-Pages).Count -eq 0)

    # --- Three ways to the rights of Windows' three programs on the page's desktop ------------------------------------
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if (-not (Test-Path HKLM:\SOFTWARE\OSRA)) { New-Item HKLM:\SOFTWARE\OSRA | Out-Null }
    $names = @{ osk = 'On-Screen Keyboard'; Narrator = 'Narrator'; Magnify = 'Magnifier' }
    function Get-Asked { return [int]((Get-Content "C:\Windows\Temp\osra-heard-$(@(Get-Pages)[0].ProcessId).txt") -split ' ')[2] }
    function Step-Tabs([string]$When) {
        $way = @()
        foreach ($i in 1..12) {
            $asked = Get-Asked; $null = Ask 'type 1000 09'; Start-Sleep -Milliseconds 700; $focus = Ask 'focus'
            $way += "$($focus.text) (asked $((Get-Asked) - $asked))"
            if ($i -ge 4 -and $focus.field) { break }
        }
        Write-Host "  tab keys ${When}: $($way -join ' > ')"
        if (-not $focus.field) { Write-Host '  the PIN field has not got the keys back' }
    }
    function Show-Aid([string]$Row, [string]$Program, [string]$Desktop) {
        $came = Wait-Until 20 { @(Get-Process $Program -ErrorAction SilentlyContinue).Count -ge 1 }
        Start-Sleep 8
        $all = @(Get-Process $Program -ErrorAction SilentlyContinue)
        if (-not $all) { Write-Host "MEASURED $Row ${Program}: started $came, but it is gone after 8 s"; return }
        $look = Ask 'look'; $about = Ask "program $($all[0].Id)"
        $windows = @($look.windows | Where-Object program -eq $Program)
        $heard = @(Get-Pages | ForEach-Object { Get-Content "C:\Windows\Temp\osra-heard-$($_.ProcessId).txt" -ErrorAction SilentlyContinue }) -join ';'
        $marks = @($about.groups | Where-Object { $_ -match '^S-1-5-21-(\d+-){3}\d+$' })
        $asked = if ($Row -like '*note*') { $me } else { $marks | Select-Object -First 1 }
        $with = if ($asked) { Ask "with $($all[0].Id) $asked $Desktop" } else { 'no mark' }
        Write-Host "MEASURED $Row ${Program}: programs $($all.Count), user $($about.user), administrator $($about.administrator), assistive $($about.assistive), label $($about.mark), its windows there $($windows.Count), page in front $(Test-Page), page is listened to / screen reader flag / names asked for: $heard"
        Write-Host "  windows there: $(@($look.windows | ForEach-Object { "$($_.program) $($_.width)x$($_.height)$(if ($_.front) { ' front' })" }) -join '; ')"
        Write-Host "  with its rights: $($with | ConvertTo-Json -Compress)"
        if ($Program -eq 'Narrator') {
            Step-Tabs 'with Narrator'
        }
        if ($Program -eq 'osk' -and $windows) {
            $w = $windows | Sort-Object { $_.width * $_.height } -Descending | Select-Object -First 1; $most = 0
            foreach ($y in 0.2, 0.26, 0.32) { foreach ($x in 0.12, 0.18, 0.24, 0.3) {
                $null = Ask "click $([int]($w.left + $x * $w.width)) $([int]($w.top + $y * $w.height))"; Start-Sleep -Milliseconds 400
                $most = [Math]::Max($most, ([string]@((Get-Front).fields)[0]).Length)
            } }
            Write-Host "  clicks on its keys: up to $most characters in the PIN field"
            $null = Ask "type 40 $(('08 ' * 20).Trim())"
        }
    }
    foreach ($case in @(@('own', $false), @('note', $false), @('note', $true))) {
        $way, $refused = $case; $row = "way=$way second sign-in refused=$refused"
        Write-Host "=== $row"
        try {
            Set-Refused $(if ($refused) { "*$me" } else { '' })
            Set-ItemProperty HKLM:\SOFTWARE\OSRA TrialWay $way -Type String
            Start-Process "$env:SystemRoot\System32\osk.exe"; $null = Wait-Until 15 { @(Get-Process osk -ErrorAction SilentlyContinue).Count -eq 1 }
            $before = @(Get-Process osk -ErrorAction SilentlyContinue | ForEach-Object Id)
            $trayId = @(Get-Programs 'OSRA.exe' '')[0].ProcessId; $reached = "$LogDir\reach-$way-$refused"; $endReach = "$LogDir\endreach-$way-$refused"
            $lock = Send-Command 'lock'; $null = Wait-Until 90 { @(Get-Pages).Count -ge 1 }; $its = (Ask 'until osra- 20').took; $itsName = (Ask 'input').input
            foreach ($level in 'low', 'high') { $null = Start-Other $(if ($level -eq 'low') { @('reach-low', $itsName, "`"$reached-low.txt`"", "`"$endReach`"", "$trayId") } else { @('reach', 'high', $itsName, "`"$reached-high.txt`"", "`"$endReach`"", "$trayId") }) }
            $ok = Wait-Receipt $lock 'ok'; $page = Wait-Until 20 { Test-Page }
            Write-Host "MEASURED ${row}: confirmed $ok, the page is in front on its own desktop $page, recorded as $((Get-Record).page)"
            $desktop = (Ask 'input').input
            $stormed = "$LogDir\storm-$way-$refused.txt"; $end = "$LogDir\end-$way-$refused"
            $null = Start-Other @('storm', $desktop, "`"$stormed`"", "`"$end`"")
            Write-Host "  the page's own speech: $(@(Get-Pages | ForEach-Object { Get-Content "C:\Windows\Temp\osra-said-$($_.ProcessId).txt" -ErrorAction SilentlyContinue }) -join ' ')"
            Step-Tabs 'without Narrator'
            Show-Aid $row 'osk' $desktop
            foreach ($aid in 'Narrator', 'Magnify') {
                foreach ($again in 1..2) { if ($names[$aid] -notin (Get-Front).buttons) { $null = Ask 'press Accessibility'; Start-Sleep 1 } }
                Write-Host "  pressed $($names[$aid]): $((Ask "press $($names[$aid])").done)"
                Show-Aid $row $aid $desktop
                $null = Ask "press $($names[$aid])"
                Write-Host "  ended by a second press: $(Wait-Until 10 { @(Get-Process $aid -ErrorAction SilentlyContinue).Count -eq 0 })"
            }
            Set-Content $endReach 'x'
            foreach ($level in 'low', 'high') {
                $null = Wait-Until 20 { Test-Path "$reached-$level.txt" }; Start-Sleep 1
                Write-Host "MEASURED ${row}: another program of the same person tries to get into the three and into the page: $((Get-Content "$reached-$level.txt" -ErrorAction SilentlyContinue) -join "`n")"
            }
            Set-Content $end 'x'; $null = Wait-Until 10 { Test-Path $stormed }
            Write-Host "MEASURED ${row}: another program of the same person tried to open the desktop all the time: $(Get-Content $stormed)"
            Unlock $row
            $back = Wait-Until 15 { @((Ask 'on Default').windows | Where-Object program -eq 'osk').Count -ge 1 }
            $now = @(Get-Process osk -ErrorAction SilentlyContinue | ForEach-Object Id)
            Write-Host "MEASURED $row after the unlock: the keyboard is on the ordinary desktop $back, another program than before $($now.Count -eq 1 -and $now[0] -notin $before), user $((Ask "program $($now[0])").user), Windows' list: $(Get-AidList)"
        }
        catch { Write-Host "MEASURED ${row}: stopped at: $_"; Show-Look }
        finally {
            Stop-Keyboard
            $unlock = Send-Command 'unlock'; $null = Wait-Receipt $unlock 'ok'; $null = Wait-Until 10 { @(Get-Pages).Count -eq 0 }
            Set-Refused ''
        }
    }
}
finally {
    [IO.File]::WriteAllBytes($hosts, $hostsBefore)
    foreach ($p in $started) { if (-not $p.HasExited) { $p.Kill() } }
    if ($api -and -not $api.HasExited) { $api.Kill() }
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2, 3 } -MaxEvents 60 -ErrorAction SilentlyContinue | Sort-Object TimeCreated |
        ForEach-Object { "$($_.TimeCreated.ToUniversalTime().ToString('HH:mm:ss')) $($_.ProviderName): $($_.Message)" } | Set-Content "$LogDir\screen-events.txt" -Encoding utf8
    Get-Content "$LogDir\screen-events.txt" | Where-Object { $_ -match 'lock page|accessibility|did not start|LogonUser|Narrator|Magnify|osk' } | Select-Object -Last 60
}
if ($failures.Count) { throw "$($failures.Count) rows failed:`n$($failures -join "`n")" }
Write-Host 'Lock screen test finished.'
