import { createServer, type IncomingMessage, type Server } from "node:http";
import { pathToFileURL } from "node:url";
import { ApnsProvider, loadApnsConfigFromEnv } from "../lib/push/apns.js";
import { FcmProvider, loadServiceAccountFromEnv } from "../lib/push/fcm.js";
import { knownMessage } from "../lib/push/messages.js";
import type { PushProvider } from "../lib/push/types.js";
import { createStoreDesk, storesFromEnv, type StoreAnswer, type StoreLogEntry } from "./stores.js";

/**
 * The only part of production that reaches the internet (ADR-0077 D1, #637). The API's own tasks have no route out and
 * hold no push key. They ask this process, which runs as a service of its own, to send one push.
 *
 *   * `POST /push` with a platform, a device token and a message. The message must equal one that OSRA builds
 *     (lib/push/messages.ts). There is no address, project, header or text for the caller to choose.
 *   * `POST /store` with one of four fixed questions about a purchase (stores.ts, #815).
 *   * The Firebase project, the Apple app and both keys come from this service's own task definition.
 *   * A log line holds the provider, the decision, a fixed reason and the time. Nothing from the caller is logged.
 */

export interface SenderLogEntry {
  event: "push";
  provider: "google" | "apple" | "unknown";
  decision: "sent" | "refused" | "failed";
  reason?: "not_http" | "not_push" | "malformed" | "token" | "message" | "not_configured" | "too_many" | "dead_token" | "provider";
}

export interface SenderOptions {
  providers: readonly PushProvider[];
  log?: (entry: SenderLogEntry) => void;
  /** Absent, every store question is refused like any other unknown path. */
  stores?: (body: Record<string, unknown> | null) => Promise<StoreAnswer>;
  /** Protects this process's memory. It is not a usage limit: a refused push is reported to the API as failed. */
  maxInFlight?: number;
}

const MAX_BODY_BYTES = 8_192;
const TARGETS = {
  android: { name: "google", token: /^[A-Za-z0-9_:.-]{1,4096}$/ },
  ios: { name: "apple", token: /^[0-9a-f]{64,200}$/i },
} as const;

async function readJson(req: IncomingMessage): Promise<Record<string, unknown> | null> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req) {
    size += (chunk as Buffer).length;
    if (size > MAX_BODY_BYTES) return null;
    chunks.push(chunk as Buffer);
  }
  try {
    const body: unknown = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    return typeof body === "object" && body !== null ? (body as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

export function createSender(options: SenderOptions): Server {
  const providers = new Map(options.providers.map((p) => [p.platform, p]));
  const log = options.log ?? ((entry) => console.log(JSON.stringify({ time: new Date().toISOString(), ...entry })));
  const maxInFlight = options.maxInFlight ?? 500;
  let inFlight = 0;

  const server = createServer((req, res) => {
    const answer = (status: number, body?: unknown) => {
      if (res.headersSent || res.destroyed) return;
      res.writeHead(status, { "content-type": "application/json" }).end(body === undefined ? "" : JSON.stringify(body));
    };
    const refuse = (status: number, reason: SenderLogEntry["reason"], provider: SenderLogEntry["provider"] = "unknown") => {
      log({ event: "push", provider, decision: "refused", reason });
      if (!req.complete) res.setHeader("connection", "close"); // the rest of the body is not read
      answer(status);
    };
    // The container's health check. It says that the process answers, not that a provider does.
    if (req.method === "GET" && req.url === "/health") return answer(200);
    if (options.stores && req.method === "POST" && req.url === "/store") {
      const stores = options.stores;
      readJson(req)
        .then(stores)
        .then(({ status, body }) => {
          if (!req.complete) res.setHeader("connection", "close");
          answer(status, body);
        })
        .catch(() => refuse(400, "malformed"));
      return;
    }
    if (req.method !== "POST" || req.url !== "/push") return refuse(404, "not_push");
    if (inFlight >= maxInFlight) return refuse(503, "too_many");

    const handle = async () => {
      const body = await readJson(req);
      const platform = body?.platform;
      if (!body || (platform !== "android" && platform !== "ios")) return refuse(400, "malformed");
      const { name, token: shape } = TARGETS[platform];
      if (typeof body.token !== "string" || !shape.test(body.token)) return refuse(400, "token", name);
      const message = knownMessage(platform, body.message);
      if (!message) return refuse(400, "message", name);
      const provider = providers.get(platform);
      if (!provider) return refuse(503, "not_configured", name);
      const result = await provider.send(body.token, message);
      if (result.ok) log({ event: "push", provider: name, decision: "sent" });
      else log({ event: "push", provider: name, decision: "failed", reason: result.invalidToken ? "dead_token" : "provider" });
      answer(200, result);
    };
    inFlight += 1;
    handle()
      .catch(() => refuse(400, "malformed")) // the caller hung up while sending
      .finally(() => {
        inFlight -= 1;
      });
  });
  // Node answers these by itself and calls no handler, so without this a stranger's attempt would leave no trace.
  server.on("clientError", (err: NodeJS.ErrnoException, socket) => {
    if (err.code !== "ECONNRESET") log({ event: "push", provider: "unknown", decision: "refused", reason: "not_http" });
    if (socket.writable) socket.end("HTTP/1.1 400 Bad Request\r\nconnection: close\r\n\r\n");
    else socket.destroy();
  });
  server.on("connect", (_req, socket) => {
    log({ event: "push", provider: "unknown", decision: "refused", reason: "not_push" });
    socket.end("HTTP/1.1 405 Method Not Allowed\r\nconnection: close\r\n\r\n");
  });
  server.requestTimeout = 5_000; // for receiving a request; sending the push may take longer
  server.headersTimeout = 5_000;
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const google = loadServiceAccountFromEnv();
  if (!google) throw new Error("FCM_SERVICE_ACCOUNT_JSON is missing");
  const apple = loadApnsConfigFromEnv();
  const stores = storesFromEnv();
  const storeLog = (entry: StoreLogEntry) => console.log(JSON.stringify({ time: new Date().toISOString(), ...entry }));
  const server = createSender({
    providers: [new FcmProvider(google), ...(apple ? [new ApnsProvider(apple)] : [])],
    stores: createStoreDesk({ ...stores, log: storeLog }),
  });
  server.listen(3128, "0.0.0.0", () => console.log(JSON.stringify({ event: "sender_started", apple: apple !== null, play_store: !!stores.play, app_store: !!stores.apple })));
  process.on("SIGTERM", () => {
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 20_000).unref();
  });
}
