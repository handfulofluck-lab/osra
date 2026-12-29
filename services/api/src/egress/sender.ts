import { createServer, type IncomingMessage, type Server } from "node:http";
import { pathToFileURL } from "node:url";
import { ApnsProvider, loadApnsConfigFromEnv } from "../lib/push/apns.js";
import { FcmProvider, loadServiceAccountFromEnv } from "../lib/push/fcm.js";
import { fromHttp } from "@aws-sdk/credential-provider-http";
import { PurchaseRejected, createPlayClient, type PlayClient } from "../lib/billing/google.js";
import { createFederatedTokenProvider } from "../lib/billing/googleFederation.js";
import { PRODUCT_ID, PURCHASE_TOKEN, type RemoteAnswer } from "../lib/billing/remote.js";
import { knownMessage } from "../lib/push/messages.js";
import type { PushProvider } from "../lib/push/types.js";

/**
 * The only part of production that reaches the internet (ADR-0077 D1, #637). The API's own tasks have no route out and
 * hold no push key. They ask this process, which runs as a service of its own, for one of a few named operations.
 *
 *   * `POST /push` with a platform, a device token and a message. The message must equal one that OSRA builds
 *     (lib/push/messages.ts). There is no address, project, header or text for the caller to choose.
 *   * `POST /play/verify`, `/play/acknowledge` and `/google/keys`, for store payments (#685): is this purchase of our
 *     app real, tell Play it was delivered, and Google's public keys. The Google access token never leaves here.
 *   * The Firebase project, the Apple app, the Play package and both keys come from this service's own task definition.
 *   * A log line holds the provider, the decision, a fixed reason and the time. Nothing from the caller is logged.
 */

export interface SenderLogEntry {
  event: "push" | "billing";
  provider: "google" | "apple" | "unknown";
  decision: "sent" | "refused" | "failed";
  reason?: "not_http" | "not_push" | "malformed" | "token" | "message" | "not_configured" | "too_many" | "dead_token" | "rejected" | "provider";
}

export interface SenderOptions {
  /** Absent while Play payments are off. */
  play?: PlayClient;
  /** Fetches Google's public signing keys. Tests replace it. */
  googleKeys?: () => Promise<Response>;
  providers: readonly PushProvider[];
  log?: (entry: SenderLogEntry) => void;
  /** Protects this process's memory. It is not a usage limit: a refused push is reported to the API as failed. */
  maxInFlight?: number;
}

const MAX_BODY_BYTES = 8_192;
const TARGETS = {
  android: { name: "google", token: /^[A-Za-z0-9_:.-]{1,4096}$/ },
  ios: { name: "apple", token: /^[0-9a-f]{64,200}$/i },
} as const;

const PROVIDER_TIMEOUT_MS = 10_000;
const withTimeout = (url: string, init: RequestInit = {}) => fetch(url, { ...init, signal: AbortSignal.timeout(PROVIDER_TIMEOUT_MS) });

const operations = new Map<string, "push" | "verify" | "acknowledge" | "keys">([
  ["/push", "push"],
  ["/play/verify", "verify"],
  ["/play/acknowledge", "acknowledge"],
  ["/google/keys", "keys"],
]);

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
  const googleKeys = options.googleKeys ?? (() => withTimeout("https://www.googleapis.com/oauth2/v3/certs"));
  let inFlight = 0;

  const server = createServer((req, res) => {
    const answer = (status: number, body?: unknown) => {
      if (res.headersSent || res.destroyed) return;
      res.writeHead(status, { "content-type": "application/json" }).end(body === undefined ? "" : JSON.stringify(body));
    };
    const operation = req.method === "POST" ? operations.get(req.url ?? "") : undefined;
    const refuse = (status: number, reason: SenderLogEntry["reason"], provider: SenderLogEntry["provider"] = "unknown") => {
      log({ event: operation && operation !== "push" ? "billing" : "push", provider, decision: "refused", reason });
      if (!req.complete) res.setHeader("connection", "close"); // the rest of the body is not read
      answer(status);
    };
    // The container's health check. It says that the process answers, not that a provider does.
    if (req.method === "GET" && req.url === "/health") return answer(200);
    if (!operation) return refuse(404, "not_push");
    // Payments may take at most half of the places, so slow answers about purchases never hold up an SOS.
    if (inFlight >= (operation === "push" ? maxInFlight : maxInFlight / 2)) return refuse(503, "too_many");

    const push = async (body: Record<string, unknown>) => {
      const platform = body.platform;
      if (platform !== "android" && platform !== "ios") return refuse(400, "malformed");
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
    /** Google not knowing a purchase is an answer. Any other failure rings, and so does every failed confirmation. */
    const billing = async <T>(call: () => Promise<T>) => {
      const result: RemoteAnswer<T> = await call().then(
        (value) => ({ ok: true as const, value }),
        (err: unknown) => ({ ok: false as const, rejected: err instanceof PurchaseRejected, reason: (err as { reason?: string }).reason ?? "error" }),
      );
      const outcome = result.ok
        ? { decision: "sent" as const }
        : { decision: "failed" as const, reason: result.rejected && operation === "verify" ? ("rejected" as const) : ("provider" as const) };
      log({ event: "billing", provider: "google", ...outcome });
      answer(200, result);
    };
    const run = async () => {
      const body = await readJson(req);
      if (!body) return refuse(400, "malformed");
      if (operation === "push") return push(body);
      const play = options.play;
      if (!play) return refuse(503, "not_configured", "google");
      if (operation === "keys") {
        return billing(async () => {
          const res = await googleKeys();
          if (!res.ok) throw new Error("status");
          return res.json() as Promise<unknown>;
        });
      }
      const { purchaseToken, productId } = body;
      if (typeof purchaseToken !== "string" || !PURCHASE_TOKEN.test(purchaseToken)) return refuse(400, "token", "google");
      if (operation === "verify") return billing(() => play.verifySubscription(purchaseToken));
      if (typeof productId !== "string" || !PRODUCT_ID.test(productId)) return refuse(400, "malformed", "google");
      return billing(async () => {
        await play.acknowledgeSubscription(purchaseToken, productId);
        return null;
      });
    };
    inFlight += 1;
    run()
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

/** The three settings together, or none. Google recognises this service's own AWS role, so there is no Google key. */
function playFromEnv(env: NodeJS.ProcessEnv = process.env): PlayClient | undefined {
  const { PLAY_PACKAGE_NAME: packageName, PLAY_WIF_PROVIDER: provider, PLAY_SERVICE_ACCOUNT_EMAIL: serviceAccountEmail } = env;
  if (!packageName && !provider && !serviceAccountEmail) return undefined;
  if (!packageName || !provider || !serviceAccountEmail) throw new Error("PLAY_* settings are incomplete");
  const getAccessToken = createFederatedTokenProvider({ provider, serviceAccountEmail, credentials: fromHttp(), transport: withTimeout });
  return createPlayClient({ packageName, getAccessToken, transport: withTimeout });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const google = loadServiceAccountFromEnv();
  if (!google) throw new Error("FCM_SERVICE_ACCOUNT_JSON is missing");
  const apple = loadApnsConfigFromEnv();
  const play = playFromEnv();
  const server = createSender({ play, providers: [new FcmProvider(google), ...(apple ? [new ApnsProvider(apple)] : [])] });
  server.listen(3128, "0.0.0.0", () => console.log(JSON.stringify({ event: "sender_started", apple: apple !== null, play: play !== undefined })));
  process.on("SIGTERM", () => {
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 20_000).unref();
  });
}
