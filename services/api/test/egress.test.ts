import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer as createHttpServer, request } from "node:http";
import { createSecureServer, type Http2SecureServer } from "node:http2";
import { connect as tcpConnect, type AddressInfo, type Server, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { connect as tlsConnect } from "node:tls";
import { getGlobalDispatcher, setGlobalDispatcher } from "undici";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { clientHelloServerName } from "../src/egress/clientHello.js";
import { createExit, parseAllowedHosts, type ExitLogEntry, type ExitOptions } from "../src/egress/exit.js";
import { openHttp2Session, routeFetchThroughExit } from "../src/lib/egress.js";
import { http2Transport } from "../src/lib/push/apns.js";

const APPLE = "api.push.apple.com";
const GOOGLE = "fcm.googleapis.com";
const MODEL_PROVIDER = "generativelanguage.googleapis.com";
const PUBLIC_IP = "17.188.143.34";

let ca: Buffer;
let provider: Http2SecureServer;
let providerPort: number;
let exit: Server;
let exitUrl: string;
let log: ExitLogEntry[];
let dialled: string[];
const received: string[] = [];
const servers: Server[] = [];

async function listen(server: Server): Promise<number> {
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  servers.push(server);
  return (server.address() as AddressInfo).port;
}

async function startExit(options: Partial<ExitOptions> = {}): Promise<void> {
  log = [];
  dialled = [];
  exit = createExit({
    allowedHosts: [APPLE, GOOGLE],
    resolve: async () => PUBLIC_IP,
    dial: (address) => {
      dialled.push(address);
      return tcpConnect(providerPort, "127.0.0.1");
    },
    log: (entry) => log.push(entry),
    ...options,
  });
  exitUrl = `http://127.0.0.1:${await listen(exit)}`;
}

/** What a CONNECT request gets back: the status and the open socket. */
function ask(target: string): Promise<{ status: number; socket: Socket }> {
  return new Promise((resolve, reject) => {
    const { hostname, port } = new URL(exitUrl);
    const req = request({ hostname, port, method: "CONNECT", path: target });
    req.on("connect", (res, socket) => resolve({ status: res.statusCode ?? 0, socket }));
    req.on("error", reject);
    req.end();
  });
}

const ended = (socket: Socket) =>
  new Promise<void>((done) => {
    socket.on("error", () => {});
    socket.on("close", () => done());
    socket.resume();
  });

beforeAll(async () => {
  const dir = mkdtempSync(join(tmpdir(), "osra-exit-"));
  const names = [APPLE, GOOGLE, MODEL_PROVIDER].map((name) => `DNS:${name}`).join(",");
  execFileSync("openssl", [
    "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "2",
    "-keyout", join(dir, "key.pem"), "-out", join(dir, "cert.pem"), "-subj", "/CN=test", "-addext", `subjectAltName=${names}`,
  ], { stdio: "ignore" });
  ca = readFileSync(join(dir, "cert.pem"));
  provider = createSecureServer({ key: readFileSync(join(dir, "key.pem")), cert: ca, allowHTTP1: true }, (req, res) => {
    let body = "";
    req.on("data", (chunk: Buffer) => (body += chunk.toString()));
    req.on("end", () => {
      received.push(`${req.httpVersion} ${req.url} ${body}`);
      res.statusCode = 200;
      res.end(`got ${body}`);
    });
  });
  provider.on("sessionError", () => {});
  providerPort = await listen(provider as unknown as Server);
  rmSync(dir, { recursive: true });
});

beforeEach(async () => {
  received.length = 0;
  await startExit();
});
afterEach(() => exit.close());
afterAll(() => servers.forEach((server) => server.close()));

describe("the exit lets a named provider through", () => {
  it("carries pushes to Apple over one HTTP/2 connection", async () => {
    const send = http2Transport((origin) => openHttp2Session(origin, exitUrl, { ca }));
    const push = (n: number) => send(`https://${APPLE}`, `/3/device/${n}`, { "apns-topic": "t" }, `push ${n}`);
    const together = await Promise.all([push(1), push(2), push(3)]);
    await new Promise((done) => setTimeout(done, 300));
    expect([...together, await push(4)]).toEqual([1, 2, 3, 4].map((n) => ({ status: 200, body: `got push ${n}` })));
    expect(received.every((line) => line.startsWith("2.0 "))).toBe(true);
    expect(log).toEqual([{ event: "exit", decision: "open", provider: APPLE }]);
    expect(dialled).toEqual([PUBLIC_IP]);
  });

  it("dials again after the connection is lost", async () => {
    let session: Awaited<ReturnType<typeof openHttp2Session>> | undefined;
    const send = http2Transport(async (origin) => (session = await openHttp2Session(origin, exitUrl, { ca })));
    await send(`https://${APPLE}`, "/1", {}, "a");
    session?.destroy();
    expect(await send(`https://${APPLE}`, "/2", {}, "b")).toEqual({ status: 200, body: "got b" });
    expect(log).toHaveLength(2);
  });

  it("fails a push when the exit refuses, and does not hang or go direct", async () => {
    const send = http2Transport((origin) => openHttp2Session(origin, exitUrl, { ca }));
    await expect(send("https://api.sandbox.push.apple.com", "/1", {}, "a")).rejects.toThrow("HTTP 403");
    expect(received).toEqual([]);
  });

  it("fails both push transports when no exit answers, and does not go direct", async () => {
    const before = getGlobalDispatcher();
    await new Promise((done) => exit.close(done));
    try {
      routeFetchThroughExit({ OSRA_EXIT_URL: exitUrl }, { ca });
      await expect(fetch(`https://${GOOGLE}/v1/send`)).rejects.toThrow("fetch failed");
      const send = http2Transport((origin) => openHttp2Session(origin, exitUrl, { ca }));
      await expect(send(`https://${APPLE}`, "/1", {}, "a")).rejects.toThrow("ECONNREFUSED");
      expect([received, dialled]).toEqual([[], []]);
    } finally {
      setGlobalDispatcher(before);
      await startExit();
    }
  });

  it("prints a line with the time and nothing the caller chose", async () => {
    const lines: string[] = [];
    const print = vi.spyOn(console, "log").mockImplementation((line: string) => void lines.push(line));
    try {
      await startExit({ log: undefined });
      (await ask("a-childs-words.example.com:443")).socket.destroy();
      (await ask(`${GOOGLE}:80`)).socket.destroy();
    } finally {
      print.mockRestore();
    }
    expect(lines.map((line) => Object.keys(JSON.parse(line)))).toEqual(Array(2).fill(["time", "event", "decision", "provider", "reason"]));
    expect(lines.join()).not.toContain("childs");
  });

  it("carries fetch, and leaves the AI service inside the network alone", async () => {
    const before = getGlobalDispatcher();
    const inside = createHttpServer((_req, res) => res.end("analyzed"));
    const engine = `http://127.0.0.1:${await listen(inside)}`;
    try {
      routeFetchThroughExit({ OSRA_EXIT_URL: exitUrl, AI_ENGINE_URL: engine }, { ca });
      const answer = await fetch(`https://${GOOGLE}/v1/send`, { method: "POST", body: "hello" });
      expect(await answer.text()).toBe("got hello");
      expect(log).toEqual([{ event: "exit", decision: "open", provider: GOOGLE }]);
      expect(await (await fetch(`${engine}/analyze`)).text()).toBe("analyzed");
      await expect(fetch(`https://${MODEL_PROVIDER}/`)).rejects.toThrow();
      expect(log).toHaveLength(2);
    } finally {
      setGlobalDispatcher(before);
    }
  });
});

describe("the exit refuses everything else", () => {
  it.each([
    [`${MODEL_PROVIDER}:443`, "host", "unknown"],
    [`x.${GOOGLE}:443`, "host", "unknown"],
    [`${GOOGLE}.:443`, "host", "unknown"],
    [`${GOOGLE.toUpperCase()}:443`, "host", "unknown"],
    [`${PUBLIC_IP}:443`, "host", "unknown"],
    ["message%20text:443", "host", "unknown"],
    ["a-childs-words.example.com:443", "host", "unknown"],
    [`${GOOGLE}:80`, "port", GOOGLE],
  ])("%s", async (target, reason, provider) => {
    const { status, socket } = await ask(target);
    socket.destroy();
    expect(status).toBe(403);
    expect(log).toEqual([{ event: "exit", decision: "refused", provider, reason }]);
    expect(dialled).toEqual([]);
  });

  it("a plain request, with only /health answered", async () => {
    expect((await fetch(`${exitUrl}/health`)).status).toBe(200);
    expect(log).toEqual([]);
    expect((await fetch(`${exitUrl}/other`)).status).toBe(405);
    expect(log.map((entry) => entry.reason)).toEqual(["not_connect"]);
  });

  it("a TLS greeting for another host on the same provider", async () => {
    const { status, socket } = await ask(`${GOOGLE}:443`);
    expect(status).toBe(200);
    const closed = ended(socket);
    tlsConnect({ socket, servername: MODEL_PROVIDER, ca }).on("error", () => {});
    await closed;
    expect(log).toEqual([{ event: "exit", decision: "refused", provider: GOOGLE, reason: "tls_name" }]);
    expect(dialled).toEqual([]);
  });

  it("bytes that are not TLS", async () => {
    const { socket } = await ask(`${GOOGLE}:443`);
    const closed = ended(socket);
    socket.write("GET / HTTP/1.1\r\n\r\n");
    await closed;
    expect(log.map((entry) => entry.reason)).toEqual(["tls_name"]);
    expect(dialled).toEqual([]);
  });

  it.each(["10.0.1.5", "169.254.170.2", "169.254.169.254", "127.0.0.1", "192.168.1.1", "172.20.0.1", "100.64.0.1", "::1"])(
    "an allowed name that resolves to %s",
    async (address) => {
      await startExit({ resolve: async () => address });
      await expect(openHttp2Session(`https://${APPLE}`, exitUrl, { ca })).rejects.toThrow();
      expect(log).toEqual([{ event: "exit", decision: "refused", provider: APPLE, reason: "private_address" }]);
      expect(dialled).toEqual([]);
    },
  );

  it("a caller that never sends its greeting", async () => {
    await startExit({ setupTimeoutMs: 100 });
    const { socket } = await ask(`${GOOGLE}:443`);
    await ended(socket);
    expect(log.map((entry) => entry.reason)).toEqual(["setup_timeout"]);
  });

  it("a tunnel over the limit, and frees the place when one closes", async () => {
    await startExit({ maxTunnels: 1 });
    const first = await ask(`${GOOGLE}:443`);
    const second = await ask(`${GOOGLE}:443`);
    expect([first.status, second.status]).toEqual([200, 503]);
    first.socket.destroy();
    second.socket.destroy();
    await new Promise((done) => setTimeout(done, 100));
    const third = await ask(`${GOOGLE}:443`);
    expect(third.status).toBe(200);
    third.socket.destroy();
  });

  it("reports a name that does not resolve", async () => {
    await startExit({ resolve: async () => Promise.reject(new Error("ENOTFOUND")) });
    await expect(openHttp2Session(`https://${APPLE}`, exitUrl, { ca })).rejects.toThrow();
    expect(log.map(({ decision, reason }) => [decision, reason])).toEqual([["failed", "dns"]]);
  });
});

describe("EXIT_ALLOWED_HOSTS", () => {
  it("takes exact names only", () => {
    expect(parseAllowedHosts(`${APPLE},${GOOGLE}`)).toEqual([APPLE, GOOGLE]);
    for (const wrong of ["", undefined, "*.googleapis.com", ".googleapis.com", "17.188.143.34", "https://a.com", "A.com", `${APPLE}, ${GOOGLE}`, "com"])
      expect(() => parseAllowedHosts(wrong), String(wrong)).toThrow("EXIT_ALLOWED_HOSTS");
  });
});

describe("the TLS greeting reader", () => {
  let greeting: Buffer;
  beforeAll(async () => {
    greeting = await new Promise<Buffer>((resolve) => {
      const server = createHttpServer().on("connection", () => {});
      server.removeAllListeners("connection");
      server.on("connection", (socket: Socket) => socket.once("data", (bytes: Buffer) => { resolve(bytes); socket.destroy(); }));
      void listen(server).then((port) => tlsConnect({ port, host: "127.0.0.1", servername: GOOGLE }).on("error", () => {}));
    });
  });

  it("reads the name, whole or in pieces", () => {
    expect(clientHelloServerName(greeting)).toBe(GOOGLE);
    for (let n = 0; n < greeting.length; n += 1) expect(clientHelloServerName(greeting.subarray(0, n)), String(n)).toBe("incomplete");
  });

  it("reads a greeting split over two records", () => {
    const record = (body: Buffer) => Buffer.concat([Buffer.from([0x16, 3, 1, body.length >> 8, body.length & 255]), body]);
    const body = greeting.subarray(5);
    for (const at of [1, 3, 60, body.length - 1])
      expect(clientHelloServerName(Buffer.concat([record(body.subarray(0, at)), record(body.subarray(at))]))).toBe(GOOGLE);
  });

  it("never throws or names a host that is not there when a byte is damaged", () => {
    for (let at = 0; at < greeting.length; at += 1) {
      const damaged = Buffer.from(greeting);
      damaged[at] ^= 0xff;
      expect(() => clientHelloServerName(damaged)).not.toThrow();
    }
    const hidden = Buffer.from(greeting);
    const other = hidden.indexOf(Buffer.from([0x00, 0x17, 0x00, 0x00])); // extended_master_secret, empty
    expect(other).toBeGreaterThan(0);
    hidden.writeUInt16BE(0xfe0d, other);
    expect(clientHelloServerName(hidden)).toBeNull();
  });
});
