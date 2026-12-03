import { prisma } from "../db.js";
import { publishJson } from "../redis.js";
import { enqueueDeviceCommand } from "./deviceCommands.js";
import { hasEnforcingPlan, PREMIUM_FEATURES } from "./planGate.js";
import { siteNamesEnabled } from "./siteNames.js";
import { normalizeE164Phone } from "./sms/index.js";

/** Parents keep their stored rules after a lapse; only the agent's enforcement projection is filtered. */
export async function filterAgentRules<T extends Record<string, unknown>>(childId: string, ruleSet: T): Promise<T> {
  const child = await prisma.child.findUnique({ where: { id: childId }, select: { familyId: true } });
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
  const projected = { ...ruleSet, parentCall: { contacts } };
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
