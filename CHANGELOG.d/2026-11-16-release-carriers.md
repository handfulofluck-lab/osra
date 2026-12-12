### Release carriers — a Windows version, a Play build number, and a readiness page that stops lying (release prep)

- **The Windows agent's version is on the record.** `FamilyShield.Agent.csproj` used to carry none, so every build
  reported the SDK default; #623 gave it `0.1.0` with build `.1`, and `RELEASING.md` §3 now records that value, its
  lines, and that the build part is raised for every distributed build.
- **The parent app has a `+<build>` suffix.** `pubspec.yaml` was `0.1.0`; it is `0.1.0+1` now. The CI bundle's
  `--build-number` (the workflow run number) overrides it and is what Play sees; the runbook says a manual build must
  pass a `--build-number` above the last uploaded code.
- **The privacy row is what is measured, not what was assumed.** The policy exists and is deployed
  (`site/privacy/index.html`, `site-pages.yml`). Codex verified on 2026-12-09 (02:21 UAE) that
  `https://osratech.com/privacy/` returns HTTP 200 with a valid certificate and the title `OSRA privacy policy`, so the
  row is ✅ and names that HTTPS URL for Play; it no longer carries an owner action. The 2026-11-16 observation (HTTP
  only, HTTPS handshake failing for want of a certificate) stays in the row as dated history.
- **The readiness page no longer quotes test counts.** It listed 178/178 API, 146/146 Android, 161/161 Windows,
  89/89 parent, 44/44 E2E; the same suites are 205+, 1117, 185, 103 and 56 today. A table nobody re-runs gets
  quoted as current, so it now points at the CI run for the commit and leaves the numbers to the release record.
