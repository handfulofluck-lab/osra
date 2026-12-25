import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
const redis = vi.hoisted(() => ({ client: undefined as unknown }));
vi.mock("../src/redis.js", async () => {
  const { MockRedis } = await import("./helpers.js");
  redis.client = new MockRedis();
  return { getRedis: () => redis.client, publishJson: vi.fn(), getJson: vi.fn(), setJson: vi.fn(), setJsonNx: vi.fn() };
});

const { activityV2Schema, recordActivityV2 } = await import("../src/lib/activityV2.js");
const { runActivityReceiptPurge } = await import("../src/jobs/activityReceiptPurge.js");
const { toApiRuleSet } = await import("../src/lib/ruleSync.js");

/** ADR-0068 (#1912): the parts a real database cannot show. The contract itself is in activity-v2-1912-db.test.ts. */
const ID = "94017122-4a99-4943-9c59-d58327b63e83";

describe("the v2 activity upload", () => {
  beforeEach(() => resetPrismaMock());
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
  });

  it("asks the phone to send an event again when neither a new nor an old receipt exists for it", async () => {
    // The cleanup removed the receipt between the insert that found it and the read that wanted it.
    prismaMock.activityEventReceipt.createManyAndReturn.mockResolvedValue([]);
    prismaMock.activityEventReceipt.findMany.mockResolvedValue([]);
    const now = new Date();
    const batch = activityV2Schema.parse({
      events: [{ eventId: ID, ts: now.toISOString(), type: "url", payload: { host: "example.com", blocked: false } }],
    });
    expect((await recordActivityV2({ id: "dev-1", childId: "child-1" }, batch, now)).reply)
      .toEqual({ accepted: 0, results: [{ eventId: ID, outcome: "retry" }] });
    expect(prismaMock.activityEvent.createMany).not.toHaveBeenCalled();
    expect(prismaMock.webVisit.createMany).not.toHaveBeenCalled();
  });

  it("the phone's rules name the v2 upload only while it is switched on", () => {
    const row = { id: "r", childId: "c", updatedAt: new Date() };
    expect(toApiRuleSet(row)).toMatchObject({ activityEventResultsV2: false });
    vi.stubEnv("ACTIVITY_V2_ENABLED", "1");
    expect(toApiRuleSet(row)).toMatchObject({ activityEventResultsV2: true });
  });

  it("a failed cleanup is one log line with the error code only, and does not stop the server", async () => {
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    prismaMock.$executeRaw.mockRejectedValue(Object.assign(new Error("secret query text"), { code: "P2024" }));
    await runActivityReceiptPurge();
    expect(error.mock.calls).toEqual([[JSON.stringify({ event: "activity_receipt_purge_failed", reason: "P2024" })]]);
  });
});
