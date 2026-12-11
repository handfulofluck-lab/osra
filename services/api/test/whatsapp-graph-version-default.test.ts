import { afterEach, describe, expect, it, vi } from "vitest";
import {
  AwsWhatsAppOtpSender,
  DEFAULT_WHATSAPP_META_API_VERSION,
} from "../src/lib/otp/index.js";

/**
 * #1689: Meta retired Graph API v20.0, so a deployment that does not set `WHATSAPP_META_API_VERSION`
 * must not fall back to it. Mutant: restoring the "v20.0" default fails both rows.
 */
describe("WhatsApp sender default Graph API version (#1689)", () => {
  afterEach(() => vi.restoreAllMocks());

  async function versionSent(metaApiVersion?: string) {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const versions: Array<string | undefined> = [];
    const sender = new AwsWhatsAppOtpSender(
      async (input) => {
        versions.push(input.metaApiVersion);
        return { messageId: "wamid.test" };
      },
      { originationPhoneNumberId: "phone-number-id-test", metaApiVersion },
    );
    const res = await sender.sendOtp({ to: "+971501234567", code: "482917", purpose: "login" });
    expect(res.status).toBe("accepted");
    return versions[0];
  }

  it("is v25.0, not the retired v20.0", () => {
    expect(DEFAULT_WHATSAPP_META_API_VERSION).toBe("v25.0");
  });

  it("sends v25.0 when no version is configured or the configured one is malformed", async () => {
    expect(await versionSent()).toBe("v25.0");
    expect(await versionSent("latest")).toBe("v25.0");
  });

  it("still honours an explicitly configured version", async () => {
    expect(await versionSent("v26.0")).toBe("v26.0");
  });
});
