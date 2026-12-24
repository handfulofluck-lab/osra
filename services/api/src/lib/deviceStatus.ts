import { isSilent, silentAfterMinutes, silentMinutesForPlatform } from "../jobs/deviceSilence.js";

export interface DeviceStatusView {
  status?: string | null;
  lastSeen?: Date | string | null;
  platform?: string | null;
  protectionRemovedAt?: Date | string | null;
}

/**
 * Issue #1409: single server-side status projection shared by every parent-facing device read
 * (`GET /v1/family/me`, `GET /v1/devices`, `GET /v1/devices/:id`).
 *
 * The parent app deliberately trusts `Device.status` rather than running its own clock heuristic
 * (#601), so a row left `online` in Postgres (for instance between silence-job ticks, when
 * `JOBS_ENABLED=0`, or after a PIN-authorised protection removal) must project as `offline` as soon
 * as its platform silence window elapses or `protectionRemovedAt` is recorded.
 */
export function effectiveDeviceStatus(
  device: DeviceStatusView,
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): string {
  const raw = device.status ?? "offline";
  if (raw !== "online") return raw;
  if (device.protectionRemovedAt != null) return "offline";
  if (!device.lastSeen) return raw;
  const seen = device.lastSeen instanceof Date ? device.lastSeen : new Date(device.lastSeen);
  if (Number.isNaN(seen.getTime())) return raw;
  const windowMinutes = silentMinutesForPlatform(device.platform, silentAfterMinutes(env), env);
  return isSilent(raw, seen, now, windowMinutes) ? "offline" : raw;
}
