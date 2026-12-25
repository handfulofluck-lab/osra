import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { publishJson } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { requireParent, requireFamily, requirePermission } from "../middleware/requireFamily.js";
import { requireConsent } from "../middleware/requireConsent.js";
import { assertDeviceReadAllowed } from "../lib/consent.js";
import { enqueueDeviceCommand } from "../lib/deviceCommands.js";
import { DEFAULT_RULESET } from "../lib/defaultRules.js";
import {
  FAMILY_PREVIEW_SELECT,
  IncomingPreviewMapSchema,
  familyPreviewState,
  newlyEnabledApps,
  nextPreviewRevisions,
  previewSaveRefusal,
  readPreviewMap,
  readPreviewRevisions,
  type IncomingPreviewMap,
  type PreviewRevisions,
  type PreviewSaveRefusal,
} from "../lib/incomingPreviews.js";
import { filterAgentRules, toApiRuleSet } from "../lib/ruleSync.js";
import { actingAdultName, withByName } from "../lib/actingAdult.js";
import { reconcileAccessRequests } from "../lib/accessRequests.js";
import { touchAgentLastSeen } from "../lib/pollCadence.js";
import { APP_GROUPS_MAX } from "@familyshield/shared-types";

// Kept as a re-export so existing importers (controls.ts) keep working while the
// shared mapper lives in lib with the publish fan-out (no routes↔routes imports).
export { toApiRuleSet };

const MINUTES_PER_DAY = 1440;
const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;

const ScreenTimeSchema = z.object({
  // #505: a daily limit is at most the minutes in a day. The parent app's slider stops at 600; the cap
  // here is the day, so a parent who stored more elsewhere is not refused on save.
  dailyLimitMinutes: z.number().int().min(0).max(MINUTES_PER_DAY),
  weekendLimitMinutes: z.number().int().min(0).max(MINUTES_PER_DAY),
  bedtimeStart: z.string().regex(HHMM),
  bedtimeEnd: z.string().regex(HHMM),
  // #1172: optional so an older parent app that sends a full ruleset without it leaves the stored value alone.
  bedtimeEnabled: z.boolean().optional(),
  // #1172: same for School hours. Off means no school-hours blocking; the days stay for the limits editor.
  schoolHoursEnabled: z.boolean().optional(),
  // #1627: the parent's yes to school hours on an iPhone. Absent keeps the stored answer, as above.
  schoolHoursOnIphone: z.boolean().optional(),
  schoolHours: z.object({
    start: z.string().regex(HHMM),
    end: z.string().regex(HHMM),
    // Canonical day encoding is 1=Mon..7=Sun across parent app, agents and API (BUG-002):
    // 0 is rejected so a stored 0 can never produce an out-of-range UI index downstream.
    days: z.array(z.number().int().min(1).max(7)),
  }),
});

const WebFilterSchema = z.object({
  blockedCategories: z.array(z.string().max(255)).max(100),
  allowedDomains: z.array(z.string().max(255)).max(1000),
  blockedDomains: z.array(z.string().max(255)).max(1000),
  safeSearchEnforced: z.boolean(),
  youtubeRestrictedMode: z.enum(["strict", "moderate", "off"]).optional(),
});

const AppRuleSchema = z.object({
  packageId: z.string().min(1),
  appName: z.string().min(1),
  action: z.enum(["allow", "block", "time_limit"]),
  // #508 review: a per-app daily limit is at most a day, like the screen-time limits above.
  dailyLimitMinutes: z.number().int().min(0).max(MINUTES_PER_DAY).optional(),
});

/**
 * ADR-0037 PR B3: a rule on an iPhone app group. The id is the UUID the phone made and reported in
 * `DeviceSetup.groups`; the server never learns what is in the group, so `block` is all it can say (limits are
 * PR C). At most as many rules as a phone can have groups, one per group.
 */
