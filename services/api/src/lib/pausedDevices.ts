/**
 * #2024: what a pause means for a child's device. A pause only loosens: rules switch nothing on, a locked device is
 * released, and what an app collects anyway is dropped. SOS, ringing, check-in and removal never look at it.
 */
import type { FastifyReply, FastifyRequest } from "fastify";
import type { ServicePause } from "@prisma/client";
import { prisma } from "../db.js";
import { DEFAULT_COMMAND_TTL_SECONDS, enqueueDeviceCommand, MAX_ATTEMPTS, REDELIVER_AFTER_SECONDS } from "./deviceCommands.js";
import { notifyDevicesForRequestDecision } from "./ruleSync.js";
import { isPaused, serviceOf } from "./servicePause.js";

/** Commands that hold a child back or collect something. None reaches a device while the service is paused. */
export const HELD_COMMANDS = new Set(["lock", "pause", "wind_down", "pause_internet", "locate_now", "bonus_time"]);
const LOCKS = ["lock", "pause", "wind_down"];

/** Tell a family's devices that the service was paused or started again. A device that misses it learns at its next check-in. */
export async function announceService(familyId: string): Promise<void> {
  try {
    for (const { id } of await prisma.child.findMany({ where: { familyId }, select: { id: true } })) {
      await notifyDevicesForRequestDecision(id, "service_changed");
    }
  } catch (err) {
    console.error("[service-pause] devices not told", (err as Error).name);
  }
}

/**
 * Whether a device still has to be sent this command, counted from `from`: not once it confirmed one, and not while one
 * is on its way. One that ran out is sent again at once. After one that failed, or that was offered as often as it may
 * be without an answer, there is a wait. It doubles with each of those in a row: from the queue's own two minutes up to
 * the life of a command, one day.
 */
async function stillNeeds(deviceId: string, type: string, from: Date, now: Date): Promise<boolean> {
  const sent = { deviceId, type, createdAt: { gte: from } };
  if (await prisma.deviceCommand.findFirst({ where: { ...sent, status: "acked" }, select: { id: true } })) return false;
  const tries = await prisma.deviceCommand.findMany({ where: sent, orderBy: { createdAt: "desc" }, take: 12 });
  const [last] = tries;
  if (!last) return true;
  const refused = (sent: typeof last) => sent.status === "failed" || (sent.status === "delivered" && sent.attempts >= MAX_ATTEMPTS);
  if (!refused(last)) return last.status === "expired" || last.expiresAt <= now;
  const other = tries.findIndex((sent) => !refused(sent));
  const inARow = other < 0 ? tries.length : other;
  const wait = Math.min(REDELIVER_AFTER_SECONDS * 2 ** (inARow - 1), DEFAULT_COMMAND_TTL_SECONDS);
  return now.getTime() - (last.ackedAt ?? last.deliveredAt ?? last.createdAt).getTime() >= wait * 1000;
}

/**
 * At each check-in: a device that has not been told is told, and a paused one that may be locked is released. Commands
 * expire after a day, so one sent when the pause began is not enough for a device that was offline then.
 */
export async function settleDevice(deviceId: string, childId: string, now = new Date()): Promise<void> {
  const service = await serviceOf({ childId });
  if (!service || (service.state !== "paused" && !service.lastPausedAt)) return;
  if (await stillNeeds(deviceId, "rules_updated", service.since, now)) await enqueueDeviceCommand(deviceId, "rules_updated", { reason: "service_changed" });
  if (service.state !== "paused") return;

  await prisma.deviceCommand.updateMany({
    where: { deviceId, type: { in: [...HELD_COMMANDS] }, status: { in: ["pending", "delivered"] } },
    data: { status: "expired" },
  });
  const newest = (type: string[], more: object = {}) => prisma.deviceCommand.findFirst({ where: { deviceId, type: { in: type }, ...more }, orderBy: { createdAt: "desc" }, select: { createdAt: true } });
  const after = (sent: { createdAt: Date }) => new Date(sent.createdAt.getTime() + 1);
  const [lock, internet] = await Promise.all([newest(LOCKS), newest(["pause_internet"], { attempts: { gt: 0 } })]);
  const from = lock && lock.createdAt >= service.since ? after(lock) : service.since;
  if (await stillNeeds(deviceId, "unlock", from, now)) await enqueueDeviceCommand(deviceId, "unlock");
  // Only where the internet was paused: the child's app shows a line for this one. It counts from the last "pause" the
  // phone was given, however long ago: a "resume" it never got may be older than the service pause. A phone that answers
  // "failed" to that pause still keeps it, and applies it once its web filter works, so that one counts too.
  if (internet && (await stillNeeds(deviceId, "resume_internet", after(internet), now))) await enqueueDeviceCommand(deviceId, "resume_internet");
}

/** For a parent's request that would hold a child back. The app says why it is off. */
export async function refuseWhilePaused(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  const { childId } = req.params as { childId: string };
  if (await isPaused({ childId })) await reply.code(409).send({ error: "service_paused" });
}

/** The two fields every device gets. "running" always counts; "paused" only with a version above every "running" one so far. */
export const serviceFields = (service: ServicePause | null) => ({
  service: service?.state === "paused" ? ("paused" as const) : ("running" as const),
  serviceVersion: service?.version ?? 0,
});
