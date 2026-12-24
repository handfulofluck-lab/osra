import { afterEach, expect, it, vi } from "vitest";
import "./helpers.js";
import { playFromEnv } from "../src/routes/billing.js";
import { statusReaderFromEnv } from "../src/routes/billingApple.js";

/** #637: with the exit set, the API turns to it even if a sign-in of its own was left behind. */
const EXIT = "http://exit.osra-production.internal:3128";
afterEach(() => { vi.unstubAllEnvs(); vi.unstubAllGlobals(); });

it("behind the closed exit both stores are asked there, and nowhere else", async () => {
  const fetchImpl = vi.fn(async () => Response.json({ unavailable: "verify_status_503" }));
  vi.stubGlobal("fetch", fetchImpl);
  for (const [name, value] of Object.entries({
    OSRA_PUSH_SENDER_URL: EXIT, PLAY_PACKAGE_NAME: "com.osratech.parent", PLAY_WIF_PROVIDER: "projects/1/locations/global/workloadIdentityPools/p/providers/aws",
    PLAY_SERVICE_ACCOUNT_EMAIL: "a@b.iam.gserviceaccount.com", APPLE_IAP_BUNDLE_ID: "com.osratech.parent", APPLE_IAP_APP_ID: "1234567890",
  })) vi.stubEnv(name, value);
  await expect((await playFromEnv(() => {}))!.verifySubscription("token")).rejects.toMatchObject({ reason: "verify_status_503" });
  await expect(statusReaderFromEnv()!("100")).rejects.toMatchObject({ name: "AppStoreUnavailable" });
  expect(fetchImpl.mock.calls.map(([target]: unknown[]) => target)).toEqual([`${EXIT}/store`, `${EXIT}/store`]);
});

it("without App Store settings there is no reader, exit or not", () => {
  vi.stubEnv("OSRA_PUSH_SENDER_URL", EXIT);
  vi.stubEnv("APPLE_IAP_BUNDLE_ID", "");
  expect(statusReaderFromEnv()).toBeNull();
});
