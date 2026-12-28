import { describe, expect, it } from "vitest";
import { flaggedProviders, readOwnScanScoreReceipt, readProviderAnalysis, readProviderModelSnapshot } from "../src/lib/stagingProviderOutcomes.js";

const trace = "fixture-trace";
const scores = { cyberbullying: 0, self_harm: 0.36, grooming: 0, violence: 0, sexual_content: 0, substance_use: 0, hate_speech: 0 };
const own = { status: "scored", model: "v9", flagged: true, severity: "warning",
  categories: scores, flagged_categories: ["self_harm"], language: "en" };
const bedrock = { ...own, model: "openai.gpt-oss-20b-1:0", categories: { ...scores, safe: 0.1 } };
const both = { trace_id: trace, region: "eu-central-1", mode: "both", outcomes: { bedrock, own } };
const unavailable = { status: "unavailable", reason: "unavailable" };

describe("private provider receipts", () => {
  const uncertain = { status: "uncertain", reason: "uncalibrated_language" };
  const stockholm = { ...both, region: "eu-north-1", mode: "own", outcomes: { own: uncertain } };

  it("records a completed uncertain CPU receipt without attributing a model finding", () => {
    // Mutant: treating an uncalibrated receipt as an outage or as a calibrated score.
    const result = readProviderAnalysis(stockholm, "own", trace);
    expect(result.providers.own).toEqual({ ...uncertain, region: "eu-north-1" });
    expect(result.verdict).toEqual({ flagged: false, severity: "info", concernTypes: [] });
    expect(readOwnScanScoreReceipt(stockholm, result.providers.own)).toBeUndefined();
    expect(readProviderModelSnapshot(stockholm, result.providers.own)).toBeUndefined();
    expect(flaggedProviders(result.providers)).toEqual({});
  });

  it.each([
    { trace_id: "different-trace" },
    { region: "eu-central-1" },
    { outcomes: { own: { ...uncertain, flagged: true } } },
    { outcomes: { own: { ...uncertain, reason: "unavailable" } } },
    { outcomes: { own: unavailable } },
  ])("rejects an unauthenticated or malformed uncertain receipt %j", (change) => {
    expect(readProviderAnalysis({ ...stockholm, ...change }, "own", trace)).toEqual({
      providers: { own: unavailable }, verdict: null,
    });
  });

  it("retains Stockholm on the staged own-model outcome and parent alert attribution", () => {
    const outcome = readProviderAnalysis({ ...both, region: "eu-north-1", mode: "own", outcomes: { own } }, "own", trace);
    expect(outcome.providers.own).toMatchObject({ status: "scored", region: "eu-north-1" });
    expect(outcome.providers.own).not.toHaveProperty("language");
    expect(flaggedProviders(outcome.providers).own).toEqual(outcome.providers.own);
  });

  it.each(["bedrock", "both"] as const)("rejects a Stockholm receipt for %s", (mode) => {
    const outcomes = mode === "both" ? { own, bedrock } : { bedrock };
    const result = readProviderAnalysis({ ...both, region: "eu-north-1", mode, outcomes }, mode, trace);
    expect(result.verdict).toBeNull();
    expect(result.providers.bedrock).toEqual(unavailable);
  });

  it.each(["bedrock", "own"] as const)("accepts exactly the selected %s provider", (mode) => {
    const result = readProviderAnalysis({ ...both, mode, outcomes: { [mode]: mode === "bedrock" ? bedrock : own } }, mode, trace);
    expect(Object.keys(result.providers)).toEqual([mode]);
    expect(result.verdict).toEqual({ flagged: true, severity: "warning", concernTypes: ["self_harm"] });
  });

  it.each([{ trace_id: "different-trace" }, { region: "us-east-1" }, { mode: "own" },
    { outcomes: { own } }, { outcomes: { own, bedrock, unexpected: own } }])("rejects an uncorrelated envelope %j", (change) => {
    // Mutant: accepting a response from a different scan or a different invocation mode.
    expect(readProviderAnalysis({ ...both, ...change }, "both", trace)).toEqual({
      providers: { bedrock: unavailable, own: unavailable }, verdict: null,
    });
  });

  it.each([{ model: "untrusted display text" }, { flagged_categories: ["unknown"] },
    { flagged_categories: ["self_harm", "self_harm"] }, { flagged: false }, { severity: "info" },
    { categories: { ...scores, self_harm: Infinity } }, { categories: { ...scores, self_harm: -0.1 } },
    { categories: { ...scores, self_harm: 1.1 } }, { categories: { ...scores, unexpected: 0.5 } }])(
    "discards a malformed peer without losing the other provider", (change) => {
      // Mutant: trusting provider-supplied keys or discarding the healthy peer.
      const result = readProviderAnalysis({ ...both, outcomes: { bedrock, own: { ...own, ...change } } }, "both", trace);
      expect(result.providers.own).toEqual(unavailable);
      expect(result.providers.bedrock).toMatchObject({ status: "scored", categories: { self_harm: 0.36 } });
      expect(result.verdict?.flagged).toBe(true);
    },
  );

  it("only persists known display identifiers and the explicitly flagged category scores", () => {
    const data = { ...own, model: "v9+v9b", language: "uncertain", text: "opaque synthetic input", endpoint: "private" };
    expect(readProviderAnalysis({ ...both, mode: "own", outcomes: { own: data } }, "own", trace).providers).toEqual({
      own: { status: "scored", model: "v9+v9b", flagged: true, flagged_categories: ["self_harm"], categories: { self_harm: 0.36 } },
    });
  });

  it.each(["v11", "v11b"] as const)("accepts approved v11 swap-prep model identifier %s", (model) => {
    // Mutant: dropping v11 or v11b from ownModels discards valid v11/v11b staging receipts.
    const data = { ...own, model, language: model === "v11" ? "ms" : "ur" };
    const result = readProviderAnalysis({ ...both, region: "eu-north-1", mode: "own", outcomes: { own: data } }, "own", trace);
    expect(result.providers.own).toEqual({
      status: "scored", region: "eu-north-1", model, flagged: true, flagged_categories: ["self_harm"], categories: { self_harm: 0.36 },
    });
  });

  it.each(["v10", "v12"] as const)("rejects unapproved model version %s", (model) => {
    // Mutant: relaxing ownModels to accept arbitrary version prefixes lets unapproved checkpoints pass.
    const data = { ...own, model };
    const result = readProviderAnalysis({ ...both, mode: "own", outcomes: { own: data } }, "own", trace);
    expect(result.providers.own).toEqual(unavailable);
    expect(result.verdict).toBeNull();
  });

  describe("an OSRA checkpoint with gambling as its eighth class (#1637)", () => {
    const quiet = { ...scores, self_harm: 0 };
    const gambling = { ...own, model: "v11", categories: { ...quiet, gambling: 0.75 }, flagged_categories: ["gambling"] };
    const read = (outcome: object) =>
      readProviderAnalysis({ ...both, region: "eu-north-1", mode: "own", outcomes: { own: outcome } }, "own", trace);

    it("reads the gambling flag and still reads a seven-class checkpoint", () => {
      // Mutant: requiring exactly seven, or exactly eight, classes turns the other format into an outage.
      expect(read(gambling).verdict).toEqual({ flagged: true, severity: "warning", concernTypes: ["gambling"] });
      expect(read(own).verdict).toEqual({ flagged: true, severity: "warning", concernTypes: ["self_harm"] });
    });

    it("records a quiet gambling score as the top score", () => {
      // Mutant: walking only the seven classes hides a gambling score just under the cut-off.
      const outcome = { ...gambling, flagged: false, severity: "info", flagged_categories: [] };
      const data = { ...both, region: "eu-north-1", mode: "own", outcomes: { own: outcome } };
      expect(readOwnScanScoreReceipt(data, readProviderAnalysis(data, "own", trace).providers.own)).toEqual({
        modelVersion: "v11", lang: "en", topCategory: "gambling", topScore: 0.75,
      });
    });

    const withoutHate: Record<string, number> = { ...quiet, gambling: 0.75 };
    delete withoutHate.hate_speech;
    it.each([
      { ...own, flagged_categories: ["gambling"] },
      { ...gambling, categories: withoutHate },
      { ...gambling, categories: { ...gambling.categories, scam: 0.1 } },
      { ...gambling, categories: { ...gambling.categories, gambling: 1.1 } },
    ])("refuses a reply that is neither format %#", (outcome) => {
      // Mutant: treating gambling as optional without counting the classes accepts a missing or extra one.
      expect(read(outcome)).toEqual({ providers: { own: unavailable }, verdict: null });
    });

    it("does not accept gambling from the hosted model, whose approved prompt has seven classes", () => {
      // Mutant: widening the shared label list for both providers.
      const hosted = { ...bedrock, categories: { ...bedrock.categories, gambling: 0.9 }, flagged_categories: ["gambling"] };
      expect(readProviderAnalysis({ ...both, mode: "bedrock", outcomes: { bedrock: hosted } }, "bedrock", trace).verdict).toBeNull();
    });
  });

  it("accepts a French hybrid second-look bedrock receipt only when the caller window allows it, with honest regions and explicit attribution", () => {
    // Mutants: accepting outcomes.bedrock without allowHybridSecondLook, mis-stamping Frankfurt Bedrock
    // as eu-north-1, or attributing a Bedrock-only flag to own modelVersion breaks this.
    const frQuietOwn = {
      status: "scored", model: "v9b", flagged: false, severity: "info",
      categories: { cyberbullying: 0.12, self_harm: 0, grooming: 0.28, violence: 0, sexual_content: 0, substance_use: 0, hate_speech: 0 },
      flagged_categories: [], language: "fr",
    };
    const frBedrock = {
      status: "scored", model: "openai.gpt-oss-20b-1:0", flagged: true, severity: "critical",
      categories: { cyberbullying: 0, self_harm: 0, grooming: 0.91, violence: 0, sexual_content: 0, substance_use: 0, hate_speech: 0, safe: 0.09 },
      flagged_categories: ["grooming"],
    };
    const envelope = {
      trace_id: trace, region: "eu-north-1", mode: "own", hybrid_second_look: true,
      outcomes: { own: frQuietOwn, bedrock: frBedrock },
    };
    // Default (disarmed / consented allChildren window) must reject the hosted second-look envelope.
    const rejectedByWindow = readProviderAnalysis(envelope, "own", trace);
    expect(rejectedByWindow.verdict).toBeNull();
    expect(rejectedByWindow.providers).toEqual({ own: unavailable });

    const result = readProviderAnalysis(envelope, "own", trace, { allowHybridSecondLook: true });
    expect(result.verdict).toEqual({ flagged: true, severity: "critical", concernTypes: ["grooming"] });
    expect(result.providers.own).toEqual({
      status: "scored", region: "eu-north-1", model: "v9b", flagged: false, flagged_categories: [], categories: {},
    });
    expect(result.providers.bedrock).toEqual({
      status: "scored", region: "eu-central-1", model: "openai.gpt-oss-20b-1:0",
      flagged: true, flagged_categories: ["grooming"], categories: { grooming: 0.91 },
    });
    // Quiet own + flagged Bedrock attributes modelVersion explicitly to the flagging hosted model.
    expect(readProviderModelSnapshot(envelope, result.providers.own, result.providers.bedrock)).toEqual({
      modelVersion: "openai.gpt-oss-20b-1:0", lang: "fr", topCategory: "grooming", topScore: 0.91, cutoff: null, path: "hybrid_second_look",
    });
    expect(readOwnScanScoreReceipt(envelope, result.providers.own)).toEqual({
      modelVersion: "v9b", lang: "fr", topCategory: "grooming", topScore: 0.28,
    });

    // When own itself flagged, modelVersion stays v9b with own's top score and path='hybrid_second_look'.
    const frFlaggedOwn = { ...own, model: "v9b", language: "fr" };
    const bothFlaggedEnv = { ...envelope, outcomes: { own: frFlaggedOwn, bedrock: frBedrock } };
    const bothFlagged = readProviderAnalysis(bothFlaggedEnv, "own", trace, { allowHybridSecondLook: true });
    expect(readProviderModelSnapshot(bothFlaggedEnv, bothFlagged.providers.own, bothFlagged.providers.bedrock)).toEqual({
      modelVersion: "v9b", lang: "fr", topCategory: "self_harm", topScore: 0.36, cutoff: null, path: "hybrid_second_look",
    });
  });

  it("rejects bedrock in own mode without hybrid_second_look=true or for non-French own language", () => {
    // Mutants: allowing arbitrary bedrock injection in own mode or non-French languages breaks this.
    const frOwn = { ...own, model: "v9b", language: "fr" };
    const noFlag = readProviderAnalysis(
      { trace_id: trace, region: "eu-north-1", mode: "own", outcomes: { own: frOwn, bedrock } },
      "own", trace, { allowHybridSecondLook: true },
    );
    expect(noFlag.verdict).toBeNull();
    expect(noFlag.providers).toEqual({ own: unavailable });

    const nonFrench = readProviderAnalysis({
      trace_id: trace, region: "eu-north-1", mode: "own", hybrid_second_look: true,
      outcomes: { own, bedrock },
    }, "own", trace, { allowHybridSecondLook: true });
    expect(nonFrench.verdict).toBeNull();
    expect(nonFrench.providers).toEqual({ own: unavailable });
  });

  it("preserves surviving peer in French hybrid second look when one provider is unavailable", () => {
    // Mutant: dropping own when bedrock times out, or dropping bedrock when own is unavailable.
    const frOwn = { ...own, model: "v9b", language: "fr" };
    const bedrockDown = {
      trace_id: trace, region: "eu-north-1", mode: "own", hybrid_second_look: true,
      outcomes: { own: frOwn, bedrock: { status: "unavailable", reason: "timeout" } },
    };
    const r1 = readProviderAnalysis(bedrockDown, "own", trace, { allowHybridSecondLook: true });
    expect(r1.verdict).toEqual({ flagged: true, severity: "warning", concernTypes: ["self_harm"] });
    expect(r1.providers.bedrock).toEqual({ status: "unavailable", reason: "timeout" });
    expect(readProviderModelSnapshot(bedrockDown, r1.providers.own, r1.providers.bedrock)?.path).toBe("own");

    const ownDown = {
      trace_id: trace, region: "eu-north-1", mode: "own", hybrid_second_look: true,
      outcomes: { own: unavailable, bedrock },
    };
    const r2 = readProviderAnalysis(ownDown, "own", trace, { allowHybridSecondLook: true });
    expect(r2.verdict).toEqual({ flagged: true, severity: "warning", concernTypes: ["self_harm"] });
    expect(r2.providers.bedrock).toMatchObject({ status: "scored", region: "eu-central-1" });
    expect(readProviderModelSnapshot(ownDown, r2.providers.own, r2.providers.bedrock)).toEqual({
      modelVersion: "openai.gpt-oss-20b-1:0", lang: "fr", topCategory: "self_harm", topScore: 0.36, cutoff: null, path: "hybrid_second_look",
    });
  });
});
