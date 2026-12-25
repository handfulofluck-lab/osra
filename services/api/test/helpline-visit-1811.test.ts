import { beforeEach, describe, expect, it, vi } from "vitest";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import { alertsRoutes } from "../src/routes/alerts.js";
import { resolveHelplineAlert } from "../src/lib/helplines.js";
import {
  NOTIFICATION_CATEGORIES,
  NotificationLevelsWriteSchema,
  isLockedCategory,
  levelFor,
} from "../src/lib/notificationLevels.js";
import { MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";
import { createHmac } from "node:crypto";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const TEST_HMAC_VALUE = "test-internal-hmac-value-for-1811";

let nonceSeq = 0;

function signInternal(body: string): Record<string, string> {
  const secret = process.env.INTERNAL_HMAC_SECRET ?? "";
  const ts = String(Math.floor(Date.now() / 1000));
  const nonce = `helpline-1811-nonce-${++nonceSeq}-${"a".repeat(16)}`;
  const sig = createHmac("sha256", secret).update(`${ts}.${nonce}.${body}`).digest("hex");
  return {
    "content-type": "application/json",
    "x-familyshield-timestamp": ts,
    "x-familyshield-nonce": nonce,
    "x-familyshield-caller": "ai-engine",
    "x-familyshield-signature": sig,
  };
}

async function buildApp(): Promise<FastifyInstance> {
  const app = Fastify({ logger: false });
  await app.register(fastifyJwt, { secret: "test-secret" });
  await app.register(alertsRoutes, { prefix: "/v1/alerts" });
  await app.ready();
  return app;
}

/**
 * #1811: helpline visits stay open and alert the parent with server-authoritative
 * service names, zero URL/path metadata, per-service-per-UTC-day dedupe, severity
 * warning, and an unlocked `helpline_visit` notification level defaulting to `alert`.
 *
 * Mutants:
 * - Pass client `metadata.serviceName` or `metadata.url` through untouched → fails sanitization test.
 * - Drop `helpline_visit` from `NOTIFICATION_CATEGORIES` or lock it → fails notification-level test.
 * - Allow client `severity: "info"` to override `"warning"` → fails severity test.
 */
describe("helpline_visit alerts (#1811)", () => {
  beforeEach(() => {
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = TEST_HMAC_VALUE;
  });

  it("resolves known helpline IDs from pack.json and strips untrusted client fields", () => {
    const fixed = new Date("2026-12-13T10:00:00.000Z");
    const resolved = resolveHelplineAlert(
      {
        serviceId: "988lifeline",
        serviceName: "Forged Name",
        url: "https://988lifeline.org/chat/private-path",
        path: "/chat/private-path",
      },
      fixed,
    );
    expect(resolved.metadata).toEqual({
      serviceId: "988lifeline",
      serviceName: "988 Suicide & Crisis Lifeline",
      topic: "crisis",
    });
    expect(resolved.body).toBe("This device tried to connect to 988 Suicide & Crisis Lifeline. This can happen in the background, even if nobody opened the page. This service always stays open.");
    expect(resolved.bodyKey).toBe("alertBodyHelplineVisit");
    expect(resolved.params).toEqual({ service: "988 Suicide & Crisis Lifeline" });
    // Mutant: words that say the child opened the page. The phone reports a name lookup only.
    expect(resolved.title).toBe("Connection to a help or crisis service");
    expect(resolved.dedupeKey).toBe("helpline:988lifeline:2026-12-13");
  });

  it("fails closed to alertBodyHelplineVisitNoName for unknown or missing serviceId", () => {
    const fixed = new Date("2026-12-13T10:00:00.000Z");
    const resolved = resolveHelplineAlert(
      { serviceId: "unknown-spoof", serviceName: "Spoofed", url: "https://evil.test/x" },
      fixed,
    );
    expect(resolved.metadata).toEqual({});
    expect(resolved.body).toBe("This device tried to connect to a help or crisis service. This can happen in the background, even if nobody opened the page. This service always stays open.");
    expect(resolved.bodyKey).toBe("alertBodyHelplineVisitNoName");
    expect(resolved.params).toEqual({});
    expect(resolved.dedupeKey).toBe("helpline:unknown:2026-12-13");
  });

  it("includes helpline_visit in NOTIFICATION_CATEGORIES as unlocked default alert", () => {
    expect(NOTIFICATION_CATEGORIES).toContain("helpline_visit");
    expect(isLockedCategory("helpline_visit")).toBe(false);
    expect(levelFor(null, "helpline_visit")).toBe("alert");
    expect(NotificationLevelsWriteSchema.safeParse({ levels: { helpline_visit: "quiet" } }).success).toBe(true);
    expect(NotificationLevelsWriteSchema.safeParse({ levels: { helpline_visit: "app_only" } }).success).toBe(true);
  });

  it("POST /v1/alerts/internal writes server-authoritative warning alert with zero URL/path and dedupes per service/day", async () => {
    const app = await buildApp();
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      familyId: "fam-1",
      displayName: "Alex",
      family: { timezone: "UTC" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1",
      childId: "child-1",
      revokedAt: null,
      expiresAt: null,
    });
    const createdRow = {
      id: "alert-hl-1",
      childId: "child-1",
      familyId: "fam-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "helpline_visit",
      title: "Connection to a help or crisis service",
      body: "This device tried to connect to Childline. This can happen in the background, even if nobody opened the page. This service always stays open.",
      metadata: {
        serviceId: "childline_uk",
        serviceName: "Childline",
        topic: "abuse",
        bodyKey: "alertBodyHelplineVisit",
        bodyParams: { service: "Childline" },
      },
      dedupeKey: `helpline:childline_uk:${new Date().toISOString().slice(0, 10)}`,
      acknowledged: false,
      createdAt: new Date(),
      lastActivityAt: new Date(),
    };
    prismaMock.alert.findFirst.mockResolvedValueOnce(null).mockResolvedValueOnce(createdRow);
    prismaMock.alert.create.mockResolvedValue(createdRow);
    prismaMock.parent.findMany.mockResolvedValue([]);

    const payload = JSON.stringify({
      childId: "child-1",
      deviceId: "dev-1",
      severity: "info",
      category: "helpline_visit",
      title: "Untrusted client title",
      body: "Untrusted client body",
      metadata: {
        serviceId: "childline_uk",
        serviceName: "Spoofed Name",
        url: "https://childline.org.uk/get-support/1-2-1-counsellor-chat",
      },
    });

    const first = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: signInternal(payload),
      payload,
    });
    expect(first.statusCode).toBe(201);
    const createCall = prismaMock.alert.create.mock.calls[0]?.[0]?.data;
    expect(createCall.severity).toBe("warning");
    expect(createCall.title).toBe("Connection to a help or crisis service");
    expect(createCall.metadata).toEqual({
      serviceId: "childline_uk",
      serviceName: "Childline",
      topic: "abuse",
      bodyKey: "alertBodyHelplineVisit",
      bodyParams: { service: "Childline" },
    });
    expect(createCall.metadata.url).toBeUndefined();
    expect(createCall.dedupeKey).toMatch(/^helpline:childline_uk:\d{4}-\d{2}-\d{2}$/);

    // Second visit to the same service on the same UTC day deduplicates (200, no second insert).
    const second = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: signInternal(payload),
      payload,
    });
    expect(second.statusCode).toBe(200);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    await app.close();
  });

  it("POST /v1/alerts/internal accepts null dedupeKey without returning 400 (older Windows agent safety net)", async () => {
    const app = await buildApp();
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      familyId: "fam-1",
      displayName: "Alex",
      family: { timezone: "UTC" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1",
      childId: "child-1",
      revokedAt: null,
      expiresAt: null,
    });
    const createdRow = {
      id: "alert-tamper-1",
      childId: "child-1",
      familyId: "fam-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "tamper",
      title: "Proxy disabled",
      body: "Windows system proxy was disabled.",
      metadata: { type: "proxy_disabled" },
      dedupeKey: null,
      acknowledged: false,
      createdAt: new Date(),
      lastActivityAt: new Date(),
    };
    prismaMock.alert.create.mockResolvedValue(createdRow);
    prismaMock.parent.findMany.mockResolvedValue([]);

    const payload = JSON.stringify({
      childId: "child-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "tamper",
      title: "Proxy disabled",
      body: "Windows system proxy was disabled.",
      metadata: { type: "proxy_disabled" },
      dedupeKey: null,
    });

    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: signInternal(payload),
      payload,
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    await app.close();
  });

  it("enforces consent gate on helpline_visit for revoked and expired consent (428, zero rows)", async () => {
    const app = await buildApp();
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      familyId: "fam-1",
      displayName: "Alex",
      family: { timezone: "UTC" },
    });
    const payload = JSON.stringify({
      childId: "child-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "helpline_visit",
      title: "Connection to a help or crisis service",
      body: "Fallback",
      metadata: { serviceId: "988lifeline" },
    });

    // Evaluate the real Prisma where clause (`revokedAt: null` + `expiresAt == null || expiresAt > now`)
    // against stored consent rows so dropping either filter from checkActiveConsent fails immediately.
    let storedConsent: { id: string; childId: string; revokedAt: Date | null; expiresAt: Date | null } | null = null;
    prismaMock.consentRecord.findFirst.mockImplementation(
      async ({ where }: { where: { childId?: string; revokedAt?: null; OR?: Array<{ expiresAt?: null | { gt?: Date } }> } }) => {
        if (!storedConsent) return null;
        if (where.childId && storedConsent.childId !== where.childId) return null;
        if (where.revokedAt === null && storedConsent.revokedAt !== null) return null;
        if (where.OR) {
          const ok = where.OR.some((clause) => {
            if (clause.expiresAt === null) return storedConsent!.expiresAt === null;
            if (clause.expiresAt?.gt) {
              return storedConsent!.expiresAt !== null && storedConsent!.expiresAt.getTime() > clause.expiresAt.gt.getTime();
            }
            return false;
          });
          if (!ok) return null;
        }
        return storedConsent;
      },
    );

    // Revoked consent -> refused with 428, zero rows.
    storedConsent = { id: "consent-rev", childId: "child-1", revokedAt: new Date(Date.now() - 10_000), expiresAt: null };
    const revoked = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: signInternal(payload),
      payload,
    });
    expect(revoked.statusCode).toBe(428);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();

    // Expired consent -> refused with 428, zero rows.
    storedConsent = { id: "consent-exp", childId: "child-1", revokedAt: null, expiresAt: new Date(Date.now() - 60_000) };
    const expired = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: signInternal(payload),
      payload,
    });
    expect(expired.statusCode).toBe(428);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("creates separate alerts for different services on the same day, rolls over at UTC midnight, and fails closed on genuinely missing serviceId", async () => {
    const app = await buildApp();
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-13T23:59:59.000Z"));
    try {
      prismaMock.child.findUnique.mockResolvedValue({
        id: "child-1",
        familyId: "fam-1",
        displayName: "Alex",
        family: { timezone: "UTC" },
      });
      prismaMock.consentRecord.findFirst.mockResolvedValue({
        id: "consent-1",
        childId: "child-1",
        revokedAt: null,
        expiresAt: null,
      });
      prismaMock.parent.findMany.mockResolvedValue([]);

      const createdByKey = new Map<string, Record<string, unknown>>();
      prismaMock.alert.findFirst.mockImplementation(
        async ({ where }: { where: { dedupeKey?: string } }) =>
          (where.dedupeKey ? createdByKey.get(where.dedupeKey) : undefined) ?? null,
      );
      prismaMock.alert.create.mockImplementation(
        async ({ data }: { data: Record<string, unknown> }) => {
          const row = { id: `alert-${createdByKey.size + 1}`, acknowledged: false, createdAt: new Date(), lastActivityAt: new Date(), ...data };
          if (typeof data.dedupeKey === "string") createdByKey.set(data.dedupeKey, row);
          return row;
        },
      );

      const postService = async (metadata: Record<string, unknown>) => {
        const body = JSON.stringify({
          childId: "child-1",
          deviceId: "dev-1",
          severity: "warning",
          category: "helpline_visit",
          title: "t",
          body: "b",
          metadata,
        });
        return app.inject({ method: "POST", url: "/v1/alerts/internal", headers: signInternal(body), payload: body });
      };

      // Service A on 2026-12-13
      expect((await postService({ serviceId: "988lifeline" })).statusCode).toBe(201);
      // Service B on same UTC day -> separate alert
      expect((await postService({ serviceId: "childline_uk" })).statusCode).toBe(201);
      // Service A again on same UTC day -> deduped (200)
      expect((await postService({ serviceId: "988lifeline" })).statusCode).toBe(200);

      // Roll past UTC midnight to 2026-12-14 -> Service A raises a fresh alert
      vi.setSystemTime(new Date("2026-12-14T00:00:01.000Z"));
      expect((await postService({ serviceId: "988lifeline" })).statusCode).toBe(201);

      // Genuinely missing serviceId (omitted and empty string) -> fails closed to NoName, deduped on unknown
      const missingRes = await postService({ url: "https://evil.test/secret" });
      expect(missingRes.statusCode).toBe(201);
      const emptyRes = await postService({ serviceId: "   " });
      expect(emptyRes.statusCode).toBe(200);

      expect(prismaMock.alert.create).toHaveBeenCalledTimes(4);
      const keys = prismaMock.alert.create.mock.calls.map(([arg]) => arg.data.dedupeKey);
      expect(keys).toEqual([
        "helpline:988lifeline:2026-12-13",
        "helpline:childline_uk:2026-12-13",
        "helpline:988lifeline:2026-12-14",
        "helpline:unknown:2026-12-14",
      ]);
      const missingCreate = prismaMock.alert.create.mock.calls[3][0].data;
      expect(missingCreate.metadata).toEqual({
        bodyKey: "alertBodyHelplineVisitNoName",
        bodyParams: {},
      });
      expect(missingCreate.body).toBe("This device tried to connect to a help or crisis service. This can happen in the background, even if nobody opened the page. This service always stays open.");
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });
});