const AppGroupRuleSchema = z.object({ groupId: z.string().uuid(), action: z.literal("block") }).strict();
const AppGroupRulesSchema = z
  .array(AppGroupRuleSchema)
  .max(APP_GROUPS_MAX)
  .refine((rules) => new Set(rules.map((r) => r.groupId.toLowerCase())).size === rules.length, {
    message: "a group has at most one rule",
  });

const RoutineSchema = z.object({
  id: z.string().min(1).optional(),
  name: z.string().min(1),
  startTime: z.string().regex(HHMM),
  endTime: z.string().regex(HHMM),
  days: z.array(z.number().int().min(1).max(7)),
  blockedApps: z.array(z.string()),
  allowedApps: z.array(z.string()),
  // #1627: true blocks the whole iPhone during the routine, false nothing. Absent: the parent was not asked yet.
  blocksIphone: z.boolean().optional(),
});
type RoutineInput = z.infer<typeof RoutineSchema>;

/** #1627: an older parent app saves its routines without the iPhone answer. It must not take the answer away. */
function keepIphoneAnswers(next: RoutineInput[], stored: unknown): RoutineInput[] {
  const answers = new Map(
    ((stored as RoutineInput[] | null) ?? []).map((r) => [r.id, r.blocksIphone] as const),
  );
  return next.map((r) => {
    const answer = r.id === undefined ? undefined : answers.get(r.id);
    return r.blocksIphone === undefined && answer !== undefined ? { ...r, blocksIphone: answer } : r;
  });
}

const RuleSetInputSchema = z.object({
  screenTime: ScreenTimeSchema,
  webFilter: WebFilterSchema,
  appRules: z.array(AppRuleSchema),
  routines: z.array(RoutineSchema),
  // Optional on PUT: a writer that does not know the field (today's parent app) must not clear it.
  appGroupRules: AppGroupRulesSchema.optional(),
  alwaysAllowedApps: z.array(z.string()).default([]),
  allowOverlap: z.boolean().optional(),
  // NOTE: socialMonitoring maps app names (whatsapp, tiktok, ...) to capture-enabled flags;
  // contactAllowlist holds normalized phone numbers that bypass social scanning (#27).
  socialMonitoring: z.record(z.boolean()).default({}),
  contactAllowlist: z.array(z.string()).default([]),
  // ADR-0066: only an explicit, revision-checked selection advances server-owned provenance.
  socialMonitoringSelection: z.boolean().optional(),
  // Zero means "no row expected" for the first selection; positive values match the stored version.
  expectedRulesVersion: z.number().int().min(0).optional(),
  // ADR-0076 (#1981): the child's preview switches. Absent keeps what is stored, and so does an absent app.
  incomingPreviews: IncomingPreviewMapSchema.optional(),
  // The family version the parent saw. Needed only by a save that turns a preview switch on.
  expectedIncomingPreviewsVersion: z.number().int().min(0).optional(),
});

const RuleSetPatchSchema = z.object({
  screenTime: ScreenTimeSchema.partial().optional(),
  webFilter: WebFilterSchema.partial().optional(),
  appRules: z.array(AppRuleSchema).optional(),
  routines: z.array(RoutineSchema).optional(),
  appGroupRules: AppGroupRulesSchema.optional(),
  alwaysAllowedApps: z.array(z.string()).optional(),
  allowOverlap: z.boolean().optional(),
  socialMonitoring: z.record(z.boolean()).optional(),
  contactAllowlist: z.array(z.string()).optional(),
  socialMonitoringSelection: z.boolean().optional(),
  expectedRulesVersion: z.number().int().min(0).optional(),
  // ADR-0076 (#1981): the child's preview switches. Absent keeps what is stored, and so does an absent app.
  incomingPreviews: IncomingPreviewMapSchema.optional(),
  // The family version the parent saw. Needed only by a save that turns a preview switch on.
  expectedIncomingPreviewsVersion: z.number().int().min(0).optional(),
});

type SocialMonitoringOrigin = "seeded" | "submitted" | "unknown";

