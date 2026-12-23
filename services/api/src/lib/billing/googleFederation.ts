/**
 * Google access without a stored Google key (issue #685): Workload Identity Federation from the API's AWS role.
 *
 * Three steps, all over HTTPS and all short-lived:
 *  1. sign an AWS `GetCallerIdentity` request with the task role and do **not** send it;
 *  2. give the signed request to Google, which sends it to AWS itself, learns which role signed it, and
 *     answers a federated token if that role is allowed;
 *  3. use that token to act as the one service account that Play Console trusts.
 *
 * The AWS secret never leaves this process: only a signature does, bound to our one Google provider by the
 * signed `x-goog-cloud-target-resource` header.
 */
import { createHash, createHmac, type Hash, type Hmac } from "node:crypto";
import { SignatureV4 } from "@smithy/signature-v4";
import { ANDROID_PUBLISHER_SCOPE, PlayUnavailable, defaultTransport, type BillingTransport } from "./google.js";

export interface AwsCredentials {
  accessKeyId: string;
  secretAccessKey: string;
  sessionToken?: string;
}

export interface FederationOptions {
  /** `projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>`. */
  provider: string;
  serviceAccountEmail: string;
  credentials: () => Promise<AwsCredentials>;
  transport?: BillingTransport;
  now?: () => number;
}

const PROVIDER = /^projects\/\d+\/locations\/global\/workloadIdentityPools\/[a-z0-9-]+\/providers\/[a-z0-9-]+$/;
const SERVICE_ACCOUNT = /^[a-z0-9-]+@[a-z0-9-]+\.iam\.gserviceaccount\.com$/;
const AWS_STS = "sts.amazonaws.com";
/** A token is never sent in the last minute of its life. */
const MIN_LIFE_MS = 60_000;
const GOOGLE_STS = "https://sts.googleapis.com/v1/token";

/** SHA-256 and its HMAC from Node, in the shape the AWS signer asks for. */
class Sha256 {
  private readonly hash: Hash | Hmac;
  constructor(secret?: string | ArrayBuffer | ArrayBufferView) {
    if (secret === undefined) this.hash = createHash("sha256");
    else this.hash = createHmac("sha256", bytes(secret));
  }
  update(data: string | ArrayBuffer | ArrayBufferView): void {
    this.hash.update(bytes(data));
  }
  async digest(): Promise<Uint8Array> {
    return this.hash.digest();
  }
}

function bytes(data: string | ArrayBuffer | ArrayBufferView): Buffer {
  if (typeof data === "string") return Buffer.from(data, "utf8");
  return ArrayBuffer.isView(data) ? Buffer.from(data.buffer, data.byteOffset, data.byteLength) : Buffer.from(data);
}

const isToken = (value: unknown): value is string => typeof value === "string" && value.trim() !== "";

/** The signed AWS request in the shape Google's token exchange reads. */
async function subjectToken(audience: string, credentials: AwsCredentials, signingDate: Date): Promise<string> {
  const signer = new SignatureV4({ service: "sts", region: "us-east-1", credentials, sha256: Sha256, applyChecksum: false });
  const signed = await signer.sign(
    {
      method: "POST",
      protocol: "https:",
      hostname: AWS_STS,
      path: "/",
      query: { Action: "GetCallerIdentity", Version: "2011-06-15" },
      headers: { host: AWS_STS, "x-goog-cloud-target-resource": audience },
    },
    { signingDate },
  );
  return encodeURIComponent(
    JSON.stringify({
      url: `https://${AWS_STS}/?Action=GetCallerIdentity&Version=2011-06-15`,
      method: "POST",
      headers: Object.entries(signed.headers).map(([key, value]) => ({ key, value })),
    }),
  );
}

/** A provider of Play Developer API tokens. A wrong setting fails here, at build time, not per purchase. */
export function createFederatedTokenProvider(options: FederationOptions): () => Promise<string> {
  if (!PROVIDER.test(options.provider)) throw new Error("PLAY_WIF_PROVIDER is not a workload identity provider name");
  if (!SERVICE_ACCOUNT.test(options.serviceAccountEmail)) throw new Error("PLAY_SERVICE_ACCOUNT_EMAIL is not a service account");
  const transport = options.transport ?? defaultTransport;
  const now = options.now ?? (() => Date.now());
  const audience = `//iam.googleapis.com/${options.provider}`;
  let cached: { token: string; expiresAtMs: number } | null = null;
  let inflight: Promise<string> | null = null;

  /** `step` and the status are all a failure says: Google's answer can echo parts of what we sent. */
  async function post(step: string, url: string, body: unknown, bearer?: string): Promise<Record<string, unknown>> {
    let res: Response;
    try {
      res = await transport(url, {
        method: "POST",
        headers: { "content-type": "application/json", ...(bearer ? { authorization: `Bearer ${bearer}` } : {}) },
        body: JSON.stringify(body),
      });
    } catch {
      throw new PlayUnavailable(`${step}_transport`);
    }
    if (!res.ok) throw new PlayUnavailable(`${step}_status_${res.status}`);
    return ((await res.json().catch(() => null)) ?? {}) as Record<string, unknown>;
  }

  async function exchange(): Promise<string> {
    let credentials: AwsCredentials;
    try {
      credentials = await options.credentials();
    } catch {
      throw new PlayUnavailable("aws_credentials");
    }
    const federated = await post("federation", GOOGLE_STS, {
      audience,
      grantType: "urn:ietf:params:oauth:grant-type:token-exchange",
      requestedTokenType: "urn:ietf:params:oauth:token-type:access_token",
      scope: "https://www.googleapis.com/auth/iam",
      subjectTokenType: "urn:ietf:params:aws:token-type:aws4_request",
      subjectToken: await subjectToken(audience, credentials, new Date(now())),
    });
    if (!isToken(federated.access_token)) throw new PlayUnavailable("federation_no_token");

    const account = encodeURIComponent(options.serviceAccountEmail);
    const granted = await post(
      "impersonation",
      `https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/${account}:generateAccessToken`,
      { scope: [ANDROID_PUBLISHER_SCOPE] },
      federated.access_token,
    );
    const expiresAtMs = Date.parse(String(granted.expireTime));
    // The same rule for a fresh token as for a kept one; an unreadable time fails it too.
    if (!isToken(granted.accessToken) || !(expiresAtMs - MIN_LIFE_MS > now())) throw new PlayUnavailable("impersonation_no_token");
    cached = { token: granted.accessToken, expiresAtMs };
    return granted.accessToken;
  }

  return async () => {
    if (cached && cached.expiresAtMs - MIN_LIFE_MS > now()) return cached.token;
    inflight ??= exchange().finally(() => {
      inflight = null;
    });
    return inflight;
  };
}
