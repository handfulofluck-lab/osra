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

    [Parameter(Mandatory = $true)][string]$LogDir,

    # On Windows 11: the browsers open real windows, and the child makes a VPN in Windows' own settings.
    [switch]$Windows11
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

# Every DNS list and browser policy, to compare before and after. A key that goes while it is read makes the list incomplete, so
# all of it is read again. Everything else that goes wrong, such as a missing right, ends the check.
function Get-Settings {
    foreach ($again in 1..20) {
        try { return Read-Settings }
        catch {
            $why = $_.Exception.GetBaseException()
            if ($again -eq 20 -or -not ($why -is [IO.IOException] -or $why -is [Management.Automation.ItemNotFoundException])) { throw }
            Start-Sleep -Milliseconds 100
        }
    }
}
# Nothing when there is no such policy. In one step: Get-Item looks first and opens then, and a key that goes in between ends with
# an error of its own. A missing right is still an error.
function Open-Policy([string]$Path) {
    if (-not $Path.StartsWith('HKLM:\')) { throw "Not a key of this computer: $Path" }
    return [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Path.Substring(6))
}
function Read-Settings {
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
        $key = Open-Policy $path
        if ($key) {
            try {
                foreach ($name in $key.GetValueNames()) {
                    $value = $key.GetValue($name)
                    if ($null -eq $value) { throw [IO.IOException]::new("$path has changed while it was read") }
                    "$path $name=$value"
                }
            }
            finally { $key.Dispose() }
        }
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

# Whether a program in the child's account may listen on port 53, for UDP and TCP.
function Get-PortTry([string]$Address, [string]$Name) {
    $process = Start-AsChild "$share\probe\WebFilterProbe.exe" @('listen', $Address, '0') $Name
    if (-not $process.WaitForExit(60000)) { throw "$Name did not finish" }
    return ([string](Get-Content "$LogDir\$Name.out.txt" -Raw)).Trim()
}
function Assert-PortKept([string]$When, [string]$Name) {
    foreach ($address in '127.0.0.1', '0.0.0.0', '::1', '::') {
        $try = Get-PortTry $address "$Name-$($address.Replace(':', 'x'))"
        Assert-Ok "${When}, child: a program cannot take port 53 on $address ($try)" ($try -match '^udp=(?!taken)\w+ tcp=(?!taken)\w+$')
    }
}
function Assert-PortFree([string]$When, [string]$Name) {
    $try = Get-PortTry '127.0.0.1' $Name
    Assert-Ok "${When}, child: port 53 is free ($try)" ($try -eq 'udp=taken tcp=taken')
}

# How many of the lasting rules for port 53 Windows has: one for IPv4 and one for IPv6, or none.
function Get-PortRules {
    $file = "$LogDir\filters.xml"
    Remove-Item $file -ErrorAction SilentlyContinue
    & netsh.exe wfp show filters "file=$file" | Out-Null
    return [regex]::Matches((Get-Content $file -Raw), 'OSRA: port 53 on this computer is for the web filter').Count
}

# Windows' rules for the time of an update: 8 while they are there.
function Get-HoldRules {
    $file = "$LogDir\filters.xml"
    & netsh.exe wfp show filters "file=$file" | Out-Null
    return [regex]::Matches((Get-Content $file -Raw), '6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a625[2-9]').Count
}
function Start-Hold {
    & $probe hold "$installDir\OSRA.Service.exe"
    if ($LASTEXITCODE -ne 0) { throw 'The rules for an update could not be set' }
}

# Keeps the filter busy from the child's account for a minute and returns the counts.
function Invoke-Flood([string]$Kind) {
    $process = Start-AsChild "$share\probe\WebFilterProbe.exe" @('flood', $Kind, '60', $blocked, $outside) "flood-$Kind"
    if (-not $process.WaitForExit(120000)) { throw "The $Kind flood did not finish" }
    $line = [string](Get-Content "$LogDir\flood-$Kind.out.txt" -Raw)
    Write-Host "Flood ${Kind}: $line"
    $counts = @{}
    foreach ($match in [regex]::Matches($line, '(\w+)=(\d+)')) { $counts[$match.Groups[1].Value] = [long]$match.Groups[2].Value }
    if ($counts.Count -ne 7) { throw "The $Kind flood gave no counts: $(Get-Content "$LogDir\flood-$Kind.err.txt" -Raw)" }
    return $counts
}

# --- The first filter's certificate, as Windows stores it in an account ---
function New-StoredCertificate([switch]$WithPrivateKey) {
    $rsa = [Security.Cryptography.RSA]::Create(2048)
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=OSRA Test Root', $rsa,
        [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $certificate = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(1))
    $data = if ($WithPrivateKey) { $certificate.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pfx) } else { $certificate.RawData }
    return , [byte[]]([BitConverter]::GetBytes(32) + [BitConverter]::GetBytes(1) + [BitConverter]::GetBytes($data.Length) + $data)
}

# --- Browsers, driven over WebDriver. Each user has set the browser's own encrypted DNS to "always". ---
$dohServer = 'https://1.1.1.1/dns-query'
$browsers = @(
    @{ Name = 'Chrome'; Port = 9601; Driver = "$env:CHROMEWEBDRIVER\chromedriver.exe" }
    @{ Name = 'Edge'; Port = 9611; Driver = "$env:EDGEWEBDRIVER\msedgedriver.exe" }
    @{ Name = 'Firefox'; Port = 9621; Driver = "$env:GECKOWEBDRIVER\geckodriver.exe" }
)
function Get-Capabilities([string]$Name) {
    if ($Name -eq 'Firefox') {
        return @{ browserName = 'firefox'; 'moz:firefoxOptions' = @{ args = @(if (-not $Windows11) { '-headless' })
                prefs = @{ 'network.trr.mode' = 3; 'network.trr.uri' = $dohServer } } }
    }
    $options = @{ args = @(if (-not $Windows11) { '--headless=new' }) + '--disable-gpu'; localState = @{ dns_over_https = @{ mode = 'secure'; templates = $dohServer } } }
    if ($Name -eq 'Edge') { return @{ browserName = 'MicrosoftEdge'; 'ms:edgeOptions' = $options; 'ms:loggingPrefs' = @{ performance = 'ALL' } } }
    return @{ browserName = 'chrome'; 'goog:chromeOptions' = $options; 'goog:loggingPrefs' = @{ performance = 'ALL' } }
}
function Invoke-Driver($Browser, [string]$Method, [string]$Path, $Body = $null) {
    $request = @{ Method = $Method; Uri = "http://127.0.0.1:$($Browser.Port)$Path"; TimeoutSec = 60; ContentType = 'application/json' }
    if ($null -ne $Body) { $request.Body = $Body | ConvertTo-Json -Depth 10 }
    return (Invoke-RestMethod @request).value
}
# Reads the browser version reported by WebDriver's /session response (W3C capabilities.browserVersion, or legacy capabilities.version).
function Get-BrowserVersion($Created) {
    if ($null -eq $Created -or -not $Created.PSObject.Properties['capabilities'] -or $null -eq $Created.capabilities) { return 'unknown' }
    $caps = $Created.capabilities
    foreach ($prop in 'browserVersion', 'version') {
        if ($caps.PSObject.Properties[$prop]) {
            $value = ([string]$caps.$prop).Trim()
            if ($value) { return $value }
        }
    }
    return 'unknown'
}
# Starts the browser in the child's account. False when it doesn't open the allowed site.
function Open-Browser($Browser) {
    $folder = "$share\$($Browser.Name)"
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    # The process inherits the runner's folders, which the child may not write to: Chrome and Edge do not start then.
    $set = "set TEMP=$folder&& set TMP=$folder&& set USERPROFILE=$childHome&& set APPDATA=$childHome\AppData\Roaming&& set LOCALAPPDATA=$childHome\AppData\Local&& "
    Start-AsChild "$env:SystemRoot\System32\cmd.exe" @("/c $set`"$($Browser.Driver)`" --port=$($Browser.Port)") $Browser.Name | Out-Null
    try {
        if ((Wait-Until 30 { try { Invoke-Driver $Browser 'Get' '/status' | Out-Null; $true } catch { $false } }) -eq 0) { throw 'its driver does not answer' }
        $created = Invoke-Driver $Browser 'Post' '/session' @{ capabilities = @{ alwaysMatch = (Get-Capabilities $Browser.Name) } }
        $Browser['Session'] = $created.sessionId
        Write-Host "$($Browser.Name) version: $(Get-BrowserVersion $created)"
        Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/timeouts" @{ pageLoad = 15000 } | Out-Null
        $page = Get-Page $Browser $open
        if ($page -ne "$open|$($titles[$open])") { throw "the allowed site shows '$page'" }
        $Browser['Opened'] = $true
        if ($Windows11) {
            $program = @{ Chrome = 'chrome'; Edge = 'msedge'; Firefox = 'firefox' }[$Browser.Name]
            $windows = @(Get-Process $program -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | ForEach-Object MainWindowTitle)
            Assert-Ok "child: $($Browser.Name) has a window open ($($windows -join ', '))" ($windows.Count -gt 0)
        }
        return $true
    } catch {
        Write-Host "$($Browser.Name): $(Get-Reason $_ 700)"
        foreach ($stream in 'out', 'err') {
            Get-Content "$LogDir\$($Browser.Name).$stream.txt" -Tail 30 -ErrorAction SilentlyContinue |
                ForEach-Object { Write-Host "  $($_.Substring(0, [math]::Min(300, $_.Length)))" }
        }
        return $false
    }
}
function Close-Browser($Browser) {
    try { Invoke-Driver $Browser 'Delete' "/session/$($Browser.Session)" | Out-Null } catch { Write-Host "close $($Browser.Name): $($_.Exception.Message)" }
}
# The page's address and title. A browser's error page has another title.
# On an error page without a code, only document state, element presence and lengths are read — never page source.
# innerText and textContent are read on document.body (distinguishing an empty body from hidden text); outerHTML on documentElement.
function Get-ErrorPagePollScript {
    return 'const e = document.querySelector(".error-code"), b = document.body, r = document.documentElement; return { text: (e && e.textContent ? e.textContent.trim() : "") || (b && typeof b.innerText === "string" ? b.innerText : ""), readyState: String(document.readyState || ""), errorCode: Boolean(e), body: Boolean(b), innerText: b && typeof b.innerText === "string" ? b.innerText.length : 0, textContent: b && typeof b.textContent === "string" ? b.textContent.length : 0, outerHTML: r && typeof r.outerHTML === "string" ? r.outerHTML.length : 0 };'
}
function Format-ErrorPageSnapshot($Snapshot) {
    if ($null -eq $Snapshot) { return 'none' }
    $hasCode = ([bool]$Snapshot.errorCode).ToString().ToLowerInvariant()
    $hasBody = ([bool]$Snapshot.body).ToString().ToLowerInvariant()
    return "readyState=$($Snapshot.readyState), .error-code=$hasCode, body=$hasBody, innerText=$($Snapshot.innerText), textContent=$($Snapshot.textContent), outerHTML=$($Snapshot.outerHTML)"
}
# True only when a single poll snapshot is readable and shows a complete, empty bare HTML shell (outerHTML <= 39).
function Test-BlankErrorSnapshot($Snapshot) {
    if ($null -eq $Snapshot) { return $false }
    try {
        if (([string]$Snapshot.text).Trim().Length -gt 0) { return $false }
        return ([string]$Snapshot.readyState) -ceq 'complete' -and
            (-not [bool]$Snapshot.errorCode) -and
            ([int]$Snapshot.innerText -eq 0) -and
            ([int]$Snapshot.textContent -eq 0) -and
            ([int]$Snapshot.outerHTML -ge 0 -and [int]$Snapshot.outerHTML -le 39)
    } catch {
        return $false
    }
}
function Get-Page($Browser, [string]$Site) {
    try {
        Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/url" @{ url = "https://$Site/" } | Out-Null
        $page = [string](Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/execute/sync" @{
                script = 'return location.hostname + "|" + document.title;'; args = @() })
        if ($page -notlike 'chromewebdata|*') { return $page }
        # The browser's own error page, and its driver said nothing. The page names the reason, sometimes a moment later.
        $pollScript = Get-ErrorPagePollScript
        $polls = @{ HasFirst = $false; First = $null; Last = $null; AllBlank = $true }
        $null = Wait-Until 10 {
            $snapshot = Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/execute/sync" @{
                    script = $pollScript; args = @() }
            if (-not $polls.HasFirst) { $polls.HasFirst = $true; $polls.First = $snapshot }
            $polls.Last = $snapshot
            if (-not (Test-BlankErrorSnapshot $snapshot)) { $polls.AllBlank = $false }
            $textNow = if ($null -ne $snapshot) { [string]$snapshot.text } else { '' }
            $textNow -cmatch '\b(ERR_[A-Z0-9_]+|DNS_PROBE_FINISHED_[A-Z_]+)\b'
        }
        $text = if ($null -ne $polls.Last) { [string]$polls.Last.text } else { '' }
        $code = [regex]::Match($text, '\b(ERR_[A-Z0-9_]+|DNS_PROBE_FINISHED_[A-Z_]+)\b').Value
        if ($code) { return "error page: $code" }
        $allBlank = ($polls.HasFirst -and $polls.AllBlank).ToString().ToLowerInvariant()
        $diag = "first[$(Format-ErrorPageSnapshot $polls.First)] last[$(Format-ErrorPageSnapshot $polls.Last)] allBlank=$allBlank"
        $trimmed = $text.Trim()
        if ($trimmed) { return "error page without a code: $($trimmed.Substring(0, [math]::Min(300, $trimmed.Length))); $diag" }
        return "error page without a code: $diag"
    } catch {
        return 'error: ' + (Get-Reason $_ 300)
    }
}
function Get-Reason($Failure, [int]$Length) {
    $message = if ($Failure.ErrorDetails) { $Failure.ErrorDetails.Message } else { $Failure.Exception.Message }
    return $message.Substring(0, [math]::Min($Length, $message.Length))
}
# Three kinds of answer: "site|title" for an open page, "error page: CODE" read from the browser's own error page, and
# "error: ..." from its driver. Only the last two can say that the name was not found, each in its own way.
# On its page Chrome writes DNS_PROBE_FINISHED_NXDOMAIN for ERR_NAME_NOT_RESOLVED, once it has asked again itself.
function Test-NameNotFound([string]$Page) {
    return $Page -cmatch '\Aerror page: (ERR_NAME_NOT_RESOLVED|ERR_ADDRESS_INVALID|DNS_PROBE_FINISHED_NXDOMAIN)\z' -or
        ($Page.StartsWith('error: ', [StringComparison]::Ordinal) -and $Page -cmatch '\b(net::ERR_NAME_NOT_RESOLVED|net::ERR_ADDRESS_INVALID|neterror\?e=dnsNotFound)\b')
}
# Mutants: look for the code anywhere in the answer; accept the beginning of a longer code; accept any error page.
function Invoke-NameNotFoundSelfTest {
    $driver = "error: {`n  `"value`": {`n    `"error`": `"unknown error`",`n    `"message`": `"unknown error: "
    foreach ($case in @(
            @{ Name = 'the driver of Chrome or Edge names the reason'; Page = $driver + 'net::ERR_NAME_NOT_RESOLVED\n  (Session info: chrome=1)"'; Expected = $true },
            @{ Name = 'the driver of Firefox names the reason (http)'; Page = $driver + 'Reached error page: about:neterror?e=dnsNotFound\u0026u=http%3A//test.example/"'; Expected = $true },
            @{ Name = 'the driver of Firefox names the reason (https)'; Page = $driver + 'Reached error page: about:neterror?e=dnsNotFound\u0026u=https%3A//test.example/"'; Expected = $true },
            @{ Name = 'an error page says ERR_NAME_NOT_RESOLVED'; Page = 'error page: ERR_NAME_NOT_RESOLVED'; Expected = $true },
            @{ Name = 'an error page says DNS_PROBE_FINISHED_NXDOMAIN'; Page = 'error page: DNS_PROBE_FINISHED_NXDOMAIN'; Expected = $true },
            @{ Name = 'an open page whose title looks like the error'; Page = 'test.example|error page: DNS_PROBE_FINISHED_NXDOMAIN'; Expected = $false },
            @{ Name = 'an open page whose title has the code of a driver'; Page = 'test.example|error: net::ERR_NAME_NOT_RESOLVED'; Expected = $false },
            @{ Name = 'an open page'; Page = 'test.example|Test'; Expected = $false },
            @{ Name = 'a longer code on the page'; Page = 'error page: ERR_NAME_NOT_RESOLVED_EXTRA'; Expected = $false },
            @{ Name = 'a longer code from the driver'; Page = $driver + 'net::ERR_NAME_NOT_RESOLVED_EXTRA"'; Expected = $false },
            @{ Name = 'no internet, on the page'; Page = 'error page: DNS_PROBE_FINISHED_NO_INTERNET'; Expected = $false },
            @{ Name = 'a refused connection, on the page'; Page = 'error page: ERR_CONNECTION_REFUSED'; Expected = $false },
            @{ Name = 'a timeout from the driver'; Page = $driver + 'net::ERR_CONNECTION_TIMED_OUT"'; Expected = $false },
            @{ Name = 'an error page without a code'; Page = 'error page without a code: '; Expected = $false },
            @{ Name = 'an error page without a code and with poll diagnostics'; Page = 'error page without a code: first[readyState=complete, .error-code=false, body=true, innerText=0, textContent=0, outerHTML=38] last[readyState=complete, .error-code=false, body=true, innerText=0, textContent=0, outerHTML=38] allBlank=true'; Expected = $false },
            @{ Name = 'no answer'; Page = ''; Expected = $false })) {
        Assert-Ok "self-test, name not found = $($case.Expected): $($case.Name)" ((Test-NameNotFound $case.Page) -eq $case.Expected)
    }
}
# Mutants: overwrite first with last; record only the first poll; omit a presence flag or length; dump page source into the log; accept a diagnostic no-code answer as name-not-found; open http:// instead of https://.
function Invoke-GetPageDiagnosticSelfTest {
    $browser = @{ Name = 'SelfTest'; Session = 'self-test' }
    $requestedUrls = [System.Collections.Generic.List[string]]::new()
    $run = {
        param([object[]]$Snapshots)
        $state = @{ Index = 0 }
        function Invoke-Driver($Browser, [string]$Method, [string]$Path, $Body = $null) {
            if ($Path -like '*/url') { $requestedUrls.Add([string]$Body.url); return $null }
            if ($Body.script -like '*location.hostname*') { return 'chromewebdata|' }
            $i = [math]::Min($state.Index, $Snapshots.Count - 1)
            $state.Index++
            return $Snapshots[$i]
        }
        function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
            for ($n = 0; $n -lt $Snapshots.Count; $n++) {
                if (& $Condition) { return 0.1 }
            }
            return 0
        }
        return Get-Page $browser 'blocked.example'
    }

    $empty = & $run @(
        [pscustomobject]@{ text = ''; readyState = 'loading'; errorCode = $false; body = $false; innerText = 0; textContent = 0; outerHTML = 13; source = '<html>CANARY_HTML_FIRST</html>' },
        [pscustomobject]@{ text = ''; readyState = 'interactive'; errorCode = $false; body = $true; innerText = 0; textContent = 20; outerHTML = 200 },
        [pscustomobject]@{ text = ''; readyState = 'complete'; errorCode = $true; body = $true; innerText = 0; textContent = 142; outerHTML = 4821; source = '<html>CANARY_HTML_LAST</html>' }
    )
    Assert-Ok 'self-test, Get-Page opens sites over https://' ($requestedUrls.Count -ge 1 -and $requestedUrls[0] -ceq 'https://blocked.example/')
    $expectedEmpty = 'error page without a code: first[readyState=loading, .error-code=false, body=false, innerText=0, textContent=0, outerHTML=13] last[readyState=complete, .error-code=true, body=true, innerText=0, textContent=142, outerHTML=4821] allBlank=false'
    Assert-Ok 'self-test, Get-Page records first and last poll diagnostics without middle poll' ($empty -eq $expectedEmpty)
    Assert-Ok 'self-test, Get-Page empty error page still fails Test-NameNotFound' (-not (Test-NameNotFound $empty))
    Assert-Ok 'self-test, Get-Page diagnostic logs no page source' ($empty -notmatch 'CANARY_HTML|<html|<body')

    $late = & $run @(
        [pscustomobject]@{ text = ''; readyState = 'loading'; errorCode = $false; body = $false; innerText = 0; textContent = 0; outerHTML = 13 },
        [pscustomobject]@{ text = 'DNS_PROBE_FINISHED_NXDOMAIN'; readyState = 'complete'; errorCode = $true; body = $true; innerText = 27; textContent = 27; outerHTML = 500 }
    )
    Assert-Ok 'self-test, Get-Page still returns strict error page code once it appears' ($late -eq 'error page: DNS_PROBE_FINISHED_NXDOMAIN' -and (Test-NameNotFound $late))

    $plain = & $run @(
        [pscustomobject]@{ text = '  Site blocked without code  '; readyState = 'complete'; errorCode = $false; body = $true; innerText = 25; textContent = 80; outerHTML = 600 }
    )
    $expectedPlain = 'error page without a code: Site blocked without code; first[readyState=complete, .error-code=false, body=true, innerText=25, textContent=80, outerHTML=600] last[readyState=complete, .error-code=false, body=true, innerText=25, textContent=80, outerHTML=600] allBlank=false'
    Assert-Ok 'self-test, Get-Page keeps non-code text alongside first/last poll diagnostics and still fails Test-NameNotFound' ($plain -eq $expectedPlain -and -not (Test-NameNotFound $plain))

    $nullFirst = & $run @(
        $null,
        [pscustomobject]@{ text = ''; readyState = 'complete'; errorCode = $false; body = $true; innerText = 0; textContent = 0; outerHTML = 39 }
    )
    $expectedNullFirst = 'error page without a code: first[none] last[readyState=complete, .error-code=false, body=true, innerText=0, textContent=0, outerHTML=39] allBlank=false'
    Assert-Ok 'self-test, Get-Page preserves a null first poll as none' ($nullFirst -eq $expectedNullFirst)
}
# Complete and empty browser error page throughout the entire poll: every poll snapshot was readable and blank
# (allBlank=true), and both endpoints show readyState=complete, no .error-code, zero text, outerHTML <= 39.
function Test-BlankErrorPage([string]$Page) {
    $blank = 'readyState=complete, \.error-code=false, body=(true|false), innerText=0, textContent=0, outerHTML=([0-9]|[1-3][0-9])'
    return $Page -cmatch "\Aerror page without a code: first\[$blank\] last\[$blank\] allBlank=true\z"
}
# Reads (and drains) Chromium's WebDriver performance log. Firefox has no performance log endpoint.
function Get-PerformanceLog($Browser) {
    if ($Browser.Name -eq 'Firefox') { return @() }
    try {
        return @(Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/se/log" @{ type = 'performance' })
    } catch {
        try {
            return @(Invoke-Driver $Browser 'Post' "/session/$($Browser.Session)/log" @{ type = 'performance' })
        } catch {
            return @()
        }
    }
}
# Reads Chromium performance log entries for Network.loadingFailed of a direct main-document request to https://$Site/.
# Tracks every URL seen for each requestId (including redirectResponse) so a same-requestId http:// -> https:// upgrade is told apart and rejected.
# Only exact net::ERR_NAME_NOT_RESOLVED (not canceled) passes; no entry, another address, a redirected/upgraded request, a subframe/non-Document, or another error (including net::ERR_BLOCKED_BY_CLIENT) fails.
function Find-MainDocumentLoadingFailed($Entries, [string]$Site) {
    $expectedUrl = "https://$Site/"
    $requests = @{}
    $matched = $null
    $otherFailed = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) { continue }
        $raw = if ($entry -is [string]) { $entry } elseif ($entry.PSObject.Properties['message']) { [string]$entry.message } else { $null }
        if (-not $raw) { continue }
        try { $outer = $raw | ConvertFrom-Json } catch { continue }
        if ($null -eq $outer -or -not $outer.PSObject.Properties['message']) { continue }
        $msg = $outer.message
        if ($null -eq $msg -or -not $msg.PSObject.Properties['method'] -or -not $msg.PSObject.Properties['params']) { continue }
        $method = [string]$msg.method
        $params = $msg.params
        $webview = if ($outer.PSObject.Properties['webview']) { [string]$outer.webview } else { '' }
        if ($method -ceq 'Network.requestWillBeSent') {
            $reqId = if ($params.PSObject.Properties['requestId']) { [string]$params.requestId } else { '' }
            $reqType = if ($params.PSObject.Properties['type']) { [string]$params.type } else { '' }
            $url = if ($params.PSObject.Properties['request'] -and $params.request.PSObject.Properties['url']) { [string]$params.request.url } else { '' }
            $frameId = if ($params.PSObject.Properties['frameId']) { [string]$params.frameId } else { '' }
            $loaderId = if ($params.PSObject.Properties['loaderId']) { [string]$params.loaderId } else { '' }
            $isMainFrame = ($webview -and $frameId -and $frameId -ceq $webview) -and ($loaderId -and $loaderId -ceq $reqId)
            if ($reqId) {
                if (-not $requests.ContainsKey($reqId)) {
                    $requests[$reqId] = @{ Urls = [System.Collections.Generic.List[string]]::new(); Type = $reqType; IsMainFrame = $isMainFrame; SentCount = 0 }
                }
                $reqEntry = $requests[$reqId]
                $reqEntry.SentCount++
                if ($params.PSObject.Properties['redirectResponse'] -and $null -ne $params.redirectResponse -and $params.redirectResponse.PSObject.Properties['url']) {
                    $redirUrl = [string]$params.redirectResponse.url
                    if ($redirUrl -and ($reqEntry.Urls.Count -eq 0 -or -not $reqEntry.Urls[$reqEntry.Urls.Count - 1].Equals($redirUrl, [StringComparison]::OrdinalIgnoreCase))) {
                        $reqEntry.Urls.Add($redirUrl)
                    }
                }
                if ($url) { $reqEntry.Urls.Add($url) }
                if ($reqType) { $reqEntry.Type = $reqType }
                if (-not $isMainFrame) { $reqEntry.IsMainFrame = $false }
            }
        } elseif ($method -ceq 'Network.loadingFailed') {
            $reqId = if ($params.PSObject.Properties['requestId']) { [string]$params.requestId } else { '' }
            $failType = if ($params.PSObject.Properties['type']) { [string]$params.type } else { '' }
            $errorText = if ($params.PSObject.Properties['errorText']) { [string]$params.errorText } else { '' }
            $canceled = if ($params.PSObject.Properties['canceled']) { [bool]$params.canceled } else { $false }
            if (-not $reqId -or -not $requests.ContainsKey($reqId)) { continue }
            $req = $requests[$reqId]
            $chain = ($req.Urls -join ' -> ')
            $isDirectExpected = ($req.SentCount -eq 1) -and ($req.Urls.Count -eq 1) -and $req.Urls[0].Equals($expectedUrl, [StringComparison]::OrdinalIgnoreCase)
            if ($req.Type -ceq 'Document' -and $failType -ceq 'Document' -and $req.IsMainFrame -and $isDirectExpected) {
                $matched = [pscustomobject]@{ ErrorText = $errorText; Canceled = $canceled; Url = $req.Urls[0] }
            } else {
                $cancelNote = if ($canceled) { ' [canceled]' } else { '' }
                $otherFailed.Add("$($req.Type)/$failType $chain -> $errorText$cancelNote")
            }
        }
    }
    if ($null -eq $matched) {
        $note = if ($otherFailed.Count -gt 0) { " (other: $(($otherFailed | Select-Object -First 3) -join '; '))" } else { '' }
        return [pscustomobject]@{ Ok = $false; Answer = "network: no main-document Network.loadingFailed for $expectedUrl$note" }
    }
    $ok = (-not $matched.Canceled) -and ($matched.ErrorText -ceq 'net::ERR_NAME_NOT_RESOLVED')
    $cancelTag = if ($matched.Canceled) { ' [canceled]' } else { '' }
    return [pscustomobject]@{ Ok = $ok; Answer = "network: Network.loadingFailed($($matched.Url)) = $($matched.ErrorText)$cancelTag" }
}
# Checks that a browser does not open a blocked site. When Chrome/Edge sits on a complete, empty error page
# throughout the whole poll, reads Network.loadingFailed for the direct main-document request to https://$Site/
# from the browser's performance log (no second opening). Only net::ERR_NAME_NOT_RESOLVED passes; both answers are printed.
function Test-BlockedBrowserPage($Browser, [string]$Site) {
    $null = Get-PerformanceLog $Browser
    $first = Get-Page $Browser $Site
    if (-not (Test-BlankErrorPage $first)) {
        return [pscustomobject]@{ Ok = (Test-NameNotFound $first); Detail = $first; Attempts = 1 }
    }
    $entries = Get-PerformanceLog $Browser
    $net = Find-MainDocumentLoadingFailed $entries $Site
    return [pscustomobject]@{
        Ok       = $net.Ok
        Detail   = "page: $first | $($net.Answer)"
        Attempts = 1
    }
}
# Mutants: accept a blank error page without Network.loadingFailed; accept another address, http://, a same-requestId http:// -> https:// upgrade, a subframe, or a non-Document; accept net::ERR_BLOCKED_BY_CLIENT, another errorText, or a canceled load; open the URL more than once; consult network log on a wrong code or non-blank/transient-text page; omit either answer from the log.
function Invoke-BlockedBrowserPageSelfTest {
    $chromeCaps = Get-Capabilities 'Chrome'
    $edgeCaps = Get-Capabilities 'Edge'
    Assert-Ok 'self-test, Chrome and Edge enable performance logging' ($chromeCaps['goog:loggingPrefs'].performance -eq 'ALL' -and $edgeCaps['ms:loggingPrefs'].performance -eq 'ALL')
    Assert-Ok 'self-test, Get-BrowserVersion reads browserVersion, falls back to version, and reports unknown when missing' (
        (Get-BrowserVersion ([pscustomobject]@{ capabilities = [pscustomobject]@{ browserVersion = '154.0.7151.40' } })) -ceq '154.0.7151.40' -and
        (Get-BrowserVersion ([pscustomobject]@{ capabilities = [pscustomobject]@{ version = '136.0.1' } })) -ceq '136.0.1' -and
        (Get-BrowserVersion ([pscustomobject]@{ capabilities = [pscustomobject]@{} })) -ceq 'unknown' -and
        (Get-BrowserVersion $null) -ceq 'unknown'
    )

    $browser = @{ Name = 'Chrome'; Session = 'self-test' }
    $blank = 'error page without a code: first[readyState=complete, .error-code=false, body=true, innerText=0, textContent=0, outerHTML=39] last[readyState=complete, .error-code=false, body=true, innerText=0, textContent=0, outerHTML=39] allBlank=true'
    $nonBlank = 'error page without a code: first[readyState=complete, .error-code=false, body=true, innerText=0, textContent=142, outerHTML=4821] last[readyState=complete, .error-code=false, body=true, innerText=0, textContent=142, outerHTML=4821] allBlank=false'

    $newPerfEvent = {
        param([string]$Method, [hashtable]$Params, [string]$Webview = 'MAIN_FRAME')
        $json = (@{ message = @{ method = $Method; params = $Params }; webview = $Webview } | ConvertTo-Json -Depth 10 -Compress)
        return [pscustomobject]@{ level = 'INFO'; message = $json; timestamp = 1 }
    }
    $newDocFail = {
        param([string]$Url, [string]$ErrorText, [string]$ReqId = '100.1', [string]$Type = 'Document', [string]$FrameId = 'MAIN_FRAME', [string]$LoaderId = '100.1', [bool]$Canceled = $false)
        return @(
            (& $newPerfEvent 'Network.requestWillBeSent' @{ requestId = $ReqId; loaderId = $LoaderId; frameId = $FrameId; type = $Type; request = @{ url = $Url } }),
            (& $newPerfEvent 'Network.loadingFailed' @{ requestId = $ReqId; type = $Type; errorText = $ErrorText; canceled = $Canceled })
        )
    }

    $run = {
        param([string]$PageAnswer, [object[]]$PerfEntries)
        $state = @{ PageCalls = 0; LogCalls = 0 }
        function Get-Page($Browser, [string]$Site) { $state.PageCalls++; return $PageAnswer }
        function Get-PerformanceLog($Browser) {
            $state.LogCalls++
            if ($state.LogCalls -eq 1) { return @() } # pre-navigation drain
            return $PerfEntries
        }
        $res = Test-BlockedBrowserPage $browser 'blocked.example'
        return [pscustomobject]@{ Ok = $res.Ok; Detail = $res.Detail; Attempts = $res.Attempts; PageCalls = $state.PageCalls; LogCalls = $state.LogCalls }
    }

    $okNet = & $run $blank (& $newDocFail 'https://blocked.example/' 'net::ERR_NAME_NOT_RESOLVED')
    Assert-Ok 'self-test, blank error page with direct https main-document net::ERR_NAME_NOT_RESOLVED passes and prints both answers' ($okNet.Ok -and $okNet.Attempts -eq 1 -and $okNet.PageCalls -eq 1 -and $okNet.Detail -eq "page: $blank | network: Network.loadingFailed(https://blocked.example/) = net::ERR_NAME_NOT_RESOLVED")

    $blockedByClient = & $run $blank (& $newDocFail 'https://blocked.example/' 'net::ERR_BLOCKED_BY_CLIENT')
    Assert-Ok 'self-test, blank error page with net::ERR_BLOCKED_BY_CLIENT stays red and prints both answers' ((-not $blockedByClient.Ok) -and $blockedByClient.PageCalls -eq 1 -and $blockedByClient.Detail -eq "page: $blank | network: Network.loadingFailed(https://blocked.example/) = net::ERR_BLOCKED_BY_CLIENT")

    $httpOnly = & $run $blank (& $newDocFail 'http://blocked.example/' 'net::ERR_NAME_NOT_RESOLVED')
    Assert-Ok 'self-test, blank error page with plain http:// Network.loadingFailed fails when https:// is expected' ((-not $httpOnly.Ok) -and $httpOnly.PageCalls -eq 1 -and $httpOnly.Detail.StartsWith("page: $blank | network: no main-document Network.loadingFailed for https://blocked.example/", [StringComparison]::Ordinal) -and $httpOnly.Detail.Contains('http://blocked.example/'))

    $upgradeSameReq = & $run $blank @(
        (& $newPerfEvent 'Network.requestWillBeSent' @{ requestId = '150.1'; loaderId = '150.1'; frameId = 'MAIN_FRAME'; type = 'Document'; request = @{ url = 'http://blocked.example/' } }),
        (& $newPerfEvent 'Network.requestWillBeSent' @{ requestId = '150.1'; loaderId = '150.1'; frameId = 'MAIN_FRAME'; type = 'Document'; request = @{ url = 'https://blocked.example/' } }),
        (& $newPerfEvent 'Network.loadingFailed' @{ requestId = '150.1'; type = 'Document'; errorText = 'net::ERR_NAME_NOT_RESOLVED'; canceled = $false })
    )
    Assert-Ok 'self-test, same requestId upgrading http:// to https:// is told apart from a direct https:// request and fails' ((-not $upgradeSameReq.Ok) -and $upgradeSameReq.PageCalls -eq 1 -and $upgradeSameReq.Detail.StartsWith("page: $blank | network: no main-document Network.loadingFailed for https://blocked.example/", [StringComparison]::Ordinal) -and $upgradeSameReq.Detail.Contains('http://blocked.example/ -> https://blocked.example/ -> net::ERR_NAME_NOT_RESOLVED'))

    $upgradeTwoEventsWithRedirect = & $run $blank @(
        (& $newPerfEvent 'Network.requestWillBeSent' @{ requestId = '150.2'; loaderId = '150.2'; frameId = 'MAIN_FRAME'; type = 'Document'; request = @{ url = 'http://blocked.example/' } }),
        (& $newPerfEvent 'Network.requestWillBeSent' @{ requestId = '150.2'; loaderId = '150.2'; frameId = 'MAIN_FRAME'; type = 'Document'; request = @{ url = 'https://blocked.example/' }; redirectResponse = @{ url = 'http://blocked.example/'; status = 307 } }),
        (& $newPerfEvent 'Network.loadingFailed' @{ requestId = '150.2'; type = 'Document'; errorText = 'net::ERR_NAME_NOT_RESOLVED'; canceled = $false })
    )
    Assert-Ok 'self-test, same requestId with redirectResponse fails without duplicating http:// in chain' ((-not $upgradeTwoEventsWithRedirect.Ok) -and $upgradeTwoEventsWithRedirect.Detail.Contains('http://blocked.example/ -> https://blocked.example/ -> net::ERR_NAME_NOT_RESOLVED') -and -not $upgradeTwoEventsWithRedirect.Detail.Contains('http://blocked.example/ -> http://blocked.example/'))

    $upgradeSingleEvent = & $run $blank @(
        (& $newPerfEvent 'Network.requestWillBeSent' @{ requestId = '151.1'; loaderId = '151.1'; frameId = 'MAIN_FRAME'; type = 'Document'; request = @{ url = 'https://blocked.example/' }; redirectResponse = @{ url = 'http://blocked.example/'; status = 307 } }),
        (& $newPerfEvent 'Network.loadingFailed' @{ requestId = '151.1'; type = 'Document'; errorText = 'net::ERR_NAME_NOT_RESOLVED'; canceled = $false })
    )
    Assert-Ok 'self-test, single requestWillBeSent with http:// redirectResponse is told apart from a direct https:// request and fails' ((-not $upgradeSingleEvent.Ok) -and $upgradeSingleEvent.PageCalls -eq 1 -and $upgradeSingleEvent.Detail.Contains('http://blocked.example/ -> https://blocked.example/ -> net::ERR_NAME_NOT_RESOLVED'))

    $upgradeBlockedByClient = & $run $blank @(
        (& $newPerfEvent 'Network.requestWillBeSent' @{ requestId = '152.1'; loaderId = '152.1'; frameId = 'MAIN_FRAME'; type = 'Document'; request = @{ url = 'http://blocked.example/' } }),
        (& $newPerfEvent 'Network.requestWillBeSent' @{ requestId = '152.1'; loaderId = '152.1'; frameId = 'MAIN_FRAME'; type = 'Document'; request = @{ url = 'https://blocked.example/' } }),
        (& $newPerfEvent 'Network.loadingFailed' @{ requestId = '152.1'; type = 'Document'; errorText = 'net::ERR_BLOCKED_BY_CLIENT'; canceled = $false })
    )
    Assert-Ok 'self-test, same requestId http:// -> https:// failing with ERR_BLOCKED_BY_CLIENT fails and logs the chain' ((-not $upgradeBlockedByClient.Ok) -and $upgradeBlockedByClient.PageCalls -eq 1 -and $upgradeBlockedByClient.Detail.Contains('http://blocked.example/ -> https://blocked.example/ -> net::ERR_BLOCKED_BY_CLIENT'))

    $noEntry = & $run $blank @()
    Assert-Ok 'self-test, blank error page with no Network.loadingFailed entry fails and prints both answers' ((-not $noEntry.Ok) -and $noEntry.PageCalls -eq 1 -and $noEntry.Detail.StartsWith("page: $blank | network: no main-document Network.loadingFailed", [StringComparison]::Ordinal))

    $otherAddr = & $run $blank (& $newDocFail 'https://other.example/' 'net::ERR_NAME_NOT_RESOLVED')
    Assert-Ok 'self-test, blank error page with Network.loadingFailed for another address fails' ((-not $otherAddr.Ok) -and $otherAddr.PageCalls -eq 1 -and $otherAddr.Detail.StartsWith("page: $blank | network: no main-document Network.loadingFailed", [StringComparison]::Ordinal) -and $otherAddr.Detail.Contains('other.example'))

    $subFrame = & $run $blank (& $newDocFail 'https://blocked.example/' 'net::ERR_NAME_NOT_RESOLVED' '200.1' 'Document' 'CHILD_FRAME' '200.1')
    Assert-Ok 'self-test, blank error page with subframe Network.loadingFailed fails' ((-not $subFrame.Ok) -and $subFrame.PageCalls -eq 1)

    $subRes = & $run $blank (& $newDocFail 'https://blocked.example/' 'net::ERR_NAME_NOT_RESOLVED' '300.1' 'Image' 'MAIN_FRAME' '100.1')
    Assert-Ok 'self-test, blank error page with non-Document Network.loadingFailed fails' ((-not $subRes.Ok) -and $subRes.PageCalls -eq 1)

    $otherErr = & $run $blank (& $newDocFail 'https://blocked.example/' 'net::ERR_CONNECTION_REFUSED')
    Assert-Ok 'self-test, blank error page with another Network.loadingFailed error fails and prints both answers' ((-not $otherErr.Ok) -and $otherErr.PageCalls -eq 1 -and $otherErr.Detail -eq "page: $blank | network: Network.loadingFailed(https://blocked.example/) = net::ERR_CONNECTION_REFUSED")

    $canceledErr = & $run $blank (& $newDocFail 'https://blocked.example/' 'net::ERR_NAME_NOT_RESOLVED' '400.1' 'Document' 'MAIN_FRAME' '400.1' $true)
    Assert-Ok 'self-test, blank error page with canceled Network.loadingFailed fails' ((-not $canceledErr.Ok) -and $canceledErr.PageCalls -eq 1)

    $wrongCode = & $run 'error page: ERR_CONNECTION_REFUSED' (& $newDocFail 'https://blocked.example/' 'net::ERR_NAME_NOT_RESOLVED')
    Assert-Ok 'self-test, wrong code first fails without consulting performance log' ((-not $wrongCode.Ok) -and $wrongCode.PageCalls -eq 1 -and $wrongCode.LogCalls -eq 1 -and $wrongCode.Detail -eq 'error page: ERR_CONNECTION_REFUSED')

    $nonBlankRes = & $run $nonBlank (& $newDocFail 'https://blocked.example/' 'net::ERR_NAME_NOT_RESOLVED')
    Assert-Ok 'self-test, non-blank no-code page fails without consulting performance log' ((-not $nonBlankRes.Ok) -and $nonBlankRes.PageCalls -eq 1 -and $nonBlankRes.LogCalls -eq 1 -and $nonBlankRes.Detail -eq $nonBlank)

    # End-to-end poll sequences through real Get-Page: blank -> non-blank/unreadable -> blank must fail without consulting performance log or retaining middle text.
    $runPolls = {
        param([object[]]$FirstOpeningPolls)
        $state = @{ UrlCalls = 0; PollIndex = 0; LogCalls = 0 }
        function Invoke-Driver($Browser, [string]$Method, [string]$Path, $Body = $null) {
            if ($Path -like '*/se/log' -or $Path -like '*/log') {
                $state.LogCalls++
                if ($state.LogCalls -eq 1) { return @() }
                return (& $newDocFail 'https://blocked.example/' 'net::ERR_NAME_NOT_RESOLVED')
            }
            if ($Path -like '*/url') { $state.UrlCalls++; return $null }
            if ($Body.script -like '*location.hostname*') { return 'chromewebdata|' }
            $i = [math]::Min($state.PollIndex, $FirstOpeningPolls.Count - 1)
            $state.PollIndex++
            return $FirstOpeningPolls[$i]
        }
        function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
            for ($n = 0; $n -lt $FirstOpeningPolls.Count; $n++) {
                if (& $Condition) { return 0.1 }
            }
            return 0
        }
        $res = Test-BlockedBrowserPage $browser 'blocked.example'
        return [pscustomobject]@{ Ok = $res.Ok; Detail = $res.Detail; Attempts = $res.Attempts; UrlCalls = $state.UrlCalls; LogCalls = $state.LogCalls }
    }
    $blankSnap = [pscustomobject]@{ text = ''; readyState = 'complete'; errorCode = $false; body = $true; innerText = 0; textContent = 0; outerHTML = 39 }
    $r6 = & $runPolls @(
        $blankSnap,
        [pscustomobject]@{ text = 'TRANSIENT_MIDDLE_TEXT'; readyState = 'complete'; errorCode = $false; body = $true; innerText = 21; textContent = 21; outerHTML = 80 },
        $blankSnap
    )
    Assert-Ok 'self-test, blank then text without a code then blank fails without consulting performance log or retaining middle text' ((-not $r6.Ok) -and $r6.UrlCalls -eq 1 -and $r6.LogCalls -eq 1 -and $r6.Detail.EndsWith(' allBlank=false') -and $r6.Detail -notmatch 'TRANSIENT_MIDDLE_TEXT')

    $r7 = & $runPolls @($blankSnap, $null, $blankSnap)
    Assert-Ok 'self-test, blank then unreadable poll then blank fails without consulting performance log' ((-not $r7.Ok) -and $r7.UrlCalls -eq 1 -and $r7.LogCalls -eq 1 -and $r7.Detail.EndsWith(' allBlank=false'))
}
function Test-Page($Browser, [string]$Site) { return (Get-Page $Browser $Site) -eq "$Site|$($titles[$Site])" }

# --- A VPN that the child makes in Windows' own settings. The other end runs on this machine ---
# Only the names go through it, so that this machine keeps its connection to GitHub.
$vpnServer = '10.62.4.53'
$vpnAnswer = '10.62.4.80' # what the VPN's own DNS server says for every site
function Connect-Vpn([string]$Name) {
    Remove-Item "$share\hang-up" -ErrorAction SilentlyContinue
    $process = Start-AsChild "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @('-NoProfile', '-Command',
        "if (-not (Get-VpnConnection -Name osra-test -ErrorAction SilentlyContinue)) { Add-VpnConnection -Name osra-test -ServerAddress vpn.osra.test -TunnelType Sstp -AuthenticationMethod Pap -EncryptionLevel Optional -SplitTunneling -Force }; rasdial osra-test ci ci; while (-not (Test-Path '$share\hang-up')) { Start-Sleep 1 }; rasdial osra-test /disconnect") $Name
    $up = Wait-Until 60 { @(Get-NetIPAddress -IPAddress '10.62.4.2' -ErrorAction SilentlyContinue).Count -gt 0 }
    if ($up -eq 0) { Write-Host "VPN: $(Get-Content "$LogDir\$Name.out.txt", "$LogDir\$Name.err.txt" -Raw)`n$(Get-Content "$LogDir\vpn.out.txt", "$LogDir\vpn.err.txt" -Raw)" }
    return $process
}
function Disconnect-Vpn($Process) {
    New-Item -Force "$share\hang-up" | Out-Null
    if (-not $Process.WaitForExit(60000)) { throw 'The VPN did not hang up' }
}
# Lists that start with this computer. After a stop and after a removal there may be none, on no connection.
function Get-OurLists { return , @((Get-Settings) -split "`n" | Where-Object { $_ -match '^Tcpip6? .*=(127\.0\.0\.1|::1)(,|$)' }) }
function Get-Answer([string]$Name, [string]$Server) {
    return @(Resolve-DnsName $Name -Type A -Server $Server -DnsOnly -ErrorAction SilentlyContinue |
        ForEach-Object { $_.PSObject.Properties['IPAddress'] } | Where-Object { $_ } | ForEach-Object Value) -join ','
}
# Asks from the child's account. "why" is what the program is told, "stopped" is the rule that Windows wrote down for it.
# The program may only see that nobody answers, so the rows go by Windows' own record.
function Get-Stop([string]$Server, [string]$Name) {
    $from = Get-Date
    $why = Get-Why $Server $Name
    $rule = $null
    $null = Wait-Until 10 {
        $script:stop = Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 5152, 5157; StartTime = $from } -ErrorAction SilentlyContinue | ForEach-Object {
            $data = @{}
            foreach ($field in ([xml]$_.ToXml()).Event.EventData.Data) { $data[$field.GetAttribute('Name')] = $field.InnerText }
            $data
        } | Where-Object { $_['DestAddress'] -eq $Server -and $_['DestPort'] -eq '53' -and $_['Application'] -like '*webfilterprobe.exe' } | Select-Object -First 1
        $null -ne $script:stop
    }
    if ($script:stop) {
        $list = "$LogDir\$Name-rules.xml"
        & netsh.exe wfp show filters file=$list | Out-Null
        $rule = ([xml](Get-Content $list -Raw)).SelectNodes('//item[filterId]') | Where-Object { $_.SelectSingleNode('filterId').InnerText -eq $script:stop['FilterRTID'] } | ForEach-Object { $_.SelectSingleNode('displayData/name').InnerText } | Select-Object -First 1
        if (-not $rule) { $rule = "unknown rule $($script:stop['FilterRTID'])" }
        Remove-Item $list
    }
    return "$why; stopped: $(if ($rule) { $rule } else { 'no' })"
}
$ourRule = 'stopped: OSRA: DNS only through the filter'
function Get-Why([string]$Server, [string]$Name) {
    $ask = Start-AsChild "$share\probe\WebFilterProbe.exe" @('why', $Server, $blocked) $Name
    if (-not $ask.WaitForExit(60000)) { throw "$Name did not finish" }
    return ([string](Get-Content "$LogDir\$Name.out.txt" -Raw)).Trim()
}

# The plan's state (#2024) goes along only when it changes: 'paused' or 'running', each with a higher version.
function Write-Rules([string]$Blocked, [string[]]$Plan = @()) {
    New-Item -ItemType Directory -Force -Path (Split-Path $database) | Out-Null
    & $probe $database $enrollment $Blocked $open @Plan
    if ($LASTEXITCODE -ne 0) { throw "The rules were not written ($LASTEXITCODE)" }
}

function Write-Pairing {
    New-Item -ItemType Directory -Force -Path $installDir | Out-Null
    @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = $enrollment } |
        ConvertTo-Json | Set-Content (Join-Path $installDir 'agent.config.json') -Encoding utf8
}

$hostsBefore = [IO.File]::ReadAllBytes($hostsFile)
$connection = $null
$certificate = $null
$vpnCertificate = $null
$ipv6 = $null
$titles = @{}
try {
    # The service must never reach the real server from here.
    Add-Content $hostsFile "`r`n127.0.0.1 api.osratech.com"
    New-Item -ItemType Directory -Force -Path $share | Out-Null
    & icacls.exe $share /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
    New-LocalUser -Name $childName -Password $childPassword | Out-Null
    Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $childName -ErrorAction SilentlyContinue
    $childSid = (Get-LocalUser $childName).SID.Value

    Invoke-NameNotFoundSelfTest
    Invoke-GetPageDiagnosticSelfTest
    Invoke-BlockedBrowserPageSelfTest

    # --- 0. Before OSRA ----------------------------------------------------------------------
    Assert-Ok 'before: both sites resolve' ((Test-Open $open) -and (Test-Open $blocked))
    # Read now, not fixed here: these sites belong to others and change (22 Dec 2026: their heading went).
    foreach ($site in $open, $blocked) { $titles[$site] = [regex]::Match((Invoke-WebRequest "http://$site/" -TimeoutSec 30).Content, '<title>([^<]+)</title>').Groups[1].Value }
    Assert-Ok "before: both sites have a page with a title ($($titles.Values -join ', '))" (@($titles.Values | Where-Object { $_ }).Count -eq 2)
    $direct = "try { (Resolve-DnsName $blocked -Type A -Server $outside -DnsOnly -NoHostsFile -ErrorAction Stop | Where-Object IPAddress | Select-Object -First 1).IPAddress } catch { 'refused' }"
    Assert-Ok 'before: a program can ask an outside DNS server itself' ((Invoke-AsChild $direct 'direct-before') -match '\d+\.\d+\.\d+\.\d+')
    # The value this code writes must be the one Windows documents for "do not use encrypted DNS".
    $admx = Get-Content "$env:SystemRoot\PolicyDefinitions\DnsClient.admx" -Raw
    $doh = @([regex]::Matches($admx, '(?s)<policy .*?</policy>') | ForEach-Object Value | Where-Object { $_ -match 'DoH' }) -join "`n"
    Write-Host "Windows' own definition of the encrypted DNS policy:`n$doh"
    Assert-Ok 'Windows knows the policy value DoHPolicy' ($doh -match 'DoHPolicy')

    # The firewall rule by itself: it lets one program through, and that only in the account that made the rule.
    Copy-Item (Split-Path $probe) "$share\probe" -Recurse
    $own = "$share\probe\WebFilterProbe.exe"
    Write-Host "Port 53 before OSRA: $(@(Get-NetUDPEndpoint -LocalPort 53 -ErrorAction SilentlyContinue | ForEach-Object { "$($_.LocalAddress) $((Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).ProcessName)" }) -join ', ')"
    Assert-PortFree 'before' 'port-before'
    Assert-Ok 'before: Windows has no rule of OSRA for port 53' ((Get-PortRules) -eq 0)
    $rule = Start-Process $own @('rule', '300') -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\rule.out.txt" -RedirectStandardError "$LogDir\rule.err.txt"
    $started.Add($rule)
    Assert-Ok 'the firewall rule alone is in place' ((Wait-Until 30 { [string](Get-Content "$LogDir\rule.out.txt" -Raw) -match 'rule=True' }) -gt 0)
    Assert-Ok 'rule: the same program in the same account reaches a DNS server' ((& $own ask $outside $open) -eq 'answer=True')
    Assert-Ok 'rule: another program does not' ((& $probe ask $outside $open) -eq 'answer=False')
    $ask = Start-AsChild $own @('ask', $outside, $open) 'ask-rule'
    Assert-Ok "rule: the same program in the child's account does not" ($ask.WaitForExit(60000) -and (Get-Content "$LogDir\ask-rule.out.txt" -Raw) -match 'answer=False')
    & taskkill.exe /F /PID $rule.Id | Out-Null
    Assert-Ok 'rule: it ends with the program that made it' ((Wait-Until 10 { (& $probe ask $outside $open) -eq 'answer=True' }) -gt 0)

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
    # A network with a DNS server on IPv6. Nobody answers there; the reason of the failure says who stopped the question.
    New-NetIPAddress -InterfaceIndex $connection -IPAddress 'fd00:624::10' -PrefixLength 64 -SkipAsSource $false | Out-Null
    $ipv6 = 'fd00:624::53'
    Start-Sleep -Seconds 5 # Windows first checks that nobody else has the address
    # Windows' record of what its firewall stops, by number because the names are translated: connections and packets.
    foreach ($record in '{0CCE9226-69AE-11D9-BED3-505054503030}', '{0CCE9225-69AE-11D9-BED3-505054503030}') {
        & auditpol.exe /set /subcategory:$record /failure:enable | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Windows did not start its firewall record' }
    }
    $why = Get-Stop $ipv6 'why6-before'
    Assert-Ok "before, child: Windows lets a question go to a DNS server on IPv6 ($why)" ($why -match 'stopped: no$')
    $why = Get-Stop $outside 'why4-before'
    Assert-Ok "before, child: and to one on IPv4 ($why)" ($why -match 'stopped: no$')

    if ($Windows11) {
        $here = (Get-NetIPAddress -InterfaceIndex $connection -AddressFamily IPv4 | Select-Object -First 1).IPAddress
        Add-Content $hostsFile "`r`n$here vpn.osra.test"
        $vpnCertificate = New-SelfSignedCertificate -DnsName 'vpn.osra.test' -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter (Get-Date).AddDays(1)
        $trusted = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine')
        $trusted.Open('ReadWrite')
        $trusted.Add([Security.Cryptography.X509Certificates.X509Certificate2]::new($vpnCertificate.RawData))
        $trusted.Close()
        New-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\SstpSvc\Parameters' NoCertRevocationCheck -Value 1 -PropertyType DWord -Force | Out-Null
        $started.Add((Start-Process $probe @('vpn', $here, $vpnCertificate.Thumbprint) -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\vpn.out.txt" -RedirectStandardError "$LogDir\vpn.err.txt"))
        $vpn = Connect-Vpn 'vpn-before'
        # Mutant of the test itself: a tunnel that carries nothing. Then the rows with the filter would prove nothing.
        $why = Get-Why $vpnServer 'why-vpn-before'
        Assert-Ok "before, child: the VPN's own DNS server answers ($why)" ($why -eq 'why=Answered')
        Assert-Ok 'before, child: and it opens the site that will be blocked' ((Get-Answer $blocked $vpnServer) -eq $vpnAnswer)
        Disconnect-Vpn $vpn
    }

    # The comparison itself. Mutants: take a changed policy for the same; stop when a policy goes while it is read; take half a list for all of it.
    & {
        $policyPaths = @('HKLM:\SOFTWARE\OSRA-self-test'); $hive = [Microsoft.Win32.Registry]::LocalMachine; $none = Get-Settings
        function Set-Policy([string]$Value) { $key = $hive.CreateSubKey('SOFTWARE\OSRA-self-test'); $key.SetValue('mode', $Value); $key.Dispose() }
        Set-Policy 'one'; $one = Get-Settings; Set-Policy 'two'; $two = Get-Settings; Set-Policy 'one'; $back = Get-Settings
        Assert-Ok 'the check itself: a policy that came, one that changed and one that is as before are told apart' ($one -ne $none -and $two -ne $one -and $two -ne $none -and $back -eq $one)
        # Mutant: look with Get-Item again. What that says is only written down, because it depends on the moment.
        $flicker = [PowerShell]::Create().AddScript({
                $hive = [Microsoft.Win32.Registry]::LocalMachine; $end = [Diagnostics.Stopwatch]::StartNew()
                while ($end.Elapsed.TotalSeconds -lt 4) { $hive.CreateSubKey('SOFTWARE\OSRA-self-test').Dispose(); $hive.DeleteSubKey('SOFTWARE\OSRA-self-test', $false) } })
        $running = $flicker.BeginInvoke(); $there = 0; $missing = 0; $wrong = @(); $before = @{}
        while (-not $running.IsCompleted) {
            try { $key = Open-Policy $policyPaths[0]; if ($key) { $there++; $key.Dispose() } else { $missing++ } } catch { $wrong += $_.Exception.GetBaseException().GetType().Name }
            try { $null = Get-Item -LiteralPath $policyPaths[0] -ErrorAction Stop } catch { $before[$_.Exception.GetBaseException().GetType().Name]++ }
        }
        $null = $flicker.EndInvoke($running); $flicker.Dispose()
        Write-Host "  a policy that comes and goes, as Get-Item sees it: $(@($before.Keys | ForEach-Object { "$_ x$($before[$_])" }) -join ', ')"
        Assert-Ok "the check itself: a policy that comes and goes all the time is there or not, and never an error (there $there, not there $missing, errors: $(@($wrong | Select-Object -Unique) -join ', '))" ($there -gt 0 -and $missing -gt 0 -and $wrong.Count -eq 0)
        Set-Policy 'one'
        $script:reads = 0
        $real = ${function:Open-Policy}
        function Open-Policy([string]$Path) {
            $script:reads++; $key = & $real $Path
            if ($script:reads -eq 1) { $hive.DeleteSubKey('SOFTWARE\OSRA-self-test') }
            return $key
        }
        $gone = Get-Settings
        Assert-Ok "the check itself: a policy that goes while it is read makes it read again ($script:reads times)" ($gone -eq $none -and $script:reads -eq 2)
    }
    $before = Get-Settings
    Write-Host "Settings before:`n$before"

    # --- 1. Install an older version for a paired computer, then update it --------------------
    Write-Rules $blocked
    Write-Pairing
    Invoke-Msi @('/i', $oldMsi, '/qn', '/norestart', '/l*v', "$LogDir\web-old.log")
    $took = Wait-Until 60 { Test-Blocked $blocked }
    Assert-Ok "the filter is on after the install ($took s)" ($took -gt 0)
    # An update as the service does it: with its rules in place before. The blocked name is asked the whole time.
    Start-Hold
    Assert-Ok 'the check itself: the rules for an update are there' ((Get-HoldRules) -eq 8)
    $end = "$LogDir\update-is-over"
    $asker = Start-Process $probe @('answers', $blocked, $end) -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\answers.out.txt"; $started.Add($asker)
    $null = $asker.Handle # so that its exit code can be read later
    Invoke-Msi @('/i', $msi, '/qn', '/norestart', '/l*v', "$LogDir\web-update.log")
    $took = Wait-Until 60 { Test-Blocked $blocked }
    Assert-Ok "the filter is on after an update ($took s)" ($took -gt 0)
    # Mutants: end them with the old version; keep them for ever.
    Assert-Ok 'and the rules for the update are gone' ((Wait-Until 60 { (Get-HoldRules) -eq 0 }) -gt 0)
    Set-Content $end ''
    if (-not $asker.WaitForExit(30000)) { throw 'The program that asks did not end' }
    Assert-Ok 'the blocked site stayed blocked during the update' ($asker.ExitCode -eq 0 -and [string](Get-Content "$LogDir\answers.out.txt" -Raw) -match 'asked=\d{2,}')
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
    Assert-PortKept 'filter on' 'port-on'
    Assert-Ok 'filter on: Windows has one rule for port 53 for IPv4 and one for IPv6' ((Get-PortRules) -eq 2)
    $took = Wait-Until 90 { (Get-ChildProxy) -eq 0 }
    Assert-Ok "the old filter's proxy is gone from the child's account ($took s)" ($took -gt 0)
    Assert-Ok "a proxy that is not OSRA's stays" ((Get-ItemProperty "HKCU:\$internet").ProxyServer -eq 'proxy.school.example:8080')

    # The clean-up of the first filter's certificate reads entries that the child can write.
    $roots = 'Software\Microsoft\SystemCertificates\Root\Certificates'
    $target = 'HKEY_LOCAL_MACHINE\SOFTWARE\OsraLinkTarget'
    [Microsoft.Win32.Registry]::SetValue($target, 'Blob', (New-StoredCertificate), [Microsoft.Win32.RegistryValueKind]::Binary)
    $link = Start-AsChild "$share\probe\WebFilterProbe.exe" @('link', "$roots\AA01", '\Registry\Machine\SOFTWARE\OsraLinkTarget') 'link'
    if (-not $link.WaitForExit(60000)) { throw 'The link was not made in time' }
    Assert-Ok "child: a registry link to a key of the computer is made ($([string](Get-Content "$LogDir\link.out.txt" -Raw)))" ((Get-Content "$LogDir\link.out.txt" -Raw) -match 'link=0\s')
    [Microsoft.Win32.Registry]::SetValue("HKEY_USERS\$childSid\$roots\AA02", 'Blob', (New-StoredCertificate -WithPrivateKey), [Microsoft.Win32.RegistryValueKind]::Binary)
    [Microsoft.Win32.Registry]::SetValue("HKEY_USERS\$childSid\$roots\AA03", 'Blob', (New-StoredCertificate), [Microsoft.Win32.RegistryValueKind]::Binary)
    $took = Wait-Until 90 { $null -eq [Microsoft.Win32.Registry]::GetValue("HKEY_USERS\$childSid\$roots\AA03", 'Blob', $null) }
    Assert-Ok "the old filter's certificate is gone from the child's account ($took s)" ($took -gt 0)
    Assert-Ok 'a file with a private key in the same place is not taken for it' ($null -ne [Microsoft.Win32.Registry]::GetValue("HKEY_USERS\$childSid\$roots\AA02", 'Blob', $null))
    Assert-Ok 'the key behind the link is unchanged' ($null -ne [Microsoft.Win32.Registry]::GetValue($target, 'Blob', $null))

    foreach ($browser in $browsers) {
        $opened = Open-Browser $browser
        Assert-Ok "child: $($browser.Name) opens the allowed site" $opened
        if (-not $opened) { continue } # its other rows would prove nothing
        $blockedResult = Test-BlockedBrowserPage $browser $blocked
        Assert-Ok "child: $($browser.Name) does not open the blocked site, with its own encrypted DNS chosen ($($blockedResult.Detail))" $blockedResult.Ok
    }

    # --- 3. A change is repaired --------------------------------------------------------------
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses $outside
    $took = Wait-Until 40 { Test-Blocked $blocked }
    Assert-Ok "a changed DNS setting is put right ($took s)" ($took -gt 0)

    # --- 3b. Far too many questions from the child's account. They may slow the internet, never the filter -------
    # The network's own server doesn't answer now (192.0.2.1 is reserved for examples), so other questions wait.
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses '192.0.2.1'
    Assert-Ok 'the filter is on with a DNS server that does not answer' ((Wait-Until 40 { Test-Blocked $blocked }) -gt 0)
    $floodStart = Get-Date
    $serviceBefore = (Get-Service4).ProcessId
    $counts = Invoke-Flood 'tcp'
    Assert-Ok 'child: 300 busy connections do not open the blocked site' ($counts.opened -ge 300 -and $counts.leaks -eq 0 -and $counts.wrong -eq 0 -and $counts.held -ge 0.9 * $counts.checks -and $counts.checks -ge 20)
    $counts = Invoke-Flood 'slow'
    Assert-Ok 'child: hundreds of waiting questions do not open the blocked site' ($counts.leaks -eq 0 -and $counts.wrong -eq 0 -and $counts.held -ge 0.9 * $counts.checks -and $counts.checks -ge 20)
    Assert-Ok 'and there were more of them than the filter holds' ($counts.sent -gt 5000 -and $counts.answered -lt 0.7 * $counts.sent)
    $counts = Invoke-Flood 'fast'
    Assert-Ok 'child: questions without a pause do not open the blocked site' ($counts.sent -gt 100000 -and $counts.leaks -eq 0 -and $counts.wrong -eq 0 -and $counts.checks -ge 20)
    $counts = Invoke-Flood 'names'
    Assert-Ok 'child: names far longer than DNS allows do not open the blocked site' ($counts.sent -gt 10000 -and $counts.leaks -eq 0 -and $counts.wrong -eq 0 -and $counts.checks -ge 20)
    $counts = Invoke-Flood 'busy'
    Assert-Ok 'child: a program that takes the whole processor does not open the blocked site' ($counts.leaks -eq 0 -and $counts.wrong -eq 0 -and $counts.checks -ge 10)
    Assert-Ok 'the filter answers at once afterwards' ((Wait-Until 10 { Test-Blocked $blocked }) -gt 0)
    Assert-Ok 'the service kept running' ((Get-Service4).ProcessId -eq $serviceBefore)
    $gaveUp = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $floodStart } -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'The web filter cannot run' })
    Assert-Ok 'the filter never gave up meanwhile' ($gaveUp.Count -eq 0)
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses $outside
    Assert-Ok 'both sites are as before the flood' ((Wait-Until 40 { (Test-Blocked $blocked) -and (Test-Open $open) }) -gt 0)

    # --- 3c. The network gets a DNS server on IPv6 ------------------------------------------------------------------
    # Mutants: look at IPv4 lists only; close port 53 for IPv4 only; keep no note of the earlier IPv6 list.
    function Get-Dns6 { return (Get-DnsClientServerAddress -InterfaceIndex $connection -AddressFamily IPv6).ServerAddresses -join ',' }
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses $ipv6
    $took = Wait-Until 40 { (Get-Dns6) -like "::1,$ipv6,*" }
    Assert-Ok "IPv6: Windows asks the filter first, then the network's server ($took s; $(Get-Dns6))" ($took -gt 0)
    $answer = Get-Answer $blocked '::1'
    Assert-Ok "IPv6: the filter answers there too ($answer)" ($answer -eq '0.0.0.0')
    $why = Get-Stop $outside 'why4-on'
    Assert-Ok "IPv4, child: our rule stops a question to an outside server ($why)" ($why.EndsWith($ourRule))
    $why = Get-Stop $ipv6 'why6-on'
    Assert-Ok "IPv6, child: our rule stops a question to that server ($why)" ($why.EndsWith($ourRule))
    Assert-Ok 'IPv6: the blocked site is closed and the allowed one opens' ((Test-Blocked $blocked) -and (Test-Open $open))

    # --- 3d. The child connects a VPN from Windows' own settings ------------------------------------------------------
    # Mutants: take over only the connections that were there at the start; leave the VPN's DNS server open to every program.
    if ($Windows11) {
        $vpn = Connect-Vpn 'vpn-on'
        Assert-Ok 'VPN: it is connected' (@(Get-NetIPAddress -IPAddress '10.62.4.2' -ErrorAction SilentlyContinue).Count -gt 0)
        $why = Get-Stop $vpnServer 'why-vpn-on'
        Assert-Ok "VPN, child: our rule stops a question to the VPN's own DNS server ($why)" ($why.EndsWith($ourRule))
        $took = Wait-Until 40 { (Test-Blocked $blocked) -and (Test-Open $open) }
        Assert-Ok "VPN: the blocked site stays closed and the allowed one opens ($took s)" ($took -gt 0)
        foreach ($browser in $browsers) {
            if (-not $browser.ContainsKey('Opened')) { continue }
            $blockedResult = Test-BlockedBrowserPage $browser $blocked
            Assert-Ok "VPN, child: $($browser.Name) does not open the blocked site ($($blockedResult.Detail))" $blockedResult.Ok
        }
        Disconnect-Vpn $vpn
        Assert-Ok 'VPN disconnected: the filter is on and the allowed site opens' ((Wait-Until 40 { (Test-Blocked $blocked) -and (Test-Open $open) }) -gt 0)
    }

    # --- 3e. The time of an update: first with the service, as before it is replaced, then without one ----------------
    # Mutants: keep the service's own questions away too; stop IPv4 or IPv6 only; end those rules before the new filter answers.
    Start-Hold
    Clear-DnsClientCache
    Assert-Ok "update, service still there: the allowed site opens and the blocked one doesn't" ((Test-Open $open) -and (Test-Blocked $blocked) -and (Get-HoldRules) -eq 8)
    Stop-Service $serviceName
    Clear-DnsClientCache
    Assert-Ok 'update, no service: no name is answered' (-not (Test-Open $open) -and -not (Test-Open $blocked))
    $why = Get-Stop $outside 'why4-update'
    Assert-Ok "update, no service, IPv4, child: our rule stops a question to an outside server ($why)" ($why.EndsWith($ourRule))
    $why = Get-Stop $ipv6 'why6-update'
    Assert-Ok "update, no service, IPv6, child: our rule stops a question to an outside server ($why)" ($why.EndsWith($ourRule))
    foreach ($browser in $browsers) {
        if (-not $browser.ContainsKey('Opened')) { continue } # already a failed row
        $page = Get-Page $browser $blocked 'https'
        Assert-Ok "update, no service, child: $($browser.Name) does not open the blocked site ($page)" ($page -match 'ERR_NAME_NOT_RESOLVED|ERR_INTERNET_DISCONNECTED|dnsNotFound|"error": "timeout"')
    }
    Start-Service $serviceName
    $took = Wait-Until 60 { (Get-HoldRules) -eq 0 }
    Assert-Ok "update, the service is back: its own filter took over ($took s)" ($took -gt 0 -and (Test-Blocked $blocked) -and (Test-Open $open))

    # --- 4. The parent allows the site; the service stops and starts ----------------------------
    # Looked at in the moment in which Windows calls the service stopped. Mutant: let its process end while the web filter is
    # still putting the DNS lists back. Whether a stop is caught in the middle is luck, so ten, and unit tests for the order.
    $early = @()
    foreach ($round in 1..10) {
        Stop-Service $serviceName
        $left = @((Get-Item 'HKLM:\SOFTWARE\OSRA\WebFilter\Dns' -ErrorAction SilentlyContinue).Property | Where-Object { $_ })
        $ours = @((Get-Settings) -split "`n" | Where-Object { $_ -match '=(127\.0\.0\.1|::1)[, ]' })
        if ($left.Count -gt 0 -or $ours.Count -gt 0) { $early += "round ${round}: $($left.Count) still to put back; $($ours -join '; ')" }
        Start-Service $serviceName
        if ((Wait-Until 60 { Test-Blocked $blocked }) -le 0) { $early += "round ${round}: the filter did not come back" }
    }
    Assert-Ok "ten stops: the service has stopped only when every DNS list is back ($($early -join ' | '))" ($early.Count -eq 0)
    Stop-Service $serviceName
    # Mutant: keep silent about a list that Windows doesn't take back.
    $first = Get-Dns6; $took = Wait-Until 10 { (Get-Dns6) -eq $ipv6 }
    $guid = (Get-NetAdapter -InterfaceIndex $connection).InterfaceGuid
    $written = [string](Get-Item "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters\Interfaces\$guid").GetValue('NameServer')
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddMinutes(-1) } -ErrorAction SilentlyContinue |
        Where-Object { $_.Message -match 'did not put the DNS list back|brought our DNS list back|DNS could not be' } | ForEach-Object { Write-Host "  $($_.Message)" }
    Assert-Ok "IPv6: the network's own DNS list is back once the service stops ($took s; at first $first; now $(Get-Dns6); written down: $written)" ($took -gt 0)
    # The same ten times: once, after a VPN had gone, Windows brought our list back. Mutant: look only right after writing.
    if ($Windows11) {
        $from = Get-Date; $wrong = @(); $rounds = 0; $early = @(); $stops = @()
        foreach ($round in 1..10) {
            Start-Service $serviceName
            $on = Wait-Until 60 { (Get-Dns6) -like "::1,$ipv6,*" -and (Test-Blocked $blocked) }
            $vpn = Connect-Vpn "vpn-round-$round"
            $up = @(Get-NetIPAddress -IPAddress '10.62.4.2' -ErrorAction SilentlyContinue).Count -gt 0
            Disconnect-Vpn $vpn
            $clock = [Diagnostics.Stopwatch]::StartNew()
            Stop-Service $serviceName
            $stops += [int]$clock.ElapsedMilliseconds
            $left = @((Get-Item 'HKLM:\SOFTWARE\OSRA\WebFilter\Dns' -ErrorAction SilentlyContinue).Property | Where-Object { $_ })
            if ($left.Count -gt 0 -or $stops[-1] -lt 1000) { $early += "round ${round}: $($stops[-1]) ms, $($left.Count) lists still to put back" }
            if ($on -gt 0 -and $up) { $rounds++ }
            Start-Sleep 5
            $v4 = (Get-DnsClientServerAddress -InterfaceIndex $connection -AddressFamily IPv4).ServerAddresses -join ','
            if ((Get-Dns6) -ne $ipv6 -or $v4 -ne $outside -or (Get-OurLists).Count -gt 0) { $wrong += "round ${round}: $v4; $(Get-Dns6); $((Get-OurLists) -join '; ')" }
        }
        $again = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $from } -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'brought our DNS list back' })
        Write-Host "  Windows brought our list back in $($again.Count) cases"; $again | ForEach-Object { Write-Host "  $($_.Message)" }
        Assert-Ok "the check itself: VPN on, VPN off, stop, ten times ($rounds)" ($rounds -eq 10)
        # The service looks for a second whether its lists stay away. Mutant: let the process end before that.
        Assert-Ok "the service has stopped only when the web filter has finished ($($stops -join ', ') ms; $($early -join ' | '))" ($early.Count -eq 0)
        Assert-Ok "VPN off, then stop: the computer's own DNS lists are back each time, IPv4 and IPv6 ($($wrong -join ' | '))" ($wrong.Count -eq 0)
    }
    & netsh.exe interface ipv6 set dnsservers name=$connection source=dhcp | Out-Null
    Assert-Ok 'plan running, service stopped: both sites resolve' ((Test-Open $open) -and (Test-Open $blocked))
    # What somebody chose after the filter started is theirs, so that is what comes back. Then the first list again.
    Assert-Ok 'stopped: the DNS list from the row above is in place' ((Get-DnsClientServerAddress -InterfaceIndex $connection -AddressFamily IPv4).ServerAddresses -join ',' -eq $outside)
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses '9.9.9.9', '1.1.1.1'
    Assert-Ok 'stopped: a program can ask an outside DNS server again' ((Invoke-AsChild $direct 'direct-stopped') -match '\d+\.\d+\.\d+\.\d+')
    Assert-Ok 'stopped: browsers still use the computer''s DNS' ((Get-ItemProperty $chromePolicy).DnsOverHttpsMode -eq 'off')
    Assert-PortKept 'stopped' 'port-stopped'
    Write-Rules 'blocked.example'
    Start-Service $serviceName
    Assert-Ok 'the filter is on again' ((Wait-Until 60 { Test-Blocked 'blocked.example' }) -gt 0)
    foreach ($browser in $browsers) {
        if (-not $browser.ContainsKey('Opened')) { continue } # already a failed row
        $took = Wait-Until 40 { Test-Page $browser $blocked }
        Assert-Ok "child: $($browser.Name) opens the same site once the parent allows it ($took s)" ($took -gt 0)
        Close-Browser $browser
    }

    # --- 4b. A program that may take port 53, such as another DNS server, was there first ------------------------
    Stop-Service $serviceName
    $holdStart = Get-Date
    $holder = Start-Process $probe @('listen', '127.0.0.1', '300') -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\holder.out.txt" -RedirectStandardError "$LogDir\holder.err.txt"
    $started.Add($holder)
    Assert-Ok "port taken: an administrator's program holds it" ((Wait-Until 30 { [string](Get-Content "$LogDir\holder.out.txt" -Raw) -match 'udp=taken tcp=taken' }) -gt 0)
    Start-Service $serviceName
    $took = Wait-Until 30 { @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $holdStart } -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'Port 53 is already in use by: .*WebFilterProbe' }).Count -gt 0 }
    Assert-Ok "port taken: the service's log names that program ($took s)" ($took -gt 0)
    Assert-Ok 'port taken: both sites resolve' ((Test-Open $open) -and (Test-Open $blocked))
    & taskkill.exe /F /PID $holder.Id | Out-Null
    $took = Wait-Until 90 { Test-Blocked 'blocked.example' }
    Assert-Ok "port free again: the filter comes on by itself ($took s)" ($took -gt 0)

    # --- 5. A crash. Nothing of OSRA runs, and Windows is not told anything ----------------------
    Stop-Service $serviceName
    Write-Rules $blocked
    Start-Service $serviceName
    Assert-Ok 'the site is blocked again' ((Wait-Until 60 { Test-Blocked $blocked }) -gt 0)
    # As many made-up certificate entries as a child could write; the filter must not wait for the clean-up.
    $many = [Microsoft.Win32.Registry]::Users.CreateSubKey("$childSid\$roots")
    foreach ($i in 1..20000) { $entry = $many.CreateSubKey("B$i"); $entry.SetValue('Blob', [byte[]](32, 0, 0, 0)); $entry.Dispose() }
    Assert-Ok '20,000 made-up certificate entries are in place' ($many.SubKeyCount -ge 20000)
    $many.Dispose()
    & taskkill.exe /F /PID (Get-Service4).ProcessId | Out-Null
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $opened = Test-Open $open
    $firstAnswer = [math]::Round($watch.Elapsed.TotalSeconds, 1)
    Assert-Ok "plan running, process killed: the first name resolves at once ($firstAnswer s)" ($opened -and $firstAnswer -lt 5)
    Assert-Ok 'and OSRA was not running yet' ((Get-Service4).State -ne 'Running')
    Assert-PortKept 'after a crash' 'port-crash'
    $took = Wait-Until 60 { Test-Blocked $blocked }
    Assert-Ok "Windows starts OSRA again and the filter is back, before any clean-up ($took s)" ($took -gt 0 -and $took -lt 40)

    # --- 5b. The family's plan is paused (#2024): nothing is filtered, and a stop or a crash changes nothing --------
    # The rules stay in the store on purpose, so that only the pause can open the blocked site.
    function Test-Unfiltered { return (Test-Open $open) -and (Test-Open $blocked) }
    Stop-Service $serviceName
    Write-Rules $blocked @('paused', '1')
    Start-Service $serviceName
    # The browser settings outlast a stop, so this also shows that the service has read the pause.
    $took = Wait-Until 60 { (Get-Settings) -eq $before }
    Assert-Ok "plan paused: every DNS and browser setting is as before OSRA ($took s)" ($took -gt 0)
    Assert-Ok 'plan paused: both sites resolve while OSRA runs' ((Test-Unfiltered) -and (Get-Service4).State -eq 'Running')
    Assert-Ok 'plan paused: Google is not sent to SafeSearch' (@(Resolve-DnsName www.google.com -Type A -DnsOnly | ForEach-Object { $_.PSObject.Properties['NameHost'] } | Where-Object { $_ } | ForEach-Object Value) -notcontains 'forcesafesearch.google.com')
    Assert-Ok 'plan paused, child: a program can ask an outside DNS server itself' ((Invoke-AsChild $direct 'direct-paused') -match '\d+\.\d+\.\d+\.\d+')
    Assert-PortFree 'plan paused' 'port-paused'
    Assert-Ok 'plan paused: the rule for port 53 is gone' ((Get-PortRules) -eq 0)
    Stop-Service $serviceName
    Assert-Ok 'plan paused, service stopped: both sites resolve' (Test-Unfiltered)
    Start-Service $serviceName
    Start-Sleep -Seconds 15 # longer than one check of the filter
    Assert-Ok 'plan paused, service started again: both sites still resolve' ((Test-Unfiltered) -and (Get-Service4).State -eq 'Running')
    $killed = (Get-Service4).ProcessId
    & taskkill.exe /F /PID $killed | Out-Null
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $opened = Test-Unfiltered
    $firstAnswer = [math]::Round($watch.Elapsed.TotalSeconds, 1)
    Assert-Ok "plan paused, process killed: both sites resolve at once ($firstAnswer s)" ($opened -and $firstAnswer -lt 5)
    Assert-Ok 'and OSRA was not running yet' ((Get-Service4).State -ne 'Running')
    # The second crash of the day: Windows waits a minute.
    $took = Wait-Until 150 { $now = Get-Service4; $now.State -eq 'Running' -and $now.ProcessId -ne $killed }
    Assert-Ok "Windows starts OSRA again ($took s)" ($took -gt 0)
    Start-Sleep -Seconds 15
    Assert-Ok 'plan paused, after the crash: both sites resolve and every setting is as before' ((Test-Unfiltered) -and (Get-Settings) -eq $before)
    Stop-Service $serviceName
    Write-Rules $blocked @('running', '2')
    Start-Service $serviceName
    $took = Wait-Until 60 { Test-Blocked $blocked }
    Assert-Ok "the plan runs again and so does the filter ($took s)" ($took -gt 0)

    # --- 5c. Windows' own connection sharing, where this machine has a second connection for it ----------------
    # It has a DNS service of its own. When Windows refuses here, it stays a hand check.
    $sharing = @()
    try {
        $manager = New-Object -ComObject HNetCfg.HNetShare
        $outer = (Get-NetAdapter -InterfaceIndex $connection).InterfaceGuid
        $inner = Get-NetAdapter -IncludeHidden | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceGuid -ne $outer -and $_.Name -like 'vEthernet*' } | Select-Object -First 1
        if (-not $inner) { throw 'no second connection' }
        foreach ($entry in @(@($outer, 0), @($inner.InterfaceGuid, 1))) {
            $found = @($manager.EnumEveryConnection) | Where-Object { $manager.NetConnectionProps.Invoke($_).Guid -eq $entry[0] } | Select-Object -First 1
            if (-not $found) { throw 'Windows does not list the connection' }
            $configuration = $manager.INetSharingConfigurationForINetConnection.Invoke($found)
            $configuration.EnableSharing($entry[1])
            $sharing += $configuration
        }
        Start-Sleep -Seconds 15
        Write-Host "Port 53 with sharing on: $(@(Get-NetUDPEndpoint -LocalPort 53 | ForEach-Object { "$($_.LocalAddress) $((Get-Process -Id $_.OwningProcess).ProcessName)" }) -join ', ')"
        Assert-Ok 'connection sharing: the filter stays on' (Test-Blocked $blocked)
        Restart-Service $serviceName
        Assert-Ok 'connection sharing: the filter also starts with it on' ((Wait-Until 90 { Test-Blocked $blocked }) -gt 0)
    } catch {
        Write-Host "NOT TESTED: connection sharing ($($_.Exception.Message))"
    } finally {
        foreach ($configuration in $sharing) { $configuration.DisableSharing() }
    }

    # --- 5d. Ten crashes, and then the service stays dead. Only the rule for port 53 is left -----------------------
    $back = 0
    foreach ($i in 1..10) {
        if ($i -eq 10) { [void](Test-Blocked $blocked) } # so that Windows has just remembered the answer "blocked"
        & taskkill.exe /F /PID (Get-Service4).ProcessId | Out-Null
        if ((Wait-Until 20 { (Get-Service4).State -eq 'Stopped' }) -eq 0) { throw "Windows did not notice crash $i" }
        if ($i -eq 10) { $dead = [Diagnostics.Stopwatch]::StartNew(); break }
        Start-Service $serviceName
        if ((Wait-Until 60 { Test-Blocked $blocked }) -gt 0) { $back++ }
    }
    # Windows remembers the filter's answers as long as they say, 5 seconds for a blocked site, and nobody is there to clear
    # that memory. So it is not cleared here either: the row measures how long a family would wait.
    Write-Host "What Windows remembers: $(@(Get-DnsClientCache -ErrorAction SilentlyContinue | Where-Object { $_.Entry -eq $blocked } | ForEach-Object { "$($_.Entry) '$($_.Data)' for $($_.TimeToLive) s" }) -join ', ')"
    function Test-ChildPage([string]$Site) {
        $page = Invoke-AsChild "try { (Invoke-WebRequest 'http://$Site/' -UseBasicParsing -TimeoutSec 30).Content } catch { `$_.Exception.Message }" "page-$Site"
        if ($page.Contains("<title>$($titles[$Site])</title>")) { return $true }
        Write-Host "  $Site after $([math]::Round($dead.Elapsed.TotalSeconds, 1)) s: $($page.Substring(0, [math]::Min(200, $page.Length)).Trim())"
        return $false
    }
    Assert-Ok "OSRA dead, child: $open resolves and opens at once" (Test-ChildPage $open)
    $took = Wait-Until 30 { Test-ChildPage $blocked }
    $after = [math]::Round($dead.Elapsed.TotalSeconds, 1)
    Assert-Ok "OSRA dead, child: $blocked, blocked until the crash, opens within 10 s ($after s)" ($took -gt 0 -and $after -le 10)
    Assert-Ok "ten crashes: the filter came back after each start ($back of 9)" ($back -eq 9)
    Assert-Ok 'ten crashes: still one rule for IPv4 and one for IPv6' ((Get-PortRules) -eq 2)
    Assert-PortKept 'OSRA dead' 'port-dead'
    Assert-Ok 'and OSRA was dead all that time' ((Get-Service4).State -eq 'Stopped')

    # --- 6. Removal while the service is dead -----------------------------------------------------
    # As after an update whose service never came. Mutant: leave the rules there, and with them a computer without internet.
    Start-Hold
    Clear-DnsClientCache
    Assert-Ok 'the check itself: with the rules for an update and no service, no name is answered' (-not (Test-Open $open) -and -not (Test-Open $blocked))
    Invoke-Msi @('/x', $msi, '/qn', '/norestart', '/l*v', "$LogDir\web-uninstall.log")
    Assert-Ok 'removed: the service is gone' ($null -eq (Get-Service4))
    Assert-Ok 'removed: both sites resolve' ((Test-Open $open) -and (Test-Open $blocked))
    Assert-Ok 'removed: a program can ask an outside DNS server again' ((Invoke-AsChild $direct 'direct-removed') -match '\d+\.\d+\.\d+\.\d+')
    Assert-PortFree 'removed' 'port-removed'
    Assert-Ok 'removed after a crash: the rule for port 53 is gone' ((Get-PortRules) -eq 0)
    Assert-Ok 'removed after a crash: the rules for an update are gone' ((Get-HoldRules) -eq 0)
    $after = Get-Settings
    Assert-Ok 'removed: every DNS and browser setting is as it was' ($after -eq $before)
    if ($after -ne $before) { Write-Host "Settings after:`n$after" }
    Assert-Ok 'removed: nothing of the filter stays in the registry' (-not (Test-Path 'HKLM:\SOFTWARE\OSRA\WebFilter'))

    # --- 7. A new installation while a program of the child has the port. OSRA's server cannot be reached at first ---
    $holder = Start-AsChild "$share\probe\WebFilterProbe.exe" @('listen', '127.0.0.1', '900') 'holder-child'
    Assert-Ok 'first installation: a program of the child has port 53' ((Wait-Until 30 { [string](Get-Content "$LogDir\holder-child.out.txt" -Raw) -match 'udp=taken tcp=taken' }) -gt 0)
    $holdStart = Get-Date
    Write-Rules $blocked
    Write-Pairing
    Invoke-Msi @('/i', $msi, '/qn', '/norestart', '/l*v', "$LogDir\web-second.log")
    $took = Wait-Until 60 { @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $holdStart } -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'Port 53 is already in use by: .*WebFilterProbe' }).Count -gt 0 }
    Assert-Ok "first installation, port taken: the service's log names the program ($took s)" ($took -gt 0)
    Assert-Ok 'first installation, port taken: both sites resolve' ((Test-Open $open) -and (Test-Open $blocked))
    # From here on this runner answers for OSRA's server, with a certificate that only this runner trusts.
    $certificate = New-SelfSignedCertificate -DnsName 'api.osratech.com' -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter (Get-Date).AddDays(1)
    $trusted = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine')
    $trusted.Open('ReadWrite')
    $trusted.Add([Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate.RawData))
    $trusted.Close()
    $api = Start-Process $probe @('api', $certificate.Thumbprint) -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\api.out.txt" -RedirectStandardError "$LogDir\api.err.txt"
    $started.Add($api)
    $took = Wait-Until 150 { [string](Get-Content "$LogDir\api.out.txt" -Raw) -match 'alert=.*"proxy_failed"' }
    Assert-Ok "first installation, port taken: the parent is told that the filter is off, once the server can be reached ($took s)" ($took -gt 0)
    Write-Host "What OSRA's server got:`n$(Get-Content "$LogDir\api.out.txt" -Raw)"
    & taskkill.exe /F /PID $holder.Id | Out-Null
    $took = Wait-Until 90 { Test-Blocked $blocked }
    Assert-Ok "first installation, port free: the filter comes on by itself ($took s)" ($took -gt 0)
    Assert-PortKept 'first installation, port free' 'port-second'

    # --- 7b. The service that comes after an update can't run its filter ------------------------------------------------
    # Mutants: leave the computer without internet; open it and say nothing.
    Stop-Service $serviceName
    Start-Hold
    $told = [regex]::Matches([string](Get-Content "$LogDir\api.out.txt" -Raw), 'alert=.*"proxy_failed"').Count
    $holder = Start-Process $probe @('listen', '127.0.0.1', '600') -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\holder-update.out.txt"
    $started.Add($holder)
    Assert-Ok 'update, no filter: a program of an administrator has port 53' ((Wait-Until 30 { [string](Get-Content "$LogDir\holder-update.out.txt" -Raw) -match 'udp=taken tcp=taken' }) -gt 0)
    Start-Service $serviceName
    $took = Wait-Until 150 { (Get-HoldRules) -eq 0 }
    Assert-Ok "update, no filter: after the second try the computer has its internet back ($took s)" ($took -gt 0 -and (Test-Open $open) -and (Test-Open $blocked))
    $took = Wait-Until 150 { [regex]::Matches([string](Get-Content "$LogDir\api.out.txt" -Raw), 'alert=.*"proxy_failed"').Count -gt $told }
    Assert-Ok "update, no filter: the parent is told that the filter is off ($took s)" ($took -gt 0)
    & taskkill.exe /F /PID $holder.Id | Out-Null
    Assert-Ok 'update, port free again: the filter comes on by itself' ((Wait-Until 90 { Test-Blocked $blocked }) -gt 0)

    # --- 7c. The new version crashes at each start, before it can try its filter a second time -------------------------
    # Mutants: count only in the process, or only from the second failure on. The second failure comes after a minute.
    # Only the first start is by hand. Windows makes the others, 15 s and 60 s after a crash, as on a family's computer. A start
    # by hand between them crosses with Windows' own one, and what looks like the second start is already the third.
    function Get-UpdateStarts { $key = Get-Item 'HKLM:\SOFTWARE\OSRA\WebFilter' -ErrorAction SilentlyContinue; if ($key) { return $key.GetValue('UpdateStarts') } }
    Stop-Service $serviceName
    Start-Hold
    function Get-Told { return [regex]::Matches([string](Get-Content "$LogDir\api.out.txt" -Raw), 'alert=.*"proxy_failed"').Count }
    $toldBefore = Get-Told
    $holder = Start-Process $probe @('listen', '127.0.0.1', '600') -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\holder-crash.out.txt"
    $started.Add($holder)
    Assert-Ok 'update, crashes: a program of an administrator has port 53' ((Wait-Until 30 { [string](Get-Content "$LogDir\holder-crash.out.txt" -Raw) -match 'udp=taken tcp=taken' }) -gt 0)
    $crashes = Get-Date
    Start-Service $serviceName
    foreach ($crash in 1, 2) {
        $took = Wait-Until 60 { (Get-UpdateStarts) -ge $crash -and (Get-Service4).State -eq 'Running' }
        $counted = Get-UpdateStarts
        Assert-Ok "the check itself, update, crash ${crash}: the start is counted ($counted, after $took s)" ($took -gt 0 -and $counted -eq $crash)
        & taskkill.exe /F /PID (Get-Service4).ProcessId | Out-Null
        if ((Wait-Until 20 { (Get-Service4).State -eq 'Stopped' }) -eq 0) { throw "Windows did not notice crash $crash after the update" }
        Clear-DnsClientCache
        Assert-Ok "the check itself, update, crash ${crash}: the rules are still there and no name is answered" ((Get-HoldRules) -eq 8 -and -not (Test-Open $open))
    }
    # Only now: a start that was ended may have told the parent too, and then the row below says nothing about the third one.
    $told = Get-Told
    $took = Wait-Until 120 { (Get-HoldRules) -eq 0 }
    $counted = Get-UpdateStarts
    Assert-Ok "update, crashes: the third start gives the computer its internet back ($took s)" ($took -gt 0 -and (Test-Open $open) -and (Test-Open $blocked))
    Assert-Ok "the check itself, update, crashes: that was Windows' own start, and the third ($counted)" ($counted -eq 3 -and (Wait-Until 20 { (Get-Service4).State -eq 'Running' }) -gt 0)
    Write-Host "What Windows wrote about the crashes:"
    Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = 7031, 7034; StartTime = $crashes } -ErrorAction SilentlyContinue |
        Sort-Object TimeCreated | ForEach-Object { Write-Host "  $($_.TimeCreated.ToString('HH:mm:ss')) $($_.Message)" }
    $took = Wait-Until 150 { (Get-Told) -gt $told }
    Assert-Ok "update, crashes: the parent is told that the filter is off ($took s)" ($took -gt 0)
    # No contents, only how many and what went wrong: did the service not send, or did the server's stand-in not take it?
    Write-Host "Told: $toldBefore before the starts, $told after two crashes, $(Get-Told) now. The server's stand-in runs: $(-not $api.HasExited)"
    Get-Content "$LogDir\api.out.txt" | Where-Object { $_ -like 'failed*' } | Group-Object | ForEach-Object { Write-Host "  it wrote $($_.Count) times: $($_.Name)" }
    Get-Content "$LogDir\api.out.txt" | Where-Object { $_ -like 'taken at*' } | Select-Object -Last 1 | ForEach-Object { Write-Host "  the last one: $_" }
    Get-Content "$LogDir\api.err.txt" | Select-Object -First 1 | ForEach-Object { Write-Host "  its error: $_" }
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $crashes } -ErrorAction SilentlyContinue |
        Where-Object { $_.Message -match 'After an update the web filter did not come on|The web filter cannot run|notice to the parent' } | Sort-Object TimeCreated |
        ForEach-Object { Write-Host "  $($_.TimeCreated.ToString('HH:mm:ss')) service: $([regex]::Match($_.Message, '(After an update|The web filter cannot run|(A|The) notice to the parent)[^.;:\r\n]*').Value)" }
    & taskkill.exe /F /PID $holder.Id | Out-Null
    Assert-Ok 'update, crashes, port free again: the filter comes on by itself, and nothing is counted any more' ((Wait-Until 150 { (Test-Blocked $blocked) -and $null -eq (Get-UpdateStarts) }) -gt 0)

    # --- 8. The end of protection, a new pairing, and a removal while the service is stopped -------------------------
    Stop-Service $serviceName
    Write-Rules $blocked @('ended', '0')
    Start-Service $serviceName
    $took = Wait-Until 60 { (Get-PortRules) -eq 0 }
    Assert-Ok "protection ended: the rule for port 53 is gone ($took s)" ($took -gt 0)
    Assert-PortFree 'protection ended' 'port-ended'
    Assert-Ok 'protection ended: both sites resolve' (Test-Unfiltered)
    Stop-Service $serviceName
    $enrollment = 'ci-web-filter-2'
    Write-Rules $blocked
    Write-Pairing
    Start-Service $serviceName
    Assert-Ok 'paired again: the filter is on' ((Wait-Until 60 { Test-Blocked $blocked }) -gt 0)
    # A stop that is cut off, as Windows may do when the computer shuts down: the process ends when only one of the two DNS lists
    # is back. The next start and a normal stop put both right. IPv4 and IPv6 are looked at separately.
    function Get-DnsPart { return @((Get-Settings) -split "`n" | Where-Object { $_ -match '^Tcpip6? ' }) -join "`n" }
    # GitHub's machine has no DNS server for IPv6, and then the filter has no list to move. So the family types one in.
    Stop-Service $serviceName
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses 'fd00:624::53'
    $ownLists = Get-DnsPart
    Assert-Ok "the check itself: this connection has its own list for IPv4 and for IPv6 ($($ownLists -replace "`n", '; '))" ($ownLists -match 'Tcpip .*=9\.9\.9\.9,1\.1\.1\.1' -and $ownLists -match 'Tcpip6 .*=fd00:624::53')
    Start-Service $serviceName
    $card = (Get-NetAdapter -InterfaceIndex $connection).InterfaceGuid
    $places = @(foreach ($family in 'Tcpip', 'Tcpip6') { "HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\$family\Parameters\Interfaces\$card" })
    function Test-Ours([int]$Place, [string]$First) { return ([string][Microsoft.Win32.Registry]::GetValue($places[$Place], 'NameServer', '')).StartsWith($First) }
    # Windows would start a service that was ended by force again after 15 s, in the middle of a later row. The removal comes next.
    & sc.exe failure $serviceName reset= 0 actions= '' | Out-Null
    if ($LASTEXITCODE -ne 0 -or (& sc.exe qfailure $serviceName | Out-String) -match 'RESTART') { throw 'The restart of the service was not switched off' }
    # On Windows 11 the second list follows the first in less time than a look takes, so nothing could end the service in between.
    # The service puts the lists back in the order in which it saved them. So 5,000 connections that this computer no longer has
    # are put between the two: the service reads each and removes it, and that takes longer than a look.
    function Add-OldConnections {
        $saved = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\OSRA\WebFilter\Dns', $true)
        try {
            $first, $second = @($saved.GetValueNames() | Where-Object { $_ -in "$card|4", "$card|6" })
            if (-not $first -or -not $second) { throw 'The service has not saved both lists' }
            # A stop that ran out of time leaves old ones here, in front of the first list. Then say that, not only where they are.
            $left = @($saved.GetValueNames() | Where-Object { $_ -like '{00000624-*' }).Count
            if ($left -gt 0) { throw "The stop before this left $left old connections. Wrong so far: $($wrong -join ' | ')" }
            foreach ($i in 1..5000) { $saved.SetValue("{00000624-0000-0000-0000-$('{0:x12}' -f $i)}|4", '') }
            $list = $saved.GetValue($second)
            $saved.DeleteValue($second)
            $saved.SetValue($second, $list)
            $names = $saved.GetValueNames()
            $apart = [Array]::IndexOf($names, $second) - [Array]::IndexOf($names, $first)
            if ($apart -le 5000) { throw "The two lists are saved $apart places apart" }
        } finally { $saved.Dispose() }
    }
    [Diagnostics.Process]::EnterDebugMode() # an administrator may end a service's process only with this right
    $between = 0; $wrong = @()
    foreach ($round in 1..5) {
        if ((Wait-Until 20 { (Test-Ours 0 '127.0.0.1') -and (Test-Ours 1 '::1') }) -le 0) { throw 'Our two lists are not there' }
        Add-OldConnections
        $process = [Diagnostics.Process]::GetProcessById((Get-Service4).ProcessId)
        $control = [ServiceProcess.ServiceController]::new($serviceName)
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $control.Stop()
        do {
            $four = ([string][Microsoft.Win32.Registry]::GetValue($places[0], 'NameServer', '')).StartsWith('127.0.0.1')
            $six = ([string][Microsoft.Win32.Registry]::GetValue($places[1], 'NameServer', '')).StartsWith('::1')
        } while ($four -and $six -and $clock.ElapsedMilliseconds -lt 20000)
        $process.Kill()
        if (-not $process.WaitForExit(10000)) { throw 'The service did not end' }
        # What counts is how the lists are after the end, not at the last look before it.
        $four = Test-Ours 0 '127.0.0.1'
        $six = Test-Ours 1 '::1'
        Write-Host "  round ${round}: ended after $($clock.ElapsedMilliseconds) ms; ours after the end: IPv4 $four, IPv6 $six"
        if ($four -ne $six) { $between++ }
        if ((Wait-Until 20 { (Get-Service4).State -eq 'Stopped' }) -eq 0) { throw 'Windows did not notice the end' }
        Start-Service $serviceName
        if ((Wait-Until 60 { Test-Blocked $blocked }) -le 0) { $wrong += "round ${round}: the filter did not come back" }
        $clock.Restart()
        Stop-Service $serviceName
        Write-Host "  round ${round}: the normal stop took $($clock.ElapsedMilliseconds) ms"
        $now = Get-DnsPart
        if ($now -ne $ownLists) { $wrong += "round ${round}: $($now -replace "`n", '; ')" }
        Start-Service $serviceName
        [void](Wait-Until 60 { Test-Blocked $blocked })
    }
    Assert-Ok "the check itself: the service was ended between the two lists ($between of 5)" ($between -gt 0)
    Assert-Ok "a stop that is cut off: the next start and stop bring back every DNS list, IPv4 and IPv6 ($($wrong -join ' | '))" ($wrong.Count -eq 0)
    Stop-Service $serviceName
    & netsh.exe interface ipv6 set dnsservers name=$connection source=dhcp | Out-Null
    Start-Service $serviceName
    Assert-Ok 'after the stops that were cut off: the filter is on' ((Wait-Until 60 { Test-Blocked $blocked }) -gt 0)
    Stop-Service $serviceName
    Assert-Ok 'stopped before the removal: the rule for port 53 is there' ((Get-PortRules) -eq 2)
    Invoke-Msi @('/x', $msi, '/qn', '/norestart', '/l*v', "$LogDir\web-uninstall-2.log")
    Assert-Ok 'removed while stopped: the rule for port 53 is gone' ((Get-PortRules) -eq 0)
    Assert-PortFree 'removed while stopped' 'port-removed-2'
    Assert-Ok 'removed while stopped: both sites resolve and every setting is as it was' ((Test-Unfiltered) -and (Get-Settings) -eq $before)

    # --- 9. A removal while the filter runs, right after a VPN has gone ----------------------------------------------
    # Mutants: leave our list on one connection; hand a list of the family's own back to the network.
    if ($Windows11) {
        Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses $ipv6; $own = Get-Settings
        $enrollment = 'ci-web-filter-3'
        Write-Rules $blocked
        Write-Pairing
        Invoke-Msi @('/i', $msi, '/qn', '/norestart', '/l*v', "$LogDir\web-third.log")
        Assert-Ok 'installed once more: the filter is on, for IPv4 and IPv6' ((Wait-Until 90 { (Get-Dns6) -like "::1,$ipv6,*" -and (Test-Blocked $blocked) }) -gt 0)
        $vpn = Connect-Vpn 'vpn-removal'
        Assert-Ok 'the check itself: the VPN is connected before the removal' (@(Get-NetIPAddress -IPAddress '10.62.4.2' -ErrorAction SilentlyContinue).Count -gt 0)
        Disconnect-Vpn $vpn
        Invoke-Msi @('/x', $msi, '/qn', '/norestart', '/l*v', "$LogDir\web-uninstall-3.log")
        Start-Sleep 5; $after = Get-Settings
        Assert-Ok "removed right after a VPN: no address of ours is in any DNS list ($((Get-OurLists) -join '; '))" ((Get-OurLists).Count -eq 0)
        Assert-Ok 'removed right after a VPN: every DNS and browser setting is as it was, and both sites resolve' ($after -eq $own -and (Test-Unfiltered))
        if ($after -ne $own) { Write-Host "Settings before:`n$own`nSettings after:`n$after" }
        & netsh.exe interface ipv6 set dnsservers name=$connection source=dhcp | Out-Null
    }
    # --- 10. The way out when OSRA itself is broken: the installer's own steps (installer/WayOut) ---------------------
    # Mutants: leave the removal to the service's file alone; take the word of any program; let a stopped service count as broken.
    $away = Join-Path $env:TEMP 'osra-away'; New-Item -ItemType Directory -Force -Path $away | Out-Null
    $serviceFile = "$installDir\OSRA.Service.exe"
    $normal = Get-Settings; $turn = 0
    New-NetFirewallRule -DisplayName 'Somebody else' -Name 'osra-test-foreign' -Direction Outbound -Action Block -RemoteAddress 203.0.113.7 | Out-Null
    function Install-Again([string]$File) {
        $script:turn++; $script:enrollment = "ci-way-out-$turn"
        Write-Rules $blocked
        Write-Pairing
        Invoke-Msi @('/i', $File, '/qn', '/norestart', '/l*v', "$LogDir\way-$turn-in.log")
        if ((Wait-Until 90 { Test-Blocked $blocked }) -le 0) { throw "The filter did not come on for try $turn" }
    }
    # Removes OSRA and says what the installer's own steps wrote down.
    function Get-Said([string]$Log) { return (@(Get-Content $Log | Where-Object { $_ -match '^OSRA: ' }) -join "`n") }
    function Remove-Again([string]$What, [string]$CanRun, [string]$Reason, [string[]]$More = @()) {
        $log = "$LogDir\way-$turn-out.log"
        Invoke-Msi (@('/x', $msi, '/qn', '/norestart', '/l*v', $log) + $More)
        $said = Get-Said $log; Write-Host "What the removal wrote ($What):`n$said"
        if (-not $said) { Get-Content $log | Select-String 'CheckService|SFXCA|CLR|RUNDLL32' | Select-Object -First 25 | ForEach-Object { Write-Host "  $_" } }
        Assert-Ok "${What}: the removal says whether the service can run, and why" ($said -match "Can the service run: $CanRun(\r|\n|$)" -and $said -match $Reason)
        Assert-Ok "${What}: no address of ours is in any DNS list" ((Get-OurLists).Count -eq 0)
        Assert-Ok "${What}: removed, no rule of ours is left and both sites resolve" ($null -eq (Get-Service4) -and (Get-HoldRules) -eq 0 -and (Get-PortRules) -eq 0 -and (Test-Unfiltered))
    }
    function Assert-NoAnswers([string]$What) {
        Clear-DnsClientCache
        Assert-Ok "the check itself, ${What}: with the rules for an update and no service, no name is answered" ((Get-HoldRules) -eq 8 -and -not (Test-Open $open))
    }
    Assert-Ok 'an update does not use the steps of a removal' ((Get-Said "$LogDir\web-update.log") -eq '')

    Install-Again $msi
    Stop-Service $serviceName; Start-Hold
    Move-Item $serviceFile "$away\missing.exe" -Force
    Assert-NoAnswers 'program missing'
    Remove-Again 'program missing' 'No' 'is missing'
    Assert-Ok 'program missing: the removal says that some settings stay' ((Get-Said "$LogDir\way-$turn-out.log") -match 'Some settings stay')

    # After a crash, so nobody has put the DNS lists back. First with a package without the step that does it: the rows after it
    # must be able to fail. Two more places like those of a network card that isn't there now, each for IPv4 and IPv6.
    function Edit-Package([string]$Name, [string[]]$Lines) {
        $file = "$away\$Name.msi"; Copy-Item $msi $file -Force
        $windowsInstaller = New-Object -ComObject WindowsInstaller.Installer
        $call = [Reflection.BindingFlags]'InvokeMethod'
        $tables = [__ComObject].InvokeMember('OpenDatabase', $call, $null, $windowsInstaller, @($file, 1))
        foreach ($line in $Lines) {
            $view = [__ComObject].InvokeMember('OpenView', $call, $null, $tables, @($line))
            [void][__ComObject].InvokeMember('Execute', $call, $null, $view, $null)
            [void][__ComObject].InvokeMember('Close', $call, $null, $view, $null)
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($view)
        }
        [void][__ComObject].InvokeMember('Commit', $call, $null, $tables, $null)
        foreach ($thing in $tables, $windowsInstaller) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($thing) }
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
        return $file
    }
    function Set-Crashed {
        Start-Hold
        & taskkill.exe /F /PID (Get-Service4).ProcessId | Out-Null
        $null = Wait-Until 10 { try { [IO.File]::WriteAllText($serviceFile, 'This is not a program.'); $true } catch { $false } }
        if ([IO.File]::ReadAllText($serviceFile) -ne 'This is not a program.') { throw 'The program was not damaged' }
    }
    function Get-DnsLines([string]$Settings) { return (@($Settings -split "`n" | Where-Object { $_ -match '^Tcpip' }) -join "`n") }
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses $ipv6
    $own = Get-DnsLines (Get-Settings)
    $without = Edit-Package 'without-step' @("DELETE FROM ``InstallExecuteSequence`` WHERE ``Action`` = 'SayWhatStays'")
    Install-Again $without
    Set-Crashed
    Invoke-Msi @('/x', $without, '/qn', '/norestart', '/l*v', "$LogDir\way-without.log")
    $left = Get-OurLists
    Assert-Ok "the counter-check: without the step our lists for IPv4 and IPv6 stay ($($left -join '; '))" (@($left -match '^Tcpip ').Count -gt 0 -and @($left -match '^Tcpip6 ').Count -gt 0)

    Install-Again $msi
    $places = @{ 'only ours' = '{0c5a0624-0000-4000-8000-000000000001}'; 'ours first' = '{0c5a0624-0000-4000-8000-000000000002}'; 'not ours' = '{0c5a0624-0000-4000-8000-000000000003}' }
    $lists = @{ 'only ours' = @('127.0.0.1', '::1'); 'ours first' = @('127.0.0.1,9.9.9.9,149.112.112.112', '::1,2620:fe::fe,2620:fe::9'); 'not ours' = @('9.9.9.9,149.112.112.112', '2620:fe::fe,2620:fe::9') }
    $after = @{ 'only ours' = @('', ''); 'ours first' = $lists['not ours']; 'not ours' = $lists['not ours'] }
    $cards = foreach ($family in 'Tcpip', 'Tcpip6') { "SYSTEM\CurrentControlSet\Services\$family\Parameters\Interfaces" }
    foreach ($kind in $places.Keys) { foreach ($i in 0, 1) { [Microsoft.Win32.Registry]::SetValue("HKEY_LOCAL_MACHINE\$($cards[$i])\$($places[$kind])", 'NameServer', $lists[$kind][$i]) } }
    Set-Crashed
    Assert-Ok 'the check itself, crashed and damaged: our DNS lists are still there' ((Get-OurLists).Count -ge 6)
    Assert-NoAnswers 'program damaged'
    Remove-Again 'program damaged' 'No' "can't start the program"
    foreach ($kind in $places.Keys) {
        foreach ($i in 0, 1) {
            $now = [string][Microsoft.Win32.Registry]::GetValue("HKEY_LOCAL_MACHINE\$($cards[$i])\$($places[$kind])", 'NameServer', '')
            Assert-Ok "crashed and damaged, a card that isn't there, list '$kind', $(('IPv4', 'IPv6')[$i]) ($now)" ($now -eq $after[$kind][$i])
            [Microsoft.Win32.Registry]::LocalMachine.DeleteSubKey("$($cards[$i])\$($places[$kind])", $false)
        }
    }
    Assert-Ok 'crashed and damaged: every DNS list of this computer is as before OSRA, IPv4 and IPv6' ((Get-DnsLines (Get-Settings)) -eq $own)
    & netsh.exe interface ipv6 set dnsservers name=$connection source=dhcp | Out-Null
    Assert-Ok 'the check itself: the DNS lists are those from the start again' ((Get-DnsLines (Get-Settings)) -eq (Get-DnsLines $normal))

    # A later step fails and Windows puts everything back. The internet has to be there all the same.
    $failing = Edit-Package 'failing' @(
        "INSERT INTO ``CustomAction`` (``Action``, ``Type``, ``Source``, ``Target``) VALUES ('TestStepFails', 3106, 'TARGETDIR', '[%SystemRoot]\System32\cmd.exe /c exit 1')",
        "INSERT INTO ``InstallExecuteSequence`` (``Action``, ``Condition``, ``Sequence``) VALUES ('TestStepFails', 'OSRATESTFAILS=1', 6599)")
    Install-Again $failing
    Stop-Service $serviceName; Start-Hold
    [IO.File]::WriteAllText($serviceFile, 'This is not a program.')
    Assert-NoAnswers 'a later step fails'
    $process = Start-Process msiexec.exe -ArgumentList @('/x', $failing, 'OSRATESTFAILS=1', '/qn', '/norestart', '/l*v', "$LogDir\way-fails.log") -Wait -PassThru -NoNewWindow
    Assert-Ok "the check itself: that removal failed and OSRA is still there (exit $($process.ExitCode))" ($process.ExitCode -eq 1603 -and $null -ne (Get-Service4))
    Assert-Ok 'a later step fails: no rule for an update is left and both sites resolve' ((Get-HoldRules) -eq 0 -and (Test-Unfiltered))
    Remove-Again 'after a removal that failed' 'No' "can't start the program"

    Install-Again $msi
    Stop-Service $serviceName; Start-Hold
    Assert-NoAnswers 'stopped by hand'
    Remove-Again 'stopped by hand' 'Yes' 'runs and answers'
    Assert-Ok 'after a whole removal, also the settings that a broken one had left are as before' ((Get-Settings) -eq $normal)

    Install-Again $msi
    Stop-Service $serviceName; Set-Service $serviceName -StartupType Disabled; Start-Hold
    Assert-NoAnswers 'switched off by hand'
    Remove-Again 'switched off by hand' 'Yes' 'was switched off(.|\n)*runs and answers'

    # Only an administrator can change this name. Mutant: read what the program says before looking who it is.
    Install-Again $msi
    $started.Add((Start-Process $probe @('pretend', 'osra-pretend') -PassThru -NoNewWindow -RedirectStandardOutput "$LogDir\pretend.out.txt"))
    $why = Invoke-AsChild "try { `$key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\OSRA\Removal'); 'read:' + `$key.GetValue('Pipe') } catch { 'refused' }" 'pipe-name'
    Assert-Ok "child: the name of the removal's pipe can't be read ($why)" ($why -match 'refused')
    $name = (Get-ItemProperty HKLM:\SOFTWARE\OSRA\Removal).Pipe
    $why = Invoke-AsChild "try { `$p = New-Object IO.Pipes.NamedPipeServerStream('$name', 'InOut', 2); 'taken' } catch { 'refused' }" 'pipe-taken'
    Assert-Ok "child: who knows it all the same can't take its place ($why)" ($name -like 'OSRA.Removal.*' -and $why -match 'refused')
    Set-ItemProperty HKLM:\SOFTWARE\OSRA\Removal Pipe 'osra-pretend'
    Remove-Again 'another program answers' 'RunsButDoesNotAnswer' 'Another program answers'
    Assert-Ok 'another program answers: it was asked and got nothing' (@(Get-Content "$LogDir\pretend.out.txt").Count -gt 0 -and @(Get-Content "$LogDir\pretend.out.txt" | Where-Object { $_ -ne 'asked, and got 0 bytes' }).Count -eq 0)

    # Silence is not "can't run". Mutants: count it as "No", which would skip the later question for the PIN; leave the program
    # that hangs to Windows, which can't stop it, so that the removal fails.
    Install-Again $msi
    Add-Type -Namespace OsraTest -Name Native -MemberDefinition '[DllImport("ntdll.dll")] public static extern int NtSuspendProcess(IntPtr process);'
    [Diagnostics.Process]::EnterDebugMode()
    $hanging = [Diagnostics.Process]::GetProcessById((Get-Service4).ProcessId)
    $code = [OsraTest.Native]::NtSuspendProcess($hanging.Handle)
    Assert-Ok "the check itself, a service that hangs: it stands still and Windows says that it runs ($code)" ($code -eq 0 -and (Get-Service4).State -eq 'Running')
    Remove-Again 'a service that hangs' 'RunsButDoesNotAnswer' 'did not answer in 60 seconds'
    Assert-Ok 'a service that hangs: every DNS and browser setting is as before' ((Get-Settings) -eq $normal)

    # What others could have read or written counts as not there. Mutant: read the name without a look at the rights.
    Install-Again $msi
    $why = Invoke-AsChild "try { `$key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\OSRA\WebFilter\Dns'); 'read:' + `$key.ValueCount } catch { 'refused' }" 'record-read'
    Assert-Ok "child: the record of the DNS lists can't be read ($why)" ($why -match 'refused')
    $rights = Get-Acl 'HKLM:\SOFTWARE\OSRA\Removal'
    $rights.AddAccessRule([Security.AccessControl.RegistryAccessRule]::new([Security.Principal.SecurityIdentifier]'S-1-5-32-545', 'ReadKey', 'Allow'))
    Set-Acl 'HKLM:\SOFTWARE\OSRA\Removal' $rights
    Remove-Again 'others can read the name' 'RunsButDoesNotAnswer' 'counts as not there'

    # A program of the child that wants the pipe's place all the time, also while the service is stopped and started. It gets the
    # old name then, and that is worth nothing. Mutants: keep the name for the next start; believe whoever answers.
    Install-Again $msi
    $want = '$mine = @{}; $said = @{}; $until = (Get-Date).AddMinutes(10); while ((Get-Date) -lt $until) { try { $names = [IO.Directory]::GetFiles(''\\.\pipe\'') } catch { $names = @() }; ' +
        'foreach ($path in @($names) + @($said.Keys)) { if ($path -notmatch ''OSRA\.Removal\.\w+$'' -or $mine[$path]) { continue }; ' +
        'try { $mine[$path] = New-Object IO.Pipes.NamedPipeServerStream($Matches[0], ''InOut'', 254); [Console]::WriteLine(''taken'') } catch { if (-not $said[$path]) { [Console]::WriteLine(''refused''); $said[$path] = 1 } } } }'
    [IO.File]::WriteAllText("$share\pipe-wanted.txt", $want) # Windows takes only 1,024 letters for a program in another account
    $wanting = Start-AsChild "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @('-NoProfile', '-Command', "`"Invoke-Expression ([IO.File]::ReadAllText('$share\pipe-wanted.txt'))`"") 'pipe-wanted'
    function Get-Wanted([string]$Word) { return @(Get-Content "$LogDir\pipe-wanted.out.txt" | Where-Object { $_ -eq $Word }).Count }
    $took = Wait-Until 60 { (Get-Wanted 'refused') -gt 0 }
    Assert-Ok 'child: it sees the name and is refused while the service runs' ($took -gt 0 -and (Get-Wanted 'taken') -eq 0)
    Stop-Service $serviceName
    Assert-Ok 'the check itself: once the service has stopped, the child gets the old name' ((Wait-Until 60 { (Get-Wanted 'taken') -gt 0 }) -gt 0)
    Remove-Again 'a program of the child wants the place' 'Yes' 'runs and answers'
    Assert-Ok 'the check itself: that program ran until the end, and was refused at the new name too' (-not $wanting.HasExited -and (Get-Wanted 'refused') -ge 2)
    & taskkill.exe /F /T /PID $wanting.Id | Out-Null

    Install-Again $msi
    Stop-Service $serviceName; Start-Hold
    $mark = "$share\stranger-ran.txt"
    & sc.exe config $serviceName binPath= "$env:SystemRoot\System32\cmd.exe /c echo ran > $mark" start= disabled | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'The entry of the service was not changed' }
    Assert-NoAnswers 'another program in the entry'
    Remove-Again 'another program in the entry' 'NamesAnotherProgram' 'names another program'
    Assert-Ok 'another program in the entry: it was not started' (-not (Test-Path $mark))

    # Mutant: believe the folder in the command line; then our own service looks like another program.
    Install-Again $msi
    $elsewhere = "$env:TEMP\osra-elsewhere"; New-Item -ItemType Directory -Force $elsewhere | Out-Null
    Remove-Again 'another folder in the command line' 'Yes' 'runs and answers' @("INSTALLFOLDER=$elsewhere\")
    Assert-Ok 'another folder in the command line: every DNS and browser setting is as before, and no file of ours is left' ((Get-Settings) -eq $normal -and -not (Test-Path "$installDir\OSRA.Service.exe"))

    Assert-Ok "somebody else's rule in Windows' firewall is still there" (@(Get-NetFirewallRule -Name 'osra-test-foreign' -ErrorAction SilentlyContinue).Count -eq 1)
    Assert-Ok 'after all removals every DNS and browser setting is as before, and nothing of ours is in the registry' ((Get-Settings) -eq $normal -and @('WebFilter', 'Removal', 'RemovalDns' | Where-Object { Test-Path "HKLM:\SOFTWARE\OSRA\$_" }).Count -eq 0)
}
finally {
    if ($failures.Count -gt 0 -or $Error.Count -gt 0) {
        Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddMinutes(-15) } -ErrorAction SilentlyContinue |
            Where-Object { $_.ProviderName -match 'OSRA|\.NET|Application Error' } | Select-Object -First 40 |
            ForEach-Object { "$($_.TimeCreated.ToString('HH:mm:ss')) $($_.ProviderName) $($_.LevelDisplayName): $($_.Message)" } |
            Tee-Object "$LogDir\web-events.txt" | ForEach-Object { Write-Host $_.Substring(0, [math]::Min(500, $_.Length)) }
    }
    foreach ($process in $started) { if (-not $process.HasExited) { & taskkill.exe /F /T /PID $process.Id 2>&1 | Out-Null } }
    foreach ($record in '{0CCE9226-69AE-11D9-BED3-505054503030}', '{0CCE9225-69AE-11D9-BED3-505054503030}') { & auditpol.exe /set /subcategory:$record /failure:disable | Out-Null }
    if ($ipv6) { Remove-NetIPAddress -IPAddress 'fd00:624::10' -Confirm:$false -ErrorAction SilentlyContinue }
    if ($vpnCertificate) { foreach ($place in 'My', 'Root') { Remove-Item "Cert:\LocalMachine\$place\$($vpnCertificate.Thumbprint)" -ErrorAction SilentlyContinue } }
    if ($connection) { Set-DnsClientServerAddress -InterfaceIndex $connection -ResetServerAddresses }
    foreach ($try in 1..20) { # another program, such as the virus scanner, may be reading it at this moment
        try { [IO.File]::WriteAllBytes($hostsFile, $hostsBefore); break }
        catch { if ($try -eq 20) { Write-Host "The hosts file was not put back: $_" } else { Start-Sleep -Milliseconds 500 } }
    }
    if ($certificate) { foreach ($place in 'My', 'Root') { Remove-Item "Cert:\LocalMachine\$place\$($certificate.Thumbprint)" -ErrorAction SilentlyContinue } }
    Remove-Item 'HKLM:\SOFTWARE\OsraLinkTarget' -Recurse -ErrorAction SilentlyContinue
    Remove-LocalUser $childName -ErrorAction SilentlyContinue
}
if ($failures.Count -gt 0) { throw "The web filter test failed in $($failures.Count) rows:`n$($failures -join "`n")" }
Write-Host 'Web filter test finished.'
