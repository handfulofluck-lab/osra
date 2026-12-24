/** ADR-0077 D2a, D4 and D5 (#1963): the API says whether OSRA's model answered. Synthetic text only. */
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  AI_FALLBACK_LOG_MSG,
  AI_RECOVERED_LOG_MSG,
  aiStatusColumns,
  askAiEngine,
  CONTENT_AI_FALLBACK_LOG_MSG,
  noteAiStatus,
  resetAiStatusForTests,
  skipped,
  type AiStatus,
} from "../src/lib/aiEngine.js";
import { analyzeContentCapture } from "../src/lib/contentAnalysis.js";

const CONFIG = "c".repeat(64);
const VERSION = `osra-own-v11@${"a".repeat(64)}`;
const TEXT = "synthetic private words";
const own = {
  flagged: true, severity: "warning", path: "own", language: "en", model_version: VERSION,
  serving_config_sha256: CONFIG, flagged_categories: ["cyberbullying"],
  categories: { cyberbullying: 0.8, hate_speech: 0.9, violence: 0.1, safe: 0.1 },
};
const engine = vi.fn();
const log = { warn: vi.fn(), info: vi.fn() };
const ask = () => askAiEngine({ text: TEXT, context: "message", childAge: 12 });
const content = () => analyzeContentCapture({
  text: TEXT, context: "search", childAge: 12, familyId: "f", timeZone: "UTC", qa: null, log: log as never,
});

beforeEach(() => {
  vi.stubGlobal("fetch", engine);
  vi.stubEnv("AI_ENGINE_URL", "http://ai.osra.internal:8000");
  vi.stubEnv("OSRA_AI_ACCEPTED_CONFIG_SHA256", CONFIG);
  engine.mockImplementation(async () => Response.json(own));
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.clearAllMocks();
  resetAiStatusForTests();
});

it("passes on the engine's own identity refusal", async () => {
  engine.mockImplementation(async () => Response.json({ reason: "identity_mismatch", route: "en" }, { status: 503 }));
  expect((await ask()).status).toEqual({ aiStatus: "degraded", reason: "identity_mismatch", route: "en" });
});

it("sends the child's age only where no accepted list is set", async () => {
  const sent = () => engine.mock.calls.map(([, init]) => JSON.parse(init.body));
  await ask();
  await content();
  expect(sent()).toEqual([{ text: TEXT, context: "message" }, { text: TEXT, context: "search" }]);
  delete process.env.OSRA_AI_ACCEPTED_CONFIG_SHA256;
  await ask();
  expect(sent()[2]).toEqual({ text: TEXT, context: "message", child_age: 12 });
});

describe("engine identity", () => {
  it("accepts the pinned model and reads its own flags, not a 0.5 cut-off", async () => {
    const result = await ask();
    expect(result.status).toEqual({ aiStatus: "inferred", route: "en", modelVersion: VERSION, servingConfigSha256: CONFIG });
    // hate_speech scored 0.9 but stayed under its own cut-off, so it is not a concern.
    expect(result.verdict).toEqual({ flagged: true, severity: "warning", concernTypes: ["cyberbullying"] });
    expect(engine.mock.calls[0][1].redirect).toBe("error");
  });

  it.each([
    ["another configuration", { serving_config_sha256: "d".repeat(64) }, "identity_mismatch"],
    ["no configuration", { serving_config_sha256: undefined }, "identity_mismatch"],
    ["an unpinned model", { model_version: "distilbert" }, "identity_mismatch"],
    ["a second provider", { path: "hybrid_second_look" }, "identity_mismatch"],
    ["an unknown language", { language: "xx" }, "identity_mismatch"],
    ["keyword rules", { path: "rules", model_version: null }, "engine_rules"],
    ["no usable verdict", { flagged: "yes" }, "inference_error"],
  ])("takes no verdict from %s", async (_name, change, reason) => {
    engine.mockImplementation(async () => Response.json({ ...own, ...change }));
    const result = await ask();
    expect(result.verdict).toBeNull();
    expect(result.status).toMatchObject({ aiStatus: "degraded", reason });
  });

  it("accepts the previous and next release during an update, on both paths", async () => {
    vi.stubEnv("OSRA_AI_ACCEPTED_CONFIG_SHA256", `${"d".repeat(64)},${CONFIG}`);
    expect((await ask()).status.aiStatus).toBe("inferred");
    expect((await content()).status.aiStatus).toBe("inferred");
  });

  // The engine answers with the first, valid digest each time (Codex on #1985).
  it.each([
    ["empty", ""],
    ["not a digest", "not-a-digest"],
    ["a valid digest and a broken one", `${CONFIG},broken`],
    ["a trailing comma", `${CONFIG},`],
    ["three digests", [CONFIG, "d".repeat(64), "e".repeat(64)].join(",")],
    ["a space", `${CONFIG}, ${"d".repeat(64)}`],
  ])("accepts nothing on either path when the list is broken: %s", async (_name, broken) => {
    vi.stubEnv("OSRA_AI_ACCEPTED_CONFIG_SHA256", broken);
    for (const result of [await ask(), await content()]) {
      expect(result.verdict).toBeNull();
      expect(result.status).toMatchObject({ aiStatus: "degraded", reason: "identity_mismatch" });
    }
  });

  it.each([
    [{ reason: "timeout", route: "fr" }, { aiStatus: "degraded", reason: "timeout", route: "fr" }],
    [{ reason: "inference_error", route: "en" }, { aiStatus: "degraded", reason: "inference_error", route: "en" }],
    [{ reason: "route_not_served", route: "ur" }, { aiStatus: "degraded", reason: "unavailable", route: "ur" }],
    [{ reason: TEXT, route: TEXT }, { aiStatus: "degraded", reason: "unavailable", route: null }],
    [{ reason: "language_not_determined" }, { aiStatus: "skipped", reason: "language_not_determined" }],
  ])("reads the engine's 503 %j", async (body, status) => {
    engine.mockImplementation(async () => Response.json(body, { status: 503 }));
    expect(await ask()).toEqual({ verdict: null, attempted: true, status });
  });

  it("tells a timeout from an engine that never opened a connection", async () => {
    engine.mockRejectedValue(Object.assign(new Error(TEXT), { name: "TimeoutError" }));
    expect(await ask()).toMatchObject({ attempted: true, status: { reason: "timeout" } });
    engine.mockRejectedValue(new TypeError("fetch failed"));
    expect(await ask()).toMatchObject({ attempted: false, status: { reason: "unavailable" } });
    vi.stubEnv("AI_ENGINE_URL", "");
    expect(await ask()).toMatchObject({ attempted: false, status: { reason: "unavailable" } });
  });

  it("stores the status and a reason only when the model did not answer", async () => {
    expect(aiStatusColumns((await ask()).status)).toEqual({ aiStatus: "inferred", aiReason: null });
    expect(aiStatusColumns(skipped("quota").status)).toEqual({ aiStatus: "skipped", aiReason: "quota" });
  });
});

