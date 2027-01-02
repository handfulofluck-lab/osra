import Fastify, { LogController } from "fastify";
import cors from "@fastify/cors";
import jwt from "@fastify/jwt";
import websocket from "@fastify/websocket";
import { authRoutes } from "./routes/auth.js";
import { blocklistRoutes } from "./routes/blocklists.js";
import { familyRoutes } from "./routes/family.js";
import { deviceRoutes } from "./routes/devices.js";
import { rulesRoutes } from "./routes/rules.js";
import { controlsRoutes } from "./routes/controls.js";
import { alertsRoutes } from "./routes/alerts.js";
import { helpRequestRoutes } from "./routes/helpRequests.js";
import { activityV2Routes } from "./routes/activityV2.js";
import { locationRoutes } from "./routes/location.js";
import { reportsRoutes } from "./routes/reports.js";
import { digestRoutes } from "./routes/digests.js";
import { socialRoutes } from "./routes/social.js";
import { contentRoutes } from "./routes/content.js";
import { inviteRoutes } from "./routes/invites.js";
import { linkPageRoutes } from "./routes/linkPages.js";
import { insightsRoutes } from "./routes/insights.js";
import { meRoutes } from "./routes/me.js";
import { stagingRoutes } from "./routes/staging.js";
import { stagingEmailVerificationFixtureEnabled } from "./lib/stagingEmailVerification.js";
import { stagingUpdateChannelEnabled } from "./lib/stagingUpdateChannel.js";
import { accountRoutes } from "./routes/account.js";
import { billingRoutes } from "./routes/billing.js";
import { appleBillingRoutes } from "./routes/billingApple.js";
import { startDigestScheduler } from "./jobs/digestScheduler.js";
import { registerRealtime, WEBSOCKET_OPTIONS } from "./realtime/gateway.js";
import { startUsageRollupScheduler } from "./jobs/usageRollup.js";
import { startHelpRequestPurgeScheduler } from "./jobs/helpRequestPurge.js";
import { startUnconfirmedChildDeletionScheduler } from "./jobs/unconfirmedChildDeletion.js";
import { startActivityReceiptPurgeScheduler } from "./jobs/activityReceiptPurge.js";
import { startUploadReceiptPurgeScheduler } from "./jobs/uploadReceiptPurge.js";
import { startDeviceSilenceScheduler } from "./jobs/deviceSilence.js";
import { startOutdatedFullUpdateJob } from "./jobs/outdatedFullUpdate.js";
import { startClientVersionCensusJob } from "./jobs/clientVersionCensus.js";
import { startBillingRecheckScheduler } from "./jobs/billingRecheck.js";
import { cancelTokenSigner } from "./lib/mfaResetNotices.js";
import { startServicePauseScheduler } from "./jobs/servicePause.js";
import { startMfaResetExpiryScheduler } from "./jobs/mfaResetExpiry.js";
import { startFamilyDeletionWaitScheduler } from "./jobs/familyDeletionWait.js";
import { startRevokedTokenPruneScheduler } from "./jobs/revokedTokenPrune.js";
import { startCriticalRepushScheduler } from "./jobs/criticalRepush.js";
import { startRingRepushScheduler } from "./jobs/ringRepush.js";
import { startSecondRemovalWakeScheduler } from "./jobs/secondRemovalWake.js";
import { startPinReturnWakeScheduler } from "./jobs/pinReturnWake.js";
import { startPendingDeviceScheduler } from "./jobs/pendingDevices.js";
import { startSocialAlertSummaryScheduler } from "./jobs/socialAlertSummary.js";
import { startBlockedAttemptSummaryScheduler } from "./jobs/blockedAttemptSummary.js";
import { startTrainingFeedbackBatchScheduler } from "./jobs/trainingFeedbackBatch.js";
import { startSosReminderScheduler } from "./jobs/sosReminder.js";
import { sessionGuardHook } from "./middleware/sessionGuard.js";
import { emailVerificationGuard } from "./middleware/requireVerifiedEmail.js";
import { registerPairedAtHook } from "./middleware/pairedAt.js";
import { healthRoutes } from "./routes/health.js";
import { registerEmptyDelete } from "./middleware/emptyDelete.js";
import { registerLoadShedding } from "./middleware/loadShedding.js";
import { registerAnonymousBodyLimit } from "./middleware/anonymousBody.js";
import { commandWaits } from "./lib/commandWait.js";
import { startRestoreRecord } from "./lib/restoreRecord.js";
import { registerBodyShapeCheck } from "./middleware/bodyShape.js";
import { consentCopyRoutes } from "./routes/consentCopy.js";
import { registerErrorHandler } from "./lib/errorHandler.js";
import { registerIdleBudgetHook } from "./lib/idleBudget.js";
import { registerClientHeader } from "./middleware/clientHeader.js";
import { AUTH_RATE_LIMIT, registerRateLimits, trustProxyFromEnv } from "./lib/rateLimits.js";
import { getRedis } from "./redis.js";
import { LOGGER_SERIALIZERS } from "./lib/logRedaction.js";
import { REDACT_PATHS, registerRequestLog } from "./lib/requestLog.js";
import { registerDeviceHostHeader } from "./lib/deviceHost.js";
import { assertCorsConfigured } from "./lib/corsConfig.js";
import { assertDatabaseTls } from "./lib/databaseTls.js";
import { assertStartSettings } from "./lib/startSettings.js";
import { assertStagingAiScope } from "./lib/stagingQaModel.js";

