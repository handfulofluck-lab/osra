import { randomUUID } from "node:crypto";
import { Redis } from "ioredis";
import type { FastifyBaseLogger } from "fastify";
import { getRedis } from "../redis.js";

/**
 * #2354: a computer's question for commands may wait at the server, so that a Lock reaches it within seconds instead of
 * a minute. `GET /v1/devices/:id/commands?wait=1` with nothing to hand out stays open until something happens for this
 * computer, for at most [WAIT_MAX_MS].
 *
 * **The wait never hands out a command.** Its answer is always an empty list, and [COMMAND_WAIT_HEADER] says `again`:
 * ask once more now. That next question is an ordinary one: every check runs anew (key, pairing, consent), on a
 * connection that is alive. A command written into a connection that died during the wait would count as delivered, and
 * a Lock is not offered to Windows a second time.
 *
 * While a question waits it holds no database connection and no place in the load limit (`middleware/loadShedding.ts`).
 * It has a limit of its own, `COMMAND_WAIT_MAX_OPEN` per task. Unset or 0 = off, everywhere until #2354 says otherwise.
 * Past the limit, or when anything here fails, the answer comes at once, with `off`: ask again after `X-Poll-After`.
 */
export const COMMAND_WAIT_HEADER = "X-Command-Wait";
/** `again`: ask once more now. `off`: no waiting for now, ask after `X-Poll-After`. */
export type WaitAnswer = "again" | "off";

/** Below the 60 s after which the device host's load balancer closes a silent connection. */
export const WAIT_MAX_MS = 50_000;
/** Each wait ends at a random moment of the last five seconds, so that computers which came together drift apart. */
const WAIT_SPREAD_MS = 5_000;

const END_GROUP = 20;
const END_PAUSE_MS = 20;
/** Time for the last answers to leave when the task stops. */
const STOP_PAUSE_MS = 1_000;

/** Karim's yes (#2354) is for computers. Phones are woken by push. */
const WAITING_PLATFORMS: ReadonlySet<string> = new Set(["windows", "macos"]);

/** Set by `scripts/command-wait-switch.ts`: no waiting on any task, without a new version or new settings. */
export const WAIT_OFF_KEY = "command-wait:off";
export const WAIT_SWITCH_CHANNEL = "command-wait:switch";

const COMMAND_CHANNEL = /^device:(.+):commands$/;
const WAIT_CHANNEL = /^device:(.+):waits$/;

type EndReason = "signal" | "timeout" | "replaced" | "off";
const ANSWER: Record<EndReason, WaitAnswer> = {
  signal: "again",
  timeout: "again",
  // Two programs that ask with the same key must not chase each other: the one that lost asks after a minute.
  replaced: "off",
  off: "off",
};

export function maxOpenFromEnv(raw: string | undefined): number {
  const n = Number(raw?.trim() || 0);
  return Number.isSafeInteger(n) && n > 0 ? n : 0;
}

export function mayWait(device: { platform?: string | null; pairedAt?: Date | null } | null | undefined): boolean {
  // A new computer counts as paired once an answer reached it, so its first one must not wait.
  return !!device?.pairedAt && WAITING_PLATFORMS.has(device.platform ?? "");
}

export interface CommandWait {
  /** Resolves when the wait is over. It never rejects. */
  readonly over: Promise<WaitAnswer>;
  /** What to say when the computer gets commands and doesn't wait: `off` if the wait already ended that way. */
  answerNow(): WaitAnswer;
  /** Give the place back: the question is answered, or nobody is there any more. */
  close(): void;
}

interface OpenWait extends CommandWait {
  id: string;
  since: number;
  end(reason: EndReason): void;
}

export class CommandWaits {
  private readonly waits = new Map<string, OpenWait>();
  private subscriber: Redis | null = null;
  /** True while Redis tells this task about new commands. Without that nobody waits. */
  private listening = false;
  private counts: Record<string, number> = {};
  private peak = 0;
  private last = 0;

  constructor(
    private readonly max = maxOpenFromEnv(process.env.COMMAND_WAIT_MAX_OPEN),
    private readonly waitMs = WAIT_MAX_MS,
  ) {}

  openCount(): number {
    return this.waits.size;
  }