// D5 paired control: the same verdict from a model and from rules must not look the same.
it("separates a model answer from an identical rules answer on the content path", async () => {
  const inferred = await content();
  expect(log.warn).not.toHaveBeenCalled();
  engine.mockImplementation(async () => Response.json({ ...own, path: "rules", model_version: null }));
  const rules = await content();
  expect(inferred.status.aiStatus).toBe("inferred");
  expect(rules.status).toEqual({ aiStatus: "degraded", reason: "engine_rules", route: "en" });
  expect(log.warn.mock.calls).toEqual([[
    { aiFallback: true, aiPath: "content", reason: "engine_rules", route: "en", attempted: true }, CONTENT_AI_FALLBACK_LOG_MSG]]);
  expect(JSON.stringify(log.warn.mock.calls)).not.toContain(TEXT);
});

// Codex's sequence on #1963 (7819926753).
describe("recovery", () => {
  const ok = (route: string): AiStatus => ({ aiStatus: "inferred", route, modelVersion: VERSION, servingConfigSha256: CONFIG });
  const bad = (route: string | null): AiStatus => ({ aiStatus: "degraded", reason: "timeout", route });
  const recovered = () => log.info.mock.calls.filter(([, msg]) => msg === AI_RECOVERED_LOG_MSG);

  it("counts every failure and clears a route once, on its own success only", () => {
    noteAiStatus(log, "social", bad("en"));
    noteAiStatus(log, "social", bad("en"));
    expect(log.warn.mock.calls.map(([, msg]) => msg)).toEqual([AI_FALLBACK_LOG_MSG, AI_FALLBACK_LOG_MSG]);

    noteAiStatus(log, "social", skipped("quota").status); // a skip clears nothing and is no failure
    noteAiStatus(log, "social", ok("fr")); // another language
    noteAiStatus(log, "content", ok("en")); // another path
    expect(recovered()).toHaveLength(0);
    expect(log.warn).toHaveBeenCalledTimes(2);

    noteAiStatus(log, "social", ok("en"));
    noteAiStatus(log, "social", ok("en"));
    expect(recovered()).toEqual([[
      { aiRecovered: true, aiPath: "social", route: "en", modelVersion: VERSION, servingConfigSha256: CONFIG }, AI_RECOVERED_LOG_MSG]]);
  });

  it("clears a failure of unknown language on any success of that path", () => {
    noteAiStatus(log, "social", bad(null));
    noteAiStatus(log, "content", ok("en"));
    expect(recovered()).toHaveLength(0);
    noteAiStatus(log, "social", ok("fr"));
    expect(recovered()).toHaveLength(1);
  });

  it("never logs an unchecked engine's own words", () => {
    noteAiStatus(log, "social", bad("en"));
    noteAiStatus(log, "social", { aiStatus: "inferred", route: "en", modelVersion: TEXT, servingConfigSha256: TEXT });
    expect(recovered()).toHaveLength(1);
    expect(recovered()[0][0]).toMatchObject({ modelVersion: null, servingConfigSha256: null });
  });
});
