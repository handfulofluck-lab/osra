import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { isIP } from "node:net";
import type { Alert, Prisma } from "@prisma/client";
import type { FastifyBaseLogger } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { getRedis, setJsonNx } from "../redis.js";
import { domainMatches, normalizeDomain, blockedDomainsForAppRules, blockedDomainsForCategories } from "./appDomains.js";
import { storeAlertOnce } from "./alerts.js";
import { familyLocalDay } from "./blockedAttemptWindow.js";
import { checkActiveConsent } from "./consent.js";
import { CONSENT_PERIOD_ENDED, CONSENT_PERIOD_MAX_CHARS, isFromEndedPeriod } from "./consentPeriod.js";
import { analyzeContentCapture } from "./contentAnalysis.js";
import { defaultRuleSetRow } from "./defaultRules.js";
import { publishChildRules } from "./ruleSync.js";
import { isExcludedSiteHost, SUGGESTIVE_SITE_CATEGORY, suggestiveSiteAlertsEnabled } from "./siteNames.js";
import { reserveStagingAiCall } from "./stagingAiQuota.js";
import { stagingQaContentModel } from "./stagingQaModel.js";

export const SUGGESTIVE_SITE_TITLE = "Visited a website that may not suit their age";

const DOMAIN_LABEL = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;
const RESERVED_SUFFIXES = new Set(["arpa", "example", "home", "internal", "invalid", "lan", "local", "localhost", "onion", "test"]);
const MAX_BLOCKED_DOMAINS = 1000;
const MODEL_RETRY_SECONDS = 30 * 60;
const MODEL_CONFIDENCE_MINIMUM = 0.90;

/** Accept a DNS name alone. Internationalized hostnames use their ASCII punycode form. */
export function canonicalVisitDomain(raw: string): string | null {
  const domain = raw.trim().toLowerCase().replace(/\.$/, "");
  const labels = domain.split(".");
  const suffix = labels.at(-1) ?? "";
  if (domain.length > 253 || labels.length < 2 || isIP(domain) !== 0 ||
      !labels.every((label) => DOMAIN_LABEL.test(label)) ||
      !/^(?:[a-z]{2,63}|xn--[a-z0-9-]+)$/.test(suffix) || RESERVED_SUFFIXES.has(suffix) ||
      isExcludedSiteHost(domain)) return null;
  return domain;
}

export const suggestiveSiteVisitSchema = z.object({
  domain: z.string().max(254).transform(canonicalVisitDomain).pipe(z.string()),
  /** The settings period this was captured in, as the phone got it with its rules. */
  consentPeriod: z.string().max(CONSENT_PERIOD_MAX_CHARS).nullish(),
}).strict();

export const emptyBlockSiteSchema = z.object({}).strict();

const readableCatalog = z.object({ domains: z.array(z.string()) }).strict();
const catalogPath = new URL("../../data/site-classification/suggestive.json", import.meta.url);
const reviewedDomains = new Set(
  readableCatalog.parse(JSON.parse(readFileSync(catalogPath, "utf8"))).domains
    .map(canonicalVisitDomain).filter((domain): domain is string => domain !== null),
);

type SiteRules = {
  blockedDomains: string[];
  allowedDomains: string[];
  blockedCategories: string[];
  appRules: unknown;
  socialMonitoring: unknown;
};

export function alreadyBlockedVisit(domain: string, rules: SiteRules | null | undefined): boolean {
  const current = rules ?? defaultRuleSetRow("");
  if (current.allowedDomains.some((host) => domainMatches(domain, host))) return false;
  return current.blockedDomains.some((host) => domainMatches(domain, host)) ||
    [...blockedDomainsForCategories(current.blockedCategories)].some((host) => domainMatches(domain, host)) ||
    [...blockedDomainsForAppRules(current.appRules)].some((host) => domainMatches(domain, host));
}

type VisitChild = {
  familyId: string;
  displayName: string;
  family: { timezone: string | null; region: string | null };
  ruleSet: SiteRules | null;
};

