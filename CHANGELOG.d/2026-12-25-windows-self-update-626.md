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
