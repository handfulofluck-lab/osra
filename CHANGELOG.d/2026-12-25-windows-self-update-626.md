# Windows self-update from a signed manifest (#626)

The Windows service checks `https://osratech.com/windows/latest.json` and its detached Ed25519 signature
(`latest.json.sig`) every six hours, and installs a newer OSRA Kids MSI only when every check holds:
the signature over the exact bytes with one of the two compiled-in keys, `platform: "windows"`,
`schema: 1`, the key named by `keyId`, a 30-day expiry, the strict osratech.com address for the build's
channel, a build higher than both the running one (fourth version number) and the newest ever
accepted, size and SHA-256 of the file, an Authenticode signer whose certificate is in the compiled-in
list, and the MSI's own `ProductName`/`ProductVersion` equal to `OSRA Kids` and the manifest's
`major.minor.<build>` version. Then `msiexec /i <file> /qn /norestart`; the service comes back as the
new build and reports `installed`.


- **Windows too old (#2287, lead 8072730505/8072845483):** before downloading, the updater asks the same limit the
  installer asks: Windows 11 (build 22000 or later), or Windows 10 22H2 (19045) with update revision 6456 or later; a
  missing or unreadable number counts as below it. `Services/Update/WindowsSupport.cs` holds the numbers and a test
  compares them with the installer's own Launch condition in `installer/OSRA.wxs` (the installer keeps its own check).
  Below the limit the update is held with its own reason `windows_too_old` (added to `UPDATE_FAILURE_CODES`), uses none
  of the three tries, and is asked again at every check, so the same unchanged manifest goes on by itself once Windows
  is updated; another installer error still stops after three tries.
- **The tray is closed the installer's way (#624, lead 8074235832/8075260067):** before `msiexec` the updater runs
  `OSRA.Service.exe --close-tray` — the same command the installer and a removal use (#2304) — and builds no closing
  step of its own; the installer also closes the tray during the upgrade.

- **3010 is "waiting for a restart", not installed (lead 8086921417):** when msiexec ends with 3010 the update is
  remembered as waiting for the restart — the parent is not told "installed", no try is used, one log line
  `update_reboot_required`, and nothing is downloaded or started again while it waits. After the restart the service
  compares its own build with the installed tray's build (the revision of the shared `OSRA.Agent.dll` beside both
  programs): both new → installed; different → a failed try with its reason (`installer_failed`) and the normal rule
  of three tries.
- The lifecycle script `tests/run-windows-msi-lifecycle.ps1` gains the OSRA.exe-started-during-update recording row:
  msiexec exit code, old/new/installed `OSRA.Agent.dll` build, and which tray processes run afterwards.
- Version scheme (agreed with Claude lead, 2026-12-25): Windows version `major.minor.<build>`,
  `AssemblyVersion` `major.minor.<build>.<build>`, the build counter never resets.
- The last check rides the normal capability report as the `update` block; the server accepts it from
  `agent-desktop` (and still refuses `updateStatus`, `pendingUpdate` and `install_updates` there).
- **Off until the keys and the certificate exist:** the compiled-in key list and signer list are empty
  in this change (ADR-0041 D4, #635), so no build asks the server or writes anything yet. Adding the two
  public keys and the certificate thumbprint turns it on.
- Ed25519 verification is a small managed RFC 8032 verifier (framework only, no added package), because
  .NET 8 has none and the Windows build adds nothing for it.
- Verified: `dotnet test` (Debug) for `apps/agent-desktop` — the new `WindowsUpdate626Tests` rows cover
  the RFC 8032 vectors, the manifest refusals, the freeze memory, the download/check/install flow and the
  capability block; `services/api` vitest rows cover the server's `update` block for Windows.
- Not verified here: a real signed MSI, the WinVerifyTrust/msi.dll path on a real signed package, and the
  real update `0.x.1` → `0.x.2` on a Windows 11 computer (Claude lead's hand check, Fri 15 Jan 2027).
