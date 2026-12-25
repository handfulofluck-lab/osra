# Trial only: runs the commands of the printed "way back" page, as they stand on the page, in Windows PowerShell.
param([string]$MsiPath, [string]$ProbeExe, [string]$LogDir)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'It changes DNS and the firewall. Only on a disposable GitHub runner.' }
$msi = (Resolve-Path $MsiPath).Path; $probe = (Resolve-Path $ProbeExe).Path
New-Item -ItemType Directory -Force $LogDir | Out-Null; $LogDir = (Resolve-Path $LogDir).Path
$html = [IO.File]::ReadAllText("$PSScriptRoot/page.html")
$blocks = @([regex]::Matches($html, '(?s)<pre>(.*?)</pre>') | ForEach-Object { [Net.WebUtility]::HtmlDecode($_.Groups[1].Value).Trim() })
if ($blocks.Count -ne 7) { throw "The page has $($blocks.Count) blocks" }
$serviceName = 'OSRA Service'; $installDir = "$env:ProgramFiles\OSRA"
$database = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA\agent.db"
$open = 'example.com'; $blocked = 'example.org'
$policies = 'HKLM:\SOFTWARE\Policies'
$policyPaths = "$policies\Google\Chrome", "$policies\Microsoft\Edge", "$policies\Mozilla\Firefox\DNSOverHTTPS", "$policies\Microsoft\Windows NT\DNSClient"
$failures = [Collections.Generic.List[string]]::new()
function Assert-Ok([string]$What, [bool]$Ok) { if ($Ok) { Write-Host "PASS: $What" } else { Write-Host "FAIL: $What"; $failures.Add($What) } }
function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 500 } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
    return $false
}
function Invoke-Block([int]$Index, [string]$Name) {
    Write-Host "::group::$Name`n$($blocks[$Index])`n--- answer"
    $code = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("`$ProgressPreference='SilentlyContinue'`n" + $blocks[$Index]))
    $out = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -OutputFormat Text -EncodedCommand $code 2>&1 | Out-String
    Write-Host $out; Write-Host '::endgroup::'
    if ($Index -ne 0) { Assert-Ok "nothing turns red: $Name" ($out -notmatch 'CategoryInfo|(?m)^ERROR') }
    return $out
}
function Invoke-Msi([string[]]$Arguments) {
    $p = Start-Process msiexec.exe -ArgumentList $Arguments -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -notin 0, 3010) { throw "msiexec exited $($p.ExitCode)" }
}
function Test-Open([string]$Name) {
    Clear-DnsClientCache
    try { $found = @([Net.Dns]::GetHostAddresses($Name) | ForEach-Object { [string]$_ }) } catch { return $false }
    return $found.Count -gt 0 -and $found -notcontains '0.0.0.0' -and $found -notcontains '::'
}
function Test-Blocked {
    if (Test-Open $blocked) { return $false }
    $answer = @(try { Resolve-DnsName $blocked -Type A -DnsOnly -ErrorAction Stop | ForEach-Object { $_.PSObject.Properties['IPAddress'] } | Where-Object { $_ } | ForEach-Object Value } catch { })
    return ($answer -join ',') -eq '0.0.0.0'
}
function Test-Both { return (Test-Open $open) -and (Test-Open $blocked) }
function Get-Dns {
    return (@(foreach ($family in 'Tcpip', 'Tcpip6') { foreach ($key in Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Services\$family\Parameters\Interfaces") {
        foreach ($name in 'NameServer', 'ProfileNameServer') { $value = [string]$key.GetValue($name, ''); if ($value) { "$family $($key.PSChildName) $name=$value" } } } }) | Sort-Object) -join "`n"
}
function Get-Policies {
    return (@(foreach ($path in $policyPaths) { if (Test-Path $path) { $key = Get-Item $path; foreach ($name in $key.GetValueNames()) { "$path $name=$($key.GetValue($name))" } } }) | Sort-Object) -join "`n"
}
function Get-PortRules {
    & netsh.exe wfp show filters "file=$LogDir\filters.xml" | Out-Null
    return [regex]::Matches((Get-Content "$LogDir\filters.xml" -Raw), 'OSRA: port 53 on this computer is for the web filter').Count
}
function Get-Service4 { return Get-CimInstance Win32_Service -Filter "Name='$serviceName'" }
function Install-Paired {
    New-Item -ItemType Directory -Force (Split-Path $database), $installDir | Out-Null
    & $probe $database 'ci-way-back' $blocked $open
    if ($LASTEXITCODE -ne 0) { throw 'The rules were not written' }
    @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-way-back' } |
        ConvertTo-Json | Set-Content "$installDir\agent.config.json" -Encoding utf8
    Invoke-Msi @('/i', $msi, '/qn', '/norestart', '/l*v', "$LogDir\install.log")
    if (-not (Wait-Until 90 { Test-Blocked })) { throw 'The filter did not come on, so the rest would prove nothing' }
    Assert-Ok 'installed: the tray program runs' (Wait-Until 40 { @(Get-Process OSRA -ErrorAction SilentlyContinue).Count -gt 0 })
}

$hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"; $hostsBefore = [IO.File]::ReadAllBytes($hostsFile)
$connection = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Sort-Object RouteMetric | Select-Object -First 1).InterfaceIndex
try {
    $os = Get-CimInstance Win32_OperatingSystem
    Write-Host "$($os.Caption) $($os.Version), client = $($os.ProductType -eq 1), $env:PROCESSOR_ARCHITECTURE"
    Add-Content $hostsFile "`r`n127.0.0.1 api.osratech.com"
    # Values of the computer's owner, which must come back.
    foreach ($path in "$policies\Google\Chrome", "$policies\Microsoft\Edge") { New-Item -Force $path | Out-Null }
    Set-ItemProperty "$policies\Google\Chrome" HomepageLocation 'https://family.example'
    Set-ItemProperty "$policies\Microsoft\Edge" ForceYouTubeRestrict 1

    # --- Before installing
    $out = Invoke-Block 0 'Before installing, 1: restore point, on this machine as it is'
    Write-Host "NOTE: restore point without any preparation, in the list: $($out -match '(?m)^\d+/.*Before OSRA')"
    if ($os.ProductType -eq 1 -and $out -notmatch '(?m)^\d+/.*Before OSRA') {
        & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "Enable-ComputerRestore -Drive 'C:\'" 2>&1 | Out-String | Write-Host
        $out = Invoke-Block 0 'Before installing, 1: restore point, with System Restore switched on'
        Write-Host "NOTE: restore point with System Restore on, in the list: $($out -match 'Before OSRA')"
    }
    $null = Invoke-Block 1 'Before installing, 2: save the settings'
    Assert-Ok 'saved: dns-before.txt and the browser settings are there' ((Get-Item C:\dns-before.txt).Length -gt 100 -and (Test-Path C:\osra-before\Google.reg) -and (Test-Path C:\osra-before\Microsoft-Edge.reg))
    $dhcp = Get-Dns; $policiesBefore = Get-Policies

    # --- A. The normal way: 1, then 2, then the end. With a DNS list that somebody typed in.
    Set-DnsClientServerAddress -InterfaceIndex $connection -ServerAddresses '9.9.9.9', '1.1.1.1'
    $typed = Get-Dns
    Install-Paired
    Assert-Ok 'A, start: the filter is on, and DNS and policies are changed' ((Get-Dns) -ne $typed -and (Get-Policies) -ne $policiesBefore)
    $null = Invoke-Block 2 'A: section 1, internet back at once'
    $null = Invoke-Block 2 'A: section 1 once more, with OSRA already dead'
    $out = Invoke-Block 3 'A: section 1, did it work?'
    Assert-Ok 'A, after 1: the page''s own check finds no OSRA.Service and no 127.0.0.1 or ::1' ($out -match 'IPv4' -and $out -notmatch '\bOSRA\b|127\.0\.0\.1|\{::1')
    Assert-Ok 'A, after 1: both sites resolve' (Test-Both)
    Assert-Ok 'A, after 1: DNS is as before, typed-in servers too' ((Get-Dns) -eq $typed)
    Assert-Ok 'A, after 1: the browser policies are as before' ((Get-Policies) -eq $policiesBefore)
    Assert-Ok 'A, after 1: no OSRA rule for port 53 is left' ((Get-PortRules) -eq 0)
    $alive = Wait-Until 150 { (Get-Service4).State -ne 'Stopped' } # Windows restarts it after 5 s and 1 minute, unless it is disabled
    Assert-Ok 'A, after 1: Windows does not start OSRA again within 150 s' (-not $alive)
    Assert-Ok 'A, after 1 and the wait: both sites resolve' (Test-Both)
    Invoke-Msi @('/x', $msi, '/qn', '/norestart', '/l*v', "$LogDir\remove-a.log")
    Assert-Ok 'A, after 2: the service is gone, both sites resolve, DNS and policies as before' ($null -eq (Get-Service4) -and (Test-Both) -and (Get-Dns) -eq $typed -and (Get-Policies) -eq $policiesBefore)
    $out = Invoke-Block 6 'A: at the very end'
    Assert-Ok 'A, at the end: nothing of OSRA is left, five times False' ([regex]::Matches($out, '(?m)^False\s*$').Count -eq 5 -and $out -notmatch 'True')
    Assert-Ok 'A, at the end: both sites resolve' (Test-Both)

    # --- B. The worst case: OSRA is dead and its clean-up never ran. Only sections 3 and 4 can help.
    Set-DnsClientServerAddress -InterfaceIndex $connection -ResetServerAddresses
    Assert-Ok 'B, start: DNS is automatic again' ((Get-Dns) -eq $dhcp)
    $null = Invoke-Block 1 'B: save the settings again'
    Install-Paired
    Set-Service $serviceName -StartupType Disabled
    & taskkill.exe /F /IM OSRA.Service.exe | Out-Null
    Start-Sleep 5
    Assert-Ok 'B: OSRA is dead, and DNS and policies are still changed' ((Get-Service4).State -eq 'Stopped' -and (Get-Dns) -match '127\.0\.0\.1' -and (Get-Policies) -ne $policiesBefore)
    $null = Invoke-Block 4 'B: section 3, DNS by hand'
    Assert-Ok 'B, after 3: both sites resolve' (Test-Both)
    Write-Host "DNS lists left:`n$(Get-Dns)"
    Assert-Ok 'B, after 3: no connection has 127.0.0.1 or ::1 in its list' ((Get-Dns) -notmatch '127\.0\.0\.1|=::1')
    $null = Invoke-Block 5 'B: section 4, browser settings'
    Assert-Ok 'B, after 4: the browser policies are as before, with the owner''s own' ((Get-Policies) -eq $policiesBefore)
    if ((Get-Policies) -ne $policiesBefore) { Write-Host "Before:`n$policiesBefore`nNow:`n$(Get-Policies)" }
    Invoke-Msi @('/x', $msi, '/qn', '/norestart', '/l*v', "$LogDir\remove-b.log")
    Assert-Ok 'B, removed afterwards: both sites resolve, DNS and policies as before, no rule left' ((Test-Both) -and (Get-Dns) -eq $dhcp -and (Get-Policies) -eq $policiesBefore -and (Get-PortRules) -eq 0)
    $out = Invoke-Block 6 'B: at the very end'
    Assert-Ok 'B, at the end: nothing of OSRA is left, five times False' ([regex]::Matches($out, '(?m)^False\s*$').Count -eq 5 -and $out -notmatch 'True')
    Assert-Ok 'B, at the end: both sites resolve' (Test-Both)

    # --- C. Removal from Settings after a good check: Windows asks about open applications. OK as it stands, and Cancel.
    function Start-Removal([string]$Log) {
        $p = Start-Process msiexec.exe -ArgumentList '/x', $msi, '/qb', '/norestart', '/l*v', "$LogDir\$Log.log" -PassThru
        $null = $p.Handle
        return $p
    }
    function Invoke-Press([string]$Button) {
        Start-Sleep 20
        $said = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\windows.ps1" -Press $Button 2>&1 | Out-String
        Write-Host $said
        Assert-Ok "C: the question is there, and $Button is pressed" ($said -match 'True')
    }
    foreach ($way in 'OK', 'Cancel') {
        Install-Paired
        $p = Start-Removal "remove-$way"
        Invoke-Press $way
        $done = $p.WaitForExit(120000)
        Write-Host "C ${way}: finished = $done, exit code = $(if ($done) { $p.ExitCode }), tray programs = $(@(Get-Process OSRA -ErrorAction SilentlyContinue).Count)"
        if (-not $done) {
            & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\windows.ps1" -Picture "$LogDir\screen.png" 2>&1 | Out-String | Write-Host
            Get-Process msiexec | Stop-Process -Force
        }
        if ($way -eq 'Cancel') {
            Assert-Ok 'C Cancel: nothing changed, the filter is still on' ($done -and (Get-Service4).State -eq 'Running' -and (Test-Blocked))
            $null = Invoke-Block 2 'C Cancel: section 1'
            $p = Start-Removal 'remove-after-1'
            $done = $p.WaitForExit(120000)
            Write-Host "C Cancel, removed after 1: finished = $done, exit code = $(if ($done) { $p.ExitCode })"
        }
        $files = @(Get-ChildItem $installDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object Name -ne 'agent.config.json')
        Assert-Ok "C ${way}: OSRA is removed without another question ($($files.Count) files left)" ($done -and $files.Count -eq 0 -and $null -eq (Get-Service4))
        Assert-Ok "C ${way}: both sites resolve, DNS and policies as before, no rule left" ((Test-Both) -and (Get-Dns) -eq $dhcp -and (Get-Policies) -eq $policiesBefore -and (Get-PortRules) -eq 0)
        $out = Invoke-Block 6 "C ${way}: at the very end"
        Assert-Ok "C ${way}, at the end: nothing of OSRA is left, five times False" ([regex]::Matches($out, '(?m)^False\s*$').Count -eq 5 -and $out -notmatch 'True')
    }
}
finally { [IO.File]::WriteAllBytes($hostsFile, $hostsBefore) }
if ($failures.Count) { throw "$($failures.Count) rows failed:`n$($failures -join "`n")" }
Write-Host 'Way-back run finished.'
