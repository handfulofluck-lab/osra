import { authenticateInternalRequest, HEADER_DEVICE_ID, HEADER_SIGNATURE } from "./internalAuth.js";

export const UPDATE_CHANNEL_HEADER = "X-OSRA-Update-Channel";

export function stagingUpdateChannelEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.OSRA_DEPLOYMENT_SCOPE === "staging" && env.AWS_REGION !== "eu-central-1";
}

export async function hasUpdateChannelProof(
  deviceId: string,
  headers: Record<string, string | string[] | undefined>,
): Promise<boolean> {
  if (!headers[HEADER_SIGNATURE]) return false;
  // GET has no body. Bind the MAC to this operation and the device already authenticated by JWT.
  const proof = await authenticateInternalRequest(
    `commands-update-channel:${deviceId}`,
    headers[HEADER_SIGNATURE],
    { ...headers, [HEADER_DEVICE_ID]: deviceId },
  );
  return proof.valid && proof.version === 2 && proof.device?.id === deviceId;
}
