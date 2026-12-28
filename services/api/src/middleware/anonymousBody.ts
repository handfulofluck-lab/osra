import { Transform } from "node:stream";
import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { isBearerSession } from "../lib/sessions.js";

/**
 * How much body a request may bring before anybody has said who is asking.
 *
 * Fastify reads and parses a body before the route checks the token, up to 1 MB for each request. What our apps
 * send without a token is small: signing in, registering, pairing, and one signed alert from an iPhone. The largest
 * is a few kilobytes. So a request without a valid token gets 64 KB, decided on its headers.
 *
 * A caller that shows a token which is no longer valid gets the `401` it would have got after the upload, so an app
 * renews its session as before. A caller that shows none gets `413`.
 */
export const ANONYMOUS_BODY = 64 * 1024;

/** Leaves `req.user` alone: the routes read it as "already checked", and nothing here checks the session itself. */
function hasSession(app: FastifyInstance, req: FastifyRequest): boolean {
  const token = /^Bearer (\S+)$/i.exec(req.headers.authorization ?? "")?.[1];
  if (!token) return false;
  try {
    return isBearerSession(app.jwt.verify<{ purpose?: string }>(token));
  } catch {
    return false;
  }
}

const tooLarge = (reply: FastifyReply) => reply.code(413).send({ error: "body_too_large" });

/** Needs `@fastify/jwt` on the app. Without a valid token the routes' own checks still decide everything else. */
export function registerAnonymousBodyLimit(app: FastifyInstance): void {
  app.addHook("onRequest", async (req, reply) => {
    const declared = req.headers["content-length"];
    // The usual case costs one comparison. A caller that sends more than it declares is cut off by Node itself.
    if (declared === undefined || Number(declared) <= ANONYMOUS_BODY) return;
    if (hasSession(app, req)) return;
    if (req.headers.authorization !== undefined) return reply.code(401).send({ error: "unauthorized" });
    return tooLarge(reply);
  });

  // A body without a declared length has to be counted while it arrives.
  app.addHook("preParsing", async (req, _reply, payload) => {
    if (req.headers["transfer-encoding"] === undefined || req.headers["content-length"] !== undefined) return payload;
    if (hasSession(app, req)) return payload;
    let seen = 0;
    const counted = new Transform({
      transform(chunk: Buffer, _encoding, done) {
        seen += chunk.length;
        if (seen > ANONYMOUS_BODY) done(Object.assign(new Error("body_too_large"), { statusCode: 413 }));
        else done(null, chunk);
      },
    });
    payload.on("error", (error) => counted.destroy(error));
    return payload.pipe(counted);
  });
}
