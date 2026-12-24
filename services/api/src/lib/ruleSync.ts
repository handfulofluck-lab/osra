import { prisma } from "../db.js";
import { publishJson } from "../redis.js";
import { DEFAULT_RULESET } from "./defaultRules.js";
import { enqueueDeviceCommand } from "./deviceCommands.js";
import { serviceFields } from "./pausedDevices.js";
import { chatCheckAvailability, closeChatCheckSwitches } from "./marketGate.js";
import { FAMILY_PREVIEW_SELECT, familyPreviewState, readPreviewMap } from "./incomingPreviews.js";
import { hasEnforcingPlan, PREMIUM_FEATURES } from "./planGate.js";
import { serviceOf } from "./servicePause.js";
import { siteNamesEnabled, suggestiveSiteAlertsEnabled } from "./siteNames.js";
import { normalizeE164Phone } from "./sms/index.js";

/** Explicit parent reply projected into the child's rule sync so open C-02/C-03 screens update live (#1295). */
export interface RequestDecisionProjection {
  requestType: "access" | "time";
  decision: "allowed" | "kept_blocked" | "grant" | "decline";
  packageId?: string;
  requestId?: string;
  minutes?: number;
  resolvedAt: string;
}

const REQUEST_DECISION_WINDOW_MS = 2 * 60 * 60 * 1000;
const REQUEST_DECISION_LIMIT = 20;

export async function loadRecentRequestDecisions(
  childId: string,
  nowMs: number = Date.now(),
): Promise<RequestDecisionProjection[]> {
  const cutoff = new Date(nowMs - REQUEST_DECISION_WINDOW_MS);
  const rows = await prisma.alert.findMany({
    where: {
      childId,
      acknowledged: true,
      heldDuringSetup: false,
      category: "app_blocked",
      OR: [
        { accessRequestResolution: { is: { resolvedAt: { gte: cutoff } } } },
        { timeRequestResolution: { is: { resolvedAt: { gte: cutoff } } } },
      ],
    },
    include: { accessRequestResolution: true, timeRequestResolution: true },
    orderBy: { createdAt: "desc" },
    take: REQUEST_DECISION_LIMIT,
  });
  if (!Array.isArray(rows) || rows.length === 0) return [];

  const out: RequestDecisionProjection[] = [];
  for (const row of rows as Array<{
    metadata?: unknown;
    accessRequestResolution?: { action?: unknown; resolvedAt?: Date | string } | null;
    timeRequestResolution?: { action?: unknown; minutes?: number | null; resolvedAt?: Date | string } | null;
  }>) {
    const meta = row.metadata && typeof row.metadata === "object" ? (row.metadata as Record<string, unknown>) : {};
    const requestId = typeof meta.requestId === "string" && meta.requestId.trim() ? meta.requestId.trim() : undefined;
    const access = row.accessRequestResolution;
    if (access && (access.action === "allowed" || access.action === "kept_blocked")) {
      const resolvedAt = access.resolvedAt instanceof Date ? access.resolvedAt : new Date(String(access.resolvedAt ?? ""));
      if (!Number.isNaN(resolvedAt.getTime()) && resolvedAt.getTime() >= cutoff.getTime()) {
        const packageId = typeof meta.packageId === "string" && meta.packageId.trim() ? meta.packageId.trim() : undefined;
        out.push({
          requestType: "access",
          decision: access.action,
          ...(packageId ? { packageId } : {}),
          ...(requestId ? { requestId } : {}),
          resolvedAt: resolvedAt.toISOString(),
        });
      }
      continue;
    }
    const time = row.timeRequestResolution;
    if (time && (time.action === "grant" || time.action === "decline")) {
      const resolvedAt = time.resolvedAt instanceof Date ? time.resolvedAt : new Date(String(time.resolvedAt ?? ""));
      if (!Number.isNaN(resolvedAt.getTime()) && resolvedAt.getTime() >= cutoff.getTime()) {
        out.push({
          requestType: "time",
          decision: time.action,
          ...(typeof time.minutes === "number" && time.minutes > 0 ? { minutes: time.minutes } : {}),
          ...(requestId ? { requestId } : {}),
          resolvedAt: resolvedAt.toISOString(),
        });
      }
    }
  }
  return out;
}

