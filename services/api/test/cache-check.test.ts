import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { CACHE_CHECK_EVERY_MS, CACHE_CHECK_TIMEOUT_MS, checkCache, startCacheCheck } from "../src/jobs/cacheCheck.js";

const UP = '{"event":"cache_check","down":0}';
const DOWN = '{"event":"cache_check","down":1}';

describe("the cache check", () => {
  let lines: string[];
  const log = (line: string) => void lines.push(line);
  beforeEach(() => {
    lines = [];
    vi.useFakeTimers();
  });
  afterEach(() => vi.useRealTimers());

  it("writes a key that expires, and reports 0", async () => {
    const set = vi.fn(async () => "OK");
    await checkCache(() => ({ set }), log);
    expect(set).toHaveBeenCalledWith("health:cache-check", "1", "EX", 60);
    expect(lines).toEqual([UP]);
  });

  it("reports 1 when the cache refuses the write, and logs nothing of the error", async () => {
    const set = async () => Promise.reject(new Error("READONLY rediss://:secret@cache.internal"));
    await checkCache(() => ({ set }), log);
    expect(lines).toEqual([DOWN]);
  });

  it("reports 1 when there is no client at all", async () => {
    await checkCache(() => {
      throw new Error("bad address");
    }, log);
    expect(lines).toEqual([DOWN]);
  });

  it("reports 1 when the connection hangs, once, also when the answer comes later", async () => {
    let answer = (_: string) => {};
    const set = () => new Promise<string>((done) => (answer = done));
    const check = checkCache(() => ({ set }), log);
    await vi.advanceTimersByTimeAsync(CACHE_CHECK_TIMEOUT_MS - 1);
    expect(lines).toEqual([]);
    await vi.advanceTimersByTimeAsync(1);
    await check;
    answer("OK");
    await vi.runAllTimersAsync();
    expect(lines).toEqual([DOWN]);
  });

  it("starts at once, repeats at least twice a minute, and stops", async () => {
    const check = vi.fn(async () => {});
    const stop = startCacheCheck(check);
    expect(check).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(check.mock.calls.length).toBeGreaterThanOrEqual(3);
    stop();
    await vi.advanceTimersByTimeAsync(60_000);
    expect(check).toHaveBeenCalledTimes(3);
    expect(CACHE_CHECK_TIMEOUT_MS).toBeLessThan(CACHE_CHECK_EVERY_MS);
  });

  it("is started by the server, whatever JOBS_ENABLED says", () => {
    expect(readFileSync(new URL("../src/server.ts", import.meta.url), "utf8")).toMatch(/^startCacheCheck\(\);$/m);
    expect(startCacheCheck.toString()).not.toContain("JOBS_ENABLED");
  });
});
