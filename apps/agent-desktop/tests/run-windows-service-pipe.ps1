$ErrorActionPreference = 'Stop'
if ($env:OSRA_WINDOWS_SERVICE_TEST -ne '1') {
    Write-Output 'The real Windows service probe is CI-only; set OSRA_WINDOWS_SERVICE_TEST=1 in its workflow.'
    exit 0
}

$serviceName = 'OSRAPipeProbe-K31'
$sessionId = (Get-Process -Id $PID).SessionId
$account = 'OsraPipeProbe'
$probeDir = [IO.Path]::GetFullPath((Join-Path (Get-Location) 'artifacts/windows-pipe-probe'))
function Get-ProbeProcess {
    return @(Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith("$probeDir\", [StringComparison]::OrdinalIgnoreCase) })
}
$created = $false; $clientProcess = $null

# The service as SYSTEM and the program of the signed-in person, each checking the other as OSRA.Service.exe and OSRA.exe do.
function Test-Client([string]$Who, [string]$UserSid, [hashtable]$As) {
    Write-Output "--- $Who"
    & $exe fixture
    if ($LASTEXITCODE -ne 0) { throw 'The folder with the wrong owner was not made.' }
    if (Test-Path -LiteralPath $resultPath) { Remove-Item -LiteralPath $resultPath -Force }
    $script:clientProcess = Start-Process -FilePath $exe -ArgumentList 'client' -PassThru @As
    $null = $clientProcess.Handle # without it, the exit code is lost
    # The clean-up below looks for what is still running. It must be able to see this one.
    if (@(Get-ProbeProcess).Count -eq 0) { throw 'The running probe client was not found by its folder.' }
    $binary = '"{0}" server {1} {2} {3} "{4}"' -f $exe, $sessionId, $UserSid, $clientProcess.Id, $exe
    if ($created) { & sc.exe config $serviceName binPath= $binary } else { & sc.exe create $serviceName binPath= $binary }
    if ($LASTEXITCODE -ne 0) { throw 'Could not set up the CI-only service.' }
    $script:created = $true
    & sc.exe start $serviceName
    if ($LASTEXITCODE -ne 0) { throw 'Could not start the CI-only service.' }

    $deadline = [DateTime]::UtcNow.AddSeconds(90)
    while (-not (Test-Path -LiteralPath $resultPath)) {
        if ($clientProcess.HasExited -and $clientProcess.ExitCode -ne 0) { break }
        if ([DateTime]::UtcNow -ge $deadline) {
            throw 'The real service/store probe did not produce a result within 90 seconds.'
        }
        Start-Sleep -Milliseconds 250
    }
    if (-not $clientProcess.WaitForExit(30000)) { throw 'The probe client has not ended.' }
    if ($clientProcess.ExitCode -eq 3) { throw "${Who}: the client refused the real service, or was refused." }
    if ($clientProcess.ExitCode -ne 0) { throw "${Who}: the native pipe client failed with exit code $($clientProcess.ExitCode)." }
    $result = (Get-Content -LiteralPath $resultPath -Raw).Trim()
    if ($result -ne 'OSRA_SERVICE_STORE_PASS') {
        throw "${Who}: the real service/store probe failed: $result"
    }
    Write-Output "$result ($Who)"
}

try {
    dotnet publish tests/WindowsPipeProbe -c Release -r win-x64 --self-contained true -o $probeDir
    if ($LASTEXITCODE -ne 0) { throw 'The probe did not publish.' }
    $exe = Join-Path $probeDir 'WindowsPipeProbe.exe'
    $resultPath = Join-Path $probeDir 'probe-result.txt'
    if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
        throw "The probe service name is already in use: $serviceName"
    }
    Test-Client 'an administrator' ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value) @{ NoNewWindow = $true }
    & sc.exe stop $serviceName | Out-Null
    (Get-Service $serviceName).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))

    # Most people's programs have no administrator rights, and then Windows doesn't let them open the service's process.
    # Mutant: take the owner off the pipe (TrayPipeSecurity.ForSessionUser).
    $password = ConvertTo-SecureString ('Osra-' + [Guid]::NewGuid().ToString('N').Substring(0, 12) + 'A1!') -AsPlainText -Force
    New-LocalUser $account -Password $password | Out-Null
    Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $account -ErrorAction SilentlyContinue
    $sid = (Get-LocalUser $account).SID.Value
    & icacls.exe $probeDir /grant "*${sid}:(OI)(CI)RX" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'The standard account may not start the probe.' }
    Test-Client 'a standard account' $sid @{ Credential = [PSCredential]::new($account, $password); LoadUserProfile = $true; WorkingDirectory = $env:PUBLIC; WindowStyle = 'Hidden' }
    Write-Output 'Real Windows service and restriction-store checks passed.'
}
catch {
    Write-Output "The check itself failed: $_" # said here, so that a fault in the clean-up below cannot take its place
    throw
}
finally {
    if ($clientProcess -and -not $clientProcess.HasExited) {
        Stop-Process -Id $clientProcess.Id -Force
        if (-not $clientProcess.WaitForExit(30000)) { throw 'The probe client did not end within 30 seconds.' }
    }
    if ($created) {
        # Taken before the stop: Windows forgets the number, but this object stays on the right process.
        $serviceId = (Get-CimInstance Win32_Service -Filter "Name='$serviceName'").ProcessId
        $serviceProcess = if ($serviceId) { Get-Process -Id $serviceId -ErrorAction SilentlyContinue }
        if ($serviceProcess) { $null = $serviceProcess.Handle }
        & sc.exe stop $serviceName | Out-Null
        & sc.exe delete $serviceName | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Could not delete the CI-only service.' }
        $cleanupDeadline = [DateTime]::UtcNow.AddSeconds(30)
        while (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
            if ([DateTime]::UtcNow -ge $cleanupDeadline) {
                throw 'The CI-only service still exists after deletion.'
            }
            Start-Sleep -Milliseconds 250
        }
        # A stopped service can hold its files a moment longer. One that never ends is a real fault, so this stays red.
        if ($serviceProcess -and -not $serviceProcess.WaitForExit(30000)) {
            throw "The service's process $serviceId did not end within 30 seconds after the stop."
        }
    }
    if (Get-LocalUser $account -ErrorAction SilentlyContinue) { Remove-LocalUser $account }
    if (Test-Path -LiteralPath $probeDir) {
        # A program of the probe that is still running is a fault. Only when none is left, the delete may take a few tries:
        # Windows itself can hold a file for a moment, on Windows 11 for about a second.
        $left = @(Get-ProbeProcess)
        if ($left.Count -gt 0) { throw "Still running after the clean-up: $($left.ProcessName -join ', ')" }
        $removeDeadline = [DateTime]::UtcNow.AddSeconds(30)
        while ($true) {
            try { Remove-Item -Recurse -Force $probeDir -ErrorAction Stop; break }
            catch [IO.IOException], [UnauthorizedAccessException] {
                if ([DateTime]::UtcNow -ge $removeDeadline) { throw }
                Write-Output "The probe directory is still in use: $($_.Exception.Message)"
                Start-Sleep -Seconds 1
            }
        }
    }
    if (Test-Path -LiteralPath $probeDir) {
        throw 'The probe directory still exists after cleanup.'
    }
    Write-Output 'OSRA_SERVICE_CLEANUP_PASS'
}