/**
 * F7: at most this many adults' names reach a child device, each cut to this many Unicode code points
 * (not UTF-16 code units, so an emoji is never split into a lone surrogate the client's JSON decoder rejects).
 */
export const AGENT_ADULT_NAMES_MAX = 4;
export const AGENT_ADULT_NAME_CHARS = 40;

/**
 * F7 (child screens C-01 / C-03): the family adults' display names the child app may show, such as
 * "Ask Karim". Owner first, then in join order. Names only, never ids, emails or roles. An empty list
 * means the client uses its "your parents" fallback; the client picks the wording with ICU plural/select.
 */
export async function agentAdultNames(familyId: string): Promise<string[]> {
  const parents = await prisma.parent.findMany({
    where: { familyId },
    select: { displayName: true, role: true, createdAt: true },
    orderBy: { createdAt: "asc" },
  });
  return [...(parents ?? [])]
    .sort((a, b) => (a.role === "owner" ? 0 : 1) - (b.role === "owner" ? 0 : 1))
    .map((p) => (typeof p.displayName === "string" ? Array.from(p.displayName.trim()).slice(0, AGENT_ADULT_NAME_CHARS).join("").trim() : ""))
    .filter((name) => name.length > 0)
    .slice(0, AGENT_ADULT_NAMES_MAX);
}

/**
 * #1172: what an agent receives for a Bedtime the parent switched off. The times are blanked, because every
 * agent build already ignores a bedtime it cannot parse (Android `parseHhMm`, Windows `TryTime`, iOS
 * `parseHHMM`), so an older build that has never heard of `bedtimeEnabled` stops enforcing it too. The parent
 * keeps the stored times, so switching Bedtime back on restores them.
 */
export function agentBedtime<T extends Record<string, unknown>>(ruleSet: T): T {
  const st = ruleSet.screenTime as Record<string, unknown> | undefined;
  if (!st || st.bedtimeEnabled !== false) return ruleSet;
  return { ...ruleSet, screenTime: { ...st, bedtimeStart: "", bedtimeEnd: "" } };
}

/**
 * #1172 / #1202: what an agent receives for School hours the parent switched off: no school-window days
 * (`schoolHours.days = []`), so every older and newer agent build disables the school-hours block window,
 * while preserving the family's configured weekday set on `screenTime.schoolDays` so #1202 weekend-day
 * limits (e.g. Fri/Sat for a Sun–Thu family) still match the parent editor when School hours are off.
 */
export function agentSchoolHours<T extends Record<string, unknown>>(ruleSet: T): T {
  const st = ruleSet.screenTime as Record<string, unknown> | undefined;
  if (!st || st.schoolHoursEnabled !== false) return ruleSet;
  const school = (st.schoolHours as Record<string, unknown> | undefined) ?? {};
  const schoolDays = Array.isArray(st.schoolDays)
    ? st.schoolDays
    : Array.isArray(school.days)
      ? school.days
      : [];
  return { ...ruleSet, screenTime: { ...st, schoolDays, schoolHours: { ...school, days: [] } } };
}

