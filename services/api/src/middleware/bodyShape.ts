import type { FastifyInstance } from "fastify";

/**
 * Refuse a JSON body that holds far more entries than any app sends, before a route's schema reads it.
 *
 * The byte limit alone does not bound the work: `zod` checks every element and keeps one or more error objects
 * for each bad one, also when the list has a `.max()`. A body inside the byte limit can therefore cost far more
 * time and memory than its size suggests. The largest batches our apps send are 1,000 entries in one list.
 *
 * Runs in `preValidation`: after the body is parsed, before the session check and the handler.
 */
export const MAX_LIST_ENTRIES = 5_000;
/** Every list entry and object field of the body together. */
export const MAX_BODY_VALUES = 100_000;

/** Iterative on purpose: a deeply nested body must not exhaust the call stack. */
export function bodyShapeAllowed(body: unknown, maxList = MAX_LIST_ENTRIES, maxValues = MAX_BODY_VALUES): boolean {
  if (typeof body !== "object" || body === null || Buffer.isBuffer(body)) return true;
  const open: object[] = [body];
  let values = 0;
  for (let next = open.pop(); next !== undefined; next = open.pop()) {
    const isList = Array.isArray(next);
    const children: unknown[] = isList ? (next as unknown[]) : Object.values(next);
    if (isList && children.length > maxList) return false;
    values += children.length;
    if (values > maxValues) return false;
    for (const child of children) if (typeof child === "object" && child !== null) open.push(child);
  }
  return true;
}

export function registerBodyShapeCheck(app: FastifyInstance): void {
  app.addHook("preValidation", async (req, reply) => {
    if (bodyShapeAllowed(req.body)) return;
    // The route's pattern only (`/v1/rules/:childId`): neither the address nor the body goes to the log.
    const route = req.routeOptions.url;
    req.log.warn({ route }, "request body refused: too many entries");
    return reply.code(413).send({ error: "too_many_items" });
  });
}
