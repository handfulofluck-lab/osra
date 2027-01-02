<#
An ordinary app over the whole screen that runs in Windows' own program for apps made of web pages (WWAHost), the same one
that shows Windows' first page. Windows brings no such app along, so this makes one, only for this machine, and starts it.
Windows PowerShell 5.1: PowerShell 7 can't install apps by itself. Only on GitHub's machines.
#>
param([Parameter(Mandatory)][string]$Folder)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This changes the machine it runs on. Only for GitHub Actions.' }
New-Item -ItemType Directory -Force $Folder | Out-Null
Add-Type -AssemblyName System.Drawing
$picture = [Drawing.Bitmap]::new(150, 150); $picture.Save("$Folder\logo.png", [Drawing.Imaging.ImageFormat]::Png); $picture.Dispose()
Set-Content "$Folder\page.html" '<!DOCTYPE html><html><head><meta charset="utf-8"><title>OSRA test app</title><script src="page.js"></script></head><body style="background:#205080;color:#fff"><h1>OSRA test app</h1></body></html>' -Encoding utf8
Set-Content "$Folder\page.js" @'
(function () {
    function fill() {
        var view = Windows.UI.ViewManagement.ApplicationView.getForCurrentView();
        if (!view.isFullScreenMode) view.tryEnterFullScreenMode();
    }
    Windows.UI.ViewManagement.ApplicationView.preferredLaunchWindowingMode = Windows.UI.ViewManagement.ApplicationViewWindowingMode.fullScreen;
    Windows.UI.WebUI.WebUIApplication.addEventListener("activated", fill);
    setInterval(fill, 1000);
})();
'@ -Encoding utf8
Set-Content "$Folder\AppxManifest.xml" @'
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10" xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10" IgnorableNamespaces="uap">
  <Identity Name="OsraTest.FullScreen" Publisher="CN=OsraTest" Version="1.0.0.0" ProcessorArchitecture="neutral" />
  <Properties><DisplayName>OSRA test app</DisplayName><PublisherDisplayName>OSRA test</PublisherDisplayName><Logo>logo.png</Logo></Properties>
  <Dependencies><TargetDeviceFamily Name="Windows.Universal" MinVersion="10.0.17763.0" MaxVersionTested="10.0.22621.0" /></Dependencies>
  <Resources><Resource Language="en-us" /></Resources>
  <Applications><Application Id="App" StartPage="page.html">
    <uap:VisualElements DisplayName="OSRA test app" Description="Fills the screen" BackgroundColor="#205080" Square150x150Logo="logo.png" Square44x44Logo="logo.png" />
  </Application></Applications>
</Package>
'@ -Encoding utf8
# An app from a folder, without a signature: Windows allows it in its mode for developers.
$mode = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock'
if (-not (Test-Path $mode)) { New-Item $mode -Force | Out-Null }
Set-ItemProperty $mode AllowDevelopmentWithoutDevLicense 1 -Type DWord
Add-AppxPackage -Register "$Folder\AppxManifest.xml"
Start-Process explorer.exe "shell:AppsFolder\$((Get-AppxPackage OsraTest.FullScreen).PackageFamilyName)!App"