/** #2024: the family's rules with nothing switched on, so an app that has never heard of a pause holds nothing back. */
export function pausedRules<T extends Record<string, unknown>>(rules: T): T {
  const st = rules.screenTime as Record<string, unknown>;
  return {
    ...rules,
    screenTime: {
      ...st,
      // 1440 is "no limit" in every app.
      dailyLimitMinutes: 1440, weekendLimitMinutes: 1440,
      bedtimeStart: "", bedtimeEnd: "", bedtimeEnabled: false,
      schoolHoursEnabled: false, schoolHours: { ...(st.schoolHours as object | undefined), days: [] },
    },
    webFilter: { blockedCategories: [], allowedDomains: [], blockedDomains: [], safeSearchEnforced: false, youtubeRestrictedMode: "off" },
    appRules: [], routines: [], appGroupRules: [],
    siteNames: false, suggestiveSiteAlerts: false, incomingPreviewsEnabled: false,
    socialMonitoring: Object.fromEntries(Object.keys({ ...DEFAULT_RULESET.socialMonitoring, ...(rules.socialMonitoring as object | undefined) }).map((app) => [app, false])),
  };
}

/**
 * The agent's view of a ruleset: premium features dropped when the family has no enforcing plan, and
 * (F7) `adultNames` added. Every device-facing path (GET as a device, the Redis publish) goes through here.
 * Parents keep their stored rules after a lapse; only the agent's enforcement projection is filtered.
 */
export async function filterAgentRules<T extends Record<string, unknown>>(childId: string, input: T): Promise<T> {
  const ruleSet = { ...agentSchoolHours(agentBedtime(input)) };
  delete ruleSet.socialMonitoringOrigin;
  const child = await prisma.child.findUnique({
    where: { id: childId },
    // ADR-0076: the family preview switch and its version ride the lookup this projection already makes.
    select: {
      familyId: true,
      family: { select: { ...FAMILY_PREVIEW_SELECT, region: true, timezone: true, timezoneSource: true } },
    },
  });
  // #1372: where Chat Check is not released the phone is told to read no chat app and no message preview, whatever
  // the parent stored.
  const noSignals = { region: null, timezone: null, timezoneSource: null };
  const chatCheckOpen = chatCheckAvailability(child?.family ?? noSignals).available;
  if (!chatCheckOpen) {
    Object.assign(ruleSet, { socialMonitoring: closeChatCheckSwitches(ruleSet.socialMonitoring) });
  }
  const parents = child ? await prisma.parent.findMany({
    where: { familyId: child.familyId },
    select: { id: true, displayName: true, role: true, phoneNumber: true, phoneVerifiedAt: true, createdAt: true },
  }) : [];
  const contacts = parents.flatMap((parent) => {
    if ((parent.role !== "owner" && parent.role !== "co-parent") || !parent.phoneVerifiedAt) return [];
    const phoneE164 = normalizeE164Phone(parent.phoneNumber);
    return phoneE164 ? [{ parent, phoneE164 }] : [];
  }).sort((a, b) =>
    Number(a.parent.role !== "owner") - Number(b.parent.role !== "owner") ||
    a.parent.createdAt.getTime() - b.parent.createdAt.getTime() ||
    a.parent.id.localeCompare(b.parent.id)
  ).slice(0, 2).map(({ parent, phoneE164 }) => ({ displayName: parent.displayName, phoneE164 }));
  const recentRequestDecisions = await loadRecentRequestDecisions(childId);
  // F7: a names lookup that fails must not stop rules reaching the phone: the client falls back to "your parents".
  const adultNames = child?.familyId ? await agentAdultNames(child.familyId).catch(() => []) : [];
  // Not caught: without an answer here the device keeps the rules it has.
  const service = child?.familyId ? await serviceOf({ familyId: child.familyId }) : null;
  const rules = service?.state === "paused" ? pausedRules : <R>(same: R) => same;
  const projected = rules({
    ...ruleSet,
    suggestiveSiteAlerts: suggestiveSiteAlertsEnabled(),
    parentCall: { contacts },
    adultNames,
    ...serviceFields(service),
    // ADR-0076 (#1981): both switches reach the phone. The child's own map is already in the ruleset.
    ...familyPreviewState(child?.family),
    ...(chatCheckOpen ? {} : { incomingPreviewsEnabled: false }),
    ...(recentRequestDecisions.length > 0 ? { recentRequestDecisions } : {}),
  });
  const features = Object.keys(PREMIUM_FEATURES);
  if (!features.length) return projected;
  if (child && await hasEnforcingPlan(child.familyId)) return projected;
  const filtered = { ...projected };
  for (const feature of features) delete filtered[feature];
  return filtered;
}

