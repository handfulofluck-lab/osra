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
 *     `503 overloaded` with `Retry-After`, the same answer as `loadShedding.ts`, which every agent retries.
 *
 * It adds to the route's `preHandler` list and replaces nothing there.
 */
export const LARGE_BODY_BUDGET = 32 * 1024 * 1024;
/** Fastify's default `bodyLimit`. A body up to this size takes nothing from the budget. */
export const ORDINARY_BODY = 1024 * 1024;

let reserved = 0;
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
    if (reserved + bytes > LARGE_BODY_BUDGET) {
      req.log.warn({ reserved, budget: LARGE_BODY_BUDGET }, "large body refused: answered 503 overloaded");
      return reply.code(503).header("Retry-After", String(RETRY_AFTER_SECONDS)).send({ error: "overloaded" });
    }
    reserved += bytes;
    // `close` on the response fires once, after a reply and also when the caller hangs up first.
    reply.raw.once("close", () => {
      reserved -= bytes;
    });
  };
}
