# Trial only: each change to the alert code must turn exactly the named rows red.
$ErrorActionPreference = 'Stop'
$file = 'Services/WebFilter/WebFilterService.cs'
$good = [IO.File]::ReadAllText((Resolve-Path $file)).Replace("`r`n", "`n")
$end = "                _lost = false;`n                _attempt++;`n"
$late = "if (attempt == _attempt) _lost = true;"
$ok = "if (await send()) return;"
$cases = @(
    @{ Name = 'as written'; Do = { $good }; Red = @() }
    @{ Name = 'the pause does not end the attempt'; Do = { $good.Replace($end, "                _lost = false;`n") }; Red = @('pause, failed') }
    @{ Name = 'every late answer counts as a failure'; Do = { $good.Replace($late, '_lost = true;').Replace($ok, 'await send();') }; Red = @('pause, failed', 'pause, arrived') }
    @{ Name = 'a failure from before the pause is kept'; Do = { $good.Replace($end, "                _attempt++;`n") }; Red = @('failed, pause') }
    @{ Name = 'a failure is never kept'; Do = { $good.Replace($late, '') }; Red = @('failed') }
)
$bad = 0
foreach ($case in $cases) {
    $text = & $case.Do
    if ($case.Red.Count -and $text -ceq $good) { throw "No change was made: $($case.Name)" }
    [IO.File]::WriteAllText((Resolve-Path $file), $text)
    $out = (dotnet test tests/FamilyShield.Agent.Tests -c Release --nologo --filter 'FullyQualifiedName~AnAnswerThatComesAfterAPauseChangesNothing' 2>&1 | Out-String)
    if ($out -match 'error CS') { Write-Host $out; throw "It does not build: $($case.Name)" }
    $red = @([regex]::Matches($out, 'order: "([^"]+)", attempts: \d\) \[FAIL\]') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $same = ($red -join '|') -ceq ((@($case.Red) | Sort-Object) -join '|')
    Write-Host "$(if ($same) { 'PASS' } else { $bad++; 'FAIL' }): $($case.Name): red = [$($red -join '; ')]"
    Write-Host (($out -split "`n" | Select-String 'Passed!|Failed!|Expected:|Actual:') -join "`n")
}
[IO.File]::WriteAllText((Resolve-Path $file), $good)
if ($bad) { throw "$bad cases are not as expected" }
