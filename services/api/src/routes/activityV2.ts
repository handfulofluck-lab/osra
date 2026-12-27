import type { FastifyInstance } from "fastify";
import { activityV2Enabled, activityV2Schema, recordActivityV2 } from "../lib/activityV2.js";
import { assertProcessingAllowed } from "../lib/consent.js";
import { isTransientDbError } from "../lib/errorHandler.js";
import { touchLastSeen, type PolledDevice } from "../lib/pollCadence.js";
import { safeErrorCode } from "../lib/usageModel.js";
import { requireFamily, requireOwnDevice } from "../middleware/requireFamily.js";
import { requireDeviceRole } from "./devices.js";

/** `POST /v2/devices/:id/activity` (ADR-0068, #1912). The rules are in `lib/activityV2.ts`. */
export async function activityV2Routes(app: FastifyInstance) {
  // The same three checks as v1: a device token, of this family, for its own row.
  app.post("/:id/activity", { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    if (!activityV2Enabled()) return reply.code(404).send({ error: "not_found" });
    const parsed = activityV2Schema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const device = (req as unknown as { device: PolledDevice & { id: string; childId: string } }).device;
    // ADR-0008 §2b: before anything is written, and before a stored answer is given again.
    if (!(await assertProcessingAllowed(device.childId, reply))) return;
    let recorded: Awaited<ReturnType<typeof recordActivityV2>>;
    try {
      recorded = await recordActivityV2(device, parsed.data);
    } catch (err) {
      // The shared handler answers 400 to most database errors. Here that would be wrong: eight 400s make the phone
      // drop the rows (ADR-0068 §2.4), and nothing is wrong with them. The transaction left nothing behind, so 503.
      if (isTransientDbError(err)) throw err;
      req.log.error({ metric: "activity_v2_failed", reason: safeErrorCode(err) }, "activity v2 upload rolled back");
      return reply.code(503).send({ error: "temporarily_unavailable" });
    }
    if (recorded.notice) req.log.warn({ metric: recorded.notice, deviceId: device.id }, "activity gap counters");
    await touchLastSeen(device);
    return reply.code(200).send(recorded.reply);
  });
}
