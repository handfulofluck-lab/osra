import type { FastifyInstance } from "fastify";
import type { Alert } from "@prisma/client";
import { z } from "zod";
import { UNLOCKED_BY_PARENT_PIN } from "../lib/pinUnlock.js";
import { prisma } from "../db.js";
import { registerRawBodyParser, authenticateInternalRequest } from "../lib/internalAuth.js";
import { appAlertBodyFields, raiseAlertOnce, ringAlertFields, takenWhilePaused, type RaiseAlertInput } from "../lib/alerts.js";
import { ackRingCommandOnReport } from "../lib/deviceCommands.js";
import { GENERIC_WEB_THREAT_BODY, GENERIC_WEB_THREAT_TITLE, redactedBlockedSiteKey, redactBlockedSiteHost, siteNamesEnabled, SUGGESTIVE_SITE_CATEGORY, suggestiveSiteAlertsEnabled } from "../lib/siteNames.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { stripReservedSosMetadata } from "../lib/sosDelivery.js";
import { recordBlockedAttempt } from "../lib/blockedAttemptWindow.js";
import {
  incompleteDedupeKey,
  permissionTurnedOff,
  PROTECTION_REMOVED_REASON_UNPAIRED_BY_PARENT_PIN,
  shouldHoldTamperDuringSetup,
  type SetupDevice,
} from "../lib/deviceSetup.js";
import { AWAIT_REPORT, raisePermissionAct, raisePhoneSetupNotice, SETUP_WINDOW_OPEN } from "../lib/deviceSetupTransitions.js";
import { updateBlockedDedupeKey, updateDeclinedDedupeKey } from "../jobs/outdatedFullUpdate.js";
import { sanitizeAlertMetadata, withoutAlertLocation } from "../lib/alertLocation.js";
import { assertProcessingAllowed } from "../lib/consent.js";
import {
  capturedInPresentPeriod,
  CONSENT_PERIOD_ENDED,
  CONSENT_PERIOD_MAX_CHARS,
  fromEndedPeriod,
  loadConsentPeriod,
} from "../lib/consentPeriod.js";
import { cleanByName } from "../lib/actingAdult.js";
import { notifyDevicesForRequestDecision } from "../lib/ruleSync.js";
import {
  resolveTimeRequest,
  timeDecisionSchema,
  timeRequestMinutes,
  withTimeRequestDayState,
} from "../lib/timeRequests.js";
import { decryptSnippet } from "../lib/snippetVault.js";
import {
  extractLinkedSearchEventIds,
  isSearchAlertMetadata,
  MAX_GROUPED_SEARCH_EVENT_IDS,
  SEARCH_ALERT_THROTTLE_MS,
} from "../lib/searchAlertWindow.js";
import { guardianPermissions, requireFamily, requireGuardianRead, requireParent, requirePermission } from "../middleware/requireFamily.js";
import { withoutSearchUrl } from "../lib/searchAlertPublic.js";
import { markOpenAccessibilityOffAlertsRestored } from "../lib/accessibilityRecovery.js";
import { BATTERY_SETTING_OPENED, openedAgo, startAdminPause } from "../lib/batterySettingOpened.js";
import { computerNameInSentence } from "../lib/deviceDisplayName.js";
import { resolveHelplineAlert } from "../lib/helplines.js";
import { alertsFetchedByParent } from "../lib/push/unread-critical.js";
import { recordSeenLines, SeenLinesSchema, withoutSkippedSummaries } from "../lib/seenLines.js";
import { hasReadableHelpRequests } from "../lib/helpRequests.js";
import { blockSiteFromAlert, emptyBlockSiteSchema } from "../lib/suggestiveSite.js";
import { callTextListOn, isCallOrTextContactAlert } from "../lib/callTextList.js";
import { callAndTextListOpen } from "../lib/marketGate.js";
import { isPaused } from "../lib/servicePause.js";

/** Alert `metadata.type`: the first parent PIN was set on a phone that was connected before. Only the phone sends it. */
const PARENT_PIN_SET = "parent_pin_set";

/** Alert `metadata.type`, and the device's `protectionRemovedReason`: OSRA was removed from a computer (#628). */
const COMPUTER_REMOVED = "computer_removed";

function isAppAccessRequestAlert(alert: {
  category?: unknown;
  title?: unknown;
  metadata?: unknown;
} | undefined): boolean {
  if (!alert || alert.category !== "app_blocked") return false;
  const meta = alert.metadata && typeof alert.metadata === "object" ? (alert.metadata as Record<string, unknown>) : null;
  if (!meta) return false;
  const marked = meta.requestType === "access";
  const legacy = meta.requestType == null && alert.title === "Access requested";
  return marked || legacy;
}

// #1905: existing clients send no body. Never downgrade an invalid version to a blind review.
const SocialReviewSchema = z.object({
  seenCount: z.number().int().positive().max(2_147_483_647).optional(),
}).strict();

const ListQuerySchema = z.object({
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(100).default(20),
  childId: z.string().optional(),
  severity: z.enum(["info", "warning", "critical"]).optional(),
  category: z.string().optional(),
  ack: z.enum(["true", "false"]).optional(),
});

const InternalAlertSchema = z.object({
  childId: z.string().min(1),
  deviceId: z.string().optional(),
  severity: z.enum(["info", "warning", "critical"]),
  category: z.enum([
    "web_threat",
    "app_blocked",
    "screen_time_exceeded",
    "geofence",
    "sos",
    "ai_concern",
    "cyberbullying",
    "self_harm",
    "grooming",
    "tamper",
    "vpn_detected",
    "install_request",
    "app_first_used",
    "update_declined",
    "unknown_contact",
    "ring",
    "helpline_visit",
  ]),
  title: z.string().min(1),
  body: z.string().min(1),
  metadata: z.record(z.unknown()).optional(),
  /**
   * Issue #225: producer idempotency key. `<deviceId>|<type>|<event timestamp>` makes a retry of a
   * device-admin-removed alert return the existing row instead of paging the parent twice.
   * Accepts `null` as absent (`#1825` safety net for older Windows agents serializing null fields).
   */
  dedupeKey: z.string().min(1).max(200).nullish(),
  /**
   * Issue #227: attempts aggregated into one window alert. A repeat key with a higher count
   * updates the existing row instead of inserting or dropping the information.
   */
  attemptCount: z.number().int().min(1).max(10_000).optional(),
  /** The settings period this was captured in, as the phone got it with its rules. */
  consentPeriod: z.string().max(CONSENT_PERIOD_MAX_CHARS).nullish(),
  /** How long ago it happened by the phone's running clock. Any value is read; a wrong one counts as none. */
  capturedAgoMs: z.unknown(),
});

