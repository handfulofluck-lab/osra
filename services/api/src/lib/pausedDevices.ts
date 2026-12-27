/**
 * #2024: what a pause means for a child's device. A pause only loosens: rules switch nothing on, a locked device is
 * released, and what an app collects anyway is dropped. SOS, ringing, check-in and removal never look at it.
 */
import type { FastifyReply, FastifyRequest } from "fastify";
import type { ServicePause } from "@prisma/client";
import { prisma } from "../db.js";
import { enqueueDeviceCommand } from "./deviceCommands.js";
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
 * At each check-in: a device that has not been told is told, and a paused one that may be locked is released. Commands
 * expire after a day, so one sent when the pause began is not enough for a device that was offline then.
 */
export async function settleDevice(deviceId: string, childId: string, now = new Date()): Promise<void> {
  const service = await serviceOf({ childId });
  if (!service || (service.state !== "paused" && !service.lastPausedAt)) return;
  const stands = (sent: { status: string; expiresAt: Date }) => sent.status === "acked" || sent.expiresAt > now;
  const newest = (type: string[]) => prisma.deviceCommand.findFirst({ where: { deviceId, type: { in: type } }, orderBy: { createdAt: "desc" } });

  const told = await newest(["rules_updated"]);
  if (!told || told.createdAt < service.since || !stands(told)) await enqueueDeviceCommand(deviceId, "rules_updated", { reason: "service_changed" });
  if (service.state !== "paused") return;

  await prisma.deviceCommand.updateMany({
    where: { deviceId, type: { in: [...HELD_COMMANDS] }, status: { in: ["pending", "delivered"] } },
    data: { status: "expired" },
  });
  const [lock, unlock, internet] = await Promise.all([newest(LOCKS), newest(["unlock"]), newest(["pause_internet", "resume_internet"])]);
  const from = lock && lock.createdAt > service.since ? lock.createdAt : service.since;
  if (!unlock || unlock.createdAt < from || !stands(unlock)) await enqueueDeviceCommand(deviceId, "unlock");
  // Only where the internet was paused: the child's app shows a line for this one.
  if (internet && (internet.type === "pause_internet" || (internet.createdAt >= service.since && !stands(internet)))) {
    await enqueueDeviceCommand(deviceId, "resume_internet");
  }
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
