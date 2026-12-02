import type { Prisma } from "@prisma/client";
import { cleanByName } from "./actingAdult.js";
import { hostOf } from "./siteNames.js";

export type AccessRequestAction = "allowed" | "kept_blocked";
type RuleSetView = {
  appRules?: unknown;
  allowedDomains?: unknown;
  blockedDomains?: unknown;
  webFilter?: { allowedDomains?: unknown; blockedDomains?: unknown };
};
type AlertWithRelations = Prisma.AlertGetPayload<{
  include: { timeRequestResolution: true; accessRequestResolution: true };
}>;

function packageKey(raw: unknown): string {
  return typeof raw === "string" ? raw.trim().toLowerCase() : "";
}

function appRuleActions(rules: RuleSetView): Map<string, Set<string>> {
  const out = new Map<string, Set<string>>();
  if (!Array.isArray(rules.appRules)) return out;
  for (const rule of rules.appRules) {
    if (typeof rule !== "object" || rule === null) continue;
    const key = packageKey((rule as { packageId?: unknown }).packageId);
    const action = (rule as { action?: unknown }).action;
    if (!key || typeof action !== "string") continue;
    const actions = out.get(key) ?? new Set<string>();
    actions.add(action);
    out.set(key, actions);
  }
  return out;
}

function domainSet(raw: unknown): Set<string> {
  const out = new Set<string>();
  if (!Array.isArray(raw)) return out;
  for (const value of raw) {
    if (typeof value !== "string") continue;
    const host = hostOf(value);
    if (host) out.add(host);
  }
  return out;
}

function domains(rules: RuleSetView, key: "allowedDomains" | "blockedDomains"): Set<string> {
  return domainSet(rules.webFilter?.[key] ?? rules[key]);
}

function changedAccessActions(previous: RuleSetView, next: RuleSetView): Map<string, AccessRequestAction> {
  const out = new Map<string, AccessRequestAction>();
  // #1416 (Kimi's verification): one effective state per target, block taking precedence — the
  // same rule the domain path uses. Comparing action SETS let `block + allow` read as a new "allow" and
  // resolve a request the block still covers.
  const appState = (actions: Set<string> | undefined): AccessRequestAction | null =>
    actions?.has("block") ? "kept_blocked" : actions?.has("allow") ? "allowed" : null;
  const oldApps = appRuleActions(previous);
  const newApps = appRuleActions(next);
  for (const key of new Set([...oldApps.keys(), ...newApps.keys()])) {
    const before = appState(oldApps.get(key));
    const after = appState(newApps.get(key));
    // #1416: PATCH/PUT send the whole merged ruleset, so a target whose rule did not move in this
    // save must not resolve anything — otherwise any unrelated save decides the child's request in
    // the caregiver's name. Only a transition acts.
    if (after === before) continue;
    if (after) out.set(`app:${key}`, after);
    // Removal from the ruleset is an allow, as before; anything still absent changed nothing.
    else if (before) out.set(`app:${key}`, "allowed");
  }

  const oldAllowed = domains(previous, "allowedDomains");
  const oldBlocked = domains(previous, "blockedDomains");
  const newAllowed = domains(next, "allowedDomains");
  const newBlocked = domains(next, "blockedDomains");
  const oldDomains = new Set([...oldAllowed, ...oldBlocked]);
  const newDomains = new Set([...newAllowed, ...newBlocked]);
  // A host blocked and allowed at once is blocked: the same precedence the rest of the route uses.
  const state = (blocked: Set<string>, allowed: Set<string>, host: string): AccessRequestAction | null =>
    blocked.has(host) ? "kept_blocked" : allowed.has(host) ? "allowed" : null;
  for (const host of new Set([...oldDomains, ...newDomains])) {
    const before = state(oldBlocked, oldAllowed, host);
    const after = state(newBlocked, newAllowed, host);
    if (after === before) continue;
    if (after) out.set(`domain:${host}`, after);
    // Removal from the ruleset is an allow, as before; anything still absent changed nothing.
    else if (before) out.set(`domain:${host}`, "allowed");
  }
  return out;
}

function alertTarget(alert: {
  category: string;
  title: string;
  metadata: unknown;
  acknowledged: boolean;
  heldDuringSetup: boolean;
  accessRequestResolution?: unknown;
}): string | null {
  if (alert.acknowledged || alert.heldDuringSetup || alert.accessRequestResolution) return null;
  if (typeof alert.metadata !== "object" || alert.metadata === null) return null;
  const metadata = alert.metadata as Record<string, unknown>;
  const marked = metadata.requestType === "access";
  const legacy = alert.category === "app_blocked" && metadata.requestType == null && alert.title === "Access requested";
  if (!marked && !legacy) return null;
  if (alert.category === "app_blocked") {
    const key = packageKey(metadata.packageId);
    return key ? `app:${key}` : null;
  }
  if (alert.category === "web_threat") {
    const host = typeof metadata.domain === "string" ? hostOf(metadata.domain) : "";
    return host ? `domain:${host}` : null;
  }
  return null;
}

export async function reconcileAccessRequests(
  tx: Prisma.TransactionClient,
  input: {
    childId: string;
    parentId: string;
    previous: RuleSetView;
    next: RuleSetView;
  },
): Promise<AlertWithRelations[]> {
  const actions = changedAccessActions(input.previous, input.next);
  if (actions.size === 0) return [];

  const alerts = await tx.alert.findMany({
    where: {
      childId: input.childId,
      acknowledged: false,
      heldDuringSetup: false,
      OR: [{ category: "app_blocked" }, { category: "web_threat" }],
    },
    include: { accessRequestResolution: true },
    orderBy: { createdAt: "asc" },
  });
  const candidates = alerts.flatMap((alert) => {
    if (alert.childId !== input.childId) return [];
    const target = alertTarget(alert);
    const action = target ? actions.get(target) : undefined;
    return action ? [{ alertId: alert.id, action }] : [];
  });
  if (candidates.length === 0) return [];

  const parent = await tx.parent.findUnique({
    where: { id: input.parentId },
    select: { displayName: true },
  });
  const actorName = cleanByName(parent?.displayName) ?? "Parent";
  const resolvedAt = new Date();
  const resolved: AlertWithRelations[] = [];
  for (const candidate of candidates) {
    await tx.accessRequestResolution.create({
      data: {
        alertId: candidate.alertId,
        action: candidate.action,
        actorName,
        actorParentId: input.parentId,
        resolvedAt,
      },
    });
    resolved.push(await tx.alert.update({
      where: { id: candidate.alertId },
      data: { acknowledged: true },
      include: { timeRequestResolution: true, accessRequestResolution: true },
    }));
  }
  return resolved;
}