function rulesVersionConflict(expected: number | undefined, existing: { rulesVersion?: unknown } | null) {
  if (expected === undefined) return null;
  const currentRulesVersion = existing ? ((existing.rulesVersion as number | undefined) ?? 1) : 0;
  return expected === currentRulesVersion ? null : { error: "rules_version_conflict" as const, currentRulesVersion };
}

function sameSocialMonitoring(a: Record<string, boolean>, b: Record<string, boolean>): boolean {
  const aKeys = Object.keys(a);
  const bKeys = Object.keys(b);
  return aKeys.length === bKeys.length && aKeys.every((key) => Object.hasOwn(b, key) && a[key] === b[key]);
}

function nextSocialMonitoringOrigin(
  storedOrigin: string,
  next: Record<string, boolean>,
  stored: Record<string, boolean>,
  explicitSelection: boolean,
): SocialMonitoringOrigin {
  const knownOrigin: SocialMonitoringOrigin = storedOrigin === "seeded" || storedOrigin === "submitted"
    ? storedOrigin
    : "unknown";
  if (explicitSelection) return "submitted";
  if (sameSocialMonitoring(next, stored)) return knownOrigin;
  return knownOrigin === "submitted" ? "submitted" : "unknown";
}

/** The parent switch for searches in other apps (#1856); see [withStoredInAppSearch]. */
export const IN_APP_SEARCH_KEY = "in_app_search";

/**
 * #1863 / osra-security#157 (lead decision 7682011421): a write that is not revision-checked (an unversioned full
 * `PUT`, which every Parent build before #1856 sends, or the section `PATCH`) keeps the stored `in_app_search`
 * exactly as it is: it cannot turn it on, turn it off or create it. Only the guarded `PUT` with
 * `expectedRulesVersion` changes it. An absent stored key stays absent and still reads as off
 * ([DEFAULT_IN_APP_SEARCH_ENABLED]). Callers apply this only when a ruleset row exists: with no row there is no
 * guardian's choice to protect, and the first save (which has no revision to send) must stick (lead, 14 Dec, after
 * Codex's no-row finding in osra-security#157).
 */
export function withStoredInAppSearch(
  next: Record<string, boolean>,
  stored: Record<string, boolean>,
): Record<string, boolean> {
  const out = { ...next };
  delete out[IN_APP_SEARCH_KEY];
  if (typeof stored[IN_APP_SEARCH_KEY] === "boolean") out[IN_APP_SEARCH_KEY] = stored[IN_APP_SEARCH_KEY];
  return out;
}

type RulesTx = Pick<typeof prisma, "family">;

/**
 * ADR-0076 (#1981): the preview map a save stores, or why the save is refused.
 *
 * Runs inside the save's transaction, after the revision check. The family row needs no lock: a family switch-off
 * that commits between this check and the write leaves the same state as a save that came just before it, and the
 * server admits nothing while the family switch is off.
 */
async function resolvePreviewSave(
  tx: RulesTx,
  familyId: string,
  data: {
    incomingPreviews?: IncomingPreviewMap;
    expectedRulesVersion?: number;
    expectedIncomingPreviewsVersion?: number;
  },
  existing: { incomingPreviews?: unknown; incomingPreviewRevisions?: unknown } | null,
): Promise<{ ok: true; map: IncomingPreviewMap; revisions: PreviewRevisions } | ({ ok: false } & PreviewSaveRefusal)> {
  const stored = readPreviewMap(existing?.incomingPreviews);
  const revisions = readPreviewRevisions(existing?.incomingPreviewRevisions);
  const requested = data.incomingPreviews;
  if (requested === undefined) return { ok: true, map: stored, revisions };
  let family = familyPreviewState(null);
  if (newlyEnabledApps(requested, stored).length > 0) {
    family = familyPreviewState(
      await tx.family.findUnique({ where: { id: familyId }, select: FAMILY_PREVIEW_SELECT }),
    );
  }
  const refusal = previewSaveRefusal({
    requested,
    stored,
    expectedRulesVersion: data.expectedRulesVersion,
    expectedFamilyVersion: data.expectedIncomingPreviewsVersion,
    family,
  });
  if (refusal) return { ok: false, ...refusal };
  const map = { ...stored, ...requested };
  return { ok: true, map, revisions: nextPreviewRevisions(revisions, stored, map) };
}

