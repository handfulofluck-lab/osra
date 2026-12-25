import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { judgeCharge } from "../src/jobs/usChildCharges.js";
import { usChargeEmail, usConsentNoticeEmail, type ChargeFacts } from "../src/lib/email/usConsentEmails.js";
import { setEmailSender } from "../src/lib/email/index.js";
import { PLACEHOLDER_US_CONSENT_TEXT as TEXT, usConsentTextHash } from "../src/lib/usConsentText.js";
import { familyRoutes } from "../src/routes/family.js";
import { usConsentRoutes } from "../src/routes/usConsent.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

/** #1477: who may use the consent routes, and the two emails. The rules themselves run in `us-consent-1477-db.test.ts`. */
const PATH = "/v1/family/children/child-1/us-consent";
const HASH = usConsentTextHash(TEXT);
let app: Awaited<ReturnType<typeof buildApp>>;

beforeEach(async () => {
  resetPrismaMock();
  vi.stubEnv("US_CHILD_CONSENT_ENABLED", "1");
  setEmailSender({ name: "test", send: async () => ({ ok: true, id: "m1" }) });
  const family = { region: "US", timezone: "America/New_York", timezoneSource: "device" };
  prismaMock.child.findUnique.mockResolvedValue({
    id: "child-1", familyId: "fam-1", birthDate: new Date(Date.UTC(new Date().getUTCFullYear() - 9, 0, 1)), family, consents: [],
  });
  prismaMock.parent.findUniqueOrThrow.mockResolvedValue({ email: "parent-1@example.com" });
  prismaMock.usChildConsent.create.mockImplementation(async ({ data }: { data: object }) => ({ id: "row-1", noticeEmailedAt: null, ...data }));
  prismaMock.familyPurchase.findMany.mockResolvedValue([]);
  prismaMock.$queryRaw.mockResolvedValue([]);
  app = await buildApp(usConsentRoutes, "/v1/family");
});
afterEach(async () => {
  await app.close();
  setEmailSender(null);
  vi.unstubAllEnvs();
});

const call = (method: "GET" | "POST", url: string, payload?: object) => app.inject({ method, url, headers: authHeader(app), ...(payload ? { payload } : {}) });
const caller = (over: object) => prismaMock.parent.findUnique.mockResolvedValue({
  id: "parent-1", familyId: "fam-1", email: "parent-1@example.com", role: "owner", permissions: [], emailVerifiedAt: new Date(0), ...over,
});

describe("the consent routes", () => {
  it("gives the owner the text and its hash", async () => {
    const res = await call("POST", PATH);
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ notice: TEXT.notice, noticeHash: HASH });
  });

  // Mutants: each guard.
  it.each([
    ["a co-parent", { role: "co_parent" }, "owner_role_required"],
    ["an owner whose email is not confirmed", { emailVerifiedAt: null }, "email_verification_required"],
  ])("%s can neither open the notice nor agree", async (_name, over, error) => {
    caller(over);
    for (const res of [await call("POST", PATH), await call("POST", `${PATH}/agree`, { noticeHash: HASH, agreed: true })]) {
      expect([res.statusCode, res.json().error]).toEqual([403, error]);
    }
    expect(prismaMock.usChildConsent.create).not.toHaveBeenCalled();
  });

  it("another family's child is not found", async () => {
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-2" });
    for (const res of [await call("GET", PATH), await call("POST", PATH), await call("POST", `${PATH}/agree`, { noticeHash: HASH, agreed: true })]) {
      expect([403, 404]).toContain(res.statusCode);
    }
  });

  it.each([[{}], [{ noticeHash: HASH }], [{ noticeHash: HASH, agreed: false }], [{ noticeHash: "x", agreed: true }]])("%o is not an agreement", async (body) => {
    expect((await call("POST", `${PATH}/agree`, body)).statusCode).toBe(400);
  });

  it("answers a changed text with 409 and a failed email with 503", async () => {
    const row = { id: "row-1", parentId: "parent-1", noticeHash: HASH, noticeEmailedAt: null };
    prismaMock.usChildConsent.findFirst.mockResolvedValue(row);
    expect((await call("POST", `${PATH}/agree`, { noticeHash: "0".repeat(64), agreed: true })).statusCode).toBe(409);
    setEmailSender({ name: "test", send: async () => ({ ok: false, reason: "x", retryable: true }) });
    const res = await call("POST", `${PATH}/agree`, { noticeHash: HASH, agreed: true });
    expect([res.statusCode, res.json()]).toEqual([503, { error: "notice_email_failed" }]);
    expect(prismaMock.usChildConsent.updateMany).not.toHaveBeenCalled();
  });

  it("with the step off says so and stores nothing", async () => {
    vi.stubEnv("US_CHILD_CONSENT_ENABLED", "0");
    expect((await call("GET", PATH)).json()).toEqual({ required: false, available: false, state: null });
    expect((await call("POST", PATH)).statusCode).toBe(409);
    expect(prismaMock.usChildConsent.create).not.toHaveBeenCalled();
  });

  it("withdrawing consent also withdraws the notice", async () => {
    prismaMock.consentRecord.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.device.findMany.mockResolvedValue([]);
    const family = await buildApp(familyRoutes, "/v1/family");
    const res = await family.inject({ method: "POST", url: "/v1/family/children/child-1/consent/revoke", headers: authHeader(family) });
    await family.close();
    expect(res.statusCode).toBe(200);
    expect(prismaMock.usChildConsent.updateMany).toHaveBeenCalledWith({ where: { childId: "child-1", withdrawnAt: null }, data: { withdrawnAt: expect.any(Date) } });
  });
});

