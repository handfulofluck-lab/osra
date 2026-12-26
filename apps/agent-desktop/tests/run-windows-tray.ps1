# #624: an update and a removal of OSRA Kids close its tray program (OSRA.exe) for everybody, and Windows never stops to ask
# about it. With Windows Installer's own small window, as in Windows Settings: a quiet run never asks, so it proves nothing.
# Two accounts run the tray here, on one desktop. Two desktops at once are part of the hand check.
# #1133: the pairing file belongs to the service. The pairing window and the lock page are used here as a person would use
# them: type, press the button, read the words. The desktop belongs to an administrator; a standard account tries the file.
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

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class Ui {
    delegate bool Found(IntPtr window, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumWindows(Found found, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, Found found, IntPtr unused);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder name, int length);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr length, StringBuilder text);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr unused, string text);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr first, IntPtr second);
    public static IntPtr[] Windows(uint process) {
        var all = new List<IntPtr>();
        EnumWindows((w, _) => { uint owner; GetWindowThreadProcessId(w, out owner); if (owner == process && IsWindowVisible(w)) all.Add(w); return true; }, IntPtr.Zero);
        return all.ToArray();
    }
    public static IntPtr[] Parts(IntPtr window, string kind) {
        var all = new List<IntPtr>();
        EnumChildWindows(window, (w, _) => { var name = new StringBuilder(256); GetClassName(w, name, 256); if (name.ToString().ToUpperInvariant().Contains("." + kind + ".")) all.Add(w); return true; }, IntPtr.Zero);
        return all.ToArray();
    }
    public static string Read(IntPtr window) { var text = new StringBuilder(1000); SendMessage(window, 0x000D, (IntPtr)1000, text); return text.ToString(); }
    public static void Type(IntPtr window, string text) { SendMessage(window, 0x000C, IntPtr.Zero, text); }
    public static void Press(IntPtr window) { PostMessage(window, 0x00F5, IntPtr.Zero, IntPtr.Zero); }
}
'@
# The windows of the tray that the service talks to: those that a person can type into.
function Get-TypingWindows { return @(Get-Trays | ForEach-Object { [Ui]::Windows([uint32]$_.ProcessId) } | Where-Object { @([Ui]::Parts($_, 'EDIT')).Count -gt 0 }) }
function Get-Words($Window) { return (@([Ui]::Parts($Window, 'STATIC')) | ForEach-Object { [Ui]::Read($_) }) -join ' | ' }
# When, which programs and which windows: for the day a page is not where it should be.
function Show-Look([string]$What) {
    Write-Host "  $([DateTime]::UtcNow.ToString('HH:mm:ss.f')) ${What}: $(@(Get-Trays | ForEach-Object { "OSRA.exe $($_.ProcessId) since $($_.CreationDate.ToUniversalTime().ToString('HH:mm:ss')) with windows [$(@([Ui]::Windows([uint32]$_.ProcessId) | Where-Object { @([Ui]::Parts($_, 'EDIT')).Count -gt 0 }) -join ', ')]" }) -join '; ')"
}
# For the day the service's answer doesn't come: did the window lose it, or did the service never have one? It changes no row.
function Show-Silence($Window, [DateTime]$Since) {
    Show-Look 'no answer'
    Write-Host "  services: $(@(Get-CimInstance Win32_Service -Filter "Name LIKE 'OSRA%'" | ForEach-Object { "$($_.Name) $($_.State) $($_.ProcessId)" }) -join '; ')"
    Write-Host "  the server's name leads to: $(try { [Net.Dns]::GetHostAddresses('api.osratech.com') -join ', ' } catch { $_.Exception.Message })"
    Start-Sleep 20 # longer than a request may take
    Write-Host "  $([int]((Get-Date) - $Since).TotalSeconds) seconds after the button, the window says: $(Get-Words $Window)"
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $Since.AddMinutes(-1); Level = 1, 2, 3 } -ErrorAction SilentlyContinue | Sort-Object TimeCreated |
        ForEach-Object { Write-Host "  $($_.TimeCreated.ToUniversalTime().ToString('HH:mm:ss')) $($_.ProviderName): $($_.Message)" }
}
function Send-Entry($Window, [string]$Button, [string[]]$Entries) {
    $boxes = @([Ui]::Parts($Window, 'EDIT'))
    for ($i = 0; $i -lt $Entries.Count; $i++) { [Ui]::Type($boxes[$i], $Entries[$i]) }
    [Ui]::Press(@([Ui]::Parts($Window, 'BUTTON') | Where-Object { [Ui]::Read($_) -eq $Button })[0])
}
# "answered" empties the field; without an answer the page says so, and the field stays as it is.
function Send-WrongPin($Window, [string]$Pin) {
    Send-Entry $Window 'Unlock' @($Pin)
    Start-Sleep -Milliseconds 500 # the words of the try before go first
    $script:said = 'nothing'
    $null = Wait-Until 20 {
        if ([Ui]::Read(@([Ui]::Parts($Window, 'EDIT'))[0]) -eq '') { $script:said = 'answered' }
        elseif ((Get-Words $Window) -like "*$silence*") { $script:said = 'not answering' }
        $script:said -ne 'nothing' }
    return $script:said
}
function Get-WrongPins {
    # The service may be writing it at this moment.
    $stream = $null
    foreach ($again in 1..20) {
        try { $stream = [IO.File]::Open("$env:ProgramData\OSRA\pin-tries.json", 'Open', 'Read', 'ReadWrite, Delete'); break } catch { Start-Sleep -Milliseconds 100 }
    }
    if (-not $stream) { throw 'The count of PIN tries could not be read' }
    try { return [int]([IO.StreamReader]::new($stream).ReadToEnd() | ConvertFrom-Json).failures } finally { $stream.Dispose() }
}
# What the standard account can do with the pairing file: "yes" or the reason why not.
function Test-AsChild([string]$Do) {
    $script = "try { $Do; exit 10 } catch [UnauthorizedAccessException] { exit 11 } catch { exit 12 }"
    $p = Start-Process powershell.exe -Credential $credential -LoadUserProfile -WorkingDirectory $env:PUBLIC -WindowStyle Hidden -PassThru -ArgumentList '-NoProfile', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script)))
    $null = $p.Handle
    if (-not $p.WaitForExit(60000)) { $p.Kill(); return 'no answer' }
    return $(switch ($p.ExitCode) { 10 { "yes" } 11 { "refused" } default { "code $_" } })
}
function Assert-OnlyTheService([string]$When) {
    $answers = @(
        Test-AsChild "[IO.File]::OpenRead('$pairing').Dispose()"
        Test-AsChild "[IO.File]::OpenWrite('$pairing').Dispose()"
        Test-AsChild "[IO.File]::Delete('$pairing')"
        Test-AsChild "[IO.File]::Copy('$pairing', (Join-Path `$env:TEMP 'copy.json'))")
    Assert-Ok "${When}: a standard account can neither read, write, delete nor copy the pairing file ($($answers -join ', '))" (@($answers | Where-Object { $_ -ne 'refused' }).Count -eq 0)
    $acl = Get-Acl $pairing
    $who = @($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object) -join ', '
    Assert-Ok "${When}: only SYSTEM and administrators are on its list ($who)" ($who -eq 'S-1-5-18, S-1-5-32-544' -and $acl.AreAccessRulesProtected)
    Assert-Ok "${When}: an administrator can read it, and it is unchanged" ((Get-FileHash $pairing).Hash -eq $pairingHash)
}
$silence = "OSRA Kids isn't answering. Wait a minute, then try again. If that doesn't help, restart the computer."
$pairing = "$installDir\agent.config.json"; $copy = "$installDir\agent.config.copy.json"; $locks = "$env:ProgramData\OSRA\restrictions.json"; $hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
$hostsBefore = [IO.File]::ReadAllBytes($hosts); $zone = tzutil.exe /g

