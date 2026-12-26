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
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Namespace Lock -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
'@
# The buttons and links in the window in front, also in a page of Windows itself, which has none of the old kind.
function Get-Links {
    try {
        $window = [Windows.Automation.AutomationElement]::FromHandle([Lock.Native]::GetForegroundWindow())
        $kinds = [Windows.Automation.OrCondition]::new(@('Button', 'Hyperlink' | ForEach-Object {
                    [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::$_) }))
        return @($window.FindAll([Windows.Automation.TreeScope]::Descendants, $kinds) | ForEach-Object { $_ })
    } catch { Write-Host "  the parts of the window can't be read: $_"; return @() }
}
function Push-Link([string[]]$Names) {
    foreach ($link in Get-Links) {
        try {
            if ($link.Current.Name -notin $Names -or -not $link.Current.IsEnabled) { continue }
            $name = $link.Current.Name; $link.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke(); return $name
        } catch { Write-Host "  not pressed: $_" }
    }
    return ''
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

    # --- Trial: Windows' own first page ------------------------------------------------------------
    Add-Type -Namespace Trial -Name Mouse -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);
[DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string kind, string name);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr window, System.Text.StringBuilder name, int size);
'@
    function Say([string]$What) { Write-Host "TRIAL $((Get-Date).ToUniversalTime().ToString('HH:mm:ss')) $What" }
    $script:shots = 0
    function Get-Words {
        $script:shots++; $file = "$LogDir\pictures\words-$($script:shots).png"; New-Item -ItemType Directory -Force "$LogDir\pictures" | Out-Null
        try {
            $null = Ask "picture $file"
            return @(powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\words.ps1" $file | ConvertFrom-Json | ForEach-Object { $_ })
        } catch { Say "no words: $_"; return @() }
    }
    function Say-Words([string]$When) { $words = Get-Words; Say "${When}: front $((Ask 'look').front); reads: $(@($words | ForEach-Object { "$($_.text) [$($_.x),$($_.y)]" }) -join ' | ')"; return $words }
    function Push-Word([string[]]$Names) {
        foreach ($word in Get-Words) {
            $text = $word.text -replace '^Lea.{1,2} more$', 'Learn more' # the reader takes 'rn' for 'm'
            if ($text -notin $Names) { continue }
            $null = [Trial.Mouse]::SetCursorPos($word.x, $word.y); Start-Sleep -Milliseconds 200
            [Trial.Mouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 60; [Trial.Mouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
            return $word.text
        }
        return ''
    }
    function Show-Raw {
        $window = [Lock.Native]::GetForegroundWindow(); $kids = @(); $child = [IntPtr]::Zero
        do { $child = [Trial.Mouse]::FindWindowEx($window, $child, $null, $null); if ($child -ne [IntPtr]::Zero) { $kind = [Text.StringBuilder]::new(200); $null = [Trial.Mouse]::GetClassName($child, $kind, 200); $kids += "$kind" } } while ($child -ne [IntPtr]::Zero -and $kids.Count -lt 30)
        Say "child windows: $($kids -join ', ')"
        try {
            $walker = [Windows.Automation.TreeWalker]::RawViewWalker; $found = [Collections.Generic.List[string]]::new()
            $todo = [Collections.Generic.Queue[object]]::new(); $todo.Enqueue([Windows.Automation.AutomationElement]::FromHandle($window)); $clock = [Diagnostics.Stopwatch]::StartNew()
            while ($todo.Count -and $found.Count -lt 120 -and $clock.Elapsed.TotalSeconds -lt 20) {
                $one = $todo.Dequeue(); $found.Add("$($one.Current.ControlType.ProgrammaticName -replace '^ControlType.') '$($one.Current.Name)'")
                $next = $walker.GetFirstChild($one); while ($next) { $todo.Enqueue($next); $next = $walker.GetNextSibling($next) }
            }
            Say "raw view: $($found -join '; ')"
        } catch { Say "raw view: $_" }
    }
    function Get-Shown { return @(Get-Process | Where-Object MainWindowHandle -ne 0 | ForEach-Object { "$($_.Id) $($_.ProcessName)" }) }
    if (-not (Test-Path HKLM:\SOFTWARE\OSRA)) { New-Item HKLM:\SOFTWARE\OSRA | Out-Null }
    Say "size: $((Get-CimInstance Win32_VideoController | ForEach-Object { "$($_.CurrentHorizontalResolution) x $($_.CurrentVerticalResolution)" }) -join ', ')"
    $null = Wait-Until 30 { (Ask 'look').front -eq 'WWAHost' }; $null = Say-Words 'before the lock'; Show-Raw
    $lock = Send-Command 'lock'; $null = Wait-Receipt $lock 'ok'; Assert-Page "over Windows' own first page" 10
    Set-ItemProperty HKLM:\SOFTWARE\OSRA LockPageOnItsOwnDesktop 0 -Type DWord
    $null = Wait-Until 20 { $record = Get-Record; $record.page -eq 'tray' -and $record.inFront -eq $false }; Say "record: $(Get-Record | ConvertTo-Json -Compress)"
    $null = Say-Words "tray's page, behind"; $before = Get-Shown
    Say "pressed: $(Push-Word @('Learn more'))"; Start-Sleep 4
    $null = Say-Words 'after Learn more'; Say "new windows: $(@(Get-Shown | Where-Object { $_ -notin $before }) -join ', ')"
    $pressed = Push-Word @('Back', 'Close', 'OK', 'Done'); Say "pressed: $pressed"; if (-not $pressed) { $null = Ask 'type 700 1B' }; Start-Sleep 2; $null = Say-Words 'and back'
    $watch = [Diagnostics.Stopwatch]::StartNew(); $ours = $false
    while ($watch.Elapsed.TotalSeconds -lt 150 -and -not $ours) {
        if ((Ask 'look').front -ne 'WWAHost') { $ours = Wait-Until 3 { Test-TrayPage }; Say "ours after the page: $ours; front $((Ask 'look').front)"; if (-not $ours) { $null = Say-Words 'not ours'; $null = Ask 'type 700 1B' } ; if ($ours) { break } }
        $null = Say-Words 'answering'; $name = Push-Word @('Next', 'Accept'); Say "pressed: $name"
        if (-not $name) { $null = Ask 'type 500 22 22' }
        Start-Sleep 2
    }
    $null = Say-Words 'at the end of it'; Say "record: $(Get-Record | ConvertTo-Json -Compress)"
    $unlock = Send-Command 'unlock'; $null = Wait-Receipt $unlock 'ok'; Start-Sleep 3
    # Two ordinary programs over the whole screen, one after the other.
    foreach ($app in 'settings', 'edge') {
    if ($app -eq 'settings') { Start-Process 'ms-settings:display' } else { Start-Process msedge '--app=about:blank', '--start-fullscreen', '--no-first-run' }
    $name = @{ settings = 'ApplicationFrameHost'; edge = 'msedge' }[$app]
    Say "$app came: $(Wait-Until 30 { (Ask 'look').front -eq $name })"; Start-Sleep 3
    $null = Ask $(if ($app -eq 'settings') { 'type 1500 5B+26' } else { 'type 1500 7A' }); $null = Say-Words "$app, large"
    if ($app -eq 'edge' -and -not @((Ask 'look').windows | Where-Object { $_.front -and $_.height -ge 768 })) { $null = Ask 'type 1500 7A' }
    Say "$app look: $((Ask 'look').windows | Where-Object { $_.front -or $_.program -eq $name } | ConvertTo-Json -Depth 5 -Compress)"
    $lock = Send-Command 'lock'; $null = Wait-Until 90 { (Get-Record).page -ne '(none)' }
    Say "in front of the app: $(Wait-Until 10 { Test-TrayPage }); record $(Get-Record | ConvertTo-Json -Compress)"; $null = Say-Words "locked over $app"
    $unlock = Send-Command 'unlock'; $null = Wait-Receipt $unlock 'ok'; Start-Sleep 2; Say "record later: $(Get-Record | ConvertTo-Json -Compress)"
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
Write-Host 'Lock screen test finished.'