assertStagingAiScope();

// Review 3.7: fail fast on missing, known-dev or weak settings instead of booting insecurely.
assertStartSettings(process.env);
const JWT_SECRET = process.env.JWT_SECRET;

// #766 item 3 / gate #637: with DATABASE_TLS_VERIFY=required, refuse a database URL that would not check the
// server's certificate. It runs before the first connection below, so the password is never sent unverified.
assertDatabaseTls(process.env);

import { prisma } from "./db.js";
import { assertPrismaClientInSync } from "./lib/schemaSync.js";

// Issue #47: fail fast on boot if database schema and generated Prisma client drifted.
try {
  await assertPrismaClientInSync(prisma);
} catch (err: any) {
  if (err.message?.includes("[SchemaDrift]")) {
    console.error(`\n======================================================\n${err.message}\n======================================================\n`);
    process.exit(1);
  }
  console.warn(`[schema-sync] Database check skipped due to connectivity issue: ${err.message}`);
}

// Behind the ALB every request arrives from the balancer, so the client address comes from
// X-Forwarded-For, trusted for TRUST_PROXY hops (1 in infra/terraform/env/ecs.tf). Unset trusts nothing.
// #442 PR 3: the request log keeps the URL but not the credential some links carry in it (`?token=`,
// `?ticket=`), so a mailed deletion or digest link never lands in log aggregation (`lib/logRedaction.ts`).
// #1397: Fastify's two lines per request are off; `registerRequestLog` writes one line, and samples routine
// device check-ins (`lib/requestLog.ts`). `redact` keeps credentials and family data out of any line a
// handler logs itself.
const app = Fastify({
  logger: {
    level: process.env.LOG_LEVEL ?? "info",
    serializers: LOGGER_SERIALIZERS,
    redact: { paths: REDACT_PATHS, censor: "[redacted]" },
  },
  logController: new LogController({ disableRequestLogging: true }),
  trustProxy: trustProxyFromEnv(),
});
registerRequestLog(app);

// Review API-1: CORS allowlist via env (comma-separated); unset = reflect (dev/test only, NOTE).
const corsOrigins = process.env.CORS_ORIGIN?.split(",").map((o) => o.trim()).filter(Boolean);
// #765 (Fable's review, B4): reflecting every origin with credentials is a development setting, so a
// production boot refuses it unless the deployment says so on purpose. Staging and the CI image check set
// CORS_ALLOW_ANY_ORIGIN=1; the production Terraform cannot (its guard requires a real CORS_ORIGIN).
assertCorsConfigured(process.env);
await app.register(cors, {
  origin: corsOrigins && corsOrigins.length > 0 ? corsOrigins : true,
  credentials: true,
  // The plugin's own default shrank to GET, HEAD and POST. A browser client also changes and removes things.
  methods: ["GET", "HEAD", "PUT", "PATCH", "POST", "DELETE"],
});
await app.register(jwt, { secret: JWT_SECRET ?? "dev-insecure-jwt-secret" });
// Load test 1 Dec 2026: past ~200 requests in flight per task, answer 503 + Retry-After at once instead of
// queueing to the ALB's 60 s timeout (`middleware/loadShedding.ts`). First onRequest hook, so a shed request costs nothing.
registerLoadShedding(app);
registerEmptyDelete(app);
// A small body can still hold far more entries than a schema should read (`middleware/bodyShape.ts`).
registerBodyShapeCheck(app);
await registerRateLimits(app, getRedis());
// Before the body is read, a caller without a valid token gets a much smaller limit (`middleware/anonymousBody.ts`).
registerAnonymousBodyLimit(app);
await app.register(websocket, WEBSOCKET_OPTIONS);

