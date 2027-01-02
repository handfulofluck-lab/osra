#!/usr/bin/env node
/**
 * Reads a production ECS task definition and fails when it is not a release configuration
 * (release security gate #637, "no debug flags, no environment or server overrides, no test endpoints").
 *
 * The API decides a great deal from its environment: whether a missing e-mail provider echoes a reset token,
 * whether any browser origin is accepted, whether the demo family is seeded, whether a legacy signature is
 * still honoured. Each of those is right somewhere (a developer's machine, staging, CI) and wrong for real
 * families' data. Terraform's production guard checks what Terraform was told; this checks what AWS was
 * actually given, so a hand-edited task definition or a variable added in the console is caught too.
 *
 * Input is what `aws ecs describe-task-definition --task-definition <family>` prints, saved to a file:
 *
 *   node scripts/check-production-taskdef.mjs --file taskdef.json            # launch configuration
 *   node scripts/check-production-taskdef.mjs --file taskdef.json --pre-launch
 *   node scripts/check-production-taskdef.mjs --file taskdef.json --account <12 digits>   # and it is this account
 *   node scripts/check-production-taskdef.mjs --file engine.json --approval approval.json   # the AI service
 *   node scripts/check-production-taskdef.mjs --source                       # every variable the API reads is classified
 *   node scripts/check-production-taskdef.mjs --selftest                     # one fixture per rule
 *
 * `--pre-launch` reports the LAUNCH group (iPhone push, store billing) as PENDING instead of failing, for the
 * days when the stack exists and the store credentials do not. Nothing in the SECURITY group can be waived.
 *
 * The output names variables and never prints a value: an `environment` entry can hold something that should
 * have been a secret, which is one of the things this looks for.
 *
 * Exits 0 clean · 1 a finding · 2 the input could not be read or an argument is not one of the above.
 */
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import pathMod from 'node:path';

// ── What the API reads (services/api/src), and where each may appear in production ────────────────────────

/** Must be present, and must be a `secrets` entry (Secrets Manager), never a plain `environment` value. */
const REQUIRED_SECRETS = ['DATABASE_URL', 'JWT_SECRET', 'VAULT_KEY', 'INTERNAL_HMAC_SECRET'];

/** May be absent; when present, only as a `secrets` entry. */
const SECRET_ONLY = ['FCM_SERVICE_ACCOUNT_JSON', 'APNS_KEY_P8', 'RESEND_API_KEY', 'SMS_CODE_HMAC_SECRET'];

/** Must be present with a value that passes its rule. A rule returns a reason, or null. */
const REQUIRED_SECURITY = {
  NODE_ENV: (v) => (v === 'production' ? null : 'must be "production"'),
  // One load balancer stands in front of the task, so exactly one hop is trusted. A larger number trusts an
  // address the caller wrote into X-Forwarded-For, which is what rate limits and the audit log read.
  TRUST_PROXY: (v) => (v === '1' ? null : 'must be exactly 1 (one load balancer in front), never "true", 0 or a larger hop count'),
  CORS_ORIGIN: (v) => {
    const origins = v.split(',').map((o) => o.trim()).filter(Boolean);
    if (origins.length === 0) return 'must name at least one origin';
    const bad = origins.filter((o) => !/^https:\/\/[a-z0-9.-]+(:\d+)?$/i.test(o));
    return bad.length ? `${bad.length} origin(s) are not plain https:// origins` : null;
  },
  DATABASE_TLS_VERIFY: (v) => (v === 'required' ? null : 'must be "required" (services/api/src/lib/databaseTls.ts)'),
  EMAIL_PROVIDER: (v) => (v === 'ses' ? null : 'must be "ses": without a provider no reset, invite or deletion mail is sent'),
  EMAIL_FROM: (v) => (/@/.test(v) ? null : 'must be a sender address'),
  APP_PUBLIC_URL: (v) => (/^https:\/\/[a-z0-9.-]+(\/.*)?$/i.test(v) && !/localhost|127\.0\.0\.1/.test(v) ? null : 'must be the public https:// address that mailed links open'),
  // Who may create an account (services/api/src/lib/signupList.ts). Left out, sign-up would be open to everyone.
  SIGNUP_ALLOWED_SHA256: (v) => (/^(open|[0-9a-f]{64}(,[0-9a-f]{64}){0,99})$/.test(v) ? null : 'must be "open" or 1 to 100 SHA-256 digests of the allowed addresses, separated by commas'),
};

/** REDIS_URL may be plain (no credential) or a secret (it carries the AUTH token). Checked on its own below. */

/** Needed before families can use the product, not for the stack to be safe. `--pre-launch` reports, launch fails. */
const REQUIRED_LAUNCH = {
  APNS_KEY_ID: null,
  APNS_TEAM_ID: null,
  APNS_BUNDLE_ID: null,
  PLAY_PACKAGE_NAME: null,
  // Names, not secrets: the task proves its own AWS role to Google and no Google key exists (#685).
  PLAY_WIF_PROVIDER: (v) => (/^projects\/\d+\/locations\/global\/workloadIdentityPools\/[a-z0-9-]+\/providers\/[a-z0-9-]+$/.test(v) ? null : 'must be a workload identity provider name (#685)'),
  PLAY_SERVICE_ACCOUNT_EMAIL: (v) => (/^[a-z0-9-]+@[a-z0-9-]+\.iam\.gserviceaccount\.com$/.test(v) ? null : 'must be a Google service account (#685)'),
  PLAY_RTDN_AUDIENCE: null,
  PLAY_RTDN_SERVICE_ACCOUNT_EMAIL: null,
  APPLE_IAP_BUNDLE_ID: null,
  // The Parent app's numeric Apple ID; the API answers 503 to every App Store purchase without it.
  APPLE_IAP_APP_ID: (v) => (/^[1-9]\d{5,14}$/.test(v) ? null : 'must be the numeric Apple ID from App Store Connect'),
};
const LAUNCH_SECRETS = ['APNS_KEY_P8', 'FCM_SERVICE_ACCOUNT_JSON'];
const PUSH_SENDER_OWNS = [...LAUNCH_SECRETS, 'APNS_KEY_ID', 'APNS_TEAM_ID', 'APNS_BUNDLE_ID', 'PLAY_WIF_PROVIDER', 'PLAY_SERVICE_ACCOUNT_EMAIL'];

/** Development, staging and test switches. Present at all = a finding, whatever the value. */
const FORBIDDEN = {
  PLAN_PAUSE_ENABLED: 'pauses the protection of families whose payment failed; off until Karim says yes and every device app can pause (#2024)',
  APPLE_IAP_KEY_P8: 'opens live App Store purchases; only the closed exit holds it in production (#815)',
  APPLE_IAP_KEY_ID: 'opens live App Store purchases; only the closed exit holds it in production (#815)',
  APPLE_IAP_ISSUER_ID: 'opens live App Store purchases; only the closed exit holds it in production (#815)',
  CORS_ALLOW_ANY_ORIGIN: 'accepts every browser origin with credentials (staging and the CI image check only)',
  SEED_DEMO_PASSWORD: 'the demo family is never seeded in production',
  SKIP_PRISMA_SYNC_CHECK: 'skips the schema-drift check at boot',
  IDLE_BUDGET_COUNTING: 'staging instrument; it fills the cache that holds revocations (#346)',
  IDLE_BUDGET_M10: 'staging instrument (#346)',
  OSRA_DEPLOYMENT_SCOPE: 'explicit scope for the synthetic staging model test (#962)',
  OSRA_NO_SERVICE_CREDENTIAL: 'lets the server start without its service credential; staging only (#637)',
  RATE_LIMIT_GLOBAL_MAX: 'raises the per-address rate limit; load-test stack only (loadtest/README.md)',
  OSRA_STAGING_QA_ANALYZER_ENABLED: 'enables the synthetic staging model test (#962)',
  OSRA_OWN_MODEL_REGION: 'pins the consented staging own-model region (#1144)',
  OSRA_STAGING_AI_ALL_CHILDREN: 'enables consented paired-device scoring in staging only (#1144)',
  OSRA_STAGING_AI_FAMILY_DAILY_CAP: 'caps a staging family’s analyzer attempts (#1144)',
  OSRA_STAGING_AI_GLOBAL_DAILY_CAP: 'caps all staging analyzer attempts (#1144)',
  OSRA_STAGING_QA_ENGINE: 'selects providers for the synthetic staging model test (#962)',
  OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED: 'enables the French GPT-OSS hybrid second look in expiring staging fixture windows (#1206)',
  OSRA_STAGING_QA_OWN_MODEL_ENABLED: 'enables the staging own-model CPU inference service (#1015)',
  OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: 'allows operator-chosen text in the synthetic staging model test (#962)',
  OSRA_STAGING_QA_ANDROID_SOURCES: 'enables Android capture sources in the synthetic staging test (#962)',
  OSRA_STAGING_QA_SCREEN_APPS: 'overrides the staging QA screen-capture package allowlist (#1305)',
  OSRA_STAGING_QA_ANALYZER_URL: 'private endpoint for the synthetic staging model test (#962)',
  OSRA_STAGING_QA_CHILD_ID: 'restricts the synthetic staging model test to its QA child (#962)',
  OSRA_STAGING_QA_DEVICE_ID: 'restricts the synthetic staging model test to its QA device (#962)',
  OSRA_STAGING_QA_EXPIRES_AT: 'expiry for the synthetic staging model test (#962)',
  OSRA_STAGING_QA_FIXTURE_SHA256: 'approved synthetic fixture digests for the staging model test (#962)',
  INTERNAL_SIGNING_ALLOW_V1: 'honours the legacy internal signature',
  FCM_SERVICE_ACCOUNT_FILE: 'a credential read from a file in the image; production uses the secret entry',
  CLIENT_POLICY: 'set only by a reviewed change; a stray policy locks clients out or lets old ones in',
  DEVICE_SILENT_ALLOW_TIGHT: 'test-only override of the device-silence floor (services/api/src/jobs/deviceSilence.ts, #166)',
  // #830: the site-name history is off until the privacy notice (#649) and the Play data-safety form are
  // live. Turning it on means removing this line in its own reviewed change, with that evidence.
  SITE_NAMES_ENABLED: 'site names stay off until the privacy notice and the Play form are live (Karim, 2026-11-16)',
  // #1981 / ADR-0090: for the whole server. Turning it on means removing this line in its own reviewed change.
  INCOMING_PREVIEWS_ENABLED: 'message previews on Google Play phones stay off until legal version 4 is signed and online (#1981 / ADR-0090)',
  HELP_REQUESTS_ENABLED: '"Ask for help" messages stay off until the Parent app part has shipped and the review is done (#2031 / ADR-0081)',
  FREE_TRIAL: 'the 14 free days wait for the pause, a test on real devices and Karim\'s yes (#2484)',
  PAIRING_NEEDS_PLAN: 'a plan or trial before the first device waits for the trial, grants for the families that test today and Karim\'s yes (#2484)',
  ACTIVITY_V2_ENABLED: 'the v2 activity upload stays off until the privacy review of ADR-0068 and the Android part have shipped (#1912)',
  CRITICAL_REPEAT_ENABLED: 'repeats of an unread critical alert stay off until they are tried on the test server with a real phone (#2088; Karim agreed the times on 24 Dec 2026)',
  SUGGESTIVE_SITE_ALERTS_ENABLED: 'suggestive site alerts stay off until the #1817 disclosure and release review',
  // #1305 F1: ADR-0059 box 2 (the AI-training opt-in at sign-up) is parked by counsel's amendment (A2/A8) until
  // its evidence exists, so production serves box 1 only. Offering it there means removing this line in its own
  // reviewed change, with that evidence; staging may set it to test the flow.
  CONSENT_AI_IMPROVEMENT_VISIBLE: 'the AI-training opt-in stays parked in production until counsel clears it (ADR-0059 A2/A8, #1305)',
  // #1061: staging-only test switch. With it on, every flagged message pushes immediately instead of being
  // folded into the 10-minute window, which is how a parent is meant to be spared a push per message.
  // #1319 Task 6: lets a staging QA parent mark their own address verified without a mailbox (ADR-0051).
  STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED: 'staging QA switch: marks a parent email verified without the link (#1319); staging only',
  SOCIAL_ALERT_PUSH_EVERY_MESSAGE: 'sends a push for every flagged message instead of the 10-minute window (#1061); staging test only',
  // #1305 item 7 / ADR-0053: 3-before / 3-after conversation context around flagged messages stays off in
  // production until legal clearance. Turning it on requires removing this line in its own reviewed change.
  SOCIAL_MESSAGE_CONTEXT_ENABLED: '3-before/3-after flagged message context stays off in production until legal clearance (#1305 item 7 / ADR-0053)',
  // ADR-0088 (#1139): the marks of what a parent had on the screen need legal version 4, signed and online, first.
  // Turning it on requires removing this line in its own reviewed change.
  SUMMARY_SKIPS_SEEN_LINES_ENABLED: 'records which flagged messages a parent had on the screen; stays off in production until legal version 4 is signed and online (#1139 / ADR-0088)',
  // #1305 B3 (Claude 7303745741 / Ahmed 7304159886): emailing a copy of SMS codes defeats SMS 2FA because
  // email is also the password-reset channel. Strictly staging simulator testing only.
  OSRA_STAGING_SMS_EMAIL_MIRROR: 'staging-only SMS-to-email mirror for simulator testing (#1305 B3); forbidden in production',
  // #1645: staging-only WhatsApp mock allowlist; production must use AWS End User Messaging Social (or disabled).
  OSRA_STAGING_WHATSAPP_MOCK_NUMBERS: 'staging-only WhatsApp mock test-number allowlist (#1645); forbidden in production',
  // #1371 / #1391 (Claude 7319886788, Ahmed 7319059960): Approval 1 currently serves synthetic `fixture-`
  // per-document hashes until the approved document hashes land from the legal-pack PR. Forbidden in production until then.
  CONSENT_APPROVAL1_ENABLED: 'Approval 1 uses synthetic fixture-prefixed document hashes until the approved document hashes land from the legal-pack PR (#1391); forbidden in production',
};