$password = ConvertTo-SecureString ('Osra-' + [Guid]::NewGuid().ToString('N').Substring(0, 12) + 'A1!') -AsPlainText -Force
$credential = [PSCredential]::new($account, $password)
New-LocalUser $account -Password $password | Out-Null
Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $account
$other = New-Item -ItemType Directory -Force "$env:TEMP\osra-other"; $stranger = $null
try {
    New-Item -ItemType Directory -Force (Split-Path $database) | Out-Null
    & $probe $database 'ci-tray' 'example.org' 'example.com'
    if ($LASTEXITCODE -ne 0) { throw 'The rules were not written' }
    Copy-Item "$env:SystemRoot\System32\PING.EXE" "$other\OSRA.exe"
    $stranger = Start-Process "$other\OSRA.exe" -ArgumentList '-n', '900', '127.0.0.1' -WindowStyle Hidden -PassThru

    # The web filter test makes the folder itself before one of its installations, and Windows Installer never takes away a
    # folder that it has not made. A family's computer has no such folder, so this test starts without it too.
    if (Test-Path $installDir) {
        Assert-Ok 'the folder from the test before is empty' (@(Get-ChildItem $installDir -Force).Count -eq 0)
        Rename-Item $installDir 'OSRA-from-the-test-before'
    }
    # The server is out of reach until the end, so this never pairs anything: it shows that the window asks the service, and the service the server.
    Add-Content $hosts "`r`n127.0.0.1 api.osratech.com`r`n::1 api.osratech.com"; Clear-DnsClientCache
    Invoke-WithWindow @('/i', $oldMsi) 'first installation'
    Assert-Ok 'the service starts the tray' (Wait-Until 60 { @(Get-Trays).Count -eq 1 })
    Assert-Ok 'without a pairing, the window to connect the computer comes by itself' (Wait-Until 60 { @(Get-TypingWindows).Count -eq 1 })
    $window = @(Get-TypingWindows)[0]
    do { $digits = '{0:D6}' -f (Get-Random -Maximum 1000000) } while ($digits -in '123456', '654321' -or @($digits.ToCharArray() | Select-Object -Unique).Count -lt 3)
    Send-Entry $window 'Pair' @('123456', $digits, $digits)
    # Mutants: let the window ask the server itself; swallow the service's answer.
    $pressed = Get-Date
    $answered = Wait-Until 90 { (Get-Words $window) -like "*Can't reach OSRA*" }
    Assert-Ok "the service answers the window ($(Get-Words $window))" $answered
    $seconds = [int]((Get-Date) - $pressed).TotalSeconds
    Write-Host "  the answer took $seconds seconds"
    # Nothing listens there, so it is quick. A slow one means that the request went somewhere else.
    if ($seconds -gt 12) { Show-Silence $window $pressed }
    Assert-Ok 'and no pairing file is written' (-not (Test-Path $pairing))
    Stop-Service 'OSRA Service'; Start-Sleep 3
    Send-Entry $window 'Pair' @('123456', $digits, $digits)
    Assert-Ok "without the service, the window says so ($(Get-Words $window))" (Wait-Until 20 { (Get-Words $window) -like "*$silence*" })
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

    # A computer that an earlier version has paired, with the file as that version left it.
    $salt = [byte[]]::new(16); [Security.Cryptography.RandomNumberGenerator]::Fill($salt)
    $hash = [Security.Cryptography.Rfc2898DeriveBytes]::Pbkdf2($digits, $salt, 120000, [Security.Cryptography.HashAlgorithmName]::SHA256, 32)
    @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-tray'
        parentPin = "pbkdf2`$120000`$$([Convert]::ToBase64String($salt))`$$([Convert]::ToBase64String($hash))" } | ConvertTo-Json | Set-Content $pairing -Encoding utf8
    $pairingHash = (Get-FileHash $pairing).Hash
    Assert-Ok 'the check itself: before the service has seen the file, the standard account gets a yes' ((Test-AsChild "[IO.File]::OpenRead('$pairing').Dispose()") -eq 'yes')
    # Whether a standard account may change the time zone of Windows. Only written down: it is a setting of this machine.
    $answer = Test-AsChild "tzutil.exe /s 'Tokyo Standard Time'; if (`$LASTEXITCODE) { exit 13 }"
    Write-Host "NOTE: a standard account changes the time zone of Windows: $answer; the zone was $zone and is now $(tzutil.exe /g)"
    tzutil.exe /s $zone
    # A store in the account's own folder has to go.
    $accountData = "$env:LOCALAPPDATA\OSRA\agent.db"
    & $probe $accountData 'ci-tray' 'old-list.example' ''
    if ($LASTEXITCODE -ne 0) { throw "The tray's rules were not written ($LASTEXITCODE)" }
    Assert-Ok 'the check itself: a made-up site is in the store of the account''s folder' ([Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($accountData)).Contains('old-list.example'))
    Start-Service 'OSRA Service'
    Assert-Ok 'the service starts the tray of a paired computer' (Wait-Until 60 { @(Get-Trays).Count -eq 1 })
    Start-SecondTray 'before the update'
    Start-Sleep 5
    Assert-Ok 'on a paired computer no window asks to connect it, for neither account' (@(Get-TypingWindows).Count -eq 0)
    $before = @(Get-Trays | ForEach-Object ProcessId)
    & icacls.exe $pairing /reset | Out-Null # as an earlier version left it
    Assert-Ok 'the check itself: just before the update the standard account gets a yes' ((Test-AsChild "[IO.File]::OpenRead('$pairing').Dispose()") -eq 'yes')

    # The update removes the old version first, so the old installer closes its own tray.
    Invoke-WithWindow @('/i', $msi) 'update'
    Assert-Ok 'after the update the old tray programs are gone' (@(Get-Trays | Where-Object ProcessId -in $before).Count -eq 0)
    Assert-Ok 'after the update the service starts the new tray' (Wait-Until 60 { @(Get-Trays).Count -ge 1 })

    # Mutants: protect only a new file; let the update write or delete it.
    Assert-OnlyTheService 'after the update'
    # Mutant: leave it there.
    Assert-Ok "the account's folder has no store any more" (Wait-Until 30 { -not (Test-Path $accountData) })
    # A parent's lock, as the service keeps it, and the PIN from before the update.
    Stop-Service 'OSRA Service'
    # The account's folder says that protection has ended. Mutant: let that decide about the page.
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    & $probe $accountData 'an-earlier-pairing' '' '' ended 1
    if ($LASTEXITCODE -ne 0) { throw "The store in the account's folder was not written ($LASTEXITCODE)" }
    '[{"sessionId":0,"locked":true}]' | Set-Content $locks -Encoding utf8
    Start-Service 'OSRA Service'
    Assert-Ok 'the lock page comes' (Wait-Until 60 { @(Get-TypingWindows).Count -ge 1 })
    $page = @(Get-TypingWindows)[0]
    # Mutant: let the screen time's check, once a minute, close a page that is not its own.
    Show-Look 'the lock page has come'; Start-Sleep 65; Show-Look 'a minute later'
    Assert-Ok 'after the screen time has been checked, the lock page is still the same window' (@(Get-TypingWindows) -contains $page)
    # Mutants: open for any PIN; open when nobody answers; say nothing.
    Send-Entry $page 'Unlock' @(-join ($digits.ToCharArray() | ForEach-Object { 9 - [int][string]$_ }))
    Assert-Ok 'a wrong PIN empties the field, and the page stays' ((Wait-Until 20 { [Ui]::Read(@([Ui]::Parts($page, 'EDIT'))[0]) -eq '' }) -and @(Get-TypingWindows) -contains $page)
    Stop-Service 'OSRA Service'; Start-Sleep 3
    Send-Entry $page 'Unlock' @($digits)
    Assert-Ok "without the service the right PIN opens nothing, and the page says so ($(Get-Words $page))" ((Wait-Until 20 { (Get-Words $page) -like "*$silence*" }) -and @(Get-TypingWindows) -contains $page)
    Start-Service 'OSRA Service'
    Assert-Ok 'with the service back, the PIN from before the update opens the page' (Wait-Until 60 {
        foreach ($open in @(Get-TypingWindows)) { Send-Entry $open 'Unlock' @($digits) }
        Start-Sleep 3
        @(Get-TypingWindows).Count -eq 0 })
    # The lock is still on. For a moment another program holds the pairing file, and the service starts just then.
    # Mutant: take a file that cannot be read for "not paired" or "no PIN".
    Stop-Service 'OSRA Service'
    Assert-Ok 'the pairing file has a copy with the same content' ((Get-FileHash $copy).Hash -eq $pairingHash)
    $held = @($pairing, $copy | ForEach-Object { [IO.File]::Open($_, 'Open', 'Read', 'None') })
    try {
        Start-Service 'OSRA Service'; Start-Sleep 8
        Show-Look 'while the pairing file is held'
        Assert-Ok 'while the pairing file cannot be read, nobody is asked to pair the computer' (@(Get-TypingWindows).Count -eq 0)
    }
    finally { $held | ForEach-Object { $_.Dispose() } }
    Assert-Ok 'when it can be read again, the lock page comes' (Wait-Until 60 { @(Get-TypingWindows).Count -ge 1 })
    Show-Look 'after that'
    # Mutants: give up although the copy is good; leave the damaged file.
    Stop-Service 'OSRA Service'; Set-Content $pairing '{ "deviceJwt": "ci-' ; Start-Service 'OSRA Service'
    Assert-Ok 'a damaged pairing file is written again from its copy' (Wait-Until 30 { (Get-FileHash $pairing).Hash -eq $pairingHash })
    Assert-OnlyTheService 'written again'
    # Mutants: say nothing when neither can be read; cover the desktop.
    $good = [IO.File]::ReadAllBytes($pairing)
    Stop-Service 'OSRA Service'; Set-Content $pairing '{'; Set-Content $copy ''
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Start-Service 'OSRA Service'
    Assert-Ok 'when neither can be read, a window asks for a parent' (Wait-Until 60 { @(Get-Trays | ForEach-Object { [Ui]::Windows([uint32]$_.ProcessId) } | Where-Object { [Ui]::Read($_) -eq 'OSRA Kids needs a parent' }).Count -eq 1 })
    Start-Sleep 30
    Assert-Ok 'and nothing covers this desktop' (@(Get-TypingWindows).Count -eq 0)
    Stop-Service 'OSRA Service'; [IO.File]::WriteAllBytes($pairing, $good); [IO.File]::WriteAllBytes($copy, $good)
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    # The PIN pages share one count. The right PIN above has cleared it.
    Start-Service 'OSRA Service'
    Assert-Ok 'the lock page comes again' (Wait-Until 60 { @(Get-TypingWindows).Count -ge 1 })
    # The page may be the one from before, and it needs its connection again.
    $page = @(Get-TypingWindows)[0]
    $wrong = -join ($digits.ToCharArray() | ForEach-Object { 9 - [int][string]$_ })
    # Mutant: say nothing when the service has not answered.
    $said = Send-WrongPin $page $wrong
    Assert-Ok "a PIN typed just after a restart of the service gets an answer, or the page says that there is none ($said)" ($said -ne 'nothing')
    # Only what the service has counted counts, so ask its own file and not the page.
    $null = Wait-Until 90 { (Get-WrongPins) -ge 4 -or $(Write-Host "  a wrong PIN: $(Send-WrongPin $page $wrong); the service has counted $(Get-WrongPins)"; $false) }
    Assert-Ok "four wrong PINs have no wait (counted: $(Get-WrongPins); $(Get-Words $page))" ((Get-WrongPins) -eq 4 -and (Get-Words $page) -notlike '*Too many tries*')
    $said = Send-WrongPin $page $wrong
    Assert-Ok "the fifth has one minute (counted: $(Get-WrongPins); $(Get-Words $page))" ((Get-WrongPins) -eq 5 -and (Get-Words $page) -like '*Too many tries. Try again in 1 minute*')
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Stop-Service 'OSRA Service'; Start-Service 'OSRA Service'; Start-Sleep 15 # the page needs its connection again
    $page = @(Get-TypingWindows)[0]
    # Mutant: keep the count in memory only.
    Send-Entry $page 'Unlock' @($digits); Start-Sleep 3
    Assert-Ok "after a restart of the service the right PIN has to wait too ($(Get-Words $page))" ((Get-Words $page) -like '*Too many tries*' -and @(Get-TypingWindows) -contains $page)
    while ($watch.Elapsed.TotalSeconds -lt 65) { Start-Sleep 1 }
    Show-Look 'after the minute'
    Send-Entry $page 'Unlock' @($digits)
    Assert-Ok 'after the minute the right PIN opens the page' (Wait-Until 20 { @(Get-TypingWindows).Count -eq 0 })
    # The lock itself is still on; without this the service would lock the desktop when the tray goes away.
    Stop-Service 'OSRA Service'; Remove-Item $locks -Force
    # Mutant: let the program in the account decide from its own folder.
    & $probe limit $database 'ci-tray'
    if ($LASTEXITCODE -ne 0) { throw "The daily limit was not written ($LASTEXITCODE)" }
    Start-Service 'OSRA Service'
    Assert-Ok 'when the time of the day is used up, the page comes by itself' (Wait-Until 120 { @(Get-TypingWindows).Count -ge 1 })
    # Mutants: let the page stay although a parent has given more time; let it stay away when that is used too.
    & $probe more $database 'ci-tray' 15 0
    if ($LASTEXITCODE -ne 0) { throw "The extra time was not written ($LASTEXITCODE)" }
    Assert-Ok 'with extra time from a parent the page goes by itself' (Wait-Until 90 { @(Get-TypingWindows).Count -eq 0 })
    & $probe more $database 'ci-tray' 0 15
    if ($LASTEXITCODE -ne 0) { throw "The used time was not written ($LASTEXITCODE)" }
    Assert-Ok 'when the extra time is used too, the page comes back' (Wait-Until 90 { @(Get-TypingWindows).Count -ge 1 })
    # A zone where it is another day now, for the service and the program in the account, which both start again.
    Stop-Service 'OSRA Service'
    tzutil.exe /s $(if ([DateTime]::UtcNow.Hour -lt 12) { 'Dateline Standard Time' } else { 'New Zealand Standard Time' })
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Start-Service 'OSRA Service'
    # Mutants: let the service ask Windows for the zone at each start; let the program in the account ask its own clock.
    Assert-Ok "with another time zone ($(tzutil.exe /g)) the page of the used-up day comes too" (Wait-Until 150 { @(Get-TypingWindows).Count -ge 1 })
    tzutil.exe /s $zone
    # Mutant: take the page away when the service is away.
    Stop-Service 'OSRA Service'; Start-Sleep 70 # longer than from one look at the time to the next
    Assert-Ok 'without the service the page of the used-up day stays' (@(Get-TypingWindows).Count -ge 1)
    & $probe $database 'ci-tray' '' ''
    if ($LASTEXITCODE -ne 0) { throw "The rules without a limit were not written ($LASTEXITCODE)" }
    Start-Service 'OSRA Service'
    Assert-Ok 'and it goes when there is no limit any more' (Wait-Until 120 { @(Get-TypingWindows).Count -eq 0 })
    Assert-OnlyTheService 'after all that'
    Start-SecondTray 'before the removal'

    # Mutants: leave CloseTray out; close it only for the person who removes OSRA; let Windows look for open files.
    Invoke-WithWindow @('/x', $msi) 'removal'
    Assert-Ok 'after the removal no tray runs for anybody' (@(Get-Trays).Count -eq 0)
    # Without the first question PowerShell looks for this name in all of Program Files, for minutes.
    $left = @(if (Test-Path $installDir) { Get-ChildItem $installDir -Recurse -Force | ForEach-Object Name })
    # Mutant: leave the pairing file behind.
    Assert-Ok "after the removal nothing is left, not even the folder ($($left -join ', '))" (-not (Test-Path $installDir))
    Assert-Ok 'another program with the same name still runs' (-not $stranger.HasExited)
}
finally {
    [IO.File]::WriteAllBytes($hosts, $hostsBefore); tzutil.exe /s $zone
    if ($stranger -and -not $stranger.HasExited) { $stranger.Kill(); $stranger.WaitForExit() }
    Remove-Item $other -Recurse -Force -ErrorAction SilentlyContinue
    Remove-LocalUser $account
}
if ($failures.Count) { throw "$($failures.Count) rows failed:`n$($failures -join "`n")" }
Write-Host 'Tray test finished.'