// Global auth gate for every route: a revoked device token and a revoked parent session answer 401
// here, before any route sees the request. The rule itself lives in `middleware/sessionGuard.ts`
// (`sessionGuardHook`) so a test can mount the production hook — `server.ts` listens on import and
// cannot be imported by a test. ADR-0032: the `Device` row and `Parent.sessionVersion` are the
// records; the Redis keys are caches they rebuild on a miss.
app.addHook("preHandler", sessionGuardHook);
// ADR-0051 §4: reading or changing child data needs verified mail on accounts that require it (after the JWT is verified above).
app.addHook("preHandler", emailVerificationGuard);

// ADR-0034 1b: X-OSRA-Client is parsed before the body is read (a 426 must not depend on a request
// shape the server might not understand), every response carries X-OSRA-Update, and a device's own
// request records its build. CLIENT_POLICY ships empty, so nothing is refused.
registerClientHeader(app);

// #1398: tell phones the WAF-free device hostname when Terraform serves one (DEVICE_API_HOST).
registerDeviceHostHeader(app);

// Issue #790: a device created by an approved pairing claim is PENDING (`Device.pairedAt` null) and
// invisible to its family until a request from it is accepted. The rule lives in one global hook rather
// than in each device route: `middleware/pairedAt.ts` says why `onResponse` and not the preHandler.
registerPairedAtHook(app);

/**
 * Idle-request budget (roadmap 5.8): count authenticated device requests, per device per minute per route,
 * so the acceptance's "idle child phone ≤ 3 requests per 10 min" becomes a number instead of an impression.
 * Counts only — no bodies, no query strings, no addresses — and onResponse, so a handler's own failures and
 * timings cannot change what is counted. It never throws, and it records nothing unless
 * `IDLE_BUDGET_COUNTING=1`: the instrument is on in tests and staging, off in production (#346 review).
 */
registerIdleBudgetHook(app);

// Global error handler: sanitize database / Prisma internal errors to avoid leaking stack traces or
// schema internals. Shared with the test harness so a route's status is the one production sends.
registerErrorHandler(app);

await app.register(healthRoutes);
// ADR-0059 D3 / #846 part A: the sign-up copy, public because the app asks before anyone signs in.
await app.register(consentCopyRoutes, { prefix: "/v1" });


// Auth routes get a stricter bucket (review API-11): brute-force protection on register/login/reset.
await app.register(authRoutes, {
  prefix: "/v1/auth",
  config: { rateLimit: AUTH_RATE_LIMIT },
});
await app.register(blocklistRoutes, { prefix: "/v1/blocklists" });
await app.register(familyRoutes, { prefix: "/v1/family" });
await app.register(inviteRoutes, { prefix: "/v1/family" });
await app.register(deviceRoutes, { prefix: "/v1/devices" });
// ADR-0068 (#1912): the second version of the activity upload. Answers 404 until ACTIVITY_V2_ENABLED=1.
await app.register(activityV2Routes, { prefix: "/v2/devices" });
await app.register(rulesRoutes, { prefix: "/v1/rules" });
await app.register(controlsRoutes, { prefix: "/v1/controls" });
await app.register(alertsRoutes, { prefix: "/v1/alerts" });
// #2031 "Ask for help" (ADR-0081): sending is off until HELP_REQUESTS_ENABLED and its limits are set.
await app.register(helpRequestRoutes, { prefix: "/v1/help-requests" });
await app.register(locationRoutes, { prefix: "/v1/location" });
await app.register(reportsRoutes, { prefix: "/v1/reports" });
await app.register(digestRoutes, { prefix: "/v1/digests" });
await app.register(socialRoutes, { prefix: "/v1/social" });
await app.register(contentRoutes, { prefix: "/v1/content" });
await app.register(insightsRoutes, { prefix: "/v1/insights" });
await app.register(meRoutes, { prefix: "/v1/me" });
// #1319 Task 6: staging QA fixtures, mounted only when the fail-closed switch holds (FORBIDDEN in production).
if (stagingEmailVerificationFixtureEnabled()) {
  app.log.warn("staging email verification fixture is ON (staging QA only)");
}
if (stagingEmailVerificationFixtureEnabled() || stagingUpdateChannelEnabled()) {
  await app.register(stagingRoutes, { prefix: "/v1/staging" });
}
// #442 PR 3: the public account-deletion pages (Play's web link). No session; the two POSTs carry
// AUTH_RATE_LIMIT themselves.
await app.register(accountRoutes, { prefix: "/v1/account" });
// #789: the pages the mailed links open (/reset, /mfa/reset/confirm, /mfa/reset/cancel, /invite/accept,
// /dashboard). Outside /v1 because the mails carry APP_PUBLIC_URL + these paths. A GET changes nothing.
await app.register(linkPageRoutes);
// ADR-0041 D2 / #620: Play purchase verification (a parent session) and the Pub/Sub push (its own OIDC
// token). Both write the plan only through `lib/entitlement.ts`.
await app.register(billingRoutes, { prefix: "/v1/billing" });
await app.register(appleBillingRoutes, { prefix: "/v1/billing" });

