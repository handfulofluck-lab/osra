# osra#623: a person without administrator rights connects the computer, and the parent's phone locks it. The service starts
# OSRA.exe with the rights that the person's own programs have. GitHub's person is an administrator with all rights, and a
# family's is not: there, Windows doesn't let OSRA.exe look at the service's process. So OSRA.exe is started here without them.
# The windows are used as a person uses them, by a helper that runs as SYSTEM in the session (WebFilterProbe, "screen").
param([string]$MsiPath, [string]$ProbeExe, [string]$LogDir)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:OSRA_WINDOWS_WEB_FILTER_TEST -ne '1') { throw 'It locks the computer and changes the hosts file. Only on a disposable GitHub runner.' }
$msi = (Resolve-Path $MsiPath).Path; $probe = (Resolve-Path $ProbeExe).Path
New-Item -ItemType Directory -Force $LogDir | Out-Null; $LogDir = (Resolve-Path $LogDir).Path
$installDir = "$env:ProgramFiles\OSRA"; $tray = "$installDir\OSRA.exe"; $service = 'OSRA Service'; $session = (Get-Process -Id $PID).SessionId
$pairing = "$installDir\agent.config.json"; $data = "$env:ProgramData\OSRA"; $hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
$store = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA"
$hostsBefore = [IO.File]::ReadAllBytes($hosts); $commands = "$LogDir\ordinary-commands.json"; $answers = "$LogDir\ordinary-api.txt"; $api = $null
$child = 'OsraChild'; $failures = [Collections.Generic.List[string]]::new(); $task = 'osra-test-ordinary'; $pipeName = 'osra-test-' + [Guid]::NewGuid().ToString('N')
function Assert-Ok([string]$What, [bool]$Ok) {
    if ($Ok) { Write-Host "PASS: $What"; return }
    Write-Host "FAIL: $What"; $failures.Add($What)
    try { $null = Ask "picture $LogDir\ordinary-red-$($failures.Count).png"; Write-Host "  now: $(Ask 'look' | ConvertTo-Json -Depth 5 -Compress)" } catch { Write-Host "  the screen can't be read now: $_" }
}
function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 300 } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
    return $false
}
function Ask([string]$Question) {
    $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', $pipeName, 'InOut')
    try {
        $pipe.Connect(60000)
        $writer = [IO.StreamWriter]::new($pipe); $writer.AutoFlush = $true; $writer.WriteLine($Question)
        $line = [IO.StreamReader]::new($pipe).ReadLineAsync()
        if (-not $line.Wait(90000)) { throw "$(($Question -split ' ')[0]): no answer within 90 seconds" }
        $answer = $line.Result | ConvertFrom-Json
    }
    finally { $pipe.Dispose() }
    if ($answer.PSObject.Properties['error']) { throw "$(($Question -split ' ')[0]): $($answer.error)" }
    return $answer
}
function Get-Programs { return @(Get-CimInstance Win32_Process -Filter "Name='OSRA.exe'" | Where-Object ExecutablePath -eq $tray) }
function Get-Trays { return @(Get-Programs | Where-Object CommandLine -notlike '*--lock-page*') }
function Get-Pages { return @(Get-Programs | Where-Object CommandLine -like '*--lock-page*') }
# OSRA's windows with this button, as a person sees them on the ordinary desktop.
function Test-Window([string]$Button) { try { return @((Ask 'on Default').windows | Where-Object { $_.program -eq 'OSRA' -and $Button -in $_.buttons }).Count -gt 0 } catch { return $false } }
function Get-Shared([string]$File) { # the service may be writing it at this moment
    try {
        $stream = [IO.File]::Open("$data\$File", 'Open', 'Read', 'ReadWrite, Delete')
        try { return [IO.StreamReader]::new($stream).ReadToEnd() } finally { $stream.Dispose() }
    } catch { return '' }
}
# The service writes a person's line down once OSRA.exe has connected to it, and not before.
function Test-Connected { return @((Get-Shared 'restrictions.json') | ConvertFrom-Json -ErrorAction SilentlyContinue | Where-Object { $_ -and $_.sessionId -eq $session }).Count -eq 1 }
function Send-Command([string]$Type) {
    $id = [Guid]::NewGuid().ToString(); Set-Content $commands "[{`"id`":`"$id`",`"type`":`"$Type`"}]" -Encoding ascii
    $ok = Wait-Until 90 { @(Get-Content $answers | Where-Object { $_ -like "receipt=$id *`"ok`"*" }).Count -ge 1 }
    Set-Content $commands '[]' -Encoding ascii
    return $ok
}
function Test-Page {
    try {
        $look = Ask 'look'; $front = @($look.windows | Where-Object front)
        return $look.input -like 'osra-*' -and $front.Count -eq 1 -and $front[0].pid -in @(Get-Pages | ForEach-Object ProcessId) -and @($front[0].fields).Count -eq 1
    } catch { return $false } # between two desktops
}
$sosAt = [Diagnostics.Stopwatch]::new()
function Get-Alerts { return @(Get-Content $answers | Where-Object { $_ -like 'alert=*"sos"*' }).Count }
# The keys, the answer on the screen and the alert at the server, each for itself. Windows gives such keys to a program without
# administrator rights only while the program in front has none either, and GitHub's own windows all have them. So an ordinary
# window comes to the front first.
function Assert-Sos([string]$When) {
    $form = "Add-Type -AssemblyName System.Windows.Forms; `$f = [Windows.Forms.Form]::new(); `$f.TopMost = `$true; `$b = [Windows.Forms.Button]::new(); `$b.Text = 'Ordinary'; `$b.Dock = 'Fill'; `$f.Controls.Add(`$b); [Windows.Forms.Application]::Run(`$f)"
    # Its number comes through a file: a program with a console keeps a pipe of its starter open until it ends.
    $number = "$LogDir\ordinary-window.txt"; Remove-Item $number -ErrorAction SilentlyContinue
    $null = Start-Process $probe @('screen', 'ordinary', "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\powershell.exe", '-NoProfile', '-STA',
        '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($form))) -NoNewWindow -PassThru -RedirectStandardOutput $number
    if (-not (Wait-Until 15 { (Get-Content $number -ErrorAction SilentlyContinue) -match '^\d+$' })) { throw 'The ordinary window did not start' }
    $window = [int]@(Get-Content $number)[0]; Write-Host "  the ordinary window has started"
    # On GitHub's Windows 11 an app of Windows itself stays in front. It has no such rights either, and that is all that
    # counts here. Windows goes by the mark of the program (8192 is that of ordinary ones), so this does too.
    $script:front = ''
    $ready = Wait-Until 30 {
        $null = Ask 'click Ordinary'; Start-Sleep 1; $one = @((Ask 'look').windows | Where-Object front)
        if ($one.Count -ne 1) { return $false }
        $script:front = $one[0].program; return [int]((Ask "program $($one[0].pid)").mark -split '-')[-1] -le 8192
    }
    Assert-Ok "the check itself: a window without administrator rights is in front ($script:front)" $ready
    Assert-Ok "${When}: OSRA.exe has taken the SOS keys" (Wait-Until 10 { (Ask 'taken 4 7A').taken })
    $before = Get-Alerts; $sosAt.Restart(); $null = Ask 'type 200 10+7A'
    Assert-Ok "${When}: the SOS keys get an answer on the screen" (Wait-Until 8 { @((Ask 'on Default').windows | Where-Object { $_.program -eq 'OSRA' -and $_.words -like '*SOS*' }).Count -gt 0 })
    Assert-Ok "${When}: and the SOS reaches the parent" (Wait-Until 20 { (Get-Alerts) -eq $before + 1 })
    Stop-Process -Id $window -Force -ErrorAction SilentlyContinue
}
function ConvertTo-Keys([string]$Digits) { return ($Digits.ToCharArray() | ForEach-Object { '3' + $_ }) -join ' ' }

try {
    do { $digits = '{0:D6}' -f (Get-Random -Maximum 1000000) } while ($digits -in '123456', '654321' -or @($digits.ToCharArray() | Select-Object -Unique).Count -lt 3)
    $wrong = -join ($digits.ToCharArray() | ForEach-Object { 9 - [int][string]$_ })
    Register-ScheduledTask $task -Action (New-ScheduledTaskAction -Execute $probe -Argument "screen host $session $pipeName") -User 'S-1-5-18' -RunLevel Highest | Out-Null
    Start-ScheduledTask $task
    Assert-Ok 'the check itself: the ordinary desktop is in front' ((Ask 'input').input -eq 'Default')

    New-LocalUser $child -Password (ConvertTo-SecureString ('Osra-' + [Guid]::NewGuid().ToString('N').Substring(0, 12) + 'A1!') -AsPlainText -Force) | Out-Null
    Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $child -ErrorAction SilentlyContinue; $childSid = (Get-LocalUser $child).SID.Value

    # This runner answers for OSRA's server, with a certificate that only this runner trusts. It allows every pairing.
    Set-Content $commands '[]' -Encoding ascii
    $certificate = New-SelfSignedCertificate -DnsName 'api.osratech.com' -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter (Get-Date).AddDays(1)
    $trusted = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine'); $trusted.Open('ReadWrite')
    $trusted.Add([Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate.RawData)); $trusted.Close()
    Add-Content $hosts "`r`n127.0.0.1 api.osratech.com`r`n::1 api.osratech.com"; Clear-DnsClientCache
    $api = Start-Process $probe @('api', $certificate.Thumbprint, "`"$commands`"") -PassThru -NoNewWindow -RedirectStandardOutput $answers -RedirectStandardError "$LogDir\ordinary-api-errors.txt"

    $p = Start-Process msiexec.exe -ArgumentList '/i', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$LogDir\ordinary-install.log`"" -PassThru -Wait
    if ($p.ExitCode) { throw "The installation ended with $($p.ExitCode)" }
    Assert-Ok 'the service starts OSRA.exe' (Wait-Until 60 { @(Get-Trays).Count -eq 1 })
    $first = @(Get-Trays)[0].ProcessId
    Write-Host "  NOTE: the OSRA.exe that the service starts on this machine has administrator rights: $((Ask "program $first").administrator)"

    # --- 1. Whose the pipe is. Mutant: take the owner off it (TrayPipeSecurity.ForSessionUser). ---
    Stop-Process -Id $first -Force # OSRA.exe holds the only place in the pipe; before the next one takes it, this asks
    $owner = ''
    foreach ($again in 1..8) {
        $owner = (Ask "owner osra-tray-$session $((Get-CimInstance Win32_Service -Filter "Name='$service'").ProcessId) 6").owner; if ($owner -like 'S-*') { break }
        Get-Programs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    Assert-Ok "the service's pipe belongs to SYSTEM ($owner)" ($owner -eq 'S-1-5-18')

    # --- 2. A person without administrator rights ---
    Stop-Service $service
    Get-Programs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if (-not (Wait-Until 10 { @(Get-Programs).Count -eq 0 })) { throw 'OSRA.exe did not end' }
    $ordinary = [int](& $probe screen ordinary $tray)
    Start-Service $service
    Start-Sleep 5
    Assert-Ok 'the check itself: this OSRA.exe has no administrator rights, and the service has kept it' (
        @(Get-Trays).Count -eq 1 -and @(Get-Trays)[0].ProcessId -eq $ordinary -and -not (Ask "program $ordinary").administrator)
    Assert-Ok 'the window to connect the computer comes' (Wait-Until 60 { Test-Window 'Pair' })
    $null = Ask "fill 123456 $digits $digits"; $null = Ask 'press Pair'
    # Mutant: the same as above. That OSRA.exe takes no other service for ours is in TrayEndpointIdentityTests.
    $paired = Wait-Until 60 { Test-Path $pairing }
    Assert-Ok "it connects the computer ($(@(Get-Content $answers | Where-Object { $_ -like 'pairing=*' }) -join ', '))" $paired
    if ($paired) {
        Assert-Ok "it asks for the child's account" (Wait-Until 30 { Test-Window 'Continue' })
        # Not GitHub's own account: that is Windows' built-in administrator, and the window offers none of those.
        $chosen = (Ask "press $child").done; Start-Sleep 1; $null = Ask 'press Continue'
        Assert-Ok "the child's account is in the list ($chosen), and the window closes after it" ($chosen -and (Wait-Until 10 { -not (Test-Window 'Continue') }))
        $null = Wait-Until 20 { (Get-Shared 'child-account.json') -like "*$childSid*" }; $kept = Get-Shared 'child-account.json'
        Assert-Ok "and the service keeps that account (file: $(Test-Path "$data\child-account.json"), $($kept.Length) characters)" ($kept -like "*$childSid*")
        Assert-Ok 'the service knows that this person is connected' (Wait-Until 20 { Test-Connected })

        # --- 3. SOS, Lock, PIN, and back ---
        Assert-Sos 'before the first lock'
        Assert-Ok 'the phone locks, and gets its confirmation' (Send-Command 'lock')
        Assert-Ok 'the lock page is in front' (Wait-Until 10 { Test-Page })
        $null = Ask "type 120 $(ConvertTo-Keys $wrong) 0D"; Start-Sleep 3
        Assert-Ok 'a wrong PIN leads nowhere' (Test-Page)
        $null = Wait-Until 10 { (Test-Page) -and @((Ask 'look').windows | Where-Object front)[0].fields[0] -eq '' }
        $null = Ask "type 120 $(ConvertTo-Keys $digits) 0D"
        Assert-Ok "the parent's PIN leads back to the ordinary desktop" ((Ask 'until Default 10').took -ge 0)
        Assert-Ok 'and no page is left' (Wait-Until 10 { @(Get-Pages).Count -eq 0 })
        Assert-Ok 'the phone locks again' ((Send-Command 'lock') -and (Wait-Until 10 { Test-Page }))
        Assert-Ok 'and unlocks' ((Send-Command 'unlock') -and (Ask 'until Default 10').took -ge 0)

        # --- 4. SOS again, and somebody ends OSRA.exe ---
        while ($sosAt.Elapsed.TotalSeconds -lt 65) { Start-Sleep 1 } # within a minute the service takes two for one
        Assert-Sos 'after two locks'
        Assert-Ok 'all that was the same OSRA.exe, without administrator rights' (@(Get-Trays).Count -eq 1 -and @(Get-Trays)[0].ProcessId -eq $ordinary)
        Stop-Process -Id $ordinary -Force
        Assert-Ok 'when somebody ends it, the service starts another one' (Wait-Until 30 { @(Get-Trays | Where-Object ProcessId -ne $ordinary).Count -eq 1 })
    }
    $p = Start-Process msiexec.exe -ArgumentList '/x', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$LogDir\ordinary-remove.log`"" -PassThru -Wait
    Assert-Ok "the removal leaves nothing running (exit $($p.ExitCode))" ($p.ExitCode -eq 0 -and @(Get-CimInstance Win32_Process -Filter "Name LIKE 'OSRA%'").Count -eq 0)
}
finally {
    if ($failures.Count) {
        Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2, 3 } -MaxEvents 25 -ErrorAction SilentlyContinue | Sort-Object TimeCreated |
            ForEach-Object { Write-Host "  $($_.TimeCreated.ToUniversalTime().ToString('HH:mm:ss')) $($_.ProviderName): $($_.Message)" }
    }
    # The next test on this machine starts as if this one had not been here.
    [IO.File]::WriteAllBytes($hosts, $hostsBefore); Clear-DnsClientCache
    if ($api -and -not $api.HasExited) { $api.Kill() }
    Remove-LocalUser $child -ErrorAction SilentlyContinue
    Unregister-ScheduledTask $task -Confirm:$false -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name='WebFilterProbe.exe'" | Where-Object CommandLine -like "*$pipeName*" | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    if (-not (Get-Service $service -ErrorAction SilentlyContinue)) {
        foreach ($place in $data, $store, $installDir, "$env:LOCALAPPDATA\OSRA", 'HKLM:\SOFTWARE\OSRA') { if (Test-Path $place) { Remove-Item $place -Recurse -Force } }
    }
}
if ($failures.Count) { throw "$($failures.Count) rows failed:`n$($failures -join "`n")" }
Write-Host 'Ordinary account test finished.'
