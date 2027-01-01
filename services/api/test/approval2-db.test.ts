import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { buildApp } from "./helpers.js";

/**
 * The AI model learning choice (#1373, migration 0091) through the real routes on a real Postgres: what is asked, what
 * is stored, and what is current. Same database rules as protection-end-db.test.ts. Synthetic rows only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "approval2_ledger";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The consent tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", "approval2_ledger");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const { prisma } = await import("../src/db.js");
const { approval2Routes } = await import("../src/routes/approval2.js");
const { registerClientHeader } = await import("../src/middleware/clientHeader.js");
const { emailVerificationGuard } = await import("../src/middleware/requireVerifiedEmail.js");
const { meRoutes } = await import("../src/routes/me.js");
const { APPROVAL2_NOTICE_VERSION } = await import("../src/lib/approval2Copy.js");
const { currentApproval2State } = await import("../src/lib/approval2Consent.js");
const { mayCountVotes, verifyTrainingIntakeAtDb } = await import("../src/lib/trainingIntakeGate.js");
const { approval2Row } = await import("./approval2-row.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
const URL_NEW = "/v1/me/consents/approval2";

let parents = 0;
async function signedIn(region = "OTHER") {
  const family = await prisma.family.create({ data: { name: "Consent Test", region, timezone: "Asia/Dubai", timezoneSource: "device" } });
  const parent = await prisma.parent.create({
    data: { familyId: family.id, email: `approval2-${++parents}@example.test`, passwordHash: "x", displayName: "Test Parent" },
  });
  const accept = (purpose: string, action = "granted") => prisma.parentConsentEvent.create({
    data: { parentId: parent.id, purpose, action, textVersion: "signup-v1", locale: "en", textHash: "0".repeat(64), surface: "test" },
  });
  const app = await buildApp(async (instance) => {
    await instance.register(meRoutes);
    await instance.register(approval2Routes);
  }, "/v1/me");
  const headers = { authorization: `Bearer ${app.jwt.sign({ sub: parent.id, familyId: family.id, role: "parent" })}` };
  const get = async () => (await app.inject({ method: "GET", url: URL_NEW, headers })).json();
  const post = async (action: string, checkboxChecked = action === "consent", revision?: string) =>
    app.inject({ method: "POST", url: URL_NEW, headers, payload: {
      action, checkboxChecked, noticeVersion: APPROVAL2_NOTICE_VERSION, revision: revision ?? (await get()).revision,
    } });
  const withdraw = (payload: object = {}) => app.inject({ method: "POST", url: `${URL_NEW}/withdraw`, headers, payload });
  const turnOffOld = (textVersion: string) =>
    app.inject({ method: "PUT", url: "/v1/me/consents/ai_improvement", headers, payload: { granted: false, textVersion, locale: "en" } });
  const rows = () => prisma.approval2ConsentEvent.findMany({ where: { parentId: parent.id }, orderBy: { createdAt: "asc" } });
  return { app, headers, parent, accept, get, post, withdraw, turnOffOld, rows };
}

describeDatabase("the AI model learning choice, on real Postgres", () => {
  beforeAll(async () => {
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "true");
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const throughCmd = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  afterEach(() => vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "true"));

  afterAll(async () => {
    vi.unstubAllEnvs();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  // Mutants: update the row instead of adding one; read the oldest row as the current one.
  it("yes, then off: two rows under one consent id, and the newest is current", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    expect((await p.get()).current).toBeNull();
    expect((await p.post("consent")).statusCode).toBe(201);
    expect((await p.get()).current.effectiveState).toBe("consented");
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "false"); // the offer has ended; the way out has not
    expect((await p.post("withdraw")).statusCode).toBe(201);
    expect((await p.get()).current.effectiveState).toBe("withdrawn");
    const rows = await p.rows();
    expect(rows.map((r) => [r.state, r.buttonWording])).toEqual([
      ["consented", "I consent to optional AI model learning"],
      ["withdrawn", "Turn off AI model learning"],
    ]);
    expect(new Set(rows.map((r) => r.consentId)).size).toBe(1);
    expect(rows.map((r) => r.intakeStoppedAt !== null)).toEqual([false, true]);
  });

  // Mutants: skip the tick, the first consent, or the US rule.
  it("stores no yes without the tick, before the first consent, or for a US family", async () => {
    const p = await signedIn();
    expect((await p.post("consent")).json().error).toBe("approval1_required");
    await p.accept("terms_privacy");
    expect((await p.post("consent", false)).json().error).toBe("approval2_checkbox_required");
    const us = await signedIn("US");
    await us.accept("terms_privacy");
    expect((await us.post("consent")).json().error).toBe("approval2_not_offered");
    expect([await p.rows(), await us.rows()]).toEqual([[], []]);
  });

  // Mutants: copy the old yes into the new ledger; keep naming it after it was turned off.
  it("an old yes stays in its own table and can be turned off once", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    await p.accept("ai_improvement");
    const before = await p.get();
    expect(before.current).toBeNull();
    expect((await p.turnOffOld(before.earlierYes.textVersion)).statusCode).toBe(201);
    expect((await p.get()).earlierYes).toBeNull();
    expect((await p.turnOffOld(before.earlierYes.textVersion)).statusCode).toBe(200);
    expect(await p.rows()).toEqual([]);
    expect(await prisma.parentConsentEvent.count({ where: { parentId: p.parent.id, purpose: "ai_improvement" } })).toBe(2);
  });

  // The app sends two requests when both are on. Mutant: store a second withdrawal for the old choice.
  it("both on, and the connection drops between the two: a retry finishes it with one withdrawal each", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    expect((await p.post("consent")).statusCode).toBe(201);
    await p.accept("ai_improvement");
    const version = (await p.get()).earlierYes.textVersion;
    expect((await p.turnOffOld(version)).statusCode).toBe(201);
    const half = await p.get();
    expect([half.earlierYes, half.current.effectiveState]).toEqual([null, "consented"]);
    expect((await p.turnOffOld(version)).statusCode).toBe(200); // a phone that never got the first answer
    expect((await p.post("withdraw")).statusCode).toBe(201);
    const after = await p.get();
    expect([after.earlierYes, after.current.effectiveState]).toEqual([null, "withdrawn"]);
    expect(await prisma.parentConsentEvent.count({
      where: { parentId: p.parent.id, purpose: "ai_improvement", action: "withdrawn" },
    })).toBe(1);
    expect((await p.rows()).map((r) => r.state)).toEqual(["consented", "withdrawn"]);
  });

  // The phone sends a yes, then "off", and the yes arrives last. Mutants: don't ask for the revision; take a yes
  // without one; name only the newest yes instead of the newest choice; no row for a parent who had no yes yet.
  it("a yes that was on its way when the parent turned it off stays out, also the first one", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    const first = (await p.get()).revision;
    expect(first).toBe("none");
    expect((await p.withdraw()).statusCode).toBe(200);
    const late = await p.post("consent", true, first);
    expect([late.statusCode, late.json().error]).toEqual([409, "approval2_changed"]);
    const again = (await p.get()).revision;
    expect((await p.post("consent", true, again)).statusCode).toBe(201); // a new yes to the page as it is now
    expect((await p.post("consent", true, again)).statusCode).toBe(409); // the same tap, sent twice
    expect((await p.withdraw()).statusCode).toBe(200);
    expect((await p.post("consent", true, again)).statusCode).toBe(409);
    const without = await p.app.inject({
      method: "POST", url: URL_NEW, headers: p.headers, payload: { action: "consent", checkboxChecked: true, noticeVersion: APPROVAL2_NOTICE_VERSION },
    });
    expect(without.json().error).toBe("approval2_changed");
    expect((await p.rows()).map((r) => r.state)).toEqual(["withdrawn", "consented", "withdrawn"]);
    expect((await p.get()).current.effectiveState).toBe("withdrawn");
  });

  // Mutants: write without the parent's lock; keep the time a request began as the row's time.
  it("yes and off in the same moment: one order, and the newest row is the one stored last", async () => {
    for (let round = 0; round < 8; round++) {
      const p = await signedIn();
      await p.accept("terms_privacy");
      const [yes] = await Promise.all([p.post("consent", true, "none"), p.withdraw(), p.withdraw()]);
      const rows = await p.rows();
      expect(new Set(rows.map((r) => r.createdAt.getTime())).size).toBe(rows.length);
      expect(rows.map((r) => r.state)).toEqual(yes.statusCode === 201 ? ["consented", "withdrawn", "withdrawn"] : ["withdrawn", "withdrawn"]);
      expect((await p.get()).current.effectiveState).toBe("withdrawn");
    }
  });

  // Mutants: leave the retired box on; store a second withdrawal for it; ask for a text version, a role or a known language;
  // keep the stored messages; delete those of another parent.
  it("one request takes everything back: both boxes, a child's own yes, and the stored messages", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    expect((await p.post("consent")).statusCode).toBe(201);
    await p.accept("ai_improvement");
    const child = await prisma.child.create({
      data: { familyId: p.parent.familyId, displayName: "Test Child", birthYear: 2014, birthDate: new Date("2014-06-15") },
    });
    const { id: _id, ...row } = approval2Row;
    await prisma.approval2ConsentEvent.create({
      data: { ...row, parentId: p.parent.id, childId: child.id, region: "OTHER", checkboxWording: "test", buttonWording: "test", locale: "en",
        retentionPolicy: "test", surface: "settings_privacy_ai_learning", createdAt: new Date() },
    });
    expect((await currentApproval2State(p.parent.id, child.id))?.effectiveState).toBe("consented");
    const { familyId } = p.parent;
    const other = await prisma.parent.create({
      data: { familyId, email: `approval2-${++parents}@example.test`, passwordHash: "x", displayName: "Other Parent" },
    });
    const event = await prisma.socialEvent.create({ data: { childId: child.id, app: "made.up" } });
    for (const parentId of [p.parent.id, other.id]) {
      await prisma.trainingFeedbackSample.create({
        data: { parentId, socialEventId: event.id, childId: child.id, familyId, verdict: "concerning", messageCipher: "made-up", app: "made.up", consentTextVersion: "1" },
      });
    }
    await prisma.parent.update({ where: { id: p.parent.id }, data: { role: "guardian" } });
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "false");
    const off = await p.withdraw({ locale: "xx-unknown", noticeVersion: 7 });
    expect([off.statusCode, off.json().state]).toEqual([200, "withdrawn"]);
    expect((await p.withdraw({ locale: 5 })).statusCode).toBe(200);
    expect((await prisma.trainingFeedbackSample.findMany({ where: { familyId } })).map((s) => s.parentId)).toEqual([other.id]);
    const after = await p.get();
    expect([after.earlierYes, after.current.effectiveState]).toEqual([null, "withdrawn"]);
    expect((await currentApproval2State(p.parent.id, child.id))?.effectiveState).toBe("withdrawn");
    expect(await prisma.parentConsentEvent.count({
      where: { parentId: p.parent.id, purpose: "ai_improvement", action: "withdrawn" },
    })).toBe(1);
    expect(await prisma.parentConsentEvent.count({ where: { parentId: p.parent.id, purpose: "terms_privacy" } })).toBe(1);
  });

  // Mutants: take the address out of the update rule's list; put the address for a yes into it; ask for a confirmed address.
  it("an app too old for everything else, and an unconfirmed address, can read and turn off, never turn on", async () => {
    vi.stubEnv("CLIENT_POLICY", JSON.stringify({ "parent-app": { min: 500 } }));
    const p = await signedIn();
    await p.accept("terms_privacy");
    expect((await p.post("consent")).statusCode).toBe(201);
    await prisma.parent.update({ where: { id: p.parent.id }, data: { emailVerificationRequiredAt: new Date(), emailVerifiedAt: null } });
    const app = await buildApp(async (instance) => {
      registerClientHeader(instance);
      instance.addHook("preHandler", emailVerificationGuard);
      await instance.register(approval2Routes, { prefix: "/v1/me" });
    }, "");
    const headers = { ...p.headers, "x-osra-client": "parent-app/0.1.0+2 (android)" };
    const old = (method: "GET" | "POST", url: string, payload?: object) => app.inject({ method, url, headers, payload });
    const page = await old("GET", `${URL_NEW}?locale=en`);
    expect([page.statusCode, page.json().current.effectiveState]).toEqual([200, "consented"]);
    expect((await old("POST", URL_NEW, {
      action: "consent", checkboxChecked: true, noticeVersion: APPROVAL2_NOTICE_VERSION, revision: page.json().revision,
    })).statusCode).toBe(426);
    expect((await old("GET", `${URL_NEW}/history`)).statusCode).toBe(426);
    expect((await old("POST", `${URL_NEW}/withdraw`, {})).statusCode).toBe(200);
    expect((await p.get()).current.effectiveState).toBe("withdrawn");
  });

  /** One row of the ledger: whose yes or no, and in which minute. */
  type Entry = ["account" | "child" | "sibling", "consented" | "declined" | "withdrawn", number, { expiresAt?: Date }?];

  async function afterEntries(entries: Entry[], byOther = false) {
    const p = await signedIn();
    const family = p.parent.familyId;
    const child = (displayName: string) => prisma.child.create({ data: { familyId: family, displayName, birthYear: 2014, birthDate: new Date("2014-06-15") } });
    const [kid, sibling] = [await child("Test Child"), await child("Test Sibling")];
    const other = await prisma.parent.create({
      data: { familyId: family, email: `approval2-${++parents}@example.test`, passwordHash: "x", displayName: "Other Parent" },
    });
    await prisma.consentRecord.create({ data: { childId: kid.id, parentId: p.parent.id, method: "sms_plus", jurisdiction: "OTHER" } });
    const { id: _id, ...row } = approval2Row;
    for (const [scope, state, minute, more] of entries) {
      const at = new Date(Date.UTC(2026, 11, 28, 12, minute));
      await prisma.approval2ConsentEvent.create({
        data: {
          ...row, consentId: scope, parentId: byOther && scope === "account" ? other.id : p.parent.id, region: "OTHER", state, createdAt: at,
          childId: scope === "account" ? null : scope === "child" ? kid.id : sibling.id, intakeStoppedAt: state === "consented" ? null : at,
          checkboxWording: "test", buttonWording: "test", locale: "en", retentionPolicy: "test", surface: "settings_privacy_ai_learning", ...more,
        },
      });
    }
    const votes = await mayCountVotes({ parentId: p.parent.id, childId: kid.id, region: "OTHER", childInParentsFamily: true, childConsentActive: true });
    const intake = await verifyTrainingIntakeAtDb({
      stage: "pre_run", parentId: p.parent.id, childId: kid.id, contentCategory: "safety_labels_and_corrections", purpose: "evaluate_test_benchmark",
      buildVersion: "test", region: "OTHER", approvedBuilds: ["test"], approvedRegions: ["OTHER"],
    });
    const shown = await currentApproval2State(p.parent.id, kid.id);
    expect(shown?.effectiveState === "consented").toBe(votes); // the state shown is the one that counts
    return [votes, intake.reason];
  }
  const OPEN = [true, "no_training_intake_path"];
  const EXPIRED = { expiresAt: new Date("2026-12-28T13:00:00Z") };

  // Mutants: the child's row always wins, as before; the account's row always wins; read the account's newest row
  // instead of its newest no; compare with `gt`; leave out the scope, or take another parent's no.
  it.each<[string, Entry[], unknown[]]>([
    ["yes for the child, then a no for the account", [["child", "consented", 1], ["account", "declined", 2]], [false, "approval2_declined"]],
    ["yes for the child, then the account is turned off", [["child", "consented", 1], ["account", "withdrawn", 2]], [false, "approval2_withdrawn"]],
    ["both in the same moment", [["child", "consented", 1], ["account", "withdrawn", 1]], [false, "approval2_withdrawn"]],
    ["a no for the account, then a yes for the child", [["account", "withdrawn", 1], ["child", "consented", 2]], OPEN],
    ["a no for the child, then a yes for the account", [["child", "declined", 1], ["account", "consented", 2]], [false, "approval2_declined"]],
    ["off for the account, then on again", [["child", "consented", 1], ["account", "withdrawn", 2], ["account", "consented", 3]], OPEN],
    ["off for the account, then a yes that has expired",
      [["child", "consented", 1], ["account", "withdrawn", 2], ["account", "consented", 3, EXPIRED]], [false, "approval2_expired"]],
    ["an expired yes for the account, and no no", [["child", "consented", 1], ["account", "consented", 2, EXPIRED]], OPEN],
    ["a no for another child", [["child", "consented", 1], ["sibling", "withdrawn", 2]], OPEN],
  ])("%s", async (_name, entries, expected) => {
    expect(await afterEntries(entries)).toEqual(expected);
  });

  it("another parent's no for their account leaves this parent's yes for the child", async () => {
    expect(await afterEntries([["child", "consented", 1], ["account", "withdrawn", 2]], true)).toEqual(OPEN);
  });

  // The text changed while the page was open. Mutants: refuse a no with an older version; name today's text for it;
  // take a yes with an older version; store a version nobody here knows.
  it("takes a no from an older page and names the text it answers, and never a yes", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    const send = (action: string, noticeVersion: string) =>
      p.app.inject({ method: "POST", url: URL_NEW, headers: p.headers, payload: { action, checkboxChecked: true, noticeVersion } });
    const { id: _id, ...row } = approval2Row;
    const OLD = { noticeVersion: "approval2-older", noticeHash: "a".repeat(64), checkboxWording: "older words", purposes: ["train_own_models"] };
    await prisma.approval2ConsentEvent.create({
      data: {
        ...row, ...OLD, parentId: p.parent.id, region: "OTHER", buttonWording: "test", locale: "en", retentionPolicy: "test",
        surface: "settings_privacy_ai_learning", createdAt: new Date("2026-12-28T12:00:00Z"),
      },
    });
    const yes = await send("consent", OLD.noticeVersion);
    expect([yes.statusCode, yes.json().error]).toEqual([400, "approval2_notice_outdated"]);
    expect((await send("withdraw", OLD.noticeVersion)).statusCode).toBe(201);
    expect((await send("decline", "approval2-unknown")).statusCode).toBe(201);
    const rows = await p.rows();
    expect(rows.map((r) => r.state)).toEqual(["consented", "withdrawn", "declined"]);
    for (const r of rows.slice(1)) expect(r).toMatchObject(OLD);

    const first = await signedIn();
    expect((await first.app.inject({
      method: "POST", url: URL_NEW, headers: first.headers, payload: { action: "decline", noticeVersion: "approval2-unknown" },
    })).statusCode).toBe(201);
    expect((await first.rows()).map((r) => [r.state, r.noticeVersion])).toEqual([["declined", APPROVAL2_NOTICE_VERSION]]);
  });

  // Mutant: drop the check in migration 0091.
  it("the database itself refuses an unknown state", async () => {
    const p = await signedIn();
    await p.post("decline");
    await expect(prisma.approval2ConsentEvent.updateMany({ where: { parentId: p.parent.id }, data: { state: "yes" } })).rejects.toThrow();
    expect((await p.rows()).map((r) => r.state)).toEqual(["declined"]);
  });
});
