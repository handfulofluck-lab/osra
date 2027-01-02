// No listener. Run a single synthetic Fastify request, then deliberately lose its process.
// Validate before loading anything that initializes a database or a Redis client.
import assert from "node:assert/strict";
import Fastify from "fastify";
import jwt from "@fastify/jwt";
const [step, deviceId, stamp] = process.argv.slice(2);
assert.equal(process.env.NODE_ENV, "test");
const db = new URL(process.env.DATABASE_URL!);
const redis = new URL(process.env.REDIS_URL!);
assert(["postgres:", "postgresql:"].includes(db.protocol));
assert.equal(redis.protocol, "redis:");
for (const u of [db, redis]) {
  assert(["127.0.0.1", "[::1]"].includes(u.hostname));
  assert(!u.password && !u.hash);
}
assert(!redis.search && !redis.username && /^\/?$/.test(redis.pathname));
assert(/^\/osra_test_[a-z0-9_]+$/.test(db.pathname));
assert(/^\?schema=nightly_recovery_[a-f0-9]{32}$/.test(db.search));
assert(["lose-reply", "exit-at-push"].includes(step));
assert(deviceId && /^\d+$/.test(stamp));
const { prisma } = await import("../../src/db.js");
const device = await prisma.device.findUniqueOrThrow({
  where: { id: deviceId },
  select: { childId: true, child: { select: { familyId: true } }, internalSecret: true },
});
const key = "synthetic-child-test";
assert(device.internalSecret === key);
const { familyId } = device.child;
const { childId } = device;
const { setPushProviders } = await import("../../src/lib/push/notify.js");
const { setEmailSender } = await import("../../src/lib/email/index.js");
setEmailSender({ name: "local-only", send: async () => ({ ok: true }) });
setPushProviders([{ platform: "android", async send(token): Promise<never> {
  assert.equal(step, "exit-at-push");
  assert(token === "synthetic-" + familyId);
  // The transaction has committed but the simulated provider never accepted the push.
  process.exit(84);
} }]);
const app = Fastify({ logger: false });
await app.register(jwt, { secret: "synthetic-process-test-only" });
if (step === "lose-reply") {
  const { deviceRoutes } = await import("../../src/routes/devices.js");
  app.addHook("onSend", async (_request, reply, payload) => {
    assert.equal(reply.statusCode, 200);
    const rows = JSON.parse(String(payload));
    assert.equal(rows.length, 1);
    assert.equal(rows[0].type, "unlock");
    // The server claimed this command but no HTTP response reached the caller.
    process.exit(83);
  });
  await app.register(deviceRoutes, { prefix: "/v1/devices" });
  const token = app.jwt.sign({ sub: deviceId, role: "device", deviceId, childId, familyId });
  await app.inject({ method: "GET", url: "/v1/devices/" + deviceId + "/commands?ack=1",
    headers: { authorization: "Bearer " + token } });
} else {
  const { alertsRoutes } = await import("../../src/routes/alerts.js");
  const { signV2 } = await import("../../src/lib/internalAuth.js");
  await app.register(alertsRoutes, { prefix: "/v1/alerts" });
  const raw = JSON.stringify({
    childId, deviceId, severity: "critical", category: "sos", title: "Synthetic", body: "Synthetic",
    dedupeKey: deviceId + "|sos|" + stamp, metadata: { tappedAt: new Date(Number(stamp)).toISOString() },
  });
  await app.inject({ method: "POST", url: "/v1/alerts/internal", payload: raw,
    headers: { "content-type": "application/json", "x-device-id": deviceId, ...signV2(key, raw) } });
}
throw new Error("test process unexpectedly survived the request");
