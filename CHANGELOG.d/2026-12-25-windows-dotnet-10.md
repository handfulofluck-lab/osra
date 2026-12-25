### Windows — the app and its service run on .NET 10 (#2210, #2261; draft)
- Microsoft ended support for .NET 8 on 10 November 2026. The Windows app, its service and its tests now use .NET 10, which is supported until 14 November 2028.
- The installer still brings .NET with it. A family installs nothing else.
- Building an installer with a .NET older than the project's packages stops with an error, so a security update cannot be left out by an old build computer.
- Every change to the Windows app is now also tested on GitHub's Windows 11: installing, four crashes in a row, updating, removing, and the web filter with the three browsers, an IPv6 network and a VPN. That machine has an Arm processor, so a real Intel or AMD computer with Windows 11 is still checked by hand.