/**
 * Alerts that the settings period never holds back: an SOS, and what the phone reports about itself or about a
 * parent's Ring. Every other category tells what the child did, so one from an earlier period is refused.
 */
const NOT_BOUND_TO_PERIOD: ReadonlySet<string> = new Set(["sos", "ring", "tamper", "vpn_detected", "update_declined"]);

/**
 * Two kinds a child must not lose right after a new start: the visit to a help service and the new app. With an earlier
 * reference they still count when `capturedAgoMs` puts them into the present period.
 */
const JUDGED_BY_CAPTURE: ReadonlySet<string> = new Set(["helpline_visit", "install_request"]);

type AuthedUser = { sub: string; familyId: string };

function updateBlockedAlertBody(reason: "notifications_blocked" | "verification_refused" | "system_blocked"): string {
  switch (reason) {
    case "notifications_blocked":
      return "Notifications for OSRA Kids are off on that phone. Open OSRA Kids there to continue the update.";
    case "verification_refused":
      return "Android blocked the OSRA Kids update during verification. Open OSRA Kids on that phone to check the update.";
    default:
      return "The phone could not update OSRA Kids automatically. Open OSRA Kids on that phone and follow the update instructions.";
  }
}

export async function alertsRoutes(app: FastifyInstance) {
  registerRawBodyParser(app);

  /** Paginated, filterable list of alerts scoped to the authenticated family's children. */
  app.get("/", { preHandler: [requireParent, requireGuardianRead("alerts")] }, async (req, reply) => {
    const user = req.user as AuthedUser;
    const parsed = ListQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const query = parsed.data;
    // #1506 (3 Dec load test): scope by the denormalised `Alert.familyId` only. The old
    // `OR: [{ child: { familyId } }, { familyId }]` joined Child and defeated every index, so each
    // parent refresh full-scanned "Alert" (142,793 scans / 8.1 billion rows in the soak). Every
    // producer writes `familyId` (raiseAlert / storeAlertOnce take it as required) and migrations
    // 0053 + 0058 backfill older rows, so this predicate returns the same rows and uses
    // `Alert_familyId_lastActivityAt_id_idx` for both the count and the ordered page.
    const where = {
      familyId: user.familyId,
      ...(query.childId ? { childId: query.childId } : {}),
      heldDuringSetup: false,
      ...(query.severity ? { severity: query.severity } : {}),
      ...(query.category ? { category: query.category } : {}),
      ...(suggestiveSiteAlertsEnabled() ? {} : { NOT: { category: SUGGESTIVE_SITE_CATEGORY } }),
      ...(query.ack !== undefined ? { acknowledged: query.ack === "true" } : {}),
    };
    const total = await prisma.alert.count({ where });
    const alerts = await prisma.alert.findMany({
      where,
      // #1349: order by latest activity (with stable id tie-breaker) BEFORE pagination so an
      // older-created grouped alert with newer activity stays on page 1 instead of dropping off.
      orderBy: [{ lastActivityAt: "desc" }, { id: "desc" }],
      skip: (query.page - 1) * query.limit,
      take: query.limit,
      include: { timeRequestResolution: true, accessRequestResolution: true },
    });
    // Issue #672 review (Fable B1, ADR-0014 amendment decision 3): a guardian may be given `alerts`
    // without `location`. The alert is theirs to read; the child's coordinates are not, so the five keys
    // come off every row on this broad read — the same rule that withholds geofences from `GET /v1/family`.
    // `guardianPermissions` is null for owners, co-parents and device tokens, so their rows are untouched.
    const perms = await guardianPermissions(req);
    const located = perms !== null && !perms.includes("location") ? alerts.map(withoutAlertLocation) : alerts;
    // #1602: attach server-owned family-local day + expiry on daily-limit time requests so parent
    // clients never perform local-clock maths. Only look up the family timezone when needed.
    const hasTimeRequests = located.some((item) => timeRequestMinutes(item) !== null);
    const familyTimeZone = hasTimeRequests
      ? (await prisma.family.findUnique({ where: { id: user.familyId }, select: { timezone: true } }))?.timezone
      : undefined;
    const now = hasTimeRequests ? new Date() : undefined;
    // osra-security#123: a search alert's full URL (which can hold the query) never leaves on the list.
    const announced = await withoutSkippedSummaries(user.sub, located);
    const items = announced.map((item) =>
      withTimeRequestDayState(withoutSearchUrl(item), familyTimeZone, now),
    );
    // #2031: a phone that was woken reads this list. The word spares it a second request on every wake when there
    // is no "Ask for help" message for this parent, and is absent while the feature is off.
    const helpRequests = query.ack === "false" && query.page === 1 && (await hasReadableHelpRequests(user.sub, user.familyId));
    alertsFetchedByParent(user.sub, alerts);
    return { items, meta: { total, page: query.page, limit: query.limit, ...(helpRequests ? { helpRequests: true } : {}) } };
  });

  /**
   * #1517: In-app alert detail read for flagged-search alerts.
   * Decrypts the linked `SocialEvent` search query row(s) — including searches throttled inside the
   * same 5-minute window — via the snippet vault. Requires parent JWT, both `alerts` and `social`
   * guardian read permissions, and family ownership; lock-screen pushes and `GET /v1/alerts` stay
   * completely free of search words.
   */
  app.get(
    "/:id/searches",
    {
      preHandler: [
        requireParent,
        requireGuardianRead("alerts"),
        requireGuardianRead("social"),
        requireFamily({ model: "alert" }),
      ],
    },
    async (req, reply) => {
      const alert = (req as unknown as { alert?: Alert }).alert;
      if (!alert || alert.heldDuringSetup) {
        return reply.code(404).send({ error: "not_found" });
      }
      const meta =
        alert.metadata && typeof alert.metadata === "object" && !Array.isArray(alert.metadata)
          ? (alert.metadata as Record<string, unknown>)
          : {};
      const engine = typeof meta.engine === "string" && meta.engine.trim().length > 0 ? meta.engine.trim() : null;
      if (!alert.childId || !isSearchAlertMetadata(meta)) {
        return { alertId: alert.id, childId: alert.childId, engine: null, items: [] };
      }

      const linkedIds = extractLinkedSearchEventIds(meta);
      let rows: Array<{
        id: string;
        app: string;
        severity: string;
        previewCipher: string;
        concernTypes: string[];
        createdAt: Date;
        capturedAt: Date | null;
      }> = [];

      if (linkedIds.length > 0) {
        rows = await prisma.socialEvent.findMany({
          where: {
            childId: alert.childId,
            id: { in: linkedIds },
            app: { startsWith: "search:" },
            severity: { not: "info" },
          },
          orderBy: { createdAt: "desc" },
          take: MAX_GROUPED_SEARCH_EVENT_IDS,
        });
      } else if (engine && alert.createdAt) {
        // Backward-compatible fallback for pre-#1517 search alerts that predated sourceEventIds metadata.
        const createdMs = new Date(alert.createdAt).getTime();
        if (Number.isFinite(createdMs)) {
          rows = await prisma.socialEvent.findMany({
            where: {
              childId: alert.childId,
              app: `search:${engine.toLowerCase()}`,
              severity: { not: "info" },
              createdAt: {
                gte: new Date(createdMs - 5_000),
                lte: new Date(createdMs + SEARCH_ALERT_THROTTLE_MS),
              },
            },
            orderBy: { createdAt: "desc" },
            take: MAX_GROUPED_SEARCH_EVENT_IDS,
          });
        }
      }

      const items = rows.map((row) => ({
        id: row.id,
        engine: row.app.replace(/^search:/, ""),
        query: decryptSnippet(row.previewCipher),
        severity: row.severity,
        concernTypes: row.concernTypes,
        createdAt: row.createdAt,
        capturedAt: row.capturedAt ?? null,
      }));

      return { alertId: alert.id, childId: alert.childId, engine, items };
    },
  );

  /** Add a server-classified site's domain to the alerted child's rules for every enrolled device. */
  app.post("/:id/block-site", {
    preHandler: [requireParent, requirePermission("alerts"), requirePermission("rules"), requireFamily({ model: "alert" })],
  }, async (req, reply) => {
    if (!emptyBlockSiteSchema.safeParse(req.body === undefined ? {} : req.body).success) {
      return reply.code(400).send({ error: "invalid_request" });
    }
    const alert = (req as unknown as { alert?: Alert }).alert;
    if (!alert) return reply.code(404).send({ error: "not_found" });
    const outcome = await blockSiteFromAlert(alert);
    if (outcome === "missing") return reply.code(404).send({ error: "not_found" });
    if (outcome === "consent_required") return reply.code(428).send({ error: "parental_consent_required" });
    if (outcome === "allow_conflict") return reply.code(409).send({ error: "site_allow_rule_conflict" });
    if (outcome === "limit") return reply.code(409).send({ error: "blocked_domains_limit" });
    return { blocked: true };
  });

  /**
   * ADR-0088 (#1139): the flagged lines of a chat alert that were on this parent's screen, in its details. The
   * ten-minute summary skips them for this parent only. It is not a review: the alert stays as it is for everybody.
   */
  app.post("/:id/seen-lines", {
    preHandler: [requireParent, requireGuardianRead("alerts"), requireGuardianRead("social"), requireFamily({ model: "alert" })],
  }, async (req, reply) => {
    const parsed = SeenLinesSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "invalid_request" });
    const alert = (req as unknown as { alert?: Alert }).alert;
    if (!alert || alert.heldDuringSetup || (alert.category !== "social_concern" && alert.category !== "gaming_chat")) {
      return reply.code(404).send({ error: "not_found" });
    }
    await recordSeenLines((req.user as AuthedUser).sub, alert, parsed.data.eventIds);
    return reply.code(204).send();
  });

  /** Acknowledge an alert. */
  app.post("/:id/ack", { preHandler: [requireParent, requirePermission("alerts"), requireFamily({ model: "alert" })] }, async (req, reply) => {
    const target = (
      req as unknown as {
        alert?: {
          id?: string;
          childId?: string | null;
          heldDuringSetup?: boolean;
          acknowledged?: boolean;
          category: string;
          title?: string;
          metadata: unknown;
          accessRequestResolution?: unknown;
        };
      }
    ).alert;
    if (target?.heldDuringSetup) return reply.code(404).send({ error: "not_found" });
    if (target && timeRequestMinutes(target) !== null) {
      return reply.code(409).send({ error: "time_request_requires_decision" });
    }
    const { id } = req.params as { id: string };
    const isSocial = target?.category === "social_concern" || target?.category === "gaming_chat";
    let seenCount: number | undefined;
    if (isSocial && req.body !== undefined) {
      const parsed = SocialReviewSchema.safeParse(req.body);
      if (!parsed.success) return reply.code(400).send({ error: "invalid_request" });
      seenCount = parsed.data.seenCount;
    }
    // Replay of an already-acknowledged alert is idempotent: return the current row without re-writing
    // or re-broadcasting `sos_dismissed` or recording a duplicate access-request denial.
    if (target?.acknowledged === true) {
      const perms = await guardianPermissions(req);
      return { alert: withoutSearchUrl(perms !== null && !perms.includes("location") ? withoutAlertLocation(target as any) : target) };
    }
    // #1305 Item 10: for SOS alerts, gate the `acknowledged: false -> true` transition atomically so
    // concurrent dismiss taps across parent devices broadcast `sos_dismissed` at most once.
    // #1295: for an unacknowledged app access request (parent tapped Keep blocked on an already-blocked
    // app, so PATCH /rules saw no transition), atomically transition `acknowledged: false -> true`,
    // record the explicit `kept_blocked` resolution, and wake the child's phone to refresh live.
    let alert: any;
    let shouldBroadcastDismissal = false;
    let shouldBroadcastAck = false;
    let shouldNotifyAccessDenied = false;
    if (target?.category === "sos") {
      const transitioned = await prisma.alert.updateMany({ where: { id, acknowledged: false }, data: { acknowledged: true } });
      shouldBroadcastDismissal = (transitioned?.count ?? 0) > 0;
      alert = (await prisma.alert.findUnique({
        where: { id },
        include: { timeRequestResolution: true, accessRequestResolution: true },
      })) ?? { ...target, id, acknowledged: true };
    } else if (isAppAccessRequestAlert(target) && !target?.accessRequestResolution) {
      const transitioned = await prisma.alert.updateMany({ where: { id, acknowledged: false }, data: { acknowledged: true } });
      if ((transitioned?.count ?? 0) > 0) {
        shouldBroadcastAck = true;
        const { sub } = req.user as Partial<AuthedUser>;
        const parent = sub
          ? await prisma.parent.findUnique({ where: { id: sub }, select: { displayName: true } })
          : null;
        const actorName = cleanByName(parent?.displayName) ?? "Parent";
        await prisma.accessRequestResolution.create({
          data: {
            alertId: id,
            action: "kept_blocked",
            actorName,
            actorParentId: sub ?? "parent",
            resolvedAt: new Date(),
          },
        }).catch((err: unknown) => {
          const code = (err as { code?: string } | null)?.code;
          if (code !== "P2002") throw err;
        });
        shouldNotifyAccessDenied = Boolean(target?.childId);
      }
      alert = (await prisma.alert.findUnique({
        where: { id },
        include: { timeRequestResolution: true, accessRequestResolution: true },
      })) ?? { ...target, id, acknowledged: true };
    } else {
      // #1562 (Codex 7445423194): two parents acking at once must publish one `alert_acknowledged`.
      // Only the request whose atomic `acknowledged: false -> true` transition wins broadcasts; both
      // still get the current row back.
      if (isSocial) {
        // A new observation can land after the family lookup. Check the rendered count in
        // the UPDATE itself. NULL retains the original unconditional behaviour for older apps.
        const count = await prisma.$executeRaw`
          UPDATE "Alert"
          SET "acknowledged" = TRUE,
              "metadata" = CASE WHEN jsonb_typeof("metadata") = 'object'
                THEN jsonb_set("metadata", '{reviewedFlaggedCount}', to_jsonb("attemptCount"), true)
                ELSE "metadata" END
          WHERE "id" = ${id} AND "acknowledged" = FALSE
            AND "attemptCount" = COALESCE(${seenCount ?? null}::integer, "attemptCount")
        `;
        shouldBroadcastAck = count > 0;
      } else {
        const transitioned = await prisma.alert.updateMany({ where: { id, acknowledged: false }, data: { acknowledged: true } });
        shouldBroadcastAck = (transitioned?.count ?? 0) > 0;
      }
      alert = (await prisma.alert.findUnique({
        where: { id },
        include: { timeRequestResolution: true, accessRequestResolution: true },
      })) ?? (seenCount === undefined ? { ...target, id, acknowledged: true } : null);
      if (!alert) return reply.code(404).send({ error: "not_found" });
    }
    // A second parent may already have reviewed this version (idempotent success).
    // A reopened row must stay pending, even if ingest won just after our UPDATE.
    if (seenCount !== undefined && !alert.acknowledged) {
      const perms = await guardianPermissions(req);
      const current = withoutSearchUrl(perms !== null && !perms.includes("location") ? withoutAlertLocation(alert) : alert);
      return reply.code(409).send({ error: "alert_changed", alert: current });
    }
    if (alert?.category === "sos" && shouldBroadcastDismissal) {
      const { familyId } = req.user as AuthedUser;
      await publishFamilyEvent(familyId, {
        type: "sos_dismissed",
        payload: { alertId: alert.id },
        ts: new Date().toISOString(),
      }).catch(() => undefined);
    } else if (shouldBroadcastAck && alert?.id) {
      // #1515 / #1292: notify other mounted parents in the family (gated by the `alerts`
      // guardian permission in realtime/gateway.ts) so their Home safety card clears live.
      const { familyId } = req.user as AuthedUser;
      await publishFamilyEvent(familyId, {
        type: "alert_acknowledged",
        payload: {
          alertId: alert.id,
          childId: alert.childId ?? target?.childId ?? null,
          category: alert.category ?? target?.category ?? null,
        },
        ts: new Date().toISOString(),
      }).catch(() => undefined);
    }
    if (shouldNotifyAccessDenied && target?.childId) {
      void notifyDevicesForRequestDecision(target.childId, "access_request_denied").catch(() => undefined);
    }
    // Issue #672 review (Claude's B1b): the ack returns the row, so a guardian holding `alerts` without
    // `location` would read the place here even though the list withholds it. Same rule, same helper.
    const perms = await guardianPermissions(req);
    return { alert: withoutSearchUrl(perms !== null && !perms.includes("location") ? withoutAlertLocation(alert) : alert) };
  });

  /** Resolve a daily-limit request exactly once, with the bonus grant and acknowledgement together. */
  app.post("/:id/time-decision", {
    preHandler: [requireParent, requirePermission("alerts"), requirePermission("rules"), requireFamily({ model: "alert" })],
  }, async (req, reply) => {
    const decision = timeDecisionSchema.safeParse(req.body);
    if (!decision.success) return reply.code(400).send({ error: "invalid_time_request_decision" });

    const { id } = req.params as { id: string };
    const { sub, familyId } = req.user as AuthedUser & { sub: string };
    const result = await resolveTimeRequest(id, sub, familyId, decision.data);
    switch (result.status) {
      case "not_found":
        return reply.code(404).send({ error: "not_found" });
      case "forbidden":
        return reply.code(403).send({ error: "forbidden" });
      case "consent_required":
        return reply.code(428).send({
          error: result.reason ?? "parental_consent_required",
          ...(result.jurisdiction ? { jurisdiction: result.jurisdiction } : {}),
        });
      case "already_resolved":
        return reply.code(409).send({ error: "time_request_already_resolved", resolution: result.resolution });
      case "expired":
        return reply.code(409).send({
          error: "time_request_expired",
          timeRequestDay: result.timeRequestDay,
          timeRequestExpired: true,
        });
      case "resolved":
        return { resolution: result.resolution };
    }
  });

  /** HMAC-signed endpoint for device/AI-originated alerts (ai-engine, child agents). */
  app.post("/internal", async (req, reply) => {
    const arrivedAt = new Date();
    const rawBody = (req as { rawBody?: string }).rawBody;
    const auth = await authenticateInternalRequest(
      rawBody,
      req.headers["x-familyshield-signature"],
      req.headers as Record<string, string | string[] | undefined>,
    );
    if (!auth.valid) {
      return reply.code(401).send({ error: "invalid_signature", reason: auth.reason });
    }
    const parsed = InternalAlertSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { childId, deviceId, severity, category, title, body, dedupeKey: rawDedupeKey, attemptCount } = parsed.data;
    const dedupeKey = rawDedupeKey ?? undefined;
    // Provider attribution and delivery identity are assigned by the server. `windowTitle` is nothing a parent needs.
    const {
      windowTitle: _windowTitle,
      providerOutcomes: _providerOutcomes,
      pushDeliveryId: _pushDeliveryId,
      pushDeliverySeq: _pushDeliverySeq,
      pushDeliveries: _pushDeliveries,
      eventNotices: _eventNotices,
      summaryGroupedInto: _summaryGroupedInto,
      openGrant: _openGrant,
      openGrantRang: _openGrantRang,
      awaitingAct: _awaitingAct,
      ...rawClientMetadata
    } = parsed.data.metadata ?? {};
    const metadata = stripReservedSosMetadata(rawClientMetadata) ?? {};

    // #1647 follow-up: reserve `unpaired_by_parent_pin` strictly for its device-authenticated
    // `tamper` producer before generic alert metadata is accepted.
    if (metadata.type === PROTECTION_REMOVED_REASON_UNPAIRED_BY_PARENT_PIN) {
      if (!auth.device) {
        return reply.code(403).send({ error: "unpaired_by_parent_pin_device_only" });
      }
      if (category !== "tamper") {
        return reply.code(400).send({ error: "unpaired_by_parent_pin_requires_tamper" });
      }
    }

    // #628: only the computer itself knows that OSRA is being removed from it. This alert also reaches every parent.
    if (metadata.type === COMPUTER_REMOVED) {
      if (!auth.device) return reply.code(403).send({ error: "computer_removed_device_only" });
      if (category !== "tamper") return reply.code(400).send({ error: "computer_removed_requires_tamper" });
    }

    // Only the child's own phone knows that its first parent PIN was set. The alert reaches every parent, also one who
    // switched pushes off, so nobody else may send it.
    if (metadata.type === PARENT_PIN_SET) {
      if (!auth.device) return reply.code(403).send({ error: "parent_pin_set_device_only" });
      if (category !== "tamper") return reply.code(400).send({ error: "parent_pin_set_requires_tamper" });
    }

    // ADR-0098: this alert leaves Device admin out of "A permission is missing" for 10 minutes, so only the phone
    // itself may send it.
    if (metadata.type === BATTERY_SETTING_OPENED) {
      if (!auth.device) return reply.code(403).send({ error: "battery_setting_opened_device_only" });
      if (category !== "tamper") return reply.code(400).send({ error: "battery_setting_opened_requires_tamper" });
    }

    // #2024: written by `POST /v1/devices/:id/pin-unlock` alone; it reaches parents who switched pushes off.
    if (metadata.type === UNLOCKED_BY_PARENT_PIN) {
      return reply.code(403).send({ error: "unlocked_by_parent_pin_server_only" });
    }

    if (auth.device) {
      // Revocation is not checked here: sessionGuard refuses device JWTs, and an unpaired phone has no
      // row to sign with (#351).
      // P0-4: Prevent cross-child injection: signing device must belong to this child
      if (auth.device.childId && auth.device.childId !== childId) {
        return reply.code(400).send({ error: "cross_child_alert_forbidden" });
      }
      // If a deviceId was explicitly passed in body, it must match the signing device
      if (deviceId && deviceId !== auth.device.id) {
        return reply.code(400).send({ error: "device_mismatch" });
      }
    }

    const child = await prisma.child.findUnique({ where: { id: childId }, include: { family: { select: { region: true, timezone: true, timezoneSource: true } }, ruleSet: { select: { socialMonitoring: true } } } });
    if (!child) return reply.code(404).send({ error: "child_not_found" });
    // ADR-0008 §2b: withdrawal of consent stops collection.
    if (!(await assertProcessingAllowed(childId, reply))) return;
    // This alert carries the other person's number, so it ends where the calls and texts list does.
    if (category === "unknown_contact" && !callAndTextListOpen(child.family)) {
      return reply.code(403).send({ error: "calls_and_texts_not_available" });
    }
    if (isCallOrTextContactAlert(category, parsed.data.body) && !callTextListOn(child.ruleSet?.socialMonitoring)) {
      return reply.code(403).send({ error: "calls_and_texts_off" });
    }
    const reference = parsed.data.consentPeriod;
    if (reference && !NOT_BOUND_TO_PERIOD.has(category)) {
      const period = await loadConsentPeriod(childId);
      if (
        fromEndedPeriod(period, { reference }) &&
        !(JUDGED_BY_CAPTURE.has(category) && capturedInPresentPeriod(period, parsed.data.capturedAgoMs, arrivedAt))
      ) {
        return reply.code(403).send({ error: CONSENT_PERIOD_ENDED });
      }
    }
    // #2024: SOS goes first and never asks about the plan, not even whether it is paused. Ringing is the parents' own
    // act, and what happens only once has to reach them. The rest is dropped with a success, so an older app does not send it later.
    const always = category === "sos" || category === "ring" || (category === "tamper" && takenWhilePaused(metadata.type));
    if (!always && (await isPaused({ familyId: child.familyId }))) return reply.code(200).send({ dropped: "service_paused" });

    const effectiveDeviceId = deviceId ?? auth.device?.id;
    let acceptedMetadata = metadata;
    let effectiveDedupeKey = dedupeKey;
    let effectiveAttemptCount = attemptCount;
    if (category === "ring") {
      const ringId = typeof metadata?.ringId === "string" ? metadata.ringId.toLowerCase() : "";
      const command = /^[0-9a-f-]{36}$/.test(ringId)
        ? await prisma.deviceCommand.findUnique({ where: { id: ringId } })
        : null;
      if (!command || command.deviceId !== effectiveDeviceId || command.type !== "ring") {
        return reply.code(400).send({ error: "invalid_ring_command" });
      }
      acceptedMetadata = { ...metadata, ringId };
      if (metadata?.state === "child_dismissed") {
        const prefix = `ring:${ringId}:child_dismissed:`;
        const canonicalDedupe = dedupeKey?.toLowerCase() ?? "";
        const rawCount = canonicalDedupe.startsWith(prefix) ? canonicalDedupe.slice(prefix.length) : "";
        if (!/^[1-9][0-9]{0,3}$/.test(rawCount)) {
          return reply.code(400).send({ error: "invalid_ring_dedupe" });
        }
        const count = Number(rawCount);
        const bucket = Math.min(count, 10);
        // Security guard (#760): every stored dismissal key is derived here, not trusted from
        // the device. Counts 1–10 get their own row; every later count updates the tenth row
        // in place through `applyAttemptCount`, which also suppresses the push.
        effectiveDedupeKey = `${prefix}${bucket}`;
        effectiveAttemptCount = count;
      }
      if (metadata?.state === "timed_out" && metadata.afterRestart === true) {
        // Queue age is not ringing time: the first successful acknowledgement proves the alarm was applied.
        const appliedAt = command.status === "acked" ? command.ackedAt : null;
        const retryAfterSeconds = appliedAt
          ? Math.min(300, Math.ceil((appliedAt.getTime() + 300_000 - Date.now()) / 1000))
          : 300;
        if (retryAfterSeconds > 0) {
          return reply.code(200).send({ active: true, retryAfterSeconds });
        }
        acceptedMetadata.afterRestart = true;
      }
      // #760: the first ring report from the device proves the phone is ringing, so stop re-pushing.
      // For an after-restart timeout that is still within the 5-minute cap we return early above; the
      // command stays delivered so the re-push job keeps trying and the parent /ack can settle it.
      await ackRingCommandOnReport(command.deviceId, ringId, String(metadata?.state ?? ""));
    }
    // #1208: the phone's setup notice shares the server reminder's key (handled below, under the device lock).
    const setupNoticeDevice = auth.device && dedupeKey === incompleteDedupeKey(auth.device.id) ? auth.device : null;
    const heldDuringSetup = auth.device
      ? shouldHoldTamperDuringSetup(
          auth.device as unknown as SetupDevice,
          category,
          typeof metadata.type === "string" ? metadata.type : null,
          new Date(),
        )
      : false;

    const isUpdateDeclined = category === "update_declined";
    const isUpdateBlocked = isUpdateDeclined && acceptedMetadata.type === "update_blocked";
    const rawTargetBuild = isUpdateDeclined ? acceptedMetadata.targetBuild : undefined;
    const parsedTargetBuild =
      typeof rawTargetBuild === "number"
        ? rawTargetBuild
        : typeof rawTargetBuild === "string" && /^[1-9]\d*$/.test(rawTargetBuild.trim())
          ? Number.parseInt(rawTargetBuild.trim(), 10)
          : null;
    const updateDeclinedTargetBuild =
      parsedTargetBuild !== null && Number.isInteger(parsedTargetBuild) && parsedTargetBuild > 0
        ? parsedTargetBuild
        : null;
    const allowedUpdateReasons = new Set(["aborted", "blocked", "failure", "guide_dismissed"]);
    const updateDeclinedReason =
      isUpdateDeclined && !isUpdateBlocked && typeof acceptedMetadata.reason === "string" && allowedUpdateReasons.has(acceptedMetadata.reason)
        ? acceptedMetadata.reason
        : "aborted";
    const updateBlockedReason = acceptedMetadata.reason === "notifications_blocked" ||
      acceptedMetadata.reason === "verification_refused" ? acceptedMetadata.reason : "system_blocked";
    if (isUpdateBlocked) {
      acceptedMetadata = {
        type: "update_blocked",
        ...(updateDeclinedTargetBuild !== null ? { targetBuild: updateDeclinedTargetBuild } : {}),
        reason: updateBlockedReason,
      };
      if (effectiveDeviceId && updateDeclinedTargetBuild !== null) {
        effectiveDedupeKey = updateBlockedDedupeKey(effectiveDeviceId, updateDeclinedTargetBuild);
      }
    } else if (isUpdateDeclined) {
      acceptedMetadata = {
        type: "update_declined",
        ...(updateDeclinedTargetBuild !== null ? { targetBuild: updateDeclinedTargetBuild } : {}),
        reason: updateDeclinedReason,
      };
      if (effectiveDeviceId && updateDeclinedTargetBuild !== null) {
        effectiveDedupeKey = updateDeclinedDedupeKey(effectiveDeviceId, updateDeclinedTargetBuild);
      }
    }

    // #1706 (Claude ruling 7638064433): when accessibility comes back on after a reported off
    // episode, stamp `restoredAt` on open accessibility_off / accessibility alerts WITHOUT setting
    // `acknowledged: true` (the child phone never marks an alert reviewed), and store ONE calm
    // `info` update (`alertTitleAccessibilityRestored` / `alertBodyAccessibilityRestored`, deduped
    // per off/on pair, matching `location_restored`).
    const isAccessibilityRestored =
      category === "tamper" && acceptedMetadata.type === "accessibility_restored" && Boolean(effectiveDeviceId);
    if (isAccessibilityRestored && effectiveDeviceId) {
      await markOpenAccessibilityOffAlertsRestored({
        deviceId: effectiveDeviceId,
        familyId: child.familyId,
        restoredAt: new Date(),
        source: "accessibility_restored",
      }).catch((err) => req.log.warn({ err, deviceId: effectiveDeviceId }, "accessibility restored metadata stamp failed"));
    }

    // #1647 Part 2 (Item C): child phone clearing its pairing via the parent PIN posts
    // `unpaired_by_parent_pin` right before `clearPairing()`. Mark the enrollment offline/disconnected,
    // backfill `deviceFingerprint` if it was previously null (so the next re-pair from the same
    // physical phone retires this row cleanly under #1409), strip the fingerprint from alert metadata,
    // and emit an immediate critical tamper alert to the parent.
    const isUnpairedByParentPin =
      category === "tamper" && acceptedMetadata.type === "unpaired_by_parent_pin" && Boolean(auth.device);
    let effectiveTitle = title;
    let effectiveBody = body;
    let effectiveSeverity = severity;
    if (isUnpairedByParentPin && effectiveDeviceId) {
      const rawFp = acceptedMetadata.deviceFingerprint;
      const validFp = typeof rawFp === "string" && /^[0-9a-f]{64}$/.test(rawFp) ? rawFp : null;
      const nowUnpaired = new Date();
      try {
        await prisma.device.update({
          where: { id: effectiveDeviceId },
          data: {
            status: "offline",
            protectionRemovedAt: nowUnpaired,
            protectionRemovedReason: "unpaired_by_parent_pin",
          },
        });
        if (validFp) {
          await prisma.device.updateMany({
            where: { id: effectiveDeviceId, deviceFingerprint: null },
            data: { deviceFingerprint: validFp },
          });
        }
      } catch (err) {
        req.log.warn({ err, deviceId: effectiveDeviceId }, "unpaired_by_parent_pin device update failed");
      }
      acceptedMetadata = {
        type: "unpaired_by_parent_pin",
        titleKey: "alertTitleUnpairedByParentPin",
        bodyKey: "alertBodyUnpairedByParentPin",
      };
      effectiveTitle = "Phone disconnected";
      effectiveBody = `${child.displayName}'s phone was disconnected. Lock, Ring and alerts won't reach it until you connect it again.`;
      effectiveSeverity = "critical";
    }

    // #628: a computer could not put up the lock screen. The server names it, so nothing the computer says
    // about itself reaches the parent.
    const lockScreenMissingOn =
      category === "tamper" && acceptedMetadata.type === "lock_screen_missing" && auth.device
        ? computerNameInSentence(auth.device as unknown as { displayName?: string | null; model?: string | null })
        : null;
    if (lockScreenMissingOn !== null) {
      acceptedMetadata = { type: "lock_screen_missing" };
      effectiveTitle = "The lock screen isn't showing";
      effectiveBody = `OSRA can't show the lock screen on ${lockScreenMissingOn || "the computer"} right now and keeps trying. An error can cause this too. Please check the computer yourself.`;
      effectiveSeverity = "warning";
    }

    // #628: OSRA was removed from a computer. The computer says it once, right before its key is deleted, so from here
    // on it is offline and not "silent". One key for each pairing: the parent gets one alert, whatever is sent again.
    const removedComputer =
      acceptedMetadata.type === COMPUTER_REMOVED && auth.device
        ? { id: auth.device.id, name: computerNameInSentence(auth.device as unknown as { displayName?: string | null; model?: string | null }) }
        : null;
    if (removedComputer) {
      await prisma.device
        .update({
          where: { id: removedComputer.id },
          data: { status: "offline", protectionRemovedAt: arrivedAt, protectionRemovedReason: COMPUTER_REMOVED },
        })
        .catch((err: unknown) => req.log.warn({ err, deviceId: removedComputer.id }, "computer_removed device update failed"));
      acceptedMetadata = { type: COMPUTER_REMOVED };
      effectiveDedupeKey = `${COMPUTER_REMOVED}:${removedComputer.id}`;
      effectiveTitle = "OSRA was removed from a computer";
      effectiveBody = `OSRA was removed from ${removedComputer.name || "the computer"} with an administrator's password. OSRA's rules, alerts and SOS no longer work there. If you or another parent didn't do this, check the computer and set up OSRA on it again.`;
      effectiveSeverity = "critical";
    }

    // The words are the server's own: nothing the phone wrote reaches the parent.
    const isParentPinSet = acceptedMetadata.type === PARENT_PIN_SET;
    if (isParentPinSet) {
      acceptedMetadata = { type: PARENT_PIN_SET };
      effectiveTitle = "A parent PIN was set";
      effectiveBody = `A parent PIN was set in OSRA Kids on ${child.displayName}'s phone. If no parent did this, change the PIN.`;
      effectiveSeverity = "warning";
    }

    const isBatterySettingOpened = acceptedMetadata.type === BATTERY_SETTING_OPENED;
    const batterySettingOpenedAgo = isBatterySettingOpened ? openedAgo(acceptedMetadata.openedAgoMs) : null;
    if (isBatterySettingOpened) {
      // After a restart the phone knows the time only from its wall clock, which anyone can change: shown, never counted.
      const shownAgo = batterySettingOpenedAgo ?? openedAgo(acceptedMetadata.eventAgoMs);
      acceptedMetadata = {
        type: BATTERY_SETTING_OPENED,
        ...(shownAgo !== null ? { openedAt: new Date(arrivedAt.getTime() - shownAgo).toISOString() } : {}),
      };
      effectiveTitle = "OSRA's battery setting was opened";
      effectiveBody =
        "The parent PIN was used on your child's device to change OSRA's battery setting. Device admin, which protects OSRA from being removed, is off until the last step is done. If you or another parent didn't do this, check the device.";
      effectiveSeverity = "warning";
    }

    // The phone doesn't know the child's name, so the server writes the sentence.
    const isPreciseLocationOff = category === "tamper" && acceptedMetadata.type === "precise_location_off";
    if (isPreciseLocationOff) {
      acceptedMetadata = { type: "precise_location_off" };
      effectiveTitle = "Precise location was switched off";
      effectiveBody = `${child.displayName}'s phone now shares only a rough location. You may not get alerts when ${child.displayName} arrives or leaves. On that phone, turn on precise location for OSRA Kids.`;
    }

    const isStoppedRepeatedly = category === "tamper" && acceptedMetadata.type === "protection_stopped_repeatedly";
    if (isStoppedRepeatedly) {
      acceptedMetadata = { type: "protection_stopped_repeatedly" };
      effectiveTitle = "OSRA Kids was closed again and again";
      effectiveBody = `OSRA Kids was closed several times on ${child.displayName}'s phone, and protection was off for a few minutes. OSRA Kids starts again by itself.`;
    }

    if (isAccessibilityRestored) {
      acceptedMetadata = {
        type: "accessibility_restored",
      };
      effectiveTitle = "Accessibility turned back on";
      effectiveBody = "Accessibility is back on for this device. Protection has resumed.";
      effectiveSeverity = "info";
    }

    // #1811: helpline visits are alert-only (never blocked), severity warning, server-authoritative
    // service name lookup from pack.json (zero URL/path stored), deduped once per service per UTC day.
    const resolvedHelpline = category === "helpline_visit" ? resolveHelplineAlert(acceptedMetadata) : null;
    if (resolvedHelpline) {
      acceptedMetadata = resolvedHelpline.metadata;
      effectiveTitle = resolvedHelpline.title;
      effectiveBody = resolvedHelpline.body;
      effectiveSeverity = "warning";
    }

    // Claude's ruling on #841 finding 5: while the site-name flag is off, a blocked site is a count with no
    // host. The parent keeps the attempt; nothing in the row names a site, and the dedupe key groups by day.
    const redactSite = category === "web_threat" && !siteNamesEnabled();
    const safeMetadata = redactSite ? redactBlockedSiteHost(metadata) : acceptedMetadata;
    // ADR-0047: held retries share a separate namespace so a real post-setup event with the
    // producer's original key creates a new visible row instead of deduplicating the held one.
    const baseDedupeKey = resolvedHelpline ? resolvedHelpline.dedupeKey : effectiveDedupeKey;
    const safeDedupeKey = redactSite
      ? redactedBlockedSiteKey()
      : heldDuringSetup && baseDedupeKey
        ? `held|${baseDedupeKey}`
        : baseDedupeKey;

    // #1222 (Karim, 26 Nov): blocked sites and apps follow the #1139 grouped-alert rule. The first attempts
    // push, later ones are grouped and summarised every window, a quiet window starts a new row, and the day
    // follows the family's zone. The producer's per-UTC-day key only recognises a lost-response retry now.
    if ((category === "web_threat" || category === "app_blocked") && !heldDuringSetup) {
      let blockedDomains: string[] | undefined;
      if (category === "web_threat" && !redactSite) {
        const ruleSet = await prisma.ruleSet?.findUnique?.({
          where: { childId },
          select: { blockedDomains: true },
        });
        if (Array.isArray(ruleSet?.blockedDomains)) blockedDomains = ruleSet.blockedDomains;
      }
      const result = await recordBlockedAttempt({
        childId,
        familyId: child.familyId,
        childName: child.displayName,
        deviceId: effectiveDeviceId,
        timeZone: (child as { family?: { timezone?: string | null } | null }).family?.timezone ?? null,
        category,
        severity,
        title: redactSite ? GENERIC_WEB_THREAT_TITLE : title,
        body: redactSite ? GENERIC_WEB_THREAT_BODY : body,
        metadata: sanitizeAlertMetadata(safeMetadata) ?? {},
        siteNames: !redactSite,
        blockedDomains,
        producerKey: dedupeKey ?? null,
        producerAttemptCount: attemptCount ?? null,
      });
      return reply.code(result.created ? 201 : 200).send({ alert: result.alert });
    }

    // Phase 2a: one path creates the row, publishes the WS event and pushes to the parents' phones.
    // Issue #225: a repeated dedupeKey is a retry, not a new alert — 200 with the existing row.
    const input: RaiseAlertInput = {
      childId,
      familyId: child.familyId,
      deviceId: effectiveDeviceId,
      severity: isUpdateDeclined ? "warning" : effectiveSeverity,
      category,
      // A redacted web_threat carries no client text either: the title and body are free text that could
      // name a site, so the server owns both while the flag is off (Fable's blocker B).
      title: isUpdateBlocked
        ? `OSRA update needed on ${child.displayName}'s phone`
        : isUpdateDeclined
          ? "OSRA update not installed"
          : redactSite
            ? GENERIC_WEB_THREAT_TITLE
            : effectiveTitle,
      body: isUpdateBlocked
        ? updateBlockedAlertBody(updateBlockedReason)
        : isUpdateDeclined
          ? `${child.displayName} didn't install the OSRA update. Their phone stays on the old version until it's installed.`
          : redactSite
            ? GENERIC_WEB_THREAT_BODY
            : effectiveBody,
      ...(resolvedHelpline
        ? { bodyKey: resolvedHelpline.bodyKey, params: resolvedHelpline.params }
        : isUpdateBlocked
          ? { bodyKey: "alertBodyUpdateBlocked" as const, params: { childName: child.displayName } }
          : isUpdateDeclined
            ? { bodyKey: "alertBodyUpdateDeclined" as const, params: { childName: child.displayName } }
            : isUnpairedByParentPin
              ? { bodyKey: "alertBodyUnpairedByParentPin" as const, params: { childName: child.displayName } }
              : lockScreenMissingOn
                ? { bodyKey: "alertBodyLockScreenMissing" as const, params: { model: lockScreenMissingOn } }
                : removedComputer?.name
                  ? { bodyKey: "alertBodyComputerRemoved" as const, params: { model: removedComputer.name } }
                : isParentPinSet
                  ? { bodyKey: "alertBodyParentPinSet" as const, params: { childName: child.displayName } }
                  : isBatterySettingOpened
                    ? { bodyKey: "alertBodyBatterySettingOpened" as const, params: {} }
                    : isPreciseLocationOff
                      ? { bodyKey: "alertBodyPreciseLocationOff" as const, params: { childName: child.displayName } }
                      : isStoppedRepeatedly
                        ? { bodyKey: "alertBodyStoppedRepeatedly" as const, params: { childName: child.displayName } }
                        : ringAlertFields(category, acceptedMetadata, dedupeKey)),
      // #1066 B+E: the app alerts' body key is server-owned, because raiseAlert strips one a caller
      // supplies. Neon's adcfca98 finding 1: without this the row carried no key and every locale
      // rendered the agent's English. `appAlertBodyFields` returns {} for every other category, so it
      // cannot collide with the update-declined or unpaired pairs above.
      ...appAlertBodyFields(category, acceptedMetadata),
      // Issue #672: an SOS may carry where it was sent from, as the five flat keys the agent writes.
      // The location is normalised here — or dropped, keeping every other key — and never rejects the
      // alert: an SOS with no usable fix is still an SOS a parent must receive.
      metadata: sanitizeAlertMetadata(safeMetadata),
      dedupeKey: safeDedupeKey,
      attemptCount: effectiveAttemptCount,
      heldDuringSetup,
      childName: child.displayName,
    };

    if (setupNoticeDevice) {
      // Decided under the Device row lock with the server-validated grants (Codex, #1230 finding 2 and
      // osra-security#82/#87): open setup waits for the 30-minute check (#2167) or dedupes onto the pairing's one notice; a completed pairing that the
      // server sees missing a newly required grant gets one new notice with the latch kept; a completed pairing
      // with every required grant is a stale retry and writes nothing. Publish and push run after commit.
      const pairedAt = (setupNoticeDevice as unknown as SetupDevice).pairedAt;
      const outcome = await raisePhoneSetupNotice(setupNoticeDevice.id, pairedAt, { ...input, attemptCount: undefined });
      // Codex (osra-security#82 7204850059 point 1): the report explaining this notice may not be stored yet. A non-2xx
      // answer keeps the phone's notice queued (its worker retries), where a 200 drop would mark it posted.
      if (outcome === AWAIT_REPORT) return reply.code(409).header("Retry-After", "30").send({ retry: "awaiting_report" });
      // #2167: a 2xx, so the phone doesn't send it again. The server's own check has the notice from here.
      if (outcome === SETUP_WINDOW_OPEN) return reply.code(200).send({ dropped: SETUP_WINDOW_OPEN });
      if (!outcome) return reply.code(200).send({ dropped: "setup_complete" });
      return reply.code(outcome.deduplicated ? 200 : 201).send({ alert: outcome.alert });
    }
    // #2299: a permission turned off on the phone and the notice that it is missing are one thing for the parent.
    const turnedOff = auth.device && !heldDuringSetup && input.attemptCount === undefined
      ? permissionTurnedOff(category, acceptedMetadata.type)
      : null;
    const { alert, deduplicated } = auth.device && turnedOff
      ? await raisePermissionAct(
          { id: auth.device.id, pairedAt: (auth.device as unknown as SetupDevice).pairedAt },
          turnedOff,
          input,
        )
      : await raiseAlertOnce(input);
    // Only once the parent's alert is stored, and not again for a repeat of the same one.
    if (isBatterySettingOpened && effectiveDeviceId && !deduplicated) {
      await startAdminPause(effectiveDeviceId, batterySettingOpenedAgo);
    }
    return reply.code(deduplicated ? 200 : 201).send({ alert });
  });

}