function findVisitChild(db: Pick<Prisma.TransactionClient, "child">, childId: string) {
  return db.child.findUnique({
    where: { id: childId },
    select: {
      familyId: true,
      displayName: true,
      family: { select: { timezone: true, region: true } },
      ruleSet: {
        select: { blockedDomains: true, allowedDomains: true, blockedCategories: true, appRules: true, socialMonitoring: true },
      },
    },
  });
}

function domainDigest(parts: string[]): string {
  return createHash("sha256").update(JSON.stringify(parts)).digest("hex");
}

async function modelSuggestsAdultSite(domain: string, childId: string, deviceId: string, child: VisitChild, log?: FastifyBaseLogger): Promise<boolean> {
  const qa = stagingQaContentModel({
    device: { id: deviceId, childId },
    deviceId,
    childId,
    kind: "web_search",
    text: domain,
    socialMonitoring: child.ruleSet?.socialMonitoring,
  });
  if (!qa && (!process.env.AI_ENGINE_URL ||
      process.env.OSRA_DEPLOYMENT_SCOPE === "staging" || process.env.OSRA_STAGING_AI_ALL_CHILDREN === "1")) return false;

  const now = new Date();
  const timeZone = child.family.timezone || "UTC";
  const day = familyLocalDay(now, timeZone);
  const key = `site-analysis:${domainDigest([child.familyId, childId, day, domain])}`;
  try {
    // The shared staging path reserves quota inside analyzeContentCapture. The ordinary private
    // analyzer uses the same budget for this feature, without a second reservation on staging.
    if (getRedis().status !== "ready" || !(await setJsonNx(key, true, MODEL_RETRY_SECONDS))) return false;
    if (!qa && !(await reserveStagingAiCall(child.familyId, day, now)).allowed) return false;
    const analysis = await analyzeContentCapture({
      text: domain,
      context: "web",
      familyId: child.familyId,
      timeZone,
      qa,
      log,
      rejectRedirects: true,
    });
    return analysis.verdict?.flagged === true && (analysis.adultConfidence ?? 0) >= MODEL_CONFIDENCE_MINIMUM;
  } catch {
    // Opt-outs, model disagreement, quota exhaustion and an unavailable model all fail quiet.
    return false;
  }
}

type VisitResult = "accepted" | "missing" | "consent_required" | typeof CONSENT_PERIOD_ENDED;

