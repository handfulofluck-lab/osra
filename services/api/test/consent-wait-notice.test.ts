import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { type MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { runUnconfirmedChildDeletion } from "../src/jobs/unconfirmedChildDeletion.js";
import { setEmailSender, type EmailMessage, type EmailResult } from "../src/lib/email/index.js";
import { consentWaitEmail, SUPPORTED_EMAIL_LOCALES } from "../src/lib/email/templates.js";
import { CONSENT_NOTICE_DAYS } from "../src/lib/unconfirmedChild.js";
import { eraseChildData } from "../src/lib/usageModel.js";
import { getRedis } from "../src/redis.js";

/** #1372: nobody is deleted before every parent who can consent was told in time. Made-up families in a small fake database. */
const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const DUE = new Date("2027-01-22T12:00:00Z");
const before = (ms: number) => new Date(DUE.getTime() - ms);
const noticeDay = before(CONSENT_NOTICE_DAYS * DAY);

type Row = Record<string, any>;
let children: Map<string, Row>;
let owners: Row[];
let records: Row[];
let alerts: Row[];
let sent: EmailMessage[];
let lines: Row[];
let answer: (message: EmailMessage) => EmailResult;

const redis = () => getRedis() as unknown as MockRedis;
const addChild = (id: string, over: Row = {}) => children.set(id, {
  id, familyId: "f1", displayName: "Sam", birthDate: new Date("2018-06-15"), consentDueAt: DUE,
  family: { region: "US", timezone: "America/New_York", timezoneSource: "device" }, _count: { devices: 0, pairingDecisions: 0 }, ...over,
});
const run = async (at: Date) => { vi.setSystemTime(at); await runUnconfirmedChildDeletion(at); return lines.at(-1)!; };
const toldRows = (where: Row) => records.filter((r) =>
  r.kind === where.kind && (!where.familyId || r.familyId === where.familyId) && r.period.startsWith(where.period.startsWith) && (!where.sentAt || r.sentAt <= where.sentAt.lte));

beforeEach(() => {
  resetPrismaMock();
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.stubEnv("US_CONSENT_DELETION_ENABLED", "1");
  children = new Map(); records = []; alerts = []; sent = []; lines = [];
  owners = [{ id: "p1", familyId: "f1", role: "owner", email: "owner@example.test", language: "en" }];
  answer = () => ({ ok: true });
  for (const out of ["log", "error"] as const) vi.spyOn(console, out).mockImplementation((line) => {
    if (String(line).includes("unconfirmed_child")) lines.push(JSON.parse(String(line)));
  });
  prismaMock.child.findMany.mockImplementation(async ({ where, take }: Row) => [...children.values()]
    .filter((c) => c.id > where.id.gt && c.consentDueAt && c.consentDueAt <= where.consentDueAt.lte)
    .sort((a, b) => (a.id < b.id ? -1 : 1)).slice(0, take).map((c) => ({ ...c })));
  prismaMock.child.findUnique.mockImplementation(async ({ where }: Row) => children.get(where.id) ?? null);
  prismaMock.child.update.mockImplementation(async ({ where, data }: Row) => Object.assign(children.get(where.id)!, data));
  prismaMock.child.delete.mockImplementation(async ({ where }: Row) => children.delete(where.id));
  prismaMock.parent.findMany.mockImplementation(async ({ where }: Row) => owners.filter((p) => p.familyId === where.familyId && (!where.role || p.role === where.role)));
  prismaMock.digestSend.findMany.mockImplementation(async ({ where }: Row) => toldRows(where));
  prismaMock.digestSend.create.mockImplementation(async ({ data }: Row) => void records.push(data));
  prismaMock.digestSend.deleteMany.mockImplementation(async ({ where }: Row) => { const gone = toldRows(where); records = records.filter((r) => !gone.includes(r)); });
  prismaMock.alert.findFirst.mockImplementation(async ({ where }: Row) => alerts.find((a) => a.category === where.category && a.dedupeKey === where.dedupeKey) ?? null);
  prismaMock.alert.create.mockImplementation(async ({ data }: Row) => { alerts.push(data); return data; });
  setEmailSender({ name: "test", send: async (message) => { const result = answer(message); if (result.ok) sent.push(message); return result; } });
  redis().set.mockReset().mockImplementation(async () => "OK");
});
afterEach(() => {
  setEmailSender(null);
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
});

describe("the message before the deletion", () => {
  // Mutants: send a day late or early; no record, so every hour sends; delete without a message.
  it("goes out once, that many days before, and the child is deleted on the day it names", async () => {
    addChild("c1");
    await run(new Date(noticeDay.getTime() - 1));
    expect([sent.length, alerts.length]).toEqual([0, 0]);
    expect(await run(noticeDay)).toMatchObject({ event: "unconfirmed_child_deletion_completed", told: 1, deleted: 0 });
    for (let at = noticeDay.getTime(); at < DUE.getTime(); at += 12 * HOUR) await run(new Date(at));
    expect([sent.length, alerts.length, children.size]).toEqual([1, 1, 1]);
    expect(sent[0].to).toBe("owner@example.test");
    expect(sent[0].text).toContain("\u2068Sam\u2069");
    expect(sent[0].text).toContain("on 22 January 2027 (America/New_York)");
    expect(alerts[0]).toMatchObject({
      childId: "c1", familyId: "f1", severity: "warning", category: "consent_wait",
      metadata: { bodyKey: "alertBodyConsentWait", bodyParams: { child: "Sam", deletedOn: DUE.toISOString(), timeZone: "America/New_York" } },
    });
    expect(alerts[0].body).toContain("on 22 January 2027 (America/New_York)");
    expect(await run(DUE)).toMatchObject({ deleted: 1 });
    expect([children.size, records.length, sent.length]).toEqual([0, 0, 1]);
  });

  // Mutants: count a failed email as sent; keep the old date after a late message; stop trying after a refusal.
  it.each<[string, EmailResult, string]>([
    ["a failed email", { ok: false, reason: "down", retryable: true }, "EMAIL_NOT_SENT"],
    ["a refused address", { ok: false, reason: "no", retryable: false }, "EMAIL_REFUSED"],
    ["no email provider", { ok: true, delivered: false }, "EMAIL_NOT_SET_UP"],
  ])("%s holds the deletion back, raises the alarm line, and a late message gives the full time again", async (_name, result, reason) => {
    addChild("c1");
    answer = () => result;
    for (const at of [noticeDay, DUE, new Date(DUE.getTime() + 3 * DAY)]) {
      expect(await run(at)).toMatchObject({ event: "unconfirmed_child_deletion_failed", failed: 1, reason, deleted: 0 });
    }
    expect([children.size, records.length, alerts.length]).toEqual([1, 0, 1]);

    answer = () => ({ ok: true });
    sent = [];
    const late = new Date(DUE.getTime() + 4 * DAY);
    expect(await run(late)).toMatchObject({ told: 1, deleted: 0, waiting: 1 });
    expect(sent[0].text).toContain("on 2 February 2027 (America/New_York)");
    const end = late.getTime() + CONSENT_NOTICE_DAYS * DAY;
    expect(await run(new Date(end - 1))).toMatchObject({ deleted: 0 });
    expect(await run(new Date(end))).toMatchObject({ deleted: 1 });
    expect(sent).toHaveLength(1);
  });

  // Mutants: only the first owner; one owner's message counts for all; co-parents, who cannot consent.
  it("goes to every parent who can consent, each in their language, and waits for all of them", async () => {
    owners.push(
      { id: "p2", familyId: "f1", role: "owner", email: "second@example.test", language: "fr" },
      { id: "p3", familyId: "f1", role: "co-parent", email: "other@example.test", language: "en" },
    );
    addChild("c1");
    answer = ({ to }) => (to === "second@example.test" ? { ok: false, reason: "down", retryable: true } : { ok: true });
    await run(noticeDay);
    expect(sent.map((m) => m.to)).toEqual(["owner@example.test"]);
    answer = () => ({ ok: true });
    const late = new Date(noticeDay.getTime() + DAY);
    await run(late);
    expect(sent.map((m) => m.to)).toEqual(["owner@example.test", "second@example.test"]);
    expect(sent[1].subject).toBe("Le consentement manque toujours");
    expect(alerts).toHaveLength(1);
    expect(await run(DUE)).toMatchObject({ deleted: 0, waiting: 1 });
    expect(await run(new Date(DUE.getTime() + DAY))).toMatchObject({ deleted: 1 });
  });

  it("a new owner is told too, and has the full time", async () => {
    addChild("c1");
    await run(noticeDay);
    owners = [{ ...owners[0], id: "p9", email: "new@example.test" }];
    expect(await run(DUE)).toMatchObject({ told: 1, deleted: 0 });
    expect(await run(new Date(DUE.getTime() + CONSENT_NOTICE_DAYS * DAY))).toMatchObject({ deleted: 1 });
  });

  it("a family nobody can consent for is an alarm, not a deletion", async () => {
    addChild("c1");
    owners = [];
    expect(await run(DUE)).toMatchObject({ event: "unconfirmed_child_deletion_failed", reason: "NO_OWNER", deleted: 0 });
    expect(children.size).toBe(1);
  });

  // #1477 empties the date. Mutants: decide from the list read before; send from that list.
  it("a parent who consents is neither deleted nor told", async () => {
    addChild("c1");
    await run(noticeDay);
    children.get("c1")!.consentDueAt = null;
    await run(DUE);
    expect(children.size).toBe(1);

    addChild("c2");
    const listed = [{ id: "c2", familyId: "f1", consentDueAt: DUE }];
    children.get("c2")!.consentDueAt = null;
    prismaMock.child.findMany.mockResolvedValueOnce(listed);
    await run(noticeDay);
    expect(sent).toHaveLength(1);

    // The date moved on after the list was read.
    children.get("c2")!.consentDueAt = new Date(DUE.getTime() + 20 * DAY);
    prismaMock.child.findMany.mockResolvedValueOnce(listed);
    await run(noticeDay);
    expect(sent).toHaveLength(1);
  });

  // Mutant: the record doesn't name the date. After a gap in the restore record every wait begins again.
  it("a new date after a restore gets a new message", async () => {
    addChild("c1");
    await run(noticeDay);
    const again = new Date(DUE.getTime() + 20 * DAY);
    children.get("c1")!.consentDueAt = again;
    await run(DUE);
    expect(sent).toHaveLength(1);
    await run(new Date(again.getTime() - CONSENT_NOTICE_DAYS * DAY));
    expect(sent).toHaveLength(2);
    expect(sent[1].text).toContain("11 February 2027");
    expect(alerts).toHaveLength(2);
  });

  // The server stopped after the provider took the email. Mutant: remember before sending.
  it("an email that could not be remembered does not count, and goes again under the same key", async () => {
    addChild("c1");
    prismaMock.digestSend.create.mockRejectedValueOnce(Object.assign(new Error("down"), { code: "P1001" }));
    expect(await run(noticeDay)).toMatchObject({ failed: 1, reason: "P1001" });
    expect(await run(new Date(noticeDay.getTime() + HOUR))).toMatchObject({ told: 1 });
    expect(sent.map((m) => m.idempotencyKey)).toEqual(Array(2).fill(`consent_wait:c1:${DUE.toISOString()}:p1`));
  });

  // Mutants: no claim; go on without Redis.
  it("another server is sending: nothing goes out. Without Redis nothing goes out and nobody is deleted", async () => {
    addChild("c1");
    const { set } = redis();
    set.mockResolvedValueOnce(null);
    expect(await run(noticeDay)).toMatchObject({ told: 0 });
    expect(set).toHaveBeenLastCalledWith("consent-wait:notice:c1", "sending", "EX", 600, "NX");
    await run(noticeDay);
    set.mockRejectedValueOnce(new Error("down"));
    expect(await run(DUE)).toMatchObject({ event: "unconfirmed_child_deletion_failed", deleted: 0 });
    expect([sent.length, children.size]).toEqual([1, 1]);
  });

  // Mutant: tell a parent that a child is deleted who turns 13 before that day.
  it.each([
    ["turns 13 before the day", { birthDate: new Date("2014-01-20") }],
    ["has a phone", { _count: { devices: 1, pairingDecisions: 0 } }],
    ["left the US rule", { family: { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "parent" } }],
  ])("no message about a child who %s", async (_name, over) => {
    addChild("c1", over);
    await run(noticeDay);
    expect([sent.length, alerts.length]).toEqual([0, 0]);
  });

  // 03:00 UTC on the 22nd is still the 21st in New York. Mutants: the day in UTC; no zone.
  it("names the day in the family's time zone, with the zone", async () => {
    addChild("c1", { consentDueAt: new Date("2027-01-22T03:00:00Z") });
    addChild("c2", { consentDueAt: new Date("2027-01-22T03:00:00Z"), family: { region: "US", timezone: "UTC", timezoneSource: "default" } });
    await run(new Date("2027-01-15T03:00:00Z"));
    expect(sent[0].text).toContain("on 21 January 2027 (America/New_York)");
    expect(sent[1].text).toContain("on 22 January 2027 (UTC)");
  });

  // Mutant: only the first page, so children whose message keeps failing hold up everybody behind them.
  it("looks at every child, also when many wait", async () => {
    for (let i = 0; i < 201; i++) addChild(`c${String(i).padStart(3, "0")}`);
    expect(await run(noticeDay)).toMatchObject({ told: 201 });
  });

  it("the switch off tells nobody", async () => {
    vi.stubEnv("US_CONSENT_DELETION_ENABLED", "0");
    addChild("c1");
    await runUnconfirmedChildDeletion(DUE);
    expect([sent.length, alerts.length, children.size]).toEqual([0, 0, 1]);
  });

  it("a parent's own deletion of the child takes the records with it", async () => {
    addChild("c1");
    addChild("c2");
    await run(noticeDay);
    prismaMock.device.findMany.mockResolvedValue([]);
    await eraseChildData("c1", 60);
    expect(records.map((r) => r.period.split(":")[0])).toEqual(["c2"]);
  });
});

describe("the words", () => {
  // An app that doesn't know the alert yet shows the server's English. Mutant: change one of the two.
  it("the alert has the words of the parent app", async () => {
    const words = JSON.parse(readFileSync(new URL("../../../apps/parent-app/lib/l10n/app_en.arb", import.meta.url), "utf8")) as Record<string, string>;
    addChild("c1");
    await run(noticeDay);
    expect(alerts[0].title).toBe(words.alertTitleConsentWait);
    expect(alerts[0].body).toBe(words.alertBodyConsentWait.replaceAll("{child}", "Sam").replace("{day}", "22 January 2027 (America/New_York)"));
  });

  it.each(SUPPORTED_EMAIL_LOCALES)("%s: child, day, and no open placeholder", (lang) => {
    const words = JSON.parse(readFileSync(new URL(`../data/email-l10n/${lang}.json`, import.meta.url), "utf8")) as Record<string, string>;
    const { subject, text, html } = consentWaitEmail("p@example.test", { childName: "<b>Sam</b>", deletedOn: DUE, timeZone: "America/New_York" }, lang);
    expect(subject).toBe(words.consentWaitTitle);
    expect(text).toMatch(/22 \S+ 2027/);
    expect(text).toContain("\u2068<b>Sam</b>\u2069");
    expect(html).not.toContain("<b>Sam");
    expect(text + html).not.toMatch(/\{\w+\}/);
  });
});
