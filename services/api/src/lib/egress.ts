import { request } from "node:http";
import { connect as http2Connect, type ClientHttp2Session } from "node:http2";
import type { Socket } from "node:net";
import { connect as tlsConnect, type ConnectionOptions } from "node:tls";
import { EnvHttpProxyAgent, setGlobalDispatcher } from "undici";

/**
 * Production's API has no route to the internet. `OSRA_EXIT_URL` names the exit service (src/egress/exit.ts) and
 * every call to a provider goes through it. Unset, as everywhere else, calls go out directly.
 */
export function exitUrl(env: NodeJS.ProcessEnv = process.env): string | null {
  return env.OSRA_EXIT_URL || null;
}

/** Sends every `fetch` in this process through the exit, except the AI service, which is inside the network. */
export function routeFetchThroughExit(env: NodeJS.ProcessEnv = process.env, tls: ConnectionOptions = {}): void {
  const url = exitUrl(env);
  if (!url) return;
  const inside = env.AI_ENGINE_URL ? new URL(env.AI_ENGINE_URL).hostname : "";
  setGlobalDispatcher(new EnvHttpProxyAgent({ httpProxy: url, httpsProxy: url, noProxy: inside, requestTls: tls }));
}

const SETUP_TIMEOUT_MS = 10_000;

function openTunnel(exit: string, host: string): Promise<Socket> {
  return new Promise((resolve, reject) => {
    const { hostname, port } = new URL(exit);
    const req = request({ host: hostname, port, method: "CONNECT", path: `${host}:443`, timeout: SETUP_TIMEOUT_MS });
    req.on("connect", (res, socket) => {
      if (res.statusCode === 200) return resolve(socket);
      socket.destroy();
      reject(new Error(`exit refused the tunnel: HTTP ${res.statusCode}`));
    });
    req.on("timeout", () => req.destroy(new Error("exit did not answer")));
    req.on("error", reject);
    req.end();
  });
}

/** An HTTP/2 session (APNs), which `fetch` cannot carry. */
export async function openHttp2Session(
  origin: string, exit: string | null = exitUrl(), tls: ConnectionOptions = {},
): Promise<ClientHttp2Session> {
  if (!exit) return http2Connect(origin, tls);
  const { hostname } = new URL(origin);
  const socket = await openTunnel(exit, hostname);
  return new Promise((resolve, reject) => {
    const secure = tlsConnect({ ...tls, socket, servername: hostname, ALPNProtocols: ["h2"] });
    secure.setTimeout(SETUP_TIMEOUT_MS, () => secure.destroy(new Error("TLS through the exit timed out")));
    secure.once("error", reject);
    secure.once("close", () => reject(new Error("the exit closed the tunnel")));
    secure.once("secureConnect", () => {
      secure.setTimeout(0);
      resolve(http2Connect(origin, { createConnection: () => secure }));
    });
  });
}
