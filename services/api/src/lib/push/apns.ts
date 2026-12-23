import { createSign } from "node:crypto";
import type { ClientHttp2Session } from "node:http2";
import { openHttp2Session } from "../egress.js";
import type { PushMessage, PushProvider, PushResult } from "./types.js";
import { withBackoff } from "./retry.js";

/**
 * Apple Push Notification service over HTTP/2 with token-based (p8) authentication — no SDK.
 *
 * Env: `APNS_KEY_P8` (PEM, or its base64), `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` (the parent app),
 * `APNS_DEVICE_BUNDLE_ID` (the iOS child agent, the topic of device wakes),
 * `APNS_ENV` = "production" | "sandbox" (default sandbox outside production). The provider JWT is
 * ES256 and is reused for 50 minutes (Apple accepts up to 60). One HTTP/2 session is kept open and
 * re-dialled on error.
 *
 * Used when the parent app is a native iOS build registering directly with APNs. The Flutter parent
 * app registers through FCM on both platforms, so in the current product this provider is a
 * ready path rather than the default one; `notify.ts` routes by the token's `platform`.
 */

export interface ApnsConfig {
  keyP8: string;
  keyId: string;
  teamId: string;
  /** The parent app's bundle id: the topic of every alert push. */
  bundleId: string;
  /**
   * The iOS child agent's bundle id (`APNS_DEVICE_BUNDLE_ID`): the topic of the device wake (5.5 PR D).
   * A child phone's token belongs to that app, so a wake sent under the parent topic is refused with
   * `DeviceTokenNotForTopic`, which reads as a dead token and would clear it. Unset, wakes are not sent.
   */
  deviceBundleId?: string;
  host: string;
}