/** Convert "HH:MM" to minutes since midnight. */
export function toMinutes(hhmm: string): number {
  const [h, m] = hhmm.split(":").map(Number);
  return h * 60 + m;
}

/** True when two daily windows (supporting overnight wrap) share any minute. */
export function windowsOverlap(start1: string, end1: string, start2: string, end2: string): boolean {
  const day = 1440;
  const s1 = toMinutes(start1);
  const e1 = toMinutes(end1);
  const s2 = toMinutes(start2);
  const e2 = toMinutes(end2);
  const covers = (s: number, e: number, t: number) =>
    s === e ? true : s < e ? t >= s && t < e : t >= s || t < e;
  // Sample the second window's boundary minutes against the first window.
  return covers(s1, e1, s2) || covers(s1, e1, (e2 - 1 + day) % day) ||
    covers(s2, e2, s1) || covers(s2, e2, (e1 - 1 + day) % day);
}

/** Push a rules_updated command to every device of the child so HTTP-polling agents refresh. */
async function notifyDevices(childId: string, byName?: string, rulesVersion?: unknown): Promise<void> {
  // Codex (#1237 [Sat] 1): the committed version travels with the notice, so an older overlapping edit that
  // finishes last cannot replace the newer adult on the coalesced row.
  const base: Record<string, unknown> = { reason: "rules_changed" };
  if (typeof rulesVersion === "number" && Number.isSafeInteger(rulesVersion)) base.rulesVersion = rulesVersion;
  const devices = await prisma.device.findMany({ where: { childId }, select: { id: true } });
  for (const { id } of devices) {
    await enqueueDeviceCommand(id, "rules_updated", withByName(base, byName));
  }
}

async function publishResolvedAlerts(familyId: string, alerts: unknown[]): Promise<void> {
  for (const alert of alerts) {
    await publishFamilyEvent(familyId, { type: "alert", payload: alert, ts: new Date().toISOString() });
  }
}

/** Map the nested API shape back to flat Prisma RuleSet columns. */
function toRow(
  data: z.infer<typeof RuleSetInputSchema>,
  childId: string,
  socialMonitoringOrigin: SocialMonitoringOrigin,
  previews: { map: IncomingPreviewMap; revisions: PreviewRevisions },
) {
  return {
    childId,
    dailyLimitMinutes: data.screenTime.dailyLimitMinutes,
    weekendLimitMinutes: data.screenTime.weekendLimitMinutes,
    bedtimeStart: data.screenTime.bedtimeStart,
    bedtimeEnd: data.screenTime.bedtimeEnd,
    ...(data.screenTime.bedtimeEnabled === undefined ? {} : { bedtimeEnabled: data.screenTime.bedtimeEnabled }),
    ...(data.screenTime.schoolHoursEnabled === undefined ? {} : { schoolHoursEnabled: data.screenTime.schoolHoursEnabled }),
    ...(data.screenTime.schoolHoursOnIphone === undefined ? {} : { schoolHoursOnIphone: data.screenTime.schoolHoursOnIphone }),
    schoolHoursStart: data.screenTime.schoolHours.start,
    schoolHoursEnd: data.screenTime.schoolHours.end,
    schoolDays: data.screenTime.schoolHours.days,
    blockedCategories: data.webFilter.blockedCategories,
    allowedDomains: data.webFilter.allowedDomains,
    blockedDomains: data.webFilter.blockedDomains,
    safeSearchEnforced: data.webFilter.safeSearchEnforced,
    youtubeRestrictedMode: data.webFilter.youtubeRestrictedMode ?? "strict",
    appRules: data.appRules,
    routines: data.routines,
    // Absent = keep what is stored (the column defaults to [] on create); [] clears.
    ...(data.appGroupRules !== undefined && { appGroupRules: data.appGroupRules }),
    alwaysAllowedApps: data.alwaysAllowedApps,
    socialMonitoring: data.socialMonitoring,
    socialMonitoringOrigin,
    incomingPreviews: previews.map,
    incomingPreviewRevisions: previews.revisions,
    contactAllowlist: data.contactAllowlist,
  };
}

