# #624: the lock page on a desktop of its own, on a real Windows. The service locks, and a helper that runs as SYSTEM in the
# session looks at that desktop, types and presses there as a person would. The programs that try to get in the way run as the
# person at the computer, who is an administrator here: a child's standard account can do less.
# -RestartWait runs only the restart-wait continuity row (osra#2369; Codex 8098028160, 8099364394): an old -> new update
# whose msiexec can really answer 3010 while the computer is locked with the page in front, the web filter blocks a test name
# and SOS goes out; before any restart the same three are checked again. The full lock-page run goes through the else branch,
# and -Part picks its part ('lock-screen' or 'lock-help').
param([string]$MsiPath, [string]$ProbeExe, [string]$LogDir, [ValidateSet('lock-screen', 'lock-help')][string]$Part = 'lock-screen', [string]$OldMsiPath = '', [string]$PublishDir = '', [switch]$RestartWait)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:OSRA_WINDOWS_WEB_FILTER_TEST -ne '1') { throw 'It locks the computer and changes accounts. Only on a disposable GitHub runner.' }
$msi = (Resolve-Path $MsiPath).Path; $probe = (Resolve-Path $ProbeExe).Path
$oldMsi = if ([string]::IsNullOrWhiteSpace($OldMsiPath)) { '' } else { (Resolve-Path $OldMsiPath).Path }
if ($RestartWait -and [string]::IsNullOrWhiteSpace($oldMsi)) { throw 'The restart-wait row needs -OldMsiPath (the older MSI it updates from).' }
if ($RestartWait -and [string]::IsNullOrWhiteSpace($PublishDir)) { throw 'The restart-wait row needs -PublishDir (the published target programs whose builds are compared with the installed ones).' }
$publish = if ([string]::IsNullOrWhiteSpace($PublishDir)) { '' } else { (Resolve-Path $PublishDir).Path }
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
    return [pscustomobject]@{ program = '(none)'; words = ''; fields = @('-'); buttons = @(); off = @() }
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
# How many numbers are in the page's only field. -1 without a page, or without that field. Never which numbers.
function Get-NumberCount($Page) { if (-not $Page -or @($Page.fields).Count -ne 1) { return -1 }; return ([string]@($Page.fields)[0]).Length }
function Get-TypedLine($Page) {
    if ((Get-NumberCount $Page) -lt 0) { return '  the page was in front before the first number; now the page or its field is not there' }
    return "  the page was in front before the first number; now in front: $([bool]$Page.front), numbers in its field: $(Get-NumberCount $Page)"
}
# Mutant: read the page without asking whether it is there. The script would stop, and no row would have failed by name.
function Assert-TypedLineSelfTest {
    $page = { param($Fields) [pscustomobject]@{ program = 'OSRA'; front = $true; fields = $Fields } }
    Assert-Ok 'typed numbers self-test: without a page, and without its field, there is a line and no count' `
        ((Get-TypedLine $null) -like '*not there' -and (Get-TypedLine (& $page @())) -like '*not there' -and (Get-NumberCount $null) -eq -1)
    Assert-Ok 'typed numbers self-test: the line says how many numbers there are, and not which' ((Get-TypedLine (& $page @('907'))) -like '*in front: True, numbers in its field: 3')
}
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
# From the page's next start on it has this language, and writes down what it says. Language.cs has the reason.
function Use-Language([string]$Language) {
    New-Item -ItemType Directory -Force $hook | Out-Null
    if (-not (Test-Path "$hook\WebFilterProbe.dll")) { Copy-Item "$(Split-Path $probe)\WebFilterProbe.dll" "$hook\WebFilterProbe.dll" }
    Set-Content "$hook\language.txt" $Language
    $settings = Get-Content $program -Raw | ConvertFrom-Json
    if (-not $settings.runtimeOptions.PSObject.Properties['configProperties']) { $settings.runtimeOptions | Add-Member configProperties ([pscustomobject]@{}) }
    $settings.runtimeOptions.configProperties | Add-Member STARTUP_HOOKS "$hook\WebFilterProbe.dll" -Force
    Set-Content $program ($settings | ConvertTo-Json -Depth 20) -Encoding utf8
}
# What the page that is there now has said, one sentence a line, and how much sound that was.
function Get-SaidLines { return @(Get-Pages | ForEach-Object { Get-Content "C:\Windows\Temp\osra-said-$($_.ProcessId).txt" -Encoding utf8 -ErrorAction SilentlyContinue }) }
function Get-Said { return , @(Get-SaidLines | ForEach-Object { ($_ -split '\|', 2)[1] }) }
function Get-Sound { $lines = @(Get-SaidLines); if ($lines.Count) { return [int]($lines[-1] -split '\|', 2)[0] }; return 0 }
# Three programs that try all the time to get hold of the page, its helper, the three and the desktop: one of the same person
# with ordinary rights, one in another standard account, and one that was started as administrator.
function Start-Reach([string]$When) {
    $file = $When -replace ' ', '-' # Start-Process puts no quotes around a name with spaces
    $tray = @(Get-Programs 'OSRA.exe' '' | Where-Object CommandLine -notlike '*--lock-page*')[0].ProcessId
    # The keyboard that the person has started on their own desktop is theirs, and any of their programs may end it. The page's
    # one is another program with another number, and that one must be seen and not reached.
    $others = (@($tray) + @(Get-Process osk -ErrorAction SilentlyContinue | ForEach-Object Id)) -join ','
    Write-Host "  not looked at: the tray and the person's own keyboard ($others)"
    $null = Start-Other @('reach-low', $names, "$share\low-$file.txt", "$share\end-$file", $others)
    $null = Start-Other @('reach', 'high', $names, "$share\high-$file.txt", "$share\end-$file", $others)
    $started.Add((Start-Process "$share\probe\$(Split-Path $probe -Leaf)" -ArgumentList 'screen', 'reach', 'other', $names, "$share\other-$file.txt", "$share\end-$file", $others -Credential $second `
                -LoadUserProfile -WorkingDirectory $share -PassThru -WindowStyle Hidden))
}
function Get-Missed([string[]]$Text, [string[]]$Must) { return @($Must | Where-Object { $name = $_; @($Text | Where-Object { $_ -like "  seen: $name *" }).Count -eq 0 }) }
function Stop-Reach([string]$When, [string[]]$Must, [string]$Never) {
    $end = $When -replace ' ', '-'; Set-Content "$share\end-$end" 'x'
    foreach ($who in @('low', "the same person's ordinary programs"), @('other', 'a second standard account'), @('high', 'an administrator')) {
        $file = "$share\$($who[0])-$end.txt"; $null = Wait-Until 30 { Test-Path $file }; Start-Sleep 1
        $text = @(Get-Content $file -ErrorAction SilentlyContinue); $text | ForEach-Object { Write-Host "  $_" }
        if ($who[0] -eq 'high') {
            Assert-Ok "the check itself, ${When}: an administrator's program has looked too" ($text.Count -gt 0 -and $text[0] -match '^high: [1-9]\d* looks')
            Write-Host "  not a pass, a known limit: whoever is an administrator can switch us off anyway"; continue
        }
        $missed = @(Get-Missed $text $Must)
        if ($Never) { Assert-Ok "the check itself, ${When}: $Never did not run, and the check notices that" (@(Get-Missed $text $Never).Count -eq 1) }
        Assert-Ok "the check itself, ${When}: that program sees all of them (not: $($missed -join ', ')), tries the desktop by its name, and can do it to itself" (
            $text.Count -gt 0 -and $missed.Count -eq 0 -and $text[0] -match ', [1-9]\d* tries' -and @($text | Where-Object { $_ -like '  GOT ITSELF: end *' }).Count -eq 1)
        # Mutants: a program or a thread without its list; leave the note out of the desktop's list; let the page's helper be ended,
        # which would lead to the page on the ordinary desktop.
        $got = @($text | Where-Object { $_ -like '  GOT *' -and $_ -notlike '  GOT ITSELF*' })
        Assert-Ok "${When}: no right for $($who[1]) on the page, its helper, the three or the desktop ($($got.Count))" ($text.Count -gt 0 -and $got.Count -eq 0)
    }
}
function Test-ThreadList([int]$Id) {
    $list = (Ask "thread $Id").list; Write-Host "  the first thread of ${Id}: $list"
    return $list -match "^D:P\(A;;(GA|0x1fffff);;;SY\)\(A;;0x100800;;;OW\)\(A;;0x100800;;;($([regex]::Escape($me))|LA)\)S:\w*\(ML;;(?=\w*NW)(?=\w*NR)(?=\w*NX)\w+;;;HI\)"
}
function ConvertTo-Keys([string]$Digits) { return ($Digits.ToCharArray() | ForEach-Object { '3' + $_ }) -join ' ' }
function Start-Other([string[]]$Arguments) {
    $p = Start-Process $probe -ArgumentList (@('screen') + $Arguments) -PassThru -WindowStyle Hidden; $started.Add($p); return $p
}
# The count of wrong tries that the service keeps. The service may be writing it at this moment.
function Get-CountedPins {
    foreach ($again in 1..20) {
        try {
            $stream = [IO.File]::Open("$env:ProgramData\OSRA\pin-tries.json", 'Open', 'Read', 'ReadWrite, Delete')
            try { return [int]([IO.StreamReader]::new($stream).ReadToEnd() | ConvertFrom-Json).failures } finally { $stream.Dispose() }
        }
        catch { Start-Sleep -Milliseconds 100 }
    }
    return 'none written'
}
function Unlock([string]$When) {
    Assert-Ok "${When}: the PIN field can be typed into" (Wait-Until 10 { (Test-Page) -and (Get-Front).words -notlike '*type the PIN again*' })
    $null = Ask "type 120 $(ConvertTo-Keys $digits) 0D"
    $took = (Ask 'until Default 10').took
    Assert-Ok "${When}: the right PIN leads to the ordinary desktop ($took ms)" ($took -ge 0)
    Assert-Ok "${When}: the page and its helper have ended" (Wait-Until 10 { @(Get-Pages).Count -eq 0 -and @(Get-Helpers).Count -eq 0 })
}
# #626 / osra#2369: the builds the installed programs carry — the assembly revision of OSRA.Agent.dll and the FileVersion
# revision of OSRA.exe and OSRA.Service.exe. 0 = missing or unreadable.
function Get-ProgramBuilds {
    param([string]$Directory)
    $agent = 0; $trayBuild = 0; $serviceBuild = 0
    $dll = Join-Path $Directory 'OSRA.Agent.dll'
    if (Test-Path -Path $dll) { try { $agent = [System.Reflection.AssemblyName]::GetAssemblyName($dll).Version.Revision } catch { $agent = 0 } }
    $trayExe = Join-Path $Directory 'OSRA.exe'
    if (Test-Path -Path $trayExe) { try { $trayBuild = ([version]([System.Diagnostics.FileVersionInfo]::GetVersionInfo($trayExe).FileVersion)).Revision } catch { $trayBuild = 0 } }
    $serviceExe = Join-Path $Directory 'OSRA.Service.exe'
    if (Test-Path -Path $serviceExe) { try { $serviceBuild = ([version]([System.Diagnostics.FileVersionInfo]::GetVersionInfo($serviceExe).FileVersion)).Revision } catch { $serviceBuild = 0 } }
    return [pscustomobject]@{ Agent = $agent; TrayExe = $trayBuild; ServiceExe = $serviceBuild }
}
# Codex 8152030076: on an exit 0 the three installed programs must be the published target builds, not the old ones.
function Test-TargetBuilds {
    param($Builds, $Target)
    return $Builds.Agent -gt 0 -and $Builds.Agent -eq $Target.Agent -and $Builds.TrayExe -eq $Target.TrayExe -and $Builds.ServiceExe -eq $Target.ServiceExe
}
# The version in an MSI's name (OSRA-Kids-<version>-<rid>-unsigned.msi), as Build-Msi.ps1 names it.
function Get-MsiVersionFromName {
    param([string]$Path)
    $name = Split-Path -Leaf $Path
    if ($name -match '^OSRA-Kids-([0-9]+\.[0-9]+\.[0-9]+)-') { return $Matches[1] }
    return ''
}
# --- What Windows answers, through its own DNS client as every program uses it (same as run-windows-web-filter.ps1) ---
function Resolve-Site([string]$Name) {
    Clear-DnsClientCache
    try { return @([Net.Dns]::GetHostAddresses($Name) | ForEach-Object { [string]$_ }) } catch { return @() }
}
function Test-Open([string]$Name) { $found = @(Resolve-Site $Name); return $found.Count -gt 0 -and $found -notcontains '0.0.0.0' -and $found -notcontains '::' }
# The filter answers 0.0.0.0, which Windows passes on to a program as "no address". So the DNS answer itself is read too.
function Test-Blocked([string]$Name) {
    if (Test-Open $Name) { return $false }
    $answer = @(try { Resolve-DnsName $Name -Type A -DnsOnly -ErrorAction Stop | ForEach-Object { $_.PSObject.Properties['IPAddress'] } | Where-Object { $_ } | ForEach-Object Value } catch { })
    return ($answer -join ',') -eq '0.0.0.0'
}
# Codex 8251203616: the installer is only "ended" when the process is really gone — a refused kill or a
# failed wait is not an ended installer, and the cleanup's removal must stay blocked while it lives.
function Stop-InstallerBeforeRemoval($Proc, [int]$WaitMs = 30000) {
    try {
        $Proc.Kill()
        $null = $Proc.WaitForExit($WaitMs)
        return [bool]$Proc.HasExited
    } catch { return $false }
}