export async function recordSuggestiveSiteVisit(
  device: { id: string; childId: string },
  domain: string,
  log?: FastifyBaseLogger,
  consentPeriod?: string | null,
): Promise<VisitResult> {
  if (!suggestiveSiteAlertsEnabled()) return "missing";
  const child = await findVisitChild(prisma, device.childId);
  if (!child) return "missing";
  const consent = await checkActiveConsent(device.childId, child.family.region ?? undefined);
  if (!consent.active) return "consent_required";
  if (await isFromEndedPeriod(device.childId, { reference: consentPeriod })) return CONSENT_PERIOD_ENDED;
  if (alreadyBlockedVisit(domain, child.ruleSet)) return "accepted";

  // An unreviewed host is never fetched. Only its canonical domain may reach the configured
  // classifier, and only when active consent covers provider sharing.
  const listed = reviewedDomains.has(domain);
  if (!listed && (!consent.consent?.thirdPartySharing || !(await modelSuggestsAdultSite(domain, device.childId, device.id, child, log)))) {
    return "accepted";
  }

  const result = await prisma.$transaction(async (tx) => {
    // Keep cross-device dedupe atomic. The legacy alert unique index uses nullable deviceId,
    // so the existing Child-row lock serializes insertions before dispatch.
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${device.childId} FOR UPDATE`;
    const active = await findVisitChild(tx, device.childId);
    if (!suggestiveSiteAlertsEnabled() || !active) return { status: "missing" as const };
    const currentConsent = await checkActiveConsent(device.childId, active.family.region ?? undefined, tx);
    if (!currentConsent.active || (!listed && !currentConsent.consent?.thirdPartySharing)) {
      return { status: "consent_required" as const };
    }
    if (alreadyBlockedVisit(domain, active.ruleSet)) return { status: "accepted" as const };
    const retainedDevice = await tx.device.findFirst({
      where: { id: device.id, childId: device.childId, platform: "android", pairedAt: { not: null }, protectionRemovedAt: null },
      select: { id: true },
    });
    if (!retainedDevice) return { status: "missing" as const };
    const day = familyLocalDay(new Date(), active.family.timezone);
    const stored = await storeAlertOnce({
      childId: device.childId,
      familyId: active.familyId,
      childName: active.displayName,
      category: SUGGESTIVE_SITE_CATEGORY,
      severity: "warning",
      title: SUGGESTIVE_SITE_TITLE,
      body: "Your child opened a site that may not suit their age.",
      bodyKey: "alertBodySuggestiveSite",
      params: { childName: active.displayName, site: domain },
      metadata: { domain },
      dedupeKey: `suggestive-site:${domainDigest([device.childId, day, domain])}`,
    }, tx);
    return { status: "accepted" as const, dispatch: stored.dispatch };
  });
  await result.dispatch?.();
  return result.status;
}

export function alertVisitDomain(alert: Pick<Alert, "category" | "metadata">): string | null {
  if (alert.category !== SUGGESTIVE_SITE_CATEGORY || !alert.metadata ||
      Array.isArray(alert.metadata) || typeof alert.metadata !== "object") return null;
  const domain = alert.metadata.domain;
  return typeof domain === "string" && canonicalVisitDomain(domain) === domain ? domain : null;
}

type BlockUpdate =
  | { status: "blocked"; changed: boolean; blockedDomains: string[]; allowedDomains: string[] }
  | { status: "allow_conflict" | "limit" };

export function siteBlockUpdate(domain: string, blockedDomains: string[], allowedDomains: string[]): BlockUpdate {
  if (allowedDomains.some((rule) => normalizeDomain(rule) !== domain && domainMatches(domain, rule))) {
    return { status: "allow_conflict" };
  }
  const nextAllowed = allowedDomains.filter((rule) => normalizeDomain(rule) !== domain);
  const alreadyOnList = blockedDomains.some((rule) => normalizeDomain(rule) === domain);
  if (!alreadyOnList && blockedDomains.length >= MAX_BLOCKED_DOMAINS) return { status: "limit" };
  return {
    status: "blocked",
    changed: !alreadyOnList || nextAllowed.length !== allowedDomains.length,
    blockedDomains: alreadyOnList ? blockedDomains : [...blockedDomains, domain],
    allowedDomains: nextAllowed,
  };
}

export async function blockSiteFromAlert(alert: Pick<Alert, "category" | "metadata" | "heldDuringSetup" | "childId" | "familyId">) {
  const domain = alertVisitDomain(alert);
  const childId = alert.childId;
  if (!suggestiveSiteAlertsEnabled() || !domain || !childId || !alert.familyId || alert.heldDuringSetup) return "missing";

  const result = await prisma.$transaction(async (tx) => {
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${childId} FOR UPDATE`;
    const child = await findVisitChild(tx, childId);
    if (!child || child.familyId !== alert.familyId || !suggestiveSiteAlertsEnabled()) return "missing" as const;
    if (!(await checkActiveConsent(childId, child.family.region ?? undefined, tx)).active) return "consent_required" as const;
    const rules = child.ruleSet ?? defaultRuleSetRow(childId);
    const update = siteBlockUpdate(domain, rules.blockedDomains, rules.allowedDomains);
    if (update.status !== "blocked") return update.status;
    if (update.changed) {
      const domains = { blockedDomains: update.blockedDomains, allowedDomains: update.allowedDomains };
      await tx.ruleSet.upsert({
        where: { childId },
        create: { ...defaultRuleSetRow(childId), ...domains },
        update: { ...domains, rulesVersion: { increment: 1 } },
      });
    }
    return "blocked" as const;
  });
  // A retry after a commit followed by failed fan-out re-publishes without changing rulesVersion.
  if (result === "blocked") await publishChildRules(childId);
  return result;
}
