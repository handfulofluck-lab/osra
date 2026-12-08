### Release carriers — a Windows version, a Play build number, and a readiness page that stops lying (release prep)

- **The Windows agent's version is on the record.** `FamilyShield.Agent.csproj` used to carry none, so every build
  reported the SDK default; #623 gave it `0.1.0` with build `.1`, and `RELEASING.md` §3 now records that value, its
  lines, and that the build part is raised for every distributed build.
- **The parent app has a `+<build>` suffix.** `pubspec.yaml` was `0.1.0`; it is `0.1.0+1` now. The CI bundle's
  `--build-number` (the workflow run number) overrides it and is what Play sees; the runbook says a manual build must
  pass a `--build-number` above the last uploaded code.
- **The privacy row is what is measured, not what was assumed.** The policy exists and is deployed
  (`site/privacy/index.html`, `site-pages.yml`); `http://osratech.com/privacy/` serves it, and
  `https://osratech.com/privacy/` fails the TLS handshake because the GitHub Pages domain-challenge TXT record
  does not exist, so no certificate is issued. The row carries the record to add and the reason not to hand Play an
  `http://` policy URL.
- **The readiness page no longer quotes test counts.** It listed 178/178 API, 146/146 Android, 161/161 Windows,
  89/89 parent, 44/44 E2E; the same suites are 205+, 1117, 185, 103 and 56 today. A table nobody re-runs gets
  quoted as current, so it now points at the CI run for the commit and leaves the numbers to the release record.