  /** Start to listen for commands. Does nothing while waiting is off. */
  start(log?: FastifyBaseLogger): void {
    if (this.max === 0 || this.subscriber) return;
    const subscriber = new Redis(process.env.REDIS_URL ?? "redis://localhost:6379", {
      autoResubscribe: false,
      maxRetriesPerRequest: null,
    });
    this.subscriber = subscriber;
    subscriber.on("ready", () => {
      Promise.all([subscriber.psubscribe("device:*:commands", "device:*:waits"), subscriber.subscribe(WAIT_SWITCH_CHANNEL)])
        .then(() => { this.listening = subscriber.status === "ready"; })
        .catch((err) => log?.warn({ err }, "command waits: cannot listen, nobody waits"));
    });
    // A command sent from now on would not be heard here.
    subscriber.on("close", () => {
      this.listening = false;
      this.endAll();
    });
    subscriber.on("error", (err) => log?.warn({ err }, "command waits: Redis error (ioredis reconnects)"));
    subscriber.on("message", () => this.endAll());
    subscriber.on("pmessage", (_pattern: string, channel: string, message: string) => this.heard(channel, message));
    // This task stops: its computers hear `off` instead of a cut line, and nobody new waits. The signal then takes its
    // ordinary way.
    process.once("SIGTERM", () => {
      void this.stop();
      setTimeout(() => process.kill(process.pid, "SIGTERM"), STOP_PAUSE_MS);
    });
    setInterval(() => {
      if (this.waits.size === 0 && Object.keys(this.counts).length === 0) return;
      log?.info({ open: this.waits.size, peak: this.peak, max: this.max, ended: this.counts }, "command waits");
      this.counts = {};
      this.peak = this.waits.size;
    }, 60_000).unref();
  }

  async stop(): Promise<void> {
    this.listening = false;
    for (const wait of [...this.waits.values()]) wait.end("off");
    this.subscriber?.disconnect();
    this.subscriber = null;
  }

  /**
   * Take a place for this computer and listen from here on. Call it before the queue is read, so that a Lock in between
   * is not missed. Null = no waiting now. A second question of the same computer ends the first, on every task.
   */
  async open(deviceId: string): Promise<CommandWait | null> {
    if (this.max === 0 || !this.listening) return null;
    this.waits.get(deviceId)?.end("replaced");
    if (this.waits.size >= this.max) {
      this.count("full");
      return null;
    }
    const wait = this.create(deviceId);
    try {
      const redis = getRedis();
      const [off] = await Promise.all([
        redis.get(WAIT_OFF_KEY),
        redis.publish(`device:${deviceId}:waits`, JSON.stringify({ id: wait.id, since: wait.since })),
      ]);
      if (off !== null) wait.end("off");
    } catch {
      wait.end("off");
    }
    return wait;
  }

  private create(deviceId: string): OpenWait {
    let resolve!: (answer: WaitAnswer) => void;
    let answer: WaitAnswer = "again";
    const over = new Promise<WaitAnswer>((r) => { resolve = r; });
    const leave = () => {
      if (this.waits.get(deviceId) !== wait) return false;
      this.waits.delete(deviceId);
      clearTimeout(timer);
      return true;
    };
    const wait: OpenWait = {
      id: randomUUID(),
      since: this.now(),
      over,
      answerNow: () => answer,
      end: (reason) => {
        if (!leave()) return;
        this.count(reason);
        answer = ANSWER[reason];
        resolve(answer);
      },
      close: () => {
        if (leave()) resolve("again");
      },
    };
    const timer = setTimeout(() => wait.end("timeout"), this.waitMs - Math.random() * Math.min(WAIT_SPREAD_MS, this.waitMs / 10));
    timer.unref();
    this.waits.set(deviceId, wait);
    this.peak = Math.max(this.peak, this.waits.size);
    return wait;
  }

  /** Later than every wait before it on this task: the late word of an older one must not end a newer one. */
  private now(): number {
    this.last = Math.max(Date.now(), this.last + 0.001);
    return this.last;
  }

  private heard(channel: string, message: string): void {
    const commandFor = COMMAND_CHANNEL.exec(channel)?.[1];
    if (commandFor) return this.waits.get(commandFor)?.end("signal");
    const wait = this.waits.get(WAIT_CHANNEL.exec(channel)?.[1] ?? "");
    if (!wait) return;
    try {
      const other = JSON.parse(message) as { id: string; since: number };
      // The later one stays. Of two in the same millisecond every task keeps the same one.
      if (other.since > wait.since || (other.since === wait.since && other.id > wait.id)) wait.end("replaced");
    } catch {
      // Not ours.
    }
  }

  /** In small groups: 2,000 answers in one go kept an SOS waiting for a second (measured, #2354). */
  private endAll(open = [...this.waits.values()]): void {
    for (const wait of open.slice(0, END_GROUP)) wait.end("off");
    if (open.length > END_GROUP) setTimeout(() => this.endAll(open.slice(END_GROUP)), END_PAUSE_MS).unref();
  }

  private count(what: string): void {
    this.counts[what] = (this.counts[what] ?? 0) + 1;
  }
}

/** The waits of this task. */
export const commandWaits = new CommandWaits();
