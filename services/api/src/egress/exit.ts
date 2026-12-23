import { lookup } from "node:dns/promises";
import { createServer, type Server } from "node:http";
import { BlockList, connect as tcpConnect, isIP, type Socket } from "node:net";
import { pathToFileURL } from "node:url";
import { clientHelloServerName } from "./clientHello.js";

/**
 * The only way out of production's private network (ADR-0077 D1, #637). The API's own tasks have no route to the
 * internet; they ask this process, which runs as a service of its own, for a tunnel to one of a few named hosts.
 *
 *   * `CONNECT host:443` for an exact name on `EXIT_ALLOWED_HOSTS`. Everything else is refused: another name,
 *     another port, an IP address, a plain request. The list comes from this service's own task definition.
 *   * The exit resolves the name itself and refuses a private address, so a caller cannot choose the target.
 *   * The TLS greeting must ask for the same host. Google serves many products from the same addresses, a model
 *     provider among them, so an allowed address alone would not be enough.
 *   * TLS stays between the API and the provider. The exit cannot read content.
 *   * A log line holds a provider from the list or "unknown", the decision, a fixed reason and the time. Text from
 *     the caller is never logged: a refused name could carry anything.
 */

export interface ExitOptions {
  allowedHosts: readonly string[];
  resolve?: (host: string) => Promise<string>;
  dial?: (address: string) => Socket;
  log?: (entry: ExitLogEntry) => void;
  /** How long the caller may take to send its TLS greeting, and a provider to accept the connection. */
  setupTimeoutMs?: number;
  maxTunnels?: number;
}

const UNKNOWN = "unknown";

export interface ExitLogEntry {
  event: "exit";
  decision: "open" | "refused" | "failed";
  /** A name copied from the service's own list, never from the request. */
  provider: string;
  reason?: string;
}

const HOST_NAME = /^(?=.{4,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]$/;
const TARGET = /^([^:]{1,253}):(\d{1,5})$/;

const NOT_PUBLIC = new BlockList();
for (const [network, prefix] of [
  ["0.0.0.0", 8], ["10.0.0.0", 8], ["100.64.0.0", 10], ["127.0.0.0", 8], ["169.254.0.0", 16], ["172.16.0.0", 12],
  ["192.0.0.0", 24], ["192.168.0.0", 16], ["198.18.0.0", 15], ["224.0.0.0", 4], ["240.0.0.0", 4],
] as const) NOT_PUBLIC.addSubnet(network, prefix, "ipv4");

export function parseAllowedHosts(value: string | undefined): string[] {
  const hosts = (value ?? "").split(",").filter((host) => host !== "");
  const wrong = hosts.find((host) => !HOST_NAME.test(host));
  if (hosts.length === 0) throw new Error("EXIT_ALLOWED_HOSTS is empty");
  if (wrong !== undefined) throw new Error(`EXIT_ALLOWED_HOSTS: not an exact lower-case host name: ${wrong}`);
  return hosts;
}

export function createExit(options: ExitOptions): Server {
  const allowed = new Set(options.allowedHosts);
  const resolve = options.resolve ?? (async (host) => (await lookup(host, { family: 4 })).address);
  const dial = options.dial ?? ((address) => tcpConnect({ host: address, port: 443 }));
  const log = options.log ?? ((entry) => console.log(JSON.stringify({ time: new Date().toISOString(), ...entry })));
  const setupTimeoutMs = options.setupTimeoutMs ?? 5_000;
  const maxTunnels = options.maxTunnels ?? 500;
  let tunnels = 0;

  const server = createServer((req, res) => {
    // The container's health check. It says that the process answers, not that a provider does.
    const healthy = req.method === "GET" && req.url === "/health";
    if (!healthy) log({ event: "exit", decision: "refused", provider: UNKNOWN, reason: "not_connect" });
    res.writeHead(healthy ? 200 : 405, { connection: "close" }).end();
  });
  server.headersTimeout = setupTimeoutMs;

  server.on("connect", (req, caller: Socket, head: Buffer) => {
    const [, host = "", port = ""] = TARGET.exec(req.url ?? "") ?? [];
    let provider: Socket | null = null;
    let closed = false;
    const close = () => {
      if (closed) return;
      closed = true;
      tunnels -= 1;
      clearTimeout(timer);
      caller.destroy();
      provider?.destroy();
    };
    const stop = (decision: "refused" | "failed", reason: string, status?: string) => {
      if (closed) return;
      log({ event: "exit", decision, provider: allowed.has(host) ? host : UNKNOWN, reason });
      if (status && caller.writable) caller.end(`HTTP/1.1 ${status}\r\nconnection: close\r\n\r\n`, close);
      else close();
    };
    tunnels += 1;
    const timer = setTimeout(() => stop("failed", "setup_timeout"), setupTimeoutMs);
    caller.on("error", close);
    caller.on("close", close);
    // Node keeps a server's socket half open when the caller hangs up, so "close" alone would leak the tunnel.
    caller.on("end", () => {
      if (provider && !provider.connecting) setTimeout(close, setupTimeoutMs).unref(); // let the last bytes out
      else close();
    });

    if (!allowed.has(host)) return stop("refused", "host", "403 Forbidden");
    if (port !== "443") return stop("refused", "port", "403 Forbidden");
    if (tunnels > maxTunnels) return stop("refused", "too_many", "503 Service Unavailable");

    let greeting = head;
    const onGreeting = (chunk: Buffer) => {
      greeting = Buffer.concat([greeting, chunk]);
      check();
    };
    const check = () => {
      const name = clientHelloServerName(greeting);
      if (name === "incomplete") return;
      caller.off("data", onGreeting);
      caller.pause();
      if (name !== host) return stop("refused", "tls_name");
      void open();
    };
    const open = async () => {
      let address: string;
      try {
        address = await resolve(host);
      } catch {
        return stop("failed", "dns");
      }
      if (closed) return;
      if (isIP(address) !== 4 || NOT_PUBLIC.check(address, "ipv4")) return stop("refused", "private_address");
      const socket = dial(address);
      provider = socket;
      socket.on("error", () => stop("failed", "provider_connection"));
      socket.on("close", close);
      socket.once("connect", () => {
        clearTimeout(timer);
        log({ event: "exit", decision: "open", provider: host });
        // Push connections stay open and quiet for a long time. Keep-alive finds a dead one.
        socket.setKeepAlive(true, 60_000);
        caller.setKeepAlive(true, 60_000);
        socket.write(greeting);
        caller.pipe(socket).pipe(caller);
      });
    };

    caller.write("HTTP/1.1 200 Connection Established\r\n\r\n");
    caller.on("data", onGreeting);
    check();
  });
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const server = createExit({ allowedHosts: parseAllowedHosts(process.env.EXIT_ALLOWED_HOSTS) });
  server.listen(3128, "0.0.0.0", () => console.log(JSON.stringify({ event: "exit_started" })));
  process.on("SIGTERM", () => {
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 20_000).unref();
  });
}
