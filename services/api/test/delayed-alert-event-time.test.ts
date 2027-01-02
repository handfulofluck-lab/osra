import { createHmac } from "node:crypto";
import { beforeEach, describe, expect, it, vi } from "vitest";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import {
  LATE_CAPTURE_MS,
  MAX_CAPTURED_AGO_MS,
  alertsRoutes,
  lateCapturedAt,
} from "../src/routes/alerts.js";
import { MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const TEST_HMAC_VALUE = "test-internal-hmac-value-for-delayed-event-time";
let nonceSeq = 0;

function signInternal(body: string): Record<string, string> {
  const secret = process.env.INTERNAL_HMAC_SECRET ?? "";
  const ts = String(Math.floor(Date.now() / 1000));
  const nonce = `delayed-event-time-nonce-${++nonceSeq}-${"b".repeat(16)}`;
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
 * #2687 follow-up: delayed `helpline_visit` and `install_request` alerts that waited more than an hour
 * offline carry a server-computed `happenedAt` timestamp derived from `arrivedAt - capturedAgoMs`,
 * while on-time (<= 1 h), out-of-bounds (> 7 d or invalid), and client-spoofed timestamps are rejected.
 *
 * Mutants:
 * - Use `>=` instead of `>` for `LATE_CAPTURE_MS` -> fails exact 1 h boundary test.
 * - Drop `MAX_CAPTURED_AGO_MS` upper bound -> fails 7 d + 1 ms rejection test.
 * - Stamp `happenedAt` before `resolvedHelpline` replaces `acceptedMetadata` -> fails helpline route test.
 * - Stop stripping client `metadata.happenedAt` -> fails spoofed metadata test.
 */
describe("delayed helpline_visit and install_request event time (#2687 follow-up)", () => {
  beforeEach(() => {
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = TEST_HMAC_VALUE;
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
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-delayed-1",
      acknowledged: false,
      createdAt: new Date(),
      lastActivityAt: new Date(),
      ...data,
    }));
    prismaMock.parent.findMany.mockResolvedValue([]);
  });

  it("lateCapturedAt enforces > 1 h and <= 7 d bounds only for helpline_visit and install_request", () => {
    const arrivedAt = new Date("2027-01-02T16:00:00.000Z");

    // On time (0 ms, 30 min, exactly 1 h) -> null
    expect(lateCapturedAt("helpline_visit", 0, arrivedAt)).toBeNull();
    expect(lateCapturedAt("helpline_visit", 30 * 60_000, arrivedAt)).toBeNull();
    expect(lateCapturedAt("helpline_visit", LATE_CAPTURE_MS, arrivedAt)).toBeNull();
    expect(lateCapturedAt("install_request", LATE_CAPTURE_MS, arrivedAt)).toBeNull();

    // Strictly over 1 h and up to 7 days -> exact ISO timestamp & delay minutes
    const oneHourOneMs = lateCapturedAt("helpline_visit", LATE_CAPTURE_MS + 1, arrivedAt);
    expect(oneHourOneMs).toEqual({
      happenedAt: new Date(arrivedAt.getTime() - (LATE_CAPTURE_MS + 1)).toISOString(),
      delayMinutes: 60,
    });
    const threeHours = lateCapturedAt("install_request", 3 * 60 * 60_000 + 15 * 60_000, arrivedAt);
    expect(threeHours).toEqual({
      happenedAt: "2027-01-02T12:45:00.000Z",
      delayMinutes: 195,
    });
    const exactSevenDays = lateCapturedAt("helpline_visit", MAX_CAPTURED_AGO_MS, arrivedAt);
    expect(exactSevenDays).toEqual({
      happenedAt: "2026-12-26T16:00:00.000Z",
      delayMinutes: 7 * 24 * 60,
    });

    // Out-of-bounds or invalid -> null
    expect(lateCapturedAt("helpline_visit", MAX_CAPTURED_AGO_MS + 1, arrivedAt)).toBeNull();
    expect(lateCapturedAt("helpline_visit", -1, arrivedAt)).toBeNull();
    expect(lateCapturedAt("helpline_visit", 120_000.5, arrivedAt)).toBeNull();
    expect(lateCapturedAt("helpline_visit", "7200000", arrivedAt)).toBeNull();
    expect(lateCapturedAt("helpline_visit", null, arrivedAt)).toBeNull();
    expect(lateCapturedAt("helpline_visit", undefined, arrivedAt)).toBeNull();

    // Other categories never receive lateCapturedAt
    expect(lateCapturedAt("sos", 3 * 60 * 60_000, arrivedAt)).toBeNull();
    expect(lateCapturedAt("tamper", 3 * 60 * 60_000, arrivedAt)).toBeNull();
    expect(lateCapturedAt("web_threat", 3 * 60 * 60_000, arrivedAt)).toBeNull();
  });

  it("POST /v1/alerts/internal stamps happenedAt on delayed helpline_visit after helpline resolution", async () => {
    const app = await buildApp();
    try {
      const before = Date.now();
      const capturedAgoMs = 3 * 60 * 60_000 + 20 * 60_000; // 3 h 20 min
      const payload = JSON.stringify({
        childId: "child-1",
        deviceId: "dev-1",
        severity: "warning",
        category: "helpline_visit",
        title: "Connection to a help or crisis service",
        body: "fallback",
        metadata: { serviceId: "childline_uk", happenedAt: "2020-01-01T00:00:00.000Z" },
        capturedAgoMs,
      });

      const res = await app.inject({
        method: "POST",
        url: "/v1/alerts/internal",
        headers: signInternal(payload),
        payload,
      });
      const after = Date.now();

      expect(res.statusCode).toBe(201);
      const createCall = prismaMock.alert.create.mock.calls[0][0] as {
        data: { body: string; metadata: Record<string, unknown> };
      };
      expect(createCall.data.metadata.serviceId).toBe("childline_uk");
      expect(createCall.data.metadata.bodyKey).toBe("alertBodyHelplineVisit");
      const stamped = Date.parse(String(createCall.data.metadata.happenedAt));
      expect(stamped).toBeGreaterThanOrEqual(before - capturedAgoMs - 1000);
      expect(stamped).toBeLessThanOrEqual(after - capturedAgoMs + 1000);
      expect(createCall.data.body).toContain("This was 3 h 20 min before the phone could report it.");
    } finally {
      await app.close();
    }
  });

  it("POST /v1/alerts/internal stamps happenedAt on delayed install_request and omits it when <= 1 h", async () => {
    const app = await buildApp();
    try {
      // 1) Delayed by 26 hours -> stamped
      const before = Date.now();
      const delayedMs = 26 * 60 * 60_000;
      const delayedPayload = JSON.stringify({
        childId: "child-1",
        deviceId: "dev-1",
        severity: "info",
        category: "install_request",
        title: "New app installed",
        body: "Snapchat (com.snapchat.android) was installed on this device",
        metadata: { packageId: "com.snapchat.android", appName: "Snapchat" },
        dedupeKey: "install:com.snapchat.android:1",
        capturedAgoMs: delayedMs,
      });
      const res1 = await app.inject({
        method: "POST",
        url: "/v1/alerts/internal",
        headers: signInternal(delayedPayload),
        payload: delayedPayload,
      });
      const after = Date.now();
      expect(res1.statusCode).toBe(201);
      const call1 = prismaMock.alert.create.mock.calls[0][0] as {
        data: { body: string; metadata: Record<string, unknown> };
      };
      expect(call1.data.metadata.bodyKey).toBe("alertBodyAppInstalled");
      const stamped = Date.parse(String(call1.data.metadata.happenedAt));
      expect(stamped).toBeGreaterThanOrEqual(before - delayedMs - 1000);
      expect(stamped).toBeLessThanOrEqual(after - delayedMs + 1000);
      expect(call1.data.body).toContain("This was 26 h before the phone could report it.");

      // 2) On time (30 min) with client-spoofed happenedAt -> stripped, no happenedAt
      const onTimePayload = JSON.stringify({
        childId: "child-1",
        deviceId: "dev-1",
        severity: "info",
        category: "install_request",
        title: "New app installed",
        body: "Snapchat (com.snapchat.android) was installed on this device",
        metadata: {
          packageId: "com.snapchat.android",
          appName: "Snapchat",
          happenedAt: "2020-01-01T00:00:00.000Z",
        },
        dedupeKey: "install:com.snapchat.android:2",
        capturedAgoMs: 30 * 60_000,
      });
      const res2 = await app.inject({
        method: "POST",
        url: "/v1/alerts/internal",
        headers: signInternal(onTimePayload),
        payload: onTimePayload,
      });
      expect(res2.statusCode).toBe(201);
      const call2 = prismaMock.alert.create.mock.calls[1][0] as {
        data: { body: string; metadata: Record<string, unknown> };
      };
      expect(call2.data.metadata.happenedAt).toBeUndefined();
      expect(call2.data.body).not.toContain("before the phone could report it");
    } finally {
      await app.close();
    }
  });
});
