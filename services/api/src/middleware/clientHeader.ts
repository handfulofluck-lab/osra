import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { prisma } from "../db.js";
import { recordDeviceBuild } from "../lib/deviceBuildHistory.js";
import {
  isGateExempt,
  parseClientHeader,
  parseClientPolicy,
  shouldRefuseWith426,
  updateVerdict,
  type ClientIdentity,
  type UpdateVerdict,
} from "../lib/clientHeader.js";
import { normalizeEmailLocale } from "../lib/email/templates.js";
import { primaryLanguageOf } from "../lib/otp/index.js";

/**
 * ADR-0034 PR 1b: the header every client may send, the word every response carries, and the 426 gate.
 *
 * Three hooks, because each does exactly one thing:
 *  * `onRequest` — parse, decide, and refuse *before* the body is read (decision 5 rejects a body-parse the
 *    server might not understand);
 *  * `onSend` — `X-OSRA-Update` on **every** response, so an app that reads it can prompt and one that does
 *    not loses nothing;
 *  * `onResponse` — store the build, and only from a device-JWT request for that same device (A3).
 *
 * The policy is read once at boot. It ships empty, so the gate is off.
 */
interface WithClient {
  client?: ClientIdentity | null;
  clientVerdict?: UpdateVerdict;
}

/** The columns each table stores, and where the value comes from on the parsed client. */
const PUSH_TOKEN_BUILD_FIELDS = [
  ["clientApp", (c: ClientIdentity) => c.app],
  ["clientVersion", (c: ClientIdentity) => c.version],
  ["clientBuild", (c: ClientIdentity) => c.build],
  ["clientFlavour", (c: ClientIdentity) => c.flavour],
] as const;

/**
 * "Any of these columns differs" as a where clause, null-safe on purpose.
 *
 * `{ column: { not: value } }` does not match a NULL column in SQL, so a device reporting its build for the
 * first time would never satisfy it and the write would silently not happen. Each field therefore reads
 * `column IS NULL OR column != value` (#528 review advisory 1).
 */
function changes(
  fields: ReadonlyArray<readonly [string, (c: ClientIdentity) => string | number]>,
  client: ClientIdentity,
): Array<Record<string, unknown>> {
  return fields.map(([column, value]) => ({
    OR: [{ [column]: null }, { [column]: { not: value(client) } }],
  }));
}

/**
 * #2027: an SOS is sent when the parent makes no request, so the language has to be on the row by then. Only
 * the parent app is believed (it sends the language it shows, #1691); a browser's header is not the app's
 * setting. The header is only a hint about the language, never proof of which app is calling. Written only when
 * it changes, and never able to fail the request.
 */
async function rememberParentLanguage(req: FastifyRequest): Promise<void> {
  const user = req.user as { role?: string; sub?: string } | undefined;
  if (user?.role !== "parent" || !user.sub || (req as unknown as WithClient).client?.app !== "parent-app") return;
  const header = req.headers["accept-language"];
  const language = normalizeEmailLocale(primaryLanguageOf(header));
  if (language === "both") return;
  try {
    await prisma.parent.updateMany({
      where: { id: user.sub, OR: [{ language: null }, { language: { not: language } }] },
      data: { language },
    });
  } catch (err) {
    req.log.warn({ err }, "parent language update failed");
  }
}

export function registerClientHeader(app: FastifyInstance): void {
  const policy = parseClientPolicy(process.env.CLIENT_POLICY);

  app.addHook("onRequest", async (req: FastifyRequest, reply: FastifyReply) => {
    const client = parseClientHeader(req.headers["x-osra-client"]);
    const verdict = updateVerdict(client, policy);
    (req as unknown as WithClient).client = client;
    (req as unknown as WithClient).clientVerdict = verdict;
    // Only the parsed fields are ever logged — never the raw header (A3): it is client-controlled text.
    if (client) req.log.debug({ clientApp: client.app, clientBuild: client.build }, "client header");
    if (shouldRefuseWith426(client, verdict) && !isGateExempt(req.method, req.url)) {
      return reply.code(426).send({
        error: "update_required",
        app: client?.app,
        minBuild: client ? policy[client.app]?.min : undefined,
      });
    }
  });

  app.addHook("onSend", async (req, reply: FastifyReply, payload: unknown) => {
    reply.header("X-OSRA-Update", (req as unknown as WithClient).clientVerdict ?? "none");
    return payload;
  });

  app.addHook("onResponse", async (req: FastifyRequest) => {
    await rememberParentLanguage(req);
    const client = (req as unknown as WithClient).client;
    if (!client) return; // legacy: nothing to store
    const user = req.user as { role?: string; deviceId?: string; sub?: string } | undefined;
    try {
      if (user?.role === "device" && user.deviceId) {
        // A3: the device's own build, and only when THIS device made the request. A parent's request
        // resolves the same device through `requireFamily` and must not overwrite this.
        //
        // Written only when it changes (#528 review advisory 1): the agent polls every 15 minutes, and a
        // row write per poll is the load roadmap 5.8 is trying to cut. ADR-0060 (#1683): the same single
        // statement keeps the previous build and adds one history row when, and only when, it changed
        // (lib/deviceBuildHistory.ts); the comparison is null-safe so a first report is a change.
        const change = await recordDeviceBuild(prisma, user.deviceId, client);
        if (change) {
          // ADR-0060 decision 3: one info line per change, parsed fields only, never the raw header (A3).
          req.log.info(
            { deviceId: user.deviceId, app: client.app, flavour: client.flavour, fromBuild: change.fromBuild, toBuild: change.toBuild },
            "client_build_changed",
          );
        }
      } else if (user?.role === "parent" && user.sub) {
        // A parent's build belongs to that parent's install, on the push-token rows it owns.
        await prisma.parentPushToken.updateMany({
          where: { parentId: user.sub, OR: changes(PUSH_TOKEN_BUILD_FIELDS, client) },
          data: { clientApp: client.app, clientVersion: client.version, clientBuild: client.build, clientFlavour: client.flavour },
        });
      }
    } catch (err) {
      // A bookkeeping write must never turn a served request into a 500. The 426 decision never reads it.
      req.log.warn({ err }, "client build update failed");
    }
  });
}