registerRealtime(app);
// #2354: off unless COMMAND_WAIT_MAX_OPEN is set.
commandWaits.start(app.log);

// A database that was brought back from a backup answers nobody and runs no job until `restore-replay` has finished.
await startRestoreRecord();

const port = Number(process.env.PORT ?? 3000);
await app.listen({ port, host: "0.0.0.0" });
// Phase 2a: in-process digest scheduler (hourly tick; JOBS_ENABLED=0 disables, e.g. behind an external cron).
startDigestScheduler();
// Phase 2c: nightly usage rollup + retention (ADR-0013); same JOBS_ENABLED switch.
startUsageRollupScheduler();
// #2031: "Ask for help" messages never outlive their 30 days.
startHelpRequestPurgeScheduler();
// #1372: a US child under 13 is deleted when the parent's consent does not come (off unless US_CONSENT_DELETION_ENABLED=1).
startUnconfirmedChildDeletionScheduler();
// ADR-0068 §9 (#1912): receipts of the v2 activity route go after 8 days.
startActivityReceiptPurgeScheduler();
startUploadReceiptPurgeScheduler();
// Plan 1.9 finding: a wiped or removed agent cannot alert; the server notices the silence instead.
startDeviceSilenceScheduler();
// ADR-0031: the 24-hour witness deadline and the 12-month retention of MFA reset rows.
startMfaResetExpiryScheduler(cancelTokenSigner((payload) => app.jwt.sign(payload)));
// #815: ask the store again about purchases whose notice got lost. Off until PLAY_/APPLE_RECHECK_ENABLED=true.
startBillingRecheckScheduler();
// #2400: a family that is deleted after seven days.
startFamilyDeletionWaitScheduler((payload) => app.jwt.sign(payload));
startServicePauseScheduler();
// ADR-0032: single-logout records are pruned once the token they revoked could no longer be shown.
startRevokedTokenPruneScheduler();
// #760 redesign: re-push an un-acked ring command every 30 s so a locked/suspended iPhone keeps
// receiving time-sensitive alerts until the app wakes or the command expires.
startRingRepushScheduler();
startCriticalRepushScheduler();
// A removed iPhone is woken once more two minutes later: it lets go only after a second answer.
startSecondRemovalWakeScheduler();
startPinReturnWakeScheduler();
// Issue #790: a pairing claim's device row is deleted if the phone never made an accepted request.
startPendingDeviceScheduler();
// Issue #1029: window-close summary push when throttled per-contact social alerts accumulate.
startSocialAlertSummaryScheduler();
startBlockedAttemptSummaryScheduler();
// #1305 item 8 / ADR-0050: monthly real-user feedback training batch (default OFF until TRAINING_BATCH_ENABLED=true).
startTrainingFeedbackBatchScheduler();
// Issue #1305 Item 10: re-push unacknowledged SOS alerts until a parent dismisses them.
startSosReminderScheduler();
// Issue #1646: 24-hour old-version alert backstop for Child Full Android devices.
startOutdatedFullUpdateJob();
// ADR-0060 (#1683): one `client_version_census` log line a day (counts per build), claimed once across tasks.
startClientVersionCensusJob();
