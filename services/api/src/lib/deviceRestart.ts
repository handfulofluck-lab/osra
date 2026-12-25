import { CapabilitiesSchema } from "./capabilities.js";

export interface RestartDevice {
  platform: string;
  pairedAt: Date | null;
  lastSeen: Date | null;
  capabilities: unknown;
  capabilitiesReportedAt: Date | null;
}

/**
 * Whether a device that was already paired has not come back since protection started again. The server switched
 * protection on, but only the device can say that it follows: OSRA may have been removed from it in the meantime.
 *
 * The first accepted read ends it. After a final end an iPhone also has to allow Screen Time again, so an iPhone stays
 * here until it reports that permission after the new start.
 */
export function awaitingRestart(device: RestartDevice, restartedAt: Date | null | undefined): boolean {
  if (!restartedAt || !device.pairedAt || device.pairedAt >= restartedAt) return false;
  if (!device.lastSeen || device.lastSeen < restartedAt) return true;
  if (device.platform !== "ios") return false;
  if (!device.capabilitiesReportedAt || device.capabilitiesReportedAt < restartedAt) return true;
  const report = CapabilitiesSchema.safeParse(device.capabilities);
  return !report.success || report.data.grants.family_controls !== "granted";
}
