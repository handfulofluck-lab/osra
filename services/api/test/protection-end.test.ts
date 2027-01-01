import { beforeEach, describe, expect, it, vi } from "vitest";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import { familyRoutes } from "../src/routes/family.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { locationRoutes } from "../src/routes/location.js";
import { authHeader, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * What a phone is told when protection is off. Only a real end carries `protectionEnded`, because the phone then
 * releases every lock and block. Mutants: mark every 428; answer the release commands with 200; leave the kinds out of the claim.
 */
const CHILD = { id: "child-1", familyId: "fam-1", family: { id: "fam-1", name: "Demo Family", region: "OTHER" } };
const DEVICE = { id: "dev-1", childId: "child-1", child: CHILD };
const READS = ["/v1/rules/child-1", "/v1/devices/dev-1/commands", "/v1/devices/dev-1/commands?ack=1&release=1", "/v1/devices/dev-1/commands?peek=1"];

type Record_ = { grantedAt: Date; expiresAt: Date | null; revokedAt: Date | null; jurisdiction: string };
const HOUR = 3_600_000;
const SAFE = ["unlock", "resume", "resume_internet", "sos_clear", "stop_ring"];
const record = (over: Partial<Record_> = {}): Record_ =>
  ({ grantedAt: new Date(Date.now() - 48 * HOUR), expiresAt: null, revokedAt: null, jurisdiction: "OTHER", ...over });

/** The stored consent records, answered the way the two queries ask for them. */
function consentRecords(...rows: Record_[]): void {
  const newestFirst = [...rows].sort((a, b) => b.grantedAt.getTime() - a.grantedAt.getTime());
  prismaMock.consentRecord.findFirst.mockImplementation(async ({ where }: { where: { revokedAt?: null } }) =>
    newestFirst.find((r) => !("revokedAt" in where) || (r.revokedAt === null && (r.expiresAt === null || r.expiresAt > new Date()))) ?? null);
}

const row = (id: string, type: string, status = "pending") => ({
  id, deviceId: "dev-1", type, payload: {}, status, createdAt: new Date(), expiresAt: new Date(Date.now() + HOUR), attempts: 0,
});

async function build(): Promise<FastifyInstance> {
  const app = Fastify({ logger: false });
  await app.register(fastifyJwt, { secret: "test-secret" });
  await app.register(familyRoutes, { prefix: "/v1/family" });
  await app.register(rulesRoutes, { prefix: "/v1/rules" });
  await app.register(deviceRoutes, { prefix: "/v1/devices" });
  await app.register(locationRoutes, { prefix: "/v1/location" });
  await app.ready();
  return app;
}

describe("what a phone is told when protection ends", () => {
  let app: FastifyInstance;
  beforeEach(async () => {
    resetPrismaMock();
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.findMany.mockResolvedValue([{ id: "dev-1" }]);
    prismaMock.deviceCommand.findMany.mockResolvedValue([]);
    prismaMock.$queryRaw.mockResolvedValue([]);
    app = await build();
  });

  it.each(READS)("%s: a withdrawn consent is a final end", async (url) => {
    consentRecords(record({ revokedAt: new Date() }));
    const res = await app.inject({ method: "GET", url, headers: deviceHeader(app) });
    expect(res.statusCode).toBe(428);
    expect(res.json()).toMatchObject({ error: "parental_consent_required", childId: "child-1", protectionEnded: true, endKind: "final" });
  });

  const noEnd: [string, Record_[]][] = [
    ["consent was never given", []],
    ["consent has expired", [record({ expiresAt: new Date(Date.now() - HOUR) })]],
    ["consent was withdrawn, given again and has expired", [
      record({ grantedAt: new Date(Date.now() - 90 * HOUR), revokedAt: new Date(Date.now() - 80 * HOUR) }),
      record({ expiresAt: new Date(Date.now() - HOUR) }),
    ]],
  ];
  it.each(noEnd)("%s: the phone pauses and gets no mark", async (_name, rows) => {
    consentRecords(...rows);
    for (const url of READS) {
      const res = await app.inject({ method: "GET", url, headers: deviceHeader(app) });
      expect(res.statusCode, url).toBe(428);
      expect(res.json(), url).not.toHaveProperty("protectionEnded");
      expect(res.json(), url).not.toHaveProperty("endKind");
    }
  });

  // #1372: an age rule can end protection too. Every row runs with the release gate on.
  // Mutants: call every closed gate final; ignore the owner's confirmation; mark a child without a date of birth.
  const US = { timezone: "America/New_York", timezoneSource: "device" };
  const byAge: [string, Record<string, unknown>, string | null][] = [
    ["the server filled a US zone, nobody has answered", { birthDate: new Date("2020-01-01"), family: { ...CHILD.family, ...US } }, "pause"],
    ["the owner confirmed the US zone", { birthDate: new Date("2020-01-01"), protectionEndConfirmedAt: new Date(), family: { ...CHILD.family, ...US, timezoneSource: "parent" } }, "final"],
    ["the owner confirmed a date of birth", { birthDate: new Date("2020-01-01"), protectionEndConfirmedAt: new Date(), family: { ...CHILD.family, region: "US" } }, "final"],
    ["the child is 18", { birthDate: new Date("2000-01-01"), family: CHILD.family }, "final"],
    ["a US child under 13 who was never open", { birthDate: new Date("2020-01-01"), family: { ...CHILD.family, region: "US" } }, null],
    ["no date of birth", { birthDate: null, family: CHILD.family }, null],
  ];
  it.each(byAge)("%s", async (_name, child, endKind) => {
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
    try {
      consentRecords(record());
      prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, protectionEndConfirmedAt: null, ...child });
      for (const url of READS) {
        const res = await app.inject({ method: "GET", url, headers: deviceHeader(app) });
        expect(res.statusCode, url).toBe(428);
        const { protectionEnded, endKind: kind } = res.json();
        expect([protectionEnded ?? null, kind ?? null], url).toEqual(endKind ? [true, endKind] : [null, null]);
      }
      const upload = await app.inject({
        method: "POST", url: "/v1/location/ping", headers: deviceHeader(app),
        payload: { lat: 25.2, lng: 55.3, accuracy: 10 },
      });
      expect(upload.json()).not.toHaveProperty("protectionEnded");
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it("consent given again: the rules answer 200", async () => {
    consentRecords(record({ grantedAt: new Date(Date.now() - 90 * HOUR), revokedAt: new Date(Date.now() - 80 * HOUR) }), record());
    const res = await app.inject({ method: "GET", url: READS[0], headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
  });

  it("a position upload gets a plain 428", async () => {
    consentRecords(record({ revokedAt: new Date() }));
    const res = await app.inject({
      method: "POST", url: "/v1/location/ping", headers: deviceHeader(app),
      payload: { deviceId: "dev-1", childId: "child-1", lat: 25.1, lng: 55.2, accuracyM: 10, capturedAt: new Date().toISOString() },
    });
    expect(res.statusCode).toBe(428);
    expect(res.json()).not.toHaveProperty("protectionEnded");
  });

  describe("the parent's way out", () => {
    const both: [string, Record_[]][] = [["with the mark", [record({ revokedAt: new Date() })]], ["without the mark", []]];

    it.each(both)("a waiting Unlock travels in the 428 %s", async (_name, rows) => {
      consentRecords(...rows);
      prismaMock.$queryRaw.mockResolvedValue([row("c1", "unlock", "delivered")]);
      const res = await app.inject({ method: "GET", url: READS[2], headers: deviceHeader(app) });
      expect(res.statusCode).toBe(428);
      expect(res.json().releaseCommands).toEqual([expect.objectContaining({ id: "c1", type: "unlock", deviceId: "dev-1" })]);
      // The claim asks for the five safe kinds, pending ones only, so each is handed out once.
      const [sql, ...values] = prismaMock.$queryRaw.mock.calls[0] as [string[], ...unknown[]];
      expect(values).toContainEqual(SAFE);
      expect(sql.join("?")).toContain(`"status" = 'pending'`);
      expect(sql.join("?")).toContain('"expiresAt" > ?');
    });

    // Mutant: claim without asking for `release=1`, and an older build uses the Unlock up without running it.
    it.each(both)("an older build leaves the Unlock waiting for the call that can run it, %s", async (_name, rows) => {
      consentRecords(...rows);
      prismaMock.$queryRaw.mockResolvedValue([row("c1", "unlock", "delivered")]);
      for (const query of ["", "?ack=1", "?ack=bonus_time", "?ack=1&release=0"]) {
        const old = await app.inject({ method: "GET", url: `/v1/devices/dev-1/commands${query}`, headers: deviceHeader(app) });
        expect(old.statusCode).toBe(428);
        expect(old.json()).not.toHaveProperty("releaseCommands");
      }
      expect(prismaMock.$queryRaw).not.toHaveBeenCalled();
      const res = await app.inject({ method: "GET", url: READS[2], headers: deviceHeader(app) });
      expect(res.json().releaseCommands).toEqual([expect.objectContaining({ id: "c1", type: "unlock" })]);
    });

    // The server is released before the app: an older build sees the end, and its Unlock must survive until protection is back.
    it("an older build gets the waiting Unlock with its next allowed read, after protection starts again", async () => {
      const withdrawn = record({ grantedAt: new Date(Date.now() - 90 * HOUR), revokedAt: new Date() });
      let status = "pending";
      prismaMock.deviceCommand.updateMany.mockImplementation(async ({ where, data }) => {
        const wanted = where.status?.in ?? [where.status];
        if (where.type?.in?.includes("unlock") && wanted.includes(status)) status = data.status;
        return { count: 1 };
      });
      prismaMock.$queryRaw.mockImplementation(async (strings: TemplateStringsArray) => {
        // The consent regrant locks the Child row first; that query is not the phone's command read.
        if (strings.join("").includes('FROM "Child"')) return [];
        if (status !== "pending") return [];
        status = "delivered";
        return [row("c1", "unlock", status)];
      });
      const url = "/v1/devices/dev-1/commands?ack=1";
      consentRecords(withdrawn);
      const ended = await app.inject({ method: "GET", url, headers: deviceHeader(app) });
      expect(ended.statusCode).toBe(428);
      expect(ended.json()).toMatchObject({ protectionEnded: true, endKind: "final" });
      expect(status).toBe("pending");

      prismaMock.family.findUnique.mockResolvedValue(CHILD.family);
      const again = await app.inject({
        method: "POST", url: "/v1/family/children/child-1/consent", headers: authHeader(app),
        payload: { method: "credit_card", jurisdiction: "OTHER" },
      });
      expect(again.statusCode).toBe(201);
      consentRecords(withdrawn, record({ grantedAt: new Date() }));
      const res = await app.inject({ method: "GET", url, headers: deviceHeader(app) });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual([expect.objectContaining({ id: "c1", type: "unlock" })]);
    });

    it.each(both)("a peek shows only the safe kinds and claims nothing, %s", async (_name, rows) => {
      consentRecords(...rows);
      prismaMock.deviceCommand.findMany.mockResolvedValue([...SAFE, "lock", "ring", "rules_updated"].map((type) => row(type, type)));
      const res = await app.inject({ method: "GET", url: READS[3], headers: deviceHeader(app) });
      expect(res.statusCode).toBe(428);
      expect(res.json().releaseCommands.map((c: { type: string }) => c.type)).toEqual(SAFE);
      expect(prismaMock.$queryRaw).not.toHaveBeenCalled();
    });

    it("the rules never carry commands", async () => {
      consentRecords(record({ revokedAt: new Date() }));
      const res = await app.inject({ method: "GET", url: READS[0], headers: deviceHeader(app) });
      expect(res.json()).not.toHaveProperty("releaseCommands");
    });

    it("the phone can confirm it while protection is off", async () => {
      consentRecords(record({ revokedAt: new Date() }));
      prismaMock.deviceCommand.updateMany.mockResolvedValue({ count: 1 });
      prismaMock.deviceCommand.findUnique.mockResolvedValue({ ...row("c1", "unlock", "acked"), device: DEVICE });
      const res = await app.inject({ method: "POST", url: "/v1/devices/dev-1/commands/c1/ack", headers: deviceHeader(app), payload: { status: "ok" } });
      expect(res.statusCode).toBe(200);
    });

    it.each([["unlock", 200], ["lock", 428]])("claiming a waiting %s answers %i", async (type, status) => {
      consentRecords(record({ revokedAt: new Date() }));
      prismaMock.deviceCommand.findUnique.mockResolvedValue(row("c1", type));
      prismaMock.deviceCommand.updateMany.mockResolvedValue({ count: 1 });
      const res = await app.inject({ method: "POST", url: "/v1/devices/dev-1/commands/c1/claim", headers: deviceHeader(app) });
      expect(res.statusCode).toBe(status);
    });

    it("another phone's Unlock can't be claimed", async () => {
      consentRecords(record({ revokedAt: new Date() }));
      prismaMock.deviceCommand.findUnique.mockResolvedValue({ ...row("c1", "unlock"), deviceId: "dev-2" });
      const res = await app.inject({ method: "POST", url: "/v1/devices/dev-1/commands/c1/claim", headers: deviceHeader(app) });
      expect(res.statusCode).toBe(428);
    });
  });

  describe("commands from before the end", () => {
    const expired = {
      where: {
        device: { childId: "child-1" },
        type: { in: ["lock", "pause", "pause_internet", "ring", "locate_now", "bonus_time", "wind_down"] },
        status: { in: ["pending", "delivered"] },
      },
      data: { status: "expired" },
    };
    const grant = () => app.inject({
      method: "POST", url: "/v1/family/children/child-1/consent", headers: authHeader(app),
      payload: { method: "credit_card", jurisdiction: "OTHER" },
    });
    beforeEach(() => prismaMock.family.findUnique.mockResolvedValue(CHILD.family));

    it("withdrawing consent expires them", async () => {
      const res = await app.inject({ method: "POST", url: "/v1/family/children/child-1/consent/revoke", headers: authHeader(app) });
      expect(res.statusCode).toBe(200);
      expect(prismaMock.deviceCommand.updateMany).toHaveBeenCalledWith(expired);
    });

    it("so does giving consent again, for a Lock stored in the same moment as the withdrawal", async () => {
      consentRecords(record({ revokedAt: new Date() }));
      expect((await grant()).statusCode).toBe(201);
      expect(prismaMock.deviceCommand.updateMany).toHaveBeenCalledWith(expired);
      // An Unlock that was already handed out is not offered again. One that still waits stays.
      expect(prismaMock.deviceCommand.updateMany).toHaveBeenCalledWith({
        where: { device: { childId: "child-1" }, type: { in: SAFE }, status: "delivered" }, data: { status: "expired" },
      });
    });

    it("a second consent while protection runs keeps them", async () => {
      consentRecords(record());
      expect((await grant()).statusCode).toBe(201);
      expect(prismaMock.deviceCommand.updateMany).not.toHaveBeenCalled();
    });
  });
});
