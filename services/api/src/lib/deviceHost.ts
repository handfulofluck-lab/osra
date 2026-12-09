import type { FastifyInstance } from "fastify";

/**
 * The device hostname header (#1398).
 *
 * When Terraform serves routine child-device check-ins on a second hostname without WAF
 * (`infra/terraform/env/device_host.tf`), it sets `DEVICE_API_HOST`, and every response says so in
 * `X-OSRA-Device-Host`. Phones then send their routine check-ins there, and fall back to the main
 * hostname when it fails. Apps accept only `devices.<the host they already talk to>`, so this header
 * cannot steer a phone to someone else's server.
 */
export const DEVICE_HOST_HEADER = "X-OSRA-Device-Host";

const HOSTNAME = /^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;

export function deviceHostFromEnv(env: NodeJS.ProcessEnv = process.env): string | null {
  const raw = env.DEVICE_API_HOST?.trim().toLowerCase();
  if (!raw) return null;
  if (!HOSTNAME.test(raw) || !raw.startsWith("devices.")) {
    console.warn(`[device-host] DEVICE_API_HOST ignored: expected devices.<host>, got "${raw}"`);
    return null;
  }
  return raw;
}

export function registerDeviceHostHeader(app: FastifyInstance, host: string | null = deviceHostFromEnv()): void {
  if (!host) return;
  app.addHook("onSend", async (_req, reply, payload) => {
    reply.header(DEVICE_HOST_HEADER, host);
    return payload;
  });
}
