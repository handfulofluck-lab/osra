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
if ($Stage -eq 'both') {
    $free = 'if (sent == Sent.Skipped) _lastUtc = DateTime.MinValue;'
    $clear = 'if (!_arrived) _lastUtc = DateTime.MinValue;'
    $old = 'old answer: True, False', 'old answer: False, False', 'old answer: True, True', 'old answer: False, True'
    $cases = @(
        @{ Name = 'as written'; Do = { $good }; Red = @() }
        @{ Name = 'the pause does not end the attempt'; Do = { $good.Replace($end, "                _lost = false;`n") }; Red = @('answer: pause, failed', 'hour: pause, failed, False') }
        @{ Name = 'any answer speaks for the latest alert'; Do = { $good.Replace('if (attempt != _attempt) return;', '') }; Red = @('answer: pause, failed', 'hour: pause, failed, False') + $old }
        @{ Name = 'the hour stays for an alert that never arrived'; Do = { $good.Replace($clear, '') }
            Red = @(foreach ($kind in 'False', 'True') { foreach ($order in 'failed, pause', 'pause', 'pause, failed', 'pause, arrived') { "hour: $order, $kind" } }) + $old + 'still cannot run' }
        @{ Name = 'the hour goes for one that arrived too'; Do = { $good.Replace($clear, '_lastUtc = DateTime.MinValue;') }; Red = @('hour: arrived, pause, False', 'hour: arrived, pause, True') }
        @{ Name = 'the second check of the pause forgets that it arrived'; Do = { $good.Replace($end, "                _arrived = false;`n$end") }; Red = @('hour: arrived, pause, False', 'hour: arrived, pause, True') }
        @{ Name = 'a skipped one counts as arrived'; Do = { $good.Replace($free, '').Replace('_arrived = sent == Sent.Arrived;', '_arrived = sent != Sent.Failed;') }; Red = @('the pause begins', 'skipped: True', 'skipped: False') }
        @{ Name = 'a skipped one counts as failed'; Do = { $good.Replace($free, '').Replace('_lost = sent == Sent.Failed;', '_lost = sent != Sent.Arrived;') }; Red = @('the pause begins', 'skipped: False') }
        @{ Name = 'a skipped one keeps the hour'; Do = { $good.Replace($free, '') }; Red = @('the pause begins', 'skipped: False') }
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
            'AFilterThatStillCannotRunAfterAPauseIsToldAtOnce' { 'still cannot run' }
            'AnAlertThatIsSkippedForAPauseNeitherUsesUpTheHourNorGoesLater' { "skipped: $([regex]::Match($row, 'checkedDuringThePause: (\w+)').Groups[1].Value)" }
            default { "other: $_" }
        } } | Sort-Object -Unique)
    $same = ($red -join '|') -ceq ((@($case.Red) | Sort-Object) -join '|')
    Write-Host "$(if ($same) { 'PASS' } else { $bad++; 'FAIL' }): $($case.Name): red = [$($red -join '; ')]"
    Write-Host (($out -split "`n" | Select-String 'Passed!|Failed!|Expected:|Actual:') -join "`n")
}
[IO.File]::WriteAllText((Resolve-Path $file), $good)
if ($bad) { throw "$bad cases are not as expected" }
exit 0
