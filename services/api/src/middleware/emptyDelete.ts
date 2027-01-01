import type { FastifyInstance } from "fastify";

/**
 * A DELETE that names a content type but carries no body is a request without a body.
 *
 * Fastify 4 took it that way. Fastify 5 answers `400 FST_ERR_CTP_EMPTY_JSON_BODY` before the route runs, so an
 * app that puts `content-type: application/json` on every call could no longer remove a child, a device or a
 * push token. Installed apps cannot be changed from here, so the server keeps the old reading. A DELETE that
 * does carry a body is parsed as before.
 */
export function registerEmptyDelete(app: FastifyInstance): void {
  app.addHook("onRequest", async (req) => {
    const headers = req.raw.headers;
    if (req.method !== "DELETE" || headers["content-type"] === undefined) return;
    if (headers["content-length"] === undefined && headers["transfer-encoding"] === undefined) delete headers["content-type"];
  });
}
