import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

const fakeRedisStore = new Map<string, string>();
async function redisGet(key: string): Promise<string | null> {
  return fakeRedisStore.get(key) ?? null;
}
async function redisSet(key: string, value: string, ...args: unknown[]): Promise<string | null> {
  if (args.includes("NX") && fakeRedisStore.has(key)) return null;
  fakeRedisStore.set(key, value);
  return "OK";
}
const fakeRedis = {
  get: vi.fn(redisGet),
  set: vi.fn(redisSet),
  incr: vi.fn(async (key: string) => {
    const next = Number(fakeRedisStore.get(key) ?? "0") + 1;
    fakeRedisStore.set(key, String(next));
    return next;
  }),
  expire: vi.fn(async (_key: string, _ttl: number) => 1),
  del: vi.fn(async (key: string) => (fakeRedisStore.delete(key) ? 1 : 0)),
  publish: vi.fn(async () => 1),
};

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", () => ({
  getRedis: () => fakeRedis,
  publishJson: vi.fn(async () => undefined),
  getJson: vi.fn(async (key: string) => {
    const raw = fakeRedisStore.get(key);
    return raw ? JSON.parse(raw) : null;
  }),
  setJson: vi.fn(async (key: string, obj: unknown) => {
    fakeRedisStore.set(key, JSON.stringify(obj));
  }),
  setJsonNx: vi.fn(async (key: string, obj: unknown) => {
    if (fakeRedisStore.has(key)) return false;
    fakeRedisStore.set(key, JSON.stringify(obj));
    return true;
  }),
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

import { FcmProvider } from "../src/lib/push/fcm.js";
import { ApnsProvider } from "../src/lib/push/apns.js";
import {
  SOS_THREAD_KEY,
  buildParentAlertMessage,
  notifyParentsOfAlert,
  setPushProviders,
} from "../src/lib/push/notify.js";
import type { PushMessage, PushProvider, PushResult } from "../src/lib/push/types.js";
import { ConsoleEmailSender, setEmailSender, type EmailMessage, type EmailSender } from "../src/lib/email/index.js";
import { SUPPORTED_EMAIL_LOCALES, sosAlertEmail } from "../src/lib/email/templates.js";
import {
  DisabledSmsSender,
  maskPhoneNumber,
  normalizeE164Phone,
  setSmsSender,
  type SmsMessage,
  type SmsResult,
  type SmsSender,
} from "../src/lib/sms/index.js";
import {
  FALLBACK_MAX_ENTRIES,
  applySosRealtimeEvent,
  buildSosSmsBody,
  createSosClientModalState,
  dispatchSosOutOfBandChannels,
  initialSosMetadata,
  nextSosReminderMetadata,
  readSosDeliveryMetadata,
  resetSosDeliveryFallbackState,
  setSosPhoneResolver,
  sosSmsHourlyCap,
} from "../src/lib/sosDelivery.js";
import { raiseAlertOnce } from "../src/lib/alerts.js";
import {
  SOS_REPEAT_BLOCKED_EVENT,
  SOS_REPEAT_MISSED_EVENT,
  resetSosReminderStateForTest,
  runSosReminderSweep,
} from "../src/jobs/sosReminder.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { publishFamilyEvent } from "../src/realtime/gateway.js";

class FakePushProvider implements PushProvider {
  readonly platform = "android" as const;
  sent: Array<{ token: string; message: PushMessage }> = [];
  async send(token: string, message: PushMessage): Promise<PushResult> {
    this.sent.push({ token, message });
    return { ok: true, messageId: `msg-${this.sent.length}` };
  }
}

class CaptureEmailSender implements EmailSender {
  readonly name = "capture";
  sent: EmailMessage[] = [];
  async send(message: EmailMessage) {
    this.sent.push(message);
    return { ok: true as const, id: `em-${this.sent.length}` };
  }
}

class CaptureSmsSender implements SmsSender {
  readonly name = "capture-sms";
  sent: SmsMessage[] = [];
  constructor(private readonly respond: (msg: SmsMessage) => SmsResult = () => ({ status: "accepted", messageId: "sms-1" })) {}
  async send(message: SmsMessage): Promise<SmsResult> {
    this.sent.push(message);
    return this.respond(message);
  }
}

const VALID_UUID_1 = "11111111-1111-4111-8111-111111111111";
const VALID_UUID_2 = "22222222-2222-4222-8222-222222222222";

