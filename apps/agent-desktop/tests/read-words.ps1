# Reads the words in a picture, with Windows' own reader, and says where they are. Only Windows PowerShell can call it, so
# run-windows-lock-screen.ps1 and run-windows-tray.ps1 start it with powershell.exe. It is for pages whose parts Windows doesn't give to other programs.
param([string]$File)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
$wait = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Wait-For($Work, [type]$Kind) { $task = $wait.MakeGenericMethod($Kind).Invoke($null, @($Work)); $null = $task.Wait(30000); return $task.Result }
$open = Wait-For ([Windows.Storage.StorageFile]::GetFileFromPathAsync($File)) ([Windows.Storage.StorageFile])
$stream = Wait-For ($open.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Wait-For ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap = Wait-For ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if (-not $engine) { throw 'Windows has no reader for this language' }
$read = Wait-For ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
$stream.Dispose()
@($read.Lines | ForEach-Object {
    $words = @($_.Words); $first = $words[0].BoundingRect; $last = $words[-1].BoundingRect
    [pscustomobject]@{ text = $_.Text; x = [int](($first.X + $last.X + $last.Width) / 2); y = [int]($first.Y + $first.Height / 2) }
}) | ConvertTo-Json -Compress