type ScheduleOverlapError = {
  error: "schedule_overlap";
  windows: {
    bedtime: { start: string; end: string };
    schoolHours: { start: string; end: string; days: number[] };
  };
};

/** Empty school days cannot collide; an explicit legacy allowOverlap still opts out. */
function overlapError(data: z.infer<typeof RuleSetInputSchema>): ScheduleOverlapError | null {
  if (data.allowOverlap) return null;
  const { bedtimeStart, bedtimeEnd, schoolHours } = data.screenTime;
  if (schoolHours.days.length === 0) return null;
  // #1172: a Bedtime that is switched off cannot collide with anything.
  if (data.screenTime.bedtimeEnabled === false) return null;
  // #1172: nor can School hours that are switched off, whatever days they keep.
  if (data.screenTime.schoolHoursEnabled === false) return null;
  if (!windowsOverlap(bedtimeStart, bedtimeEnd, schoolHours.start, schoolHours.end)) return null;
  return {
    error: "schedule_overlap",
    windows: {
      bedtime: { start: bedtimeStart, end: bedtimeEnd },
      schoolHours,
    },
  };
}

/**
 * #1172 review (Codex, 7533423647): the switches a full save leaves in force. An older parent app sends a full
 * ruleset without them, so each one is the request's value, else the stored row's, else (no row yet) the same
 * off default the read path shows for a new child. Overlap is checked against these, and an insert writes them.
 */
function withEffectiveSwitches(
  data: z.infer<typeof RuleSetInputSchema>,
  stored: { bedtimeEnabled: boolean; schoolHoursEnabled: boolean },
): z.infer<typeof RuleSetInputSchema> {
  return {
    ...data,
    screenTime: {
      ...data.screenTime,
      bedtimeEnabled: data.screenTime.bedtimeEnabled ?? stored.bedtimeEnabled,
      schoolHoursEnabled: data.screenTime.schoolHoursEnabled ?? stored.schoolHoursEnabled,
    },
  };
}