describe("Item 10 server: SOS push, email, SMS seam, and persistent reminder until dismissed", () => {
  beforeEach(() => {
    resetPrismaMock();
    resetSosDeliveryFallbackState();
    fakeRedisStore.clear();
    fakeRedis.get.mockReset();
    fakeRedis.set.mockReset();
    fakeRedis.incr.mockReset();
    fakeRedis.expire.mockReset();
    fakeRedis.get.mockImplementation(async (key: string) => fakeRedisStore.get(key) ?? null);
    fakeRedis.set.mockImplementation(async (key: string, value: string, ...args: unknown[]) => {
      const hasNx = args.includes("NX");
      if (hasNx && fakeRedisStore.has(key)) return null;
      fakeRedisStore.set(key, value);
      return "OK";
    });
    fakeRedis.incr.mockImplementation(async (key: string) => {
      const next = Number(fakeRedisStore.get(key) ?? "0") + 1;
      fakeRedisStore.set(key, String(next));
      return next;
    });
    fakeRedis.expire.mockImplementation(async (_key: string, _ttl: number) => 1);
    vi.mocked(publishFamilyEvent).mockClear();
    setPushProviders(null);
    setEmailSender(null);
    setSmsSender(null);
    setSosPhoneResolver(null);
    delete process.env.APNS_CRITICAL_ALERTS_ENABLED;
    process.env.SOS_SMS_ENABLED = "true";
    delete process.env.SOS_SMS_HOURLY_CAP_PER_FAMILY;
    delete process.env.SOS_REMINDER_INTERVAL_SECONDS;
    resetSosReminderStateForTest();
    delete process.env.SOS_REMINDER_MAX_ATTEMPTS;
    delete process.env.SOS_REMINDER_MAX_WINDOW_MINUTES;
    process.env.INTERNAL_HMAC_SECRET = "sos-test-secret";
  });

  afterEach(() => {
    delete process.env.SOS_SMS_ENABLED;
    setPushProviders(null);
    setEmailSender(null);
    setSmsSender(null);
    setSosPhoneResolver(null);
  });

  /**
   * Mutant: put `alert.id` or literal "SOS" into `data` / `apnsCollapseId`, or drop `interruption-level`
   * -> breaks either the #410 content-free invariant or the Time-Sensitive / Critical Alerts wire check.
   */
  it("builds content-free SOS push payloads with time-sensitive default, critical flag toggle, and zero PII/ID leakage", () => {
    const sosAlert = {
      id: "alert-secret-999",
      childId: "child-secret-777",
      category: "sos",
      metadata: initialSosMetadata({ lat: 25.27698, lng: 55.29624 }, "2026-11-29T00:00:00.000Z", VALID_UUID_1),
    };

    const iosDefault = buildParentAlertMessage("ios", sosAlert, {});
    expect(iosDefault.data).toEqual({ w: "1", s: "1" });
    expect(iosDefault.locKeys).toEqual({ titleKey: "PUSH_ALERT_TITLE", bodyKey: "PUSH_ALERT_BODY" });
    expect(iosDefault.interruptionLevel).toBe("time-sensitive");
    expect(iosDefault.threadId).toBe(SOS_THREAD_KEY);
    expect(iosDefault.apnsCollapseId).toBe(VALID_UUID_1);

    const fcmDefault = FcmProvider.buildMessage("tok-ios", iosDefault);
    expect(fcmDefault.message.apns.payload.aps).toMatchObject({
      "interruption-level": "time-sensitive",
      sound: "default",
      "thread-id": SOS_THREAD_KEY,
    });
    expect(fcmDefault.message.apns.headers["apns-collapse-id"]).toBe(VALID_UUID_1);
    const wireDefault = JSON.stringify(fcmDefault);
    for (const canary of ["alert-secret-999", "child-secret-777", "25.27698", "SOS"]) {
      expect(wireDefault).not.toContain(canary);
    }

    // Once Apple approves Critical Alerts and APNS_CRITICAL_ALERTS_ENABLED=true is flipped:
    const iosCritical = buildParentAlertMessage("ios", sosAlert, { APNS_CRITICAL_ALERTS_ENABLED: "true" });
    expect(iosCritical.interruptionLevel).toBe("critical");
    const fcmCritical = FcmProvider.buildMessage("tok-ios", iosCritical);
    expect(fcmCritical.message.apns.payload.aps).toMatchObject({
      "interruption-level": "critical",
      sound: { critical: 1, name: "default", volume: 1.0 },
    });
    const apnsCritical = ApnsProvider.buildPayload(iosCritical);
    expect(apnsCritical.aps).toMatchObject({
      "interruption-level": "critical",
      sound: { critical: 1, name: "default", volume: 1.0 },
    });

    // Android stays data-only with opaque `{ w: "1", s: "1" }` and separate SOS collapse key.
    const androidMsg = buildParentAlertMessage("android", sosAlert, {});
    expect(androidMsg.dataOnly).toBe(true);
    expect(androidMsg.data).toEqual({ w: "1", s: "1" });
    expect(androidMsg.collapseKey).toBe(SOS_THREAD_KEY);
  });

  /**
   * Mutant: drop `canRecipientSeeLocation` or include unverified phone numbers or log raw phone numbers
   * -> leaks coordinates to a location-less guardian, relays SMS to unverified phones, or leaks PII to logs.
   */
  it("dispatches bilingual SOS email + verified-phone SMS while enforcing guardian location permission and hourly cap", async () => {
    const emailSender = new CaptureEmailSender();
    const smsSender = new CaptureSmsSender();
    setEmailSender(emailSender);
    setSmsSender(smsSender);

    const phones: Record<string, string | null> = {
      "owner-1": "+971501112233",
      "guard-loc": "+971504445566",
      "guard-noloc": "+971507778899",
      "coparent-unverified": null,
    };
    setSosPhoneResolver((p) => phones[p.id] ?? null);

    prismaMock.parent.findMany.mockResolvedValue([
      { id: "owner-1", email: "owner@example.invalid", role: "owner", permissions: [] },
      { id: "guard-loc", email: "guard-loc@example.invalid", role: "guardian", permissions: ["alerts", "location"] },
      { id: "guard-noloc", email: "guard-noloc@example.invalid", role: "guardian", permissions: ["alerts"] },
      { id: "coparent-unverified", email: "co@example.invalid", role: "co-parent", permissions: [] },
    ]);

    const logSpy = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const outcome = await dispatchSosOutOfBandChannels(
      "fam-1",
      {
        id: "sos-alert-1",
        childId: "child-1",
        category: "sos",
        createdAt: "2026-11-29T00:10:00.000Z",
        metadata: { lat: 25.27698, lng: 55.29624 },
      },
      '<b>Nadia&"Co"</b>',
      { APP_PUBLIC_URL: "https://app.osratech.com", SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "2" },
    );
    logSpy.mockRestore();

    // 4 eligible parents emailed; HTML escapes hostile child name with <bdi>.
    expect(outcome.eligibleParents).toBe(4);
    expect(outcome.emailSent).toBe(4);
    expect(emailSender.sent).toHaveLength(4);

    const ownerMail = emailSender.sent.find((m) => m.to === "owner@example.invalid")!;
    expect(ownerMail.idempotencyKey).toBe("sos-email:sos-alert-1:owner-1");
    expect(ownerMail.text).toContain("25.27698, 55.29624");
    expect(ownerMail.html).toContain("&lt;b&gt;Nadia&amp;&quot;Co&quot;&lt;/b&gt;");
    expect(ownerMail.html).not.toContain("<b>Nadia");

    const guardLocMail = emailSender.sent.find((m) => m.to === "guard-loc@example.invalid")!;
    expect(guardLocMail.text).toContain("25.27698, 55.29624");

    // Guardian with `alerts` but without `location` MUST NOT receive coordinates in email or SMS.
    const guardNoLocMail = emailSender.sent.find((m) => m.to === "guard-noloc@example.invalid")!;
    expect(guardNoLocMail.text).not.toContain("25.27698");
    expect(guardNoLocMail.html).not.toContain("25.27698");

    // Hourly cap of 2 allows first 2 verified phones and rate-limits the 3rd; unverified skipped.
    expect(outcome.smsAccepted).toBe(2);
    expect(outcome.smsRateLimited).toBe(1);
    expect(outcome.smsSkippedNoPhone).toBe(1);
    expect(smsSender.sent).toHaveLength(2);
    expect(smsSender.sent.every((m) => m.to.startsWith("+971") && m.body.includes("OSRA SOS:"))).toBe(true);

    // No raw phone numbers or email addresses in log lines.
    const logged = logSpy.mock.calls.flat().join(" ");
    expect(logged).not.toContain("501112233");
    expect(logged).not.toContain("owner@example.invalid");
  });

  /**
   * Mutant: log `message.to` or `message.body` in DisabledSmsSender, or accept non-E.164 input.
   */
  it("keeps SmsSender seam distinct across accepted / temporarily_failed / permanently_failed / disabled with zero raw PII logging", async () => {
    expect(normalizeE164Phone("+971 50-123-4567")).toBe("+971501234567");
    expect(normalizeE164Phone("0501234567")).toBeNull();
    expect(maskPhoneNumber("+971501234567")).toBe("***67");

    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const disabled = new DisabledSmsSender();
    const res = await disabled.send({ to: "+971501234567", body: "Secret SOS text" });
    expect(res).toEqual({ status: "disabled", reason: "sms_disabled" });
    const warnings = warnSpy.mock.calls.flat().join(" ");
    expect(warnings).not.toContain("501234567");
    expect(warnings).not.toContain("Secret SOS text");
    warnSpy.mockRestore();

    // Verify temporarily_failed, permanently_failed, and caller-owned idempotency deduplication.
    const transientSender = new CaptureSmsSender(() => ({
      status: "temporarily_failed",
      reason: "throttled",
    }));
    setSmsSender(transientSender);
    setEmailSender(new CaptureEmailSender());
    setSosPhoneResolver(() => "+971501234567");
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p1", email: "p1@example.invalid", role: "owner", permissions: [] },
    ]);
    const out = await dispatchSosOutOfBandChannels(
      "fam-1",
      { id: "sos-2", childId: "c1", category: "sos", metadata: {} },
      "Omar",
    );
    expect(out.smsTemporarilyFailed).toBe(1);
    expect(out.smsAccepted).toBe(0);

    // Second dispatch for the same (alert.id, parent.id) is deduplicated by the caller's Redis key.
    const dup = await dispatchSosOutOfBandChannels(
      "fam-1",
      { id: "sos-2", childId: "c1", category: "sos", metadata: {} },
      "Omar",
    );
    expect(dup.smsDeduplicated).toBe(1);
    expect(transientSender.sent).toHaveLength(1);
    expect(buildSosSmsBody({ childName: "Omar", location: null })).not.toContain("Location:");
  });

  /**
   * Mutant: drop `bypassPrefs: true` on SOS push or skip `dispatchSosOutOfBandChannels` in `raiseAlertOnce`
   * -> SOS would be silenced when `DigestPrefs.pushEnabled === false` or fail to send email/SMS.
   */
  it("raiseAlertOnce stamps opaque sosDeliveryId, bypasses pushEnabled=false mute, and sends email + SMS", async () => {
    const push = new FakePushProvider();
    const email = new CaptureEmailSender();
    const sms = new CaptureSmsSender();
    setPushProviders([push]);
    setEmailSender(email);
    setSmsSender(sms);
    setSosPhoneResolver(() => "+971509998877");

    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "sos-row-1",
      createdAt: new Date("2026-11-29T00:00:00.000Z"),
      acknowledged: false,
      ...data,
    }));
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", displayName: "Lina" });
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: "fam-1", pushEnabled: false });
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p-1", email: "mom@example.invalid", role: "owner", permissions: [], sessionVersion: 0 },
    ]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t-1", parentId: "p-1", token: "ios-tok", platform: "ios", sessionVersion: 0 },
    ]);

    const { alert } = await raiseAlertOnce({
      childId: "child-1",
      familyId: "fam-1",
      severity: "critical",
      category: "sos",
      title: "SOS pressed",
      body: "Lina pressed SOS",
      metadata: { lat: 25.2, lng: 55.3 },
    });

    const sosMeta = readSosDeliveryMetadata(alert.metadata);
    expect(sosMeta).not.toBeNull();
    expect(sosMeta!.seq).toBe(1);
    expect(push.sent).toHaveLength(1);
    expect(push.sent[0].message.interruptionLevel).toBe("time-sensitive");
    expect(push.sent[0].message.apnsCollapseId).toBe(sosMeta!.deliveryId);
    expect(email.sent).toHaveLength(1);
    expect(sms.sent).toHaveLength(1);
  });

  /**
   * Mutant: remove Redis NX claim or conditional `updateMany(acknowledged: false)` or ack stop check
   * -> duplicate reminders fire across replicas, or reminders continue after a parent dismisses the SOS.
   */
  it("re-pushes unacknowledged SOS on cadence with a fresh opaque UUID and stops immediately once acknowledged", async () => {
    const push = new FakePushProvider();
    setPushProviders([push]);

    const initialMeta = initialSosMetadata({}, "2026-11-29T00:00:00.000Z", VALID_UUID_1);
    const activeRow = {
      id: "sos-active-1",
      childId: "child-1",
      severity: "critical",
      category: "sos",
      title: "SOS",
      body: "SOS pressed",
      acknowledged: false,
      heldDuringSetup: false,
      createdAt: new Date("2026-11-29T00:00:00.000Z"),
      metadata: initialMeta,
      child: { familyId: "fam-1", displayName: "Lina" },
    };

    prismaMock.alert.findMany.mockResolvedValue([activeRow]);
    prismaMock.alert.findUnique.mockResolvedValue(activeRow);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "p-1", sessionVersion: 0 }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t-1", parentId: "p-1", token: "ios-tok", platform: "ios", sessionVersion: 0 },
    ]);

    // 1. Before interval (60s < 120s) -> does not re-push yet.
    const early = await runSosReminderSweep(new Date("2026-11-29T00:01:00.000Z"));
    expect(early.pushed).toHaveLength(0);
    expect(push.sent).toHaveLength(0);

    // 2. At 120s -> claims Redis NX, rotates sosDeliveryId, pushes seq 2 + publishes sos_reminder.
    const due = await runSosReminderSweep(new Date("2026-11-29T00:02:00.000Z"));
    expect(due.pushed).toEqual([{ alertId: "sos-active-1", childId: "child-1", seq: 2 }]);
    expect(push.sent).toHaveLength(1);
    expect(push.sent[0].message.apnsCollapseId).not.toBe(VALID_UUID_1);
    expect(push.sent[0].message.interruptionLevel).toBe("time-sensitive");
    expect(publishFamilyEvent).toHaveBeenCalledWith(
      "fam-1",
      expect.objectContaining({ type: "sos_reminder" }),
    );

    // 3. Second replica at the same timestamp -> blocked by Redis NX claim (zero duplicate push).
    const dupReplica = await runSosReminderSweep(new Date("2026-11-29T00:02:05.000Z"));
    expect(dupReplica.pushed).toHaveLength(0);
    expect(push.sent).toHaveLength(1);

    // 4. Concurrent ack race: updateMany returns count=0 -> stops without pushing.
    const seq2Row = {
      ...activeRow,
      metadata: nextSosReminderMetadata(initialMeta, "2026-11-29T00:02:00.000Z", VALID_UUID_2),
    };
    prismaMock.alert.findMany.mockResolvedValue([seq2Row]);
    prismaMock.alert.findUnique.mockResolvedValueOnce(seq2Row).mockResolvedValue({ ...seq2Row, acknowledged: true });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 0 });
    const afterConcurrentAck = await runSosReminderSweep(new Date("2026-11-29T00:04:05.000Z"));
    expect(afterConcurrentAck.pushed).toHaveLength(0);
    expect(push.sent).toHaveLength(1);
  });

  /** An SOS at 00:00 that nobody dismisses, swept every 30 seconds until `untilMinute` like the real job. */
  type SweepOptions = {
    dismissedAt?: number;
    raisedBeforeDeploy?: boolean;
    offsetSeconds?: number;
    /** The server does not run in these minutes. */
    down?: (minute: number) => boolean;
    /** Redis refuses in these minutes. */
    redisDown?: (minute: number) => boolean;
    /** What the fresh read right before a repeat finds. */
    read?: (minute: number) => "open" | "dismissed" | "held" | "gone" | "fails";
    /** The server was lost at the first minute and opened from a backup at the second, with an empty Redis. */
    restored?: [lost: number, opened: number];
  };
  async function sweepSos(untilMinute: number, options: SweepOptions = {}) {
    const { dismissedAt = Infinity, offsetSeconds = 0, down = () => false, redisDown = () => false, read = () => "open", restored } = options;
    const start = Date.parse("2026-11-29T00:00:00.000Z");
    let minute = 0;
    const row = {
      id: "sos-long-1",
      childId: "child-1",
      severity: "critical",
      category: "sos",
      title: "SOS",
      body: "SOS pressed",
      acknowledged: false,
      heldDuringSetup: false,
      createdAt: new Date(start),
      metadata: initialSosMetadata({}, new Date(start).toISOString(), VALID_UUID_1) as Record<string, unknown>,
      child: { familyId: "fam-1", displayName: "Lina Haddad" },
    };
    if (options.raisedBeforeDeploy) delete row.metadata.sosPlan;
    prismaMock.alert.findMany.mockImplementation(async (args: { where: { createdAt: { gte: Date } } }) =>
      minute < dismissedAt && row.createdAt >= args.where.createdAt.gte ? [{ ...row }] : [],
    );
    prismaMock.alert.updateMany.mockImplementation(async (args: { data: { metadata: Record<string, unknown> } }) => {
      row.metadata = args.data.metadata;
      return { count: 1 };
    });
    prismaMock.alert.findUnique.mockImplementation(async () => {
      const found = read(minute);
      if (found === "fails") throw new Error("read_failed");
      return found === "gone" ? null : { ...row, acknowledged: found === "dismissed", heldDuringSetup: found === "held" };
    });
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p-1", email: "p1@example.invalid", role: "owner", permissions: [], phoneNumber: "+971501112233", phoneVerifiedAt: new Date(start) },
    ]);
    const missed: string[] = [];
    const blocked: string[] = [];
    vi.spyOn(console, "error").mockImplementation((line: unknown) => {
      const event = JSON.parse(String(line));
      if (event.event === SOS_REPEAT_BLOCKED_EVENT) {
        expect(Object.keys(event)).toEqual(["event", "channel", "dueMinute"]);
        blocked.push(`${event.channel}:${event.dueMinute}@${minute}`);
        return;
      }
      expect(event.event).toBe(SOS_REPEAT_MISSED_EVENT);
      missed.push(`${event.channel}:${event.dueMinute}@${minute}`);
    });
    const pushMinutes: number[] = [];
    const followUps: string[] = [];
    for (let ms = offsetSeconds * 1000; ms <= untilMinute * 60_000; ms += 30_000) {
      minute = ms / 60_000;
      if (down(minute) || (restored && minute > restored[0] && minute < restored[1])) continue;
      if (restored && minute === restored[1]) {
        fakeRedisStore.clear();
        const [lostAt, openedAt] = restored.map((m) => new Date(start + m * 60_000));
        prismaMock.restoreRecordState.findUnique.mockResolvedValue({ lostAt, openedAt });
      }
      if (redisDown(minute)) {
        fakeRedis.get.mockRejectedValueOnce(new Error("redis_down"));
        fakeRedis.set.mockRejectedValueOnce(new Error("redis_down"));
      }
      const run = await runSosReminderSweep(new Date(start + ms));
      fakeRedis.get.mockReset().mockImplementation(redisGet);
      fakeRedis.set.mockReset().mockImplementation(redisSet);
      for (const _ of run.pushed) pushMinutes.push(minute);
      for (const f of run.followUps) followUps.push(`${f.channel}${f.attempt}@${minute}`);
    }
    return { pushMinutes, followUps, missed, blocked };
  }

  // Mutants: count from the last repeat (a late sweep then moves every later one), or start one after 24 hours.
  it.each([0, 15, 29])(
    "repeats the app alert 30 times in the first hour and 91 times until 23:45 h, with the timer %i s off (#2027)",
    async (offsetSeconds) => {
      const { pushMinutes, missed } = await sweepSos(25 * 60, { offsetSeconds });
      const dueMinutes = pushMinutes.map((minute) => Math.round(minute - offsetSeconds / 60));
      expect(dueMinutes.slice(0, 30)).toEqual(Array.from({ length: 30 }, (_, i) => (i + 1) * 2));
      expect(dueMinutes.slice(30)).toEqual(Array.from({ length: 91 }, (_, i) => 60 + (i + 1) * 15));
      expect(missed).toEqual([]);
    },
  );

  // Mutant: send one alert for each time that was missed, or move the later ones.
  it("sends one app alert for all the times missed in an outage (#2027)", async () => {
    const { pushMinutes } = await sweepSos(95, { down: (m) => (m > 54 && m < 59) || (m > 70 && m < 87) });
    expect(pushMinutes.slice(26)).toEqual([54, 59, 60, 87, 90]);
  });

  // Mutants: count the time away, send what was sent before again, or call it missed because Redis forgot it.
  it("goes on where it stopped after a restore, with the same repeats as ever (#2027)", async () => {
    const away = 180;
    const run = await sweepSos(28 * 60, { restored: [26, 26 + away] });
    const usual = [...Array.from({ length: 30 }, (_, i) => (i + 1) * 2), ...Array.from({ length: 91 }, (_, i) => 60 + (i + 1) * 15)];
    expect(run.pushMinutes).toEqual(usual.map((minute) => (minute <= 26 ? minute : minute + away)));
    expect(run.followUps).toEqual(["sms2@5", "email2@15", `email3@${30 + away}`]);
    expect(run.missed).toEqual([]);
  });

  // Mutant: fall back to the row the sweep began with when the fresh read finds nothing or fails.
  it.each([
    ["is still open", "open", ["sms2@5", "email2@15", "email3@30"], 15],
    ["was dismissed", "dismissed", [], 2],
    ["is held", "held", [], 2],
    ["is gone", "gone", [], 2],
    ["cannot be read", "fails", [], 2],
  ] as const)("repeats only what a fresh read allows: the SOS %s (#2027)", async (_what, found, followUps, pushes) => {
    const email = new CaptureEmailSender();
    const sms = new CaptureSmsSender();
    setEmailSender(email);
    setSmsSender(sms);
    const run = await sweepSos(31, { read: (minute) => (minute < 5 ? "open" : found) });
    expect(run.followUps).toEqual(followUps);
    expect(run.pushMinutes).toHaveLength(pushes);
    expect([sms.sent.length, email.sent.length]).toEqual(found === "open" ? [1, 2] : [0, 0]);
    if (found !== "fails") expect(run.missed).toEqual([]);
  });

  // Mutant: claim before the read, and the attempt is lost; or keep trying after the parent dismissed it.
  it("tries again after a failed read, once, and only if the SOS is still open (#2027)", async () => {
    const open = await sweepSos(12, { read: (m) => (m >= 5 && m < 8 ? "fails" : "open") });
    expect(open.followUps).toEqual(["sms2@8"]);
    expect(open.pushMinutes).toEqual([2, 4, 8, 10, 12]);
    expect(open.missed).toEqual([]);
    fakeRedisStore.clear();
    const dismissed = await sweepSos(12, { read: (m) => (m < 5 ? "open" : m < 8 ? "fails" : "dismissed") });
    expect(dismissed.followUps).toEqual([]);
    expect(dismissed.pushMinutes).toEqual([2, 4]);
  });

  // Mutant: try for longer than 10 minutes, or drop an attempt without telling anyone.
  it("drops a repeat 10 minutes after its due time, alarms once, and still sends the next one (#2027)", async () => {
    const early = await sweepSos(20, { read: (m) => (m >= 5 && m <= 15.5 ? "fails" : "open") });
    expect(early.followUps).toEqual(["email2@16"]);
    expect(early.missed).toEqual(["sms:5@15", "app:6@16"]);
    expect(early.pushMinutes).toEqual([2, 4, 16, 18, 20]);
    fakeRedisStore.clear();
    const late = await sweepSos(95, { read: (m) => (m >= 75 && m < 86 ? "fails" : "open") });
    expect(late.pushMinutes.slice(29)).toEqual([60, 90]);
    expect(late.missed).toEqual(["app:75@85"]);
  });

  // Mutants: clear the mark only when this server saw it at the start, or set it without a look at the claim.
  it.each(["before the other one sends", "after the other one has sent"])(
    "a repeat that one server sent is not reported as missed when another could not read the SOS, %s (#2027)",
    async (order) => {
      await sweepSos(60);
      const at = (minute: number) => new Date(Date.parse("2026-11-29T00:00:00.000Z") + minute * 60_000);
      const lines: string[] = [];
      vi.spyOn(console, "error").mockImplementation((line: unknown) => void lines.push(String(line)));
      // sweepSos keeps serving the same row, open and readable.
      const readOpen = prismaMock.alert.findUnique.getMockImplementation()!;
      let other: Awaited<ReturnType<typeof runSosReminderSweep>> | undefined;
      prismaMock.alert.findUnique.mockImplementationOnce(async (args: unknown) => {
        if (order === "after the other one has sent") {
          other = await runSosReminderSweep(at(75));
          throw new Error("read_failed");
        }
        prismaMock.alert.findUnique.mockImplementationOnce(async () => {
          throw new Error("read_failed");
        });
        other = await runSosReminderSweep(at(75));
        return readOpen(args);
      });
      const first = await runSosReminderSweep(at(75));
      expect([...first.pushed, ...other!.pushed]).toHaveLength(1);
      expect((await runSosReminderSweep(at(90))).pushed).toHaveLength(1);
      expect(lines).toEqual([]);
    },
  );

  // Mutant: stay silent while Redis is away, report every sweep, or report when no repeat is due.
  it("tells the team while Redis holds the repeats up, at most every 10 minutes (#2027)", async () => {
    const run = await sweepSos(30, { redisDown: (m) => m >= 4.5 && m < 27 });
    expect(run.blocked).toEqual(["sms:5@5", "app:14@15", "app:24@25"]);
    expect(run.pushMinutes).toEqual([2, 4, 27, 28, 30]);
    // The text was due at 5 and is too late at 27; the email due at 15 is too late as well.
    expect(run.missed).toEqual(["sms:5@27", "email:15@27"]);
    expect(run.followUps).toEqual(["email3@30"]);
    fakeRedisStore.clear();
    expect((await sweepSos(1.5, { redisDown: () => true })).blocked).toEqual([]);
  });

  // Mutant: wait for Redis without a limit. The sweep would hang, and nobody would be told.
  it("does not hang with a Redis that never answers (#2027)", async () => {
    await sweepSos(0);
    resetSosReminderStateForTest();
    const lines: string[] = [];
    vi.spyOn(console, "error").mockImplementation((line: unknown) => void lines.push(String(line)));
    fakeRedis.get.mockReturnValueOnce(new Promise(() => undefined));
    const run = await runSosReminderSweep(new Date("2026-11-29T00:02:00.000Z"));
    expect(run.pushed).toEqual([]);
    expect(lines).toEqual([JSON.stringify({ event: SOS_REPEAT_BLOCKED_EVENT, channel: "app", dueMinute: 2 })]);
  });

  it("the alarms match the events the job writes (#2027)", () => {
    const tf = readFileSync(
      fileURLToPath(new URL("../../../infra/terraform/env/sos_repeat_alarms.tf", import.meta.url)),
      "utf8",
    );
    for (const event of [SOS_REPEAT_MISSED_EVENT, SOS_REPEAT_BLOCKED_EVENT]) {
      expect(tf).toContain(`{ $.event = \\"${event}\\" }`);
    }
  });

  // Mutant: give the 24-hour plan to every open SOS. An SOS from yesterday would ring again after the deploy.
  it("keeps the old, short repeats for an SOS raised before the deploy (#2027)", async () => {
    const { pushMinutes, followUps } = await sweepSos(25 * 60, { raisedBeforeDeploy: true });
    expect(pushMinutes).toEqual(Array.from({ length: 11 }, (_, i) => (i + 1) * 2));
    expect(followUps).toEqual([]);
  });

  // Mutant: drop the follow-up claim, reuse the first message's key, or send both channels each time.
  it("sends 3 emails over 30 minutes and 2 texts 5 minutes apart for each SOS (#2027)", async () => {
    const email = new CaptureEmailSender();
    const sms = new CaptureSmsSender();
    setEmailSender(email);
    setSmsSender(sms);
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p-1", email: "p1@example.invalid", role: "owner", permissions: [], phoneNumber: "+971501112233", phoneVerifiedAt: new Date() },
    ]);
    await dispatchSosOutOfBandChannels("fam-1", { id: "sos-long-1", childId: "child-1", category: "sos", metadata: {} }, "Lina Haddad");
    const { followUps } = await sweepSos(120);
    expect(followUps).toEqual(["sms2@5", "email2@15", "email3@30"]);
    expect(sms.sent).toHaveLength(2);
    expect(sms.sent.every((m) => m.purpose === "sos")).toBe(true);
    expect(email.sent.map((m) => m.idempotencyKey)).toEqual([
      "sos-email:sos-long-1:p-1",
      "sos-email:sos-long-1:p-1:2",
      "sos-email:sos-long-1:p-1:3",
    ]);
  });

  it("stops every channel once a parent dismisses the SOS (#2027)", async () => {
    const email = new CaptureEmailSender();
    const sms = new CaptureSmsSender();
    setEmailSender(email);
    setSmsSender(sms);
    const { pushMinutes, followUps } = await sweepSos(60, { dismissedAt: 5 });
    expect(pushMinutes).toEqual([2, 4]);
    expect(followUps).toEqual([]);
    expect(email.sent).toHaveLength(0);
    expect(sms.sent).toHaveLength(0);
  });

  it("does not let a setting raise the family's 10 texts an hour (#2027)", async () => {
    expect(sosSmsHourlyCap({})).toBe(10);
    expect(sosSmsHourlyCap({ SOS_SMS_HOURLY_CAP_PER_FAMILY: "50" })).toBe(10);
  });

  /**
   * Mutant: allow client-supplied `sosDeliveryId` through `/alerts/internal` or omit `sos_dismissed` on ack.
   */
  it("strips client-forged SOS metadata on /alerts/internal and emits sos_dismissed when parent acks an SOS", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Lina" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "sos-route-1",
      createdAt: new Date("2026-11-29T00:00:00.000Z"),
      acknowledged: false,
      ...data,
    }));
    prismaMock.parent.findMany.mockResolvedValue([]);
    setPushProviders([]);

    const forgedId = "99999999-9999-4999-8999-999999999999";
    const raw = JSON.stringify({
      childId: "child-1",
      severity: "critical",
      category: "sos",
      title: "SOS pressed",
      body: "Help",
      metadata: { sosDeliveryId: forgedId, sosDeliverySeq: 99, sosRemindedCount: 50, note: "kept" },
    });
    const postRes = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: {
        "content-type": "application/json",
        ...signV2("sos-test-secret", raw, { caller: "ai-engine" }),
      },
      payload: raw,
    });
    expect(postRes.statusCode).toBe(201);
    const createdMeta = postRes.json().alert.metadata;
    expect(createdMeta.sosDeliveryId).not.toBe(forgedId);
    expect(createdMeta.sosDeliverySeq).toBe(1);
    expect(createdMeta.sosRemindedCount).toBe(0);
    expect(createdMeta.note).toBe("kept");

    // Parent acknowledges the SOS -> atomic false->true transition publishes `sos_dismissed` once.
    prismaMock.alert.findUnique.mockResolvedValue({
      id: "sos-route-1",
      category: "sos",
      acknowledged: false,
      heldDuringSetup: false,
      metadata: createdMeta,
      child: { familyId: "fam-1" },
    });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    vi.mocked(publishFamilyEvent).mockClear();

    const ackRes = await app.inject({
      method: "POST",
      url: "/v1/alerts/sos-route-1/ack",
      headers: authHeader(app),
    });
    expect(ackRes.statusCode).toBe(200);
    expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
    expect(publishFamilyEvent).toHaveBeenCalledWith(
      "fam-1",
      expect.objectContaining({
        type: "sos_dismissed",
        payload: { alertId: "sos-route-1" },
      }),
    );

    // Replay ack when already acknowledged -> 200 idempotent, ZERO duplicate `sos_dismissed` broadcast.
    prismaMock.alert.findUnique.mockResolvedValue({
      id: "sos-route-1",
      category: "sos",
      acknowledged: true,
      heldDuringSetup: false,
      metadata: createdMeta,
      child: { familyId: "fam-1" },
    });
    prismaMock.alert.updateMany.mockClear();
    vi.mocked(publishFamilyEvent).mockClear();

    const replayRes = await app.inject({
      method: "POST",
      url: "/v1/alerts/sos-route-1/ack",
      headers: authHeader(app),
    });
    expect(replayRes.statusCode).toBe(200);
    expect(prismaMock.alert.updateMany).not.toHaveBeenCalled();
    expect(publishFamilyEvent).not.toHaveBeenCalled();

    // Concurrent ack race (second device hits false before DB read, loses atomic updateMany count=0) -> zero duplicate broadcast.
    prismaMock.alert.findUnique.mockResolvedValue({
      id: "sos-route-1",
      category: "sos",
      acknowledged: false,
      heldDuringSetup: false,
      metadata: createdMeta,
      child: { familyId: "fam-1" },
    });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 0 });
    const raceAckRes = await app.inject({
      method: "POST",
      url: "/v1/alerts/sos-route-1/ack",
      headers: authHeader(app),
    });
    expect(raceAckRes.statusCode).toBe(200);
    expect(publishFamilyEvent).not.toHaveBeenCalled();

    expect(sosAlertEmail("p@example.invalid", { childName: "Lina", triggeredAtIso: "2026-11-29T00:00:00Z", link: "https://app.osratech.com/dashboard" }).text).toContain("Lina");
    await app.close();
  });

  /**
   * Codex #1316 review point 3: distinguish dispatched SOS from provider-accepted SMS when the SMS
   * sender is temporarily unavailable, and verify Redis-outage behavior (reminders fail closed; SMS
   * uses bounded in-process cap + dedupe).
   * Mutant: remove in-process cap fallback on Redis throw or let SMS throw abort `raiseAlertOnce`.
   */
  it("distinguishes dispatched SOS from unavailable SMS sender and bounds spend/reminders during Redis outage", async () => {
    const push = new FakePushProvider();
    const email = new CaptureEmailSender();
    const unavailableSms: SmsSender = {
      name: "unavailable-sms",
      async send() {
        return { status: "temporarily_failed", reason: "provider_unavailable" };
      },
    };
    setPushProviders([push]);
    setEmailSender(email);
    setSmsSender(unavailableSms);
    setSosPhoneResolver(() => "+971501112233");

    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "sos-unavail-1",
      createdAt: new Date("2026-11-29T00:00:00.000Z"),
      acknowledged: false,
      ...data,
    }));
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", displayName: "Lina" });
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p-1", email: "mom@example.invalid", role: "owner", permissions: [], sessionVersion: 0 },
    ]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t-1", parentId: "p-1", token: "ios-tok", platform: "ios", sessionVersion: 0 },
    ]);

    // 1. SOS alert still commits, pushes, and emails even when SMS provider is temporarily unavailable.
    const { alert } = await raiseAlertOnce({
      childId: "child-1",
      familyId: "fam-1",
      severity: "critical",
      category: "sos",
      title: "SOS pressed",
      body: "Help",
    });
    expect(alert.id).toBe("sos-unavail-1");
    expect(push.sent).toHaveLength(1);
    expect(email.sent).toHaveLength(1);

    // Direct outcome call with a throwing sender proves smsAccepted=0 and smsTemporarilyFailed=1.
    const throwingSms: SmsSender = {
      name: "throwing-sms",
      async send() {
        throw new Error("ECONNRESET");
      },
    };
    setSmsSender(throwingSms);
    const out = await dispatchSosOutOfBandChannels(
      "fam-1",
      { id: "sos-throw-1", childId: "child-1", category: "sos", metadata: {} },
      "Lina",
    );
    expect(out.emailSent).toBe(1);
    expect(out.smsAccepted).toBe(0);
    expect(out.smsTemporarilyFailed).toBe(1);

    // 2. Redis outage: reminders fail closed (0 pushed) and SMS stays bounded by in-process cap + dedupe.
    fakeRedis.set.mockRejectedValue(new Error("redis_down"));
    fakeRedis.incr.mockRejectedValue(new Error("redis_down"));

    const activeRow = {
      id: "sos-redis-down-1",
      childId: "child-1",
      severity: "critical",
      category: "sos",
      title: "SOS",
      body: "SOS pressed",
      acknowledged: false,
      heldDuringSetup: false,
      createdAt: new Date("2026-11-29T00:00:00.000Z"),
      metadata: initialSosMetadata({}, "2026-11-29T00:00:00.000Z", VALID_UUID_1),
      child: { familyId: "fam-1", displayName: "Lina" },
    };
    prismaMock.alert.findMany.mockResolvedValue([activeRow]);
    prismaMock.alert.findUnique.mockResolvedValue(activeRow);
    const outageSweep = await runSosReminderSweep(new Date("2026-11-29T00:05:00.000Z"));
    expect(outageSweep.pushed).toHaveLength(0);

    const capture = new CaptureSmsSender();
    setSmsSender(capture);
    const first = await dispatchSosOutOfBandChannels(
      "fam-outage",
      { id: "sos-o1", childId: "child-1", category: "sos", metadata: {} },
      "Lina",
      { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
    );
    expect(first.smsAccepted).toBe(1);

    // Same alert during Redis outage -> in-process dedupe blocks duplicate SMS.
    const dup = await dispatchSosOutOfBandChannels(
      "fam-outage",
      { id: "sos-o1", childId: "child-1", category: "sos", metadata: {} },
      "Lina",
      { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
    );
    expect(dup.smsDeduplicated).toBe(1);

    // Second distinct alert in same hour during Redis outage -> bounded by in-process cap=1.
    const capped = await dispatchSosOutOfBandChannels(
      "fam-outage",
      { id: "sos-o2", childId: "child-1", category: "sos", metadata: {} },
      "Lina",
      { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
    );
    expect(capped.smsRateLimited).toBe(1);
    expect(capture.sent).toHaveLength(1);
  });

  /**
   * Codex #1316 review point 4 + osra-security#99: minimal `sos_reminder` payload + deterministic
   * overlap fixture proving a delayed in-flight reminder cannot reopen a dismissed alert on another
   * Parent client, and that an ack landing mid-sweep stops the push.
   * Mutant: omit terminal `dismissedAlertIds` check in `applySosRealtimeEvent` or emit full alert
   * metadata on `sos_reminder`.
   */
  it("emits minimal sos_reminder payload, suppresses push on mid-sweep ack, and never reopens a dismissed alert on delayed reminder", async () => {
    const push = new FakePushProvider();
    setPushProviders([push]);

    const initialMeta = initialSosMetadata(
      { lat: 25.27698, lng: 55.29624, deviceId: "dev-1" },
      "2026-11-29T00:00:00.000Z",
      VALID_UUID_1,
    );
    const activeRow = {
      id: "sos-overlap-1",
      childId: "child-1",
      severity: "critical",
      category: "sos",
      title: "SOS",
      body: "Sensitive body must not ride sos_reminder",
      acknowledged: false,
      heldDuringSetup: false,
      createdAt: new Date("2026-11-29T00:00:00.000Z"),
      metadata: initialMeta,
      child: { familyId: "fam-1", displayName: "Lina" },
    };

    prismaMock.alert.findMany.mockResolvedValue([activeRow]);
    // Parent A dismisses after the fresh read: the conditional write finds nothing, and the next read says why.
    prismaMock.alert.findUnique.mockResolvedValueOnce(activeRow).mockResolvedValueOnce({ ...activeRow, acknowledged: true });
    prismaMock.alert.updateMany.mockResolvedValueOnce({ count: 0 });
    const sweep = await runSosReminderSweep(new Date("2026-11-29T00:03:00.000Z"));
    expect(sweep.pushed).toHaveLength(0);
    expect(push.sent).toHaveLength(0);
    expect(publishFamilyEvent).not.toHaveBeenCalled();

    // Capture the minimal event of a repeat that was already on its way when the SOS was dismissed.
    prismaMock.alert.findUnique.mockResolvedValue(activeRow);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    await runSosReminderSweep(new Date("2026-11-29T00:04:00.000Z"));
    expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
    const [, publishedEvent] = vi.mocked(publishFamilyEvent).mock.calls[0];
    expect(publishedEvent.type).toBe("sos_reminder");
    expect(Object.keys(publishedEvent.payload as Record<string, unknown>).sort()).toEqual([
      "alertId",
      "childId",
      "seq",
      "sosDeliveryId",
    ]);
    const serialized = JSON.stringify(publishedEvent.payload);
    expect(serialized).not.toContain("25.27698");
    expect(serialized).not.toContain("Sensitive body");
    expect(serialized).not.toContain("Lina");

    // Deterministic out-of-order overlap on Parent B: `sos_dismissed` arrives BEFORE delayed in-flight `sos_reminder`.
    let clientB = createSosClientModalState();
    clientB = applySosRealtimeEvent(clientB, {
      type: "sos_reminder",
      payload: { alertId: "sos-overlap-1", childId: "child-1", seq: 1, sosDeliveryId: VALID_UUID_1 },
    });
    expect(clientB.activeAlertIds.has("sos-overlap-1")).toBe(true);

    clientB = applySosRealtimeEvent(clientB, {
      type: "sos_dismissed",
      payload: { alertId: "sos-overlap-1" },
    });
    expect(clientB.activeAlertIds.has("sos-overlap-1")).toBe(false);

    // Delayed in-flight seq 2 reminder arrives after dismissal -> MUST NOT reopen `sos-overlap-1`.
    clientB = applySosRealtimeEvent(clientB, {
      type: "sos_reminder",
      payload: publishedEvent.payload as { alertId: string; childId: string; seq: number; sosDeliveryId: string },
    });
    expect(clientB.activeAlertIds.has("sos-overlap-1")).toBe(false);
    expect(clientB.dismissedAlertIds.has("sos-overlap-1")).toBe(true);

    // A brand-new SOS alert with a distinct alertId still opens normally.
    clientB = applySosRealtimeEvent(clientB, {
      type: "sos_reminder",
      payload: { alertId: "sos-new-2", childId: "child-1", seq: 1, sosDeliveryId: VALID_UUID_2 },
    });
    expect(clientB.activeAlertIds.has("sos-new-2")).toBe(true);
  });

  /**
   * Codex #1316 review (`7249442215`): hard spend bound on local Redis-outage fallback maps.
   * Mutant: replace expired-only pruning + fail-closed at `FALLBACK_MAX_ENTRIES` with `.clear()`
   * -> filling 1,000 synthetic keys wipes unexpired `fam-syn-0`, letting it bypass cap=1 and letting
   * the 1,001st family send instead of failing closed.
   */
  it("retains unexpired local outage fallback entries at capacity, fails closed when full, and prunes only after expiry", async () => {
    const email = new CaptureEmailSender();
    const sms = new CaptureSmsSender();
    setEmailSender(email);
    setSmsSender(sms);
    setSosPhoneResolver(() => "+971501112233");

    // Simulate Redis outage throughout this test.
    fakeRedis.set.mockRejectedValue(new Error("redis_down"));
    fakeRedis.incr.mockRejectedValue(new Error("redis_down"));

    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p-1", email: "mom@example.invalid", role: "owner", permissions: [] },
    ]);

    const t0 = Date.parse("2026-11-29T00:00:00.000Z");
    const nowSpy = vi.spyOn(Date, "now").mockReturnValue(t0);
    const infoSpy = vi.spyOn(console, "info").mockImplementation(() => undefined);

    try {
      // 1. Fill all FALLBACK_MAX_ENTRIES (1,000) unexpired synthetic families & alert keys at cap=1.
      for (let i = 0; i < FALLBACK_MAX_ENTRIES; i += 1) {
        const res = await dispatchSosOutOfBandChannels(
          `fam-syn-${i}`,
          { id: `sos-syn-${i}`, childId: "c-1", category: "sos", metadata: {} },
          "Lina",
          { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
        );
        expect(res.smsAccepted).toBe(1);
      }
      expect(sms.sent).toHaveLength(FALLBACK_MAX_ENTRIES);

      // 2. 1,001st unexpired synthetic key fails closed (both idempotency table and budget table full; 0 SMS sent).
      const overflow = await dispatchSosOutOfBandChannels(
        "fam-syn-overflow",
        { id: "sos-syn-overflow", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
        { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
      );
      expect(overflow.smsAccepted).toBe(0);
      expect(overflow.smsDeduplicated + overflow.smsRateLimited).toBe(1);
      expect(sms.sent).toHaveLength(FALLBACK_MAX_ENTRIES);

      // 3. First unexpired family (`fam-syn-0`) is STILL retained at cap=1 (never wiped by `.clear()`).
      // Even when idempotency table has space after 24h? First test same-hour replay with same alertId (deduped)
      // AND verify budget retention directly by advancing 0s with a fresh test for budget-only saturation.
      const replay0 = await dispatchSosOutOfBandChannels(
        "fam-syn-0",
        { id: "sos-syn-0", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
        { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
      );
      expect(replay0.smsAccepted).toBe(0);
      expect(replay0.smsDeduplicated).toBe(1);

      // 4. Advance past 24h + 1s (both 1h budget buckets and 24h dedupe entries expired) -> expired entries prune cleanly.
      nowSpy.mockReturnValue(t0 + 24 * 3600 * 1000 + 1000);
      const afterExpiry = await dispatchSosOutOfBandChannels(
        "fam-syn-overflow",
        { id: "sos-syn-overflow-after", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
        { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
      );
      expect(afterExpiry.smsAccepted).toBe(1);
      expect(sms.sent).toHaveLength(FALLBACK_MAX_ENTRIES + 1);

      // 5. Budget-only saturation check: keep dedupe keys in Redis while budget Redis fails, fill 1,000 families,
      // then verify `fam-syn-0` is STILL rate-limited (never wiped) and `fam-syn-overflow2` fails closed.
      resetSosDeliveryFallbackState();
      fakeRedis.set.mockResolvedValue("OK"); // Redis idempotency works; only budget `incr` fails
      nowSpy.mockReturnValue(t0);
      for (let i = 0; i < FALLBACK_MAX_ENTRIES; i += 1) {
        await dispatchSosOutOfBandChannels(
          `fam-b-${i}`,
          { id: `sos-b-${i}`, childId: "c-1", category: "sos", metadata: {} },
          "Lina",
          { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
        );
      }
      const budgetOverflow = await dispatchSosOutOfBandChannels(
        "fam-b-overflow",
        { id: "sos-b-overflow", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
        { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
      );
      expect(budgetOverflow.smsAccepted).toBe(0);
      expect(budgetOverflow.smsRateLimited).toBe(1);

      const retainedFirst = await dispatchSosOutOfBandChannels(
        "fam-b-0",
        { id: "sos-b-0-second", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
        { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
      );
      expect(retainedFirst.smsAccepted).toBe(0);
      expect(retainedFirst.smsRateLimited).toBe(1);

      // Advance past 1h + 1s -> expired hourly buckets prune cleanly and `fam-b-overflow` is accepted.
      nowSpy.mockReturnValue(t0 + 3600 * 1000 + 1000);
      const budgetAfterHour = await dispatchSosOutOfBandChannels(
        "fam-b-overflow",
        { id: "sos-b-overflow-after", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
        { SOS_SMS_ENABLED: "true", SOS_SMS_HOURLY_CAP_PER_FAMILY: "1" },
      );
      expect(budgetAfterHour.smsAccepted).toBe(1);
    } finally {
      infoSpy.mockRestore();
      nowSpy.mockRestore();
    }
  });

  /**
   * Mutant: emit raw ISO timestamps, bare unclickable coordinates, or inline `|` Arabic SMS ->
   * UI/UX (7256344705) & Arabic Bureau (7256398890) regressions caught immediately.
   */
  it("formats SOS email in family timezone with clickable map links and exact Bureau EN/AR SMS/email copy", () => {
    const email = sosAlertEmail("parent@example.invalid", {
      childName: "Lina",
      triggeredAtIso: "2026-11-29T13:05:12.000Z",
      timeZone: "Asia/Dubai",
      location: { lat: 25.11, lng: 55.2, takenAt: new Date("2026-11-28T21:30:00.000Z") },
      link: "https://app.osratech.com/dashboard",
    });

    // Never prints raw ISO string; prints local Asia/Dubai time + zone in both EN and AR.
    expect(email.text).not.toContain("2026-11-29T13:05:12.000Z");
    expect(email.html).not.toContain("2026-11-29T13:05:12.000Z");
    expect(email.text).toContain("(Asia/Dubai)");
    expect(email.text).toContain("بتوقيت Asia/Dubai");
    // Clickable Google Maps URL in HTML + text, with LRI/PDI isolated coordinates in Arabic fallback.
    expect(email.html).toContain('href="https://maps.google.com/?q=25.11000,55.20000"');
    expect(email.text).toContain("View location on map: https://maps.google.com/?q=25.11000,55.20000");
    expect(email.text).toContain("عرض الموقع على الخريطة: https://maps.google.com/?q=25.11000,55.20000 (\u206625.11000, 55.20000\u2069)");
    expect(email.text).toContain("افتح تطبيق أسرة فورًا لترى التنبيه، ثم أغلقه بعد الاطمئنان على طفلك.");
    expect(email.subject).toContain("نداء استغاثة من \u2068Lina\u2069");

    // The position is dated: 21:30 UTC the day before is 01:30 on the 29th in Dubai.
    expect(email.text).toContain("Position from 29 Nov 2026, 01:30 (Asia/Dubai).");
    expect(email.text).toMatch(/وقت تحديد الموقع: 29 نوفمبر 2026.*01:30 بتوقيت Asia\/Dubai\./);

    // Guardian without location permission gets zero map URL / coordinates.
    const noLoc = sosAlertEmail("guardian@example.invalid", {
      childName: "",
      triggeredAtIso: "2026-11-29T13:05:12.000Z",
      timeZone: "UTC",
      location: null,
      link: "https://app.osratech.com/dashboard",
    });
    expect(noLoc.text).not.toContain("maps.google.com");
    expect(noLoc.text).not.toContain("osition");
    expect(noLoc.text).not.toContain("(UTC)");
    expect(noLoc.subject).toBe("OSRA SOS: your child needs help · نداء استغاثة من طفلك");

    // SMS separates EN and AR with newline, uses map link, and uses Arabic fallback when name missing.
    const smsWithLoc = buildSosSmsBody({
      childName: "Lina",
      location: { lat: 25.11, lng: 55.2, takenAt: new Date("2026-11-29T10:05:00.000Z") },
      timeZone: "Asia/Dubai",
      now: new Date("2026-11-29T13:05:12.000Z"),
    });
    const [smsEn, smsAr] = smsWithLoc.split("\n");
    expect(smsEn).toBe("OSRA SOS: Lina needs help. Location at 14:05: https://maps.google.com/?q=25.11000,55.20000 Open OSRA now.");
    expect(smsAr).toBe(
      "استغاثة من \u2068Lina\u2069 عبر تطبيق أسرة. الموقع المسجَّل في 14:05: https://maps.google.com/?q=25.11000,55.20000 افتح التطبيق الآن.",
    );

    const smsNoName = buildSosSmsBody({ childName: "   ", location: null });
    expect(smsNoName).toBe(
      "OSRA SOS: Your child needs help. Open OSRA now.\nاستغاثة من طفلك عبر تطبيق أسرة. افتح التطبيق الآن.",
    );
  });

  /**
   * #2027: the phone comes from the parent row, not from a replaced resolver. The mock honours `select`, as the
   * database does. Mutant: drop `phoneNumber` or `phoneVerifiedAt` from the select, and no SOS text is ever sent.
   */
  it("texts the verified number stored on the parent, and never an unverified one", async () => {
    const sms = new CaptureSmsSender();
    setSmsSender(sms);
    setEmailSender(new CaptureEmailSender());
    const rows: Array<Record<string, unknown>> = [
      { id: "p1", email: "a@example.invalid", role: "owner", permissions: [], phoneNumber: "+971501112233", phoneVerifiedAt: new Date() },
      { id: "p2", email: "b@example.invalid", role: "co-parent", permissions: [], phoneNumber: "+971504445566", phoneVerifiedAt: null },
    ];
    prismaMock.parent.findMany.mockImplementation(async (args: { select: Record<string, boolean> }) =>
      rows.map((row) => Object.fromEntries(Object.entries(row).filter(([key]) => args.select[key]))),
    );
    const outcome = await dispatchSosOutOfBandChannels(
      "fam-1",
      { id: "sos-real-phone", childId: "c1", category: "sos", metadata: {} },
      "Lina",
    );
    expect(sms.sent.map((m) => m.to)).toEqual(["+971501112233"]);
    expect(outcome.smsAccepted).toBe(1);
    expect(outcome.smsSkippedNoPhone).toBe(1);
  });

  /** Mutant: ignore `language`, drop it from the select, or put the map link in a text to Turkey or Malaysia. */
  it("writes the SOS email and text in the parent's own language, and sends no link to a Turkish or Malaysian number", async () => {
    const sms = new CaptureSmsSender();
    const email = new CaptureEmailSender();
    setSmsSender(sms);
    setEmailSender(email);
    const verified = { role: "owner", permissions: [], phoneVerifiedAt: new Date() };
    const rows: Array<Record<string, unknown>> = [
      { ...verified, id: "fr", email: "fr@example.invalid", phoneNumber: "+33612345678", language: "fr" },
      { ...verified, id: "tr", email: "tr@example.invalid", phoneNumber: "+905321234567", language: "tr" },
      { ...verified, id: "my", email: "my@example.invalid", phoneNumber: "+60123456789", language: "ms" },
      { ...verified, id: "none", email: "none@example.invalid", phoneNumber: "+971501112233", language: null },
    ];
    prismaMock.parent.findMany.mockImplementation(async (args: { select: Record<string, boolean> }) =>
      rows.map((row) => Object.fromEntries(Object.entries(row).filter(([key]) => args.select[key]))),
    );
    await dispatchSosOutOfBandChannels(
      "fam-1",
      { id: "sos-lang", childId: "c1", category: "sos", metadata: { lat: 25.11, lng: 55.2, ageSeconds: 0, sosPressedAt: new Date().toISOString() } },
      "Lina",
    );
    const text = (to: string) => sms.sent.find((m) => m.to === to)!.body;
    const mailText = (to: string) => email.sent.find((m) => m.to === to)!.text;
    const link = "https://maps.google.com/?q=25.11000,55.20000";
    expect(text("+33612345678")).toMatch(
      /^SOS OSRA : Lina a besoin d'aide\. Position \(\d\d:\d\d UTC\) : https:\S+ Ouvrez OSRA maintenant\.$/,
    );
    expect(text("+33612345678")).toContain(link);
    expect(text("+905321234567")).toBe("OSRA SOS: Lina yardım istiyor. Yerini görmek için OSRA’yı açın.");
    expect(text("+60123456789")).toMatch(/^OSRA SOS: Lina memerlukan bantuan\. .*OSRA/);
    expect(text("+60123456789")).not.toContain("http");
    expect(mailText("my@example.invalid")).toContain(link);
    expect(text("+971501112233").split("\n")).toHaveLength(2);
    const mail = (to: string) => email.sent.find((m) => m.to === to)!;
    expect(mail("fr@example.invalid").subject).toBe("SOS OSRA : \u2068Lina\u2069 a besoin d’aide");
    expect(mail("tr@example.invalid").text).toContain(link);
    expect(mail("none@example.invalid").subject).toContain(" · ");
  });

  // Mutant: count back from any age. The email then throws on the date, and the parent gets no SOS email.
  it("still sends the email and the text when the age of the position is impossible (#2036)", async () => {
    const sms = new CaptureSmsSender();
    const email = new CaptureEmailSender();
    setSmsSender(sms);
    setEmailSender(email);
    setSosPhoneResolver(() => "+971501112233");
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p1", email: "a@example.invalid", role: "owner", permissions: [], language: "en" },
    ]);
    const outcome = await dispatchSosOutOfBandChannels(
      "fam-1",
      { id: "sos-age", childId: "c1", category: "sos", metadata: { lat: 25.11, lng: 55.2, ageSeconds: 10_000_000_000_000 } },
      "Lina",
    );
    expect(outcome).toMatchObject({ emailSent: 1, emailFailed: 0, smsAccepted: 1 });
    expect(email.sent[0].text).toContain("The time of this position is not known.");
    expect(sms.sent[0].body).toBe("OSRA SOS: Lina needs help. Open OSRA to see where.");
  });

  // Mutant: name the child without looking at the family, or let that look-up stop the SOS.
  it("tells two children with the same first name apart, and never waits for it (#2027)", async () => {
    const send = async (id: string) => {
      const sms = new CaptureSmsSender();
      const email = new CaptureEmailSender();
      setSmsSender(sms);
      setEmailSender(email);
      setSosPhoneResolver(() => "+971501112233");
      prismaMock.parent.findMany.mockResolvedValue([
        { id: "p1", email: "a@example.invalid", role: "owner", permissions: [], language: "en" },
      ]);
      await dispatchSosOutOfBandChannels("fam-1", { id, childId: "c1", category: "sos", metadata: {} }, "Mohammed Ali Hassan");
      return [sms.sent[0].body, email.sent[0].subject];
    };
    const family = [{ id: "c1", displayName: "Mohammed Ali Hassan" }, { id: "c2", displayName: "Mohammed Omar Hassan" }];
    prismaMock.child.findMany.mockResolvedValue(family);
    for (const text of await send("sos-brothers")) expect(text).toMatch(/Mohammed Ali(?! Hassan)/);
    prismaMock.child.findMany.mockResolvedValue(family.slice(0, 1));
    for (const text of await send("sos-only-child")) expect(text).not.toContain("Ali");
    prismaMock.child.findMany.mockRejectedValue(new Error("db_down"));
    for (const text of await send("sos-family-fails")) expect(text).toMatch(/Mohammed(?! Ali)/);
    prismaMock.child.findMany.mockReturnValue(new Promise(() => undefined));
    for (const text of await send("sos-family-hangs")) expect(text).toMatch(/Mohammed(?! Ali)/);
    prismaMock.child.findMany.mockResolvedValue([]);
  });

  /** Mutant: default the switch to on, or accept any value but "true". */
  it("sends no SOS text while SOS_SMS_ENABLED is off, and still emails", async () => {
    const sms = new CaptureSmsSender();
    const email = new CaptureEmailSender();
    setSmsSender(sms);
    setEmailSender(email);
    setSosPhoneResolver(() => "+971501112233");
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p1", email: "a@example.invalid", role: "owner", permissions: [] },
    ]);
    for (const [i, value] of [undefined, "false", "1", "TRUE"].entries()) {
      const outcome = await dispatchSosOutOfBandChannels(
        "fam-1",
        { id: `sos-off-${i}`, childId: "c1", category: "sos", metadata: {} },
        "Lina",
        { SOS_SMS_ENABLED: value },
      );
      expect(outcome.smsDisabled).toBe(1);
      expect(outcome.emailSent).toBe(1);
    }
    expect(sms.sent).toHaveLength(0);
    expect(email.sent).toHaveLength(4);
  });

  // Mutant: send an undated link, or tell a guardian without the permission that there is a place.
  it("dates every position, and sends one it cannot date to the app instead (#2027)", () => {
    const now = new Date("2026-12-23T12:00:00.000Z");
    const at = (takenAt: Date | null, timeZone: string | null = "Asia/Dubai", mayCarryLink = true) =>
      buildSosSmsBody({ childName: "Lina", location: { lat: 25.11, lng: 55.2, takenAt }, timeZone, now, mayCarryLink }, "en");
    expect(at(new Date("2026-12-23T10:05:00.000Z"))).toContain("Location at 14:05: https://");
    expect(at(new Date("2026-12-22T10:05:00.000Z"))).toContain("Location at 22 Dec, 14:05: https://");
    expect(at(new Date("2026-12-23T10:05:00.000Z"), null)).toContain("Location at 10:05 UTC: https://");
    const arabic = (takenAt: Date, timeZone: string | null) =>
      buildSosSmsBody({ childName: "لينا", location: { lat: 25.11, lng: 55.2, takenAt }, timeZone, now }, "ar");
    expect(arabic(new Date("2026-12-22T10:05:00.000Z"), "Asia/Dubai")).toContain("الموقع المسجَّل في 22 ديسمبر، 14:05: https://");
    expect(arabic(new Date("2026-12-23T10:05:00.000Z"), null)).toContain("الموقع المسجَّل في 10:05 بتوقيت UTC: https://");
    const inApp = "OSRA SOS: Lina needs help. Open OSRA to see where.";
    expect(at(null)).toBe(inApp);
    expect(at(new Date("2026-12-23T10:05:00.000Z"), "Asia/Dubai", false)).toBe(inApp);
    expect(buildSosSmsBody({ childName: "Lina", location: null }, "en")).toBe("OSRA SOS: Lina needs help. Open OSRA now.");
  });

  /** Mutant: ignore the locale, leave a placeholder unfilled, or add a letter that turns English into a longer text. */
  it("writes the SOS text in each of the seven languages, one line, with the name and map link", () => {
    const opts = {
      childName: "Lina",
      location: { lat: 25.11, lng: 55.2, takenAt: new Date("2026-12-22T10:05:00.000Z") },
      now: new Date("2026-12-23T12:00:00.000Z"),
    };
    const all = SUPPORTED_EMAIL_LOCALES.map((lang) => buildSosSmsBody(opts, lang));
    expect(new Set(all).size).toBe(7);
    for (const body of all) {
      expect(body).toContain("Lina");
      expect(body).toContain("https://maps.google.com/?q=25.11000,55.20000 ");
      expect(body).not.toMatch(/[{}\n]/);
    }
    // English and French stay in the basic SMS alphabet, so each is one billed part.
    for (const lang of ["en", "fr"] as const) {
      const body = buildSosSmsBody(opts, lang);
      expect(body).toMatch(/^[\x20-\x5F\x61-\x7Aé]+$/);
      expect(body.length).toBeLessThanOrEqual(160);
    }
  });

  /**
   * #1305 Item 15 (B1): SOS must never log or count email as sent when no provider delivered it.
   * Mutant: counting `res.ok` from `ConsoleEmailSender` (or any sender returning `delivered: false`)
   * into `outcome.emailSent` causes staging logs to report `emailSent=1` right after `[email:unconfigured]`.
   */
  it("never logs or counts SOS email as sent when email provider is unconfigured, console, or fails", async () => {
    setSosPhoneResolver(() => null);
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "owner-1", email: "owner@example.invalid", role: "owner", permissions: [] },
      { id: "co-1", email: "co@example.invalid", role: "co-parent", permissions: [] },
    ]);

    const infoSpy = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const logSpy = vi.spyOn(console, "log").mockImplementation(() => undefined);
    try {
      // 1. Production ConsoleEmailSender (unconfigured staging/prod): 0 sent, 2 unconfigured, 0 failed.
      setEmailSender(new ConsoleEmailSender(true));
      const prodOut = await dispatchSosOutOfBandChannels(
        "fam-unconf",
        { id: "sos-unconf-prod", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
      );
      expect(prodOut.emailSent).toBe(0);
      expect(prodOut.emailUnconfigured).toBe(2);
      expect(prodOut.emailFailed).toBe(0);
      const prodLine = infoSpy.mock.calls.at(-1)?.join(" ") ?? "";
      expect(prodLine).toContain("emailSent=0 emailUnconfigured=2 emailFailed=0");
      expect(warnSpy).toHaveBeenCalledTimes(2);

      // 2. Dev ConsoleEmailSender: still not delivered to an inbox -> 0 sent, 2 unconfigured.
      infoSpy.mockClear();
      setEmailSender(new ConsoleEmailSender(false));
      const devOut = await dispatchSosOutOfBandChannels(
        "fam-unconf",
        { id: "sos-unconf-dev", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
      );
      expect(devOut.emailSent).toBe(0);
      expect(devOut.emailUnconfigured).toBe(2);
      expect(devOut.emailFailed).toBe(0);
      expect(infoSpy.mock.calls.at(-1)?.join(" ") ?? "").toContain("emailSent=0 emailUnconfigured=2 emailFailed=0");

      // 3. Default getEmailSender(env) with no EMAIL_PROVIDER / RESEND_API_KEY configured.
      infoSpy.mockClear();
      setEmailSender(null);
      const defaultOut = await dispatchSosOutOfBandChannels(
        "fam-unconf",
        { id: "sos-unconf-default", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
        { APP_PUBLIC_URL: "https://app.osratech.com" } as NodeJS.ProcessEnv,
      );
      expect(defaultOut.emailSent).toBe(0);
      expect(defaultOut.emailUnconfigured).toBe(2);
      expect(defaultOut.emailFailed).toBe(0);
      expect(infoSpy.mock.calls.at(-1)?.join(" ") ?? "").toContain("emailSent=0 emailUnconfigured=2 emailFailed=0");

      // 4. Configured sender returning ok: false or throwing -> emailSent=0, emailUnconfigured=0, emailFailed=2.
      infoSpy.mockClear();
      let calls = 0;
      const failingSender: EmailSender = {
        name: "ses",
        async send() {
          calls += 1;
          if (calls === 1) return { ok: false, reason: "MessageRejected", retryable: false };
          throw new Error("socket hang up");
        },
      };
      setEmailSender(failingSender);
      const failOut = await dispatchSosOutOfBandChannels(
        "fam-unconf",
        { id: "sos-fail", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
      );
      expect(failOut.emailSent).toBe(0);
      expect(failOut.emailUnconfigured).toBe(0);
      expect(failOut.emailFailed).toBe(2);
      expect(infoSpy.mock.calls.at(-1)?.join(" ") ?? "").toContain("emailSent=0 emailUnconfigured=0 emailFailed=2");

      // 5. Custom sender explicitly returning delivered: false -> emailSent=0, emailUnconfigured=2.
      infoSpy.mockClear();
      const nonDeliveringSender: EmailSender = {
        name: "noop-wrapper",
        async send() {
          return { ok: true, delivered: false };
        },
      };
      setEmailSender(nonDeliveringSender);
      const noopOut = await dispatchSosOutOfBandChannels(
        "fam-unconf",
        { id: "sos-noop", childId: "c-1", category: "sos", metadata: {} },
        "Lina",
      );
      expect(noopOut.emailSent).toBe(0);
      expect(noopOut.emailUnconfigured).toBe(2);
      expect(noopOut.emailFailed).toBe(0);
      expect(infoSpy.mock.calls.at(-1)?.join(" ") ?? "").toContain("emailSent=0 emailUnconfigured=2 emailFailed=0");
    } finally {
      infoSpy.mockRestore();
      warnSpy.mockRestore();
      logSpy.mockRestore();
    }
  });
});
