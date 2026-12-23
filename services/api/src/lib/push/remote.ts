import { withBackoff } from "./retry.js";
import type { FetchLike, PushMessage, PushPlatform, PushProvider, PushResult } from "./types.js";

/** Must be longer than the sender's own attempts, or a push that was sent would be reported as failed. */
const TIMEOUT_MS = 30_000;

/**
 * Production's API holds no push key and has no route to Google or Apple. It hands each push to the push sender
 * (src/egress/sender.ts), which accepts OSRA's own messages only.
 */
export class RemotePushProvider implements PushProvider {
  constructor(
    readonly platform: PushPlatform,
    private readonly senderUrl: string,
    readonly canWakeDevices?: boolean,
    private readonly fetchImpl: FetchLike = fetch,
  ) {}

  async send(token: string, message: PushMessage): Promise<PushResult> {
    const body = JSON.stringify({ platform: this.platform, token, message });
    try {
      // The name has one address per running sender, so a new attempt can reach the other one.
      const res = await withBackoff(() =>
        this.fetchImpl(`${this.senderUrl}/push`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body,
          signal: AbortSignal.timeout(TIMEOUT_MS),
        }),
      );
      if (res.ok) return (await res.json()) as PushResult;
      return { ok: false, invalidToken: false, reason: `push sender: HTTP ${res.status}` };
    } catch (err) {
      return { ok: false, invalidToken: false, reason: `push sender: ${(err as Error).message}` };
    }
  }
}

/** Empty unless `OSRA_PUSH_SENDER_URL` is set, as in production behind the closed exit. */
export function remoteProviders(env: NodeJS.ProcessEnv = process.env): PushProvider[] {
  const url = env.OSRA_PUSH_SENDER_URL;
  if (!url) return [];
  return [
    new RemotePushProvider("android", url),
    ...(env.APNS_DEVICE_BUNDLE_ID ? [new RemotePushProvider("ios", url, true)] : []),
  ];
}