describe("what a charge is worth", () => {
  const agreedAt = new Date("2027-01-01T10:00:00Z");
  const paid = { ref: "1", amount: "4.99", currency: "USD", chargedAt: "2027-01-01T10:00:01.000Z", state: "paid" as const, trial: false, test: false };

  it("a test purchase counts only where there are no real families", () => {
    expect(judgeCharge({ ...paid, test: true }, agreedAt, false, true)).toBe("test");
    expect(judgeCharge({ ...paid, test: true }, agreedAt, false, false)).toBe("counts");
    expect(judgeCharge(paid, agreedAt, false, true)).toBe("counts");
  });

  it("the same moment as the agreement is not after it", () => {
    expect(judgeCharge({ ...paid, chargedAt: agreedAt.toISOString() }, agreedAt, false, true)).toBe("before_notice");
  });
});

describe("the two emails", () => {
  const facts: ChargeFacts = {
    parentName: "<b>Sam</b>\nOrder number: 1", amount: "$4.99", store: "Google Play", date: "January 1, 2027", plan: "OSRA Family",
    period: "monthly", renewalDate: "February 1, 2027", orderNumber: "GPA.1",
  };

  it("the notice email holds every word of the notice", () => {
    const mail = usConsentNoticeEmail("a@example.test", TEXT);
    const words = TEXT.notice.blocks.flatMap((b) => (b.type === "list" ? b.items : b.type === "table" ? [...b.columns, ...b.rows.flat()] : [b.text]));
    for (const word of [TEXT.notice.title, ...words, TEXT.notice.tick]) {
      expect(mail.text).toContain(word);
      expect(mail.html).toContain(word);
    }
  });

  it("a name can add neither markup nor a line", () => {
    const mail = usChargeEmail("a@example.test", TEXT, facts);
    expect(mail.html).toContain("&lt;b&gt;Sam&lt;/b&gt; Order number: 1");
    expect(mail.html).not.toContain("<b>");
    expect(mail.text.split("\n").filter((line) => line.startsWith("Order number"))).toEqual([]);
    expect(mail.subject).toBe("TEST TEXT: payment of $4.99");
  });

  it("leaves out the renewal line of a plan that won't renew", () => {
    expect(usChargeEmail("a@example.test", TEXT, facts).text).toContain("Next renewal: February 1, 2027");
    const ending = usChargeEmail("a@example.test", TEXT, { ...facts, renewalDate: null });
    expect(ending.text).not.toMatch(/renewal|\{/i);
  });

  it("refuses a text with a gap nobody fills", () => {
    const broken = { ...TEXT, chargeEmail: { subject: "x", blocks: [{ type: "paragraph" as const, text: "Hello {name}" }] } };
    expect(() => usChargeEmail("a@example.test", broken, facts)).toThrow("{name}");
  });
});