function b64url(input: Buffer | string): string {
  return Buffer.from(input).toString("base64").replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

/** DER ECDSA signature → raw r||s (64 bytes) as JOSE requires for ES256. */
function derToJose(der: Buffer): Buffer {
  let offset = 2; // 0x30 len
  if (der[1] & 0x80) offset += der[1] & 0x7f;
  const readInt = (): Buffer => {
    if (der[offset++] !== 0x02) throw new Error("bad DER");
    let len = der[offset++];
    if (len & 0x80) {
      const n = len & 0x7f;
      len = 0;
      for (let i = 0; i < n; i++) len = (len << 8) | der[offset++];
    }
    let v = der.subarray(offset, offset + len);
    offset += len;
    while (v.length > 32 && v[0] === 0) v = v.subarray(1);
    return Buffer.concat([Buffer.alloc(32 - v.length), v]);
  };
  const r = readInt();
  const s = readInt();
  return Buffer.concat([r, s]);
}

/** Build the ES256 provider token. Exported for tests. */
export function buildProviderToken(cfg: Pick<ApnsConfig, "keyP8" | "keyId" | "teamId">, nowSeconds: number): string {
  const header = b64url(JSON.stringify({ alg: "ES256", kid: cfg.keyId }));
  const claims = b64url(JSON.stringify({ iss: cfg.teamId, iat: nowSeconds }));
  const signer = createSign("SHA256");
  signer.update(`${header}.${claims}`);
  const der = signer.sign(cfg.keyP8);
  return `${header}.${claims}.${b64url(derToJose(der))}`;
}

export function loadApnsConfigFromEnv(env: NodeJS.ProcessEnv = process.env): ApnsConfig | null {
  const { APNS_KEY_P8, APNS_KEY_ID, APNS_TEAM_ID, APNS_BUNDLE_ID } = env;
  if (!APNS_KEY_P8 || !APNS_KEY_ID || !APNS_TEAM_ID || !APNS_BUNDLE_ID) return null;
  const keyP8 = APNS_KEY_P8.includes("BEGIN") ? APNS_KEY_P8 : Buffer.from(APNS_KEY_P8, "base64").toString("utf8");
  const production = (env.APNS_ENV ?? (env.NODE_ENV === "production" ? "production" : "sandbox")) === "production";
  return {
    keyP8,
    keyId: APNS_KEY_ID,
    teamId: APNS_TEAM_ID,
    bundleId: APNS_BUNDLE_ID,
    ...(env.APNS_DEVICE_BUNDLE_ID ? { deviceBundleId: env.APNS_DEVICE_BUNDLE_ID } : {}),
    host: production ? "https://api.push.apple.com" : "https://api.sandbox.push.apple.com",
  };
}

/** Transport seam so the HTTP/2 path can be replaced in tests. */
export type ApnsTransport = (
  host: string,
  path: string,
  headers: Record<string, string>,
  body: string,
) => Promise<{ status: number; body: string }>;

export function http2Transport(open: (host: string) => Promise<ClientHttp2Session> = openHttp2Session): ApnsTransport {
  let session: ClientHttp2Session | null = null;
  let opening: Promise<ClientHttp2Session> | null = null;
  const usable = (s: ClientHttp2Session | null): s is ClientHttp2Session => s !== null && !s.closed && !s.destroyed;
  const drop = (s: ClientHttp2Session) => {
    if (usable(s)) s.destroy();
    if (session === s) session = null;
  };
  const getSession = async (host: string): Promise<ClientHttp2Session> => {
    if (usable(session)) return session;
    // Pushes that arrive while the connection is being made share it.
    opening ??= open(host)
      .then((opened) => {
        opened.on("error", () => drop(opened));
        session = opened;
        return opened;
      })
      .finally(() => {
        opening = null;
      });
    return opening;
  };
  return async (host, path, headers, body) => {
    const current = await getSession(host);
    return new Promise((resolve, reject) => {
      const req = current.request({ ":method": "POST", ":path": path, ...headers });
      let status = 0;
      const chunks: Buffer[] = [];
      req.on("response", (h) => {
        status = Number(h[":status"] ?? 0);
      });
      req.on("data", (c: Buffer) => chunks.push(c));
      req.on("end", () => resolve({ status, body: Buffer.concat(chunks).toString("utf8") }));
      req.on("error", (err) => {
        drop(current);
        reject(err);
      });
      req.end(body);
    });
  };
}

export class ApnsProvider implements PushProvider {
  readonly platform = "ios" as const;
  private jwt: { value: string; issuedAt: number } | null = null;

  constructor(
    private readonly cfg: ApnsConfig,
    private readonly transport: ApnsTransport = http2Transport(),
    private readonly now: () => number = () => Date.now(),
    private readonly sleep?: (ms: number) => Promise<void>,
  ) {}

  private providerToken(): string {
    const nowMs = this.now();
    if (this.jwt && nowMs - this.jwt.issuedAt < 50 * 60_000) return this.jwt.value;
    this.jwt = { value: buildProviderToken(this.cfg, Math.floor(nowMs / 1000)), issuedAt: nowMs };
    return this.jwt.value;
  }

  static buildPayload(message: PushMessage) {
    // A data-only message (the device wake) has an empty `aps` on purpose: no alert to show, and the
    // app fetches the command itself over its authenticated channel (#319).
    if (message.dataOnly) {
      return { aps: { "content-available": 1 }, ...message.data };
    }
    return {
      aps: {
        // #410: a parent alert is built from localization keys, so no literal text reaches Apple.
        alert: message.locKeys
          ? { "title-loc-key": message.locKeys.titleKey, "loc-key": message.locKeys.bodyKey }
          : { title: message.title, body: message.body },
        sound:
          message.interruptionLevel === "critical"
            ? { critical: 1, name: "default", volume: 1.0 }
            : message.interruptionLevel === "passive"
              ? undefined
              : message.sound ?? (message.priority === "high" ? "default" : undefined),
        ...(message.threadId ? { "thread-id": message.threadId } : {}),
        "mutable-content": 1,
        // #1512 and #750: carry the interruption level for quiet, critical and ring alerts.
        ...(message.interruptionLevel ? { "interruption-level": message.interruptionLevel } : {}),
        // #760 redesign: the ring alert also wakes the app in the background/locked state so the
        // full AlarmKit ring can start as soon as possible, without waiting for the user to open it.
        ...(message.deviceTarget === true ? { "content-available": 1 } : {}),
      },
      ...message.data,
    };
  }

  /** A child iPhone's wake needs the child agent's topic; without it no wake is sent (5.5 PR D). */
  get canWakeDevices(): boolean {
    return Boolean(this.cfg.deviceBundleId);
  }

  async send(token: string, message: PushMessage): Promise<PushResult> {
    // A data-only message is the child device's wake (`content-available`, no alert); a
    // `deviceTarget` message is its alert-shaped sibling, the iOS ring (#750). Both go to the child
    // agent's topic, never the parent app's, and neither is sent without APNS_DEVICE_BUNDLE_ID —
    // under the parent topic Apple would answer DeviceTokenNotForTopic and the token would be
    // cleared. Apple also requires a background push to say so and to go at priority 5; marked
    // `alert` at 10 with nothing to show, it can be throttled or dropped (5.5 PR D).
    const toDevice = message.dataOnly || message.deviceTarget === true;
    if (toDevice && !this.cfg.deviceBundleId) {
      return {
        ok: false,
        invalidToken: false,
        reason: `APNS_DEVICE_BUNDLE_ID unset: device ${message.dataOnly ? "wake" : "ring"} not sent`,
      };
    }
    const collapse = message.apnsCollapseId ?? message.threadId;
    const headers = {
      authorization: `bearer ${this.providerToken()}`,
      "apns-topic": toDevice ? (this.cfg.deviceBundleId as string) : this.cfg.bundleId,
      "apns-push-type": message.dataOnly ? "background" : "alert",
      "apns-priority": message.dataOnly ? "5" : message.priority === "high" ? "10" : "5",
      ...(collapse ? { "apns-collapse-id": collapse.slice(0, 64) } : {}),
    };
    // #842: one bounded, capped backoff for the connection-level failures (#843 retried once); the
    // transport still disposes a dead HTTP/2 session on error, so the retry dials a fresh one.
    let res: { status: number; body: string };
    try {
      res = await withBackoff(
        () => this.transport(this.cfg.host, `/3/device/${token}`, headers, JSON.stringify(ApnsProvider.buildPayload(message))),
        this.sleep ? { sleep: this.sleep } : {},
      );
    } catch (err) {
      return { ok: false, invalidToken: false, reason: (err as Error).message };
    }
    if (res.status === 200) return { ok: true };
    let reason = "";
    try {
      reason = (JSON.parse(res.body) as { reason?: string }).reason ?? "";
    } catch {
      /* empty body */
    }
    const dead = res.status === 410 || reason === "BadDeviceToken" || reason === "Unregistered" || reason === "DeviceTokenNotForTopic";
    return { ok: false, invalidToken: dead, reason: `HTTP ${res.status} ${reason}`.trim() };
  }
}