/** Normalize legacy `"x"` socialMonitoring key to canonical `"twitter"` when `"twitter"` is absent (#1036). */
export function normalizeSocialMonitoring(raw: unknown): Record<string, boolean> {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return {};
  const out: Record<string, boolean> = { ...(raw as Record<string, boolean>) };
  if (!Object.hasOwn(out, "twitter") && Object.hasOwn(out, "x") && typeof out.x === "boolean") {
    out.twitter = out.x;
  }
  return out;
}

/** Map a flat Prisma RuleSet row to the nested API shape shared with agents. */
export function toApiRuleSet(row: Record<string, unknown>) {
  return {
    id: row.id,
    childId: row.childId,
    screenTime: {
      dailyLimitMinutes: row.dailyLimitMinutes,
      weekendLimitMinutes: row.weekendLimitMinutes,
      bedtimeStart: row.bedtimeStart,
      bedtimeEnd: row.bedtimeEnd,
      // #1172: rows from before the column read true, the migration's default.
      bedtimeEnabled: (row.bedtimeEnabled as boolean | undefined) ?? true,
      schoolHoursEnabled: (row.schoolHoursEnabled as boolean | undefined) ?? true,
      schoolHours: {
        start: row.schoolHoursStart,
        end: row.schoolHoursEnd,
        days: row.schoolDays,
      },
    },
    webFilter: {
      blockedCategories: row.blockedCategories,
      allowedDomains: row.allowedDomains,
      blockedDomains: row.blockedDomains,
      safeSearchEnforced: row.safeSearchEnforced,
      youtubeRestrictedMode: (row.youtubeRestrictedMode as string) ?? "strict",
    },
    appRules: row.appRules,
    routines: row.routines,
    // ADR-0037 PR B3: rows from before the column read [] (the migration's default).
    appGroupRules: (row.appGroupRules as unknown[]) ?? [],
    alwaysAllowedApps: row.alwaysAllowedApps,
    bonusMinutesToday: row.bonusMinutesToday,
    /**
     * #830 gating: the agent may capture site names only when the server flag is on. It is part of the
     * rule projection because that is how the agent learns everything else it must honour, and an agent
     * that has not synced since the flag went on behaves like one on a server where it is off.
     */
    siteNames: siteNamesEnabled(),
    socialMonitoring: normalizeSocialMonitoring(row.socialMonitoring),
    socialMonitoringOrigin: row.socialMonitoringOrigin === "seeded"
      ? "seeded"
      : row.socialMonitoringOrigin === "submitted" ? "submitted" : "unknown",
    incomingPreviews: readPreviewMap(row.incomingPreviews) as Record<string, boolean>,
    contactAllowlist: (row.contactAllowlist as string[]) ?? [],
    updatedAt: row.updatedAt,
    // Issue #475: the version the parent app compares against what the device has applied. Older rows
    // created before this column existed read 1, which matches the migration's default.
    rulesVersion: (row.rulesVersion as number) ?? 1,
  };
}

/**
 * #1394 review (Claude, 7315494522): a verified or changed parent phone changes the `parentCall`
 * contacts projected into the child rules. Bump every child's rules version in the family and
 * republish, so each child picks the new contact list up on its next sync. A family with no ruleset
 * yet serves defaults, so a child without a row is skipped rather than created here.
 */