/** Allowed, optional, plain. A value rule where a wrong value matters. */
const OPTIONAL = {
  PORT: null,
  LOG_LEVEL: (v) => (['info', 'warn', 'error', 'fatal'].includes(v) ? null : 'must be info, warn, error or fatal (debug and trace log request detail)'),
  // #1397: share of successful routine device check-ins that are logged (default 0.05).
  LOG_SAMPLE_DEVICE_OK: (v) => (/^(0(\.\d+)?|1(\.0+)?)$/.test(v) ? null : 'a number from 0 to 1 (#1397)'),
  // #1398: the WAF-free device hostname the API advertises; must be devices.<host>.
  DEVICE_API_HOST: (v) => (/^devices\.[a-z0-9.-]+$/.test(v) ? null : 'must be devices.<api host> (#1398)'),
  AWS_REGION: (v) => (v === 'eu-central-1' ? null : 'production is Frankfurt, eu-central-1 (ADR-0030)'),
  APNS_ENV: (v) => (v === 'production' ? null : 'must be "production" when set: sandbox pushes reach no released app'),
  APNS_DEVICE_BUNDLE_ID: null,
  // App Review and TestFlight buy in Apple's sandbox with the released build (#621). No money moves there.
  APPLE_IAP_ALLOW_SANDBOX: (v) => (v === 'true' || v === 'false' ? null : 'must be "true" or "false" (#621)'),
  // ADR-0033: the scorer is a private service in the same VPC. A public address would send a child's text out.
  AI_ENGINE_URL: (v) => (/^http:\/\/[a-z0-9.-]+\.(internal|local)(:\d+)?(\/.*)?$/i.test(v) ? null : 'must be the private service address inside the VPC (ADR-0033), not a public host'),
  // ADR-0077 D2: the serving configurations whose answers the API accepts. Two at most: a rolling update
  // accepts the previous and the next release, never an open list.
  OSRA_AI_ACCEPTED_CONFIG_SHA256: (v) => (/^[0-9a-f]{64}(,[0-9a-f]{64})?$/.test(v) ? null : 'one or two serving configuration SHA-256 digests, separated by a comma (ADR-0077)'),
  // ADR-0077 D1: the service that sends the pushes. A public address would hand it every family's push tokens.
  OSRA_PUSH_SENDER_URL: (v) => (/^http:\/\/exit\.[a-z0-9-]+\.internal:3128$/.test(v) ? null : 'must be the push sender inside the VPC, http://exit.<stack>.internal:3128 (ADR-0077 D1)'),
  INTERNAL_SERVICE_CALLERS: null,
  JOBS_ENABLED: null,
  PLAY_RECHECK_ENABLED: null,
  APPLE_RECHECK_ENABLED: null,
  DIGEST_HOUR: null,
  DIGEST_HOUR_UTC: null,
  ROLLUP_HOUR_UTC: null,
  // Load shedding (1 Dec 2026 load test): 0 turns it off, which would bring back 60 s queueing under overload.
  LOAD_SHED_MAX_IN_FLIGHT: (v) => (Number.isInteger(Number(v)) && Number(v) >= 20 && Number(v) <= 2000 ? null : 'requests in flight per task before a fast 503: a whole number 20 to 2000 (0 = off is not allowed in production)'),
  // #2354: computers that wait for a command. A usage limit: Karim agrees the number, then its range goes here.
  COMMAND_WAIT_MAX_OPEN: (v) => (v === '0' ? null : 'waiting for commands stays off in production until its number is agreed (#2354): leave it out or set 0'),
  // Where the acts go that a restore must not undo, and the word of the last restore. Both only with the restore steps.
  RESTORE_RECORD_BUCKET: (v) => (/^osra-production-[a-z0-9-]{3,46}[a-z0-9]$/.test(v) ? null : "must be production's own bucket, osra-production-..."),
  RESTORE_ID: (v) => (/^[A-Za-z0-9._:-]{1,64}$/.test(v) ? null : 'a new word for each restore: 1 to 64 letters, digits, dots, colons, dashes or underscores'),
  PUSH_MIN_SEVERITY: null,
  DEVICE_SILENT_MINUTES: null,
  DEVICE_SILENT_MINUTES_APPLE: null,
  DEVICE_UNINSTALL_PROBE_MINUTES: (v) => (Number.isInteger(Number(v)) && Number(v) >= 2 && Number(v) <= 60 ? null : 'uninstall wake probe cadence: a whole number 2 to 60 minutes (#1305 Item 23)'),
  DEVICE_UNINSTALL_PROBE_MINUTES_APPLE: (v) => (Number.isInteger(Number(v)) && Number(v) >= 15 && Number(v) <= 60 ? null : 'uninstall wake probe cadence for iPhones: a whole number 15 to 60 minutes'),
  // Retention is a promise in the privacy policy. Longer than the promise is a finding; shorter is a choice.
  LOCATION_RETENTION_DAYS: (v) => (Number(v) >= 1 && Number(v) <= 30 ? null : 'location history is kept 30 days at most (ADR-0028 decision 5)'),
  RETENTION_DAYS: (v) => (Number(v) >= 1 && Number(v) <= 90 ? null : 'activity is kept 90 days at most (privacy policy)'),
  // The code caps alerts at 365 by itself (usageModel.ts); the rule keeps a too-large value from reading as intended.
  ALERT_RETENTION_DAYS: (v) => (Number.isInteger(Number(v)) && Number(v) >= 7 && Number(v) <= 365 ? null : 'alerts are kept 12 months at most (privacy policy); 7 to 365'),
  // The code accepts any number at or above the event window, so nothing but this rule stops 1000 days.
  // #1139 alert grouping: first N flagged messages per (child, app) push, then one grouped summary per window.
  // The code clamps too (socialAlertWindow.ts); the rule keeps an out-of-range value from reading as intended.
  SOCIAL_ALERT_FIRST_PUSHES: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 20 ? null : 'first pushes per child and app: a whole number 1 to 20 (#1139)'),
  SOCIAL_ALERT_SUMMARY_MINUTES: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 60 ? null : 'grouped summary every 1 to 60 minutes (#1139)'),
  // P-23: what the privacy screen says about server logs and backups. They describe settings kept elsewhere
  // (log_retention_days, db_backup_retention_days in terraform), so the rule only stops a value past the policy.
  PRIVACY_LOG_RETENTION_DAYS: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 90 ? null : "server logs are kept 90 days at most (privacy policy section 11); 1 to 90"),
  PRIVACY_BACKUP_RETENTION_DAYS: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 14 ? null : "backups expire after 14 days at most (privacy policy section 11); 1 to 14"),
  ROLLUP_RETENTION_DAYS: (v) => (Number.isInteger(Number(v)) && Number(v) >= 90 && Number(v) <= 365 ? null : 'daily totals are kept 365 days at most (privacy policy); 90 to 365'),
  // #1305 item 8 / ADR-0050: monthly consented real-user feedback training batch.
  // The live server never runs the export: AI learning is open in no region. Turning it on means changing this line in
  // its own reviewed change. The limits below stay for that day.
  TRAINING_BATCH_ENABLED: (v) => (v === 'false' ? null : 'must be "false" or left out: the training export stays off in production (#1305 item 8 / ADR-0050)'),
  TRAINING_BATCH_MIN_VOTES: (v) => (/^\d+$/.test(v) && Number(v) >= 2000 ? null : 'production training batches require at least 2,000 eligible votes (#1305 item 8 / ADR-0050)'),
  TRAINING_BATCH_DAY_OF_MONTH: (v) => (/^\d+$/.test(v) && Number(v) >= 1 && Number(v) <= 28 ? null : 'monthly training batch day of month (UTC) must be a whole number 1 to 28 (#1305 item 8 / ADR-0050)'),
  TRAINING_BATCH_HOUR_UTC: (v) => (/^\d+$/.test(v) && Number(v) >= 0 && Number(v) <= 23 ? null : 'monthly training batch hour (UTC) must be a whole number 0 to 23 (#1305 item 8 / ADR-0050)'),
  TRAINING_BATCH_OUTPUT_DIR: (v) => (/^\/[a-z0-9._/-]+$/i.test(v) && !v.includes('..') ? null : 'must be a normalized absolute path without ".." (#1305 item 8 / ADR-0050)'),
  // #1305 items 10 & 13: SOS multi-channel delivery, shared SMS seam & phone-code 2FA pumping controls.
  APNS_CRITICAL_ALERTS_ENABLED: (v) => (['true', 'false'].includes(v) ? null : 'must be "true" or "false" (#1305 item 10)'),
  SMS_PROVIDER: (v) => (['disabled', 'sns', 'aws'].includes(v) ? null : 'must be "disabled", "sns" or "aws" (#1305 items 10/13 & B3)'),
  SMS_ORIGINATION_IDENTITY: (v) => (v.trim().length > 0 ? null : 'must be a non-empty AWS End User Messaging origination identity (#1305 B3)'),
  AWS_SMS_REGION: (v) => (/^eu-[a-z]+-[0-9]$/.test(v) ? null : 'production SMS region must be an EU region (ADR-0030)'),
  AWS_SMS_CONFIGURATION_SET: null,
  AWS_SMS_MAX_PRICE: (v) => (/^\d+(\.\d{1,4})?$/.test(v) && Number(v) > 0 && Number(v) <= 5 ? null : 'AWS SMS max price per message must be a positive USD decimal <= 5 (#1305 B3)'),
  SOS_SMS_ENABLED: (v) => (['true', 'false'].includes(v) ? null : 'must be "true" or "false" (#2027; omit to keep SOS texts off)'),
  SOS_SMS_HOURLY_CAP_PER_FAMILY: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 10 ? null : 'per-family hourly SOS SMS cap: a whole number 1 to 10 (#2027)'),
  SOS_REMINDER_INTERVAL_SECONDS: (v) => (Number.isInteger(Number(v)) && Number(v) >= 120 && Number(v) <= 600 ? null : 'SOS reminder cadence: a whole number 120 to 600 seconds (#2027)'),
  SOS_REMINDER_MAX_WINDOW_MINUTES: (v) => (Number.isInteger(Number(v)) && Number(v) >= 5 && Number(v) <= 1440 ? null : 'SOS reminder max window: a whole number 5 to 1440 minutes (#2027)'),
  SOS_REMINDER_MAX_ATTEMPTS: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 122 ? null : 'SOS reminder max attempts: a whole number 1 to 122 (#2027)'),
  SMS_ALLOWED_COUNTRIES: (v) => (/^[A-Z]{2}(,[A-Z]{2})*$/.test(v.replace(/\s+/g, '').toUpperCase()) ? null : 'comma-separated ISO-2 country codes (#1305 item 13 / ADR-0052)'),
  SMS_2FA_PARENT_DAILY_CAP: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 30 ? null : 'per-parent daily SMS 2FA cap: a whole number 1 to 30 (#1305 item 13)'),
  SMS_2FA_GLOBAL_DAILY_CAP: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 10000 ? null : 'global daily SMS 2FA cap: a whole number 1 to 10000 (#1305 item 13)'),
  SMS_2FA_SPIKE_THRESHOLD: (v) => (Number.isInteger(Number(v)) && Number(v) >= 5 && Number(v) <= 1000 ? null : 'SMS 2FA spike threshold: a whole number 5 to 1000 (#1305 item 13)'),
  SMS_2FA_ACCOUNT_MAX_ATTEMPTS: (v) => (Number.isInteger(Number(v)) && Number(v) >= 5 && Number(v) <= 30 ? null : 'account-wide SMS 2FA attempt budget: a whole number 5 to 30 (#1305 item 13)'),
  // #1645: Parent phone verification & 2FA over WhatsApp (AWS End User Messaging Social).
  OTP_CHANNEL: (v) => (['whatsapp', 'sms'].includes(v) ? null : 'must be "whatsapp" or "sms" (#1645)'),
  OTP_PHONE_DAILY_CAP: (v) => (Number.isInteger(Number(v)) && Number(v) >= 1 && Number(v) <= 30 ? null : 'per-number daily OTP cap: a whole number 1 to 30 (#1645)'),
  WHATSAPP_PROVIDER: (v) => (['disabled', 'aws'].includes(v) ? null : 'must be "disabled" or "aws" in production — mock is forbidden (#1645)'),
  AWS_WHATSAPP_REGION: (v) => (/^eu-[a-z]+-[0-9]$/.test(v) ? null : 'production WhatsApp region must be an EU region (ADR-0030 / #1645)'),
  WHATSAPP_ORIGINATION_PHONE_NUMBER_ID: (v) => (v.trim().length > 0 ? null : 'must be a non-empty AWS End User Messaging Social phone number ID (#1645)'),
  WHATSAPP_TEMPLATE_NAME: (v) => (/^[a-z0-9_]{1,64}$/.test(v) ? null : 'must be a lowercase alphanumeric/underscore Meta template name (#1645)'),
  WHATSAPP_TEMPLATE_LANG: (v) => (/^[a-z]{2}(?:_[A-Z]{2})?$/.test(v) ? null : 'must be a Meta template language code like "en" or "ar" (#1645)'),
  // #1691: the per-language templates Meta has approved; the API uses the parent's language only when it is listed here.
  WHATSAPP_TEMPLATE_LANGS: (v) => (v.split(',').map((x) => x.trim()).filter(Boolean).every((x) => ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur'].includes(x)) ? null : 'must be a comma-separated list drawn from en, ar, fr, id, ms, tr, ur (#1691)'),
  WHATSAPP_META_API_VERSION: (v) => (/^v\d+\.\d+$/.test(v) ? null : 'must be a Meta Graph API version like "v25.0" (#1645)'),
  // #1646: optional fallback release metadata for the 24-hour Child Full old-version backstop on offline devices.
  FULL_ANDROID_LATEST_BUILD: (v) => (/^[1-9]\d*$/.test(v.trim()) ? null : 'latest Child Full Android versionCode: a positive integer (#1646)'),
  FULL_ANDROID_LATEST_RELEASED_AT: (v) => (Number.isFinite(Date.parse(v)) && /^\d{4}-\d{2}-\d{2}T/.test(v.trim()) ? null : 'latest Child Full Android release timestamp: an ISO-8601 timestamp (#1646)'),
  // #969 conditional group retry: both switches default off (absent); when present they are "0" or "1".
  // Advertisement turns on only after every API task enforces conditional retry; reject-all is the
  // emergency 409 switch that stays in place while advertisement is turned off.
  INTERNET_CONDITIONAL_RETRY_ADVERTISE: (v) => (v === '0' || v === '1' ? null : 'must be "0" or "1" (#969; omit to keep the capability off)'),
  INTERNET_CONDITIONAL_RETRY_REJECT_ALL: (v) => (v === '0' || v === '1' ? null : 'must be "0" or "1" (#969; omit to keep the emergency switch off)'),
  // #1981: set to "1" before a Store build with the notification listener is given out. Until then no Store build has one.
  OSRA_STORE_LISTENER_RELEASED: (v) => (v === '0' || v === '1' ? null : 'must be "0" or "1" (#1981; omit until a Store build with the notification listener exists)'),
};

const KNOWN = new Set([
  ...REQUIRED_SECRETS, ...SECRET_ONLY, 'REDIS_URL',
  ...Object.keys(REQUIRED_SECURITY), ...Object.keys(REQUIRED_LAUNCH), ...Object.keys(FORBIDDEN), ...Object.keys(OPTIONAL),
]);
const MUST_BE_SECRET = new Set([...REQUIRED_SECRETS, ...SECRET_ONLY]);
/** The only names that may be a `secrets` entry. Everything else is a setting, and a setting must be readable here. */
const MAY_BE_SECRET = new Set([...MUST_BE_SECRET, 'REDIS_URL']);

// ── The check ────────────────────────────────────────────────────────────────────────────────────────────

/** @returns {{findings: string[], pending: string[]}} */
export function checkTaskDefinition(doc, { preLaunch = false, account = null } = {}) {
  const findings = [];
  const pending = [];
  const task = doc?.taskDefinition ?? doc;
  const containers = task?.containerDefinitions;
  if (!Array.isArray(containers) || containers.length === 0) {
    return { findings: ['no containerDefinitions: this is not a task definition'], pending };
  }
  const api = containers.find((c) => c.name === 'api');
  if (!api) return { findings: ['no container named "api"'], pending };
  if (containers.length > 1) findings.push(`${containers.length} containers; production's task has one, "api"`);

  // Which account this is. AWS writes it into the task definition's own ARN; `--account` pins it from outside,
  // so a file taken from the wrong account is caught as well. The image, every secret and the execution role
  // must live in that one account: a reference into another account is something nobody here reviewed.
  const arn = /^arn:aws:ecs:([a-z0-9-]+):(\d{12}):task-definition\//.exec(String(task.taskDefinitionArn ?? ''));
  if (!arn) findings.push('taskDefinitionArn: missing or not an ECS task definition ARN, so the account cannot be read (use what describe-task-definition printed, unedited)');
  else if (arn[1] !== 'eu-central-1') findings.push('taskDefinitionArn: not in eu-central-1 (ADR-0030)');
  if (arn && account && arn[2] !== account) findings.push('taskDefinitionArn: not in the account given with --account');
  const home = account ?? arn?.[2] ?? null;
  const elsewhere = (value) => {
    const m = /^(?:arn:aws:[a-z0-9-]+:[a-z0-9-]*:)?(\d{12})[:.]/.exec(String(value ?? ''));
    return home !== null && m !== null && m[1] !== home;
  };

  // Image: an immutable reference in the production repository, so what runs is what was reviewed.
  const image = String(api.image ?? '');
  const ref = image.includes('@') ? image.split('@')[1] : image.split(':').pop();
  if (!/^\d{12}\.dkr\.ecr\.eu-central-1\.amazonaws\.com\/osra-production\/api[:@]/.test(image)) {
    findings.push('image: not from the osra-production/api repository in eu-central-1');
  } else if (elsewhere(image)) {
    findings.push('image: from a different AWS account than the task definition');
  }
  // api-publish.yml tags with the 12-character commit sha (`git rev-parse --short=12`); the repository's tags are
  // immutable, so that names one image for good. A digest or the full sha is accepted too; a word is not.
  if (!/^sha256:[0-9a-f]{64}$/.test(ref) && !/^([0-9a-f]{12}|[0-9a-f]{40})$/.test(ref)) {
    findings.push('image: not pinned to a digest or a commit sha of 12 or 40 characters (a moving tag such as "latest" can change under the service)');
  }

  if (api.privileged === true) findings.push('container: privileged');
  if (api.user !== undefined && /^(0|root)(:|$)/.test(String(api.user))) findings.push('container: runs as root');
  if (api.logConfiguration?.logDriver !== 'awslogs') findings.push('logConfiguration: not awslogs, so the API log is not kept');
  if (api.command || api.entryPoint) findings.push('container: command or entryPoint overrides the image (the service runs the image as built)');
  if (api.essential === false) findings.push('container: essential is false, so the task stays "running" after the API has died');
  if ((api.linuxParameters?.capabilities?.add ?? []).length > 0) findings.push('container: Linux capabilities added; the API needs none');
  // A file of variables in S3 is read by nobody here: it can hold every switch this script forbids.
  if ((api.environmentFiles ?? []).length > 0) findings.push('environmentFiles: variables loaded from a file cannot be checked; production sets each one in the task definition');
  // The image carries the CA bundle the database check relies on (/app/certs). A mount can replace it from outside.
  if ((task.volumes ?? []).length > 0 || (api.mountPoints ?? []).length > 0 || (api.volumesFrom ?? []).length > 0) {
    findings.push('volumes: a volume or mount point is present; production\'s task has none (a mount can replace files the image ships, such as /app/certs)');
  }
  // The application holds one AWS permission: sending e-mail as osratech.com, through the role in
  // infra/terraform/base/email.tf. Any other role is a permission nobody reviewed here; no role means no e-mail.
  const role = String(task.taskRoleArn ?? '');
  if (!role) findings.push('taskRoleArn: missing, so no reset, invite or confirmation e-mail can be sent (infra/terraform/base/email.tf)');
  else if (!/^arn:aws:iam::\d{12}:role\/osra-production-api-task$/.test(role)) findings.push('taskRoleArn: not osra-production-api-task, the only role reviewed for the API');
  else if (elsewhere(role)) findings.push('taskRoleArn: in a different AWS account than the task definition');
  if (task.executionRoleArn && elsewhere(task.executionRoleArn)) findings.push('executionRoleArn: in a different AWS account than the task definition');

  const env = new Map();
  for (const e of api.environment ?? []) {
    if (env.has(e.name)) findings.push(`${e.name}: given twice in environment`);
    env.set(e.name, String(e.value ?? ''));
  }
  const secrets = new Set();
  for (const s of api.secrets ?? []) {
    if (secrets.has(s.name)) findings.push(`${s.name}: given twice in secrets`);
    secrets.add(s.name);
    if (!/^arn:aws:(secretsmanager|ssm):eu-central-1:\d{12}:/.test(String(s.valueFrom ?? ''))) {
      findings.push(`${s.name}: its secret is not a Secrets Manager or Parameter Store ARN in eu-central-1`);
    } else if (elsewhere(s.valueFrom)) {
      findings.push(`${s.name}: its secret is in a different AWS account than the task definition`);
    }
  }
  for (const name of env.keys()) if (secrets.has(name)) findings.push(`${name}: in both environment and secrets`);

  for (const name of [...env.keys(), ...secrets]) {
    if (FORBIDDEN[name]) findings.push(`${name}: not allowed in production: ${FORBIDDEN[name]}`);
    else if (!KNOWN.has(name)) findings.push(`${name}: unknown variable. Classify it in scripts/check-production-taskdef.mjs or remove it`);
  }
  for (const name of MUST_BE_SECRET) {
    if (env.has(name)) findings.push(`${name}: is a plain environment value; it must be a secrets entry`);
  }
  // A switch held in Secrets Manager is a switch nobody read: NODE_ENV, the TLS switch or the allowed origins
  // would pass with any value. Only credentials may be secrets; forbidden and unknown names are reported above.
  for (const name of secrets) {
    if (KNOWN.has(name) && !FORBIDDEN[name] && !MAY_BE_SECRET.has(name)) {
      findings.push(`${name}: is a secrets entry, so its value cannot be checked; a setting must be a plain environment value`);
    }
  }
  for (const name of REQUIRED_SECRETS) if (!secrets.has(name) && !env.has(name)) findings.push(`${name}: missing`);

  for (const [name, rule] of Object.entries(REQUIRED_SECURITY)) {
    if (secrets.has(name)) continue; // already a finding above: a setting may not be a secrets entry
    if (!env.has(name)) findings.push(`${name}: missing`);
    else {
      const reason = rule(env.get(name));
      if (reason) findings.push(`${name}: ${reason}`);
    }
  }
  for (const [name, rule] of [...Object.entries(OPTIONAL), ...Object.entries(REQUIRED_LAUNCH)]) {
    if (!env.has(name) || !rule) continue;
    const reason = rule(env.get(name));
    if (reason) findings.push(`${name}: ${reason}`);
  }
  // ADR-0077: without the accepted identities the API would take any answer from that address as a model's.
  if (env.has('AI_ENGINE_URL') !== env.has('OSRA_AI_ACCEPTED_CONFIG_SHA256')) {
    findings.push('AI_ENGINE_URL and OSRA_AI_ACCEPTED_CONFIG_SHA256: set both or neither (ADR-0077)');
  }
  // #1645 threat model row 8: when AWS WhatsApp is enabled, require an explicit EU AWS_WHATSAPP_REGION
  // rather than relying on AWS_SMS_REGION / AWS_REGION fallback.
  if (env.get('WHATSAPP_PROVIDER') === 'aws' && !env.has('AWS_WHATSAPP_REGION')) {
    findings.push('AWS_WHATSAPP_REGION: required when WHATSAPP_PROVIDER is "aws" (must be an EU region, ADR-0030 / #1645)');
  }

  // The cache holds sessions and revocations. Plain: TLS and no credential in the value. Secret: cannot be read.
  if (env.has('REDIS_URL')) {
    const v = env.get('REDIS_URL');
    if (!v.startsWith('rediss://')) findings.push('REDIS_URL: must be rediss:// (TLS to the cache)');
    if (/^rediss?:\/\/[^/]*@/.test(v)) findings.push('REDIS_URL: carries a credential in a plain environment value; make it a secrets entry');
  } else if (!secrets.has('REDIS_URL')) {
    findings.push('REDIS_URL: missing');
  }

  // ADR-0077 D1: with a push sender, the push keys and the way into Google Play live there, not in the API as well.
  const behindSender = env.has('OSRA_PUSH_SENDER_URL');
  for (const name of behindSender ? PUSH_SENDER_OWNS : []) {
    if (env.has(name) || secrets.has(name)) findings.push(`${name}: belongs to the push sender only, when OSRA_PUSH_SENDER_URL is set (ADR-0077 D1)`);
  }
  for (const name of [...Object.keys(REQUIRED_LAUNCH), ...LAUNCH_SECRETS]) {
    if (behindSender && PUSH_SENDER_OWNS.includes(name)) continue;
    if (env.has(name) || secrets.has(name)) continue; // present; a wrong place for it is a finding above
    (preLaunch ? pending : findings).push(`${name}: missing${preLaunch ? '' : ' (needed at launch; --pre-launch reports it as pending)'}`);
  }
  return { findings, pending };
}

// ── The AI service's task definition (ADR-0077 D1, D3) ───────────────────────────────────────────────────

const AI_ENGINE_ENV = {
  OSRA_DEPLOYMENT_SCOPE: (v) => (v === 'production' ? null : 'must be "production": any other scope mounts the staging routes and the keyword scorer'),
  OSRA_AI_RELEASE: (v) => (/^release-[a-z0-9.-]+\.json$/.test(v) ? null : 'must name a release-*.json record'),
  OSRA_AI_RELEASE_SHA256: (v) => (/^[0-9a-f]{64}$/.test(v) ? null : 'must be the SHA-256 of that record'),
  OSRA_AI_APPROVAL_SHA256: (v) => (/^[0-9a-f]{64}$/.test(v) ? null : 'must be the SHA-256 of the approval file'),
  OSRA_AI_RELEASE_BUCKET: (v) => (/^osra-production-ai-releases-\d{12}$/.test(v) ? null : 'must be the production release store'),
};

const AI_RELEASES_DIR = 'services/ai-engine/releases';
const AI_REVIEWS = ['independent_verification', 'bureau_review', 'security_review', 'release_authorization'];
const readAiRelease = (name) => fs.readFileSync(pathMod.join(AI_RELEASES_DIR, name));
const digestOf = (bytes) => createHash('sha256').update(bytes).digest('hex');

/**
 * The record the task names must be the one in this checkout, and the approval it pins must name that record and
 * the image that runs (services/ai-engine/releases/README.md, #1963). It does not read the four reviews on GitHub.
 */
function checkAiApproval(env, image, { readRelease, approval }) {
  const name = env.get('OSRA_AI_RELEASE');
  let record;
  try {
    record = readRelease(name);
  } catch {
    return [`OSRA_AI_RELEASE: ${name} is not in ${AI_RELEASES_DIR}; run from the repository root of the released commit`];
  }
  if (digestOf(record) !== env.get('OSRA_AI_RELEASE_SHA256')) return [`OSRA_AI_RELEASE_SHA256: not the digest of ${name} in this checkout`];
  if (!approval) return ['approval: not given; pass the stored file with --approval <file>'];
  if (digestOf(approval) !== env.get('OSRA_AI_APPROVAL_SHA256')) return ['OSRA_AI_APPROVAL_SHA256: not the digest of the approval file'];

  let parsed;
  let subject;
  let servingConfig;
  try {
    parsed = JSON.parse(approval.toString('utf8'));
    subject = JSON.parse(parsed.subject);
    servingConfig = JSON.parse(record.toString('utf8')).serving_config.sha256;
  } catch {
    return ['approval: the approval or the release record is not in the expected format'];
  }
  const findings = [];
  if (parsed.schema !== 'osra-ai-approval.v1' || digestOf(Buffer.from(parsed.subject, 'utf8')) !== parsed.subject_sha256) {
    findings.push('approval: schema or subject_sha256 does not match its subject');
  }
  const [imageRepository, imageDigest] = image.split('@');
  const expected = {
    schema: 'osra-ai-subject.v1',
    repository: 'handfulofluck-lab/osra',
    environment: 'production',
    region: 'eu-central-1',
    release_file: name,
    release_sha256: env.get('OSRA_AI_RELEASE_SHA256'),
    serving_config_sha256: servingConfig,
    image_repository: imageRepository,
    image_digest: imageDigest,
    platform: 'linux/amd64',
  };
  const other = Object.keys(expected).filter((key) => subject?.[key] !== expected[key]);
  if (!/^[0-9a-f]{40}$/.test(String(subject?.source_commit))) other.push('source_commit');
  if (other.length > 0) findings.push(`approval: given for something else than this task (${other.join(', ')})`);

  const links = Object.values(parsed.reviews ?? {}).map((link) => /^https:\/\/github\.com\/handfulofluck-lab\/osra\/(?:issues|pull)\/\d+#issuecomment-(\d+)$/.exec(String(link))?.[1]);
  if (Object.keys(parsed.reviews ?? {}).sort().join() !== [...AI_REVIEWS].sort().join() || links.includes(undefined) || new Set(links).size !== AI_REVIEWS.length) {
    findings.push(`approval: needs four different review comments in this repository (${AI_REVIEWS.join(', ')})`);
  }
  return findings;
}

/** Everything this task may hold is listed here, so a staging, hybrid or provider setting is a finding by its presence. */
export function checkAiEngineTaskDefinition(doc, { account = null, readRelease = readAiRelease, approval = null } = {}) {
  const findings = [];
  const task = doc?.taskDefinition ?? doc;
  const containers = task?.containerDefinitions ?? [];
  const engine = containers.find((c) => c.name === 'ai-engine');
  if (!engine) return { findings: ['no container named "ai-engine"'], pending: [] };
  if (containers.length > 1) findings.push(`${containers.length} containers; the AI service has one`);

  const arn = /^arn:aws:ecs:eu-central-1:(\d{12}):task-definition\//.exec(String(task.taskDefinitionArn ?? ''));
  const home = account ?? arn?.[1];
  if (!arn || arn[1] !== home) findings.push('taskDefinitionArn: not in eu-central-1 in the production account');
  const image = String(engine.image ?? '');
  if (!/^\d{12}\.dkr\.ecr\.eu-central-1\.amazonaws\.com\/osra-production\/ai-engine@sha256:[0-9a-f]{64}$/.test(image) || image.slice(0, 12) !== home) {
    findings.push('image: not a digest from this account\'s osra-production/ai-engine repository');
  }
  for (const [key, name] of [['taskRoleArn', 'osra-production-ai-engine-task'], ['executionRoleArn', 'osra-production-ai-engine-execution']]) {
    if (task[key] !== `arn:aws:iam::${home}:role/${name}`) findings.push(`${key}: not ${name}, the only role reviewed for it`);
  }
  if (!String((engine.healthCheck?.command ?? []).join(' ')).includes('/health/ready')) {
    findings.push('healthCheck: does not ask /health/ready, so a task whose models never answered would count as healthy');
  }
  if (engine.command || engine.entryPoint) findings.push('container: command or entryPoint overrides the image');
  if (engine.privileged === true || (engine.linuxParameters?.capabilities?.add ?? []).length > 0) findings.push('container: privileged or with added capabilities');
  if ((engine.secrets ?? []).length > 0) findings.push('secrets: the AI service needs none');
  if ((engine.environmentFiles ?? []).length > 0) findings.push('environmentFiles: variables loaded from a file cannot be checked');
  if ((task.volumes ?? []).length > 0 || (engine.mountPoints ?? []).length > 0) findings.push('volumes: the AI service has none (a mount can replace the models)');
  const env = new Map((engine.environment ?? []).map((e) => [e.name, String(e.value ?? '')]));
  if (env.size !== (engine.environment ?? []).length) findings.push('environment: a name is given twice');
  for (const name of env.keys()) if (!AI_ENGINE_ENV[name]) findings.push(`${name}: not allowed on the production AI service`);
  for (const [name, rule] of Object.entries(AI_ENGINE_ENV)) {
    const reason = env.has(name) ? rule(env.get(name)) : 'missing';
    if (reason) findings.push(`${name}: ${reason}`);
  }
  // Only for a task that is otherwise right: a broken pin or image is already a finding.
  if (findings.length === 0) {
    findings.push(...checkAiApproval(env, image, { readRelease, approval }));
  }
  return { findings, pending: [] };
}

const AI_RECORD = Buffer.from(JSON.stringify({ serving_config: { sha256: 'c'.repeat(64) } }));
const AI_IMAGE = '000000000000.dkr.ecr.eu-central-1.amazonaws.com/osra-production/ai-engine';
const aiReviews = Object.fromEntries(AI_REVIEWS.map((role, n) => [role, `https://github.com/handfulofluck-lab/osra/issues/1963#issuecomment-${n + 1}`]));

function aiApproval({ subject = {}, reviews = aiReviews, ...rest } = {}) {
  const text = JSON.stringify({
    schema: 'osra-ai-subject.v1', repository: 'handfulofluck-lab/osra', source_commit: 'f'.repeat(40),
    environment: 'production', region: 'eu-central-1', release_file: 'release-1.json', release_sha256: digestOf(AI_RECORD),
    serving_config_sha256: 'c'.repeat(64), image_repository: AI_IMAGE, image_digest: `sha256:${'a'.repeat(64)}`, platform: 'linux/amd64',
    ...subject,
  });
  return Buffer.from(JSON.stringify({ schema: 'osra-ai-approval.v1', subject: text, subject_sha256: digestOf(Buffer.from(text)), reviews, ...rest }));
}

function goodAiEngineTask() {
  return {
    taskDefinitionArn: 'arn:aws:ecs:eu-central-1:000000000000:task-definition/osra-production-ai-engine:1',
    family: 'osra-production-ai-engine',
    taskRoleArn: 'arn:aws:iam::000000000000:role/osra-production-ai-engine-task',
    executionRoleArn: 'arn:aws:iam::000000000000:role/osra-production-ai-engine-execution',
    containerDefinitions: [{
      name: 'ai-engine',
      image: `${AI_IMAGE}@sha256:${'a'.repeat(64)}`,
      environment: [
        { name: 'OSRA_DEPLOYMENT_SCOPE', value: 'production' },
        { name: 'OSRA_AI_RELEASE', value: 'release-1.json' },
        { name: 'OSRA_AI_RELEASE_SHA256', value: digestOf(AI_RECORD) },
        { name: 'OSRA_AI_APPROVAL_SHA256', value: digestOf(aiApproval()) },
        { name: 'OSRA_AI_RELEASE_BUCKET', value: 'osra-production-ai-releases-000000000000' },
      ],
      healthCheck: { command: ['CMD', 'python', '-c', "urlopen('http://localhost:8000/health/ready')"] },
    }],
  };
}

/** Each case breaks one thing and must produce exactly one finding that starts with the given text. The last item replaces the files it reads. */
const AI_ENGINE_CASES = [
  ['staging scope', (t, c) => { c.environment[0].value = 'staging'; }, 'OSRA_DEPLOYMENT_SCOPE: must be'],
  ['no release digest', (t, c) => { c.environment.splice(2, 1); }, 'OSRA_AI_RELEASE_SHA256: missing'],
  ['staging bucket', (t, c) => { c.environment[4].value = 'osra-staging-qa-model-archives-000000000000'; }, 'OSRA_AI_RELEASE_BUCKET: must be'],
  ['staging setting', (t, c) => { c.environment.push({ name: 'OSRA_STAGING_QA_ENGINE', value: 'bedrock' }); }, 'OSRA_STAGING_QA_ENGINE: not allowed'],
  ['provider address', (t, c) => { c.environment.push({ name: 'BEDROCK_URL', value: 'x' }); }, 'BEDROCK_URL: not allowed'],
  ['moving image tag', (t, c) => { c.image = c.image.replace(/@.*/, ':latest'); }, 'image:'],
  ['another task role', (t) => { t.taskRoleArn = 'arn:aws:iam::000000000000:role/osra-production-api-task'; }, 'taskRoleArn:'],
  ['liveness as the health check', (t, c) => { c.healthCheck.command[3] = "urlopen('http://localhost:8000/health')"; }, 'healthCheck:'],
  ['a secret', (t, c) => { c.secrets = [{ name: 'X', valueFrom: 'y' }]; }, 'secrets:'],
  ['no approval', (t, c) => { c.environment.splice(3, 1); }, 'OSRA_AI_APPROVAL_SHA256: missing'],
  ['a digest of another record', (t, c) => { c.environment[2].value = 'b'.repeat(64); }, 'OSRA_AI_RELEASE_SHA256: not the digest'],
  ['a record that is not in the checkout', () => {}, 'OSRA_AI_RELEASE: release-1.json is not in', { record: null }],
  ['no approval file given', () => {}, 'approval: not given', { approval: null }],
  ['another approval file', (t, c) => { c.environment[3].value = 'b'.repeat(64); }, 'OSRA_AI_APPROVAL_SHA256: not the digest'],
  ['another image with the same record', (t, c) => { c.image = `${AI_IMAGE}@sha256:${'d'.repeat(64)}`; }, 'approval: given for something else than this task (image_digest)'],
  ...[
    ['another record', { subject: { release_sha256: 'd'.repeat(64) } }, 'approval: given for something else than this task (release_sha256)'],
    ['another platform', { subject: { platform: 'linux/arm64' } }, 'approval: given for something else than this task (platform)'],
    ['the proof environment', { subject: { environment: 'proof' } }, 'approval: given for something else than this task (environment)'],
    ['no source commit', { subject: { source_commit: null } }, 'approval: given for something else than this task (source_commit)'],
    ['a subject that was changed', { subject_sha256: 'd'.repeat(64) }, 'approval: schema or subject_sha256'],
    ['one review used four times', { reviews: Object.fromEntries(AI_REVIEWS.map((role) => [role, aiReviews.security_review])) }, 'approval: needs four different'],
    ['a missing review', { reviews: { ...aiReviews, bureau_review: undefined } }, 'approval: needs four different'],
    ['a review elsewhere', { reviews: { ...aiReviews, bureau_review: 'https://example.test/#issuecomment-9' } }, 'approval: needs four different'],
  ].map(([name, change, expected]) => {
    const approval = aiApproval(change);
    return [`approval with ${name}`, (t, c) => { c.environment[3].value = digestOf(approval); }, expected, { approval }];
  }),
];

// ── --source: every variable the API reads is classified above ──────────────────────────────────────────

function walk(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const p = pathMod.join(dir, e.name);
    return e.isDirectory() ? walk(p) : p.endsWith('.ts') ? [p] : [];
  });
}

/** `const NAME_ENV = "VARIABLE"` declarations: the constants a bracket read may go through. */
export function stringConstantsIn(sourceText) {
  const constants = new Map();
  for (const m of sourceText.matchAll(/\bconst\s+([A-Za-z_$][\w$]*)\s*(?::\s*string\s*)?=\s*(["'])([A-Z][A-Z0-9_]+)\2/g)) constants.set(m[1], m[3]);
  return constants;
}

/**
 * Bracket reads, `env["X"]` and `env[SOME_CONSTANT]`. A constant is resolved through `constants`; a read that
 * cannot be resolved (a computed name, a constant this cannot find) is returned so `--source` fails on it
 * instead of passing a variable it never saw.
 */
export function bracketReads(sourceText, constants = stringConstantsIn(sourceText)) {
  const names = new Set();
  const unresolved = [];
  for (const m of sourceText.matchAll(/\b(?:process\.env|env|envVars)\s*\[\s*([^\]]*?)\s*\]/g)) {
    const literal = /^(["'`])([A-Z][A-Z0-9_]+)\1$/.exec(m[1]);
    if (literal) names.add(literal[2]);
    else if (constants.has(m[1])) names.add(constants.get(m[1]));
    else unresolved.push(m[0]);
  }
  return { names, unresolved };
}

/** Names read as `env.X`, `process.env.X`, `envVars.X` or destructured from one of those. */
export function variablesReadBy(sourceText) {
  const names = new Set();
  for (const m of sourceText.matchAll(/\b(?:process\.env|env|envVars)\.([A-Z][A-Z0-9_]+)\b/g)) names.add(m[1]);
  for (const m of sourceText.matchAll(/\{([^{}]+)\}\s*=\s*(?:process\.env|env|envVars)\b/g)) {
    for (const part of m[1].split(',')) {
      const name = part.split(':')[0].trim();
      if (/^[A-Z][A-Z0-9_]+$/.test(name)) names.add(name);
    }
  }
  return names;
}

function checkSource(root = 'services/api/src') {
  const read = new Set();
  const unresolved = [];
  const texts = walk(root).map((file) => [file, fs.readFileSync(file, 'utf8')]);
  // A constant may be declared in one file and used in another, so they are collected across the tree first.
  const constants = new Map(texts.flatMap(([, text]) => [...stringConstantsIn(text)]));
  for (const [file, text] of texts) {
    for (const n of variablesReadBy(text)) read.add(n);
    const brackets = bracketReads(text, constants);
    for (const n of brackets.names) read.add(n);
    for (const u of brackets.unresolved) unresolved.push(`${pathMod.relative(root, file)}: ${u}`);
  }
  const unclassified = [...read].filter((n) => !KNOWN.has(n)).sort();
  return { read, unclassified, unresolved };
}

// ── --selftest ───────────────────────────────────────────────────────────────────────────────────────────

const ARN = 'arn:aws:secretsmanager:eu-central-1:000000000000:secret:osra-production/';
function goodTask() {
  return {
    taskDefinition: {
      family: 'osra-production-api',
      taskDefinitionArn: 'arn:aws:ecs:eu-central-1:000000000000:task-definition/osra-production-api:1',
      executionRoleArn: 'arn:aws:iam::000000000000:role/osra-production-api-execution',
      taskRoleArn: 'arn:aws:iam::000000000000:role/osra-production-api-task',
      containerDefinitions: [{
        name: 'api',
        image: `000000000000.dkr.ecr.eu-central-1.amazonaws.com/osra-production/api:${'a'.repeat(40)}`,
        environment: [
          { name: 'NODE_ENV', value: 'production' },
          { name: 'PORT', value: '3000' },
          { name: 'LOG_LEVEL', value: 'info' },
          { name: 'TRUST_PROXY', value: '1' },
          { name: 'REDIS_URL', value: 'rediss://cache.example.internal:6379' },
          { name: 'CORS_ORIGIN', value: 'https://app.osratech.com' },
          { name: 'DATABASE_TLS_VERIFY', value: 'required' },
          { name: 'EMAIL_PROVIDER', value: 'ses' },
          { name: 'EMAIL_FROM', value: 'no-reply@osratech.com' },
          { name: 'APP_PUBLIC_URL', value: 'https://app.osratech.com' },
          { name: 'SIGNUP_ALLOWED_SHA256', value: `${'a'.repeat(64)},${'b'.repeat(64)}` },
          { name: 'APNS_KEY_ID', value: 'x' }, { name: 'APNS_TEAM_ID', value: 'x' }, { name: 'APNS_BUNDLE_ID', value: 'x' },
          { name: 'PLAY_PACKAGE_NAME', value: 'x' }, { name: 'PLAY_WIF_PROVIDER', value: 'projects/1/locations/global/workloadIdentityPools/p/providers/aws' },
          { name: 'PLAY_SERVICE_ACCOUNT_EMAIL', value: 'x@y.iam.gserviceaccount.com' },
          { name: 'PLAY_RTDN_AUDIENCE', value: 'x' }, { name: 'PLAY_RTDN_SERVICE_ACCOUNT_EMAIL', value: 'x' },
          { name: 'APPLE_IAP_BUNDLE_ID', value: 'x' }, { name: 'APPLE_IAP_APP_ID', value: '1234567890' },
        ],
        secrets: ['DATABASE_URL', 'JWT_SECRET', 'VAULT_KEY', 'INTERNAL_HMAC_SECRET', 'APNS_KEY_P8', 'FCM_SERVICE_ACCOUNT_JSON']
          .map((name) => ({ name, valueFrom: `${ARN}${name.toLowerCase()}` })),
        logConfiguration: { logDriver: 'awslogs' },
      }],
    },
  };
}

function selftest() {
  const api = (t) => t.taskDefinition.containerDefinitions[0];
  const setEnv = (t, name, value) => {
    const e = api(t).environment.find((x) => x.name === name);
    if (e) e.value = value; else api(t).environment.push({ name, value });
  };
  const dropEnv = (t, name) => { api(t).environment = api(t).environment.filter((x) => x.name !== name); };
  const dropSecret = (t, name) => { api(t).secrets = api(t).secrets.filter((x) => x.name !== name); };

  /** [label, mutation, text the one finding must contain] — each fixture differs from the good one by one thing. */
  const cases = [
    ['NODE_ENV=development', (t) => setEnv(t, 'NODE_ENV', 'development'), 'NODE_ENV: must be "production"'],
    ['any-origin switch', (t) => setEnv(t, 'CORS_ALLOW_ANY_ORIGIN', '1'), 'CORS_ALLOW_ANY_ORIGIN: not allowed'],
    ['wildcard origin', (t) => setEnv(t, 'CORS_ORIGIN', '*'), 'CORS_ORIGIN: 1 origin(s)'],
    ['http origin', (t) => setEnv(t, 'CORS_ORIGIN', 'https://app.osratech.com,http://app.osratech.com'), 'CORS_ORIGIN: 1 origin(s)'],
    ['the payment pause switched on', (t) => { api(t).environment.push({ name: 'PLAN_PAUSE_ENABLED', value: 'true' }); }, 'PLAN_PAUSE_ENABLED: not allowed'],
    ['the App Store key in the API', (t) => api(t).secrets.push({ name: 'APPLE_IAP_KEY_P8', valueFrom: `${ARN}apple` }), 'APPLE_IAP_KEY_P8: not allowed'],
    ['demo seed password', (t) => api(t).secrets.push({ name: 'SEED_DEMO_PASSWORD', valueFrom: `${ARN}demo` }), 'SEED_DEMO_PASSWORD: not allowed'],
    ['schema check skipped', (t) => setEnv(t, 'SKIP_PRISMA_SYNC_CHECK', '1'), 'SKIP_PRISMA_SYNC_CHECK: not allowed'],
    ['legacy signature', (t) => setEnv(t, 'INTERNAL_SIGNING_ALLOW_V1', '0'), 'INTERNAL_SIGNING_ALLOW_V1: not allowed'],
    ['idle counter', (t) => setEnv(t, 'IDLE_BUDGET_COUNTING', '1'), 'IDLE_BUDGET_COUNTING: not allowed'],
    ['debug logging', (t) => setEnv(t, 'LOG_LEVEL', 'debug'), 'LOG_LEVEL: must be info'],
    ['load shedding off', (t) => setEnv(t, 'LOAD_SHED_MAX_IN_FLIGHT', '0'), 'LOAD_SHED_MAX_IN_FLIGHT: requests in flight'],
    ['load shedding too high', (t) => setEnv(t, 'LOAD_SHED_MAX_IN_FLIGHT', '9999'), 'LOAD_SHED_MAX_IN_FLIGHT: requests in flight'],
    ['waiting for commands', (t) => setEnv(t, 'COMMAND_WAIT_MAX_OPEN', '500'), 'COMMAND_WAIT_MAX_OPEN: waiting for commands stays off'],
    ['restore record in another bucket', (t) => setEnv(t, 'RESTORE_RECORD_BUCKET', 'osra-staging-restore-record'), "RESTORE_RECORD_BUCKET: must be production's own bucket"],
    ['restore word with a space', (t) => setEnv(t, 'RESTORE_ID', 'two words'), 'RESTORE_ID: a new word'],
    ['TRUST_PROXY=true', (t) => setEnv(t, 'TRUST_PROXY', 'true'), 'TRUST_PROXY: must be exactly 1'],
    ['TRUST_PROXY=9', (t) => setEnv(t, 'TRUST_PROXY', '9'), 'TRUST_PROXY: must be exactly 1'],
    ['database TLS switch missing', (t) => dropEnv(t, 'DATABASE_TLS_VERIFY'), 'DATABASE_TLS_VERIFY: missing'],
    ['database TLS switch misspelt', (t) => setEnv(t, 'DATABASE_TLS_VERIFY', 'require'), 'DATABASE_TLS_VERIFY: must be "required"'],
    ['plaintext cache', (t) => setEnv(t, 'REDIS_URL', 'redis://cache.example.internal:6379'), 'REDIS_URL: must be rediss://'],
    ['cache credential in plain value', (t) => setEnv(t, 'REDIS_URL', 'rediss://:token@cache.example.internal:6379'), 'REDIS_URL: carries a credential'],
    ['cache address missing', (t) => dropEnv(t, 'REDIS_URL'), 'REDIS_URL: missing'],
    ['JWT secret as plain value', (t) => { dropSecret(t, 'JWT_SECRET'); setEnv(t, 'JWT_SECRET', 'x'); }, 'JWT_SECRET: is a plain environment value'],
    ['database URL as plain value', (t) => { dropSecret(t, 'DATABASE_URL'); setEnv(t, 'DATABASE_URL', 'x'); }, 'DATABASE_URL: is a plain environment value'],
    ['vault key missing', (t) => dropSecret(t, 'VAULT_KEY'), 'VAULT_KEY: missing'],
    ['service secret missing', (t) => dropSecret(t, 'INTERNAL_HMAC_SECRET'), 'INTERNAL_HMAC_SECRET: missing'],
    ['secret from another region', (t) => { api(t).secrets[0].valueFrom = api(t).secrets[0].valueFrom.replace('eu-central-1', 'eu-north-1'); }, 'DATABASE_URL: its secret is not'],
    ['no mail provider', (t) => dropEnv(t, 'EMAIL_PROVIDER'), 'EMAIL_PROVIDER: missing'],
    ['nobody said who may sign up', (t) => dropEnv(t, 'SIGNUP_ALLOWED_SHA256'), 'SIGNUP_ALLOWED_SHA256: missing'],
    ['an address instead of its digest in the sign-up list', (t) => setEnv(t, 'SIGNUP_ALLOWED_SHA256', 'someone@example.test'), 'SIGNUP_ALLOWED_SHA256: must be "open" or'],
    ['sign-up opened with a misspelt word', (t) => setEnv(t, 'SIGNUP_ALLOWED_SHA256', 'Open'), 'SIGNUP_ALLOWED_SHA256: must be "open" or'],
    ['links to localhost', (t) => setEnv(t, 'APP_PUBLIC_URL', 'http://localhost:3000'), 'APP_PUBLIC_URL: must be the public'],
    ['internet retry advertisement malformed', (t) => setEnv(t, 'INTERNET_CONDITIONAL_RETRY_ADVERTISE', 'true'), 'INTERNET_CONDITIONAL_RETRY_ADVERTISE: must be "0" or "1"'],
    ['internet retry reject-all malformed', (t) => setEnv(t, 'INTERNET_CONDITIONAL_RETRY_REJECT_ALL', 'yes'), 'INTERNET_CONDITIONAL_RETRY_REJECT_ALL: must be "0" or "1"'],
    ['sandbox push', (t) => setEnv(t, 'APNS_ENV', 'sandbox'), 'APNS_ENV: must be "production"'],
    ['scorer without the accepted identity', (t) => setEnv(t, 'AI_ENGINE_URL', 'http://ai.osra.internal:8000'), 'AI_ENGINE_URL and OSRA_AI_ACCEPTED_CONFIG_SHA256: set both'],
    ['open list of accepted identities', (t) => { setEnv(t, 'AI_ENGINE_URL', 'http://ai.osra.internal:8000'); setEnv(t, 'OSRA_AI_ACCEPTED_CONFIG_SHA256', ['a', 'b', 'c'].map((c) => c.repeat(64)).join(',')); }, 'OSRA_AI_ACCEPTED_CONFIG_SHA256: one or two'],
    ['public scorer address', (t) => { setEnv(t, 'AI_ENGINE_URL', 'https://api.example.com'); setEnv(t, 'OSRA_AI_ACCEPTED_CONFIG_SHA256', 'a'.repeat(64)); }, 'AI_ENGINE_URL: must be the private'],
    ...['OSRA_OWN_MODEL_REGION', 'OSRA_STAGING_AI_ALL_CHILDREN', 'OSRA_STAGING_AI_FAMILY_DAILY_CAP', 'OSRA_STAGING_AI_GLOBAL_DAILY_CAP']
      .map((name) => [`consented staging setting ${name} forbidden in production`, (t) => setEnv(t, name, '0'), `${name}: not allowed`]),
    ['AI-training opt-in switch even when off', (t) => setEnv(t, 'CONSENT_AI_IMPROVEMENT_VISIBLE', 'false'), 'CONSENT_AI_IMPROVEMENT_VISIBLE: not allowed'],
    ['staging QA switch even when disabled', (t) => setEnv(t, 'OSRA_STAGING_QA_ANALYZER_ENABLED', '0'), 'OSRA_STAGING_QA_ANALYZER_ENABLED: not allowed'],
    ['staging QA Android sources', (t) => setEnv(t, 'OSRA_STAGING_QA_ANDROID_SOURCES', '1'), 'OSRA_STAGING_QA_ANDROID_SOURCES: not allowed'],
    ['staging QA screen app allowlist', (t) => setEnv(t, 'OSRA_STAGING_QA_SCREEN_APPS', 'com.whatsapp'), 'OSRA_STAGING_QA_SCREEN_APPS: not allowed'],
    ['staging QA provider selection', (t) => setEnv(t, 'OSRA_STAGING_QA_ENGINE', 'both'), 'OSRA_STAGING_QA_ENGINE: not allowed'],
    ['staging QA French hybrid second-look switch even when off', (t) => setEnv(t, 'OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED', '0'), 'OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED: not allowed'],
    ['staging QA exploratory switch', (t) => setEnv(t, 'OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT', '1'), 'OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: not allowed'],
    ['location kept too long', (t) => setEnv(t, 'LOCATION_RETENTION_DAYS', '365'), 'LOCATION_RETENTION_DAYS: location history'],
    ['daily totals kept too long', (t) => setEnv(t, 'ROLLUP_RETENTION_DAYS', '1000'), 'ROLLUP_RETENTION_DAYS: daily totals'],
    ['alerts kept too long', (t) => setEnv(t, 'ALERT_RETENTION_DAYS', '730'), 'ALERT_RETENTION_DAYS: alerts are kept'],
    ['activity kept too long', (t) => setEnv(t, 'RETENTION_DAYS', '180'), 'RETENTION_DAYS: activity is kept'],
    ['unknown variable', (t) => setEnv(t, 'DEBUG', '*'), 'DEBUG: unknown variable'],
    ['moving image tag', (t) => { api(t).image = api(t).image.replace(/:[0-9a-f]{40}$/, ':latest'); }, 'image: not pinned'],
    ['version-shaped tag', (t) => { api(t).image = api(t).image.replace(/:[0-9a-f]{40}$/, ':1.4.0'); }, 'image: not pinned'],
    ['a sha cut to 7 characters', (t) => { api(t).image = api(t).image.replace(/:[0-9a-f]{40}$/, ':abcdef0'); }, 'image: not pinned'],
    ['staging image', (t) => { api(t).image = api(t).image.replace('osra-production', 'osra-staging'); }, 'image: not from the osra-production/api'],
    ['command override', (t) => { api(t).command = ['sh', '-c', 'node dist/server.js']; }, 'command or entryPoint'],
    ['root user', (t) => { api(t).user = '0'; }, 'runs as root'],
    ['no log driver', (t) => { delete api(t).logConfiguration; }, 'logConfiguration: not awslogs'],
    ['a second container', (t) => { t.taskDefinition.containerDefinitions.push({ name: 'sidecar' }); }, '2 containers'],
    ...['NODE_ENV', 'DATABASE_TLS_VERIFY', 'CORS_ORIGIN', 'TRUST_PROXY', 'EMAIL_PROVIDER', 'LOG_LEVEL'].map((name) => [
      `${name} moved into secrets`,
      (t) => { dropEnv(t, name); api(t).secrets.push({ name, valueFrom: `${ARN}${name.toLowerCase()}` }); },
      `${name}: is a secrets entry, so its value cannot be checked`,
    ]),
    ['a retention setting given as a secret', (t) => api(t).secrets.push({ name: 'RETENTION_DAYS', valueFrom: `${ARN}retention` }), 'RETENTION_DAYS: is a secrets entry'],
    ['a launch setting given as a secret', (t) => { dropEnv(t, 'PLAY_PACKAGE_NAME'); api(t).secrets.push({ name: 'PLAY_PACKAGE_NAME', valueFrom: `${ARN}play` }); }, 'PLAY_PACKAGE_NAME: is a secrets entry'],
    ['variables from a file in S3', (t) => { api(t).environmentFiles = [{ type: 's3', value: 'arn:aws:s3:::bucket/prod.env' }]; }, 'environmentFiles: variables loaded from a file'],
    ['a volume over the certificates', (t) => { t.taskDefinition.volumes = [{ name: 'certs' }]; api(t).mountPoints = [{ sourceVolume: 'certs', containerPath: '/app/certs' }]; }, 'volumes: a volume or mount point'],
    ['a mount point alone', (t) => { api(t).mountPoints = [{ sourceVolume: 'x', containerPath: '/app/certs' }]; }, 'volumes: a volume or mount point'],
    ['volumes from another container', (t) => { api(t).volumesFrom = [{ sourceContainer: 'other' }]; }, 'volumes: a volume or mount point'],
    ['another task role', (t) => { t.taskDefinition.taskRoleArn = 'arn:aws:iam::000000000000:role/anything'; }, 'taskRoleArn: not osra-production-api-task'],
    ['a longer role name', (t) => { t.taskDefinition.taskRoleArn += '-admin'; }, 'taskRoleArn: not osra-production-api-task'],
    ['no task role', (t) => { delete t.taskDefinition.taskRoleArn; }, 'taskRoleArn: missing'],
    ['a task role in another account', (t) => { t.taskDefinition.taskRoleArn = 'arn:aws:iam::111111111111:role/osra-production-api-task'; }, 'taskRoleArn: in a different AWS account'],
    ['a secret in another account', (t) => { api(t).secrets[1].valueFrom = api(t).secrets[1].valueFrom.replace('000000000000', '111111111111'); }, 'JWT_SECRET: its secret is in a different AWS account'],
    ['an image from another account', (t) => { api(t).image = api(t).image.replace('000000000000', '111111111111'); }, 'image: from a different AWS account'],
    ['an execution role in another account', (t) => { t.taskDefinition.executionRoleArn = 'arn:aws:iam::111111111111:role/x'; }, 'executionRoleArn: in a different AWS account'],
    ['no task definition ARN', (t) => { delete t.taskDefinition.taskDefinitionArn; }, 'taskDefinitionArn: missing'],
    ['a task definition in another region', (t) => { t.taskDefinition.taskDefinitionArn = t.taskDefinition.taskDefinitionArn.replace('eu-central-1', 'eu-north-1'); }, 'taskDefinitionArn: not in eu-central-1'],
    ['added Linux capabilities', (t) => { api(t).linuxParameters = { capabilities: { add: ['SYS_PTRACE'] } }; }, 'Linux capabilities added'],
    ['a non-essential only container', (t) => { api(t).essential = false; }, 'essential is false'],
    ['the device-silence test override', (t) => setEnv(t, 'DEVICE_SILENT_ALLOW_TIGHT', '1'), 'DEVICE_SILENT_ALLOW_TIGHT: not allowed'],
    ['the site-name switch before the notice is live', (t) => setEnv(t, 'SITE_NAMES_ENABLED', 'true'), 'SITE_NAMES_ENABLED: not allowed'],
    ['message previews before the signed wording is online', (t) => setEnv(t, 'INCOMING_PREVIEWS_ENABLED', 'true'), 'INCOMING_PREVIEWS_ENABLED: not allowed'],
    ['Ask for help messages before the Parent app has them', (t) => setEnv(t, 'HELP_REQUESTS_ENABLED', '1'), 'HELP_REQUESTS_ENABLED: not allowed'],
    ['the free trial before the pause', (t) => setEnv(t, 'FREE_TRIAL', 'own'), 'FREE_TRIAL: not allowed'],
    ['a plan before the first device, before the trial is on', (t) => setEnv(t, 'PAIRING_NEEDS_PLAN', 'true'), 'PAIRING_NEEDS_PLAN: not allowed'],
    ['the v2 activity upload before its privacy review', (t) => setEnv(t, 'ACTIVITY_V2_ENABLED', '1'), 'ACTIVITY_V2_ENABLED: not allowed'],
    ['repeats of a critical alert before the test with a real phone', (t) => setEnv(t, 'CRITICAL_REPEAT_ENABLED', '1'), 'CRITICAL_REPEAT_ENABLED: not allowed'],
    ['suggestive site alerts before the disclosure review', (t) => setEnv(t, 'SUGGESTIVE_SITE_ALERTS_ENABLED', 'true'), 'SUGGESTIVE_SITE_ALERTS_ENABLED: not allowed'],
    ['iPhone push key missing at launch', (t) => dropSecret(t, 'APNS_KEY_P8'), 'APNS_KEY_P8: missing (needed at launch'],
    ['Apple app id missing at launch', (t) => dropEnv(t, 'APPLE_IAP_APP_ID'), 'APPLE_IAP_APP_ID: missing (needed at launch'],
    ['Apple app id that is not a number', (t) => { dropEnv(t, 'APPLE_IAP_APP_ID'); api(t).environment.push({ name: 'APPLE_IAP_APP_ID', value: 'com.osratech.parent' }); }, 'APPLE_IAP_APP_ID: must be the numeric Apple ID'],
    ['Apple sandbox switch with another value', (t) => { api(t).environment.push({ name: 'APPLE_IAP_ALLOW_SANDBOX', value: 'yes' }); }, 'APPLE_IAP_ALLOW_SANDBOX: must be "true" or "false"'],
    ['a Play provider that is not one', (t) => { dropEnv(t, 'PLAY_WIF_PROVIDER'); api(t).environment.push({ name: 'PLAY_WIF_PROVIDER', value: 'aws' }); }, 'PLAY_WIF_PROVIDER: must be a workload identity provider'],
    ['a Play account that is a person', (t) => { dropEnv(t, 'PLAY_SERVICE_ACCOUNT_EMAIL'); api(t).environment.push({ name: 'PLAY_SERVICE_ACCOUNT_EMAIL', value: 'a@example.com' }); }, 'PLAY_SERVICE_ACCOUNT_EMAIL: must be a Google service account'],
    ['Play package missing at launch', (t) => dropEnv(t, 'PLAY_PACKAGE_NAME'), 'PLAY_PACKAGE_NAME: missing (needed at launch'],
    ['staging email-verification fixture switch even when false', (t) => setEnv(t, 'STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED', 'false'), 'STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED: not allowed'],
    ['staging own-model switch forbidden in production', (t) => setEnv(t, 'OSRA_STAGING_QA_OWN_MODEL_ENABLED', '1'), 'OSRA_STAGING_QA_OWN_MODEL_ENABLED: not allowed'],
    ['start without the service credential forbidden in production', (t) => setEnv(t, 'OSRA_NO_SERVICE_CREDENTIAL', '1'), 'OSRA_NO_SERVICE_CREDENTIAL: not allowed'],
    ['load-test rate limit forbidden in production', (t) => setEnv(t, 'RATE_LIMIT_GLOBAL_MAX', '1000000'), 'RATE_LIMIT_GLOBAL_MAX: not allowed'],
    ['push-per-message switch forbidden in production, even as false', (t) => setEnv(t, 'SOCIAL_ALERT_PUSH_EVERY_MESSAGE', 'false'), 'SOCIAL_ALERT_PUSH_EVERY_MESSAGE: not allowed'],
    ['message context switch forbidden in production, even as false', (t) => setEnv(t, 'SOCIAL_MESSAGE_CONTEXT_ENABLED', 'false'), 'SOCIAL_MESSAGE_CONTEXT_ENABLED: not allowed'],
    ['seen-lines switch forbidden in production, even as false', (t) => setEnv(t, 'SUMMARY_SKIPS_SEEN_LINES_ENABLED', 'false'), 'SUMMARY_SKIPS_SEEN_LINES_ENABLED: not allowed'],
    ['first-push budget out of range', (t) => setEnv(t, 'SOCIAL_ALERT_FIRST_PUSHES', '50'), 'SOCIAL_ALERT_FIRST_PUSHES: first pushes per child and app'],
    ['summary cadence out of range', (t) => setEnv(t, 'SOCIAL_ALERT_SUMMARY_MINUTES', '0'), 'SOCIAL_ALERT_SUMMARY_MINUTES: grouped summary every'],
    ['training batch switched on', (t) => setEnv(t, 'TRAINING_BATCH_ENABLED', 'true'), 'TRAINING_BATCH_ENABLED: must be "false" or left out'],
    ['training batch switch not boolean string', (t) => setEnv(t, 'TRAINING_BATCH_ENABLED', '1'), 'TRAINING_BATCH_ENABLED: must be "false" or left out'],
    ['training batch threshold below 2,000 floor', (t) => setEnv(t, 'TRAINING_BATCH_MIN_VOTES', '1999'), 'TRAINING_BATCH_MIN_VOTES: production training batches require at least 2,000'],
    ['training batch day of month out of range', (t) => setEnv(t, 'TRAINING_BATCH_DAY_OF_MONTH', '29'), 'TRAINING_BATCH_DAY_OF_MONTH: monthly training batch day of month'],
    ['training batch hour out of range', (t) => setEnv(t, 'TRAINING_BATCH_HOUR_UTC', '24'), 'TRAINING_BATCH_HOUR_UTC: monthly training batch hour'],
    ['training batch output dir traversal', (t) => setEnv(t, 'TRAINING_BATCH_OUTPUT_DIR', '/var/../tmp/batches'), 'TRAINING_BATCH_OUTPUT_DIR: must be a normalized absolute path'],
    ['SOS critical alerts flag invalid', (t) => setEnv(t, 'APNS_CRITICAL_ALERTS_ENABLED', 'yes'), 'APNS_CRITICAL_ALERTS_ENABLED: must be "true" or "false"'],
    ['SMS code HMAC secret in plain env', (t) => setEnv(t, 'SMS_CODE_HMAC_SECRET', 'plain-secret'), 'SMS_CODE_HMAC_SECRET: is a plain environment value'],
    ['SMS provider unknown', (t) => setEnv(t, 'SMS_PROVIDER', 'twilio'), 'SMS_PROVIDER: must be "disabled", "sns" or "aws"'],
    ['SMS staging email mirror forbidden in production', (t) => setEnv(t, 'OSRA_STAGING_SMS_EMAIL_MIRROR', '{}'), 'OSRA_STAGING_SMS_EMAIL_MIRROR: not allowed'],
    ['AWS SMS region outside EU', (t) => setEnv(t, 'AWS_SMS_REGION', 'us-east-1'), 'AWS_SMS_REGION: production SMS region must be an EU region'],
    ['AWS SMS max price out of range', (t) => setEnv(t, 'AWS_SMS_MAX_PRICE', '99'), 'AWS_SMS_MAX_PRICE: AWS SMS max price per message'],
    ['SOS SMS switch invalid', (t) => setEnv(t, 'SOS_SMS_ENABLED', 'yes'), 'SOS_SMS_ENABLED: must be "true" or "false"'],
    ['SOS SMS hourly cap out of range', (t) => setEnv(t, 'SOS_SMS_HOURLY_CAP_PER_FAMILY', '999'), 'SOS_SMS_HOURLY_CAP_PER_FAMILY: per-family hourly SOS SMS cap'],
    ['SOS reminder interval out of range', (t) => setEnv(t, 'SOS_REMINDER_INTERVAL_SECONDS', '5'), 'SOS_REMINDER_INTERVAL_SECONDS: SOS reminder cadence'],
    ['SOS reminder window out of range', (t) => setEnv(t, 'SOS_REMINDER_MAX_WINDOW_MINUTES', '1441'), 'SOS_REMINDER_MAX_WINDOW_MINUTES: SOS reminder max window'],
    ['SOS reminder attempts out of range', (t) => setEnv(t, 'SOS_REMINDER_MAX_ATTEMPTS', '0'), 'SOS_REMINDER_MAX_ATTEMPTS: SOS reminder max attempts'],
    ['SMS allowed countries malformed', (t) => setEnv(t, 'SMS_ALLOWED_COUNTRIES', '971'), 'SMS_ALLOWED_COUNTRIES: comma-separated ISO-2 country codes'],
    ['SMS 2FA parent daily cap out of range', (t) => setEnv(t, 'SMS_2FA_PARENT_DAILY_CAP', '99'), 'SMS_2FA_PARENT_DAILY_CAP: per-parent daily SMS 2FA cap'],
    ['SMS 2FA global daily cap out of range', (t) => setEnv(t, 'SMS_2FA_GLOBAL_DAILY_CAP', '0'), 'SMS_2FA_GLOBAL_DAILY_CAP: global daily SMS 2FA cap'],
    ['SMS 2FA spike threshold out of range', (t) => setEnv(t, 'SMS_2FA_SPIKE_THRESHOLD', '1'), 'SMS_2FA_SPIKE_THRESHOLD: SMS 2FA spike threshold'],
    ['SMS 2FA account attempt budget out of range', (t) => setEnv(t, 'SMS_2FA_ACCOUNT_MAX_ATTEMPTS', '2'), 'SMS_2FA_ACCOUNT_MAX_ATTEMPTS: account-wide SMS 2FA attempt budget'],
    ['Approval 1 switch forbidden in production (even when true)', (t) => setEnv(t, 'CONSENT_APPROVAL1_ENABLED', 'true'), 'CONSENT_APPROVAL1_ENABLED: not allowed'],
    ['WhatsApp mock allowlist forbidden in production', (t) => setEnv(t, 'OSRA_STAGING_WHATSAPP_MOCK_NUMBERS', '+971501234567'), 'OSRA_STAGING_WHATSAPP_MOCK_NUMBERS: not allowed'],
    ['WhatsApp mock provider forbidden in production', (t) => setEnv(t, 'WHATSAPP_PROVIDER', 'mock'), 'WHATSAPP_PROVIDER: must be "disabled" or "aws" in production'],
    ['WhatsApp region outside EU', (t) => setEnv(t, 'AWS_WHATSAPP_REGION', 'us-east-1'), 'AWS_WHATSAPP_REGION: production WhatsApp region must be an EU region'],
    ['WhatsApp AWS provider without explicit AWS_WHATSAPP_REGION', (t) => setEnv(t, 'WHATSAPP_PROVIDER', 'aws'), 'AWS_WHATSAPP_REGION: required when WHATSAPP_PROVIDER is "aws"'],
    ['OTP channel unknown', (t) => setEnv(t, 'OTP_CHANNEL', 'telegram'), 'OTP_CHANNEL: must be "whatsapp" or "sms"'],
    ['OTP per-number daily cap out of range', (t) => setEnv(t, 'OTP_PHONE_DAILY_CAP', '99'), 'OTP_PHONE_DAILY_CAP: per-number daily OTP cap'],
    ['store listener switch malformed', (t) => setEnv(t, 'OSRA_STORE_LISTENER_RELEASED', 'true'), 'OSRA_STORE_LISTENER_RELEASED: must be "0" or "1"'],
    ['Full Android latest build not a positive integer', (t) => setEnv(t, 'FULL_ANDROID_LATEST_BUILD', '0'), 'FULL_ANDROID_LATEST_BUILD: latest Child Full Android versionCode'],
    ['Full Android latest releasedAt not an ISO timestamp', (t) => setEnv(t, 'FULL_ANDROID_LATEST_RELEASED_AT', 'not-a-date'), 'FULL_ANDROID_LATEST_RELEASED_AT: latest Child Full Android release timestamp'],
  ];

  let failed = 0;
  const say = (ok, text) => { if (!ok) failed += 1; console.log(`${ok ? 'ok  ' : 'FAIL'} ${text}`); };

  const clean = checkTaskDefinition(goodTask());
  say(clean.findings.length === 0 && clean.pending.length === 0, `the good fixture is clean${clean.findings.length ? `: ${clean.findings.join(' | ')}` : ''}`);
  for (const [label, ref] of [['a 12-character sha tag', `:${'b'.repeat(12)}`], ['a digest', `@sha256:${'c'.repeat(64)}`]]) {
    const t = goodTask();
    api(t).image = api(t).image.replace(/:[0-9a-f]{40}$/, ref);
    say(checkTaskDefinition(t).findings.length === 0, `${label} is accepted`);
  }

  for (const [label, mutate, expected] of cases) {
    const t = goodTask();
    mutate(t);
    const { findings } = checkTaskDefinition(t);
    const hit = findings.filter((f) => f.includes(expected));
    // Exactly one finding, and it is the expected one: a rule that also trips a neighbour hides which rule fired.
    say(hit.length === 1 && findings.length === 1, `${label} -> ${findings.length === 1 && hit.length === 1 ? expected : `expected one finding with "${expected}", got ${JSON.stringify(findings)}`}`);
  }

  // On/off switches (#969, #1981): absent (default off), "0" and "1" are the only accepted states.
  for (const name of ['INTERNET_CONDITIONAL_RETRY_ADVERTISE', 'INTERNET_CONDITIONAL_RETRY_REJECT_ALL', 'OSRA_STORE_LISTENER_RELEASED']) {
    const zero = goodTask();
    setEnv(zero, name, '0');
    const one = goodTask();
    setEnv(one, name, '1');
    say(
      checkTaskDefinition(zero).findings.length === 0 && checkTaskDefinition(one).findings.length === 0,
      `${name}: absent, "0" and "1" are accepted`,
    );
  }

  const trainingOff = goodTask();
  setEnv(trainingOff, 'TRAINING_BATCH_ENABLED', 'false');
  const trainingAbsent = goodTask();
  dropEnv(trainingAbsent, 'TRAINING_BATCH_ENABLED');
  say(checkTaskDefinition(trainingOff).findings.length === 0, 'TRAINING_BATCH_ENABLED "false" is accepted');
  say(checkTaskDefinition(trainingAbsent).findings.length === 0, 'TRAINING_BATCH_ENABLED left out is accepted');

  const behindSender = goodTask();
  setEnv(behindSender, 'OSRA_PUSH_SENDER_URL', 'http://exit.osra-production.internal:3128');
  for (const name of ['APNS_KEY_P8', 'FCM_SERVICE_ACCOUNT_JSON']) dropSecret(behindSender, name);
  for (const name of ['APNS_KEY_ID', 'APNS_TEAM_ID', 'APNS_BUNDLE_ID', 'PLAY_WIF_PROVIDER', 'PLAY_SERVICE_ACCOUNT_EMAIL']) dropEnv(behindSender, name);
  say(checkTaskDefinition(behindSender).findings.length === 0, 'an API without push keys and Google sign-in is complete when a push sender holds them');
  setEnv(behindSender, 'OSRA_PUSH_SENDER_URL', 'http://proxy.example.com:3128');
  const outside = checkTaskDefinition(behindSender).findings;
  say(outside.length === 1 && outside[0].startsWith('OSRA_PUSH_SENDER_URL: must be the push sender'), 'a push sender outside the VPC is refused');
  const keyLeft = goodTask();
  setEnv(keyLeft, 'OSRA_PUSH_SENDER_URL', 'http://exit.osra-production.internal:3128');
  const kept = checkTaskDefinition(keyLeft).findings;
  say(kept.length === 7 && kept.every((f) => f.includes('belongs to the push sender only')), 'push keys and Google sign-in left in the API next to a push sender are refused');

  // --pre-launch waives the LAUNCH group and nothing else.
  const pre = goodTask();
  dropSecret(pre, 'APNS_KEY_P8');
  dropEnv(pre, 'PLAY_PACKAGE_NAME');
  setEnv(pre, 'CORS_ALLOW_ANY_ORIGIN', '1');
  const waived = checkTaskDefinition(pre, { preLaunch: true });
  say(waived.pending.length === 2 && waived.findings.length === 1 && waived.findings[0].startsWith('CORS_ALLOW_ANY_ORIGIN'),
    '--pre-launch reports the two launch gaps as pending and still fails the security finding');

  // No value is ever printed.
  const leak = goodTask();
  dropSecret(leak, 'JWT_SECRET');
  setEnv(leak, 'JWT_SECRET', 'VALUE-THAT-MUST-NOT-APPEAR');
  setEnv(leak, 'REDIS_URL', 'rediss://:VALUE-THAT-MUST-NOT-APPEAR@cache.example.internal:6379');
  say(!checkTaskDefinition(leak).findings.join('\n').includes('VALUE-THAT-MUST-NOT-APPEAR'), 'a finding names the variable and never prints its value');

  // The source scan sees each way the API reads a variable.
  const seen = variablesReadBy('const a = process.env.ALPHA_ONE; f(env.BETA_TWO); const { GAMMA_3, DELTA: d } = env; g(envVars.EPSILON);');
  say(['ALPHA_ONE', 'BETA_TWO', 'GAMMA_3', 'DELTA', 'EPSILON'].every((n) => seen.has(n)) && seen.size === 5, 'the source scan finds dotted and destructured reads');

  // ... and the bracket form, through a constant or a literal; a name it cannot resolve is reported, not skipped.
  const br = bracketReads('export const TIGHT_ENV = "ZETA_SIX"; if (env[TIGHT_ENV] === "1") {} f(process.env["ETA_7"]); g(env[name]); h(process.env[`P_${x}`]);');
  say(br.names.has('ZETA_SIX') && br.names.has('ETA_7') && br.names.size === 2, 'the source scan resolves a bracket read through a constant or a literal');
  say(br.unresolved.length === 2, 'a bracket read it cannot resolve is reported');

  // --account pins the account from outside the file.
  const other = checkTaskDefinition(goodTask(), { account: '111111111111' }).findings;
  say(other.some((f) => f.startsWith('taskDefinitionArn: not in the account given')) && other.some((f) => f.startsWith('image: from a different')),
    '--account fails a task definition, and its image, from any other account');
  say(checkTaskDefinition(goodTask(), { account: '000000000000' }).findings.length === 0, '--account accepts the matching account');

  // WhatsApp AWS provider passes when paired with an explicit EU AWS_WHATSAPP_REGION.
  const waOk = goodTask();
  setEnv(waOk, 'OTP_CHANNEL', 'whatsapp');
  setEnv(waOk, 'WHATSAPP_PROVIDER', 'aws');
  setEnv(waOk, 'AWS_WHATSAPP_REGION', 'eu-central-1');
  setEnv(waOk, 'WHATSAPP_ORIGINATION_PHONE_NUMBER_ID', 'phone-number-id-0123456789abcdef');
  say(checkTaskDefinition(waOk).findings.length === 0, 'WHATSAPP_PROVIDER=aws with EU AWS_WHATSAPP_REGION passes');

  // #1691: the enabled template languages must be drawn from the seven the app ships.
  const waLangs = goodTask();
  setEnv(waLangs, 'WHATSAPP_TEMPLATE_LANGS', 'en,ar,fr,id,ms,tr,ur');
  say(checkTaskDefinition(waLangs).findings.length === 0, 'WHATSAPP_TEMPLATE_LANGS with the seven app languages passes');
  setEnv(waLangs, 'WHATSAPP_TEMPLATE_LANGS', 'en,de');
  say(checkTaskDefinition(waLangs).findings.some((f) => f.includes('WHATSAPP_TEMPLATE_LANGS')), 'WHATSAPP_TEMPLATE_LANGS with a language the app does not ship fails');

  const holding = ({ record = AI_RECORD, approval = aiApproval() } = {}) => ({
    readRelease: () => { if (!record) throw new Error('ENOENT'); return record; },
    approval,
  });
  say(checkAiEngineTaskDefinition(goodAiEngineTask(), holding()).findings.length === 0, 'the AI service as Terraform writes it passes');
  for (const [name, change, expected, files] of AI_ENGINE_CASES) {
    const broken = goodAiEngineTask();
    change(broken, broken.containerDefinitions[0]);
    const { findings } = checkAiEngineTaskDefinition(broken, holding(files));
    say(findings.length === 1 && findings[0].startsWith(expected), `AI service: ${name}`);
  }

  console.log(failed === 0 ? `selftest: ${cases.length + 18 + AI_ENGINE_CASES.length} checks pass` : `selftest: ${failed} check(s) FAILED`);
  process.exit(failed === 0 ? 0 : 1);
}

// ── main ─────────────────────────────────────────────────────────────────────────────────────────────────

const argv = process.argv.slice(2);
const ALLOWED_FLAGS = new Set(['--file', '--account', '--approval', '--pre-launch', '--source', '--selftest']);
const fileIndex = argv.indexOf('--file');
const accountIndex = argv.indexOf('--account');
const approvalIndex = argv.indexOf('--approval');
const isValue = (i) => [fileIndex, accountIndex, approvalIndex].some((flag) => flag !== -1 && i === flag + 1);
const unknown = argv.filter((a, i) => !ALLOWED_FLAGS.has(a) && !isValue(i));
// A mistyped flag must not fall through to a run that checks nothing (docs/TESTING.md, `--self-test`).
if (unknown.length > 0) {
  console.error(`check-production-taskdef: unknown argument(s): ${unknown.join(' ')}`);
  process.exit(2);
}

if (argv.includes('--selftest')) {
  selftest();
} else if (argv.includes('--source')) {
  const { read, unclassified, unresolved } = checkSource();
  if (read.size === 0) {
    console.error('check-production-taskdef: found no environment reads under services/api/src; run from the repository root');
    process.exit(2);
  }
  if (unclassified.length > 0) {
    console.error(`check-production-taskdef: the API reads ${unclassified.length} variable(s) this script does not classify: ${unclassified.join(', ')}`);
    console.error('Decide for each whether production requires it, allows it or forbids it, and add it to the matching list.');
    process.exit(1);
  }
  if (unresolved.length > 0) {
    console.error(`check-production-taskdef: ${unresolved.length} environment read(s) by a name this script cannot resolve:`);
    for (const u of unresolved) console.error(`  ${u}`);
    console.error('Read the variable by its name, or through a `const X = "NAME"` this scan can follow, so it can be classified.');
    process.exit(1);
  }
  console.log(`check-production-taskdef: all ${read.size} variables the API reads are classified`);
} else {
  const file = fileIndex === -1 ? null : argv[fileIndex + 1];
  if (!file) {
    console.error('usage: node scripts/check-production-taskdef.mjs --file <describe-task-definition.json> [--account <12 digits>] [--pre-launch] | --source | --selftest');
    process.exit(2);
  }
  const account = accountIndex === -1 ? null : argv[accountIndex + 1];
  if (account !== null && !/^\d{12}$/.test(account ?? '')) {
    console.error('check-production-taskdef: --account takes the 12-digit AWS account number');
    process.exit(2);
  }
  let doc;
  try {
    doc = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (err) {
    console.error(`check-production-taskdef: cannot read ${file}: ${err.code ?? 'not JSON'}`);
    process.exit(2);
  }
  let approval = null;
  if (approvalIndex !== -1) {
    try {
      approval = fs.readFileSync(argv[approvalIndex + 1] ?? '');
    } catch (err) {
      console.error(`check-production-taskdef: cannot read the approval file: ${err.code}`);
      process.exit(2);
    }
  }
  const preLaunch = argv.includes('--pre-launch');
  const task = doc?.taskDefinition ?? doc;
  const { findings, pending } = task?.family === 'osra-production-ai-engine'
    ? checkAiEngineTaskDefinition(doc, { account, approval })
    : checkTaskDefinition(doc, { preLaunch, account });
  console.log(`task definition: ${task?.family ?? '?'}:${task?.revision ?? '?'}`);
  for (const p of pending) console.log(`PENDING  ${p}`);
  for (const f of findings) console.log(`FINDING  ${f}`);
  if (findings.length > 0) {
    console.log(`${findings.length} finding(s). This is not a release configuration.`);
    process.exit(1);
  }
  console.log(pending.length > 0
    ? `no findings; ${pending.length} launch item(s) pending. Safe to run, not yet complete for families.`
    : 'no findings. This is a release configuration.');
}
