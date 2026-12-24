# CI and deployment secrets

Every secret below is read from the environment (locally: `android/local.properties`, `services/api/.env`,
`services/ai-engine/.env`) or from GitHub Actions repository secrets. **None is ever committed.** A value
that appears in a commit is considered leaked and must be rotated.

| Secret | Used by | Purpose |
|---|---|---|
| `MAPS_API_KEY` | parent-app (Android manifest placeholder) | Google Maps SDK key; restrict it to the app's package + SHA-1 in Google Cloud Console |
| `MAPS_IOS_API_KEY` | parent-app iOS build | Restricted to the `com.osratech.parent` iOS bundle and Maps SDK for iOS. Only pushes to `main` receive it in CI. The build logs when the key is absent. |
| `OSRA_UPLOAD_KEYSTORE_B64` | `sign-store-bundle` in `parent-app.yml` and `child-android.yml`, on `main` | Base64 of the Play upload keystore (`upload.jks`). It lives only in the `store-signing` environment, which accepts only `main`. Never a repository secret |
| `OSRA_UPLOAD_KEYSTORE_PASSWORD`, `OSRA_UPLOAD_KEY_ALIAS`, `OSRA_UPLOAD_KEY_PASSWORD` | same job, same environment | Keystore credentials |
| `OSRA_UPLOAD_CERT_SHA256` (an environment **variable**, not a secret) | same job, same environment | SHA-256 of the upload certificate, as `keytool -list -v` prints it. The job signs only when the keystore holds this key |
| `PLAY_SERVICE_ACCOUNT_JSON` | `play-upload.yml`, started by hand on `main` | Google Play Developer API key for testing tracks. It lives only in the `play-publish` environment, which accepts only `main`, so an older branch gets no key. Never a repository secret |
| `GOOGLE_SERVICES_JSON_B64` | child-android, parent-app | Firebase config for FCM (Phase 1-C / 2) |
| `FCM_SERVICE_ACCOUNT_JSON` | services/api | FCM HTTP v1 sender credentials (push to parents) |
| `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID` | services/api | APNs token auth (iOS parent app; with `APNS_DEVICE_BUNDLE_ID`, also the iOS child agent's wake, 5.5 PR D) |
| `RESEND_API_KEY` (or SMTP_*) | services/api | Transactional email: password reset, invites, digests |
| `DEEPSEEK_API_KEY` | services/ai-engine | Hosted multilingual classifier, **synthetic evaluation messages only** (ADR-0033); the regex fallback runs without it |
| `AWS_BEDROCK_EVAL_ROLE_ARN` (a repository **variable**, not a secret) | `ai-eval-bedrock.yml` | The role the Bedrock evaluation assumes over OIDC; no AWS key exists. Set from `terraform -chdir=infra/terraform/base output -raw bedrock_eval_role_arn` |
| `JWT_SECRET`, `INTERNAL_HMAC_SECRET`, `VAULT_KEY` | services/api | Already documented in `services/api/.env.example`; rotate the dev values in `start-backend.bat` before any external tester build |
| `WINDOWS_CODESIGN_PFX_B64`, `WINDOWS_CODESIGN_PASSWORD` | agent-desktop | Authenticode signing of the MSIX/exe (Phase 5) |
| `APPLE_TEAM_ID`, `APP_STORE_CONNECT_KEY_*` | child-ios, parent-app iOS | Signing and TestFlight upload (Phase 5) |
| `OSRA_CI_TEST_KEYSTORE_B64`, `OSRA_CI_TEST_KEYSTORE_PASSWORD`, `OSRA_CI_TEST_KEY_ALIAS`, `OSRA_CI_TEST_KEY_PASSWORD` | child and parent Android debug builds on `main` | The dedicated CI-only test signer, in the protected `ci-test` environment. Never a Play upload, Full release or other production key |
| `OSRA_STAGING_MANIFEST_ED25519_PEM` | Child Full staging update manifest on `main` | Separate staging-only Ed25519 key with `keyId: s1`, provisioned by Codex in the protected `ci-test` environment after Karim's approval. It is never the production `m1`/`m2` key. Its value never appears in logs, artifacts, releases or comments |

The separate `publish-staging` job runs only on `refs/heads/main` after `child-android` and is the workflow's only
job with `contents: write`. It materialises the real Firebase config from `CHILD_GOOGLE_SERVICES_JSON_B64` and
uses the CI-test signing identity for this staging-only release. The exact output APK is signer-checked, its
SHA-256 is logged and passed as `--expected-sha256`, and publication refuses a missing/mismatched digest. Before
any release call, the detached signature must also verify against `OSRA_FULL_UPDATE_STAGING_KEY`. The ordinary
child job keeps synthetic Firebase proof without re-signing, publication or release-write permission. The public
updater pin is read from repository variable `OSRA_FULL_UPDATE_STAGING_KEY`; no public or private key value is
recorded here.

The staging manifest is signed with detached `latest.json.sig` (base64 Ed25519 over the exact `latest.json`
bytes), not an inline `signature` field. It carries `keyId: s1`, package/version/minSdk from actual APK
badging, APK SHA-256 and size, `releasedAt`, `expiresAt` (+30 days) and informational
`minSupportedVersionCode: 2`. The rolling `staging-child-latest` release holds
`osra-child-full-staging.apk`, `latest.json` and `latest.json.sig`; the APK is uploaded before the manifest
so a failed APK upload cannot publish a new pointer. The app-side `s1` public-key pin and the test that
production refuses `s1` belong to Codex's updater PR. This documentation contains no public or private key
values.

The only staging URL hosts are `github.com` for the exact release asset and
`release-assets.githubusercontent.com` for its observed GitHub asset redirect. HTTPS is mandatory, with no
userinfo, explicit port, arbitrary host or arbitrary redirect. Redirect query parameters required by the
asset CDN are not logged. Production keeps ADR-0039's offline `m1`/`m2` keys and `osratech.com` rules.

The public `OSRA_CI_TEST_CERT_SHA256` environment variable holds only the expected certificate fingerprint,
not key material. Karim or Codex provisions the four secrets and this variable in `ci-test`, restricts that
environment to `main`, generates the long-lived RSA-4096 PKCS12 key, and keeps its encrypted offline backups.
Other agents do not generate or read the key. Rotation and recovery are maintainer steps; a changed signer
may require a fresh install, so do not promise an in-place update across different signing identities.

For #1418, `main` fails before building if any of these five values is absent or incomplete. The helper writes
the decoded keystore only to a unique file in `$RUNNER_TEMP`, never logs its contents, and removes it when
the build step exits. Both child debug flavours and the parent debug APK must carry the expected SHA-256
before any APK upload. Pull requests and forks do not select `ci-test`; they keep the ordinary generated
debug key and cannot be used for cross-run update tests.

How CI treats other missing secrets: builds still run (debug key, blank Maps key, no push) so the *compile*
gate stays meaningful; only the publish steps require the real values.
