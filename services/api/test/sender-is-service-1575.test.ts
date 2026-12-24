import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { socialRoutes } from "../src/routes/social.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const CHILD = {
  id: "child-1575",
  familyId: "fam-1",
  displayName: "Zaid",
  birthYear: 2013,
  family: { timezone: "Asia/Dubai" },
  ruleSet: { socialMonitoring: { sms: true, whatsapp: true } },
};

const aiFlagged = (concern: string, severity: "warning" | "critical" = "warning") =>
  vi.fn(async () => ({
    ok: true,
    json: async () => ({ flagged: true, severity, categories: { [concern]: 0.9 } }),
  })) as unknown as typeof fetch;

function postScan(app: Awaited<ReturnType<typeof buildApp>>, body: Record<string, unknown>) {
  const raw = JSON.stringify(body);
  const hmac = process.env.INTERNAL_HMAC_SECRET ?? "";
  return app.inject({
    method: "POST",
    url: "/v1/social/scan",
    headers: { "content-type": "application/json", ...signV2(hmac, raw, { caller: "ai-engine" }) },
    payload: raw,
  });
}

const throttleStore = new Map<string, string>();
function mockThrottleSet() {
  const set = getRedis().set as unknown as {
    mockImplementation: (fn: (key: string, value: string, ...rest: unknown[]) => Promise<string | null>) => void;
  };
  set.mockImplementation((key, value, ...rest) => {
    if (rest.includes("NX")) {
      if (throttleStore.has(key)) return Promise.resolve(null);
      throttleStore.set(key, value);
      return Promise.resolve("OK");
    }
    return Promise.resolve("OK");
  });
}