export async function rulesRoutes(app: FastifyInstance) {
  /** Return the child's ruleset (nested API shape), or defaults when none exists. */
  app.get("/:childId", { preHandler: requireFamily({ param: "childId", model: "child", deviceAccess: "own-child" }) }, async (req, reply) => {
    const { childId } = req.params as { childId: string };
    // ADR-0008 §2b: a device must not keep enforcing or collecting once consent is withdrawn;
    // parents may still read the (dormant) ruleset.
    const user = req.user as { role?: string; deviceId?: string; sub?: string } | undefined;
    if (user?.role === "device" && !(await assertDeviceReadAllowed(childId, reply))) return;
    // Issue #601: this is the read an iOS agent makes every time it wakes, so it is the call that proves
    // the phone is alive — `lastSeen` moves here too, not only on the heartbeat. Parent reads are skipped.
    await touchAgentLastSeen(user);
    const row = await prisma.ruleSet.findUnique({ where: { childId } });
    const rules = row
      ? toApiRuleSet(row as unknown as Record<string, unknown>)
      : { childId, ...DEFAULT_RULESET, socialMonitoringOrigin: "seeded" as const };
    return user?.role === "device" ? filterAgentRules(childId, rules) : rules;
  });

  /** Full validated upsert of a child's ruleset; publishes the ruleset to Redis. */
  app.put("/:childId", { preHandler: [requireParent, requirePermission("rules"), requireFamily({ param: "childId", model: "child" }), requireConsent({ param: "childId" })] }, async (req, reply) => {
    const parsed = RuleSetInputSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    if (parsed.data.socialMonitoringSelection === true && parsed.data.expectedRulesVersion === undefined) {
      return reply.code(400).send({ error: "rules_version_required" });
    }
    const { childId } = req.params as { childId: string };
    const { sub: parentId, familyId } = req.user as { sub: string; familyId: string };
    // Issue #475: the bump is part of the write statement, so a saved ruleset and its version cannot
    // disagree even if two parents write at once. Lock the Child row so social-monitoring opt-outs
    // serialize with child-scoped context writes inside the same transaction boundary.
    const outcome = await prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${childId} FOR UPDATE`;
      const existing = await tx.ruleSet.findUnique({ where: { childId } });
      const previous = existing
        ? toApiRuleSet(existing as unknown as Record<string, unknown>)
        : { childId, ...DEFAULT_RULESET, socialMonitoringOrigin: "seeded" as const };
      const conflict = rulesVersionConflict(parsed.data.expectedRulesVersion, existing);
      if (conflict) return { ok: false as const, status: 409 as const, body: conflict };
      const previews = await resolvePreviewSave(tx, familyId, parsed.data, existing);
      if (!previews.ok) return previews;
      const data = { ...parsed.data, routines: keepIphoneAnswers(parsed.data.routines, previous.routines) };
      // #1863 / osra-security#157: an unversioned PUT (every Parent build before #1856) keeps the stored
      // in_app_search; only the revision-checked PUT above may change it. With no row yet there is nothing to keep.
      const input =
        parsed.data.expectedRulesVersion === undefined && existing
          ? {
              ...data,
              socialMonitoring: withStoredInAppSearch(
                parsed.data.socialMonitoring,
                previous.socialMonitoring as Record<string, boolean>,
              ),
            }
          : data;
      // #1172: read the stored switches under the lock before checking overlap, so a legacy save that omits
      // them is checked against the routines actually in force.
      const effective = withEffectiveSwitches(input, previous.screenTime);
      const overlap = overlapError(effective);
      if (overlap) return { ok: false as const, status: 400 as const, body: overlap };
      const origin = nextSocialMonitoringOrigin(
        previous.socialMonitoringOrigin,
        input.socialMonitoring,
        previous.socialMonitoring as Record<string, boolean>,
        parsed.data.socialMonitoringSelection === true,
      );
      const row = await tx.ruleSet.upsert({
        where: { childId },
        // A new row gets the effective switches (the request's, else off as the no-row read shows); an update
        // writes only the switches the request sent, so an omitted one keeps its stored value.
        create: toRow(effective, childId, origin, previews),
        update: { ...toRow(input, childId, origin, previews), rulesVersion: { increment: 1 } },
      });
      const resolvedAlerts = await reconcileAccessRequests(tx, { childId, parentId, previous, next: input });
      return { ok: true as const, row, resolvedAlerts };
    });
    if (!outcome.ok) return reply.code(outcome.status).send(outcome.body);
    const api = toApiRuleSet(outcome.row as unknown as Record<string, unknown>);
    await publishJson(`child:${childId}:rules`, await filterAgentRules(childId, api));
    await notifyDevices(childId, await actingAdultName(req), (outcome.row as { rulesVersion?: unknown }).rulesVersion);
    await publishResolvedAlerts(familyId, outcome.resolvedAlerts);
    return api;
  });

  /** Deep-merge a partial ruleset update onto the existing ruleset; publishes to Redis. */
  app.patch("/:childId", { preHandler: [requireParent, requirePermission("rules"), requireFamily({ param: "childId", model: "child" }), requireConsent({ param: "childId" })] }, async (req, reply) => {
    const { childId } = req.params as { childId: string };
    const { sub: parentId, familyId } = req.user as { sub: string; familyId: string };
    const parsed = RuleSetPatchSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    if (parsed.data.socialMonitoringSelection === true && parsed.data.expectedRulesVersion === undefined) {
      return reply.code(400).send({ error: "rules_version_required" });
    }
    const outcome = await prisma.$transaction(async (tx) => {
      // Serialize ruleset updates (including social-monitoring app opt-outs) with child-scoped
      // collection writes on the same Child row lock.
      await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${childId} FOR UPDATE`;
      const existing = await tx.ruleSet.findUnique({ where: { childId } });
      const current = existing
        ? toApiRuleSet(existing as unknown as Record<string, unknown>)
        : { childId, ...DEFAULT_RULESET, socialMonitoringOrigin: "seeded" as const };
      const conflict = rulesVersionConflict(parsed.data.expectedRulesVersion, existing);
      if (conflict) return { ok: false as const, status: 409 as const, body: conflict };
      const previews = await resolvePreviewSave(tx, familyId, parsed.data, existing);
      if (!previews.ok) return previews;
      const patch = parsed.data as Record<string, unknown>;
      const merged = {
        screenTime: { ...(current.screenTime as object), ...(patch.screenTime as object) },
        webFilter: { ...(current.webFilter as object), ...(patch.webFilter as object) },
        appRules: patch.appRules ?? current.appRules,
        routines: patch.routines ? keepIphoneAnswers(patch.routines as RoutineInput[], current.routines) : current.routines,
        appGroupRules: patch.appGroupRules ?? current.appGroupRules ?? [],
        alwaysAllowedApps: patch.alwaysAllowedApps ?? current.alwaysAllowedApps ?? [],
        // PATCH preserves the stored in_app_search even for an explicit selection; only a versioned PUT changes it.
        socialMonitoring:
          patch.socialMonitoring !== undefined
            ? existing
              ? withStoredInAppSearch(
                  {
                    ...(current.socialMonitoring as Record<string, boolean>),
                    ...(patch.socialMonitoring as Record<string, boolean>),
                  },
                  current.socialMonitoring as Record<string, boolean>,
                )
              : patch.socialMonitoring
            : current.socialMonitoring,
        contactAllowlist: patch.contactAllowlist ?? current.contactAllowlist,
      };
      const validated = RuleSetInputSchema.safeParse({ ...merged, allowOverlap: patch.allowOverlap });
      if (!validated.success) return { ok: false as const, status: 400 as const, body: { error: validated.error.flatten() } };
      // allowOverlap is an input-only flag (not persisted), so re-checking overlap on every
      // patch would reject unrelated updates to a ruleset created with allowOverlap: true.
      // Only validate when the patch actually changes a bedtime/school window.
      const sp = parsed.data.screenTime;
      const windowsTouched =
        sp?.bedtimeStart !== undefined || sp?.bedtimeEnd !== undefined || sp?.schoolHours !== undefined ||
        sp?.bedtimeEnabled !== undefined || sp?.schoolHoursEnabled !== undefined;
      if (windowsTouched) {
        const overlap = overlapError(validated.data);
        if (overlap) return { ok: false as const, status: 400 as const, body: overlap };
      }
      const origin = nextSocialMonitoringOrigin(
        current.socialMonitoringOrigin,
        validated.data.socialMonitoring,
        current.socialMonitoring as Record<string, boolean>,
        parsed.data.socialMonitoringSelection === true,
      );
      const row = await tx.ruleSet.upsert({
        where: { childId },
        create: toRow(validated.data, childId, origin, previews),
        update: { ...toRow(validated.data, childId, origin, previews), rulesVersion: { increment: 1 } },
      });
      const resolvedAlerts = await reconcileAccessRequests(tx, {
        childId,
        parentId,
        previous: current,
        next: validated.data,
      });
      return { ok: true as const, row, resolvedAlerts };
    });
    if (!outcome.ok) return reply.code(outcome.status).send(outcome.body);
    const api = toApiRuleSet(outcome.row as unknown as Record<string, unknown>);
    await publishJson(`child:${childId}:rules`, await filterAgentRules(childId, api));
    await notifyDevices(childId, await actingAdultName(req), (outcome.row as { rulesVersion?: unknown }).rulesVersion);
    await publishResolvedAlerts(familyId, outcome.resolvedAlerts);
    return api;
  });
}
