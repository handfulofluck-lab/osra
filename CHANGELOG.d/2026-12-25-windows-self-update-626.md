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

- **3010 is "waiting for a restart", not installed (leads 8086921417, 8087955081):** when msiexec ends with 3010 the
  update is remembered as waiting for the restart — the parent is not told "installed", no try is used, one log line
  `update_reboot_required`, and nothing is downloaded or started again while it waits. After the restart the service
  compares **three** builds with the one it wanted: its own running build, and on disk the FileVersion of `OSRA.exe`
  and of `OSRA.Service.exe`; a version that cannot be read counts as old. All three new → installed; anything else →
  a failed try with `installer_failed` and the normal rule of three tries.
- **One shared version for all three programs, matching the version scheme (leads 8087955081, 8057393912; Codex
  8088751810):** `apps/agent-desktop/Directory.Build.props` holds the build number: with N = `OsraBuild`, the files are
  `AssemblyVersion`/`FileVersion` `0.1.N.N` and `OSRA.exe`, `OSRA.Service.exe` and `OSRA.Agent.dll` all take it from
  there (none copies it by hand). `installer/Build-Msi.ps1` reads the three published files, stops when they do not
  carry the same build, and takes its default `-Version` (the MSI ProductVersion) from their first three fields:
  `0.1.N` — the same `major.minor.<build>` a manifest for build N must say (three parts, third == build). Before this
  an update could leave `OSRA.exe`/`OSRA.Service.exe` at an assembly version whose third field never matched the
  build, and Windows Installer may leave an equal-version file alone.
- **CI builds two normally packaged test builds with no `-Version` override:** every job that updates installs an
  older package built with `OsraBuild=1` (files 0.1.1.1, MSI 0.1.1) and updates to one built with `OsraBuild=2`
  (files 0.1.2.2, MSI 0.1.2). The lifecycle script reads the actual MSI ProductVersion of both and asserts each is
  `major.minor.<build>` (the manifest version for that build), the older is lower, the published files carry
  `0.1.N.N`, the input builds differ before the upgrade, and after the update `OSRA.exe`, `OSRA.Service.exe` and
  `OSRA.Agent.dll` each carry the new build — whether Windows Installer really replaces both programs with different
  versions shows there.
- The lifecycle script's OSRA.exe-started-during-update recording row: msiexec exit code, the three builds old → new
  → installed, and which tray processes run afterwards; exit 0 requires all three installed files to be the new build.
- **Dates stay UTC whatever the computer's region (Ahmed 8089783458 point 1; Codex 8089872218):** the report's
  `lastCheckAt` and the manifest's `releasedAt`/`expiresAt` use one exact format
  (`yyyy-MM-dd'T'HH:mm:ss.fff'Z'`), read and written with the invariant culture; a manifest time without its zone or in
  another shape is refused as `bad_manifest`. Rows under `ar-SA` and `th-TH` for reading and writing.
- **Real signed package in CI (Ahmed 8089783458 point 2):** the `agent-desktop` job runs
  `tests/run-windows-signed-package.ps1`: two throw-away code-signing certificates trusted on the runner, the freshly
  built MSI signed with each, an unsigned copy and a one-byte-changed copy; `WindowsUpdateSignedPackage626Tests` runs
  `UpdateInstaller.Inspect` on them — right signer accepted, another trusted signer refused, unsigned refused, one byte
  changed refused.
- Agreed follow-ups with Ahmed (not in this PR, before the keys go in): (3) "waiting for a restart" as its own reported
  state, and what happens to a newer urgent version meanwhile; (4) a store that cannot be used reported with reason
  `storage`.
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
- **Corrections after the hosted runs (Codex 8090292906, 8090253666, 8090684702, 8090974675; lead 8090800210, 8091105770; test/CI only):**
  - `tests/run-windows-signed-package.ps1` passes the rows absolute, existing paths (the workflow's relative `-LogDir` stays the regression case); the rows passed 5/5 on the hosted runner (run 51933894322).
  - `RuntimeCoordinatorRecoveryTests.FailedStartAsyncStopsAndDisposesPartialHostThenRecoversViaBoundedRetry`: run 51930398172 was **a first-start timeout, cause not confirmed**. Up to 30 s until the background attempt enters the injected load callback, then the original 2 s from that entry to host A's start signal (a slow load or commit still turns the row red); a timeout prints the coordinator's state (loop iterations, host start counts, its log). The retry and clean-up assertions are unchanged.
  - `tests/run-windows-web-filter.ps1`: when a browser error page names no code, the log now shows the driver's own answer for the navigation, the page's error code and text, the time it took, the browser's and the driver's versions, and what Windows itself answers for the blocked name at that moment. The row stays strict (a blank page is not a pass) and the 10 s wait is unchanged. Cause of the two red browser rows on run 51933894322: still open.
