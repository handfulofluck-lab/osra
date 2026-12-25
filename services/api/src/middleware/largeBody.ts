import type { FastifyReply, FastifyRequest, onRequestAsyncHookHandler } from "fastify";
import { RETRY_AFTER_SECONDS } from "./loadShedding.js";
import { requireAuth, requireOwnDevice } from "./requireFamily.js";
import { sessionGuardHook } from "./sessionGuard.js";

/**
 * For a route whose `bodyLimit` is above Fastify's 1 MB default: decide before the body is read.
 *
 * Fastify reads and parses a body before `preHandler`, so with the usual hooks alone the server would hold and
 * parse megabytes from a caller whose token is checked only afterwards. This runs in `onRequest`, on the headers:
 *
 *  1. the caller is a paired device, not revoked, and asks for its own id;
 *  2. the large bodies this task is reading together stay within `LARGE_BODY_BUDGET`. Past it the answer is
 *     `503 overloaded` with `Retry-After`, the same answer as `loadShedding.ts`, which every agent retries;
 *  3. one device has one large body at a time on this task, so one phone can never take the room of all others. A
 *     phone that lost its connection sends the report again while the first upload still looks open here: the new
 *     one takes its place. If the first has fully arrived and is being stored, the second gets the same `503`.
 *
 * It adds to the route's `preHandler` list and replaces nothing there.
 */
export const LARGE_BODY_BUDGET = 32 * 1024 * 1024;
/** Fastify's default `bodyLimit`. A body up to this size takes nothing from the budget. */
export const ORDINARY_BODY = 1024 * 1024;

let reserved = 0;
/** The large body each device has on this task now: whether it has fully arrived, and how to end it. */
const sending = new Map<string, { arrived: () => boolean; end: () => void }>();
/** Bytes reserved now. For tests. */
export const largeBodyBytesReserved = (): number => reserved;

/** The declared length, or the route's whole limit when the caller declares none (a chunked body). */
export function bytesToReserve(contentLength: string | undefined, bodyLimit: number): number {
  const declared = contentLength === undefined ? bodyLimit : Number(contentLength);
  if (!Number.isFinite(declared)) return bodyLimit;
  return declared <= ORDINARY_BODY ? 0 : Math.min(declared, bodyLimit);
}

export function deviceLargeBodyGate(bodyLimit: number): onRequestAsyncHookHandler {
  const ownDevice = requireOwnDevice();
  return async (req: FastifyRequest, reply: FastifyReply) => {
    // The refusals of every other route, in their order: no valid bearer token, a session or device that ended.
    await requireAuth(req, reply);
    if (reply.sent) return reply;
    await sessionGuardHook(req, reply);
    if (reply.sent) return reply;
    if ((req.user as { role?: string } | undefined)?.role !== "device") {
      return reply.code(403).send({ error: "device_role_required", hint: "this route accepts only the device's own token" });
    }
    await ownDevice(req, reply);
    if (reply.sent) return reply;

    const bytes = bytesToReserve(req.headers["content-length"], bodyLimit);
    // A caller that hung up while its token was checked: `close` has already fired and would never release.
    if (bytes === 0 || reply.raw.destroyed) return;
    // `ownDevice` above matched the id in the address with the token's.
    const device = (req.params as { id: string }).id;
    const earlier = sending.get(device);
    if (earlier && !earlier.arrived()) earlier.end();
    const repeated = sending.has(device);
    if (repeated || reserved + bytes > LARGE_BODY_BUDGET) {
      req.log.warn({ reserved, budget: LARGE_BODY_BUDGET, repeated }, "large body refused: answered 503 overloaded");
      return reply.code(503).header("Retry-After", String(RETRY_AFTER_SECONDS)).send({ error: "overloaded" });
    }
    let held = true;
    const release = () => {
      if (!held) return;
      held = false;
      reserved -= bytes;
      sending.delete(device);
    };
    reserved += bytes;
    sending.set(device, {
      arrived: () => req.raw.complete,
      end: () => {
        release();
        req.raw.destroy();
      },
    });
    // `close` on the response fires once, after a reply and also when the caller hangs up first.
    reply.raw.once("close", release);
  };
}
