<#
.SYNOPSIS
#624 on a real Windows machine: installs the unsigned MSI with a made-up family and checks that the web filter holds for
a child with a standard account in Chrome, Edge and Firefox, that a crash, a stop, an update and a removal leave the
internet working, and that the earlier settings come back.
Run only on a disposable runner (CI windows-latest): it changes DNS, the firewall, accounts and browser policies.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$MsiPath,

    [Parameter(Mandatory = $true)][string]$OldMsiPath,

    [Parameter(Mandatory = $true)][string]$ProbeExe,

    [Parameter(Mandatory = $true)][string]$LogDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:OSRA_WINDOWS_WEB_FILTER_TEST -ne '1' -or $env:GITHUB_ACTIONS -ne 'true') {
    throw 'This test changes DNS and the firewall. It runs only on a disposable GitHub runner.'
}

$msi = (Resolve-Path $MsiPath).Path
$oldMsi = (Resolve-Path $OldMsiPath).Path
$probe = (Resolve-Path $ProbeExe).Path
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$LogDir = (Resolve-Path $LogDir).Path

$serviceName = 'OSRA Service'
$installDir = Join-Path $env:ProgramFiles 'OSRA'
$database = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA\agent.db"
$enrollment = 'ci-web-filter'
$open = 'example.com'
$blocked = 'example.org'
$outside = '8.8.8.8'
$share = 'C:\Users\Public\osra-web-filter'
$hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
$internet = 'Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$chromePolicy = 'HKLM:\SOFTWARE\Policies\Google\Chrome'
$policyPaths = @($chromePolicy, 'HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS',
    'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient')
$failures = [System.Collections.Generic.List[string]]::new()

# A failed row does not stop the run, so that one run shows everything that is wrong.
function Assert-Ok([string]$What, [bool]$Condition) {
    if ($Condition) { Write-Host "PASS: $What" } else { Write-Host "FAIL: $What"; $failures.Add($What) }
}

function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        if (& $Condition) { return [math]::Max(0.1, [math]::Round($watch.Elapsed.TotalSeconds, 1)) }
        Start-Sleep -Milliseconds 300
    } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
    return 0
}

function Invoke-Msi([string[]]$Arguments) {
    $process = Start-Process msiexec.exe -ArgumentList $Arguments -Wait -PassThru -NoNewWindow
    if ($process.ExitCode -notin 0, 3010) { throw "msiexec $($Arguments -join ' ') exited $($process.ExitCode)" }
}

# --- What Windows answers, through its own DNS client as every program uses it ---
function Resolve-Site([string]$Name) {
    Clear-DnsClientCache
    try { return @([Net.Dns]::GetHostAddresses($Name) | ForEach-Object { [string]$_ }) } catch { return @() }
}
function Test-Open([string]$Name) { $found = @(Resolve-Site $Name); return $found.Count -gt 0 -and $found -notcontains '0.0.0.0' -and $found -notcontains '::' }
# The filter answers 0.0.0.0, which Windows passes on to a program as "no address". So the DNS answer itself is read too:
# without it a dead network would count as a block.
function Test-Blocked([string]$Name) {
    if (Test-Open $Name) { return $false }
    $answer = @(try { Resolve-DnsName $Name -Type A -DnsOnly -ErrorAction Stop | ForEach-Object { $_.PSObject.Properties['IPAddress'] } | Where-Object { $_ } | ForEach-Object Value } catch { })
    return ($answer -join ',') -eq '0.0.0.0'
}