try {
    do { $digits = '{0:D6}' -f (Get-Random -Maximum 1000000) } while ($digits -in '123456', '654321' -or @($digits.ToCharArray() | Select-Object -Unique).Count -lt 3)
    $wrong = -join ($digits.ToCharArray() | ForEach-Object { 9 - [int][string]$_ })
    $task = New-ScheduledTaskAction -Execute $probe -Argument "screen host $((Get-Process -Id $PID).SessionId) $pipeName"
    Register-ScheduledTask 'osra-test-screen' -Action $task -User 'S-1-5-18' -RunLevel Highest | Out-Null
    Start-ScheduledTask 'osra-test-screen'
    Assert-Ok 'the check itself: the ordinary desktop is in front' ((Ask 'input').input -eq 'Default')
    Assert-TypedLineSelfTest

    if ($RestartWait) {
        # --- R. An update that asks for a restart: Lock, the web filter and SOS keep working (osra#2369; Codex 8098028160, 8099364394, 8099874972) ---
        # A direct old -> new MSI update while the lock page is in front, a blocked test name is blocked and SOS goes out.
        # The real msiexec exit code is recorded first (OSRA.exe is started during the update, as a person opening it would).
        # Only on 3010 are Lock, filter and SOS asserted again before any restart; exit 0 prints the 3010 row as outstanding
        # for the laptop; any other exit is an error. Cleanup wraps the whole row from before the older install to the end:
        # it tracks whether the older (then the newer) package was installed and whether a Lock was issued, tries each
        # applicable cleanup step independently (an unlock error cannot skip the removal), keeps the original failure and
        # reports a cleanup failure as its own row. The updater-state part (persisted waiting build + waiting_for_restart in
        # the fake API) is not shown by this direct-MSI run and stays open for the laptop.
        $oldInstalled = $false; $lockIssued = $false; $installedMsi = ''
        $unlocked = $null; $pageGone = $null; $removalExit = $null
        $rowFailure = $null
        $sampler = $null; $samplesFile = $null; $updateProc = $null
        try {
            $blocked = 'example.org'; $open = 'example.com'
            Set-Content $commands '[]' -Encoding ascii
            # This runner answers for OSRA's server, with a certificate that only this runner trusts.
            $certificate = New-SelfSignedCertificate -DnsName 'api.osratech.com' -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter (Get-Date).AddDays(1)
            $trusted = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine'); $trusted.Open('ReadWrite')
            $trusted.Add([Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate.RawData)); $trusted.Close()
            Add-Content $hosts "`r`n127.0.0.1 api.osratech.com`r`n::1 api.osratech.com"; Clear-DnsClientCache
            $api = Start-Process $probe @('api', $certificate.Thumbprint, "`"$commands`"") -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\api.out.txt" -RedirectStandardError "$LogDir\api.err.txt"
            New-Item -ItemType Directory -Force (Split-Path $database), (Split-Path "$env:LOCALAPPDATA\OSRA\agent.db") | Out-Null
            & $probe $database 'ci-screen' $blocked $open; if ($LASTEXITCODE) { throw 'The rules were not written' }
            & $probe "$env:LOCALAPPDATA\OSRA\agent.db" 'ci-screen' $blocked $open; if ($LASTEXITCODE) { throw "The tray's rules were not written" }

            $oldInstall = Start-Process msiexec.exe -ArgumentList '/i', "`"$oldMsi`"", '/qn', '/norestart', '/l*v', "`"$LogDir\restart-wait-old.log`"" -PassThru -Wait
            if ($oldInstall.ExitCode -ne 0) { throw "The older MSI installation ended with $($oldInstall.ExitCode)" }
            $oldInstalled = $true; $installedMsi = $oldMsi
            Stop-Service $service
            $salt = [byte[]]::new(16); [Security.Cryptography.RandomNumberGenerator]::Fill($salt)
            $hash = [Security.Cryptography.Rfc2898DeriveBytes]::Pbkdf2($digits, $salt, 120000, [Security.Cryptography.HashAlgorithmName]::SHA256, 32)
            @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-screen'
                parentPin = "pbkdf2`$120000`$$([Convert]::ToBase64String($salt))`$$([Convert]::ToBase64String($hash))" } | ConvertTo-Json | Set-Content $pairing -Encoding utf8
            Start-Service $service
            $oldBuilds = Get-ProgramBuilds -Directory $installDir
            $targetBuilds = Get-ProgramBuilds -Directory $publish
            $targetVersion = Get-MsiVersionFromName $msi
            $oldVersion = Get-MsiVersionFromName $oldMsi
            Write-Output "RESTART WAIT ROW: installed old builds agent $($oldBuilds.Agent) / OSRA.exe $($oldBuilds.TrayExe) / OSRA.Service.exe $($oldBuilds.ServiceExe) (MSI $oldVersion); published target builds agent $($targetBuilds.Agent) / OSRA.exe $($targetBuilds.TrayExe) / OSRA.Service.exe $($targetBuilds.ServiceExe) (MSI $targetVersion)"
            # The row only means something when the two programs really differ (Codex 8099694761). A build that cannot be read
            # is 0 and fails; the target must be newer than the installed old build in all three programs. Control case: the
            # same payload under two MSI versions (this draft's own workflow builds both from one publish) must fail here,
            # before the update, and the older package is still removed by the cleanup. Mutant for the control: read only
            # the MSI version from the names.
            $distinct = $oldBuilds.Agent -gt 0 -and $oldBuilds.TrayExe -gt 0 -and $oldBuilds.ServiceExe -gt 0 -and
                $targetBuilds.Agent -gt $oldBuilds.Agent -and $targetBuilds.TrayExe -gt $oldBuilds.TrayExe -and $targetBuilds.ServiceExe -gt $oldBuilds.ServiceExe
            Assert-Ok "restart-wait: the installed old programs and the published target programs are readable and the target is newer in all three (old $($oldBuilds.Agent)/$($oldBuilds.TrayExe)/$($oldBuilds.ServiceExe), target $($targetBuilds.Agent)/$($targetBuilds.TrayExe)/$($targetBuilds.ServiceExe))" $distinct
            if (-not $distinct) { throw "restart-wait: the installed old and published target builds are the same or unreadable (old $($oldBuilds.Agent)/$($oldBuilds.TrayExe)/$($oldBuilds.ServiceExe), target $($targetBuilds.Agent)/$($targetBuilds.TrayExe)/$($targetBuilds.ServiceExe)); the row fails before the update (control case for identical payloads under two MSI versions)" }
            Assert-Ok 'restart-wait: the service starts the tray with the older version' (Wait-Until 60 { @(Get-Programs 'OSRA.exe' '').Count -ge 1 })
            Assert-Ok 'restart-wait: the web filter blocks the test name before the update' (Wait-Until 90 { Test-Blocked $blocked })
            Assert-Ok 'restart-wait: the allowed test name resolves before the update' (Test-Open $open)
            $lock = Send-Command 'lock'; $lockIssued = $true
            Assert-Ok 'restart-wait: the phone locks, and gets its confirmation before the update' (Wait-Receipt $lock 'ok')
            Assert-Page 'restart-wait: before the update' 10
            $alerts = Get-Alerts '"sos"'; $null = Ask 'type 100 10+7A'; $sosAt = [Diagnostics.Stopwatch]::StartNew()
            Assert-Ok 'restart-wait: an SOS goes out before the update' (Wait-Until 20 { (Get-Alerts '"sos"') -gt $alerts })
            Start-Sleep 3; Assert-Ok 'restart-wait: and it is one' ((Get-Alerts '"sos"') -eq $alerts + 1)

            # Codex 8152030076: the page is watched from just before msiexec starts until it is seen in front again. The
            # sampler looks on its own every ~250 ms, so the tray's launch attempts and the blocking WaitForExit cannot hide
            # a gap; the report gives the longest observed absence and the largest unsampled interval, and says unknown
            # (not a measured zero) when no sample was answered. Mutant: sample only in the main loop.
            $samplesFile = "$LogDir\restart-wait-page-samples.txt"; Remove-Item -Path $samplesFile, "$samplesFile.stop" -ErrorAction SilentlyContinue
            $sampler = Start-Job -ArgumentList $pipeName, $samplesFile -ScriptBlock {
                param($pipeName, $samplesFile)
                while (-not (Test-Path -Path "$samplesFile.stop")) {
                    $t = [DateTime]::UtcNow.Ticks; $answered = 0; $ok = 0
                    try {
                        $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', $pipeName, 'InOut')
                        try {
                            $pipe.Connect(2000)
                            $writer = [IO.StreamWriter]::new($pipe); $writer.AutoFlush = $true; $writer.WriteLine('look')
                            $look = [IO.StreamReader]::new($pipe).ReadLine() | ConvertFrom-Json
                        } finally { $pipe.Dispose() }
                        $answered = 1
                        $front = @($look.windows | Where-Object front)
                        if ($look.input -like 'osra-*' -and $front.Count -eq 1 -and $front[0].program -eq 'OSRA' -and @($front[0].fields).Count -eq 1) { $ok = 1 }
                    } catch { }
                    Add-Content -Path $samplesFile -Value "$t,$answered,$ok" -Encoding ascii
                    Start-Sleep -Milliseconds 250
                }
            }
            $updateStart = [DateTime]::UtcNow.Ticks
            $updateProc = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$LogDir\restart-wait-update.log`"") -PassThru -WindowStyle Hidden
            $attempts = 0; $deadline = (Get-Date).AddSeconds(180)
            while (-not $updateProc.HasExited -and (Get-Date) -lt $deadline -and $attempts -lt 12) {
                if (Test-Path -Path $tray) { try { $attempts++; $started.Add((Start-Process -FilePath $tray -PassThru)) } catch { } }
                Start-Sleep -Milliseconds 250
            }
            if (-not $updateProc.HasExited) { $null = $updateProc.WaitForExit(180000) }
            $updateElapsed = [Math]::Round(([DateTime]::UtcNow.Ticks - $updateStart) / 1e7, 1)
            $stillRunning = -not $updateProc.HasExited
            $updateCode = if ($stillRunning) { $null } else { $updateProc.ExitCode }
            $afterBuilds = Get-ProgramBuilds -Directory $installDir
            $svcNow = Get-Service $service -ErrorAction SilentlyContinue
            $svcStatus = if ($svcNow) { [string]$svcNow.Status } else { 'absent' }
            Write-Output "RESTART WAIT ROW: msiexec update exit $updateCode; OSRA.exe starts during it $attempts; installed builds after it agent $($afterBuilds.Agent) / OSRA.exe $($afterBuilds.TrayExe) / OSRA.Service.exe $($afterBuilds.ServiceExe); service $svcStatus"
            # Stops the sampler and returns one report line: the longest observed absence of the page and the largest
            # unsampled interval, from the start of msiexec until $Until (the moment the page was seen again, or the end
            # of a timeout). The boundaries count as the page seen (Assert-Page passed just before msiexec). No answered
            # sample is unknown, never a measured zero; a recovery that was not seen again is reported as open.
            $finishGap = {
                param([long]$Until, [bool]$Recovered)
                Set-Content -Path "$samplesFile.stop" -Value '1' -Encoding ascii
                $null = Wait-Job -Job $sampler -Timeout 15
                Remove-Job -Job $sampler -Force -ErrorAction SilentlyContinue
                $rows = @(Get-Content -Path $samplesFile -ErrorAction SilentlyContinue | Where-Object { $_ } | ForEach-Object {
                    $p = $_ -split ','
                    if ($p.Count -eq 3) { [pscustomobject]@{ t = [long]$p[0]; answered = $p[1] -eq '1'; ok = $p[2] -eq '1' } }
                })
                # Codex 8251203616: samples after the cutoff do not count for this report.
                $rows = @($rows | Where-Object { $_ -and $_.t -le $Until })
                $answered = @($rows | Where-Object answered)
                if ($answered.Count -eq 0) {
                    return 'RESTART WAIT ROW: page gap from the start of msiexec until the page was seen again: longest observed absence unknown, largest unsampled interval unknown (no sample was answered)'
                }
                $anchors = [System.Collections.Generic.List[object]]::new()
                $anchors.Add([pscustomobject]@{ t = $updateStart; ok = $true })
                foreach ($r in $answered) { if ($r.t -gt $anchors[$anchors.Count - 1].t) { $anchors.Add([pscustomobject]@{ t = $r.t; ok = [bool]$r.ok }) } }
                if ($Until -gt $anchors[$anchors.Count - 1].t) { $anchors.Add([pscustomobject]@{ t = $Until; ok = $Recovered }) }
                $unsampled = 0.0
                for ($i = 1; $i -lt $anchors.Count; $i++) {
                    $step = ($anchors[$i].t - $anchors[$i - 1].t) / 1e7
                    if ($step -gt $unsampled) { $unsampled = $step }
                }
                $lastOk = $anchors[0].t; $absence = 0.0; $missed = $false; $firstMiss = 0L
                for ($i = 1; $i -lt $anchors.Count; $i++) {
                    if ($anchors[$i].ok) {
                        if ($missed) {
                            $span = ($anchors[$i].t - $lastOk) / 1e7
                            if ($span -gt $absence) { $absence = $span }
                        }
                        $lastOk = $anchors[$i].t; $missed = $false
                    } else {
                        if (-not $missed) { $firstMiss = $anchors[$i].t }
                        $missed = $true
                    }
                }
                $absenceText = "$([Math]::Round($absence, 1)) s measured"
                if ($missed) {
                    # Codex 8251203616: the page never came back, so the absence is OPEN — after only misses a closed
                    # "0 s measured" would be a lie. The open interval is reported on its own, with the lower bound
                    # from the first miss until the cutoff; a closed absence measured before it stays beside it.
                    $openLower = ($Until - $firstMiss) / 1e7
                    $openText = "OPEN: the page was still not seen again at the cutoff, not seen for at least $([Math]::Round($openLower, 1)) s (from the first miss)"
                    $absenceText = if ($absence -gt 0) { "$([Math]::Round($absence, 1)) s measured before that; $openText" } else { $openText }
                }
                return "RESTART WAIT ROW: page gap from the start of msiexec until the page was seen again: longest observed absence $absenceText, largest unsampled interval $([Math]::Round($unsampled, 1)) s ($($answered.Count) samples answered, recovery seen: $Recovered)"
            }
            # Ahmed 8151891220 point 1: the same three questions after the update, under their own names.
            $assertStillWorking = {
                param([string]$When)
                Assert-Ok "restart-wait: ${When}: the blocked test name is still blocked" (Wait-Until 90 { Test-Blocked $blocked })
                Assert-Ok "restart-wait: ${When}: the allowed test name still resolves" (Test-Open $open)
                while ($sosAt.Elapsed.TotalSeconds -lt 65) { Start-Sleep 1 } # within a minute the service takes two for one
                $alerts = Get-Alerts '"sos"'; $null = Ask 'type 100 10+7A'
                Assert-Ok "restart-wait: ${When}: meanwhile an SOS still goes out" (Wait-Until 20 { (Get-Alerts '"sos"') -gt $alerts })
                Start-Sleep 3; Assert-Ok "restart-wait: ${When}: and it is one" ((Get-Alerts '"sos"') -eq $alerts + 1)
            }
            # Control for the blocked-removal path (Codex 8251203616): an installer whose kill is refused and
            # which never exits must read as not ended, so the cleanup's removal stays blocked.
            $unkillable = [pscustomobject]@{ HasExited = $false }
            $unkillable | Add-Member -MemberType ScriptMethod -Name Kill -Value { throw 'refused (control)' }
            $unkillable | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { param($ms) return $false }
            Assert-Ok 'restart-wait: the check itself: an unkillable installer reads as not ended, so a removal beside it is blocked' (-not (Stop-InstallerBeforeRemoval -Proc $unkillable -WaitMs 1))
            if ($stillRunning) {
                # Ahmed 8151891220 point 3 + Codex 8251203616: name the case, end the installer before the cleanup's
                # removal, and PROVE it ended — a refused kill or a failed wait blocks the removal and keeps the
                # original elapsed timeout as the row's failure (the cleanup adds its own rows beside it).
                $installerEnded = Stop-InstallerBeforeRemoval -Proc $updateProc
                Write-Output (& $finishGap ([DateTime]::UtcNow.Ticks) $false)
                if ($installerEnded) {
                    throw "restart-wait: msiexec update is still running after the waits (elapsed $updateElapsed s; 12 launch attempts then a 180 s wait); it was ended before the removal; log: $LogDir\restart-wait-update.log"
                }
                throw "restart-wait: msiexec update is still running after the waits (elapsed $updateElapsed s; 12 launch attempts then a 180 s wait); ending it FAILED (the kill was refused or it did not exit within 30 s), so the cleanup's removal is BLOCKED while the installer lives; log: $LogDir\restart-wait-update.log"
            }
            if ($updateCode -in 0, 3010) { $installedMsi = $msi } # the update took the new package (0 installed, 3010 waiting for the restart)
            if ($updateCode -eq 3010) {
                $recover = [Diagnostics.Stopwatch]::StartNew(); $back = Wait-Until 10 { Test-Page }; $tEnd = [DateTime]::UtcNow.Ticks
                Assert-Ok "restart-wait: while the restart waits: the lock page is in front on its own desktop ($([Math]::Round($recover.Elapsed.TotalSeconds, 1)) seconds)" $back
                Write-Output (& $finishGap $tEnd $back)
                & $assertStillWorking 'while the restart waits'
                Write-Output "RESTART WAIT ROW: the real 3010 proof ran (exit 3010; old builds $($oldBuilds.Agent)/$($oldBuilds.TrayExe)/$($oldBuilds.ServiceExe), target MSI version $targetVersion / builds $($targetBuilds.Agent)/$($targetBuilds.TrayExe)/$($targetBuilds.ServiceExe), installed after it $($afterBuilds.Agent)/$($afterBuilds.TrayExe)/$($afterBuilds.ServiceExe))"
            }
            elseif ($updateCode -eq 0) {
                Write-Output 'RESTART WAIT ROW: msiexec returned 0, no restart was asked — the 3010 row is OUTSTANDING FOR THE LAPTOP (not a pass)'
                # Codex 8152030076: on 0 the three installed programs must be the published target builds (a no-op
                # installer returning 0 could leave the old ones in place and pass the behaviour checks). Negative
                # control: one old build beside two new ones must be refused by the same check. The 3010 branch keeps
                # its own rows: there, files may still await the restart.
                $staleControl = [pscustomobject]@{ Agent = $targetBuilds.Agent; TrayExe = $oldBuilds.TrayExe; ServiceExe = $targetBuilds.ServiceExe }
                Assert-Ok 'restart-wait: the check itself: one old program beside two new ones is not the target builds' (-not (Test-TargetBuilds $staleControl $targetBuilds))
                Assert-Ok "restart-wait: after an update without a restart: the installed programs are the published target builds (installed agent $($afterBuilds.Agent) / OSRA.exe $($afterBuilds.TrayExe) / OSRA.Service.exe $($afterBuilds.ServiceExe); target $($targetBuilds.Agent)/$($targetBuilds.TrayExe)/$($targetBuilds.ServiceExe))" (Test-TargetBuilds $afterBuilds $targetBuilds)
                $recover = [Diagnostics.Stopwatch]::StartNew(); $back = Wait-Until 10 { Test-Page }; $tEnd = [DateTime]::UtcNow.Ticks
                Assert-Ok "restart-wait: after an update without a restart: the lock page is in front on its own desktop ($([Math]::Round($recover.Elapsed.TotalSeconds, 1)) seconds)" $back
                Write-Output (& $finishGap $tEnd $back)
                & $assertStillWorking 'after an update without a restart'
            }
            else {
                Write-Output (& $finishGap ([DateTime]::UtcNow.Ticks) $false)
                throw "restart-wait: msiexec update exited $updateCode (neither 0 nor 3010); log: $LogDir\restart-wait-update.log"
            }
        }
        catch { $rowFailure = $_ }
        finally {
            # Codex 8251203616: the sampler's cleanup runs here too, so an earlier throw cannot strand the job
            # ($finishGap already stopped it on the paths that reached it; stopping twice is harmless).
            if ($sampler) {
                if ($samplesFile) { Set-Content -Path "$samplesFile.stop" -Value '1' -Encoding ascii -ErrorAction SilentlyContinue }
                $null = Wait-Job -Job $sampler -Timeout 15 -ErrorAction SilentlyContinue
                Remove-Job -Job $sampler -Force -ErrorAction SilentlyContinue
            }
            # Cleanup on every exit, each applicable step on its own so one failure cannot skip the next; the original
            # failure is kept and a cleanup failure is its own row (Codex 8099874972). Mutants: cleanup only after the
            # update; one try around all steps (an unlock error skips the removal); printing the result without asserting;
            # a page that does not go away must fail the row even after an otherwise good run (control case: force
            # $pageGone to $false).
            if ($lockIssued) {
                try { $unlock = Send-Command 'unlock'; $unlocked = Wait-Receipt $unlock 'ok' } catch { $unlocked = $false }
                Assert-Ok 'restart-wait cleanup: the unlock is confirmed' ([bool]$unlocked)
                try { $pageGone = Wait-Until 10 { @(Get-Pages).Count -eq 0 } } catch { $pageGone = $false }
                Assert-Ok 'restart-wait cleanup: the lock page is gone after the unlock' ([bool]$pageGone)
            }
            if (-not [string]::IsNullOrEmpty($installedMsi)) {
                # Codex 8251203616: no removal beside a living installer. HasExited is proven here, live; a refused
                # kill or a failed wait leaves the removal blocked, as its own red row beside the original failure.
                $installerAlive = $false
                if ($updateProc) { try { $installerAlive = -not $updateProc.HasExited } catch { $installerAlive = $true } }
                if ($installerAlive) {
                    $removalExit = 'blocked (the installer is still running)'
                    Assert-Ok 'restart-wait cleanup: the removal is blocked while the installer still runs (kill refused or the wait failed)' $false
                } else {
                    try {
                        $remove = Start-Process msiexec.exe -ArgumentList '/x', "`"$installedMsi`"", '/qn', '/norestart' -PassThru -Wait
                        $removalExit = $remove.ExitCode
                    }
                    catch { $removalExit = 'error' }
                    Assert-Ok "restart-wait cleanup: the installed package is removed (exit $removalExit)" ($removalExit -in 0, 3010)
                }
            }
            Write-Output "RESTART WAIT ROW cleanup: older installed $oldInstalled, lock issued $lockIssued, unlock confirmed $unlocked, page gone $pageGone, installed package '$(if ($installedMsi) { Split-Path -Leaf $installedMsi } else { 'none' })' removal exit $removalExit"
            Write-Output 'RESTART WAIT ROW: updater state (persisted waiting build and waiting_for_restart in the fake API before a reboot) is not shown by this direct-MSI row — open for the laptop'
        }
        if ($rowFailure) { throw $rowFailure }
    } else {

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

    $null = Ask 'count'
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    # A second standard account, and a folder that it may use.
    $share = "$env:PUBLIC\osra-reach"; New-Item -ItemType Directory -Force $share | Out-Null; & icacls.exe $share /grant '*S-1-1-0:(OI)(CI)M' | Out-Null
    Copy-Item (Split-Path $probe) "$share\probe" -Recurse
    $password = ConvertTo-SecureString ('Osra-' + [Guid]::NewGuid().ToString('N').Substring(0, 12) + 'A1!') -AsPlainText -Force
    New-LocalUser 'OsraSecond' -Password $password | Out-Null; Add-LocalGroupMember -SID 'S-1-5-32-545' -Member 'OsraSecond' -ErrorAction SilentlyContinue
    $second = [PSCredential]::new('OsraSecond', $password)
    $names = "$share\names.txt"; $null = Ask "names $names"
    $languages = [ordered]@{ en = 'en-US'; ar = 'ar-SA'; tr = 'tr-TR'; ur = 'ur-PK'; id = 'id-ID'; ms = 'ms-MY'; fr = 'fr-FR' }
    $programBefore = [IO.File]::ReadAllBytes($program); $quiet = $false
    if ($Part -eq 'lock-screen') {
    # --- 1. The page, and what it runs with ---------------------------------------------------------------------------
    # Windows' keyboard runs already, as for a person who needs it.
    Start-Process "$env:SystemRoot\System32\osk.exe"; $null = Wait-Until 15 { @(Get-Process osk -ErrorAction SilentlyContinue).Count -eq 1 }
    $before = @(Get-Process osk -ErrorAction SilentlyContinue | ForEach-Object Id)
    $null = Wait-Until 10 { (Get-AidList) -eq 'osk' }; $listBefore = Get-AidList
    Assert-Ok "the check itself: Windows has the keyboard on its list, and nothing else ($listBefore)" ($listBefore -eq 'osk')
    # Windows gives the number of a program that has ended to another one. Mutants: know a program only by its number; leave a
    # number out for good.
    $numbers = @(& $probe screen reach-numbers); $mistakes = $LASTEXITCODE; $numbers | ForEach-Object { Write-Host "  $_" }
    Assert-Ok "the check itself: a number that comes back belongs to the new program ($mistakes wrong)" ($mistakes -eq 0 -and $numbers.Count -gt 0)
    Start-Reach 'the first lock'
    # Mutants: confirm before the page is in front; confirm never.
    $lock = Send-Command 'lock'
    Assert-Ok 'the phone locks, and gets its confirmation' (Wait-Receipt $lock 'ok')
    Assert-Page 'after the lock' 5
    $look = Ask 'look'; $desktop = $look.input; $page = @(Get-Pages)[0].ProcessId
    $strangers = @($look.windows | Where-Object { $_.program -notin 'OSRA', 'osk' } | ForEach-Object program)
    Assert-Ok "nothing else is on that desktop ($($strangers -join ', '))" ($strangers.Count -eq 0)
    # Windows lets it run only once for a person, so the first one makes room. Mutants: don't start it again; leave the first one.
    $now = @(Get-Process osk -ErrorAction SilentlyContinue | ForEach-Object Id)
    Assert-Ok "the on-screen keyboard that ran before the lock runs for the page ($($before -join ', '); now $($now -join ', '))" ($before.Count -eq 1 -and $now.Count -eq 1 -and $before[0] -notin $now -and @($look.windows | Where-Object program -eq 'osk').Count -ge 1)
    # Mutant: close the tray's page. It is the way back.
    Assert-Ok "the tray's page is there on the ordinary desktop" (Wait-Until 20 { @((Ask 'on Default').windows | Where-Object { $_.program -eq 'OSRA' -and @($_.fields).Count -eq 1 }).Count -ge 1 })
    # Mutant: leave the error windows of Windows in front.
    Assert-Ok 'the check itself: an error box comes on our desktop' (Ask 'box 12').came
    Assert-Page 'with that box' 5
    $about = Ask "program $page"
    Assert-Ok "the page runs as the person, without an administrator's rights and without those of assistive programs ($($about.user), $($about.mark))" (
        $about.user -like "*\$env:USERNAME" -and -not $about.administrator -and -not $about.assistive -and $about.mark -eq 'S-1-16-12288')
    # Mutant: hand the person's own variables on.
    $fixed = -split 'SystemRoot windir SystemDrive ComSpec PATH PATHEXT TEMP TMP ProgramData ALLUSERSPROFILE ProgramFiles ProgramW6432 ProgramFiles(x86) CommonProgramFiles PUBLIC OS COMPUTERNAME USERPROFILE HOMEDRIVE HOMEPATH APPDATA LOCALAPPDATA USERNAME USERDOMAIN DOTNET_EnableDiagnostics'
    # Windows 11 adds one of its own to each program.
    $variables = @($about.variables | Where-Object { $_ -notin $fixed -and $_ -ne 'PROCESSOR_ARCHITECTURE' })
    Assert-Ok "only our own list of variables reaches the page ($(@($about.variables).Count); not on it: $(@($about.variables | Where-Object { $_ -notin $fixed }) -join ', '))" ($variables.Count -eq 0 -and @($fixed | Where-Object { $_ -notin $about.variables }).Count -eq 0)
    $trayVariables = @((Ask "program $(@(Get-Programs 'OSRA.exe' '' | Where-Object ProcessId -ne $page)[0].ProcessId)").variables)
    Assert-Ok 'the check itself: the tray has that variable' ('OSRA_TEST_VARIABLE' -in $trayVariables)
    $foreign = @($about.libraries | Where-Object { $_ -notlike "$installDir\*" -and $_ -notlike "$env:SystemRoot\*" })
    Assert-Ok "the page has loaded only OSRA's and Windows' libraries ($($foreign -join ', '))" ($foreign.Count -eq 0)
    Assert-Ok 'from now on Windows loads only signed libraries of Microsoft into it' $about.onlyMicrosoft
    $keyboard = Ask "program $($now[0])"
    Assert-Ok "the check itself: the keyboard has the private note, and the page doesn't" ($keyboard.note -and -not $about.note)
    # Mutants: let the three start other programs; leave the note on the desktop's list; let every program of this person in.
    Start-Sleep 5; $with = Ask "with $($now[0]) $desktop"
    Assert-Ok "with the keyboard's rights Windows starts no other program ($($with.refused))" ($with.refused -eq 367)
    Assert-Ok "the check itself: with them a desktop that asks for this note opens ($($with.noted)), and one that asks for another number doesn't ($($with.another))" ($with.noted -eq 0 -and $with.another -eq 5)
    Assert-Ok "but not ours, once the keyboard is there ($($with.ours))" ($with.ours -eq 5)
    # Mutant: give only the program a list. Its first thread waits before the first step, and must not be reached then either.
    Assert-Ok "the first threads of the page and of the keyboard have their own lists" ((Test-ThreadList $page) -and (Test-ThreadList $now[0]))
    $null = Ask 'watch'
    Assert-Ok "and the same for the keyboard ($($keyboard.user))" ($keyboard.onlyMicrosoft -and -not $keyboard.administrator -and 'OSRA_TEST_VARIABLE' -notin $keyboard.variables)
    # Mutants: put the person on the desktop's list; leave the page's own list out.
    $tries = @(& $probe screen try $desktop $page)
    $tries | ForEach-Object { Write-Host "  $_" }
    Assert-Ok 'another program of the same person can neither open the desktop nor touch the page' ($tries.Count -eq 9 -and @($tries | Where-Object { $_ -notlike 'no:*' }).Count -eq 0)

    # --- 2. The PIN ---------------------------------------------------------------------------------------------------
    $heard = "$LogDir\heard.txt"; $null = Start-Other @('hear', "`"$heard`"", '300')
    $null = Wait-Until 15 { (Test-Path $heard) -and (Get-Content $heard) -contains 'ready' }
    $null = Ask "type 60 $(('37 ' * 20).Trim())"; Start-Sleep 1
    $field = [string]@((Get-Front).fields)[0]
    $got = @(Get-Content $heard | Where-Object { $_ -ne 'ready' }).Count
    Assert-Ok "20 digits typed on the page: $($field.Length) reach the field, and a listener on the ordinary desktop gets $got" ($field.Length -eq 20 -and $got -eq 0)
    $null = Ask "type 40 $(('08 ' * 20).Trim())"
    $null = Ask "type 120 $(ConvertTo-Keys $wrong) 0D"
    Assert-Ok 'a wrong PIN empties the field, and the page stays' ((Wait-Until 20 { [string]@((Get-Front).fields)[0] -eq '' }) -and (Test-Page))
    # Another resolution while the page is on its own desktop. Mutants: read the size of the screen only once; make a new page
    # without what is typed; take the change for another program's doing and empty the field.
    $null = Ask 'type 60 37 37 37'; $null = Wait-Until 5 { ([string]@((Get-Front).fields)[0]).Length -eq 3 }
    $was = $null; $size = $null
    foreach ($try in @(1280, 720), @(1024, 768), @(800, 600)) {
        $size = Ask "size $($try[0]) $($try[1])"
        if (-not $was) { $was = $size.before }
        if ($size.result -eq 0 -and ($size.after -join 'x') -ne ($was -join 'x')) { break }
    }
    if (($size.after -join 'x') -eq ($was -join 'x')) {
        Write-Host "  Windows refuses another resolution on the page's own desktop ($($size.result)): this is part of the check by hand"
    }
    else {
        foreach ($step in 'another resolution', 'the old one again') {
            if ($step -eq 'the old one again') { $size = Ask "size $($was[0]) $($was[1])" }
            $watch = [Diagnostics.Stopwatch]::StartNew(); $covers = -1; $told = @()
            while ($watch.Elapsed.TotalSeconds -lt 4) {
                $look = Get-Front
                if ($covers -lt 0 -and $look.program -eq 'OSRA' -and $look.width -eq $size.after[0] -and $look.height -eq $size.after[1]) { $covers = [Math]::Round($watch.Elapsed.TotalSeconds, 1) }
                $told += (Get-Record).inFront; Start-Sleep -Milliseconds 100
            }
            $no = @($told | Where-Object { $_ -ne $true }).Count
            Assert-Ok "${step}: the page covers the whole screen within two seconds ($($size.after -join ' x '), after $covers s)" ($covers -ge 0 -and $covers -le 2)
            Assert-Ok "${step}: the service says 'in front' all the time ($no of $($told.Count) looks say no)" ($no -eq 0)
            Assert-Ok "${step}: the three digits are still there" (([string]@((Get-Front).fields)[0]).Length -eq 3)
        }
    }
    $null = Ask 'type 40 08 08 08'
    # Mutant: leave the keys of SOS to the tray, which is on the other desktop.
    $alerts = Get-Alerts '"sos"'
    $null = Ask 'type 100 10+7A'; $sosAt = [Diagnostics.Stopwatch]::StartNew()
    Assert-Ok 'the SOS keys send an SOS from the page' (Wait-Until 20 { (Get-Alerts '"sos"') -gt $alerts })
    Assert-Page 'after the SOS'

    # --- 3. Windows' own three programs -------------------------------------------------------------------------------
    Assert-Ok 'the page has a button for accessibility' (Ask 'press Accessibility').done
    foreach ($aid in @(@('Narrator', 'Narrator'), @('Magnifier', 'Magnify'))) {
        $null = Wait-Until 5 { $aid[0] -in (Get-Front).buttons }
        # Mutants: start it on the ordinary desktop; start a second one with the second press.
        Assert-Ok "$($aid[0]) can be chosen" (Ask "press $($aid[0])").done
        Assert-Ok "$($aid[0]) runs" (Wait-Until 20 { @(Get-Process $aid[1] -ErrorAction SilentlyContinue).Count -ge 1 })
        Start-Sleep 6; Assert-Page "while $($aid[0]) runs" 10
        # Mutant: hide the buttons, so nobody can end it.
        $null = Ask 'press Accessibility'; Start-Sleep 1; $buttons = (Get-Front).buttons
        Assert-Ok "a press on Accessibility while $($aid[0]) runs leaves its three buttons there" (@('Narrator', 'Magnifier', 'On-Screen Keyboard' | Where-Object { $_ -notin $buttons }).Count -eq 0)
        # What they offer to open: their help, their settings.
        $null = Ask $(if ($aid[0] -eq 'Narrator') { 'type 1500 14+70 14+71 14+11+4E 14+12+46 70 5B+11+4E' } else { 'type 1500 70 5B+11+4D' }); Start-Sleep 2
        Assert-Page "after the keys for the help of $($aid[0])" 10
        $about = Ask "program $(@(Get-Process $aid[1])[0].Id)"
        Assert-Ok "$($aid[0]) has only the page's few rights" ($about.onlyMicrosoft -and -not $about.administrator)
        $null = Ask "press $($aid[0])"
        Assert-Ok "a second press ends $($aid[0])" (Wait-Until 10 { @(Get-Process $aid[1] -ErrorAction SilentlyContinue).Count -eq 0 })
        # Mutant: only end it. Windows starts it again later, on the ordinary desktop.
        Assert-Ok "and Windows does not keep $($aid[0]) for later" (Wait-Until 5 { (Get-AidList) -eq $listBefore })
    }
    Assert-Page 'after that'
    Stop-Reach 'the first lock' @('OSRA.exe', 'OSRA.Service.exe', 'osk.exe', 'Narrator.exe', 'Magnify.exe')
    # Mutant: let the three start programs of their own.
    $carriers = @((Ask 'watched').programs)
    Assert-Ok "nothing but the three ever has the private note ($($carriers -join ', '))" ($carriers.Count -ge 1 -and @($carriers | Where-Object { $_ -notin 'osk', 'Narrator', 'Magnify' }).Count -eq 0)
    Unlock 'after a wrong one'
    # Mutant: keep the lock in the service's record, so the page comes back at the next look.
    Start-Sleep 5
    Assert-Ok 'and the page does not come back' ((Ask 'input').input -eq 'Default' -and @(Get-Pages).Count -eq 0)
    # Mutants: leave the page's keyboard running; forget the person's own.
    Assert-Ok 'the keyboard is on the ordinary desktop again, and it is another program' ((Wait-Until 10 { @((Ask 'on Default').windows | Where-Object program -eq 'osk').Count -ge 1 }) -and @(Get-Process osk).Count -eq 1 -and @(Get-Process osk)[0].Id -notin $now)
    Assert-Ok "it has the person's own sign-in there, without the page's" (-not (Ask "program $(@(Get-Process osk)[0].Id)").onlyMicrosoft)
    # Mutant: take the person's own off the list, or leave ours on it.
    Assert-Ok "Windows' list is as before the lock ($(Get-AidList))" (Wait-Until 10 { (Get-AidList) -eq $listBefore })
    Stop-Keyboard
    $null = Ask 'type 60 37 37 37'; Start-Sleep 1
    Assert-Ok 'the check itself: on the ordinary desktop the listener hears the keys' (@(Get-Content $heard | Where-Object { $_ -eq '37' }).Count -eq 3)

    # --- 4. A program that keeps switching to the ordinary desktop -----------------------------------------------------
    $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page 'locked again' 5
    # Windows' own page for Ctrl+Alt+Del, three times. Mutants: count it like another program; leave what was typed before it.
    Set-ItemProperty HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System SoftwareSASGeneration 3 -Type DWord
    Register-ScheduledTask 'osra-test-sas' -Action (New-ScheduledTaskAction -Execute $probe -Argument 'screen sas') -User 'S-1-5-18' -RunLevel Highest | Out-Null
    $null = Ask "type 60 $(ConvertTo-Keys $digits.Substring(0, 3))"
    foreach ($i in 1..3) {
        Start-ScheduledTask 'osra-test-sas'
        Assert-Ok "the check itself: Windows' own page comes ($i)" ((Ask 'until Winlogon 15').took -ge 0)
        Start-Sleep 2; $null = Ask 'type 50 1B'
        Assert-Ok "and our desktop is back behind it ($i)" ((Ask 'until osra- 10').took -ge 0)
        Start-Sleep 3
    }
    $front = Get-Front
    Assert-Ok "the PIN field is empty after it, and the page blames no other program ($($front.words))" ([string]@($front.fields)[0] -eq '' -and $front.words -notlike '*type the PIN again*')
    Start-Sleep 5
    Assert-Ok 'and nobody is told that another program gets in the way' ((Get-Alerts 'lock_page_disturbed') -eq 0 -and @(Get-Receipts $lock | Where-Object { $_ -like '*"lost"*' }).Count -eq 0)
    # A desktop that the person made and that even SYSTEM may not open. Mutant: take it for one of Windows' own.
    $closed = Start-Other @('closed', '8'); $null = Wait-Until 5 { $closed.HasExited -or (Ask 'input').input -notlike 'osra-*' }
    Assert-Page 'after a desktop that nobody else may open' 3
    $null = $closed.WaitForExit(15000); Assert-Ok 'the check itself: that desktop was in front' ($closed.ExitCode -eq 0)
    Start-Sleep 3
    # Mutants: leave what was typed; open the field at once.
    $null = Ask "type 60 $(ConvertTo-Keys $digits.Substring(0, 3))"
    Assert-Ok 'the check itself: one switch to the ordinary desktop comes through' (Switch-Once)
    # The page says it for two seconds.
    Assert-Ok 'the PIN field is empty, and the page says why' (Wait-Until 2 { $front = Get-Front; $front -and [string]@($front.fields)[0] -eq '' -and $front.words -like '*type the PIN again*' })
    Assert-Page 'after one switch' 3
    # A slow one. The PIN can be typed in between, and SOS and the phone work.
    $switcher = Start-Other @('switch', '6000', '100')
    $away = Ask 'away 13' 30
    Assert-Ok "a switch each 6 seconds: away $($away.times) times, $($away.sum) ms in all, $($away.longest) ms at the longest" ($away.times -ge 2 -and $away.longest -lt 1000)
    while ($sosAt.Elapsed.TotalSeconds -lt 65) { Start-Sleep 1 } # within a minute the service takes two for one
    $alerts = Get-Alerts '"sos"'; $null = Ask 'type 100 10+7A'
    Assert-Ok 'meanwhile an SOS goes out' (Wait-Until 20 { (Get-Alerts '"sos"') -gt $alerts })
    # Mutant: let the page and the tray each send their own.
    Start-Sleep 3; Assert-Ok 'and it is one' ((Get-Alerts '"sos"') -eq $alerts + 1)
    # Mutant: go by the time away only. Each switch is short, and the PIN field closes each time.
    Assert-Ok 'three short switches within a minute are enough for the parent to be told' (Wait-Until 30 { (Get-Alerts 'lock_page_disturbed') -ge 1 })
    $unlock = Send-Command 'unlock'
    Assert-Ok 'and the phone can unlock' ((Wait-Receipt $unlock 'ok') -and (Ask 'until Default 10').took -ge 0 -and (Wait-Until 10 { @(Get-Pages).Count -eq 0 }))
    if (-not $switcher.HasExited) { $switcher.Kill() }
    # A quick one. Mutants: go by the longest time only; tell the parent nothing, or each time.
    $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page 'locked for the third time' 5
    $switcher = Start-Other @('switch', '100', '45')
    $away = Ask 'away 10' 30
    Write-Host "  a switch each 100 ms: away $($away.times) times, $($away.sum) ms of 10 seconds, $($away.longest) ms at the longest"
    Assert-Ok 'the parent is told that another program gets in the way' (Wait-Until 40 { (Get-Alerts 'lock_page_disturbed') -ge 1 })
    Assert-Ok 'and the phone, that the lock is not confirmed any more' (Wait-Until 40 { @(Get-Receipts $lock | Where-Object { $_ -like '*"lost"*' }).Count -ge 1 })
    if (-not $switcher.HasExited) { $switcher.Kill() }
    Assert-Ok 'only once' ((Get-Alerts 'lock_page_disturbed') -eq 1)
    Assert-Page 'when it has stopped'
    # Mutant: never take the word back.
    Assert-Ok 'and then the lock is confirmed again, after a minute' (Wait-Until 150 { @(Get-Receipts $lock)[-1] -like '*"ok"*' })
    Unlock 'after the quick one'

    # --- 5. Something ends or hangs ------------------------------------------------------------------------------------
    # Never an empty screen: the ordinary desktop, with the tray's page on it, within two seconds.
    Set-Lock; Assert-Page 'locked by the record' 60
    $took = (Ask "end $(@(Get-Pages)[0].ProcessId)").took
    Assert-Ok "the page was ended: the ordinary desktop is back after $took ms" ($took -ge 0 -and $took -le 2000)
    Assert-Page 'and a new page comes'
    $took = (Ask "end $(@(Get-Helpers)[0].ProcessId)").took
    Assert-Ok "the helper was ended: the ordinary desktop is back after $took ms" ($took -ge 0 -and $took -le 2000)
    Assert-Page 'and a new helper comes'
    $old = @(Get-Pages)[0].ProcessId
    Assert-Ok 'the check itself: the page stands still' (Ask "freeze $old").done
    $took = (Ask 'until Default 30').took
    Assert-Ok "the page hangs: the ordinary desktop is back after $took ms" ($took -ge 0 -and $took -le 13000)
    Assert-Page 'and a new page comes instead'
    $own = (Get-CimInstance Win32_Service -Filter "Name='$service'").ProcessId
    $took = (Ask "end $own").took
    Assert-Ok "the service was ended: the ordinary desktop is back after $took ms" ($took -ge 0 -and $took -le 2000)
    Assert-Page 'and Windows starts the service again, and the page comes' 120
    $own = (Get-CimInstance Win32_Service -Filter "Name='$service'").ProcessId
    $took = (Ask "end $own $(@(Get-Helpers)[0].ProcessId)").took
    Assert-Ok "the service and the helper were ended: the ordinary desktop is back after $took ms" ($took -ge 0 -and $took -le 2000)
    Assert-Page 'and both come again' 150
    # All three at once. This only says what remains.
    Restart-Service $service; Assert-Page 'after a restart of the service' 60
    $took = (Ask "end $((Get-CimInstance Win32_Service -Filter "Name='$service'").ProcessId) $(@(Get-Helpers)[0].ProcessId) $(@(Get-Pages)[0].ProcessId)").took
    Write-Host "  all three were ended at once: the ordinary desktop is back after $took ms (-1: not within 30 seconds)"
    if ((Get-Service $service).Status -ne 'Running') { $null = Wait-Until 180 { (Get-Service $service).Status -eq 'Running' }; if ((Get-Service $service).Status -ne 'Running') { Start-Service $service } }
    Assert-Page 'with the service back' 60

    # --- 6. Every language, with the real program ----------------------------------------------------------------------
    # The rule "only libraries signed by Microsoft" is on, so a library of ours that loads late would end the page.
    # A person who needs the keyboard, and a crash of the page, then of the helper. Mutant: forget it with the crash.
    Unlock 'before the crashes with the keyboard'
    Start-Process "$env:SystemRoot\System32\osk.exe"; $null = Wait-Until 15 { @(Get-Process osk -ErrorAction SilentlyContinue).Count -eq 1 }
    Start-Reach 'a later lock and two crashes'
    $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page 'with the keyboard' 10
    foreach ($what in 'page', 'helper') {
        $one = if ($what -eq 'page') { @(Get-Pages)[0].ProcessId } else { @(Get-Helpers)[0].ProcessId }
        $null = Ask "end $one"
        Assert-Ok "the $what was ended: another one comes" (Wait-Until 30 { (Test-Page) -and $one -notin @(@(Get-Pages) + @(Get-Helpers) | ForEach-Object ProcessId) })
        Assert-Ok "and the keyboard is on it" (Wait-Until 25 { @((Ask 'look').windows | Where-Object program -eq 'osk').Count -ge 1 -and (Ask 'input').input -like 'osra-*' })
    }
    # Narrator, chosen on the page, and then the helper crashes. Mutant: leave it on Windows' list.
    $null = Ask 'press Accessibility'; $null = Wait-Until 5 { 'Narrator' -in (Get-Front).buttons }; $null = Ask 'press Narrator'
    Assert-Ok 'the check itself: Narrator is on Windows'' list' (Wait-Until 20 { (Get-AidList) -like '*narrator*' })
    $one = @(Get-Helpers)[0].ProcessId; $null = Ask "end $one"
    Assert-Ok 'the helper was ended while Narrator ran: another one comes' (Wait-Until 30 { (Test-Page) -and $one -notin @(Get-Helpers | ForEach-Object ProcessId) })
    Stop-Reach 'a later lock and two crashes' @('OSRA.exe', 'OSRA.Service.exe', 'osk.exe', 'Narrator.exe') 'Magnify.exe'
    Unlock 'after the crashes'
    Assert-Ok 'and the keyboard is back on the ordinary desktop' ((Wait-Until 15 { @((Ask 'on Default').windows | Where-Object program -eq 'osk').Count -ge 1 }) -and @(Get-Process osk).Count -eq 1)
    Assert-Ok "and only the keyboard ($(Get-AidList))" ((Wait-Until 10 { (Get-AidList) -eq 'osk' }) -and @(Get-Process Narrator -ErrorAction SilentlyContinue).Count -eq 0)
    Stop-Keyboard
    New-Item -ItemType Directory -Force "$LogDir\pictures" | Out-Null
    # Language.cs says why this is not a setting of Windows.
    foreach ($language in $languages.Keys) {
        Use-Language $languages[$language]
        $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page "in $language" 10
        $page = @(Get-Pages)[0].ProcessId; $front = Get-Front
        Assert-Ok "the page speaks $language" ($front.words -like "*$(Get-Word $language 'OverlayLockedMessage')*" -and (Get-Word $language 'Accessibility') -in $front.buttons)
        $null = Ask "press $(Get-Word $language 'Accessibility')"
        Assert-Ok "its three buttons too" (Wait-Until 5 { $buttons = (Get-Front).buttons; @('AidNarrator', 'AidMagnifier', 'AidKeyboard' | Where-Object { (Get-Word $language $_) -notin $buttons }).Count -eq 0 })
        $null = Switch-Once
        $said = Wait-Until 2 { $front = Get-Front; $front -and $front.words -like "*$(Get-Word $language 'PinTypeAgain')*" }
        $null = Ask "picture $LogDir\pictures\$language.png"
        Assert-Ok "and its sentence after a switch" $said
        $null = Ask 'type 100 10+7A'
        Assert-Ok 'the answer to the SOS too' (Wait-Until 20 { (Get-Front).words -like "*$(Get-Word $language 'SosFeedbackSent')*" })
        Start-Sleep 1; $null = Ask "picture $LogDir\pictures\$language-sos.png"
        $null = Ask "press $(Get-Word $language 'SosToastOk')"
        Assert-Ok 'and when it is closed, the page can be typed into again' (Wait-Until 5 { Test-Page })
        # In the last one also the wait after too many wrong PINs.
        if ($language -eq 'fr') {
            $few = (Get-Word 'fr' 'PinWaitFew') -split '\{0\}'
            Assert-Ok 'too many wrong PINs: the page says how long to wait' (Wait-Until 60 {
                    $null = Ask "type 120 $(ConvertTo-Keys $wrong) 0D"; Start-Sleep 1
                    $words = (Get-Front).words; $words -like "*$(Get-Word 'fr' 'PinWaitOne')*" -or $words -like "*$($few[0])*$($few[1])*" })
            $waits = [Diagnostics.Stopwatch]::StartNew()
        }
        $about = Ask "program $page"
        $foreign = @($about.libraries | Where-Object { $_ -notlike "$installDir\*" -and $_ -notlike "$env:SystemRoot\*" -and $_ -ne "$hook\WebFilterProbe.dll" })
        Assert-Ok "it is still the same page after that, with only Windows' and our libraries ($($foreign -join ', '))" ((Test-Page) -and @(Get-Pages)[0].ProcessId -eq $page -and $foreign.Count -eq 0)
        # A lock that came after an unlock. Mutant: forget with the unlock that the tray is connected; then the service takes
        # it for gone after 20 seconds, closes the session on the screen, and tells the parent so.
        if ($language -eq 'en') {
            $helper = @(Get-Helpers)[0].ProcessId; $fallbacks = Get-Alerts 'tray_offline_fallback'
            $other = Wait-Until 35 { $now = @(Get-Helpers | ForEach-Object ProcessId); $now.Count -ne 1 -or $now[0] -ne $helper }
            Assert-Ok 'the page stays there for longer than 35 seconds, with the same helper' (-not $other -and (Test-Page) -and @(Get-Pages)[0].ProcessId -eq $page)
            Assert-Ok 'and nobody is told that a part of OSRA has stopped' ((Get-Alerts 'tray_offline_fallback') -eq $fallbacks)
        }
        $unlock = Send-Command 'unlock'
        Assert-Ok "the phone unlocks it" ((Wait-Receipt $unlock 'ok') -and (Ask 'until Default 10').took -ge 0 -and (Wait-Until 10 { @(Get-Pages).Count -eq 0 }))
    }
    [IO.File]::WriteAllBytes($program, $programBefore)
    # In an earlier run all three came back by themselves some minutes later.
    $back = @(Get-Process Narrator, Magnify, osk -ErrorAction SilentlyContinue | ForEach-Object ProcessName)
    Assert-Ok "none of the three has come back by itself ($($back -join ', '); $(Get-AidList))" ($back.Count -eq 0 -and (Get-AidList) -eq '')

    # --- 6b. Windows' own first page, and a program over the whole screen, on Windows 11 --------------------------------
    # Windows shows "Choose privacy settings for your device" at the first sign-in of a new account, and it stays until
    # somebody answers it. Nothing in the app may take it for harmless by its name: other apps run in the same program.
    if ((Get-CimInstance Win32_OperatingSystem).ProductType -eq 1) {
        $quiet = $true # a picture for a red row, and no list of what is open
        if (-not (Test-Path HKLM:\SOFTWARE\OSRA)) { New-Item HKLM:\SOFTWARE\OSRA | Out-Null }
        $first = Wait-Until 30 { (Ask 'look').front -eq 'WWAHost' -and @(Get-Words | Where-Object text -like '*privacy settings*').Count -ge 1 }
        Assert-Ok "the check itself: Windows' own first page is there" $first
        $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page "over Windows' own first page" 10
        Set-ItemProperty HKLM:\SOFTWARE\OSRA LockPageOnItsOwnDesktop 0 -Type DWord
        # Mutants: say "in front" for a page that lies behind; let the phone go on calling the lock done.
        Assert-Ok "behind Windows' own first page: the service says that our page is not in front" (Wait-Until 20 { $record = Get-Record; $record.page -eq 'tray' -and $record.inFront -eq $false })
        Assert-Ok 'and the phone does not call the lock done any more' (Wait-Until 40 { $all = @(Get-Receipts $lock); $all.Count -eq 0 -or $all[-1] -notlike '*"ok"*' })
        # Now as a person answers it. A click that hits nothing leaves the page there, and then this is the last row.
        $watch = [Diagnostics.Stopwatch]::StartNew(); $pressed = @()
        while ($watch.Elapsed.TotalSeconds -lt 60 -and (Ask 'look').front -eq 'WWAHost') {
            $name = Push-Word @('Next', 'Accept')
            if ($name) { $pressed += $name; $since = [Diagnostics.Stopwatch]::StartNew(); $null = Wait-Until 3 { (Ask 'look').front -ne 'WWAHost' } }
        }
        $gone = $pressed.Count -gt 0 -and (Ask 'look').front -ne 'WWAHost'
        Assert-Ok "the check itself: Windows' own first page can be answered (pressed: $($pressed -join ', '))" $gone
        if (-not $gone) { throw "Windows' own first page stays, so nothing after it can be judged." }
        # Mutant: leave our page behind.
        $ours = Wait-Until 10 { Test-TrayPage }; $took = [Math]::Round($since.Elapsed.TotalSeconds, 1)
        Assert-Ok "after it our page is in front within ten seconds ($took s after the last button)" ($ours -and $took -le 10)
        Assert-Ok 'and the service says so' (Wait-Until 5 { (Get-Record).inFront -eq $true })
        Start-Sleep 5; Assert-Ok 'and it stays there' (Test-TrayPage)
        $unlock = Send-Command 'unlock'; $null = Wait-Receipt $unlock 'ok'
        # An ordinary program over the whole screen, Windows' Settings, and an ordinary app that runs in the same program as
        # Windows' own first page. Mutants: leave our page behind one of them; make an exception for that program's name.
        $number = 0
        foreach ($what in 'Edge', 'Settings', 'an ordinary app in WWAHost') {
            $number++; $row = "page in front, app ${number}:"
            $app = if ($what -eq 'Edge') { 'msedge' } else { 'ApplicationFrameHost' }; $full = $what -ne 'Settings'
            if ($what -eq 'Edge') { Start-Process msedge '--app=about:blank', '--start-fullscreen', '--no-first-run' }
            elseif ($full) {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\full-screen-app.ps1" "$env:TEMP\full-screen-app"
                Assert-Ok "$row check, it runs" ($LASTEXITCODE -eq 0 -and (Wait-Until 30 { @(Get-Programs 'WWAHost.exe' '-ServerName:App.wwa').Count -ge 1 }))
            }
            else {
                # As a person does it, with the Windows key and M, then I. Windows leaves a program that a script starts behind the consoles.
                $null = Ask 'type 1500 5B+4D'; $null = Ask 'type 3000 5B+49'
            }
            $there = Wait-Until 30 { $front = Get-Front; $front.program -eq $app -and (-not $full -or $front.height -ge 768) }
            if (-not $full) { $null = Ask 'type 1500 5B+26' }
            $front = Get-Front; $size = "$(if ($front.program -eq $app) { "$($front.width) x $($front.height)" })"
            # The app of Windows is as large as it gets, above the taskbar.
            Assert-Ok "$row check, large enough ($size)" ($there -and $size -and $front.width -ge 1000 -and $front.height -ge $(if ($full) { 768 } else { 700 }))
            $lock = Send-Command 'lock'; $null = Wait-Until 90 { (Get-Record).page -ne '(none)' }
            Assert-Ok "$row front" (Wait-Until 10 { Test-TrayPage })
            Assert-Ok "$row report" ((Wait-Until 5 { (Get-Record).inFront -eq $true }) -and (Wait-Receipt $lock 'ok' 40))
            if ($number -eq 3) {
                # Only a measurement, no row (osra-security#241): what comes after the window was made small once.
                $asked = (Ask 'small').asked; $since = [Diagnostics.Stopwatch]::StartNew(); $came = Wait-Until 10 { Test-TrayPage }
                Write-Host "  measured, app 3: asked $asked, front $came after $([Math]::Round($since.Elapsed.TotalSeconds, 1)) s, report $(Wait-Until 5 { (Get-Record).inFront -eq $true }), still runs $(@(Get-Programs 'WWAHost.exe' '-ServerName:App.wwa').Count -ge 1)"
            }
            $unlock = Send-Command 'unlock'; $null = Wait-Receipt $unlock 'ok'
            Get-Process msedge, SystemSettings, WWAHost -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            $null = Wait-Until 10 { (Get-Front).program -ne $app }
        }
        Remove-ItemProperty HKLM:\SOFTWARE\OSRA LockPageOnItsOwnDesktop; $null = Wait-Until 10 { @(Get-Pages).Count -eq 0 }
        # The same app 3 against the page on its own desktop. Mutant: end the app, or show the page behind it.
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\full-screen-app.ps1" "$env:TEMP\full-screen-app"
        $there = Wait-Until 30 { $front = Get-Front; $front.program -eq 'ApplicationFrameHost' -and $front.height -ge 768 }
        Assert-Ok 'own desktop, app 3: check, large enough' $there
        $lock = Send-Command 'lock'; $null = Wait-Until 90 { (Get-Record).page -ne '(none)' }
        Assert-Page 'own desktop, app 3' 10
        Assert-Ok 'own desktop, app 3: report' ((Wait-Until 5 { (Get-Record).inFront -eq $true }) -and (Wait-Receipt $lock 'ok' 40))
        $unlock = Send-Command 'unlock'; $null = Wait-Receipt $unlock 'ok'; $null = Wait-Until 10 { @(Get-Pages).Count -eq 0 }
        Assert-Ok 'own desktop, app 3: it still runs after the unlock' (@(Get-Programs 'WWAHost.exe' '-ServerName:App.wwa').Count -ge 1)
        Get-Process WWAHost -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        $null = Wait-Until 10 { (Get-Front).program -ne 'ApplicationFrameHost' }
        $quiet = $false
    }

    Set-Lock; Assert-Page 'before it is switched off' 60

    # --- 7. Switched off, an account without a password, and a removal during a lock -----------------------------------
    # Mutants: read the switch only at the start; leave the page there.
    if (-not (Test-Path HKLM:\SOFTWARE\OSRA)) { New-Item HKLM:\SOFTWARE\OSRA | Out-Null }
    Set-ItemProperty HKLM:\SOFTWARE\OSRA LockPageOnItsOwnDesktop 0 -Type DWord
    Assert-Ok "switched off: the tray's page is the one in front, and it is written down so" ((Wait-Until 20 { (Get-Record).page -eq 'tray' }) -and (Ask 'until Default 10').took -ge 0 -and (Wait-Until 20 { $front = Get-Front; $front -and $front.program -eq 'OSRA' -and @($front.fields).Count -eq 1 -and @(Get-Pages).Count -eq 0 }))
    # A PIN typed while the page takes the front back. The app may send an Escape then, so one comes after each number here.
    # Mutant: let Escape empty the field or close the page.
    $row = 'three numbers typed on that page with Escape in between are all in the field, and the page stays'
    if (Wait-Until 10 { Test-TrayPage }) {
        $null = Ask "type 60 $((ConvertTo-Keys $digits.Substring(0, 3)).Replace(' ', ' 1B ')) 1B"
        $stayed = Wait-Until 5 { (Test-TrayPage) -and (Get-NumberCount (Get-Front)) -eq 3 }
        if (-not $stayed) {
            # Lost numbers, a page that lost the front, or no page at all?
            $page = (Ask 'look').windows | Where-Object { $_.program -eq 'OSRA' -and @($_.fields).Count -eq 1 } | Select-Object -First 1
            Write-Host (Get-TypedLine $page)
        }
        Assert-Ok $row $stayed
    }
    # Without the front the numbers would go to another program. It is red all the same.
    else { Assert-Ok "${row}: not measured, because the page didn't come to the front, and nothing was typed" $false }
    # Ctrl+Alt+Del. Mutant: pull the page in front of Windows' own.
    Start-ScheduledTask 'osra-test-sas'
    Assert-Ok "the check itself: Windows' own page comes over the tray's" ((Ask 'until Winlogon 15').took -ge 0)
    $stays = $true
    foreach ($look in 1..16) { Start-Sleep -Milliseconds 250; if ((Ask 'input').input -ne 'Winlogon') { $stays = $false } }
    Assert-Ok "and OSRA leaves Windows' own page alone for four seconds" $stays
    $null = Ask 'type 50 1B'
    Assert-Ok "after it the tray's page is in front again" ((Ask 'until Default 10').took -ge 0 -and (Wait-Until 10 { Test-TrayPage }))
    $sent = Get-Alerts '"sos"'
    $null = Ask 'type 60 10+7A'
    Assert-Ok "the SOS keys send an SOS from the tray's page" (Wait-Until 20 { (Get-Alerts '"sos"') -gt $sent })
    # A program with the name of Windows' sign-in, but from another folder, runs from here to the end of the next rows.
    # Mutant: go by the name, and take somebody else's desktop for Windows' own page.
    $twin = "$env:TEMP\LogonUI.exe"; Copy-Item "$env:SystemRoot\System32\ping.exe" $twin
    $twin = Start-Process $twin '-t', '127.0.0.1' -PassThru -WindowStyle Hidden; $started.Add($twin)
    Assert-Ok "the check itself: in this session only another program has the name of Windows' sign-in" (Wait-Until 60 { @(Get-Process LogonUI -ErrorAction SilentlyContinue | Where-Object SessionId -eq $twin.SessionId | ForEach-Object Id) -join ',' -eq "$($twin.Id)" })
    # Something covers it for longer than ten seconds. Mutants: say nothing; take another program's desktop for Windows' own.
    # Counted from before the restart: something may cover it already then, and the next alert would wait for an hour.
    $alerts = Get-Alerts 'lock_page_disturbed'
    Restart-Service $service; $null = Wait-Until 60 { (Get-Record).page -eq 'tray' }
    $lock = Send-Command 'lock'; $confirmed = Wait-Receipt $lock 'ok' 40
    Write-Host "  confirmed before that: $confirmed"
    $closed = Start-Other @('closed', '45')
    Assert-Ok 'covered by another program: the service knows that its page is not in front' (Wait-Until 15 { $record = Get-Record; $record.page -eq 'tray' -and $record.inFront -eq $false })
    Assert-Ok 'the parent is told of it' (Wait-Until 40 { (Get-Alerts 'lock_page_disturbed') -gt $alerts })
    Assert-Ok 'and the phone does not call the lock confirmed any more' (Wait-Until 30 { $all = @(Get-Receipts $lock); $all.Count -eq 0 -or $all[-1] -notlike '*"ok"*' })
    $null = $closed.WaitForExit(60000); Assert-Ok 'the check itself: that desktop was in front' ($closed.ExitCode -eq 0)
    Assert-Ok "the check itself: the program with that name ran all the time" (-not $twin.HasExited)
    $twin.Kill()
    # Every start of the whole run. Mutant: start one of the three without the rule, or go on when Windows hasn't taken it.
    $all = Ask 'counted'
    Assert-Ok "Windows' three programs, started for the lock page: $($all.starts) starts, and for $($all.alone) of them Windows says that they may start no other program" ($all.starts -gt 0 -and $all.starts -eq $all.alone)
    # The tray hangs during a second lock. It is still connected, so only its silence tells. Mutant: look at the connection only.
    $unlock = Send-Command 'unlock'; $null = Wait-Receipt $unlock 'ok'
    $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'
    Assert-Ok "a second lock: the tray's page is in front" (Wait-Until 10 { Test-TrayPage })
    $old = @(Get-CimInstance Win32_Process -Filter "Name='OSRA.exe'" | ForEach-Object ProcessId)
    Assert-Ok 'the check itself: the tray stands still' ($old.Count -eq 1 -and (Ask "freeze $($old[0])").done)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $again = Wait-Until 60 { @(Get-CimInstance Win32_Process -Filter "Name='OSRA.exe'" | Where-Object ProcessId -in $old).Count -eq 0 -and (Test-TrayPage) }
    Assert-Ok "the tray hangs during a second lock: a new one shows the page ($([Math]::Round($watch.Elapsed.TotalSeconds, 1)) seconds)" $again
    Remove-ItemProperty HKLM:\SOFTWARE\OSRA LockPageOnItsOwnDesktop
    Assert-Page 'switched on again'
    while ($waits.Elapsed.TotalSeconds -lt 75) { Start-Sleep 1 } # the wait after the wrong PINs
    Unlock 'after all that'
    # Many children have no password. Windows Server may refuse to take it away; then there is nothing to test here.
    $blank = $true
    & net.exe accounts /minpwlen:0 | Out-Null
    try { ([ADSI]"WinNT://$env:COMPUTERNAME/$env:USERNAME,user").SetPassword('') } catch { $blank = $false; Write-Host "  this machine keeps the password: $($_.Exception.Message)" }
    $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'
    Assert-Page $(if ($blank) { 'for an account without a password' } else { 'before the removal' }) 10
    $p = Start-Process msiexec.exe -ArgumentList '/x', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$LogDir\screen-remove.log`"" -PassThru -Wait
    $took = (Ask 'until Default 5').took
    Assert-Ok "a removal during a lock ends on the ordinary desktop ($took ms, exit $($p.ExitCode))" ($p.ExitCode -eq 0 -and $took -ge 0)
    Assert-Ok 'and nothing of OSRA runs any more' (@(Get-CimInstance Win32_Process -Filter "Name LIKE 'OSRA%'").Count -eq 0)
    } else {
    # --- The other part: Windows doesn't let its three programs come to the page ------------------------------------------------------
    # LockPageNotes says how many of them still get their note. Never the ordinary desktop then: the page speaks by itself.
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if (-not (Test-Path HKLM:\SOFTWARE\OSRA)) { New-Item HKLM:\SOFTWARE\OSRA | Out-Null }
    $aloud = Get-Word 'en' 'ReadAloud'; $label = (Get-Word 'en' 'PairingPinLabel').TrimEnd(':', ' '); $three = 'Narrator', 'Magnifier', 'On-Screen Keyboard'; $keys = '1', '2', '3', '4', '5', '6', '7', '8', '9', '0'
    Use-Language 'en-US'
    # The keyboard still gets its note, and Narrator doesn't. Windows also refuses this account a second sign-in, as it may for
    # one of a school or a company: nothing here needs that any more. Mutants: leave the keyboard there, half of the help; stay silent.
    Set-ItemProperty HKLM:\SOFTWARE\OSRA LockPageNotes 1 -Type DWord; Set-Refused "*$sid"
    $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page 'with one note' 10
    $null = Ask 'press Accessibility'; $null = Wait-Until 5 { 'On-Screen Keyboard' -in (Get-Front).buttons }; $null = Ask 'press On-Screen Keyboard'
    Assert-Ok 'the keyboard comes to the page, also when Windows refuses a second sign-in' (Wait-Until 20 { @((Ask 'look').windows | Where-Object program -eq 'osk').Count -ge 1 })
    Start-Sleep 3; $page = @(Get-Pages)[0].ProcessId; $null = Ask 'press Narrator'
    Assert-Ok 'Narrator is refused: none of the three is left' (Wait-Until 15 { @(Get-Process Narrator, Magnify, osk -ErrorAction SilentlyContinue).Count -eq 0 -and $aloud -in (Get-Front).buttons })
    $buttons = @((Get-Front).buttons)
    Assert-Ok "the same page now helps by itself ($($buttons -join ', '))" ((Test-Page) -and @(Get-Pages)[0].ProcessId -eq $page -and '5' -in $buttons -and @(@($three) + 'Accessibility' | Where-Object { $_ -in $buttons }).Count -eq 0)
    Assert-Ok 'and speaks at once, because Narrator was asked for' (Wait-Until 10 { ((Get-Said) -join ' ') -like "*$label*" })
    Assert-Ok "and Windows keeps none of them for later ($(Get-AidList))" (Wait-Until 5 { (Get-AidList) -eq '' })
    Unlock 'after the refusal in the middle'
    Set-Refused ''

    # None of them gets it, also not the first.
    Start-Process "$env:SystemRoot\System32\osk.exe"; $null = Wait-Until 15 { @(Get-Process osk -ErrorAction SilentlyContinue).Count -eq 1 }
    $before = @(Get-Process osk -ErrorAction SilentlyContinue | ForEach-Object Id)
    Set-ItemProperty HKLM:\SOFTWARE\OSRA LockPageNotes 0 -Type DWord
    $lock = Send-Command 'lock'
    # The service asks for commands once a minute. Until then the computer is open, as the phone's Unlock has left it, and the
    # phone doesn't call the new Lock done. The ten seconds count from the lock.
    $arrived = Wait-Until 90 { (Get-Record).page -ne '(none)' }; $since = [Diagnostics.Stopwatch]::StartNew()
    Assert-Ok 'the check itself: the lock has come' $arrived
    # Mutants: no page at all while a program for accessibility is open; the ordinary desktop for whoever needs one.
    Assert-Page 'no note, with the keyboard running' 10
    # From here on there is one at every look. Mutant: take it away while another one starts.
    $gap = [TimeSpan]::Zero; $longest = $gap; $last = $since.Elapsed
    while ($since.Elapsed.TotalSeconds -lt 40) {
        $there = Test-Page; $now = $since.Elapsed
        $gap = if ($there) { [TimeSpan]::Zero } else { $gap + ($now - $last) }
        if ($gap -gt $longest) { $longest = $gap }
        $last = $now; Start-Sleep -Milliseconds 500
    }
    Assert-Ok "and in 40 seconds never away for ten ($([Math]::Round($longest.TotalSeconds, 1)))" ($longest.TotalSeconds -lt 10)
    Assert-Ok 'and the phone calls the lock done only with it there' (Wait-Receipt $lock 'ok' 40)
    # Mutants: buttons that lead to nothing; no number keys.
    $buttons = @((Get-Front).buttons)
    Assert-Ok "the page has number keys and a button to read it aloud, and none for the three ($($buttons -join ', '))" ($aloud -in $buttons -and @($keys | Where-Object { $_ -notin $buttons }).Count -eq 0 -and @(@($three) + 'Accessibility' | Where-Object { $_ -in $buttons }).Count -eq 0)
    New-Item -ItemType Directory -Force "$LogDir\pictures" | Out-Null; $null = Ask "picture $LogDir\pictures\help-en.png"
    # Mutant: speak without being asked, though nobody uses Narrator.
    Assert-Ok 'it is silent until somebody asks for it' ((Get-Said).Count -eq 0)
    $null = Ask "press $aloud"; $alerts = Get-Alerts '"sos"'
    Assert-Ok 'then it says what it is and which part has the keys' (Wait-Until 10 { ((Get-Said) -join ' ') -like "*$(Get-Word 'en' 'OverlayLockedMessage')*$label*" })
    # Mutants: the SOS waits for the end of the speech; it is only shown; it is said and then cut off by the next part.
    $null = Ask 'type 100 10+7A'
    Assert-Ok 'an SOS goes out while the page speaks' (Wait-Until 20 { (Get-Alerts '"sos"') -gt $alerts })
    Assert-Ok 'its answer is shown and said, as with Narrator' (Wait-Until 20 { (Get-Front).words -like "*$(Get-Word 'en' 'SosFeedbackSent')*" -and (Get-Word 'en' 'SosFeedbackSending') -in (Get-Said) -and (Get-Word 'en' 'SosFeedbackSent') -in (Get-Said) })
    $null = Ask "press $(Get-Word 'en' 'SosToastOk')"; $null = Wait-Until 10 { Test-Page }
    # Right after the answer has gone. Mutant: shut the field or lay the page out anew when the answer closes.
    $null = Ask 'type 40 37 38 39'
    Assert-Ok 'three keys right after the answer to the SOS are three digits' (Wait-Until 5 { ([string]@((Get-Front).fields)[0]).Length -eq 3 })
    # With the mouse, as with a finger, and only when the keys look switched on, as a person would. The row says how long that
    # took and which taps met a key that was off. Mutants: a key that does nothing; one that says its number.
    $shut = [Diagnostics.Stopwatch]::StartNew(); $on = Wait-Until 10 { $front = Get-Front; '1' -in $front.buttons -and '1' -notin $front.off }
    Assert-Ok "the number keys are switched on ($([Math]::Round($shut.Elapsed.TotalSeconds, 1)) seconds)" $on
    $null = Ask "type 40 $(('08 ' * 8).Trim())"; $null = Wait-Until 5 { [string]@((Get-Front).fields)[0] -eq '' }
    # The same key twice: with one digit in it, the PIN field has the same text as that key, and the tap must go to the key.
    $null = Ask 'click 7'; $null = Ask 'click 7'
    Assert-Ok 'the same number key twice makes two digits' (Wait-Until 5 { ([string]@((Get-Front).fields)[0]).Length -eq 2 })
    $null = Ask "type 40 $(('08 ' * 8).Trim())"; $null = Wait-Until 5 { [string]@((Get-Front).fields)[0] -eq '' }; $count = (Get-Said).Count
    $tap = 0; $long = @(); $met = @(foreach ($digit in $wrong.ToCharArray()) { $tap++; if (-not (Ask "click $digit").on) { $tap }; $long += ([string]@((Get-Front).fields)[0]).Length })
    Assert-Ok "the number keys write into the PIN field (off at tap: $($met -join ', '); digits after each tap: $($long -join ', '))" (Wait-Until 5 { ([string]@((Get-Front).fields)[0]).Length -eq $wrong.Length })
    Assert-Ok 'for each of them the page says only that there was one' (@((Get-Said) | Select-Object -Skip $count | Where-Object { $_ -eq (Get-Word 'en' 'DigitEntered') }).Count -eq $wrong.Length)
    $null = Ask "click $([char]0x232B)"
    Assert-Ok 'the last key takes one away, and the page says so' ((Wait-Until 5 { ([string]@((Get-Front).fields)[0]).Length -eq $wrong.Length - 1 }) -and (Get-Said)[-1] -eq (Get-Word 'en' 'DigitDeleted'))
    $null = Ask "click $(Get-Word 'en' 'OverlayUnlockButton')"
    Assert-Ok 'a wrong PIN is shown and said, and the page stays' ((Wait-Until 20 { (Get-Front).words -like "*$(Get-Word 'en' 'PinWrong')*" -and (Get-Word 'en' 'PinWrong') -in (Get-Said) }) -and (Test-Page))
    # Mutants: say nothing; let the Tab key stop at the numbers.
    $parts = @()
    foreach ($i in 1..4) {
        $null = Ask 'type 700 09'; $focus = Ask 'focus'; $stop = if ($focus.field) { $label } else { $focus.text }
        $parts += "$stop$(if ((Get-Said)[-1] -ne $stop) { ' (said: ' + (Get-Said)[-1] + ')' })"
    }
    Assert-Ok "the Tab key goes through the parts, and each one is said ($($parts -join ', '))" (@($parts | Where-Object { $_ -notin $label, $aloud, (Get-Word 'en' 'OverlayUnlockButton') }).Count -eq 0 -and @($parts | Select-Object -Unique).Count -eq 3)
    Assert-Ok "and there was sound ($(Get-Sound) bytes)" ((Get-Sound) -gt 10000)
    Assert-Ok 'nothing it has said has a number in it' ((Get-Said).Count -gt 10 -and @((Get-Said) | Where-Object { $_ -match '\d' }).Count -eq 0)
    # After another desktop was in front the field is empty and shut for two seconds. Mutant: keys that look as if they worked.
    $null = Switch-Once
    Assert-Ok 'after a switch the number keys are switched off, like the field' (Wait-Until 2 { $front = Get-Front; @($keys | Where-Object { $_ -notin $front.off }).Count -eq 0 })
    Assert-Ok 'and come back by themselves' (Wait-Until 10 { $front = Get-Front; '5' -in $front.buttons -and '5' -notin $front.off })
    $null = Ask 'click 5'
    Assert-Ok 'and then they write again' (Wait-Until 5 { ([string]@((Get-Front).fields)[0]).Length -eq 1 })
    # Mutant: the page after a crash is silent, for somebody who can't see it.
    $page = @(Get-Pages)[0].ProcessId; $null = Ask "end $page"
    Assert-Ok 'the page was ended: another one comes' (Wait-Until 30 { (Test-Page) -and @(Get-Pages)[0].ProcessId -ne $page })
    Assert-Ok 'and it goes on speaking' (Wait-Until 10 { (Get-Said).Count -ge 1 })
    # The right PIN, begun while the field is shut. Mutant: ask the service with the rest, which counts as a wrong try.
    $again = Get-Word 'en' 'PinTypeAgain'; $tries = Get-CountedPins
    Assert-Ok 'the check itself: a switch comes through before the PIN' (Switch-Once)
    $null = Wait-Until 2 { '5' -in (Get-Front).off }
    $null = Ask "type 40 $(ConvertTo-Keys $digits.Substring(0, 2))"
    $null = Wait-Until 10 { $front = Get-Front; '5' -in $front.buttons -and '5' -notin $front.off -and $front.words -notlike "*$again*" }
    Assert-Ok 'the check itself: two digits came while the field was shut' ([string]@((Get-Front).fields)[0] -eq '')
    $null = Ask "type 40 $(ConvertTo-Keys $digits.Substring(2)) 0D"
    Assert-Ok 'a right PIN without its beginning: the page asks for the PIN again' (Wait-Until 5 { $front = Get-Front; [string]@($front.fields)[0] -eq '' -and $front.words -like "*$again*" })
    Start-Sleep 2; $now = Get-CountedPins
    Assert-Ok "and it isn't counted as a wrong try ($tries, then $now)" ($now -eq $tries -and (Test-Page))
    $null = Ask "type 40 $(ConvertTo-Keys $digits) 0D"
    Assert-Ok 'and the same PIN, typed again at once, opens' ((Ask 'until Default 10').took -ge 0 -and (Wait-Until 10 { @(Get-Pages).Count -eq 0 -and @(Get-Helpers).Count -eq 0 }))
    $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page 'locked again without a note' 10
    Unlock 'without the note'
    Assert-Ok "and the person's own keyboard is still the same program" ((@(Get-Process osk -ErrorAction SilentlyContinue | ForEach-Object Id) -join ',') -eq ($before -join ','))
    Stop-Keyboard

    # Mutant: read what an older page with the same process number has said.
    $old = Start-Other @('said'); $null = $old.WaitForExit(15000)
    Assert-Ok 'the check itself: what an older page with the same number has said is gone' ($old.HasExited -and $old.ExitCode -eq 0)
    # These machines have only English voices. Mutants: read with the wrong one; offer a button that leads to nothing; say nothing about it.
    foreach ($language in 'ar', 'fr') {
        Use-Language $languages[$language]
        $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page "no voice, in $language" 10
        $front = Get-Front; $null = Ask "picture $LogDir\pictures\help-$language.png"
        Assert-Ok "a sentence says that the page can't be read aloud, and there is no button for it" ($front.words -like "*$(Get-Word $language 'NoVoice')*" -and (Get-Word $language 'ReadAloud') -notin $front.buttons -and '5' -in $front.buttons)
        $null = Ask 'click 5'
        Assert-Ok 'its number keys work' (Wait-Until 5 { ([string]@((Get-Front).fields)[0]).Length -eq 1 })
        $said = Get-Said
        Assert-Ok "and it never speaks with a voice of another language (page $(@(Get-Pages | ForEach-Object ProcessId) -join ', '); said: $($said -join ' / '))" ($said.Count -eq 0)
        $unlock = Send-Command 'unlock'; $null = Wait-Receipt $unlock 'ok'; $null = Wait-Until 10 { @(Get-Pages).Count -eq 0 }
    }
    Remove-ItemProperty HKLM:\SOFTWARE\OSRA LockPageNotes; [IO.File]::WriteAllBytes($program, $programBefore)
    Set-Lock; Assert-Page 'and with the note again' 60
    Assert-Ok 'its button for accessibility is there' (Wait-Until 10 { 'Accessibility' -in (Get-Front).buttons })

    # The service itself decides that the day is used up, without a command from the phone. Mutants: leave this page to the
    # program in the account, on the ordinary desktop; let it stay although a parent has given more time.
    Stop-Service $service; Remove-Item $locks -Force; & $probe limit $database 'ci-screen'; if ($LASTEXITCODE) { throw 'The daily limit was not written' }
    Start-Service $service
    Assert-Page 'the time of the day is used up' 120
    Assert-Ok 'and the page says so' ((Get-Front).words -like "*$(Get-Word 'en' 'OverlayScreenTimeMessage')*")
    & $probe more $database 'ci-screen' 15 0; if ($LASTEXITCODE) { throw 'The extra time was not written' }
    Assert-Ok 'with extra time from a parent the ordinary desktop is back by itself' ((Wait-Until 90 { @(Get-Pages).Count -eq 0 -and @(Get-Helpers).Count -eq 0 }) -and (Ask 'input').input -eq 'Default')
    }
    }
}
finally {
    [IO.File]::WriteAllBytes($hosts, $hostsBefore)
    foreach ($p in $started) { if (-not $p.HasExited) { $p.Kill() } }
    if ($api -and -not $api.HasExited) { $api.Kill() }
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2, 3 } -MaxEvents 60 -ErrorAction SilentlyContinue | Sort-Object TimeCreated |
        ForEach-Object { "$($_.TimeCreated.ToUniversalTime().ToString('HH:mm:ss')) $($_.ProviderName): $($_.Message)" } | Set-Content "$LogDir\screen-events.txt" -Encoding utf8
    if ($failures.Count) { Get-Content "$LogDir\screen-events.txt" -Tail 120 }
}
if ($failures.Count) { throw "$($failures.Count) rows failed:`n$($failures -join "`n")" }
if ($RestartWait) { Write-Host 'Restart-wait row finished.' } else { Write-Host 'Lock screen test finished.' }
