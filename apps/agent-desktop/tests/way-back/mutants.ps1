# Trial only: each change to the alert code must turn exactly the named rows red.
param([Parameter(Mandatory)][ValidateSet('repair', 'both')][string]$Stage)
$ErrorActionPreference = 'Stop'
$tests = 'tests/FamilyShield.Agent.Tests/WebFilterServiceTests.cs'
if ($Stage -eq 'repair') {
    git checkout 'ba59d0df94c320462050339b76e27f2f7868e5c4' -- Services/WebFilter/WebFilterService.cs $tests
    if ($LASTEXITCODE -ne 0) { throw 'The first change was not found' }
}
$file = 'Services/WebFilter/WebFilterService.cs'
$good = [IO.File]::ReadAllText((Resolve-Path $file)).Replace("`r`n", "`n")
$end = "                _lost = false;`n                _attempt++;`n"
if ($Stage -eq 'repair') {
    $late = "if (attempt == _attempt) _lost = true;"
    $ok = "if (await send()) return;"
    $cases = @(
        @{ Name = 'as written'; Do = { $good }; Red = @() }
        @{ Name = 'the pause does not end the attempt'; Do = { $good.Replace($end, "                _lost = false;`n") }; Red = @('answer: pause, failed') }
        @{ Name = 'every late answer counts as a failure'; Do = { $good.Replace($late, '_lost = true;').Replace($ok, 'await send();') }; Red = @('answer: pause, failed', 'answer: pause, arrived') }
        @{ Name = 'a failure from before the pause is kept'; Do = { $good.Replace($end, "                _attempt++;`n") }; Red = @('answer: failed, pause') }
        @{ Name = 'a failure is never kept'; Do = { $good.Replace($late, '') }; Red = @('answer: failed') }
    )
} else {
    $clear = 'if (!_arrived) _lastUtc = DateTime.MinValue;'
    $old = 'old answer: True, False', 'old answer: False, False', 'old answer: True, True', 'old answer: False, True'
    $cases = @(
        @{ Name = 'as written'; Do = { $good }; Red = @() }
        @{ Name = 'the pause does not end the attempt'; Do = { $good.Replace($end, "                _lost = false;`n") }; Red = @('answer: pause, failed', 'hour: pause, failed, False') }
        @{ Name = 'any answer speaks for the latest alert'; Do = { $good.Replace('if (attempt != _attempt) return;', '') }; Red = @('answer: pause, failed', 'hour: pause, failed, False') + $old }
        @{ Name = 'the hour stays for an alert that never arrived'; Do = { $good.Replace($clear, '') }
            Red = @(foreach ($kind in 'False', 'True') { foreach ($order in 'failed, pause', 'pause', 'pause, failed', 'pause, arrived') { "hour: $order, $kind" } }) + $old }
        @{ Name = 'the hour goes for one that arrived too'; Do = { $good.Replace($clear, '_lastUtc = DateTime.MinValue;') }; Red = @('hour: arrived, pause, False', 'hour: arrived, pause, True') }
        @{ Name = 'a bypass that nobody was told uses up the hour'; Do = { $good.Replace('else if (!_store.ServicePaused && _bypassed.Raise(now))', 'else if (_bypassed.Raise(now))') }; Red = @('the pause begins') }
    )
}
$bad = 0
foreach ($case in $cases) {
    $text = & $case.Do
    if ($case.Red.Count -and $text -ceq $good) { throw "No change was made: $($case.Name)" }
    [IO.File]::WriteAllText((Resolve-Path $file), $text)
    $out = (dotnet test tests/FamilyShield.Agent.Tests -c Release --nologo --filter 'FullyQualifiedName~WebFilterServiceTests' 2>&1 | Out-String)
    if ($out -match 'error CS') { Write-Host $out; throw "It does not build: $($case.Name)" }
    $red = @([regex]::Matches($out, 'WebFilterServiceTests\.(\w+)(\(.*?\))? \[FAIL\]') | ForEach-Object {
        $row = $_.Groups[2].Value
        $order = [regex]::Match($row, 'order: "([^"]+)"').Groups[1].Value
        $kind = [regex]::Match($row, 'cannotRun: (\w+)').Groups[1].Value
        switch ($_.Groups[1].Value) {
            'AnAnswerThatComesAfterAPauseChangesNothing' { "answer: $order" }
            'OnlyAnAlertThatArrivedUsesUpTheHour' { "hour: $order, $kind" }
            'AnOldAnswerNeverSpeaksForANewAlert' { "old answer: $([regex]::Match($row, 'newArrives: (\w+)').Groups[1].Value), $kind" }
            'ABypassFoundWhileThePauseBeginsDoesNotUseUpTheHour' { 'the pause begins' }
            default { "other: $_" }
        } } | Sort-Object -Unique)
    $same = ($red -join '|') -ceq ((@($case.Red) | Sort-Object) -join '|')
    Write-Host "$(if ($same) { 'PASS' } else { $bad++; 'FAIL' }): $($case.Name): red = [$($red -join '; ')]"
    Write-Host (($out -split "`n" | Select-String 'Passed!|Failed!|Expected:|Actual:') -join "`n")
}
[IO.File]::WriteAllText((Resolve-Path $file), $good)
if ($bad) { throw "$bad cases are not as expected" }