# Every DNS list and browser policy, to compare before and after.
function Get-Settings {
    $lines = foreach ($family in 'Tcpip', 'Tcpip6') {
        foreach ($key in Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Services\$family\Parameters\Interfaces") {
            foreach ($name in 'NameServer', 'ProfileNameServer') {
                # No list and an empty list are the same to Windows.
                $value = [string]$key.GetValue($name, '')
                if ($value) { "$family $($key.PSChildName) $name=$value" }
            }
        }
    }
    $lines = @($lines) + @(foreach ($path in $policyPaths) {
        if (Test-Path $path) { $key = Get-Item $path; foreach ($name in $key.GetValueNames()) { "$path $name=$($key.GetValue($name))" } }
    })
    return (@($lines) | Sort-Object) -join "`n"
}
function Get-ChildProxy { return [Microsoft.Win32.Registry]::GetValue("HKEY_USERS\$childSid\$internet", 'ProxyEnable', -1) }
function Get-Service4 { return Get-CimInstance Win32_Service -Filter "Name='$serviceName'" }

# --- The child: a standard account ---
$childName = 'OsraWebChild'
$childPassword = ConvertTo-SecureString ('Osra-' + [Guid]::NewGuid().ToString('N').Substring(0, 12) + 'A1!') -AsPlainText -Force
$started = [System.Collections.Generic.List[object]]::new()
function Start-AsChild([string]$File, [string[]]$Arguments, [string]$Name) {
    $process = Start-Process -FilePath $File -ArgumentList $Arguments -Credential ([PSCredential]::new($childName, $childPassword)) `
        -LoadUserProfile -WorkingDirectory $share -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput "$LogDir\$Name.out.txt" -RedirectStandardError "$LogDir\$Name.err.txt"
    $started.Add($process)
    return $process
}
function Invoke-AsChild([string]$Command, [string]$Name) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    $process = Start-AsChild "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @('-NoProfile', '-EncodedCommand', $encoded) $Name
    if (-not $process.WaitForExit(60000)) { throw "$Name did not finish" }
    return [string](Get-Content "$LogDir\$Name.out.txt" -Raw)
}

# --- Browsers, driven over WebDriver. Each user has set the browser's own encrypted DNS to "always". ---
$dohServer = 'https://1.1.1.1/dns-query'
$browsers = @(
    @{ Name = 'Chrome'; Port = 9601; Driver = "$env:CHROMEWEBDRIVER\chromedriver.exe"; Log = '--verbose' }
    @{ Name = 'Edge'; Port = 9611; Driver = "$env:EDGEWEBDRIVER\msedgedriver.exe"; Log = '--verbose' }
    @{ Name = 'Firefox'; Port = 9621; Driver = "$env:GECKOWEBDRIVER\geckodriver.exe"; Log = '-v' }
)
# A browser started from a build job for another account may refuse to run. What counts here is the browser's DNS, which
# its sandbox does not touch, so a weaker way is used when the better one fails, and every row says which one it was.
$ways = @(
    @{ Name = "in the child's account"; Child = $true; Sandbox = $true }
    @{ Name = "in the child's account, its sandbox off"; Child = $true; Sandbox = $false }
    @{ Name = "in the runner's account, not the child's"; Child = $false; Sandbox = $true }
)
function Get-Capabilities([string]$Name, [bool]$Sandbox) {
    if ($Name -eq 'Firefox') {
        return @{ browserName = 'firefox'; 'moz:firefoxOptions' = @{ args = @('-headless')
                prefs = @{ 'network.trr.mode' = 3; 'network.trr.uri' = $dohServer } } }
    }
    $arguments = @('--headless=new', '--disable-gpu') + @(if (-not $Sandbox) { '--no-sandbox' })
    $options = @{ args = $arguments; localState = @{ dns_over_https = @{ mode = 'secure'; templates = $dohServer } } }
    if ($Name -eq 'Edge') { return @{ browserName = 'MicrosoftEdge'; 'ms:edgeOptions' = $options } }
    return @{ browserName = 'chrome'; 'goog:chromeOptions' = $options }
}
function Invoke-Driver($Browser, [string]$Method, [string]$Path, $Body = $null) {
    $request = @{ Method = $Method; Uri = "http://127.0.0.1:$($Browser.Port)$Path"; TimeoutSec = 60; ContentType = 'application/json' }
    if ($null -ne $Body) { $request.Body = $Body | ConvertTo-Json -Depth 10 }
    return (Invoke-RestMethod @request).value
}
# Starts the browser in the first way in which it opens the allowed site. False when none does.
function Open-Browser($Browser) {
    foreach ($way in $ways) {
        $label = "$($Browser.Name)-$($Browser.Port)"
        $folder = "$share\$label"
        New-Item -ItemType Directory -Force -Path $folder | Out-Null
        $set = "set TEMP=$folder&& set TMP=$folder&& "
        # The process inherits the runner's folders, which the child may not write to.
        if ($way.Child) { $set += "set USERPROFILE=$childHome&& set APPDATA=$childHome\AppData\Roaming&& set LOCALAPPDATA=$childHome\AppData\Local&& " }
        if (-not $way.Sandbox) { $set += 'set MOZ_DISABLE_CONTENT_SANDBOX=1&& ' }
        $line = @("/c $set`"$($Browser.Driver)`" --port=$($Browser.Port) $($Browser.Log)")
        $driver = if ($way.Child) { Start-AsChild "$env:SystemRoot\System32\cmd.exe" $line $label } else {
            $own = Start-Process "$env:SystemRoot\System32\cmd.exe" -ArgumentList $line -PassThru -WindowStyle Hidden `
                -RedirectStandardOutput "$LogDir\$label.out.txt" -RedirectStandardError "$LogDir\$label.err.txt"
            $started.Add($own); $own
        }
        try {
            if ((Wait-Until 30 { try { Invoke-Driver $Browser 'Get' '/status' | Out-Null; $true } catch { $false } }) -eq 0) { throw 'its driver does not answer' }
            $created = Invoke-Driver $Browser 'Post' '/session' @{ capabilities = @{ alwaysMatch = (Get-Capabilities $Browser.Name $way.Sandbox) } }
            $Browser['Session'] = $created.sessionId
            Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/timeouts" @{ pageLoad = 15000 } | Out-Null
            $page = Get-Page $Browser $open
            if ($page -ne "$open|Example Domain") { throw "the allowed site shows '$page'" }
            $Browser['Way'] = $way.Name
            return $true
        } catch {
            Write-Host "NOTE: $($Browser.Name) does not run $($way.Name): $(Get-Reason $_ 700)"
            foreach ($stream in 'out', 'err') {
                Get-Content "$LogDir\$label.$stream.txt" -Tail 30 -ErrorAction SilentlyContinue |
                    ForEach-Object { Write-Host "  $($_.Substring(0, [math]::Min(300, $_.Length)))" }
            }
            & taskkill.exe /F /T /PID $driver.Id 2>&1 | Out-Null
            $Browser.Port++
        }
    }
    return $false
}
function Close-Browser($Browser) {
    try { Invoke-Driver $Browser 'Delete' "/session/$($Browser.Session)" | Out-Null } catch { Write-Host "close $($Browser.Name): $($_.Exception.Message)" }
}
# The page's own heading, or '' when the browser shows its error page.
function Get-Page($Browser, [string]$Site) {
    try {
        Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/url" @{ url = "http://$Site/" } | Out-Null
        return [string](Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/execute/sync" @{
                script = 'var h = document.querySelector("h1"); return location.hostname + "|" + (h ? h.textContent : "");'; args = @() })
    } catch {
        return 'error: ' + (Get-Reason $_ 160)
    }
}
function Get-Reason($Failure, [int]$Length) {
    $message = if ($Failure.ErrorDetails) { $Failure.ErrorDetails.Message } else { $Failure.Exception.Message }
    return $message.Substring(0, [math]::Min($Length, $message.Length))
}
function Test-Page($Browser, [string]$Site) { return (Get-Page $Browser $Site) -eq "$Site|Example Domain" }

function Write-Rules([string]$Blocked) {
    New-Item -ItemType Directory -Force -Path (Split-Path $database) | Out-Null
    & $probe $database $enrollment $Blocked $open
    if ($LASTEXITCODE -ne 0) { throw "The rules were not written ($LASTEXITCODE)" }
}

$hostsBefore = [IO.File]::ReadAllBytes($hostsFile)
$connection = $null
try {
    # The service must never reach the real server from here.
    Add-Content $hostsFile "`r`n127.0.0.1 api.osratech.com"
    New-Item -ItemType Directory -Force -Path $share | Out-Null
    & icacls.exe $share /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
    New-LocalUser -Name $childName -Password $childPassword | Out-Null
    Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $childName -ErrorAction SilentlyContinue
    $childSid = (Get-LocalUser $childName).SID.Value

    # --- 0. Before OSRA ----------------------------------------------------------------------
    Assert-Ok 'before: both sites resolve' ((Test-Open $open) -and (Test-Open $blocked))
    $direct = "try { (Resolve-DnsName $blocked -Type A -Server $outside -DnsOnly -NoHostsFile -ErrorAction Stop | Where-Object IPAddress | Select-Object -First 1).IPAddress } catch { 'refused' }"
    Assert-Ok 'before: a program can ask an outside DNS server itself' ((Invoke-AsChild $direct 'direct-before') -match '\d+\.\d+\.\d+\.\d+')
    # The value this code writes must be the one Windows documents for "do not use encrypted DNS".
    $admx = Get-Content "$env:SystemRoot\PolicyDefinitions\DnsClient.admx" -Raw
    $doh = @([regex]::Matches($admx, '(?s)<policy .*?</policy>') | ForEach-Object Value | Where-Object { $_ -match 'DoH' }) -join "`n"
    Write-Host "Windows' own definition of the encrypted DNS policy:`n$doh"
    Assert-Ok 'Windows knows the policy value DoHPolicy' ($doh -match 'DoHPolicy')

    # Settings of the family's own, which must survive everything. The child still has the old filter's proxy.
    New-Item -Force -Path $chromePolicy | Out-Null
    Set-ItemProperty $chromePolicy HomepageLocation 'https://family.example'
    Set-ItemProperty "HKCU:\$internet" ProxyServer 'proxy.school.example:8080'
    $keeper = Start-AsChild "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @('-NoProfile', '-Command',
        "reg add 'HKCU\$internet' /v ProxyServer /d 127.0.0.1:8877 /f; reg add 'HKCU\$internet' /v ProxyEnable /t REG_DWORD /d 1 /f; Start-Sleep 3600") 'child-session'
    Assert-Ok 'the child starts with the old proxy setting' ((Wait-Until 30 { (Get-ChildProxy) -eq 1 }) -gt 0)

    $childHome = (Get-CimInstance Win32_UserProfile -Filter "SID='$childSid'").LocalPath

    # One connection with a fixed DNS list, so that putting it back can be checked.
    $connection = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Sort-Object RouteMetric | Select-Object -First 1).InterfaceIndex
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses '9.9.9.9', '1.1.1.1'
    Assert-Ok 'before: the fixed DNS list works' ((Wait-Until 20 { Test-Open $blocked }) -gt 0)
    $before = Get-Settings
    Write-Host "Settings before:`n$before"

    # --- 1. Install an older version for a paired computer, then update it --------------------
    Write-Rules $blocked
    New-Item -ItemType Directory -Force -Path $installDir | Out-Null
    @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = $enrollment } |
        ConvertTo-Json | Set-Content (Join-Path $installDir 'agent.config.json') -Encoding utf8
    Invoke-Msi @('/i', $oldMsi, '/qn', '/norestart', '/l*v', "$LogDir\web-old.log")
    $took = Wait-Until 60 { Test-Blocked $blocked }
    Assert-Ok "the filter is on after the install ($took s)" ($took -gt 0)
    Invoke-Msi @('/i', $msi, '/qn', '/norestart', '/l*v', "$LogDir\web-update.log")
    $took = Wait-Until 60 { Test-Blocked $blocked }
    Assert-Ok "the filter is on after an update ($took s)" ($took -gt 0)
    Assert-Ok 'the allowed site resolves' (Test-Open $open)
    Write-Host "Settings with the filter:`n$(Get-Settings)"

    # --- 2. The child's account ---------------------------------------------------------------
    Assert-Ok 'child: Windows gives no address for the blocked site' ((Invoke-AsChild "try { 'got:' + ([Net.Dns]::GetHostAddresses('$blocked') -join ',') } catch { 'none' }" 'child-blocked') -match '^(none|got:(0\.0\.0\.0|::)(,(0\.0\.0\.0|::))*)\s*$')
    Assert-Ok 'child: the allowed site still has one' ((Invoke-AsChild "try { 'got:' + ([Net.Dns]::GetHostAddresses('$open') -join ',') } catch { 'none' }" 'child-open') -match '^got:.*[1-9]')
    Assert-Ok 'child: a program cannot ask an outside DNS server itself' ((Invoke-AsChild $direct 'direct-udp') -match 'refused')
    $tcp = "`$c = New-Object Net.Sockets.TcpClient; try { if (`$c.ConnectAsync('$outside', PORT).Wait(5000)) { 'connected' } else { 'refused' } } catch { 'refused' }"
    Assert-Ok 'child: port 53 over TCP is closed too' ((Invoke-AsChild $tcp.Replace('PORT', '53') 'direct-tcp') -match 'refused')
    Assert-Ok 'child: encrypted DNS on port 853 is closed too' ((Invoke-AsChild $tcp.Replace('PORT', '853') 'direct-dot') -match 'refused')
    Assert-Ok 'child: an ordinary connection still works' ((Invoke-AsChild $tcp.Replace('PORT', '443') 'direct-https') -match 'connected')
    Assert-Ok 'SafeSearch: Google answers from its SafeSearch host' (@(Resolve-DnsName www.google.com -Type A -DnsOnly | ForEach-Object { $_.PSObject.Properties['NameHost'] } | Where-Object { $_ } | ForEach-Object Value) -contains 'forcesafesearch.google.com')
    $took = Wait-Until 90 { (Get-ChildProxy) -eq 0 }
    Assert-Ok "the old filter's proxy is gone from the child's account ($took s)" ($took -gt 0)
    Assert-Ok "a proxy that is not OSRA's stays" ((Get-ItemProperty "HKCU:\$internet").ProxyServer -eq 'proxy.school.example:8080')

    foreach ($browser in $browsers) {
        $opened = Open-Browser $browser
        Assert-Ok "$($browser.Name): the allowed site opens$(if ($opened) { ' ' + $browser.Way })" $opened
        if (-not $opened) { continue } # its other rows would prove nothing
        $page = Get-Page $browser $blocked
        Assert-Ok "$($browser.Name) $($browser.Way): the blocked site does not open, with the browser's own encrypted DNS chosen ($page)" ($page -notmatch 'Example Domain')
    }

    # --- 3. A change is repaired --------------------------------------------------------------
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses $outside
    $took = Wait-Until 40 { Test-Blocked $blocked }
    Assert-Ok "a changed DNS setting is put right ($took s)" ($took -gt 0)

    # --- 4. The parent allows the site; the service stops and starts ----------------------------
    Stop-Service $serviceName
    Assert-Ok 'stopped: both sites resolve' ((Test-Open $open) -and (Test-Open $blocked))
    # What somebody chose after the filter started is theirs, so that is what comes back. Then the first list again.
    Assert-Ok 'stopped: the DNS list from the row above is in place' ((Get-DnsClientServerAddress -InterfaceIndex $connection -AddressFamily IPv4).ServerAddresses -join ',' -eq $outside)
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses '9.9.9.9', '1.1.1.1'
    Assert-Ok 'stopped: a program can ask an outside DNS server again' ((Invoke-AsChild $direct 'direct-stopped') -match '\d+\.\d+\.\d+\.\d+')
    Assert-Ok 'stopped: browsers still use the computer''s DNS' ((Get-ItemProperty $chromePolicy).DnsOverHttpsMode -eq 'off')
    Write-Rules 'blocked.example'
    Start-Service $serviceName
    Assert-Ok 'the filter is on again' ((Wait-Until 60 { Test-Blocked 'blocked.example' }) -gt 0)
    foreach ($browser in $browsers) {
        if (-not $browser.ContainsKey('Way')) { continue } # already a failed row
        $took = Wait-Until 40 { Test-Page $browser $blocked }
        Assert-Ok "$($browser.Name) $($browser.Way): the same site opens once the parent allows it ($took s)" ($took -gt 0)
        Close-Browser $browser
    }

    # --- 5. A crash. Nothing of OSRA runs, and Windows is not told anything ----------------------
    Stop-Service $serviceName
    Write-Rules $blocked
    Start-Service $serviceName
    Assert-Ok 'the site is blocked again' ((Wait-Until 60 { Test-Blocked $blocked }) -gt 0)
    & taskkill.exe /F /PID (Get-Service4).ProcessId | Out-Null
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $opened = Test-Open $open
    $firstAnswer = [math]::Round($watch.Elapsed.TotalSeconds, 1)
    Assert-Ok "after a crash the first name resolves at once ($firstAnswer s)" ($opened -and $firstAnswer -lt 5)
    Assert-Ok 'and OSRA was not running yet' ((Get-Service4).State -ne 'Running')
    $took = Wait-Until 60 { Test-Blocked $blocked }
    Assert-Ok "Windows starts OSRA again and the filter is back ($took s)" ($took -gt 0)

    # --- 6. Removal right after a crash ---------------------------------------------------------
    & taskkill.exe /F /PID (Get-Service4).ProcessId | Out-Null
    Invoke-Msi @('/x', $msi, '/qn', '/norestart', '/l*v', "$LogDir\web-uninstall.log")
    Assert-Ok 'removed: the service is gone' ($null -eq (Get-Service4))
    Assert-Ok 'removed: both sites resolve' ((Test-Open $open) -and (Test-Open $blocked))
    Assert-Ok 'removed: a program can ask an outside DNS server again' ((Invoke-AsChild $direct 'direct-removed') -match '\d+\.\d+\.\d+\.\d+')
    $after = Get-Settings
    Assert-Ok 'removed: every DNS and browser setting is as it was' ($after -eq $before)
    if ($after -ne $before) { Write-Host "Settings after:`n$after" }
    Assert-Ok 'removed: nothing of the filter stays in the registry' (-not (Test-Path 'HKLM:\SOFTWARE\OSRA\WebFilter'))
}
finally {
    if ($failures.Count -gt 0 -or $Error.Count -gt 0) {
        Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddMinutes(-15) } -ErrorAction SilentlyContinue |
            Where-Object { $_.ProviderName -match 'OSRA|\.NET|Application Error' } | Select-Object -First 40 |
            ForEach-Object { "$($_.TimeCreated.ToString('HH:mm:ss')) $($_.ProviderName) $($_.LevelDisplayName): $($_.Message)" } |
            Tee-Object "$LogDir\web-events.txt" | ForEach-Object { Write-Host $_.Substring(0, [math]::Min(500, $_.Length)) }
    }
    foreach ($process in $started) { if (-not $process.HasExited) { & taskkill.exe /F /T /PID $process.Id 2>&1 | Out-Null } }
    if ($connection) { Set-DnsClientServerAddress -InterfaceIndex $connection -ResetServerAddresses }
    [IO.File]::WriteAllBytes($hostsFile, $hostsBefore)
    Remove-LocalUser $childName -ErrorAction SilentlyContinue
}
if ($failures.Count -gt 0) { throw "The web filter test failed in $($failures.Count) rows:`n$($failures -join "`n")" }
Write-Host 'Web filter test finished.'