export async function republishRulesAfterParentPhoneChange(
  familyId: string,
  reason = "parent_phone_changed",
): Promise<void> {
  const children = await prisma.child.findMany({ where: { familyId }, select: { id: true } });
  for (const child of children) {
    const bumped = await prisma.ruleSet.updateMany({
      where: { childId: child.id },
      data: { rulesVersion: { increment: 1 } },
    });
    if (bumped.count > 0) await publishChildRules(child.id, reason);
  }
}

/**
 * Publish the child's current ruleset to `child:<id>:rules` and enqueue
 * `rules_updated` on every device so agents re-fetch. Shared by the rules
 * routes, bonus grants (#10) and geofence routine auto-apply (#23).
 */
export async function publishChildRules(childId: string, reason = "rules_changed"): Promise<void> {
  const row = await prisma.ruleSet.findUnique({ where: { childId } });
  // No ruleset yet: agents keep serving defaults, so there is nothing to push.
  if (!row) return;
  await publishJson(`child:${childId}:rules`, await filterAgentRules(childId, toApiRuleSet(row as unknown as Record<string, unknown>)));
  const devices = await prisma.device.findMany({ where: { childId }, select: { id: true } });
  for (const { id } of devices) {
    // Codex (#1237 round 3): a routine refresh carries the committed revision it published, so the coalescer
    // can tell it apart from an older adult save (the coalescer also fills it in when a caller has none).
    await enqueueDeviceCommand(id, "rules_updated", typeof row.rulesVersion === "number" ? { reason, rulesVersion: row.rulesVersion } : { reason });
  }
}

/**
 * ADR-0076 (#1981): the family preview switch changed. Tell every device of every child, including a child that is
 * still on default rules, without writing any child's rules or version. One failed phone does not stop the others.
 */
export async function publishFamilyPreviewChange(familyId: string): Promise<void> {
  const children = await prisma.child.findMany({
    where: { familyId },
    select: { id: true, ruleSet: true, devices: { select: { id: true } } },
  });
  const results = await Promise.allSettled(children.map(async ({ id: childId, ruleSet, devices }) => {
    const rules = ruleSet
      ? toApiRuleSet(ruleSet as unknown as Record<string, unknown>)
      : ({ childId, ...DEFAULT_RULESET } as Record<string, unknown>);
    const sent = await Promise.allSettled([
      ...devices.map(({ id }) => enqueueDeviceCommand(id, "rules_updated", { reason: "incoming_previews_changed" })),
      filterAgentRules(childId, rules).then((api) => publishJson(`child:${childId}:rules`, api)),
    ]);
    const failed = sent.find((r) => r.status === "rejected");
    if (failed) throw (failed as PromiseRejectedResult).reason;
  }));
  const failed = results.find((r) => r.status === "rejected");
  if (failed) throw (failed as PromiseRejectedResult).reason;
}

/**
 * #1295: Wake every paired device for a child after an explicit request decision (Keep blocked or
 * Decline) even when the child is still on default rules (no stored RuleSet row yet). Uses the
 * existing `rules_updated` command so older Android/iOS agents stay 100% compatible while updated
 * agents pull `recentRequestDecisions` from `GET /v1/rules/:childId`.
 */
export async function notifyDevicesForRequestDecision(childId: string, reason: string): Promise<void> {
  const row = await prisma.ruleSet.findUnique({ where: { childId } });
  const apiRules = row
    ? toApiRuleSet(row as unknown as Record<string, unknown>)
    : ({ childId, ...DEFAULT_RULESET } as Record<string, unknown>);
  await publishJson(`child:${childId}:rules`, await filterAgentRules(childId, apiRules));
  const devices = await prisma.device.findMany({
    where: { childId, pairedAt: { not: null } },
    select: { id: true },
  });
  if (!Array.isArray(devices)) return;
  const payload = row && typeof row.rulesVersion === "number"
    ? { reason, rulesVersion: row.rulesVersion }
    : { reason };
  for (const { id } of devices) {
    await enqueueDeviceCommand(id, "rules_updated", payload);
  }
}