describe("#1575 service-sender boolean report (server)", () => {
  beforeEach(() => {
    resetPrismaMock();
    for (const r of MockRedis.instances) r.publish.mockClear();
    throttleStore.clear();
    process.env.INTERNAL_HMAC_SECRET = "unit-fixture-hmac-1575";
    process.env.VAULT_KEY = Buffer.alloc(32, 9).toString("base64");
    process.env.AI_ENGINE_URL = "http://ai-engine:8000";
    mockThrottleSet();
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "c-1", grantedAt: new Date(), withdrawnAt: null });
    prismaMock.aiScanUsage.upsert.mockResolvedValue({});
    prismaMock.socialSenderMute.findMany.mockResolvedValue([]);
    prismaMock.socialSenderMute.upsert.mockResolvedValue({ id: "mute-1" });
    prismaMock.socialSenderMute.deleteMany.mockResolvedValue({ count: 1 });
    prismaMock.socialEvent.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "se-1575",
      ...data,
      createdAt: new Date("2026-12-24T04:00:00Z"),
    }));
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "al-1575",
      ...data,
      createdAt: new Date("2026-12-24T04:00:00Z"),
    }));
    prismaMock.parentPushToken.findMany.mockResolvedValue([]);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
  });

  it("adds nullable SocialEvent.senderIsService without dropping history or storing raw addresses", () => {
    // Mutant: dropping the column or migration leaves older/new rows unable to carry the service boolean.
    const schema = readFileSync(new URL("../prisma/schema.prisma", import.meta.url), "utf8");
    const migration = readFileSync(
      new URL("../prisma/migrations/0087_social_event_sender_is_service/migration.sql", import.meta.url),
      "utf8",
    );
    expect(schema).toContain("senderIsService Boolean?");
    expect(migration).toContain('ALTER TABLE "SocialEvent" ADD COLUMN "senderIsService" BOOLEAN;');
    expect(migration).not.toMatch(/DROP TABLE/i);
  });

  it("persists senderIsService on SMS scans into SocialEvent and alert metadata, and ignores it on non-SMS scans", async () => {
    // Mutant: dropping effectiveSenderIsService or passing senderIsService on WhatsApp fails SMS=true or WhatsApp=undefined.
    vi.stubGlobal("fetch", aiFlagged("hate_speech"));
    const app = await buildApp(socialRoutes, "/v1/social");

    const smsRes = await postScan(app, {
      childId: CHILD.id,
      app: "sms",
      source: "sms",
      contact: "TelcoOne",
      text: "Your prepaid credit is low",
      senderIsService: true,
    });
    expect(smsRes.statusCode).toBe(200);
    const createdSmsEvent = prismaMock.socialEvent.create.mock.calls[0]?.[0]?.data as Record<string, unknown>;
    expect(createdSmsEvent.senderIsService).toBe(true);
    const createdSmsAlert = prismaMock.alert.create.mock.calls[0]?.[0]?.data as { metadata: Record<string, unknown> };
    expect(createdSmsAlert.metadata.senderIsService).toBe(true);

    // Non-SMS chat app sending senderIsService:true must NOT persist it or mark the alert as a service.
    const waRes = await postScan(app, {
      childId: CHILD.id,
      app: "whatsapp",
      source: "screen",
      contact: "TelcoOne",
      text: "Your prepaid credit is low",
      senderIsService: true,
    });
    expect(waRes.statusCode).toBe(200);
    const createdWaEvent = prismaMock.socialEvent.create.mock.calls[1]?.[0]?.data as Record<string, unknown>;
    expect(createdWaEvent.senderIsService).toBeUndefined();
    const createdWaAlert = prismaMock.alert.create.mock.calls[1]?.[0]?.data as { metadata: Record<string, unknown> };
    expect(createdWaAlert.metadata.senderIsService).toBeUndefined();
  });

  it("omitting senderIsService from an older SMS app leaves metadata without senderIsService", async () => {
    // Mutant: defaulting senderIsService to false/true breaks legacy omitted-field behavior.
    vi.stubGlobal("fetch", aiFlagged("cyberbullying"));
    const app = await buildApp(socialRoutes, "/v1/social");
    const res = await postScan(app, {
      childId: CHILD.id,
      app: "sms",
      source: "sms",
      contact: "MOBILECO",
      text: "Balance reminder",
    });
    expect(res.statusCode).toBe(200);
    const createdEvent = prismaMock.socialEvent.create.mock.calls[0]?.[0]?.data as Record<string, unknown>;
    expect(createdEvent.senderIsService).toBeUndefined();
    const createdAlert = prismaMock.alert.create.mock.calls[0]?.[0]?.data as { metadata: Record<string, unknown> };
    expect(createdAlert.metadata.senderIsService).toBeUndefined();
  });

  it("feedback vote uses senderIsService in both directions, never mutes protected categories, and undoes on Concerning or DELETE", async () => {
    // Mutant: ignoring event.senderIsService fails TelcoOne(true)->sender_muted and MOBILECO(false)->template_suppressed;
    // omitting undoVoteMuteKey on DELETE leaves a withdrawn Not-concerning vote muted.
    const app = await buildApp(socialRoutes, "/v1/social");
    const feedbackRow = {
      id: "fb-1575",
      socialEventId: "se-svc",
      parentId: "parent-1",
      verdict: "not_concerning",
      parent: { displayName: "Parent One" },
      firstVotedAt: new Date(),
      lastChangedAt: new Date(),
      changeCount: 0,
      modelVersion: "v9b",
      lang: "en",
      topCategory: "hate_speech",
      topScore: 0.7,
      cutoff: null,
      path: "own",
      severity: "warning",
    };
    prismaMock.socialEventFeedback.findUnique.mockResolvedValue(null);
    prismaMock.$queryRaw.mockResolvedValue([feedbackRow]);
    prismaMock.socialEventFeedback.findUniqueOrThrow.mockResolvedValue(feedbackRow);
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(feedbackRow);

    // 1. Mixed-case operator ("TelcoOne") with senderIsService:true -> permanent sender_muted.
    const svcEvent = {
      id: "se-svc",
      childId: CHILD.id,
      app: "sms",
      contact: "TelcoOne",
      contactUncertain: false,
      senderIsService: true,
      severity: "warning",
      concernTypes: ["hate_speech"],
      templateHash: "tpl-svc",
      modelVersion: "v9b",
      lang: "en",
      topCategory: "hate_speech",
      topScore: 0.7,
      cutoff: null,
      path: "own",
      child: { familyId: "fam-1" },
    };
    prismaMock.socialEvent.findUnique.mockResolvedValue(svcEvent);
    const svcVote = await app.inject({
      method: "POST",
      url: "/v1/social/events/se-svc/feedback",
      headers: { ...authHeader(app) },
      payload: { verdict: "not_concerning" },
    });
    expect(svcVote.statusCode).toBe(200);
    expect(svcVote.json().mute).toEqual({ kind: "sender_muted" });
    expect(prismaMock.socialSenderMute.upsert.mock.calls[0]?.[0]?.create).toMatchObject({
      kind: "business",
      expiresAt: null,
    });

    // 2. Private number saved with company-like display name ("MOBILECO") and senderIsService:false -> 7-day template_suppressed.
    prismaMock.socialSenderMute.upsert.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      ...svcEvent,
      id: "se-person",
      contact: "MOBILECO",
      senderIsService: false,
    });
    const personVote = await app.inject({
      method: "POST",
      url: "/v1/social/events/se-person/feedback",
      headers: { ...authHeader(app) },
      payload: { verdict: "not_concerning" },
    });
    expect(personVote.statusCode).toBe(200);
    expect(personVote.json().mute).toEqual({ kind: "template_suppressed" });
    expect(prismaMock.socialSenderMute.upsert.mock.calls[0]?.[0]?.create).toMatchObject({
      kind: "person",
      templateHash: "tpl-svc",
    });

    // 2b. Email-to-SMS sender ("A@B.CO") with senderIsService:null -> 7-day template_suppressed, never permanent business mute.
    prismaMock.socialSenderMute.upsert.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      ...svcEvent,
      id: "se-email-sms",
      contact: "A@B.CO",
      senderIsService: null,
    });
    const emailVote = await app.inject({
      method: "POST",
      url: "/v1/social/events/se-email-sms/feedback",
      headers: { ...authHeader(app) },
      payload: { verdict: "not_concerning" },
    });
    expect(emailVote.statusCode).toBe(200);
    expect(emailVote.json().mute).toEqual({ kind: "template_suppressed" });
    expect(prismaMock.socialSenderMute.upsert.mock.calls[0]?.[0]?.create).toMatchObject({
      kind: "person",
      templateHash: "tpl-svc",
    });

    // 3. Protected categories (self_harm, grooming, sexual_content) are NEVER muted even when senderIsService:true.
    for (const protectedType of ["self_harm", "grooming", "sexual_content"]) {
      prismaMock.socialSenderMute.upsert.mockClear();
      prismaMock.socialEvent.findUnique.mockResolvedValue({
        ...svcEvent,
        id: `se-${protectedType}`,
        concernTypes: [protectedType],
      });
      const protVote = await app.inject({
        method: "POST",
        url: `/v1/social/events/se-${protectedType}/feedback`,
        headers: { ...authHeader(app) },
        payload: { verdict: "not_concerning" },
      });
      expect(protVote.statusCode).toBe(200);
      expect(protVote.json().mute).toEqual({ kind: "no_mute" });
      expect(prismaMock.socialSenderMute.upsert).not.toHaveBeenCalled();
    }

    // 4. Undo via DELETE /events/:id/feedback removes ONLY the business mute when the last standing vote is withdrawn.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue(svcEvent);
    prismaMock.socialEventFeedback.findUnique.mockResolvedValue({ verdict: "not_concerning" });
    prismaMock.socialEventFeedback.deleteMany.mockResolvedValue({ count: 1 });
    prismaMock.socialEventFeedback.count.mockResolvedValue(0);
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([]);
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 0 });
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(null);
    const delRes = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/se-svc/feedback",
      headers: { ...authHeader(app) },
    });
    expect(delRes.statusCode, delRes.body).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialSenderMute.deleteMany.mock.calls[0]?.[0]?.where).toMatchObject({
      childId: CHILD.id,
      app: "sms",
      kind: "business",
      templateHash: "",
    });
  });

  it("DELETE /feedback never clears mutes for critical/protected events, scopes personal undo to one template, and preserves mutes supported by distinct events", async () => {
    // Mutants:
    // 1. Omitting mayMute on DELETE causes a critical or protected-category withdrawal to delete prior sender mutes.
    // 2. Using sender-wide undoVoteMutes on DELETE deletes unrelated personal templates instead of filtering by kind+templateHash.
    // 3. Counting only votes on event.id deletes a business mute while a distinct event for the same service still holds a standing not_concerning vote.
    const app = await buildApp(socialRoutes, "/v1/social");
    const baseEvent = {
      id: "se-base",
      childId: CHILD.id,
      app: "sms",
      contact: "TelcoOne",
      contactUncertain: false,
      senderIsService: true,
      severity: "warning",
      concernTypes: ["hate_speech"],
      templateHash: "tpl-a",
      modelVersion: "v9b",
      lang: "en",
      topCategory: "hate_speech",
      topScore: 0.7,
      cutoff: null,
      path: "own",
      child: { familyId: "fam-1" },
    };
    prismaMock.socialEventFeedback.findUnique.mockResolvedValue({ verdict: "not_concerning" });
    prismaMock.socialEventFeedback.deleteMany.mockResolvedValue({ count: 1 });
    prismaMock.socialEventFeedback.count.mockResolvedValue(0);
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([]);
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 0 });
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(null);

    // 1. Critical event (returned no_mute on POST): DELETE must NOT touch prior sender mutes.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      ...baseEvent,
      id: "se-crit",
      severity: "critical",
      concernTypes: ["violence"],
    });
    const critDel = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/se-crit/feedback",
      headers: { ...authHeader(app) },
    });
    expect(critDel.statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).not.toHaveBeenCalled();

    // 1b. Protected category (grooming, warning severity -> returned no_mute on POST): DELETE must NOT touch mutes.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      ...baseEvent,
      id: "se-groom",
      severity: "warning",
      concernTypes: ["grooming"],
    });
    const groomDel = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/se-groom/feedback",
      headers: { ...authHeader(app) },
    });
    expect(groomDel.statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).not.toHaveBeenCalled();

    // 2. Personal SMS template mute: DELETE must filter by kind:"person" AND exact templateHash so other templates survive.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      ...baseEvent,
      id: "se-priv-a",
      contact: "MOBILECO",
      senderIsService: false,
      templateHash: "tpl-a",
    });
    const privDel = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/se-priv-a/feedback",
      headers: { ...authHeader(app) },
    });
    expect(privDel.statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialSenderMute.deleteMany.mock.calls[0]?.[0]?.where).toMatchObject({
      childId: CHILD.id,
      app: "sms",
      kind: "person",
      templateHash: "tpl-a",
    });

    // 3. Distinct event for the same service sender still has a standing not_concerning vote: preserve the business mute.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      ...baseEvent,
      id: "se-svc-1",
    });
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      {
        socialEvent: {
          app: "sms",
          contact: "TelcoOne",
          contactUncertain: false,
          senderIsService: true,
          severity: "warning",
          concernTypes: ["cyberbullying"],
          templateHash: "tpl-b",
        },
      },
    ]);
    const keepDel = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/se-svc-1/feedback",
      headers: { ...authHeader(app) },
    });
    expect(keepDel.statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).not.toHaveBeenCalled();

    // 3b. A standing vote on a critical event for the same sender does NOT keep the mute alive (that vote could never mute).
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      {
        socialEvent: {
          app: "sms",
          contact: "TelcoOne",
          contactUncertain: false,
          senderIsService: true,
          severity: "critical",
          concernTypes: ["violence"],
          templateHash: "tpl-c",
        },
      },
    ]);
    const clearDel = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/se-svc-1/feedback",
      headers: { ...authHeader(app) },
    });
    expect(clearDel.statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialSenderMute.deleteMany.mock.calls[0]?.[0]?.where).toMatchObject({
      childId: CHILD.id,
      app: "sms",
      kind: "business",
      templateHash: "",
    });

    // 4. A private-sender vote older than 7 days does NOT keep a renewed template mute alive (Ahmed condition 2).
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      ...baseEvent,
      id: "se-priv-fresh",
      contact: "MOBILECO",
      senderIsService: false,
      templateHash: "tpl-a",
    });
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      {
        verdict: "not_concerning",
        lastChangedAt: new Date(Date.now() - 8 * 24 * 60 * 60_000),
        socialEvent: {
          app: "sms",
          contact: "MOBILECO",
          contactUncertain: false,
          senderIsService: false,
          severity: "warning",
          concernTypes: ["hate_speech"],
          templateHash: "tpl-a",
        },
      },
    ]);
    const staleDel = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/se-priv-fresh/feedback",
      headers: { ...authHeader(app) },
    });
    expect(staleDel.statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialSenderMute.deleteMany.mock.calls[0]?.[0]?.where).toMatchObject({
      childId: CHILD.id,
      app: "sms",
      kind: "person",
      templateHash: "tpl-a",
    });

    // 5. Another parent's "concerning" vote or an event missing contact/template never keeps a mute alive (Ahmed conditions 1 & 2).
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      ...baseEvent,
      id: "se-svc-1",
    });
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      {
        verdict: "concerning",
        lastChangedAt: new Date(),
        socialEvent: {
          app: "sms",
          contact: "TelcoOne",
          contactUncertain: false,
          senderIsService: true,
          severity: "warning",
          concernTypes: ["hate_speech"],
          templateHash: "tpl-a",
        },
      },
      {
        verdict: "not_concerning",
        lastChangedAt: new Date(),
        socialEvent: {
          app: "sms",
          contact: null,
          contactUncertain: false,
          senderIsService: true,
          severity: "warning",
          concernTypes: ["hate_speech"],
          templateHash: "tpl-a",
        },
      },
    ]);
    const nonSupportDel = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/se-svc-1/feedback",
      headers: { ...authHeader(app) },
    });
    expect(nonSupportDel.statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);
  });

  it("DELETE /feedback requires explicit senderIsService on supporting SMS rows (unclassified null never supports a mute)", async () => {
    // Mutants: falling back to muteKindForVote(displayName) on supporting SMS rows keeps the mute alive
    // for unclassified (senderIsService: null) SMS events in cases 1, 2 and 6 below.
    const app = await buildApp(socialRoutes, "/v1/social");
    const baseSms = {
      childId: CHILD.id,
      app: "sms",
      contactUncertain: false,
      severity: "warning",
      concernTypes: ["hate_speech"],
      templateHash: "tpl-a",
      modelVersion: "v9b",
      lang: "en",
      topCategory: "hate_speech",
      topScore: 0.7,
      cutoff: null,
      path: "own",
      child: { familyId: "fam-1" },
    };
    const now = new Date();
    prismaMock.socialEventFeedback.findUnique.mockResolvedValue({ verdict: "not_concerning" });
    prismaMock.socialEventFeedback.deleteMany.mockResolvedValue({ count: 1 });
    prismaMock.socialEventFeedback.count.mockResolvedValue(0);
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 0 });
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(null);

    // 1. Confirmed service (MOBILECO, senderIsService:true) withdrawn; other standing SMS vote has senderIsService:null -> REMOVE mute.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({ ...baseSms, id: "se-svc-mob", contact: "MOBILECO", senderIsService: true });
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      { verdict: "not_concerning", lastChangedAt: now, socialEvent: { ...baseSms, contact: "MOBILECO", senderIsService: null } },
    ]);
    expect((await app.inject({ method: "DELETE", url: "/v1/social/events/se-svc-mob/feedback", headers: { ...authHeader(app) } })).statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialSenderMute.deleteMany.mock.calls[0]?.[0]?.where).toMatchObject({ kind: "business", templateHash: "" });

    // 2. Confirmed private (TelcoOne, senderIsService:false) withdrawn; other standing SMS vote has same template, fresh, senderIsService:null -> REMOVE template mute.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({ ...baseSms, id: "se-priv-t1", contact: "TelcoOne", senderIsService: false });
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      { verdict: "not_concerning", lastChangedAt: now, socialEvent: { ...baseSms, contact: "TelcoOne", senderIsService: null } },
    ]);
    expect((await app.inject({ method: "DELETE", url: "/v1/social/events/se-priv-t1/feedback", headers: { ...authHeader(app) } })).statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialSenderMute.deleteMany.mock.calls[0]?.[0]?.where).toMatchObject({ kind: "person", templateHash: "tpl-a" });

    // 3. Explicit control A: confirmed service (MOBILECO, true) + other confirmed service (MOBILECO, true) -> KEEP mute.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({ ...baseSms, id: "se-svc-mob", contact: "MOBILECO", senderIsService: true });
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      { verdict: "not_concerning", lastChangedAt: now, socialEvent: { ...baseSms, contact: "MOBILECO", senderIsService: true } },
    ]);
    expect((await app.inject({ method: "DELETE", url: "/v1/social/events/se-svc-mob/feedback", headers: { ...authHeader(app) } })).statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).not.toHaveBeenCalled();

    // 4. Explicit control B: confirmed private (TelcoOne, false, tpl-a) + other fresh confirmed private (TelcoOne, false, tpl-a) -> KEEP template mute.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({ ...baseSms, id: "se-priv-t1", contact: "TelcoOne", senderIsService: false });
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      { verdict: "not_concerning", lastChangedAt: now, socialEvent: { ...baseSms, contact: "TelcoOne", senderIsService: false } },
    ]);
    expect((await app.inject({ method: "DELETE", url: "/v1/social/events/se-priv-t1/feedback", headers: { ...authHeader(app) } })).statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).not.toHaveBeenCalled();

    // 5. Explicit control C: confirmed service (MOBILECO, true) + other confirmed private (MOBILECO, false) -> REMOVE service mute.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({ ...baseSms, id: "se-svc-mob", contact: "MOBILECO", senderIsService: true });
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([
      { verdict: "not_concerning", lastChangedAt: now, socialEvent: { ...baseSms, contact: "MOBILECO", senderIsService: false } },
    ]);
    expect((await app.inject({ method: "DELETE", url: "/v1/social/events/se-svc-mob/feedback", headers: { ...authHeader(app) } })).statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);

    // 6. Legacy same-event case: two votes on one unclassified legacy SMS (MOBILECO, senderIsService:null); withdrawing one removes the mute even with count=1.
    prismaMock.socialSenderMute.deleteMany.mockClear();
    prismaMock.socialEvent.findUnique.mockResolvedValue({ ...baseSms, id: "se-legacy-mob", contact: "MOBILECO", senderIsService: null });
    prismaMock.socialEventFeedback.count.mockResolvedValue(1);
    prismaMock.socialEventFeedback.findMany.mockResolvedValue([]);
    expect((await app.inject({ method: "DELETE", url: "/v1/social/events/se-legacy-mob/feedback", headers: { ...authHeader(app) } })).statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.deleteMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialSenderMute.deleteMany.mock.calls[0]?.[0]?.where).toMatchObject({ kind: "business", templateHash: "" });
  });

  it("muted service sender suppresses warning threat/coercion but a critical threat/coercion still alerts (Ahmed 8021279852)", async () => {
    // Mutant: dropping the severity==="critical" guard in mayMute or checking mutes before mayMute silences a critical threat from a spoofed service sender.
    const app = await buildApp(socialRoutes, "/v1/social");
    // Simulate an active permanent business mute for "TelcoOne" created by an earlier "Not concerning" vote.
    prismaMock.socialSenderMute.findMany.mockResolvedValue([
      { id: "mute-svc-1", kind: "business", templateHash: "", expiresAt: null },
    ]);

    // 1. A warning-level coercion/threat from the muted service is suppressed (no alert raised).
    vi.stubGlobal("fetch", aiFlagged("violence", "warning"));
    const warnRes = await postScan(app, {
      childId: CHILD.id,
      app: "sms",
      source: "sms",
      contact: "TelcoOne",
      text: "Send a voucher code right now",
      senderIsService: true,
    });
    expect(warnRes.statusCode).toBe(200);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();

    // 2. A critical-level coercion/threat from the exact same muted service MUST bypass the mute and still alert.
    vi.stubGlobal("fetch", aiFlagged("violence", "critical"));
    const critRes = await postScan(app, {
      childId: CHILD.id,
      app: "sms",
      source: "sms",
      contact: "TelcoOne",
      text: "Send the top-up code tonight or else",
      senderIsService: true,
    });
    expect(critRes.statusCode).toBe(200);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const createdAlert = prismaMock.alert.create.mock.calls[0]?.[0]?.data as {
      severity: string;
      metadata: Record<string, unknown>;
    };
    expect(createdAlert.severity).toBe("critical");
    expect(createdAlert.metadata.senderIsService).toBe(true);
  });
});
