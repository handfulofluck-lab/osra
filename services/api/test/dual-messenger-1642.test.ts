import { describe, expect, it } from "vitest";
import {
  parseSocialWindowMetadata,
  socialAlertThrottleKey,
  socialContactKey,
} from "../src/lib/socialAlertWindow.js";

describe("#1642 Dual Messenger / second app copy social alert isolation", () => {
  const env = { VAULT_KEY: Buffer.alloc(32, 7).toString("base64") } as NodeJS.ProcessEnv;

  it("produces distinct contact and throttle keys for primary vs secondCopy on the same contact", () => {
    const primaryContact = socialContactKey("child-1", "Mum", env, false, false);
    const secondCopyContact = socialContactKey("child-1", "Mum", env, false, true);
    expect(secondCopyContact).not.toBe(primaryContact);

    const primaryThrottle = socialAlertThrottleKey("child-1", "whatsapp", "Mum", env, false, false);
    const secondCopyThrottle = socialAlertThrottleKey("child-1", "whatsapp", "Mum", env, false, true);
    expect(secondCopyThrottle).not.toBe(primaryThrottle);

    // Uncertain + secondCopy stays distinct from uncertain primary too.
    const uncertainPrimary = socialContactKey("child-1", "Mum", env, true, false);
    const uncertainSecondCopy = socialContactKey("child-1", "Mum", env, true, true);
    expect(uncertainSecondCopy).not.toBe(uncertainPrimary);
    expect(uncertainSecondCopy).not.toBe(secondCopyContact);
  });

  it("preserves secondCopy flag in parseSocialWindowMetadata only when true", () => {
    const base = {
      app: "whatsapp",
      contact: "Mum",
      contactKey: "abc123",
      concernTypes: ["cyberbullying"],
      flaggedCount: 1,
      latestAt: "2026-12-11T14:00:00.000Z",
      windowStartedAt: "2026-12-11T14:00:00.000Z",
      windowEndsAt: "2026-12-11T14:10:00.000Z",
      pushedCount: 1,
      pushedSeverity: "warning",
      summaryPending: false,
      summaryPushed: false,
    };
    const cloneMeta = parseSocialWindowMetadata({ ...base, secondCopy: true });
    expect(cloneMeta?.secondCopy).toBe(true);

    const primaryMeta = parseSocialWindowMetadata(base);
    expect(primaryMeta?.secondCopy).toBeUndefined();
  });
});
